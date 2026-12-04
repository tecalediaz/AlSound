import AppKit
import Combine
import CoreAudio
import Foundation

/// Configuración de ruteo de una sola app. Se persiste con el bundle ID como clave y se vuelve a aplicar sola cuando la app se reabre.
public struct RouteSettings: Codable, Hashable, Sendable {
    /// nil significa «seguir la salida del sistema».
    public var outputDeviceUID: String?
    public var volume: Float
    public var muted: Bool
    public var balance: Float
    /// Nombre para mostrar en la UI (tiene que poder listarse aunque el proceso no esté corriendo).
    public var displayName: String

    public init(
        outputDeviceUID: String? = nil,
        volume: Float = 1,
        muted: Bool = false,
        balance: Float = 0,
        displayName: String = ""
    ) {
        self.outputDeviceUID = outputDeviceUID
        self.volume = volume
        self.muted = muted
        self.balance = balance
        self.displayName = displayName
    }

    /// Si todo está en valores por defecto no hace falta crear un tap: el audio sigue su camino original del sistema.
    public var isPassthrough: Bool {
        outputDeviceUID == nil && volume == 1 && !muted && balance == 0
    }
}

/// Error de una ruta. Solo lleva datos estructurados: el texto lo arma la UI según el idioma.
public struct RouteError: Hashable, Sendable {
    /// Código de Core Audio legible ('nope', -50…); nil si el error no vino de Core Audio.
    public let code: String?
    /// Detalle técnico sin traducir. Solo va al archivo de diagnóstico.
    public let detail: String

    public init(_ error: Error) {
        code = (error as? CoreAudioError)?.codeDescription
        detail = "\(error)"
    }
}

/// El último error que la UI muestra en el pie del panel.
public enum ManagerError: Hashable, Sendable {
    case routeFailed(appName: String, RouteError)
    case defaultDeviceFailed(deviceName: String, RouteError)
}

/// Estado completo de una fuente de reproducción en la UI.
public struct RoutedApp: Identifiable, Hashable, Sendable {
    public let key: String
    /// Grupo de procesos que está corriendo ahora; es nil cuando la app no está corriendo (la configuración se conserva igual).
    public let group: AudioProcessGroup?
    public var settings: RouteSettings
    /// Si esta ruta tiene realmente un tap corriendo en este momento.
    public let isActive: Bool
    /// Error producido si falló la creación.
    public let error: RouteError?
    /// El motor se está creando en segundo plano.
    public let isStarting: Bool
    /// El dispositivo de salida elegido no está conectado ahora. La configuración se conserva y se restaura sola cuando el dispositivo vuelve.
    /// Esta capa solo informa el hecho; qué texto mostrar lo decide la UI.
    public let isOutputDeviceOffline: Bool

    public var id: String { key }
    public var name: String { group?.name ?? settings.displayName }
    public var isRunning: Bool { group != nil }
    public var isPlaying: Bool { group?.isPlaying ?? false }
    public var isSystemProcess: Bool { group?.isSystemProcess ?? false }
    /// Cuántos procesos que emiten sonido hay bajo esta fuente (los navegadores y similares tienen helpers de audio aparte).
    public var processCount: Int { group?.processes.count ?? 0 }
}

/// Coordina todas las rutas: sigue los cambios de procesos y dispositivos, crea/destruye motores y guarda/carga la configuración.
@MainActor
public final class RouterManager: ObservableObject {
    /// Todas las fuentes de reproducción (incluidas las que no están sonando ahora). Si se incluyen los procesos del sistema lo decide `showsSystemProcesses`.
    @Published public private(set) var apps: [RoutedApp] = []
    @Published public private(set) var outputDevices: [AudioDevice] = []
    @Published public private(set) var inputDevices: [AudioDevice] = []
    @Published public private(set) var defaultOutput: AudioDevice?
    @Published public private(set) var defaultInput: AudioDevice?
    @Published public private(set) var lastError: ManagerError?
    /// Ruta a la que pertenece `lastError`; nil si el error no es de una ruta.
    private var lastErrorRouteKey: String?

