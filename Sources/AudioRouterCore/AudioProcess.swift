import AppKit
import CoreAudio
import Darwin
import Foundation
import Synchronization

/// Un proceso «con capacidad de audio». Core Audio crea un process object por cada proceso que abrió audio;
/// es la unidad básica del ruteo por App.
public struct AudioProcess: Identifiable, Hashable, Sendable {
    public let id: AudioObjectID
    public let pid: pid_t
    public let bundleID: String?
    public let name: String
    public let isPlaying: Bool
    public let isRecording: Bool

    init?(objectID: AudioObjectID) {
        guard let pid: pid_t = try? objectID.read(kAudioProcessPropertyPID, as: pid_t.self) else { return nil }
        self.id = objectID
        self.pid = pid

        let rawBundleID = (try? objectID.readString(kAudioProcessPropertyBundleID)) ?? ""
        self.bundleID = rawBundleID.isEmpty ? nil : rawBundleID

        let running = NSRunningApplication(processIdentifier: pid)
        if let localized = running?.localizedName, !localized.isEmpty {
            self.name = localized
        } else if !rawBundleID.isEmpty {
            self.name = rawBundleID.components(separatedBy: ".").last ?? rawBundleID
        } else {
            self.name = AudioProcess.processName(pid: pid) ?? "PID \(pid)"
        }

        let playing: UInt32 = (try? objectID.read(kAudioProcessPropertyIsRunningOutput, as: UInt32.self)) ?? 0
        let recording: UInt32 = (try? objectID.read(kAudioProcessPropertyIsRunningInput, as: UInt32.self)) ?? 0
        self.isPlaying = playing != 0
        self.isRecording = recording != 0
    }

    /// Para tests: asigna cada campo directamente, sin pasar por Core Audio.
    init(
        id: AudioObjectID,
        pid: pid_t,
        bundleID: String?,
        name: String,
        isPlaying: Bool,
        isRecording: Bool
    ) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.isPlaying = isPlaying
        self.isRecording = isRecording
    }

    private static func processName(pid: pid_t) -> String? {
        AudioProcesses.executablePath(of: pid).map { ($0 as NSString).lastPathComponent }
    }
}

/// Una «fuente de reproducción»: una App tal como la ve el usuario, junto con todos sus procesos que emiten sonido.
///
/// En Apps como navegadores, Slack o LINE, el audio en realidad lo envía un proceso helper separado,
/// y un tap sobre el proceso principal no captura nada. Por eso acá los helpers se agrupan con su App,
/// y cada grupo comparte una misma ruta.
public struct AudioProcessGroup: Identifiable, Hashable, Sendable {
    /// Clave de la configuración de ruteo: usa el bundle ID de la App si existe; si no, el pid.
    public let key: String
    public let name: String
    public let bundleID: String?
    /// pid representativo, usado para obtener el ícono.
    public let pid: pid_t
    public let processes: [AudioProcess]
    /// Procesos que no corresponden a ninguna App común (daemons del sistema, servicios en segundo plano).
    public let isSystemProcess: Bool

    public var id: String { key }
    public var isPlaying: Bool { processes.contains(where: \.isPlaying) }
    public var isRecording: Bool { processes.contains(where: \.isRecording) }
    public var processObjectIDs: [AudioObjectID] { processes.map(\.id).sorted() }

    @MainActor
    public var icon: NSImage? {
        NSRunningApplication(processIdentifier: pid)?.icon
    }
}

public enum AudioProcesses {
    /// Todos los procesos de audio registrados en el sistema (sin agrupar).
    public static func all() -> [AudioProcess] {
        let ids: [AudioObjectID] = (try? AudioObjectID.system.readArray(kAudioHardwarePropertyProcessObjectList)) ?? []
        return ids.compactMap(AudioProcess.init(objectID:))
    }

    /// Todas las fuentes de reproducción, agrupadas por App.
    ///
    /// Orden: primero las que están sonando, después las Apps comunes y al final los procesos del sistema.
    public static func groups() -> [AudioProcessGroup] {
        // Dentro de una misma llamada se comparten los resultados de la búsqueda de dueño, para no resolver la ruta de nuevo por cada proceso.
        var ownerCache: [pid_t: OwningApplication?] = [:]
        return makeGroups(from: all()) { pid in
            if let cached = ownerCache[pid] { return cached }
            let owner = owningApplication(of: pid)
            ownerCache[pid] = owner
            return owner
        }
    }

