import CoreAudio
import Synchronization
import XCTest

@testable import AudioRouterCore

final class RenderTests: XCTestCase {
    private func floatFormat(channels: UInt32) -> AudioStreamBasicDescription {
        let bytesPerFrame = 4 * channels
        return AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
    }

    /// Renderiza muestras intercaladas a través del IOProc real y devuelve la salida.
    private func render(
        _ input: [Float32],
        inputChannels: UInt32,
        outputChannels: UInt32,
        balance: Float32 = 0
    ) -> [Float32] {
        let frames = input.count / Int(inputChannels)
        var inputSamples = input
        var output = [Float32](repeating: 99, count: frames * Int(outputChannels))
        let controls = RouteControls(balance: balance)

        inputSamples.withUnsafeMutableBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                var inputList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: inputChannels,
                        mDataByteSize: UInt32(inBytes.count),
                        mData: inBytes.baseAddress
                    )
                )
                var outputList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: outputChannels,
                        mDataByteSize: UInt32(outBytes.count),
                        mData: outBytes.baseAddress
                    )
                )
                RouteEngine.render(
                    input: &inputList,
                    inputFormat: floatFormat(channels: inputChannels),
                    inputBufferOffset: 0,
                    output: &outputList,
                    outputFormat: floatFormat(channels: outputChannels),
                    controls: controls,
                    state: nil
                )
            }
        }
        return output
    }

    func testStereoSourceIsDownmixedIntoMonoOutput() {
        // Frames (L, R): sonido solo a la derecha y sonido centrado.
        let output = render([0, 0.4, 0.2, 0.2], inputChannels: 2, outputChannels: 1)
        XCTAssertEqual(output, [0.2, 0.2])
    }

    func testBalanceDoesNotAttenuateMonoOutput() {
        let output = render([0.2, 0.2], inputChannels: 2, outputChannels: 1, balance: 1)
        XCTAssertEqual(output, [0.2])
    }

    func testStereoToStereoIsUnchangedAtDefaultSettings() {
        let input: [Float32] = [0.1, -0.3, 0.5, 0.25]
        XCTAssertEqual(render(input, inputChannels: 2, outputChannels: 2), input)
    }

    func testBalanceAttenuatesTheOppositeStereoChannel() {
        let output = render([0.4, 0.4], inputChannels: 2, outputChannels: 2, balance: 0.5)
        XCTAssertEqual(output, [0.2, 0.4])
    }
}

final class StreamUsageTests: XCTestCase {
    func testStreamUsageLayoutListsEveryStream() {
        let procID: AudioDeviceIOProcID = { _, _, _, _, _, _, _ in noErr }
        let flags: [UInt32] = [0, 0, 1]
        let countOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams)!
        let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!

        RouteEngine.withStreamUsage(procID: procID, flags: flags) { pointer, size in
            XCTAssertEqual(Int(size), flagsOffset + 4 * flags.count)
            XCTAssertEqual(
                pointer.load(as: UnsafeMutableRawPointer.self),
                unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
            )
            XCTAssertEqual(pointer.load(fromByteOffset: countOffset, as: UInt32.self), 3)
            let stored = (0..<flags.count).map {
                pointer.load(fromByteOffset: flagsOffset + $0 * 4, as: UInt32.self)
            }
            XCTAssertEqual(stored, flags)
        }
    }
}

final class PersistenceAndErrorTests: XCTestCase {
    func testProcessScopedKeysAreNeverPersisted() {
        let settings: [String: RouteSettings] = [
            "com.apple.Music": RouteSettings(volume: 0.5),
            "pid:4242": RouteSettings(muted: true),
            "com.example.Default": RouteSettings(),
        ]
        XCTAssertEqual(Array(RouterManager.persistableSettings(settings).keys), ["com.apple.Music"])
    }

    func testRouteErrorKeepsOnlyTheCoreAudioCode() {
        let coreAudio = RouteError(CoreAudioError(status: kAudioHardwareIllegalOperationError, operation: "x"))
        XCTAssertEqual(coreAudio.code, "'nope'")

        let other = RouteError(NSError(domain: "test", code: 1))
        XCTAssertNil(other.code)
    }
}

final class RouteSharedStateTests: XCTestCase {
    func testEngineControlsAreClampedAndVisibleToTheIOProc() {
        let engine = RouteEngine(label: "test", processObjectIDs: [], outputDeviceUID: "none")
        engine.volume = 1.5
        engine.balance = -2
        engine.isMuted = true
        XCTAssertEqual(engine.volume, 1)
        XCTAssertEqual(engine.balance, -1)
        XCTAssertTrue(engine.isMuted)
    }

    func testRenderPublishesMetersThroughSharedState() {
        let state = RouteSharedState()
        var input: [Float32] = [0.5, -0.25]
        var output: [Float32] = [0, 0]
        let format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        input.withUnsafeMutableBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                var inputList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2, mDataByteSize: UInt32(inBytes.count), mData: inBytes.baseAddress))
                var outputList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2, mDataByteSize: UInt32(outBytes.count), mData: outBytes.baseAddress))
                RouteEngine.render(
                    input: &inputList, inputFormat: format, inputBufferOffset: 0,
                    output: &outputList, outputFormat: format,
                    controls: state.controls, state: state
                )
            }
        }
        XCTAssertEqual(state.meterLeft.loadFloat(), 0.5)
        XCTAssertEqual(state.meterRight.loadFloat(), 0.25)
        XCTAssertEqual(state.ioProcCalls.load(ordering: .relaxed), 1)
        XCTAssertEqual(state.bailReason.load(ordering: .relaxed), 0)
    }
}

final class ConfigurationTests: XCTestCase {
    func testLayoutChangeIsDetected() {
        var format = AudioStreamBasicDescription()
        format.mSampleRate = 48_000
        format.mChannelsPerFrame = 2
        format.mBytesPerFrame = 8
        let stereo = RouteEngine.StreamLayout(format)
        format.mChannelsPerFrame = 1
        format.mBytesPerFrame = 4
        let mono = RouteEngine.StreamLayout(format)

        let before = RouteEngine.Configuration(tap: stereo, output: stereo, inputBufferOffset: 0)
        XCTAssertEqual(before, RouteEngine.Configuration(tap: stereo, output: stereo, inputBufferOffset: 0))
        XCTAssertNotEqual(before, RouteEngine.Configuration(tap: stereo, output: mono, inputBufferOffset: 0))
        XCTAssertNotEqual(before, RouteEngine.Configuration(tap: stereo, output: stereo, inputBufferOffset: 1))
    }
}

final class DeviceLookupTests: XCTestCase {
    /// Usa el HAL real; en máquinas sin salida de audio (como el runner de CI) se omite.
    func testObjectIDForUIDMatchesEnumeration() throws {
        guard let device = AudioDevices.defaultOutput() else {
            throw XCTSkip("No hay dispositivo de salida")
        }
        XCTAssertEqual(AudioDevices.objectID(forUID: device.uid), device.id)
        XCTAssertNil(AudioDevices.objectID(forUID: "com.tecalediaz.alsound.no-existe"))
    }
}
