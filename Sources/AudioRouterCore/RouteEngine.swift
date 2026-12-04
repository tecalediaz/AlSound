import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Controles que el IOProc lee al principio de cada ciclo.
struct RouteControls: Equatable {
    var volume: Float32 = 1
    var muted = false
    /// -1 todo a la izquierda, 0 al centro, +1 todo a la derecha
    var balance: Float32 = 0
    /// Si el IOProc hace una pasada extra para medir el pico crudo del tap. Para diagnóstico; desactivado por defecto.
    var diagnosticsEnabled = false
}

/// Estado compartido entre la UI y el IOProc (hilo de tiempo real).
///
/// Todos los campos son atómicos: el IOProc no toma locks ni reserva memoria, y ningún
/// hilo lee un valor a medio escribir. Los `Float32` se guardan como su patrón de bits.
final class RouteSharedState: Sendable {
    // Controles: los escribe la UI, los lee el IOProc.
    let volume = Atomic<UInt32>(Float32(1).bitPattern)
    let muted = Atomic<Bool>(false)
    let balance = Atomic<UInt32>(Float32(0).bitPattern)
    let diagnosticsEnabled = Atomic<Bool>(false)

    /// Los dos siguientes los escribe el IOProc y los lee la UI: pico del último buffer.
    let meterLeft = Atomic<UInt32>(0)
    let meterRight = Atomic<UInt32>(0)
    // Lo que sigue es solo para diagnóstico; el IOProc lo actualiza en cada ciclo.
    let ioProcCalls = Atomic<Int>(0)
    let lastInputBuffers = Atomic<Int>(0)
    let lastOutputBuffers = Atomic<Int>(0)
    let lastInputFrames = Atomic<Int>(0)
    let lastOutputFrames = Atomic<Int>(0)
    /// Pico leído directamente del tap, antes de aplicar el volumen. Sirve para distinguir «el tap está en silencio» de «calculamos mal».
    let rawInputPeak = Atomic<UInt32>(0)
    /// Código del motivo por el que render hizo return antes de tiempo; 0 = terminó normalmente.
    let bailReason = Atomic<Int>(0)

    var controls: RouteControls {
        RouteControls(
            volume: volume.loadFloat(),
            muted: muted.load(ordering: .relaxed),
            balance: balance.loadFloat(),
            diagnosticsEnabled: diagnosticsEnabled.load(ordering: .relaxed)
        )
    }
}

extension Atomic where Value == UInt32 {
    func loadFloat() -> Float32 {
        Float32(bitPattern: load(ordering: .relaxed))
    }

    func storeFloat(_ value: Float32) {
        store(value.bitPattern, ordering: .relaxed)
    }
}

/// Una ruta: captura el audio de los procesos indicados y lo renderiza en el dispositivo de salida indicado.
///
/// Cómo funciona:
///  1. `AudioHardwareCreateProcessTap` crea un process tap y silencia la salida original del proceso;
///  2. se crea un dispositivo aggregate privado cuyos miembros son «dispositivo de salida destino + ese tap»;
///  3. se registra un IOProc en el aggregate que toma el input buffer que llega del tap, le aplica el volumen y lo escribe en el output buffer.
///
/// Como la captura y la reproducción ocurren en el mismo IOProc del mismo aggregate, ambos lados comparten reloj;
/// si las frecuencias de muestreo difieren, la drift compensation del tap se encarga de compensarlo.
///
/// Contrato de hilos (por eso `@unchecked Sendable`):
///  - `volume`, `isMuted`, `balance`, `diagnosticsEnabled`, `levels` y los contadores de
///    `diagnostics` son atómicos y se pueden usar desde cualquier hilo.
///  - El ciclo de vida (`start`, `stop`, `setProcesses`, `setOutputDevice`) debe llamarse
///    siempre desde un mismo contexto serie; `RouterManager` usa su cola de motores.
///  - `onConfigurationChange` y `sourceBehavior` se asignan antes de `start()`.
public final class RouteEngine: @unchecked Sendable {
    public static let aggregateUIDPrefix = "com.tecalediaz.alsound.aggregate."