    /// Lógica pura de agrupamiento, sin tocar Core Audio: la forma de resolver el dueño se inyecta con `resolveOwner` para facilitar los tests.
    static func makeGroups(
        from processes: [AudioProcess],
        resolveOwner: (pid_t) -> OwningApplication?
    ) -> [AudioProcessGroup] {
        var buckets: [String: [AudioProcess]] = [:]
        var owners: [String: OwningApplication?] = [:]

        for process in processes {
            let owner = resolveOwner(process.pid)
            let key = owner?.bundleID ?? process.bundleID ?? processScopedKeyPrefix + "\(process.pid)"
            buckets[key, default: []].append(process)
            // `owners[key]` es un doble opcional: hay que mirar también el caso «guardado como nil»,
            // si no, un primer miembro sin dueño taparía al dueño real que aparece después.
            if owners[key].flatMap({ $0 }) == nil { owners[key] = owner }
        }

        let result = buckets.map { key, members -> AudioProcessGroup in
            let owner = owners[key] ?? nil
            let sorted = members.sorted { $0.pid < $1.pid }
            return AudioProcessGroup(
                key: key,
                name: owner?.name ?? sorted[0].name,
                bundleID: owner?.bundleID ?? sorted[0].bundleID,
                pid: (owner?.pid ?? 0) > 0 ? owner!.pid : sorted[0].pid,
                processes: sorted,
                isSystemProcess: !(owner?.isUserApplication ?? false)
            )
        }

        return result.sorted { lhs, rhs in
            if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying }
            if lhs.isSystemProcess != rhs.isSystemProcess { return !lhs.isSystemProcess }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Prefijo de las claves de grupos sin bundle ID, que solo valen mientras vive ese PID.
    static let processScopedKeyPrefix = "pid:"

    static func isProcessScopedKey(_ key: String) -> Bool {
        key.hasPrefix(processScopedKeyPrefix)
    }

    public static func group(key: String) -> AudioProcessGroup? {
        groups().first { $0.key == key }
    }

    /// Búsqueda aproximada por nombre o bundle ID, para la CLI.
    public static func search(_ query: String) -> [AudioProcess] {
        let needle = query.lowercased()
        return all().filter { process in
            process.name.lowercased().contains(needle)
                || (process.bundleID?.lowercased().contains(needle) ?? false)
        }
    }

    /// Búsqueda aproximada sobre los grupos: si coincide un helper, devuelve todos los procesos de su App.
    public static func searchGroups(_ query: String) -> [AudioProcessGroup] {
        let needle = query.lowercased()
        return groups().filter { group in
            group.name.lowercased().contains(needle)
                || (group.bundleID?.lowercased().contains(needle) ?? false)
                || group.processes.contains { $0.name.lowercased().contains(needle) }
        }
    }

    // MARK: - Determinar a qué App pertenece un proceso

    struct OwningApplication: Sendable {
        let pid: pid_t
        let bundleID: String
        let name: String
        /// Si es una App común para el usuario (de las que aparecen en el Dock).
        /// Centro de control, loginwindow o Siri también son .app, pero no deberían mezclarse en la lista del usuario.
        let isUserApplication: Bool
    }

    /// Determina a qué App pertenece un proceso.
    ///
    /// Se basa sobre todo en la ruta del ejecutable: los helpers y servicios XPC viven dentro del bundle de su App,
    /// por ejemplo `/Applications/LINE.app/Contents/XPCServices/LINE.AudioService.xpc/…`,
    /// y el `.app` más externo de la ruta es su dueño.
    ///
    /// No se usa la cadena de procesos padre como método principal porque los servicios XPC los lanza launchd,
    /// así que su padre es launchd y no la App, y justamente el servicio XPC suele ser el que emite el sonido.
    /// La cadena de padres queda como respaldo, para procesos que no viven en un bundle pero que una App lanzó directamente.
    static func owningApplication(of pid: pid_t) -> OwningApplication? {
        if let fromPath = owningApplicationFromExecutablePath(of: pid) {
            return fromPath
        }
        return owningApplicationFromParentChain(of: pid)
    }

    /// Ruta del bundle → información de la App. Una misma App suele tener varios procesos; alcanza con buscarla una vez.
    /// Protegido con `Mutex`: `groups()` puede llamarse desde cualquier hilo.
    private static let bundleCache = Mutex<[String: OwningApplication?]>([:])

    static func owningApplicationFromExecutablePath(of pid: pid_t) -> OwningApplication? {
        guard let path = executablePath(of: pid) else { return nil }
        let components = path.components(separatedBy: "/")
        // firstIndex devuelve el .app más externo: una helper app anidada se asigna a la de afuera.
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        let bundlePath = components[0...index].joined(separator: "/")

        let resolved: OwningApplication?
        if let cached = bundleCache.withLock({ $0[bundlePath] }) {
            resolved = cached
        } else {
            // Se lee fuera del lock: leer el bundle toca el disco.
            resolved = readBundle(at: bundlePath)
            bundleCache.withLock { $0[bundlePath] = resolved }
        }
        guard var owner = resolved else { return nil }

        // Si la App principal está corriendo, se usa su pid; así se puede obtener el ícono.
        if let running =
            NSRunningApplication
            .runningApplications(withBundleIdentifier: owner.bundleID).first
        {
            owner = OwningApplication(
                pid: running.processIdentifier,
                bundleID: owner.bundleID,
                name: running.localizedName ?? owner.name,
                isUserApplication: running.activationPolicy == .regular
            )
        }
        return owner
    }

    private static func readBundle(at path: String) -> OwningApplication? {
        guard let bundle = Bundle(path: path), let bundleID = bundle.bundleIdentifier else { return nil }
        let info = bundle.infoDictionary
        let name =
            (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
            ?? (info?["CFBundleDisplayName"] as? String)
            ?? (info?["CFBundleName"] as? String)
            ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension

        // Si está corriendo, se mira directamente su activation policy; si no, como alternativa se mira la ruta,
        // y todo lo que vive bajo /System se trata como componente del sistema.
        let isUserApplication: Bool
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            isUserApplication = running.activationPolicy == .regular
        } else {
            isUserApplication = !path.hasPrefix("/System/")
        }
        return OwningApplication(
            pid: 0, bundleID: bundleID, name: name, isUserApplication: isUserApplication
        )
    }

    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    static func owningApplicationFromParentChain(of pid: pid_t) -> OwningApplication? {
        var current = pid
        // Límite de seguridad: el árbol de procesos no debería ser tan profundo; si el recorrido se alarga demasiado, los datos están mal.
        for _ in 0..<12 {
            if let app = NSRunningApplication(processIdentifier: current),
                app.activationPolicy == .regular,
                let bundleID = app.bundleIdentifier
            {
                // Este camino solo acepta Apps .regular, así que siempre son visibles para el usuario.
                return OwningApplication(
                    pid: current,
                    bundleID: bundleID,
                    name: app.localizedName ?? bundleID,
                    isUserApplication: true
                )
            }
            guard let parent = parentPID(of: current), parent > 1 else { return nil }
            current = parent
        }
        return nil
    }

    static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let result = mib.withUnsafeMutableBufferPointer { buffer in
            sysctl(buffer.baseAddress, UInt32(buffer.count), &info, &size, nil, 0)
        }
        guard result == 0, size > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 0 ? parent : nil
    }

