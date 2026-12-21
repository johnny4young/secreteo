import AVFoundation
import Foundation
import LiveSpeech
import LocalModelStore
import os
import SpeechCore
import XCTest

@testable import DictationSession

/// Local real-engine verification for Hold Space to Mute against an isolated scratch model store.
/// Skipped unless `SECRETEO_SPACE_MUTE_REAL_ENGINE_MODELS` points at a non-Library scratch directory
/// in a Release build.
final class DictationSpaceMuteRealEngineTests: XCTestCase {
    private struct SynthesizedFixture {
        let chunks: [AudioChunk]
        let expectedFinalSampleCount: Int
    }

    private struct AppleSpeechCheck {
        let engine: SpeechAnalyzerLiveEngine
        let fixture: SynthesizedFixture
        let language: String
        let expectedBefore: Set<String>
        let expectedAfter: Set<String>
    }

    func testRealEnginesAcrossTenSecondMutedHoldWithoutAutoStopOrHallucination() async throws {
        guard let modelsPath = ProcessInfo.processInfo.environment["SECRETEO_SPACE_MUTE_REAL_ENGINE_MODELS"],
              !modelsPath.isEmpty
        else {
            throw XCTSkip("set SECRETEO_SPACE_MUTE_REAL_ENGINE_MODELS to run local real-engine mute verification")
        }
        #if DEBUG
        throw XCTSkip("real-engine verification requires Release configuration")
        #else
        let modelsURL = URL(fileURLWithPath: modelsPath, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let userLibraryPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        guard modelsURL.path != userLibraryPath,
              !modelsURL.path.hasPrefix(userLibraryPath + "/")
        else {
            XCTFail("real-engine tests must use an isolated scratch directory, never user Library")
            return
        }

        let scratchAudioDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("secreteo-space-mute-audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchAudioDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchAudioDir) }

        let fixture = try makeSynthesizedFixture(
            firstPhrase: "Hello team",
            secondPhrase: "ship the release",
            voice: nil,
            directory: scratchAudioDir)

        let store = try LocalModelStore(
            location: .directory(modelsURL),
            consumer: StoreConsumer(
                bundleID: "com.example.secreteo-space-mute-tests",
                displayName: "Secreteo space mute tests"))
        _ = try await store.ensureAvailable(ModelCatalog.parakeetTdtV3)
        _ = try await store.ensureAvailable(ModelCatalog.sileroVAD)

        try await verifyParakeetAndPauseDetector(fixture: fixture, store: store)
        let appleSpeechStatus = try await verifyAppleSpeechIfInstalled(
            englishFixture: fixture,
            scratchAudioDir: scratchAudioDir)
        if let receiptPath = ProcessInfo.processInfo.environment["SECRETEO_SPACE_MUTE_APPLE_SPEECH_STATUS"] {
            try? Data(appleSpeechStatus.utf8).write(to: URL(fileURLWithPath: receiptPath))
        }
        #endif
    }

    #if !DEBUG
    private func verifyParakeetAndPauseDetector(
        fixture: SynthesizedFixture,
        store: LocalModelStore
    ) async throws {
        let parakeet = try await ParakeetEngine.load(from: store)
        let sileroModel = try await SileroVoiceActivityModel.load(from: store)
        let pauses = OSAllocatedUnfairLock(initialState: 0)
        let processedUnmuted = OSAllocatedUnfairLock(initialState: 0)
        let expectedUnmutedCount = fixture.chunks.filter { !$0.isMuted }.count
        let pauseDetector = DictationPauseDetector(
            pause: 1.5,
            load: {
                let detector = sileroModel.makeDetector(channel: .microphone)
                return { chunk in
                    let heard = DictationAutoStop.heard(in: try await detector.process(chunk))
                    processedUnmuted.withLock { $0 += 1 }
                    return heard
                }
            },
            onPause: { pauses.withLock { $0 += 1 } })
        defer { pauseDetector.cancel() }
        pauseDetector.arm()

        let finalBuffer = DictationFinalAudioBuffer(maximumSeconds: 45)
        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        let hints = TranscriptionHints(language: "en", allowedLanguages: ["en", "es"])
        let feedTask = Task {
            for chunk in fixture.chunks {
                pauseDetector.offer(chunk)
                finalBuffer.offer(chunk)
                continuation.yield(chunk)
            }
            continuation.finish()
        }

        var liveProjection = DictationTranscriptProjection()
        for try await segment in parakeet.transcribe(stream, hints: hints) {
            _ = liveProjection.apply(segment)
        }
        await feedTask.value
        let deadline = ContinuousClock.now + .seconds(15)
        while !processedUnmuted.withLock({ $0 == expectedUnmutedCount }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(
            processedUnmuted.withLock { $0 },
            expectedUnmutedCount,
            "pause detector must drain unmuted chunks")

        XCTAssertEqual(pauses.withLock { $0 }, 0, "10 s of muted chunks must never trigger 1.5 s auto-stop")
        let finalSamples = try XCTUnwrap(finalBuffer.takeSamples())
        XCTAssertEqual(finalSamples.count, fixture.expectedFinalSampleCount)
        XCTAssertLessThan(finalSamples.count, 15 * Int(DictationFinalAudioBuffer.targetSampleRate))

        assertExpectedSpeechWords(
            in: liveProjection.finalText,
            expectedBefore: ["hello", "team"],
            expectedAfter: ["ship", "release"],
            maxWords: 8,
            label: "live Parakeet")
        let rawBatchText = try await parakeet.transcribeFinalSamples(finalSamples, hints: hints)
        let batchText = try XCTUnwrap(rawBatchText)
        assertExpectedSpeechWords(
            in: batchText,
            expectedBefore: ["hello", "team"],
            expectedAfter: ["ship", "release"],
            maxWords: 8,
            label: "batch Parakeet")
    }

    private func verifyAppleSpeechIfInstalled(
        englishFixture: SynthesizedFixture,
        scratchAudioDir: URL
    ) async throws -> String {
        guard #available(macOS 26, *) else { return "unsupported-os" }
        let selected: AppleSpeechCheck
        if let enEngine = try? await SpeechAnalyzerLiveEngine.acquireInstalled(language: "en") {
            selected = AppleSpeechCheck(
                engine: enEngine,
                fixture: englishFixture,
                language: "en",
                expectedBefore: ["hello", "team"],
                expectedAfter: ["ship", "release"])
        } else if let esEngine = try? await SpeechAnalyzerLiveEngine.acquireInstalled(language: "es") {
            let esFixture = try makeSynthesizedFixture(
                firstPhrase: "Hola equipo",
                secondPhrase: "publica la nota",
                voice: "Paulina",
                directory: scratchAudioDir)
            selected = AppleSpeechCheck(
                engine: esEngine,
                fixture: esFixture,
                language: "es",
                expectedBefore: ["hola", "equipo"],
                expectedAfter: ["publica", "nota"])
        } else {
            return "not-installed-on-host"
        }

        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        let feedTask = Task {
            for chunk in selected.fixture.chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        var appleProjection = DictationTranscriptProjection()
        for try await segment in selected.engine.transcribe(
            stream,
            hints: TranscriptionHints(language: selected.language)
        ) {
            _ = appleProjection.apply(segment)
        }
        await feedTask.value

        assertExpectedSpeechWords(
            in: appleProjection.finalText,
            expectedBefore: selected.expectedBefore,
            expectedAfter: selected.expectedAfter,
            maxWords: 10,
            label: "Apple Speech (\(selected.language))")
        return "verified-\(selected.language)"
    }

    private func assertExpectedSpeechWords(
        in text: String,
        expectedBefore: Set<String>,
        expectedAfter: Set<String>,
        maxWords: Int,
        label: String
    ) {
        let words = normalizedWords(in: text)
        let unique = Set(words)
        XCTAssertFalse(unique.isDisjoint(with: expectedBefore), "\(label) missed pre-mute speech (count=\(words.count))")
        XCTAssertFalse(unique.isDisjoint(with: expectedAfter), "\(label) missed post-mute speech (count=\(words.count))")
        XCTAssertLessThanOrEqual(words.count, maxWords, "\(label) hallucinated words in muted span (count=\(words.count))")
    }

    private func makeSynthesizedFixture(
        firstPhrase: String,
        secondPhrase: String,
        voice: String?,
        directory: URL
    ) throws -> SynthesizedFixture {
        let firstSamples = try synthesize16kHzSamples(text: firstPhrase, voice: voice, directory: directory)
        let secondSamples = try synthesize16kHzSamples(text: secondPhrase, voice: voice, directory: directory)

        let sampleRate = 16_000.0
        let chunkFrames = 1_600
        var chunks: [AudioChunk] = []
        var timestamp = 0.0

        func appendSamples(_ samples: [Float], isMuted: Bool) {
            for start in stride(from: 0, to: samples.count, by: chunkFrames) {
                let end = min(start + chunkFrames, samples.count)
                let slice = Array(samples[start..<end])
                chunks.append(
                    AudioChunk(
                        channel: .microphone,
                        samples: slice,
                        sampleRate: sampleRate,
                        timestamp: timestamp,
                        isMuted: isMuted))
                timestamp += Double(slice.count) / sampleRate
            }
        }

        let leadIn = [Float](repeating: 0, count: 2 * chunkFrames)
        let tenSecondsMuted = [Float](repeating: 0, count: 100 * chunkFrames)
        let trailingSilence = [Float](repeating: 0, count: 6 * chunkFrames)

        appendSamples(leadIn, isMuted: false)
        appendSamples(firstSamples, isMuted: false)
        appendSamples(tenSecondsMuted, isMuted: true)
        appendSamples(secondSamples, isMuted: false)
        appendSamples(trailingSilence, isMuted: false)

        let expectedFinalSampleCount =
            leadIn.count
            + firstSamples.count
            + DictationFinalAudioBuffer.mutedBridgeSamples
            + secondSamples.count
            + trailingSilence.count
        return SynthesizedFixture(chunks: chunks, expectedFinalSampleCount: expectedFinalSampleCount)
    }

    private func synthesize16kHzSamples(
        text: String,
        voice: String?,
        directory: URL
    ) throws -> [Float] {
        let outputURL = directory.appendingPathComponent("say-\(UUID().uuidString).aiff")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        var arguments = ["-o", outputURL.path]
        if let voice {
            arguments.append(contentsOf: ["-v", voice])
        }
        arguments.append(text)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "/usr/bin/say failed")

        let file = try AVAudioFile(forReading: outputURL)
        let format = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        try file.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        let rawSamples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        var resampler = StreamingLinearResampler()
        return try resampler.resample(
            rawSamples,
            from: format.sampleRate,
            to: 16_000.0,
            maximumOutputSamples: Int(Double(rawSamples.count) * (16_000.0 / format.sampleRate)) + 1_024)
    }

    private func normalizedWords(in text: String) -> [String] {
        text.lowercased()
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
    #endif
}