    /// Si los procesos capturados por el tap conservan también su ruta de salida original.
    /// Las rutas normales usan `.muteOriginal`; para diagnóstico se usa `.keepOriginal`, así se puede medir el tap sin afectar lo que se escucha.
    public enum SourceBehavior {
        case muteOriginal
        case keepOriginal
    }

    static func tapMuteBehavior(for sourceBehavior: SourceBehavior) -> CATapMuteBehavior {
        sourceBehavior == .muteOriginal ? .mutedWhenTapped : .unmuted
    }

    public let label: String
    public private(set) var processObjectIDs: [AudioObjectID]
    public private(set) var outputDeviceUID: String
    public var sourceBehavior: SourceBehavior = .muteOriginal

    /// Si está activado, el IOProc calcula además el pico crudo del tap, a costa de una pasada extra por buffer.
    public var diagnosticsEnabled: Bool {
        get { state.diagnosticsEnabled.load(ordering: .relaxed) }
        set { state.diagnosticsEnabled.store(newValue, ordering: .relaxed) }
    }

    /// Se llama en la cola principal si, ya arrancada la ruta, cambia el formato del tap o del
    /// agregado (por ejemplo, un dispositivo Bluetooth que pasa al perfil de llamada). El IOProc
    /// quedó armado con el formato anterior, así que el dueño debe reconstruir la ruta.
    /// Hay que asignarlo antes de `start()`.
    public var onConfigurationChange: (() -> Void)?

    private var tapID = AudioObjectID.unknown
    private var tapDescription: CATapDescription?
    private var aggregateID = AudioObjectID.unknown
    private var ioProcID: AudioDeviceIOProcID?
    private let state = RouteSharedState()
    private let ioQueue: DispatchQueue
    private var configurationListeners:
        [(
            object: AudioObjectID, selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope,
            block: AudioObjectPropertyListenerBlock
        )] = []

    public init(label: String, processObjectIDs: [AudioObjectID], outputDeviceUID: String) {
        self.label = label
        self.processObjectIDs = processObjectIDs
        self.outputDeviceUID = outputDeviceUID
        self.ioQueue = DispatchQueue(label: "com.tecalediaz.alsound.io.\(label)", qos: .userInteractive)
    }

    deinit {
        stop()
    }

    // MARK: - Parámetros ajustables en tiempo real

    /// 0…1. 1.0 es el volumen original; no se ofrece ganancia: las muestras por encima de 1.0 solo se recortarían más adelante en la cadena.
    public var volume: Float {
        get { Float(state.volume.loadFloat()) }
        set { state.volume.storeFloat(Float32(max(0, min(1, newValue)))) }
    }

    public var isMuted: Bool {
        get { state.muted.load(ordering: .relaxed) }
        set { state.muted.store(newValue, ordering: .relaxed) }
    }

    /// -1…1
    public var balance: Float {
        get { Float(state.balance.loadFloat()) }
        set { state.balance.storeFloat(Float32(max(-1, min(1, newValue)))) }
    }

    /// Pico de los canales izquierdo y derecho del último buffer (valor previo al recorte, así que puede superar 1). El vúmetro de la UI y el «¿esta ruta realmente tiene sonido?» dependen de esto.
    public var levels: (left: Float, right: Float) {
        (Float(state.meterLeft.loadFloat()), Float(state.meterRight.loadFloat()))
    }

    public var isRunning: Bool { ioProcID != nil }

    /// Snapshot de diagnóstico para `alsound route --debug`.
    public struct Diagnostics {
        public var ioProcCalls: Int
        public var inputBuffers: Int
        public var outputBuffers: Int
        public var inputFrames: Int
        public var outputFrames: Int
        public var rawInputPeak: Float
        public var bailReason: Int
        public var tapFormat: String
        public var outputFormat: String
        public var inputBufferOffset: Int
        /// Streams de entrada del propio dispositivo de salida que el IOProc dejó apagados.
        public var disabledDeviceInputStreams: Int
    }