    /// Si también se listan los daemons del sistema (CoreSpeech, audiomxd…).
    /// Desactivado por defecto: una máquina suele tener treinta y pico de estos procesos, y mostrarlos todos taparía las apps reales.
    @Published public var showsSystemProcesses = false {
        didSet {
            guard oldValue != showsSystemProcesses else { return }
            rebuildSnapshot()
            // Lo que se monitorea sigue a lo que se muestra: al activar los procesos del sistema, su estado de reproducción también tiene que actualizarse.
            updatePlaybackObservers()
        }
    }

    private var settings: [String: RouteSettings] = [:]
    private var engines: [String: RouteEngine] = [:]
    private var engineErrors: [String: RouteError] = [:]
    /// Dispositivo de salida y procesos a los que está realmente vinculado cada motor; sirve para decidir si hay que reconstruirlo.
    private var engineTargets: [String: (deviceUID: String, processIDs: [AudioObjectID])] = [:]
    /// Combinaciones cuya creación ya falló. No se reintenta la misma combinación: si no, cada refresh fallaría otra vez,
    /// los mensajes de error inundarían todo y no habría ninguna posibilidad de que mejore. En cuanto cambian el dispositivo o los procesos se reintenta solo.
    private var failedTargets: [String: (deviceUID: String, processIDs: [AudioObjectID])] = [:]
    /// Rutas que se están creando en segundo plano. Mientras se crean no se vuelven a lanzar; si no, la misma ruta se arrancaría muchas veces.
    private var pendingStarts: Set<String> = []
    /// Fuentes de reproducción del último escaneo. Se calculan una vez por refresh para no consultar Core Audio repetidamente.
    private var currentGroups: [AudioProcessGroup] = []

    private var processObserver: Any?
    private var deviceObserver: Any?
    /// Listener del estado de reproducción; solo se registra para las apps que se muestran en la lista.
    private var playbackObserver: AudioProcesses.PlaybackObserver?
    /// Procesos monitoreados actualmente; sirve para decidir si hay que volver a registrar los listeners.
    private var watchedPlaybackIDs: [AudioObjectID] = []
    private let storeURL: URL

    /// Toda la vida de los motores (arrancar, detener, cambiar procesos) pasa por esta cola serie:
    /// son llamadas síncronas a coreaudiod que pueden tardar, y así no bloquean ni el hilo
    /// principal ni el pool cooperativo de Swift. Al ser serie, el stop de un motor viejo
    /// siempre termina antes de que arranque el nuevo de la misma app.
    private let engineQueue = DispatchQueue(label: "com.tecalediaz.alsound.engines", qos: .userInitiated)
    /// Última enumeración de dispositivos; se hace una sola vez por refresh.
    private var allDevices: [AudioDevice] = []
    /// Hay un refresh programado: los avisos que llegan en ráfaga se juntan en uno solo.
    private var refreshPending = false
    /// Guardado diferido: mover el slider no escribe el archivo en cada paso.
    private var pendingSave: DispatchWorkItem?
    /// Contenido del último diagnóstico escrito (sin la hora), para no reescribirlo si no cambió.
    private var lastDiagnosticBody = ""
    private var terminationObserver: NSObjectProtocol?

    public init(storeURL: URL? = nil) {
        self.storeURL = storeURL ?? RouterManager.defaultStoreURL()
        RouteEngine.cleanupOrphanedAggregates()
        loadSettings()
        refresh()

        processObserver = AudioProcesses.observeChanges(queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        deviceObserver = AudioDevices.observeChanges(queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        // Un guardado diferido no debe perderse al salir de la app.
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushPendingSave() }
        }
    }

    // MARK: - Operaciones públicas