    public static func observeChanges(queue: DispatchQueue = .main, handler: @escaping () -> Void) -> Any {
        Observer(queue: queue, handler: handler)
    }

    /// Observa el estado de actividad de audio de los procesos indicados.
    ///
    /// La notificación de la lista de procesos (kAudioHardwarePropertyProcessObjectList) solo se dispara cuando un proceso entra o
    /// sale; que una App pause o reanude no modifica esa lista, así que hay que observar cada proceso por separado.
    ///
    /// Se registra `kAudioProcessPropertyIsRunning` y no el aparentemente más adecuado
    /// `kAudioProcessPropertyIsRunningOutput`: en pruebas reales, el HAL de macOS 26 solo envía notificaciones para
    /// `IsRunning` (glob) y `Devices` (inpt/outp); un listener en `IsRunningOutput`
    /// nunca se dispara. Al recibir la notificación igual releemos `IsRunningOutput` para obtener el estado real.
    ///
    /// Al liberar el valor devuelto se quitan automáticamente todos los listeners.
    public static func observePlaybackState(
        of processObjectIDs: [AudioObjectID],
        queue: DispatchQueue = .main,
        handler: @escaping () -> Void
    ) -> PlaybackObserver {
        PlaybackObserver(objectIDs: processObjectIDs, queue: queue, handler: handler)
    }

    /// El tipo devuelto no es private porque RouterManager necesita leer installedCount.
    public final class PlaybackObserver {
        private let queue: DispatchQueue
        private var blocks: [(AudioObjectID, AudioObjectPropertyListenerBlock)] = []

        /// Cantidad de listeners efectivamente instalados, para diagnóstico.
        public var installedCount: Int { blocks.count }

        init(objectIDs: [AudioObjectID], queue: DispatchQueue, handler: @escaping () -> Void) {
            self.queue = queue
            for objectID in objectIDs {
                if let block = objectID.addListener(
                    kAudioProcessPropertyIsRunning, queue: queue, handler: handler
                ) {
                    blocks.append((objectID, block))
                }
            }
        }

        deinit {
            for (objectID, block) in blocks {
                objectID.removeListener(
                    kAudioProcessPropertyIsRunning, queue: queue, block: block
                )
            }
        }
    }

    private final class Observer {
        private let queue: DispatchQueue
        private var block: AudioObjectPropertyListenerBlock?

        init(queue: DispatchQueue, handler: @escaping () -> Void) {
            self.queue = queue
            self.block = AudioObjectID.system.addListener(
                kAudioHardwarePropertyProcessObjectList, queue: queue, handler: handler
            )
        }

        deinit {
            if let block {
                AudioObjectID.system.removeListener(
                    kAudioHardwarePropertyProcessObjectList, queue: queue, block: block
                )
            }
        }
    }
}