    public private(set) var tapFormatSummary = "—"
    public private(set) var outputFormatSummary = "—"
    public private(set) var inputBufferOffset = 0
    public private(set) var disabledDeviceInputStreams = 0

    public var diagnostics: Diagnostics {
        Diagnostics(
            ioProcCalls: state.ioProcCalls.load(ordering: .relaxed),
            inputBuffers: state.lastInputBuffers.load(ordering: .relaxed),
            outputBuffers: state.lastOutputBuffers.load(ordering: .relaxed),
            inputFrames: state.lastInputFrames.load(ordering: .relaxed),
            outputFrames: state.lastOutputFrames.load(ordering: .relaxed),
            rawInputPeak: Float(state.rawInputPeak.loadFloat()),
            bailReason: state.bailReason.load(ordering: .relaxed),
            tapFormat: tapFormatSummary,
            outputFormat: outputFormatSummary,
            inputBufferOffset: inputBufferOffset,
            disabledDeviceInputStreams: disabledDeviceInputStreams
        )
    }

    // MARK: - Ciclo de vida

    public func start() throws {
        guard !isRunning else { return }
        do {
            try createTap()
            try createAggregateDevice()
            try startIO()
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        for listener in configurationListeners {
            listener.object.removeListener(
                listener.selector, scope: listener.scope, queue: .main, block: listener.block
            )
        }
        configurationListeners.removeAll()
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        if aggregateID.isValid {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = .unknown
        }
        if tapID.isValid {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = .unknown
        }
        tapDescription = nil
    }

    /// Cambia el dispositivo de salida. Reconstruye toda la cadena, pero conserva volumen/silencio.
    public func setOutputDevice(uid: String) throws {
        guard uid != outputDeviceUID else { return }
        let wasRunning = isRunning
        stop()
        outputDeviceUID = uid
        if wasRunning { try start() }
    }

    /// Cambia los procesos que abarca esta ruta.
    ///
    /// Si la ruta está andando, primero intenta cambiar los procesos del tap en caliente:
    /// así no hay corte ni un instante en que el audio vuelva a sonar por la salida original.
    /// Si el HAL no lo acepta, reconstruye toda la cadena como antes.
    public func setProcesses(_ ids: [AudioObjectID]) throws {
        guard ids != processObjectIDs else { return }
        if isRunning, updateTapProcesses(ids) {
            processObjectIDs = ids
            return
        }
        let wasRunning = isRunning
        stop()
        processObjectIDs = ids
        if wasRunning { try start() }
    }

    private func updateTapProcesses(_ ids: [AudioObjectID]) -> Bool {
        guard tapID.isValid, let description = tapDescription else { return false }
        let previous = description.processes
        description.processes = ids
        var addr = AudioObjectID.address(kAudioTapPropertyDescription)
        var reference = Unmanaged.passUnretained(description)
        let status = withUnsafeMutablePointer(to: &reference) { pointer in
            AudioObjectSetPropertyData(
                tapID, &addr, 0, nil, UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), pointer
            )
        }
        guard status == noErr else {
            description.processes = previous
            return false
        }
        return true
    }

    // MARK: - Pasos de construcción

    private func createTap() throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.name = "AlSound – \(label)"
        description.uuid = UUID()
        description.isPrivate = true
        // Silence the original only while this route is actively reading the tap.
        description.muteBehavior = Self.tapMuteBehavior(for: sourceBehavior)

