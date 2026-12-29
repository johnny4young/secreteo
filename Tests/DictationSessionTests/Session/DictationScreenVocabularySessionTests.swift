import DictationKit
import Foundation
import LiveSpeech
import SpeechCore
import Testing

@testable import DictationSession

@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct DictationScreenVocabularySessionTests {
    private final class PolishRecorder {
        var vocabularies: [[String]] = []
    }

    private func dictate(
        _ harness: DictationControllerHarness, _ dependencies: DictationSessionDependencies
    ) async throws {
        harness.controller.toggle(using: dependencies)
        try await eventually { harness.controller.partialText == harness.text }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: dependencies)
    }

    @Test
    func treeWalkSkipsSecureFieldsEditableValuesAndRespectsBounds() {
        let secureChild = DictationScreenVocabularyReader.SyntheticNode(
            role: "AXStaticText", value: "SecretTokenValue")
        let secureField = DictationScreenVocabularyReader.SyntheticNode(
            role: "AXTextField", subrole: "AXSecureTextField", title: "SuperSecretName",
            value: "MyPassword123", children: [secureChild])
        let editableChild = DictationScreenVocabularyReader.SyntheticNode(
            role: "AXStaticText", value: "DraftBodySecret")
        let editableBody = DictationScreenVocabularyReader.SyntheticNode(
            role: "AXTextArea", title: "EditorPane", value: "PrivateBodyIdentifier",
            children: [editableChild])
        let contentEditable = DictationScreenVocabularyReader.SyntheticNode(
            role: "AXGroup", isEditable: true,
            children: [.init(role: "AXStaticText", value: "ContentEditableDraft")])
        let webArea = DictationScreenVocabularyReader.SyntheticNode(
            role: "AXWebArea",
            children: [.init(role: "AXStaticText", value: "EmailMessageBody")])
        let heading = DictationScreenVocabularyReader.SyntheticNode(
            role: "AXHeading", title: "PR #190 · FastAPI OAuth")
        let label = DictationScreenVocabularyReader.SyntheticNode(
            role: "AXStaticText", value: "PostgreSQL · session_token")
        let root = DictationScreenVocabularyReader.SyntheticNode(
            role: "AXWindow", title: "secreteo — DictationController.swift",
            document: "file:///Volumes/Workspace/dev/secreteo/DictationController.swift",
            children: [secureField, editableBody, contentEditable, webArea, heading, label])

        let snippets = DictationScreenVocabularyReader.collectSnippets(from: root)
        let combined = snippets.joined(separator: " | ")

        #expect(combined.contains("DictationController.swift"))
        #expect(combined.contains("FastAPI OAuth"))
        #expect(combined.contains("PostgreSQL"))
        #expect(!combined.contains("SecretTokenValue"))
        #expect(!combined.contains("SuperSecretName"))
        #expect(!combined.contains("MyPassword123"))
        #expect(!combined.contains("PrivateBodyIdentifier"))
        #expect(!combined.contains("DraftBodySecret"))
        #expect(!combined.contains("ContentEditableDraft"))
        #expect(!combined.contains("EmailMessageBody"))

        // Refuses Secreteo's own process ID immediately.
        #expect(DictationScreenVocabularyReader.readTerms(processID: 42, ownProcessID: 42).isEmpty)
        #expect(DictationScreenVocabularyReader.readTerms(processID: 0, ownProcessID: 42).isEmpty)
    }

    @Test
    func ephemeralScreenTermsFeedCleanAndPolishForOneSessionOnlyWithoutPersisting() async throws {
        let harness = DictationControllerHarness(text: "deploy fastapi on postgre sql")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set("Fastapi", forKey: DictationController.vocabularyKey)
        harness.set(true, forKey: DictationScreenVocabularyReader.defaultsKey)

        let recorder = PolishRecorder()
        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in
            CapturedDictationDestination(name: "Editor", processID: 777, canRetry: true) { text in
                harness?.insertions.append(text)
                return .verified
            }
        }
        deps.readScreenVocabulary = { _ in ["FastAPI", "PostgreSQL", "session_token"] }
        deps.polishDictation = { text, _, vocabulary, _, _ in
            recorder.vocabularies.append(vocabulary)
            return .polished(text + ".")
        }

        try await dictate(harness, deps)
        try await eventually { harness.insertions.count == 1 }

        // Personal vocabulary ("Fastapi") wins over screen ("FastAPI"); screen adds "PostgreSQL" and "session_token".
        #expect(harness.insertions == ["deploy Fastapi on PostgreSQL."])
        #expect(recorder.vocabularies == [["Fastapi", "PostgreSQL", "session_token"]])
        #expect(harness.controller.textPolicy.ephemeralVocabulary.isEmpty)
        #expect(harness.defaults.string(forKey: DictationController.vocabularyKey) == "Fastapi")

        // Next session with an empty window sees zero leftover screen terms.
        var secondDeps = deps
        secondDeps.readScreenVocabulary = { _ in [] }
        try await dictate(harness, secondDeps)
        try await eventually { harness.insertions.count == 2 }

        #expect(harness.insertions[1] == "deploy Fastapi on postgre sql.")
        #expect(recorder.vocabularies.last == ["Fastapi"])
    }

    @Test
    func literalModeSkipsReadAndHungReaderNeverBlocksDeliveryPastBudget() async throws {
        let literalHarness = DictationControllerHarness(text: "deploy postgre sql")
        defer { literalHarness.controller.cancel() }
        literalHarness.set(DictationTextMode.literal.rawValue, forKey: DictationTextPreferences.modeKey)
        literalHarness.set(true, forKey: DictationScreenVocabularyReader.defaultsKey)

        actor ReadCounter {
            var calls = 0
            func record() { calls += 1 }
        }
        let counter = ReadCounter()
        var literalDeps = literalHarness.dependencies
        literalDeps.captureDestination = { [weak literalHarness] in
            CapturedDictationDestination(name: "Editor", processID: 777, canRetry: true) { text in
                literalHarness?.insertions.append(text)
                return .verified
            }
        }
        literalDeps.readScreenVocabulary = { _ in
            await counter.record()
            return ["PostgreSQL"]
        }
        try await dictate(literalHarness, literalDeps)
        try await eventually { literalHarness.insertions.count == 1 }
        #expect(await counter.calls == 0)
        #expect(literalHarness.insertions == ["deploy postgre sql"])

        // Hung reader in Clean mode settles within the 50 ms budget without stalling delivery.
        let cleanHarness = DictationControllerHarness(text: "deploy postgre sql")
        defer { cleanHarness.controller.cancel() }
        cleanHarness.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        cleanHarness.set(true, forKey: DictationScreenVocabularyReader.defaultsKey)
        var hungDeps = cleanHarness.dependencies
        hungDeps.captureDestination = { [weak cleanHarness] in
            CapturedDictationDestination(name: "Editor", processID: 777, canRetry: true) { text in
                cleanHarness?.insertions.append(text)
                return .verified
            }
        }
        hungDeps.readScreenVocabulary = { _ in
            try? await Task.sleep(for: .seconds(10))
            return ["PostgreSQL"]
        }
        try await dictate(cleanHarness, hungDeps)
        try await eventually { cleanHarness.insertions.count == 1 }
        #expect(cleanHarness.insertions == ["deploy postgre sql"])
    }

    @Test
    func literalAppProfileSkipsReadWhileGlobalModeIsClean() async throws {
        let harness = DictationControllerHarness(text: "deploy postgre sql")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(
            #"[{"bundleIdentifier":"com.example.vault","mode":"literal"}]"#,
            forKey: DictationTextPreferences.profilesKey)
        harness.set(true, forKey: DictationScreenVocabularyReader.defaultsKey)

        actor ReadCounter {
            var calls = 0
            func record() { calls += 1 }
        }
        let counter = ReadCounter()
        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in
            var destination = CapturedDictationDestination(name: "Vault", processID: 777, canRetry: true) { text in
                harness?.insertions.append(text)
                return .verified
            }
            destination.bundleIdentifier = "com.example.vault"
            return destination
        }
        deps.readScreenVocabulary = { _ in
            await counter.record()
            return ["PostgreSQL"]
        }
        try await dictate(harness, deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(await counter.calls == 0)
        #expect(harness.insertions == ["deploy postgre sql"])
    }

    @Test
    func cancellingTheReadReachesTheDetachedWalk() async {
        let read = Task {
            await DictationScreenVocabularyReader.detached {
                let deadline = ContinuousClock.now + .seconds(2)
                while ContinuousClock.now < deadline {
                    if Task.isCancelled { return ["cancelled"] }
                }
                return ["ran to its deadline"]
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        read.cancel()
        #expect(await read.value == ["cancelled"])
    }

    private actor BatchHintRecorder {
        var vocabularies: [[String]] = []
        func record(_ vocabulary: [String]) { vocabularies.append(vocabulary) }
    }

    private actor ReadProbe {
        var started = false
        var cancelled = false
        func markStarted() { started = true }
        func markCancelled() { cancelled = true }
    }

    private struct HintRecordingBatchEngine: TranscriptionEngine {
        let liveText: String
        let finalizedText: String
        let onBatchHints: @Sendable (TranscriptionHints) async -> Void
        let descriptor = EngineDescriptor(
            id: "hint-recording-batch", displayName: "Hint Recording Batch",
            realTimeFactor: 0, runsOnDevice: true, approximateMemoryMB: 0)
        let supportsBatchFinalization = true

        func transcribe(
            _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
        ) -> AsyncThrowingStream<TranscriptSegment, Error> {
            let (stream, continuation) = AsyncThrowingStream.makeStream(of: TranscriptSegment.self)
            let task = Task {
                var emitted = false
                for await _ in audio where !emitted {
                    emitted = true
                    continuation.yield(TranscriptSegment(
                        meetingID: hints.meetingID ?? MeetingID(), channel: .microphone,
                        text: liveText, startTime: 0, endTime: 1))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
            return stream
        }

        func transcribeFinalSamples(_ samples16kHz: [Float], hints: TranscriptionHints) async throws -> String? {
            await onBatchHints(hints)
            return finalizedText
        }
    }

    private func batchHintDependencies(
        _ harness: DictationControllerHarness, recorder: BatchHintRecorder,
        readScreenVocabulary: @escaping @Sendable (pid_t) async -> [String]
    ) -> DictationSessionDependencies {
        harness.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set("Secreteo, API", forKey: DictationController.vocabularyKey)
        harness.set(true, forKey: DictationScreenVocabularyReader.defaultsKey)
        var deps = harness.dependencies
        deps.makeSpeechGate = { DictationSpeechGate { { _ in true } } }
        deps.acquireRuntime = { [weak harness] in
            let engine = HintRecordingBatchEngine(
                liveText: "deploy cognosus",
                finalizedText: "deploy Cognosos",
                onBatchHints: { await recorder.record($0.vocabulary) })
            return LiveTranscriptionRuntime(engine: engine) { harness?.finishes += 1 }
        }
        deps.captureDestination = { [weak harness] in
            CapturedDictationDestination(name: "Editor", processID: 777, canRetry: true) { text in
                harness?.insertions.append(text)
                return .verified
            }
        }
        deps.readScreenVocabulary = readScreenVocabulary
        return deps
    }

    @Test
    func eligibleScreenTermsJoinFinalBatchDecodeHintsInCleanMode() async throws {
        let recorder = BatchHintRecorder()
        let harness = DictationControllerHarness(text: "deploy cognosus")
        defer { harness.controller.cancel() }
        let deps = batchHintDependencies(harness, recorder: recorder) { _ in
            ["PR", "SQL", "Cognosos", "OIDC", "secreteo"]
        }

        try await dictate(harness, deps)
        try await eventually { harness.insertions.count == 1 }

        #expect(harness.insertions == ["deploy Cognosos"])
        #expect(await recorder.vocabularies == [["Secreteo", "API", "Cognosos", "OIDC"]])
    }

    @Test(arguments: [false, true])
    func leavingCleanModeCancelsTheInFlightReadAndKeepsScreenTermsOutOfBatchHints(viaChoice: Bool) async throws {
        let recorder = BatchHintRecorder()
        let probe = ReadProbe()
        let harness = DictationControllerHarness(text: "deploy cognosus")
        defer { harness.controller.cancel() }
        let deps = batchHintDependencies(harness, recorder: recorder) { _ in
            await probe.markStarted()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            await probe.markCancelled()
            return ["Cognosos"]
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == "deploy cognosus" }
        try #require(await TestPolling.untilAsync { await probe.started })

        if viaChoice {
            harness.controller.selectTextChoice(DictationTextChoice(mode: .literal))
        } else {
            harness.controller.selectTextMode(.literal)
        }
        #expect(harness.controller.screenVocabularyTask == nil)
        // The read stops as soon as the mode leaves Clean, not only when delivery settles it.
        #expect(await TestPolling.untilAsync { await probe.cancelled })

        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }

        #expect(harness.controller.textPolicy.ephemeralVocabulary.isEmpty)
        #expect(await recorder.vocabularies == [["Secreteo", "API"]])
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition(), "The real controller must reach the asserted lifecycle boundary")
    }
}