    public func setOutputDevice(_ uid: String?, forKey key: String) {
        mutate(key) { $0.outputDeviceUID = uid }
    }

    public func setVolume(_ volume: Float, forKey key: String) {
        let clamped = max(0, min(1, volume))
        // Si solo cambia el volumen se usa el camino en tiempo real, sin reconstruir toda la cadena.
        engines[key]?.volume = clamped
        mutate(key) { $0.volume = clamped }
    }

    public func setMuted(_ muted: Bool, forKey key: String) {
        engines[key]?.isMuted = muted
        mutate(key) { $0.muted = muted }
    }

    public func setBalance(_ balance: Float, forKey key: String) {
        let clamped = max(-1, min(1, balance))
        engines[key]?.balance = clamped
        mutate(key) { $0.balance = clamped }
    }

    /// Devuelve una fuente de reproducción a seguir completamente al sistema.
    public func reset(key: String) {
        settings[key]?.outputDeviceUID = nil
        settings[key]?.volume = 1
        settings[key]?.muted = false
        settings[key]?.balance = 0
        scheduleSave()
        reconcile()
        rebuildSnapshot()
    }

    /// Elimina una configuración guardada de una app que no está corriendo ahora.
    public func forget(key: String) {
        settings.removeValue(forKey: key)
        teardownEngine(forKey: key)
        clearRouteError(forKey: key)
        scheduleSave()
        rebuildSnapshot()
    }

    public func setSystemDefaultOutput(_ device: AudioDevice) {
        setSystemDefault(device) { try AudioDevices.setDefaultOutput($0) }
    }

    public func setSystemDefaultInput(_ device: AudioDevice) {
        setSystemDefault(device) { try AudioDevices.setDefaultInput($0) }
    }

    private func setSystemDefault(_ device: AudioDevice, _ apply: (AudioDevice) throws -> Void) {
        do {
            try apply(device)
            if case .defaultDeviceFailed = lastError { lastError = nil }
        } catch {
            lastError = .defaultDeviceFailed(deviceName: device.name, RouteError(error))
            lastErrorRouteKey = nil
        }
        refresh()
    }

    public func settings(forKey key: String) -> RouteSettings {
        settings[key] ?? RouteSettings()
    }

    /// Vuelve a intentar las rutas que fallaron. Un fallo puede ser pasajero (por ejemplo,
    /// el permiso de captura recién concedido), y sin esto solo se reintentaría si cambia
    /// el dispositivo o los procesos. La UI lo llama al abrir el panel.
    public func retryFailedRoutes() {
        guard !failedTargets.isEmpty else { return }
        failedTargets.removeAll()
        reconcile()
        rebuildSnapshot()
    }

    /// Escribe ya el guardado pendiente, si hay uno.
    public func flushPendingSave() {
        guard pendingSave != nil else { return }
        saveSettings()
    }

    // MARK: - Interno

    private func mutate(_ key: String, _ body: (inout RouteSettings) -> Void) {
        var current = settings[key] ?? RouteSettings(displayName: displayName(forKey: key))
        if current.displayName.isEmpty { current.displayName = displayName(forKey: key) }
        body(&current)
        settings[key] = current
        scheduleSave()
        reconcile()
        rebuildSnapshot()
    }

    private func displayName(forKey key: String) -> String {
        currentGroups.first { $0.key == key }?.name
            ?? settings[key]?.displayName
            ?? key
    }