        var id = AudioObjectID.unknown
        try checked("Crear el process tap") { AudioHardwareCreateProcessTap(description, &id) }
        guard id.isValid else {
            throw CoreAudioError(status: kAudioHardwareBadObjectError, operation: "Crear el process tap")
        }
        tapID = id
        tapDescription = description
    }

    private func createAggregateDevice() throws {
        let tapUID = try tapID.readString(kAudioTapPropertyUID, label: "Leer el UID del tap")
        let uid = Self.aggregateUIDPrefix + UUID().uuidString

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AlSound \(label)",
            kAudioAggregateDeviceUIDKey: uid,
            // private: este dispositivo solo lo vemos nosotros, no ensucia la lista de dispositivos del usuario.
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputDeviceUID]
            ],
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]

        var id = AudioObjectID.unknown
        try checked("Crear el dispositivo agregado") {
            AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
        }
        guard id.isValid else {
            throw CoreAudioError(status: kAudioHardwareBadObjectError, operation: "Crear el dispositivo agregado")
        }
        aggregateID = id
    }

    private func startIO() throws {
        let tapFormat: AudioStreamBasicDescription = try tapID.read(
            kAudioTapPropertyFormat, label: "Leer el formato de audio del tap"
        )
        let outputFormat = try Self.aggregateOutputFormat(of: aggregateID)

        guard tapFormat.isFloat32, outputFormat.isFloat32 else {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation:
                    "Verificar el formato de los streams (solo se admite float de 32 bits; tap: \(tapFormat.debugSummary), salida: \(outputFormat.debugSummary))"
            )
        }

        let inputOffset = Self.inputBufferOffset(forOutputDeviceUID: outputDeviceUID)

        tapFormatSummary = tapFormat.debugSummary
        outputFormatSummary = outputFormat.debugSummary
        self.inputBufferOffset = inputOffset

        let state = self.state
        let block: AudioDeviceIOBlock = { _, inputData, _, outputData, _ in
            RouteEngine.render(
                input: inputData,
                inputFormat: tapFormat,
                inputBufferOffset: inputOffset,
                output: outputData,
                outputFormat: outputFormat,
                controls: state.controls,
                state: state
            )
        }

        var procID: AudioDeviceIOProcID?
        try checked("Crear el IOProc") {
            AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue, block)
        }
        ioProcID = procID
        if let procID {
            disabledDeviceInputStreams = disableDeviceInputStreams(for: procID)
        }
        try checked("Iniciar el dispositivo agregado") { AudioDeviceStart(aggregateID, procID) }

        watchConfiguration(
            expected: Configuration(
                tap: StreamLayout(tapFormat), output: StreamLayout(outputFormat), inputBufferOffset: inputOffset
            ))
    }

    // MARK: - Cambios de formato

    /// Lo que el IOProc da por fijo al arrancar. Si algo de esto cambia, hay que reconstruir.
    struct StreamLayout: Equatable {
        var sampleRate: Float64
        var channels: UInt32
        var flags: AudioFormatFlags
        var bytesPerFrame: UInt32

        init(_ format: AudioStreamBasicDescription) {
            sampleRate = format.mSampleRate
            channels = format.mChannelsPerFrame
            flags = format.mFormatFlags
            bytesPerFrame = format.mBytesPerFrame
        }
    }

    struct Configuration: Equatable {
        var tap: StreamLayout
        var output: StreamLayout
        var inputBufferOffset: Int
    }

    static func readConfiguration(
        tapID: AudioObjectID, aggregateID: AudioObjectID, outputDeviceUID: String
    ) -> Configuration? {
        guard let tapFormat = try? tapID.read(kAudioTapPropertyFormat, as: AudioStreamBasicDescription.self),
            let outputFormat = try? aggregateOutputFormat(of: aggregateID)
        else { return nil }
        return Configuration(
            tap: StreamLayout(tapFormat),
            output: StreamLayout(outputFormat),
            inputBufferOffset: inputBufferOffset(forOutputDeviceUID: outputDeviceUID)
        )
    }

    /// Los handlers solo usan valores copiados (IDs y la configuración esperada), nunca `self`:
    /// pueden ejecutarse en la cola principal mientras otra cola detiene el motor. Si para entonces
    /// los objetos ya no existen, la lectura falla y no se avisa nada.
    private func watchConfiguration(expected: Configuration) {
        guard let onChange = onConfigurationChange else { return }
        let tapID = tapID
        let aggregateID = aggregateID
        let outputDeviceUID = outputDeviceUID
        let handler = {
            guard
                let current = RouteEngine.readConfiguration(
                    tapID: tapID, aggregateID: aggregateID, outputDeviceUID: outputDeviceUID
                ), current != expected
            else { return }
            onChange()
        }
        let watched: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (tapID, kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal),
            (aggregateID, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput),
            (aggregateID, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput),
        ]
        for (object, selector, scope) in watched {
            if let block = object.addListener(selector, scope: scope, queue: .main, handler: handler) {
                configurationListeners.append((object, selector, scope, block))
            }
        }
    }

    /// Si el dispositivo de salida destino también tiene entrada (interfaz dúplex), su input buffer queda antes que el del tap.
    static func inputBufferOffset(forOutputDeviceUID uid: String) -> Int {
        AudioDevices.objectID(forUID: uid)
            .map { $0.readBufferListCounts(scope: kAudioObjectPropertyScopeInput).buffers } ?? 0
    }

    /// Apaga, para nuestro IOProc, los streams de entrada que aporta el propio dispositivo de salida.
    ///
    /// Si el dispositivo es dúplex (AirPods, auriculares Bluetooth, interfaces USB), el agregado
    /// expone su micrófono antes que el tap. Solo leemos el tap, pero mientras esos streams
    /// estén activos el HAL abre el micrófono: aparece el indicador naranja y, en Bluetooth,
    /// el dispositivo pasa al perfil de llamada (mono, baja calidad).
    ///
    /// Los streams apagados siguen en el AudioBufferList con `mData` NULL, así que
    /// `inputBufferOffset` sigue siendo válido. Si algo falla, se deja todo como estaba:
    /// la ruta funciona igual, solo que con el micrófono abierto.
    /// - Returns: cuántos streams se apagaron.
    private func disableDeviceInputStreams(for procID: AudioDeviceIOProcID) -> Int {
        guard let outputID = AudioDevices.objectID(forUID: outputDeviceUID) else { return 0 }
        let deviceStreams =
            ((try? outputID.readArray(
                kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput, as: AudioObjectID.self
            )) ?? []).count
        let aggregateStreams =
            ((try? aggregateID.readArray(
                kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput, as: AudioObjectID.self
            )) ?? []).count
        // Tiene que quedar al menos el stream del tap encendido.
        guard deviceStreams > 0, aggregateStreams > deviceStreams else { return 0 }

        let flags = (0..<aggregateStreams).map { UInt32($0 < deviceStreams ? 0 : 1) }
        var addr = AudioObjectID.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        let status = Self.withStreamUsage(procID: procID, flags: flags) { pointer, size in
            AudioObjectSetPropertyData(aggregateID, &addr, 0, nil, size, pointer)
        }
        return status == noErr ? deviceStreams : 0
    }

    /// Arma un `AudioHardwareIOProcStreamUsage` de largo variable (el array `mStreamIsOn`
    /// tiene tantos elementos como streams) y se lo pasa a `body` junto con su tamaño.
    static func withStreamUsage<R>(
        procID: AudioDeviceIOProcID,
        flags: [UInt32],
        _ body: (UnsafeRawPointer, UInt32) -> R
    ) -> R {
        let procOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mIOProc)!
        let countOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams)!
        let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = max(
            MemoryLayout<AudioHardwareIOProcStreamUsage>.size,
            flagsOffset + MemoryLayout<UInt32>.stride * flags.count
        )
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        raw.storeBytes(
            of: unsafeBitCast(procID, to: UnsafeMutableRawPointer.self),
            toByteOffset: procOffset, as: UnsafeMutableRawPointer.self
        )
        raw.storeBytes(of: UInt32(flags.count), toByteOffset: countOffset, as: UInt32.self)
        for (index, flag) in flags.enumerated() {
            raw.storeBytes(of: flag, toByteOffset: flagsOffset + index * MemoryLayout<UInt32>.stride, as: UInt32.self)
        }
        return body(UnsafeRawPointer(raw), UInt32(size))
    }

    private static func aggregateOutputFormat(of aggregateID: AudioObjectID) throws -> AudioStreamBasicDescription {
        let streams: [AudioObjectID] = try aggregateID.readArray(
            kAudioDevicePropertyStreams,
            scope: kAudioObjectPropertyScopeOutput,
            label: "Leer los streams de salida del dispositivo agregado"
        )
        guard let first = streams.first else {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation: "Obtener el stream de salida del dispositivo agregado"
            )
        }
        return try first.read(kAudioStreamPropertyVirtualFormat, label: "Leer el formato del stream de salida")
    }

    // MARK: - Render en tiempo real

    /// Corre en el hilo de tiempo real: no se puede reservar memoria, tomar locks ni llamar a Objective-C.
    static func render(
        input: UnsafePointer<AudioBufferList>,
        inputFormat: AudioStreamBasicDescription,
        inputBufferOffset: Int,
        output: UnsafeMutablePointer<AudioBufferList>,
        outputFormat: AudioStreamBasicDescription,
        controls: RouteControls,
        state: RouteSharedState?
    ) {
        let outputList = UnsafeMutableAudioBufferListPointer(output)
        state?.ioProcCalls.wrappingAdd(1, ordering: .relaxed)
        state?.lastOutputBuffers.store(outputList.count, ordering: .relaxed)

        // Primero se limpia la salida, así la parte que no se llene no reproduce restos del ciclo anterior.
        for buffer in outputList {
            if let data = buffer.mData {
                memset(data, 0, Int(buffer.mDataByteSize))
            }
        }
        let inputList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        state?.lastInputBuffers.store(inputList.count, ordering: .relaxed)
        let inputChannels = max(1, Int(inputFormat.mChannelsPerFrame))
        let outputChannels = max(1, Int(outputFormat.mChannelsPerFrame))
        let inputNonInterleaved = inputFormat.isNonInterleaved
        let outputNonInterleaved = outputFormat.isNonInterleaved

        let inputBuffersNeeded = inputNonInterleaved ? inputChannels : 1
        guard inputList.count >= inputBufferOffset + inputBuffersNeeded,
            outputList.count >= (outputNonInterleaved ? outputChannels : 1),
            inputFormat.mBytesPerFrame > 0, outputFormat.mBytesPerFrame > 0
        else {
            state?.bailReason.store(2, ordering: .relaxed)
            return
        }

        let inputFrames = Int(inputList[inputBufferOffset].mDataByteSize) / Int(inputFormat.mBytesPerFrame)
        let outputFrames = Int(outputList[0].mDataByteSize) / Int(outputFormat.mBytesPerFrame)
        let frames = min(inputFrames, outputFrames)
        state?.lastInputFrames.store(inputFrames, ordering: .relaxed)
        state?.lastOutputFrames.store(outputFrames, ordering: .relaxed)
        guard frames > 0 else {
            state?.bailReason.store(3, ordering: .relaxed)
            return
        }
        state?.bailReason.store(0, ordering: .relaxed)

        let volume = controls.volume
        let balance = controls.balance

        @inline(__always)
        func readSample(channel: Int, frame: Int) -> Float32 {
            if inputNonInterleaved {
                guard let data = inputList[inputBufferOffset + channel].mData else { return 0 }
                return data.assumingMemoryBound(to: Float32.self)[frame]
            } else {
                guard let data = inputList[inputBufferOffset].mData else { return 0 }
                return data.assumingMemoryBound(to: Float32.self)[frame * inputChannels + channel]
            }
        }

        @inline(__always)
        func writeSample(_ value: Float32, channel: Int, frame: Int) {
            if outputNonInterleaved {
                guard let data = outputList[channel].mData else { return }
                data.assumingMemoryBound(to: Float32.self)[frame] = value
            } else {
                guard let data = outputList[0].mData else { return }
                data.assumingMemoryBound(to: Float32.self)[frame * outputChannels + channel] = value
            }
        }

        var peak: (Float32, Float32) = (0, 0)
        if controls.diagnosticsEnabled {
            var rawPeak: Float32 = 0
            for channel in 0..<inputChannels {
                for frame in 0..<frames {
                    let magnitude = abs(readSample(channel: channel, frame: frame))
                    if magnitude > rawPeak { rawPeak = magnitude }
                }
            }
            state?.rawInputPeak.storeFloat(rawPeak)
        }

        guard !controls.muted, controls.volume > 0 else {
            state?.meterLeft.storeFloat(0)
            state?.meterRight.storeFloat(0)
            state?.bailReason.store(1, ordering: .relaxed)
            return
        }

        // Una salida mono recibe la mezcla L+R; si no, se perdería todo lo que va solo por la derecha.
        let downmixToMono = outputChannels == 1 && inputChannels >= 2

        for channel in 0..<outputChannels {
            // Si hay más canales de salida que de entrada, se mapean en forma cíclica (por ejemplo, una fuente estéreo hacia una interfaz de 4 canales).
            let sourceChannel = channel % inputChannels
            var gain = volume
            // El balance izquierda/derecha solo afecta a los dos primeros canales (en mono no hay lados que balancear).
            if outputChannels >= 2 {
                if channel == 0, balance > 0 { gain *= (1 - balance) }
                if channel == 1, balance < 0 { gain *= (1 + balance) }
            }

            var channelPeak: Float32 = 0
            for frame in 0..<frames {
                let sample =
                    downmixToMono
                    ? (readSample(channel: 0, frame: frame) + readSample(channel: 1, frame: frame)) * 0.5
                    : readSample(channel: sourceChannel, frame: frame)
                let value = sample * gain
                // El pico se mide con el valor «antes» del recorte, así el vúmetro puede mostrar que realmente hubo saturación.
                let magnitude = abs(value)
                if magnitude > channelPeak { channelPeak = magnitude }
                // El volumen no pasa de 1, pero el tap puede entregar muestras fuera de ±1.0;
                // si llegan así al driver, cada uno las trata distinto. Se recortan acá para
                // que el resultado sea predecible.
                writeSample(max(-1, min(1, value)), channel: channel, frame: frame)
            }
            if channel == 0 { peak.0 = channelPeak }
            if channel == 1 { peak.1 = channelPeak }
        }

        if outputChannels == 1 { peak.1 = peak.0 }
        state?.meterLeft.storeFloat(peak.0)
        state?.meterRight.storeFloat(peak.1)
    }

    // MARK: - Limpieza

    /// Si la app terminó de forma anormal alguna vez, elimina los dispositivos aggregate que quedaron.
    public static func cleanupOrphanedAggregates() {
        let ids: [AudioObjectID] = (try? AudioObjectID.system.readArray(kAudioHardwarePropertyDevices)) ?? []
        for id in ids {
            guard let uid = try? id.readString(kAudioDevicePropertyDeviceUID),
                uid.hasPrefix(aggregateUIDPrefix)
            else { continue }
            AudioHardwareDestroyAggregateDevice(id)
        }
    }
}

extension AudioStreamBasicDescription {
    var isFloat32: Bool {
        mFormatID == kAudioFormatLinearPCM
            && (mFormatFlags & kAudioFormatFlagIsFloat) != 0
            && mBitsPerChannel == 32
    }

    var isNonInterleaved: Bool {
        (mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
    }

    var debugSummary: String {
        "\(Int(mSampleRate))Hz \(mChannelsPerFrame)ch \(mBitsPerChannel)bit"
            + (isNonInterleaved ? " non-interleaved" : " interleaved")
    }
}
