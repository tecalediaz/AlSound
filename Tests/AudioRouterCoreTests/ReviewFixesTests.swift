import CoreAudio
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
        var parameters = RouteParameters()
        parameters.balance = balance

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
                    parameters: parameters,
                    parametersStorage: nil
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
