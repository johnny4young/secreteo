import Foundation
import DictationKit
import LiveSpeech
import SpeechCore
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
        dependencies.polishDictation = { request in
            recorder.polishCalls.append(request.text)
            recorder.recipes.append(request.recipe)
            recorder.capturesEndedBeforePolish = recorder.capturesEnded
            return await polish(request.text)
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

    private struct ScriptedPolisher: DictationTextPolishing {
        let reply: @Sendable (String) async throws -> String

        func polish(_ text: String, recipe _: String?, vocabulary _: [String]) async throws -> String {
            try await reply(text)
        }
    }

    @Test
    func sharedPolishingFactoryRestoresQuantitiesAndProtectsLiteralEscapesEndToEnd() async throws {
        // LLM spells out Clean's formatted "$20" -> shared factory restores "$20".
        let quantityHarness = DictationControllerHarness(text: "it costs twenty dollars today")
        defer { quantityHarness.controller.cancel() }
        quantityHarness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        var quantityDeps = quantityHarness.dependencies
        quantityDeps.polishDictation = DictationSessionDependencies.polishing(
            using: ScriptedPolisher { _ in "It costs twenty dollars today." })
        try await dictate(quantityHarness, quantityDeps)
        try await eventually { quantityHarness.insertions.count == 1 }
        #expect(quantityHarness.insertions == ["It costs $20 today."])

        // Escaped literal phrase survives Clean + Polish untouched and blocks post-Polish quantity formatting.
        let literalHarness = DictationControllerHarness(text: "type literal twenty dollars please")
        defer { literalHarness.controller.cancel() }
        literalHarness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        var literalDeps = literalHarness.dependencies
        literalDeps.polishDictation = DictationSessionDependencies.polishing(
            using: ScriptedPolisher { _ in "Type twenty dollars please." })
        try await dictate(literalHarness, literalDeps)
        try await eventually { literalHarness.insertions.count == 1 }
        #expect(literalHarness.insertions == ["Type twenty dollars please."])

        // If Polish rewrites an escaped literal phrase, fidelity refuses it and pastes Clean.
        let violatedHarness = DictationControllerHarness(text: "type literal twenty dollars please")
        defer { violatedHarness.controller.cancel() }
        violatedHarness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        var violatedDeps = violatedHarness.dependencies
        violatedDeps.polishDictation = DictationSessionDependencies.polishing(
            using: ScriptedPolisher { _ in "Type $20 please." })
        try await dictate(violatedHarness, violatedDeps)
        try await eventually { violatedHarness.insertions.count == 1 }
        #expect(violatedHarness.insertions == ["type twenty dollars please"])
        #expect(violatedHarness.controller.polishNotice != nil)

        // #9b: Selection Rewrite fixture disables post-Polish quantity formatting.
        let rewritePolish = DictationUITestFixture.polishing(nil, formatSpokenQuantities: false)
        let rewriteOutcome = await rewritePolish(DictationPolishRequest(text: "it costs twenty dollars today"))
        #expect(rewriteOutcome == .polished("it costs twenty dollars today!"))
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition(), "The real controller must reach the asserted lifecycle boundary")
    }
}
