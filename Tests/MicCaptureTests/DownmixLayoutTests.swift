import AudioToolbox
import AVFAudio
import XCTest
@testable import MicCapture

final class DownmixLayoutTests: XCTestCase {
    private let sampleRate = 48_000.0

    func testMonoPassesThroughUnchanged() throws {
        let samples: [Float] = [0.25, -0.5, 1, 0, -1]
        let buffer = try floatBuffer([samples], interleaved: false)

        XCTAssertEqual(try Downmix.mono(from: buffer), samples)
    }

    func testStereoAveragesEachFrameInBothLayouts() throws {
        let left: [Float] = [1, 0.5, -1, 0.25]
        let right: [Float] = [0, 0.5, 1, -0.75]
        for interleaved in [false, true] {
            let buffer = try floatBuffer([left, right], interleaved: interleaved)
            let layout = try Downmix.layout(
                of: UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList),
                format: buffer.format.streamDescription.pointee)
            XCTAssertEqual(layout, Downmix.Layout(frames: left.count, channels: 2, planar: !interleaved))

            XCTAssertEqual(try Downmix.mono(from: buffer), [0.5, 0.5, 0, -0.25], "interleaved: \(interleaved)")
        }
    }

    func testEveryChannelCountsEquallyBeyondStereo() throws {
        var interleaved: [Float] = [0.75, 0, 0.75, 0, 0.75, 0.75]
        let frameBytes = UInt32(3 * MemoryLayout<Float>.size)
        let format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: frameBytes, mFramesPerPacket: 1, mBytesPerFrame: frameBytes,
            mChannelsPerFrame: 3, mBitsPerChannel: 32, mReserved: 0)

        let mono = try interleaved.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 3, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            return try withUnsafePointer(to: &list) { try Downmix.mono(fromBufferList: $0, format: format) }
        }

        XCTAssertEqual(mono, [0.5, 0.5])
    }

    func testAnEmptyBufferIsNoSamplesAndAdmitsNothing() throws {
        let buffer = try floatBuffer([[], []], interleaved: false)
        var admitted: [Int] = []

        let mono = try Downmix.mono(from: buffer) { admitted.append($0) }

        XCTAssertEqual(mono, [])
        XCTAssertEqual(admitted, [])
    }

    func testFramesAreAdmittedOncePerBufferBeforeAnySampleIsCopied() throws {
        let buffer = try floatBuffer([[0.1, 0.2, 0.3], [0.1, 0.2, 0.3]], interleaved: false)
        var admitted: [Int] = []

        _ = try Downmix.mono(from: buffer) { admitted.append($0) }

        XCTAssertEqual(admitted, [3])
    }

    func testSampleFormatsOtherThanNativeFloat32AreUnsupported() throws {
        for common in [AVAudioCommonFormat.pcmFormatInt16, .pcmFormatInt32, .pcmFormatFloat64] {
            let format = try XCTUnwrap(AVAudioFormat(
                commonFormat: common, sampleRate: sampleRate, channels: 2, interleaved: false))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
            buffer.frameLength = 4

            XCTAssertThrowsError(try Downmix.mono(from: buffer), "\(common.rawValue)") { error in
                guard case AudioCaptureError.unsupportedFormat = error else {
                    return XCTFail("\(common.rawValue): \(error)")
                }
            }
        }
    }

    func testABufferListThatDisagreesWithItsFormatIsUnsupported() throws {
        // One plane where the planar stereo format declares two.
        let mono = try floatBuffer([[0.5, 0.5]], interleaved: false)
        let stereo = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false))

        XCTAssertThrowsError(
            try Downmix.mono(fromBufferList: mono.audioBufferList, format: stereo.streamDescription.pointee)
        ) { error in
            guard case AudioCaptureError.unsupportedFormat = error else { return XCTFail("\(error)") }
        }
    }

    func testDeclaredBytesWithoutDataAreUnavailableInputAndNotSilence() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let declaredBytes = UInt32(4 * MemoryLayout<Float>.size)
        var list = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: declaredBytes, mData: nil))

        XCTAssertThrowsError(
            try withUnsafePointer(to: &list) {
                try Downmix.mono(fromBufferList: $0, format: format.streamDescription.pointee)
            }
        ) { error in
            guard case Downmix.InputError.unavailable = error else { return XCTFail("\(error)") }
        }
    }

    /// One array per channel; interleaved buffers keep every channel in the first plane.
    private func floatBuffer(_ channels: [[Float]], interleaved: Bool) throws -> AVAudioPCMBuffer {
        let frames = channels[0].count
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels.count), interleaved: interleaved))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(max(frames, 1))))
        buffer.frameLength = AVAudioFrameCount(frames)
        let planes = try XCTUnwrap(buffer.floatChannelData)
        for (channel, samples) in channels.enumerated() {
            for (frame, sample) in samples.enumerated() {
                if interleaved {
                    planes[0][frame * channels.count + channel] = sample
                } else {
                    planes[channel][frame] = sample
                }
            }
        }
        return buffer
    }
}
