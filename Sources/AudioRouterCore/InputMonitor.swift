import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Abre un dispositivo de entrada y mide su nivel de forma continua.
///
/// Sirve sobre todo para verificar las fuentes virtuales: el mezclador escribe audio en la salida de «AlSound Fuente N»
/// y esta clase lo vuelve a leer desde la entrada del mismo dispositivo, lo que prueba que el loopback realmente funciona.
/// Para un usuario común es, simplemente, un medidor de nivel de entrada.
public final class InputMonitor {
    /// Lo escribe el IOProc y lo lee quien consulta; atómico para no leer valores a medio escribir.
    private final class Levels: Sendable {
        let left = Atomic<UInt32>(0)
        let right = Atomic<UInt32>(0)
        let ioProcCalls = Atomic<Int>(0)
    }

    public let deviceUID: String
    private var deviceID = AudioObjectID.unknown
    private var ioProcID: AudioDeviceIOProcID?
    private let levels = Levels()
    private let ioQueue: DispatchQueue

    public init(deviceUID: String) {
        self.deviceUID = deviceUID
        ioQueue = DispatchQueue(label: "com.tecalediaz.alsound.monitor", qos: .userInitiated)
    }

    deinit {
        stop()
    }

    public var isRunning: Bool { ioProcID != nil }

    public var currentLevels: (left: Float, right: Float) {
        (Float(levels.left.loadFloat()), Float(levels.right.loadFloat()))
    }

    public var ioProcCalls: Int { levels.ioProcCalls.load(ordering: .relaxed) }

    public func start() throws {
        guard !isRunning else { return }
        guard let id = AudioDevices.objectID(forUID: deviceUID) else {
            throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "Buscar el dispositivo \(deviceUID)")
        }
        deviceID = id

        let streams: [AudioObjectID] = try deviceID.readArray(
            kAudioDevicePropertyStreams,
            scope: kAudioObjectPropertyScopeInput,
            label: "Leer los streams de entrada"
        )
        guard let first = streams.first else {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation: "«\(deviceUID)» no tiene streams de entrada"
            )
        }
        let format: AudioStreamBasicDescription = try first.read(
            kAudioStreamPropertyVirtualFormat, label: "Leer el formato de entrada"
        )
        guard format.isFloat32, format.mBytesPerFrame > 0 else {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation: "Solo se admite entrada float de 32 bits (formato real: \(format.debugSummary))"
            )
        }

        let levels = self.levels
        let block: AudioDeviceIOBlock = { _, inputData, _, _, _ in
            levels.ioProcCalls.wrappingAdd(1, ordering: .relaxed)
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            guard list.count > 0 else { return }

            let channels = max(1, Int(format.mChannelsPerFrame))
            let nonInterleaved = format.isNonInterleaved
            let frames = Int(list[0].mDataByteSize) / Int(format.mBytesPerFrame)
            guard frames > 0 else { return }

            var peakLeft: Float32 = 0
            var peakRight: Float32 = 0

            for channel in 0..<min(2, channels) {
                let buffer = nonInterleaved ? list[min(channel, list.count - 1)] : list[0]
                guard let raw = buffer.mData else { continue }
                let samples = raw.assumingMemoryBound(to: Float32.self)
                let stride = nonInterleaved ? 1 : channels
                let start = nonInterleaved ? 0 : channel

                var peak: Float32 = 0
                for frame in 0..<frames {
                    let magnitude = abs(samples[start + frame * stride])
                    if magnitude > peak { peak = magnitude }
                }
                if channel == 0 { peakLeft = peak }
                if channel == 1 { peakRight = peak }
            }

            levels.left.storeFloat(peakLeft)
            levels.right.storeFloat(channels == 1 ? peakLeft : peakRight)
        }

        var procID: AudioDeviceIOProcID?
        try checked("Crear el IOProc de monitoreo") {
            AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, ioQueue, block)
        }
        ioProcID = procID
        do {
            try checked("Iniciar el monitoreo") { AudioDeviceStart(deviceID, procID) }
        } catch {
            // Sin esto quedaría un IOProc creado y `isRunning` en true sin estar midiendo.
            stop()
            throw error
        }
    }

    public func stop() {
        if let ioProcID {
            AudioDeviceStop(deviceID, ioProcID)
            AudioDeviceDestroyIOProcID(deviceID, ioProcID)
            self.ioProcID = nil
        }
        deviceID = .unknown
    }
}
