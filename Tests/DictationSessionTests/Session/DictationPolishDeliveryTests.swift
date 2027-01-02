import Foundation
import DictationKit
import LiveSpeech
import SpeechCore
import os
import Testing

@testable import DictationSession

/// Recognition is scripted; every case enters the real session, polish and final delivery.
// The controller harness overrides process-wide NSArgumentDomain, so the suite is serialized.
@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct DictationPolishDeliveryTests {
    private final class Recorder {
        var polishCalls: [String] = []
        var recipes: [String?] = []
        var capturesEnded = 0
        var capturesEndedBeforePolish: Int?
        var records: [DictationRecord] = []
    }

    private func dependencies(
        _ harness: DictationControllerHarness, recorder: Recorder,
        polish: @escaping (String) async -> DictationPolishOutcome
    ) -> DictationSessionDependencies {
        var dependencies = harness.dependencies
        dependencies.beginCapture = { { recorder.capturesEnded += 1 } }
        dependencies.beginHistory = { { record in recorder.records.append(record); return true } }
        dependencies.polishDictation = { text, _, _, recipe, _ in
            recorder.polishCalls.append(text)
            recorder.recipes.append(recipe)
            recorder.capturesEndedBeforePolish = recorder.capturesEnded
            return await polish(text)
        }
        return dependencies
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
    func aPolishedDictationPastesTheRewriteAndKeepsTheCleanText() async throws {
        let harness = DictationControllerHarness(text: "um so we ship it tomorrow")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let recorder = Recorder()
        try await dictate(harness, dependencies(harness, recorder: recorder) { _ in
            .polished("So we ship it tomorrow.")
        })
        try await eventually { harness.insertions.count == 1 && recorder.records.count == 1 }
        #expect(recorder.polishCalls == ["so we ship it tomorrow"])
        #expect(recorder.capturesEndedBeforePolish == 1)
        #expect(harness.insertions == ["So we ship it tomorrow."])
        #expect(harness.controller.polishNotice == nil)
        #expect(harness.controller.lastText.current == "So we ship it tomorrow.")
        #expect(harness.controller.lastText.currentAlternate == "so we ship it tomorrow")
        #expect(harness.controller.hasAlternateText)
        #expect(recorder.records.first?.text == "So we ship it tomorrow.")
        #expect(recorder.records.first?.mode == .polish)
        #expect(recorder.records.first?.originalText == "um so we ship it tomorrow")
    }

    @Test
    func polishStartsNoListThatCleanLeftInProse() async throws {
        let harness = DictationControllerHarness(text: "ship it tomorrow")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        var mayStartList: [Bool] = []
        try await dictate(harness, dependencies(harness, recorder: Recorder()) { text in
            mayStartList.append(PolishDictation.mayStartList)
            return .polished(text)
        })
        try await eventually { harness.insertions.count == 1 }
        #expect(mayStartList == [false])
    }

    @Test
    func aKeptDictationPastesCleanAndSaysWhy() async throws {
        let harness = DictationControllerHarness(text: "um don't ship it tomorrow")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let recorder = Recorder()
        try await dictate(harness, dependencies(harness, recorder: recorder) { _ in
            .kept(.changedMeaning(.negation))
        })
        try await eventually { harness.insertions.count == 1 && recorder.records.count == 1 }
        #expect(harness.insertions == ["don't ship it tomorrow"])
        #expect(harness.controller.polishNotice != nil)
        #expect(!harness.controller.hasAlternateText)
        #expect(recorder.records.first?.mode == .clean)
        #expect(recorder.records.first?.text == "don't ship it tomorrow")
    }

    @Test
    func aPolishNoticeOpensTheFullResultEvenWithTheSmallIndicator() async throws {
        let harness = DictationControllerHarness(text: "um don't ship it tomorrow")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(true, forKey: DictationCompactIndicator.defaultsKey)
        let recorder = Recorder()
        let routed = dependencies(harness, recorder: recorder) { _ in .kept(.changedMeaning(.negation)) }
        harness.controller.toggle(using: routed)
        try await eventually { harness.controller.partialText == harness.text }
        #expect(DictationCompactIndicator.applies(to: harness.controller), "a face while dictating")
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: routed)
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.controller.polishNotice != nil)
        #expect(!DictationCompactIndicator.applies(to: harness.controller), "the notice needs its words")
        #expect(DictationPanelLayout.size(for: harness.controller).width == DictationPanelLayout.width)
    }

    @Test
    func skippingWhilePolishingPastesTheCleanTextAtOnce() async throws {
        let harness = DictationControllerHarness(text: "so we ship it tomorrow")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let recorder = Recorder()
        try await dictate(harness, dependencies(harness, recorder: recorder) { text in
            try? await Task.sleep(for: .seconds(30))
            return .polished(text.uppercased())
        })
        try await eventually { harness.controller.isPolishing }
        #expect(harness.controller.phase == .delivering)
        harness.controller.skipPolish()
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.insertions == ["so we ship it tomorrow"])
        #expect(!harness.controller.isPolishing)
        #expect(harness.controller.polishNotice == "Pasted without polish.")
    }

    @Test
    func theChosenRecipeReachesTheEngine() async throws {
        let harness = DictationControllerHarness(text: "so we ship it tomorrow")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set("builtin.bullets", forKey: DictationTextPreferences.polishRecipeKey)
        let recorder = Recorder()
        try await dictate(harness, dependencies(harness, recorder: recorder) { _ in .polished("- So we ship it.") })
        try await eventually { harness.insertions.count == 1 }
        let bullets = try #require(DictationRecipe.builtIns.first { $0.id == "builtin.bullets" })
        #expect(recorder.recipes == [bullets.instruction])
        #expect(harness.insertions == ["- So we ship it."])
    }

    @Test(arguments: [DictationTextMode.literal, .clean])
    func otherModesNeverReachTheEngine(_ mode: DictationTextMode) async throws {
        let harness = DictationControllerHarness(text: "um so we ship it tomorrow")
        defer { harness.controller.cancel() }
        harness.set(mode.rawValue, forKey: DictationTextPreferences.modeKey)
        let recorder = Recorder()
        try await dictate(harness, dependencies(harness, recorder: recorder) { _ in .polished("Never.") })
        try await eventually { harness.insertions.count == 1 }
        #expect(recorder.polishCalls.isEmpty)
        #expect(!harness.controller.hasAlternateText)
    }

    @Test
    func pasteWithoutPolishReplaysTheCleanText() async throws {
        let harness = DictationControllerHarness(text: "so we ship it tomorrow")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let recorder = Recorder()
        let dependencies = dependencies(harness, recorder: recorder) { _ in .polished("So we ship it tomorrow.") }
        try await dictate(harness, dependencies)
        try await eventually { harness.insertions.count == 1 && !harness.controller.isActive }
        harness.controller.pasteLastDictation(using: dependencies, alternate: true)
        try await eventually { harness.insertions.count == 2 }
        #expect(harness.insertions.last == "so we ship it tomorrow")
    }

    @Test
    func pasteLastKeepsTheCleanTextOfTheSameWords() async throws {
        let harness = DictationControllerHarness(text: "so we ship it tomorrow")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let recorder = Recorder()
        let dependencies = dependencies(harness, recorder: recorder) { _ in .polished("So we ship it tomorrow.") }
        try await dictate(harness, dependencies)
        try await eventually { harness.insertions.count == 1 && !harness.controller.isActive }
        harness.controller.pasteLastDictation(using: dependencies)
        try await eventually { harness.insertions.count == 2 && harness.controller.retryDeliveryTask == nil }
        #expect(harness.insertions.last == "So we ship it tomorrow.")
        #expect(harness.controller.lastText.currentAlternate == "so we ship it tomorrow")
        #expect(harness.controller.hasAlternateText, "pasting the same words again keeps Paste Without Polish")
    }

    @Test
    func aLiteralPhraseIsProtectedFromTheRewrite() async throws {
        let harness = DictationControllerHarness(text: "please type literal new line here")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        var protected: [String] = []
        var dependencies = harness.dependencies
        dependencies.polishDictation = { text, _, _, _, literalPhrases in
            protected = literalPhrases
            return .polished(text)
        }
        try await dictate(harness, dependencies)
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.insertions == ["please type new line here"])
        #expect(protected == ["new line"])
    }

    @Test
    func aLanguageViolationNamesTheLanguageInsteadOfFacts() async throws {
        let harness = DictationControllerHarness(text: "please send the quarterly plan to the team")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let recorder = Recorder()
        try await dictate(harness, dependencies(harness, recorder: recorder) { _ in
            .kept(.changedMeaning(.language))
        })
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.controller.polishNotice == "Pasted without polish: the rewrite changed the language.")
    }

    @Test
    func streamingPolishDispatchesMidSessionAndReusesChunksAtStop() async throws {
        let first = "First complete sentence with enough words to flush."
        let second = "Second trailing sentence here."
        let harness = DictationControllerHarness(text: first)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.controller.incrementalPolish = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)

        actor ChunkLog {
            var calls: [String] = []
            func append(_ text: String) { calls.append(text) }
        }
        let log = ChunkLog()
        var deps = harness.dependencies
        deps.polishDictation = { text, _, _, _, _ in
            await log.append(text)
            return .polished(text.uppercased())
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == first }
        // Closing row 1 promotes it into confirmedText while capture is still running.
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: second, startTime: 4, endTime: 5))
        try await eventually { harness.controller.confirmedText == first }
        // The first chunk waited for the sentence after it.
        #expect(await log.calls.isEmpty)
        try await close(second, with: "Thanks.", in: harness)
        #expect(await TestPolling.untilAsync { await log.calls == [first] })

        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.insertions == ["\(first.uppercased()) \(second.uppercased()) THANKS."])
        #expect(await log.calls == [first, "\(second) Thanks."])
        #expect(harness.controller.polishNotice == nil)
    }

    /// Apple's model and Ollama keep the text on this Mac; any other server gets it only after capture has ended.
    @Test(arguments: [
        ("appleOnDevice", "ollama", true), ("appleOnDevice", "lmStudio", true), ("ollama", "ollama", true),
        ("ollama", "lmStudio", false), ("ollama", "llamaOrMLX", false), ("ollama", "custom", false),
    ])
    func onlyAppleAndOllamaGetTextBeforeCaptureEnds(
        _ engine: String, _ preset: String, _ polishesLive: Bool
    ) async throws {
        let harness = DictationControllerHarness(text: Self.long)
        harness.set(engine, forKey: DictationPolishEngine.defaultsKey)
        harness.set(preset, forKey: DictationPolishEngine.localServerPresetKey)
        let defaults = harness.dependencies.defaults
        try await expectPolish(live: polishesLive, in: harness) {
            DictationPolishEngine.keepsTextOnThisMac(in: defaults, capability: .available)
        }
    }

    @Test(arguments: [true, false])
    func polishWaitsForCaptureToEndUnlessTheMacAllowsIt(_ isAllowed: Bool) async throws {
        try await expectPolish(live: isAllowed, in: DictationControllerHarness(text: Self.long)) { isAllowed }
    }

    /// The last condition may change while the user speaks, even with chunks already waiting.
    @Test
    func aConditionLostMidSessionHoldsTheChunksStillWaiting() async throws {
        let harness = DictationControllerHarness(text: Self.long)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let events = OSAllocatedUnfairLock(initialState: [String]())
        var deps = harness.dependencies
        deps.mayPolishLive = { events.withLock { !$0.contains("polish") } }
        deps.beginCapture = { { events.withLock { $0.append("captureEnded") } } }
        deps.polishDictation = { text, _, _, _, _ in
            events.withLock { $0.append("polish") }
            return .polished(text)
        }
        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == Self.long }
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: "Then we stop.", startTime: 4, endTime: 5))
        try await eventually { events.withLock { !$0.isEmpty } }
        try await Task.sleep(for: .milliseconds(200))
        #expect(events.withLock { $0 } == ["polish"])
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.insertions == ["\(Self.long) Then we stop."])
        #expect(events.withLock { Array($0.prefix(2)) } == ["polish", "captureEnded"])
    }

    /// Past the 2,000 characters that go out in one request.
    private static let long = (1...35)
        .map { "Verification step \($0) passed cleanly across every environment." }
        .joined(separator: " ")

    private func expectPolish(
        live polishesLive: Bool, in harness: DictationControllerHarness, mayPolishLive: @escaping @MainActor () -> Bool
    ) async throws {
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let events = OSAllocatedUnfairLock(initialState: [String]())
        var deps = harness.dependencies
        deps.mayPolishLive = mayPolishLive
        deps.beginCapture = { { events.withLock { $0.append("captureEnded") } } }
        deps.polishDictation = { text, _, _, _, _ in
            events.withLock { $0.append("polish") }
            return .polished(text)
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == Self.long }
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: "Then we stop.", startTime: 4, endTime: 5))
        try await eventually { harness.controller.confirmedText == Self.long }
        if polishesLive {
            try await eventually { events.withLock { $0.contains("polish") } }
        } else {
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(events.withLock { $0.contains("polish") } == polishesLive)
        #expect(events.withLock { !$0.contains("captureEnded") })

        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.insertions == ["\(Self.long) Then we stop."])
        if !polishesLive {
            #expect(events.withLock { $0.first == "captureEnded" && $0.dropFirst().contains("polish") })
        }
    }

    /// Alone, each rewrite fails the length check that it passes inside the whole text.
    @Test(arguments: [
        ("We should, we should, we should send it today.", "We should send it today."),
        ("Entonces yo, entonces yo, yo les aviso.", "Entonces yo les aviso."),
        ("Gonna call her.", "I'm going to call her."),
    ])
    func aShortDictationIsPolishedAsOneTextEvenWithLivePolish(_ last: String, _ rewritten: String) async throws {
        let lead = String(repeating: "We keep going over the plan for the week with the team. ", count: 24)
            .trimmingCharacters(in: .whitespaces)
        let (harness, requests) = try await dictate(lead, then: last, live: true) {
            $0.replacingOccurrences(of: last, with: rewritten)
        }
        #expect(harness.insertions == ["\(lead) \(rewritten)"])
        #expect(requests == ["\(lead) \(last)"])
        #expect(harness.controller.polishNotice == nil)
    }

    @Test(arguments: [(2_000, true), (2_000, false), (2_001, true), (2_001, false)])
    func onlyTextPastTheLimitIsSplit(_ characters: Int, _ live: Bool) async throws {
        let last = "Then we stop."
        let sentence = "We keep going over the plan for the week with the team. "
        let start = String(repeating: sentence, count: 34)
        let lead = start + String(repeating: "x", count: characters - start.count - last.count - 2) + "."
        let (harness, requests) = try await dictate(lead, then: last, live: live) { $0 }
        let text = "\(lead) \(last)"
        #expect(text.count == characters)
        #expect(harness.insertions == [text])
        #expect(characters > 2_000 ? requests.count > 1 && !requests.contains(text) : requests == [text])
    }

    /// The last words can shorten the text again, with a live request still running.
    @Test
    func textBackUnderTheLimitGoesOutWholeAndEndsTheLiveRequest() async throws {
        let lead = String(repeating: "We keep going over the plan for the week with the team. ", count: 36)
            .trimmingCharacters(in: .whitespaces)
        #expect(lead.count > PolishDictation.maximumCharacters)
        let harness = DictationControllerHarness(text: lead)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let events = OSAllocatedUnfairLock(initialState: [String]())
        var deps = harness.dependencies
        deps.polishDictation = { text, _, _, _, _ in
            if text.count < lead.count / 2 {
                events.withLock { $0.append("live") }
                try? await Task.sleep(for: .seconds(30))
                if Task.isCancelled { events.withLock { $0.append("cancelled") } }
            } else {
                // The end of the session cancels too, so this request holds it open.
                for _ in 0..<200 where !events.withLock({ $0.contains("cancelled") }) {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                events.withLock { $0.append(text) }
            }
            return .polished(text)
        }
        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == lead }
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: "Scratch that.", startTime: 4, endTime: 5))
        try await eventually { events.withLock { $0 == ["live"] } }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        let text = try #require(harness.insertions.first)
        #expect(text.count <= PolishDictation.maximumCharacters)
        #expect(events.withLock { $0 } == ["live", "cancelled", text])
    }

    private func dictate(
        _ lead: String, then last: String, live: Bool, rewrite: @escaping @Sendable (String) -> String
    ) async throws -> (harness: DictationControllerHarness, requests: [String]) {
        let harness = DictationControllerHarness(text: lead)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let polish = PolishDictation(polisher: RewritingPolisher(rewrite: rewrite))
        var deps = harness.dependencies
        deps.mayPolishLive = { live }
        deps.polishDictation = { text, _, _, _, _ in
            requests.withLock { $0.append(text) }
            return await polish(text)
        }
        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == lead }
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: last, startTime: 4, endTime: 5))
        try await eventually { harness.controller.confirmedText == lead }
        // Time for live requests, if any go out.
        try await Task.sleep(for: .milliseconds(200))
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        return (harness, requests.withLock { $0 })
    }

    private struct RewritingPolisher: DictationTextPolishing {
        let rewrite: @Sendable (String) -> String

        func polish(_ text: String, recipe: String?, vocabulary: [String]) async throws -> String { rewrite(text) }
    }

    /// Speaks `next`, so `spoken` joins the confirmed text.
    private func close(_ spoken: String, with next: String, in harness: DictationControllerHarness) async throws {
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: next, startTime: 8, endTime: 9))
        try await eventually { harness.controller.confirmedText.hasSuffix(spoken) }
    }

    @Test
    func aDictationOverTwoThousandCharactersIsPolishedInParts() async throws {
        let longText = (1...35)
            .map { "Verification step \($0) passed cleanly across every environment." }
            .joined(separator: " ")
        #expect(longText.count > PolishDictation.maximumCharacters)
        let harness = DictationControllerHarness(text: longText)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        var deps = harness.dependencies
        deps.polishDictation = { text, _, _, _, _ in
            calls.withLock { $0 += 1 }
            return .polished(text)
        }
        try await dictate(harness, deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(calls.withLock { $0 } >= 2)
        #expect(harness.insertions == [longText])
        #expect(harness.controller.polishNotice == nil)
    }

    @Test
    func aRecipeOverTheLimitKeepsTheCleanTextInsteadOfRunningPerChunk() async throws {
        let longText = (1...35)
            .map { "Verification step \($0) passed cleanly across every environment." }
            .joined(separator: " ")
        let harness = DictationControllerHarness(text: longText)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set("builtin.bullets", forKey: DictationTextPreferences.polishRecipeKey)
        var deps = harness.dependencies
        deps.polishDictation = { text, _, _, recipe, _ in
            await PolishDictation(polisher: BulletPolisher())(text, recipe: recipe)
        }
        try await dictate(harness, deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.insertions == [longText])
        #expect(harness.controller.polishNotice
            == "Pasted without polish: the dictation is too long to polish.")
    }

    private struct BulletPolisher: DictationTextPolishing {
        func polish(_ text: String, recipe: String?, vocabulary: [String]) async throws -> String { "- \(text)" }
    }

    @Test
    func recipeModeSuppressesMidSessionChunking() async throws {
        let first = "First complete sentence with enough words to flush."
        let second = "Second trailing sentence here."
        let harness = DictationControllerHarness(text: first)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set("builtin.bullets", forKey: DictationTextPreferences.polishRecipeKey)
        let recipes = OSAllocatedUnfairLock(initialState: [String?]())
        var deps = harness.dependencies
        deps.polishDictation = { _, _, _, recipe, _ in
            recipes.withLock { $0.append(recipe) }
            return .polished("- Bullet output.")
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == first }
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: second, startTime: 4, endTime: 5))
        try await eventually { harness.controller.confirmedText == first }

        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(recipes.withLock { $0.count } == 1)
        #expect(recipes.withLock { $0.first??.isEmpty } == false)
        #expect(harness.insertions == ["- Bullet output."])
    }

    @Test
    func screenVocabularyWatcherSettlesMidSessionWithoutDuplicateReadsOrInvalidation() async throws {
        let first = "First complete sentence with enough words to flush."
        let harness = DictationControllerHarness(text: first)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.controller.incrementalPolish = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        harness.set(true, forKey: DictationScreenVocabularyReader.defaultsKey)

        actor VocabProbe {
            var readCount = 0
            var seenVocabs: [[String]] = []
            func recordRead() { readCount += 1 }
            func recordVocab(_ terms: [String]) { seenVocabs.append(terms) }
        }
        let probe = VocabProbe()
        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in
            CapturedDictationDestination(name: "Editor", processID: 777, canRetry: true) { text in
                harness?.insertions.append(text)
                return .verified
            }
        }
        deps.readScreenVocabulary = { _ in
            await probe.recordRead()
            return ["Secreteo"]
        }
        deps.polishDictation = { text, _, vocabulary, _, _ in
            await probe.recordVocab(vocabulary)
            return .polished(text)
        }

        harness.controller.toggle(using: deps)
        try await eventually {
            harness.controller.textPolicy.ephemeralVocabulary == ["Secreteo"]
                && harness.controller.screenVocabularySettled
        }
        // Switching mode back to clean/polish must not trigger a second AX read.
        harness.controller.selectTextMode(.clean)
        harness.controller.selectTextMode(.polish)
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: "Next.", startTime: 4, endTime: 5))
        try await eventually { harness.controller.confirmedText == first }
        try await close("Next.", with: "Thanks.", in: harness)
        #expect(await TestPolling.untilAsync { await probe.seenVocabs.count == 1 })

        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(await probe.readCount == 1)
        #expect(await probe.seenVocabs.first == ["Secreteo"])
    }

    @Test
    func aPartlyPolishedDictationSaysSo() async throws {
        let first = "First complete sentence with enough words to flush."
        let second = "Second complete sentence with enough words to fail."
        let harness = DictationControllerHarness(text: first)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.controller.incrementalPolish = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        var records: [DictationSessionTimingRecord] = []
        var deps = harness.dependencies
        deps.timingLog = { records.append($0) }
        let polished = OSAllocatedUnfairLock(initialState: false)
        deps.polishDictation = { text, _, _, _, _ in
            polished.withLock { $0 = true }
            return text == first ? .polished(text.uppercased()) : .kept(.timedOut)
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == first }
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: second, startTime: 4, endTime: 5))
        try await eventually { harness.controller.confirmedText == first }
        try await close(second, with: "Thanks.", in: harness)
        try await eventually { polished.withLock { $0 } }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 && records.count == 1 }

        #expect(harness.insertions == ["\(first.uppercased()) \(second) Thanks."])
        #expect(harness.controller.polishNotice == "Only part of the text was polished.")
        #expect(harness.controller.hasAlternateText)
        #expect(harness.controller.incrementalPolish.isIdle)
        let polishDiag = try #require(records.first?.diagnostics.polish)
        #expect(polishDiag.chunkCount == 2)
        #expect(polishDiag.fallbackReasons == ["timedOut"])
    }

    @Test
    func skippingChunkedPolishDiscardsCachedChunksAndPastesClean() async throws {
        let first = "First complete sentence with enough words to flush."
        let second = "Second slow sentence with enough words here."
        let harness = DictationControllerHarness(text: first)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.controller.incrementalPolish = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        var records: [DictationSessionTimingRecord] = []
        var deps = harness.dependencies
        deps.timingLog = { records.append($0) }
        deps.polishDictation = { text, _, _, _, _ in
            if text.hasSuffix(second) {
                try? await Task.sleep(for: .seconds(30))
            }
            return .polished(text.uppercased())
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == first }
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: second, startTime: 4, endTime: 5))
        try await eventually { harness.controller.confirmedText == first }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.isPolishing }
        harness.controller.skipPolish()
        try await eventually { harness.insertions.count == 1 && records.count == 1 }
        #expect(harness.insertions == ["\(first) \(second)"])
        #expect(harness.controller.polishNotice == "Pasted without polish.")
        #expect(harness.controller.incrementalPolish.isIdle)
        let polishDiag = try #require(records.first?.diagnostics.polish)
        #expect(polishDiag.fallbackReasons == ["skipped"])
    }

    @Test
    func stopKeepsQueuedChunksFromCompetingWithTheBatchPass() async throws {
        let first = "First complete sentence with enough words to flush."
        let second = "Second complete sentence with enough words to flush."
        let batchGate = PreparationGate()
        let polishGate = PreparationGate()
        let harness = DictationControllerHarness(text: "\(first) \(second)")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.controller.incrementalPolish = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        var deps = harness.dependencies
        let output = OSAllocatedUnfairLock<AsyncThrowingStream<TranscriptSegment, Error>.Continuation?>(initialState: nil)
        deps.acquireRuntime = {
            LiveTranscriptionRuntime(engine: GatedBatchEngine(
                text: "\(first) \(second)", gate: batchGate, received: { value in output.withLock { $0 = value } })) {}
        }
        deps.polishDictation = { text, _, _, _, _ in
            calls.withLock { $0.append(text) }
            if text == first { await polishGate.wait() }
            return .polished(text)
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text }
        _ = output.withLock { $0 }?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: "Then.", startTime: 4, endTime: 5))
        try await eventually { calls.withLock { $0 } == [first] }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { batchGate.started && polishGate.started }
        polishGate.release()
        try await Task.sleep(for: .milliseconds(200))
        #expect(calls.withLock { $0 } == [first])
        batchGate.release()
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.insertions == [harness.text])
        // The running chunk gave way to the batch pass, so its text goes out again.
        #expect(calls.withLock { $0 } == [first, "\(first) \(second)"])
    }

    @Test
    func staleSessionBatchFinalizationDoesNotCancelNewSessionIncrementalPolish() async throws {
        let first = "First complete sentence with enough words to flush."
        let second = "Second trailing sentence here."
        let batchGate = PreparationGate()

        let harness = DictationControllerHarness(text: first)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.controller.incrementalPolish = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        var firstDeps = harness.dependencies
        firstDeps.acquireRuntime = {
            LiveTranscriptionRuntime(engine: GatedBatchEngine(text: first, gate: batchGate)) {}
        }
        firstDeps.polishDictation = { text, _, _, _, _ in .polished(text) }

        harness.controller.toggle(using: firstDeps)
        try await eventually { harness.controller.partialText == first }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: firstDeps)
        try await eventually { harness.controller.phase == .delivering }

        // Cancel Session A while its batch pass is blocked, then start Session B.
        harness.controller.cancel()
        var secondDeps = harness.dependencies
        actor SecondLog {
            var calls: [String] = []
            func append(_ text: String) { calls.append(text) }
        }
        let log = SecondLog()
        secondDeps.polishDictation = { text, _, _, _, _ in
            await log.append(text)
            return .polished(text.uppercased())
        }
        harness.controller.toggle(using: secondDeps)
        try await eventually { harness.controller.partialText == first }
        // Let Session A's stale batch pass finish while Session B is active.
        batchGate.release()
        harness.transcriptOutput?.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: second, startTime: 4, endTime: 5))
        try await eventually { harness.controller.confirmedText == first }
        try await close(second, with: "Thanks.", in: harness)
        #expect(await TestPolling.untilAsync { await log.calls == [first] })
    }

    private struct GatedBatchEngine: TranscriptionEngine {
        let text: String
        let gate: PreparationGate
        var received: @Sendable (AsyncThrowingStream<TranscriptSegment, Error>.Continuation) -> Void = { _ in }
        let descriptor = EngineDescriptor(
            id: "gated-batch", displayName: "Gated Batch",
            realTimeFactor: 0, runsOnDevice: true, approximateMemoryMB: 0)
        let supportsBatchFinalization = true

        func transcribe(
            _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
        ) -> AsyncThrowingStream<TranscriptSegment, Error> {
            let (stream, continuation) = AsyncThrowingStream.makeStream(of: TranscriptSegment.self)
            received(continuation)
            let task = Task {
                var sent = false
                for await _ in audio where !sent {
                    sent = true
                    continuation.yield(TranscriptSegment(
                        meetingID: hints.meetingID ?? MeetingID(), channel: .microphone,
                        text: text, startTime: 0, endTime: 1))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
            return stream
        }

        func transcribeFinalSamples(_ samples16kHz: [Float], hints: TranscriptionHints) async throws -> String? {
            await gate.wait()
            return text
        }
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition(), "The real controller must reach the asserted lifecycle boundary")
    }
}