    /// Junta los avisos de Core Audio que llegan en ráfaga (al conectar un dispositivo saltan
    /// varios a la vez; al reproducir, uno por cada proceso helper) en un solo refresh.
    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshPending = false
                self.refresh()
            }
        }
    }

    public func refresh() {
        allDevices = AudioDevices.all()
        outputDevices = AudioDevices.outputs(in: allDevices)
        inputDevices = AudioDevices.inputs(in: allDevices)
        defaultOutput = AudioDevices.defaultOutput()
        defaultInput = AudioDevices.defaultInput()
        currentGroups = AudioProcesses.groups()
        dropSettingsOfExitedPIDKeys()
        reconcile()
        rebuildSnapshot()
        updatePlaybackObservers()
        writeDiagnosticSnapshot()
    }

    /// Monitorea el estado de reproducción solo de las apps que pueden aparecer en la lista.
    ///
    /// Hay veintipico procesos de fondo del sistema que normalmente ni se muestran, así que no tiene sentido registrar un listener para cada uno;
    /// se incluyen recién cuando el usuario los hace aparecer desde el engranaje.
    private func updatePlaybackObservers() {
        let ids =
            currentGroups
            .filter { showsSystemProcesses || !$0.isSystemProcess }
            .flatMap(\.processObjectIDs)
            .sorted()

        // Si los procesos monitoreados no cambiaron no se toca nada; si no, cada refresh desarmaría y volvería a registrar todo.
        guard ids != watchedPlaybackIDs else { return }
        watchedPlaybackIDs = ids

        // Primero se libera el anterior: su deinit quita los listeners previos.
        playbackObserver = nil
        playbackObserver = AudioProcesses.observePlaybackState(of: ids, queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
    }

    /// En cada refresh sobrescribe un snapshot del estado actual en ~/Library/Logs/AlSound-status.txt.
    /// Una app de barra de menús no tiene stdout para mirar; cuando algo falla, esta es la única referencia para contrastar «qué está viendo realmente la app».
    /// Solo se escribe si el contenido cambió (sin contar la hora).
    private func writeDiagnosticSnapshot() {
        let all = allDevices
        var lines: [String] = []
        lines.append("Dispositivos: \(all.count) (salida \(outputDevices.count), entrada \(inputDevices.count))")
        lines.append("Salida por defecto: \(defaultOutput?.name ?? "nil")")
        lines.append("Entrada por defecto: \(defaultInput?.name ?? "nil")")
        lines.append("Grupos de fuentes: \(currentGroups.count)")
        lines.append("En la lista: \(apps.count) (mostrar procesos del sistema: \(showsSystemProcesses))")
        lines.append(
            "Listeners de reproducción: \(playbackObserver?.installedCount ?? 0) / \(watchedPlaybackIDs.count) procesos"
        )
        lines.append("")
        lines.append("— Todos los dispositivos —")
        for device in all {
            lines.append("  \(device.name)  out\(device.outputChannels) in\(device.inputChannels)  \(device.uid)")
        }
        lines.append("")
        lines.append("— Estado de las rutas —")
        if apps.allSatisfy({ $0.settings.isPassthrough }) {
            lines.append("  (no hay rutas personalizadas)")
        }
        for app in apps where !app.settings.isPassthrough {
            var parts: [String] = []
            parts.append(app.settings.outputDeviceUID ?? "sigue al sistema")
            parts.append("volumen \(Int(app.settings.volume * 100))%")
            if app.settings.muted { parts.append("silenciado") }
            parts.append(app.isActive ? "motor en ejecución" : "motor detenido")
            lines.append("  \(app.name): \(parts.joined(separator: ", "))")
            if let error = app.error { lines.append("      Error: \(error.detail)") }
            if app.isStarting { lines.append("      (creándose)") }
            if app.isOutputDeviceOffline {
                lines.append(
                    "      El dispositivo elegido no está conectado; se usa temporalmente la salida del sistema")
            }
        }
        lines.append("")
        lines.append("— Fuentes de reproducción —")
        for group in currentGroups {
            lines.append(
                "  \(group.name)  procesos \(group.processes.count)  "
                    + "\(group.isPlaying ? "reproduciendo" : "inactivo")\(group.isSystemProcess ? "/sistema" : "")")
        }

        let body = lines.joined(separator: "\n")
        guard body != lastDiagnosticBody else { return }
        lastDiagnosticBody = body

        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/AlSound-status.txt")
        try? ("Hora: \(Date())\n" + body).write(to: url, atomically: true, encoding: .utf8)
    }

    /// Hace que los motores que están corriendo coincidan con la configuración actual.
    private func reconcile() {
        var groupsByKey: [String: AudioProcessGroup] = [:]
        for group in currentGroups {
            groupsByKey[group.key] = group
        }

        // Cierra los motores que ya no hacen falta.
        for key in engines.keys where !shouldRunEngine(key: key, group: groupsByKey[key]) {
            teardownEngine(forKey: key)
        }

        for (key, setting) in settings {
            guard let group = groupsByKey[key], shouldRunEngine(key: key, group: group) else { continue }

            // El dispositivo que eligió el usuario puede haberse desenchufado, apagado o desconectado. Crear un
            // aggregate con un UID inexistente siempre falla, así que primero se verifica que siga ahí; si no está, se vuelve temporalmente a la salida del sistema.
            // **La configuración en sí no se toca**: el dispositivo que eligió el usuario es el que quiere, y cuando se reconecte
            // tiene que restaurarse solo, sin obligarlo a elegirlo de nuevo.
            let requestedUID = setting.outputDeviceUID
            let requestedIsAvailable =
                requestedUID.map { uid in
                    outputDevices.contains { $0.uid == uid }
                } ?? true

            // Con el dispositivo desconectado, esta ruta equivale a «seguir al sistema». Si volumen, silencio y balance
            // también están en sus valores por defecto, crear un tap no sirve para nada y solo agrega un camino que puede fallar:
            // se deja que el audio siga su camino original. La configuración se conserva y se restaura cuando el dispositivo vuelve.
            var effective = setting
            if !requestedIsAvailable { effective.outputDeviceUID = nil }
            guard !effective.isPassthrough else {
                teardownEngine(forKey: key)
                clearRouteError(forKey: key)
                continue
            }

            guard let deviceUID = effective.outputDeviceUID ?? defaultOutput?.uid else { continue }

            // Todos los procesos de un grupo comparten una ruta; así también se captura el sonido que emiten los helpers.
            let processIDs = group.processObjectIDs
            let target = engineTargets[key]

            // Si esta combinación ya falló antes no se reintenta hasta que cambien las condiciones.
            if let failed = failedTargets[key],
                failed.deviceUID == deviceUID, failed.processIDs == processIDs
            {
                continue
            }

            if let engine = engines[key], target?.deviceUID == deviceUID, target?.processIDs == processIDs {
                // Ya está corriendo y el destino no cambió: alcanza con sincronizar los parámetros en tiempo real.
                engine.volume = setting.volume
                engine.isMuted = setting.muted
                engine.balance = setting.balance
                continue
            }

            if let engine = engines[key], target?.deviceUID == deviceUID {
                // Solo cambiaron los procesos (apareció o se fue un helper): el motor intenta
                // actualizar el tap sin cortar y, si no puede, se reconstruye él mismo.
                engine.volume = setting.volume
                engine.isMuted = setting.muted
                engine.balance = setting.balance
                engineTargets[key] = (deviceUID, processIDs)
                let displayName = setting.displayName.isEmpty ? key : setting.displayName
                engineQueue.async { [weak self] in
                    do {
                        try engine.setProcesses(processIDs)
                    } catch {
                        let routeError = RouteError(error)
                        Task { @MainActor in
                            self?.runningEngineDidFail(
                                key: key, engine: engine, deviceUID: deviceUID, processIDs: processIDs,
                                displayName: displayName, error: routeError
                            )
                        }
                    }
                }
                continue
            }

            // Si ya hay uno creándose en segundo plano, no se lanza otro.
            guard !pendingStarts.contains(key) else { continue }

            teardownEngine(forKey: key)

            let engine = RouteEngine(
                label: setting.displayName.isEmpty ? key : setting.displayName,
                processObjectIDs: processIDs,
                outputDeviceUID: deviceUID
            )
            engine.volume = setting.volume
            engine.isMuted = setting.muted
            engine.balance = setting.balance
            engine.onConfigurationChange = { [weak self, weak engine] in
                MainActor.assumeIsolated {
                    guard let engine else { return }
                    self?.engineConfigurationChanged(key: key, engine: engine)
                }
            }

            // RouteEngine.start() hace IPC sincrónico con coreaudiod, y esa llamada puede tardar mucho
            // en volver (pasó mientras se reenumeraban dispositivos y con coreaudiod ocupado). Llamarla directo en el hilo
            // principal congela toda la UI y ni siquiera se puede abrir el menú, así que se manda a un hilo en segundo plano.
            pendingStarts.insert(key)
            let displayName = setting.displayName.isEmpty ? key : setting.displayName
            engineQueue.async { [weak self] in
                do {
                    try engine.start()
                    Task { @MainActor in
                        self?.engineDidStart(
                            key: key, engine: engine, deviceUID: deviceUID, processIDs: processIDs
                        )
                    }
                } catch {
                    let routeError = RouteError(error)
                    Task { @MainActor in
                        self?.engineDidFail(
                            key: key, deviceUID: deviceUID, processIDs: processIDs,
                            displayName: displayName, error: routeError
                        )
                    }
                }
            }
        }

        // Errores de rutas que ya no corresponde intentar (restablecidas, olvidadas o
        // de apps que se cerraron): dejan de mostrarse.
        for key in Array(engineErrors.keys) where !shouldRunEngine(key: key, group: groupsByKey[key]) {
            clearRouteError(forKey: key)
        }
    }

    private func engineDidStart(
        key: String,
        engine: RouteEngine,
        deviceUID: String,
        processIDs: [AudioObjectID]
    ) {
        pendingStarts.remove(key)

        // La configuración pudo cambiar mientras se creaba. Si en el medio otro motor tomó el relevo, este ya no sirve.
        guard engines[key] == nil else {
            engineQueue.async { engine.stop() }
            rebuildSnapshot()
            return
        }

        engines[key] = engine
        engineTargets[key] = (deviceUID, processIDs)
        clearRouteError(forKey: key)
        // Si el destino cambió en este intervalo, el próximo reconcile lo reemplaza solo.
        reconcile()
        rebuildSnapshot()
        writeDiagnosticSnapshot()
    }

    private func engineDidFail(
        key: String,
        deviceUID: String,
        processIDs: [AudioObjectID],
        displayName: String,
        error: RouteError
    ) {
        pendingStarts.remove(key)
        engineErrors[key] = error
        failedTargets[key] = (deviceUID, processIDs)
        lastError = .routeFailed(appName: displayName, error)
        lastErrorRouteKey = key
        rebuildSnapshot()
        writeDiagnosticSnapshot()
    }

    /// Falló el cambio de procesos de un motor que ya andaba (y también su reconstrucción).
    private func runningEngineDidFail(
        key: String,
        engine: RouteEngine,
        deviceUID: String,
        processIDs: [AudioObjectID],
        displayName: String,
        error: RouteError
    ) {
        guard engines[key] === engine else { return }
        teardownEngine(forKey: key)
        engineDidFail(
            key: key, deviceUID: deviceUID, processIDs: processIDs, displayName: displayName, error: error
        )
    }

    /// El formato del tap o del dispositivo cambió con la ruta andando: se reconstruye.
    private func engineConfigurationChanged(key: String, engine: RouteEngine) {
        guard engines[key] === engine else { return }
        teardownEngine(forKey: key)
        failedTargets.removeValue(forKey: key)
        reconcile()
        rebuildSnapshot()
    }

    private func shouldRunEngine(key: String, group: AudioProcessGroup?) -> Bool {
        guard let setting = settings[key], !setting.isPassthrough else { return false }
        return group != nil
    }

    /// Olvida el error de una ruta. También habilita un nuevo intento con la misma combinación.
    private func clearRouteError(forKey key: String) {
        engineErrors.removeValue(forKey: key)
        failedTargets.removeValue(forKey: key)
        if lastErrorRouteKey == key {
            lastError = nil
            lastErrorRouteKey = nil
        }
    }

    /// Las claves `pid:N` identifican un proceso, no una app: cuando ese proceso termina,
    /// el ajuste no tiene a quién aplicarse y un proceso nuevo podría reutilizar el PID.
    private func dropSettingsOfExitedPIDKeys() {
        let liveKeys = Set(currentGroups.map(\.key))
        for key in Array(settings.keys) where AudioProcesses.isProcessScopedKey(key) && !liveKeys.contains(key) {
            settings.removeValue(forKey: key)
        }
    }

    /// Saca el motor del diccionario en el hilo principal y lo detiene en la cola de motores.
    /// Desde acá en adelante el hilo principal no vuelve a tocarlo.
    private func teardownEngine(forKey key: String) {
        engineTargets.removeValue(forKey: key)
        guard let engine = engines.removeValue(forKey: key) else { return }
        engineQueue.async { engine.stop() }
    }

    private func isOutputDeviceOffline(_ setting: RouteSettings?) -> Bool {
        guard let uid = setting?.outputDeviceUID else { return false }
        return !outputDevices.contains { $0.uid == uid }
    }

    private func rebuildSnapshot() {
        var seen = Set<String>()
        var result: [RoutedApp] = []

        for group in currentGroups {
            // Los daemons del sistema solo se listan si el usuario lo pide, pero los que ya tienen configuración se muestran siempre;
            // si no, el usuario no encontraría lo que él mismo configuró.
            let setting = settings[group.key]
            let hasSettings = setting.map { !$0.isPassthrough } ?? false
            guard showsSystemProcesses || !group.isSystemProcess || hasSettings else { continue }

            seen.insert(group.key)
            result.append(
                RoutedApp(
                    key: group.key,
                    group: group,
                    settings: setting ?? RouteSettings(displayName: group.name),
                    // Un motor solo entra en `engines` después de arrancar bien, y sale antes de
                    // detenerse; leer su estado interno acá competiría con la cola de motores.
                    isActive: engines[group.key] != nil,
                    error: engineErrors[group.key],
                    isStarting: pendingStarts.contains(group.key),
                    isOutputDeviceOffline: isOutputDeviceOffline(setting)
                ))
        }

        // Las apps con configuración guardada que no están corriendo ahora van al final.
        for (key, setting) in settings where !seen.contains(key) && !setting.isPassthrough {
            result.append(
                RoutedApp(
                    key: key,
                    group: nil,
                    settings: setting,
                    isActive: false,
                    error: engineErrors[key],
                    isStarting: pendingStarts.contains(key),
                    isOutputDeviceOffline: isOutputDeviceOffline(setting)
                ))
        }

        apps = result
    }

    // MARK: - Persistencia

    private static func defaultStoreURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AlSound", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("routes.json")
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: storeURL),
            let decoded = try? JSONDecoder().decode([String: RouteSettings].self, from: data)
        else { return }
        // Versiones anteriores guardaban claves `pid:N`; no deben reaplicarse a otro proceso.
        settings = Self.persistableSettings(decoded)
    }

    /// Lo que vale la pena guardar: ajustes no triviales de apps identificables por bundle ID.
    nonisolated static func persistableSettings(_ settings: [String: RouteSettings]) -> [String: RouteSettings] {
        settings.filter { !$0.value.isPassthrough && !AudioProcesses.isProcessScopedKey($0.key) }
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let save = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveSettings() }
        }
        pendingSave = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: save)
    }

    private func saveSettings() {
        pendingSave?.cancel()
        pendingSave = nil
        let persisted = Self.persistableSettings(settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(persisted) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}
