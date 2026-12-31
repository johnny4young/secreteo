import DictationKit
import Foundation
import Testing

@testable import DictationSession

/// A line break can run a command in a terminal, so the app that receives a paste decides whether a list is formatted.
// The controller harness overrides process-wide NSArgumentDomain, so the suite is serialized.
@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct DictationListPasteTests {
    private static let notes = "com.apple.Notes"
    private static let terminal = "com.apple.Terminal"
    private static let spoken = "first, pay twenty dollars, second, run the tests"
    /// What Clean writes with lists off, amounts included.
    private static let plain = "first, pay $20, second, run the tests"
    private static let list = "- Pay $20\n- Run the tests"

    private struct Paste: Equatable {
        let app: String
        let text: String
    }

    @MainActor
    private final class Desk {
        let harness: DictationControllerHarness
        var app: String
        var refusal: DictationDeliveryOutcome.Refusal?
        var pastes: [Paste] = []
        var now = Date(timeIntervalSince1970: 1_000)
        var customize: (inout DictationSessionDependencies) -> Void = { _ in }

        init(app: String, mode: DictationTextMode = .clean) {
            self.app = app
            var clock: () -> Date = { .distantPast }
            let last = DictationLastText(now: { clock() }, observesSystem: false)
            harness = DictationControllerHarness(
                text: DictationListPasteTests.spoken,
                controller: DictationController(presentsPanel: false, lastText: last))
            harness.set(mode.rawValue, forKey: DictationTextPreferences.modeKey)
            clock = { [unowned self] in self.now }
        }

        var controller: DictationController { harness.controller }

        var dependencies: DictationSessionDependencies {
            var result = harness.dependencies
            result.captureDestination = { [unowned self] in
                let captured = self.app
                return CapturedDictationDestination(name: captured, bundleIdentifier: captured, canRetry: true) { text in
                    if let refusal = self.refusal { return .refused(refusal) }
                    self.pastes.append(Paste(app: captured, text: text))
                    return .dispatched
                }
            }
            customize(&result)
            return result
        }

        func dictate() async throws {
            controller.toggle(using: dependencies)
            try #require(await TestPolling.until { self.controller.partialText == self.harness.text })
            harness.now = harness.now.addingTimeInterval(1)
            controller.toggle(using: dependencies)
            try #require(await TestPolling.until { !self.controller.isActive })
        }

        func pasteLast(into app: String, alternate: Bool = false) async throws {
            self.app = app
            try #require(controller.pasteLastDictation(using: dependencies, alternate: alternate))
            try await settle()
        }

        func reinsert() async throws {
            controller.retryUndeliveredText()
            try await settle()
        }

        private func settle() async throws {
            try #require(await TestPolling.until { !self.controller.isRetryingDelivery })
        }
    }

    @Test
    func aListFromAnotherAppReachesATerminalAsSpoken() async throws {
        let desk = Desk(app: Self.notes)
        defer { desk.controller.cancel() }
        try await desk.dictate()
        try await desk.pasteLast(into: Self.terminal)
        try await desk.pasteLast(into: Self.notes)
        #expect(desk.pastes == [
            Paste(app: Self.notes, text: Self.list), Paste(app: Self.terminal, text: Self.plain),
            Paste(app: Self.notes, text: Self.list)
        ])
    }

    @Test
    func aListSpokenInATerminalIsFormattedElsewhere() async throws {
        let desk = Desk(app: Self.terminal)
        defer { desk.controller.cancel() }
        try await desk.dictate()
        try await desk.pasteLast(into: Self.notes)
        try await desk.pasteLast(into: Self.terminal)
        #expect(desk.pastes == [
            Paste(app: Self.terminal, text: Self.plain), Paste(app: Self.notes, text: Self.list),
            Paste(app: Self.terminal, text: Self.plain)
        ])
    }

    @Test
    func aRefusedDeliveryFitsTheAppThatFinallyReceivesIt() async throws {
        let desk = Desk(app: Self.notes)
        defer { desk.controller.cancel() }
        desk.refusal = .targetChanged
        try await desk.dictate()
        #expect(desk.controller.recoveryText == Self.list)
        try await desk.pasteLast(into: Self.terminal)
        #expect(desk.controller.recoveryText == Self.plain)
        desk.refusal = nil
        try await desk.reinsert()
        try await desk.pasteLast(into: Self.notes)
        #expect(desk.pastes == [
            Paste(app: Self.terminal, text: Self.plain), Paste(app: Self.notes, text: Self.list)
        ])
    }

    @Test
    func reinsertingAnExpiredListStillKnowsItsSpokenForm() async throws {
        let desk = Desk(app: Self.notes)
        defer { desk.controller.cancel() }
        desk.refusal = .targetChanged
        try await desk.dictate()
        desk.now += DictationLastText.lifetime
        #expect(desk.controller.lastText.takeCurrent() == nil)
        #expect(desk.controller.lastText.lists == nil)
        desk.refusal = nil
        try await desk.reinsert()
        try await desk.pasteLast(into: Self.terminal)
        #expect(desk.pastes == [
            Paste(app: Self.notes, text: Self.list), Paste(app: Self.terminal, text: Self.plain)
        ])
        #expect(desk.controller.recoveryDelivery == nil)
    }

    @Test
    func aRewrittenListReachesATerminalOnOneLine() async throws {
        let polished = "- Pay $20.\n- Run the tests."
        let desk = Desk(app: Self.notes, mode: .polish)
        defer { desk.controller.cancel() }
        desk.customize = { $0.polishDictation = { _, _, _, _, _ in .polished(polished) } }
        try await desk.dictate()
        try await desk.pasteLast(into: Self.terminal)
        try await desk.pasteLast(into: Self.notes)
        try await desk.pasteLast(into: Self.terminal, alternate: true)
        #expect(desk.pastes == [
            Paste(app: Self.notes, text: polished), Paste(app: Self.terminal, text: "Pay $20. Run the tests."),
            Paste(app: Self.notes, text: polished), Paste(app: Self.terminal, text: Self.plain)
        ])
    }

    @Test
    func aRewriteMadeForATerminalStaysAsItIs() async throws {
        let polished = "First, pay $20. Second, run the tests."
        let desk = Desk(app: Self.terminal, mode: .polish)
        defer { desk.controller.cancel() }
        desk.customize = { $0.polishDictation = { _, _, _, _, _ in .polished(polished) } }
        try await desk.dictate()
        try await desk.pasteLast(into: Self.notes)
        #expect(desk.pastes == [
            Paste(app: Self.terminal, text: polished), Paste(app: Self.notes, text: polished)
        ])
    }

    @Test
    func wordsHeldAfterNoSpeechOrAFailureFitATerminalToo() async throws {
        let silent = Desk(app: Self.notes)
        defer { silent.controller.cancel() }
        silent.customize = { $0.makeSpeechGate = { DictationSpeechGate { { _ in false } } } }
        try await silent.dictate()
        #expect(silent.controller.phase == .noSpeech)
        try await silent.pasteLast(into: Self.terminal)
        #expect(silent.pastes == [Paste(app: Self.terminal, text: Self.plain)])

        let failed = Desk(app: Self.notes)
        defer { failed.controller.cancel() }
        failed.controller.toggle(using: failed.dependencies)
        try #require(await TestPolling.until { failed.controller.partialText == Self.spoken })
        failed.controller.failSession(
            id: try #require(failed.controller.activeSessionID), message: "Synthetic failure", keepsWords: true)
        try await failed.pasteLast(into: Self.terminal)
        #expect(failed.pastes == [Paste(app: Self.terminal, text: Self.plain)])
    }

    @Test
    func aTranslatedListReachesATerminalInItsLanguage() async throws {
        let translated = "- Paga $20\n- Corre las pruebas"
        let desk = Desk(app: Self.notes)
        defer { desk.controller.cancel() }
        desk.harness.set(DictationTranslationTarget.spanish.rawValue, forKey: DictationTextPreferences.translationKey)
        desk.customize = { $0.translateDictation = { _, _, _ in .translated(translated) } }
        try await desk.dictate()
        desk.refusal = .targetChanged
        try await desk.pasteLast(into: Self.terminal)
        desk.refusal = nil
        try await desk.reinsert()
        try await desk.pasteLast(into: Self.notes)
        #expect(desk.pastes == [
            Paste(app: Self.notes, text: translated), Paste(app: Self.terminal, text: "Paga $20, Corre las pruebas"),
            Paste(app: Self.notes, text: translated)
        ])
    }
}
