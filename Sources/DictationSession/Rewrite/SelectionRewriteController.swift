import Carbon.HIToolbox
import Foundation
import Observation
import DictationKit
import LiveSpeech

/// Rewrites the text selected in another app with Polish or a recipe. Nothing is
/// replaced without a preview and Return, and only while the same selection remains.
@MainActor
@Observable
final class SelectionRewriteController {
    enum Phase: Equatable {
        case idle
        case capturing
        case confirmWholeLine
        case choosing
        /// The user is saying how to rewrite it, through an ordinary dictation session.
        case listening
        case rewriting
        case preview(String)
        case replacing
        case replaced
        case failed(String)
    }

    @MainActor
    struct Dependencies {
        /// A lease covers reading the selection and replacing it, never the wait in between.
        var admission: DictationAdmission
        var capture: () async -> Result<CapturedSelection, SelectionRewriteFailure>
        var polish: (_ text: String, _ protectedTerms: [String], _ recipe: String?) async -> DictationPolishOutcome
        var recipes: () -> [DictationRecipe]
        var protectedTerms: () -> [String]
        var copyText: (String) -> Bool
        /// Return and Escape while the panel is open; nil leaves them to the panel's buttons.
        var registerKey: (_ keyCode: UInt32, _ onPress: @escaping () -> Void) -> (any GlobalHotkeyRegistration)?
            = { _, _ in nil }
        var wait: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// "Say how": start, finish and cancel the dictation session that captures the instruction.
        var startDictation: () -> Void = {}
        var finishDictation: () -> Void = {}
        var cancelDictation: () -> Void = {}
        var isDictating: () -> Bool = { false }
        /// The dictation's own panel, error included, which the card keeps clear of.
        var capsuleIsShown: () -> Bool = { false }
        /// The instruction as it is being said: settled words and the engine's tail.
        var liveInstruction: () -> (confirmed: String, partial: String) = { ("", "") }
        var translate: (_ text: String, _ source: String?, _ target: String) async -> DictationTranslationOutcome
            = { _, _, _ in .kept(.unsupported) }
        var detectLanguage: (String) -> String? = { SpokenLanguageDetector.rewriteLanguage(in: $0) }
        var translationIsSupportedOS: Bool = AppleDictationTranslator.isSupportedOS
    }

    /// A selection can be long and the user is waiting on a preview, so it gets more time than a dictation.
    static let timeout: Duration = .seconds(10)

    private(set) var phase: Phase = .idle
    private(set) var original = ""
    private(set) var applicationName: String?
    private(set) var recipes: [DictationRecipe] = []
    private(set) var chosenRecipeID: String?
    /// Why the last rewrite was not offered; the choices stay open.
    private(set) var notice: String?
    private(set) var result: String?
    private(set) var copied = false
    /// What the user said for this rewrite; it acts as a one-time recipe.
    private(set) var spokenInstruction: String?
    private(set) var detectedLanguage: String?
    private(set) var choseTranslation = false
    /// The card holds its place above the dictation's panel until that panel closes.
    @ObservationIgnored private(set) var staysAboveCapsule = false
    @ObservationIgnored private var capsuleWatch: Task<Void, Never>?
    @ObservationIgnored private var selection: CapturedSelection?
    @ObservationIgnored private var selectionGeneration: Int?
    @ObservationIgnored private var replaceIsRevoked = false
    @ObservationIgnored private var globalKeysAreGivenUp = false
    @ObservationIgnored private var dependencies: Dependencies?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var keys: [any GlobalHotkeyRegistration] = []
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private let panel: SelectionRewritePanelController?

    init(presentsPanel: Bool = true) {
        panel = presentsPanel ? SelectionRewritePanelController() : nil
    }

    var isActive: Bool { phase != .idle }

    /// A line nobody may have selected is offered as Copy only: pasting would duplicate it.
    var canReplace: Bool { selection?.requiresWholeLineConfirmation == false }

    var liveInstruction: (confirmed: String, partial: String) { dependencies?.liveInstruction() ?? ("", "") }

    var translationTarget: DictationTranslationTarget? {
        guard dependencies?.translationIsSupportedOS == true else { return nil }
        switch detectedLanguage {
        case "en": return .spanish
        case "es": return .english
        default: return nil
        }
    }

    func start(using dependencies: Dependencies) {
        guard case .success(let lease) = dependencies.admission.acquire(.global) else { return }
        cancel()
        selectionGeneration = lease.generation
        replaceIsRevoked = false
        globalKeysAreGivenUp = false
        self.dependencies = dependencies
        let id = generation
        phase = .capturing
        show()
        task = Task { [weak self] in
            let captured = await dependencies.capture()
            await lease.releaseAfterDelivery()
            guard let self, self.generation == id else { return }
            switch captured {
            case .success(let selection):
                self.selection = selection
                self.original = selection.text
                self.applicationName = selection.applicationName
                self.detectedLanguage = dependencies.detectLanguage(selection.text)
                self.choseTranslation = false
                self.recipes = dependencies.recipes()
                self.phase = selection.requiresWholeLineConfirmation ? .confirmWholeLine : .choosing
                self.armKeys(onReturn: selection.requiresWholeLineConfirmation ? { $0.confirmWholeLine() } : nil)
                self.show()
            case .failure(let failure):
                self.fail(Self.message(for: failure), closingAfter: .seconds(4))
            }
        }
    }

    func confirmWholeLine() {
        guard phase == .confirmWholeLine else { return }
        phase = .choosing
        armKeys()
        show()
    }

    /// Nil is Polish's conservative copy edit.
    func choose(_ recipe: DictationRecipe?) {
        guard phase == .choosing else { return }
        spokenInstruction = nil
        choseTranslation = false
        rewrite(recipeID: recipe?.id, instruction: recipe?.instruction)
    }

    /// Until a choice is made, any dictation trigger captures the instruction instead of pasting.
    /// Saying how to rewrite a doubtful line also confirms it.
    var capturesInstruction: Bool { [.confirmWholeLine, .choosing, .listening].contains(phase) }

    func sayHow() {
        guard phase == .choosing else { return }
        dependencies?.startDictation()
    }

    func finishSayingHow() {
        guard phase == .listening else { return }
        dependencies?.finishDictation()
    }

    /// Redirects one dictation session to this rewrite: Clean mode, no history,
    /// statistics, Paste last or delivery notice, and the text becomes the recipe.
    func instructionDependencies(_ base: DictationSessionDependencies) -> DictationSessionDependencies {
        var result = base.deliveringInternally(named: L10n.text("Rewrite instruction")) { [weak self] text in
            self?.receiveInstruction(text)
        }
        result.sessionAdmitted = { [weak self] in
            base.sessionAdmitted()
            self?.beginListening()
        }
        return result
    }

    private func beginListening() {
        guard phase == .choosing || phase == .confirmWholeLine, let dependencies else { return }
        // The dictation session claims Escape for itself while it listens.
        releaseKeys()
        notice = nil
        phase = .listening
        show()
        let id = generation
        Task { [weak self] in
            // The session may not have started yet; then wait for it to end.
            for _ in 0..<20 where !dependencies.isDictating() {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            while dependencies.isDictating() {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard let self, self.generation == id, self.phase == .listening else { return }
            self.notice = L10n.text("Nothing was heard. Say how again, or choose a recipe.")
            self.phase = .choosing
            self.armKeys()
            self.show()
        }
    }

    private func receiveInstruction(_ text: String) {
        let instruction = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .listening, !instruction.isEmpty else { return }
        spokenInstruction = instruction
        if let request = SelectionTranslationRequest.parse(instruction, selectionLanguage: detectedLanguage) {
            handleTranslationRequest(request)
            return
        }
        choseTranslation = false
        rewrite(recipeID: nil, instruction: String(instruction.prefix(DictationRecipe.maximumInstructionLength)))
    }

    private func rewrite(recipeID: String?, instruction: String?) {
        guard let dependencies else { return }
        chosenRecipeID = recipeID
        let text = original
        // A line break in a terminal can run a command.
        let mayStartList = !DictationProfilePreset.isTerminal(
            bundleIdentifier: selection?.destination.bundleIdentifier)
        offerPreview {
            let outcome = await PolishDictation.$mayStartList.withValue(mayStartList) {
                await dependencies.polish(text, dependencies.protectedTerms(), instruction)
            }
            return switch outcome {
            case .polished(let rewritten): .text(rewritten)
            case .kept(let skip): .refused(Self.message(for: skip))
            }
        }
    }

    private enum Attempt {
        case text(String)
        case refused(String)
    }

    /// A finished attempt opens the preview; a refused one says why and keeps the choices open.
    private func offerPreview(of attempt: @escaping () async -> Attempt) {
        notice = nil
        phase = .rewriting
        armKeys()
        show()
        let id = generation
        task = Task { [weak self] in
            let outcome = await attempt()
            guard let self, self.generation == id else { return }
            switch outcome {
            case .text(let text):
                self.result = text
                self.copied = false
                self.phase = .preview(text)
                self.armKeys { $0.canReplace ? $0.replace() : $0.copyResult() }
            case .refused(let reason):
                self.notice = reason
                self.phase = .choosing
            }
            self.show()
        }
    }

    func chooseAgain() {
        guard case .preview = phase else { return }
        phase = .choosing
        armKeys()
        show()
    }

    /// Replaces only the exact selection the rewrite started from.
    func replace() {
        guard case .preview(let text) = phase, canReplace, let selection, let dependencies else { return }
        guard case .success(let lease) = dependencies.admission.acquire(.global) else {
            fail(L10n.text("Nothing was replaced. Copy the rewrite instead."))
            return
        }
        // The same owner after a handoff there and back is still a different session.
        guard !replaceIsRevoked, lease.generation == selectionGeneration, lease.revalidate() else {
            lease.release()
            fail(L10n.text("Nothing was replaced. Copy the rewrite instead."))
            return
        }
        let delivered = choseTranslation ? keepingEdges(around: text) : text
        // The keys stay while the selection is read again: Escape cancels and neither key reaches the editor.
        phase = .replacing
        show()
        let id = generation
        task = Task { [weak self] in
            let failure = await selection.revalidate()
            if let self, self.generation == id {
                if let failure {
                    self.fail(Self.message(for: failure))
                } else if self.replaceIsRevoked || !lease.revalidate() {
                    self.fail(L10n.text("Nothing was replaced. Copy the rewrite instead."))
                } else {
                    self.releaseKeys()
                    self.finishReplacing(await selection.destination.insert(delivered), id: id)
                }
            }
            await lease.releaseAfterDelivery()
        }
    }

    private func finishReplacing(_ outcome: DictationDeliveryOutcome, id: UUID) {
        guard generation == id else { return }
        switch outcome {
        case .verified, .dispatched:
            phase = .replaced
            show()
            scheduleClose(after: .milliseconds(1600))
        case .refused:
            fail(L10n.text("Nothing was replaced. Copy the rewrite instead."))
        }
    }

    /// A non-owner gives up exclusive shortcuts. The panel's own buttons stay, and Copy with them.
    func releaseGlobalKeys() {
        globalKeysAreGivenUp = true
        releaseKeys()
    }

    /// A reset restarts generations, so a preview from before one could match again later.
    func revokeReplace() {
        replaceIsRevoked = true
    }

    func copyResult() {
        guard let result, let dependencies else { return }
        copied = dependencies.copyText(result)
        // A Copy-only rewrite is done with Return, which the user may need for pasting it.
        if copied, !canReplace { armKeys() }
    }

    func cancel() {
        let shouldCancelDictation = phase == .listening
        let cancelDictation = dependencies?.cancelDictation
        generation = UUID()
        task?.cancel()
        task = nil
        releaseKeys()
        selection = nil
        dependencies = nil
        original = ""
        applicationName = nil
        recipes = []
        chosenRecipeID = nil
        notice = nil
        result = nil
        copied = false
        spokenInstruction = nil
        detectedLanguage = nil
        choseTranslation = false
        capsuleWatch?.cancel()
        capsuleWatch = nil
        staysAboveCapsule = false
        phase = .idle
        panel?.close()
        if shouldCancelDictation { cancelDictation?() }
    }

    private func fail(_ message: String, closingAfter delay: Duration? = nil) {
        phase = .failed(message)
        armKeys()
        show()
        if let delay { scheduleClose(after: delay) }
    }

    private func scheduleClose(after delay: Duration) {
        guard let wait = dependencies?.wait else { return }
        let id = generation
        Task { [weak self] in
            do { try await wait(delay) } catch { return }
            guard let self, self.generation == id else { return }
            self.cancel()
        }
    }

    private func show() {
        let capsuleIsShown = dependencies?.capsuleIsShown() ?? false
        staysAboveCapsule = SelectionRewriteLayout.staysAboveCapsule(phase: phase, capsuleIsShown: capsuleIsShown)
        panel?.show(controller: self, behindCapsule: capsuleIsShown)
        watchCapsule()
    }

    /// Nothing tells the card that the dictation's panel closed, so it looks until it has.
    private func watchCapsule() {
        capsuleWatch?.cancel()
        capsuleWatch = nil
        guard staysAboveCapsule, phase != .listening, let dependencies else { return }
        let id = generation
        capsuleWatch = Task { [weak self] in
            while dependencies.capsuleIsShown() {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard let self, self.generation == id else { return }
            self.show()
        }
    }

    private func armKeys(onReturn: ((SelectionRewriteController) -> Void)? = nil) {
        releaseKeys()
        guard !globalKeysAreGivenUp, let dependencies else { return }
        let id = generation
        let escape = dependencies.registerKey(UInt32(kVK_Escape)) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == id else { return }
                self.cancel()
            }
        }
        keys = [escape].compactMap { $0 }
        guard let onReturn, let enter = dependencies.registerKey(UInt32(kVK_Return), { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == id else { return }
                onReturn(self)
            }
        }) else { return }
        keys.append(enter)
    }

    private func releaseKeys() {
        keys.forEach { $0.unregister() }
        keys = []
    }

    static func message(for failure: SelectionRewriteFailure) -> String {
        switch failure {
        case .accessibilityRequired:
            L10n.text("Rewriting needs the Accessibility permission. Grant it in System Settings and try again.")
        case .secureField:
            L10n.text("Password fields cannot be rewritten.")
        case .nothingSelected:
            L10n.text("Select some text first, then try again.")
        case .tooLong:
            L10n.text("Select at most 2,000 characters to rewrite.")
        case .unavailable:
            L10n.text("This app does not let Secreteo read its selection.")
        case .focusMoved:
            L10n.text("Focus moved, so nothing was copied. Try again.")
        case .selectionChanged:
            L10n.text("The selection changed, so nothing was replaced. Copy the rewrite instead.")
        case .clipboardChanged:
            L10n.text("The clipboard changed, so nothing was copied. Try again.")
        case .clipboardUnsaved:
            L10n.text("Your clipboard couldn't be backed up, so nothing was copied. Copy something else and try again.")
        case .notReplaced:
            L10n.text("Nothing was replaced. Copy the rewrite instead.")
        }
    }

    static func message(for skip: DictationPolishSkip) -> String {
        switch skip {
        case .tooShort:
            L10n.text("Select at least three words to rewrite.")
        case .tooLong:
            L10n.text("Select at most 2,000 characters to rewrite.")
        case .unavailable(let reason):
            reason
        case .timedOut:
            L10n.text("The rewrite took too long. Try again.")
        case .failed:
            L10n.text("The model could not rewrite it. Try again.")
        case .changedMeaning(.language):
            L10n.text("The rewrite changed the language, so it is not offered.")
        case .changedMeaning:
            L10n.text("The rewrite changed a fact, name or number, so it is not offered. Try another recipe.")
        }
    }
}

extension SelectionRewriteController {
    func translate(to target: DictationTranslationTarget) {
        guard phase == .choosing else { return }
        spokenInstruction = nil
        choseTranslation = true
        chosenRecipeID = nil
        translateSelection(targetCode: target.languageCode)
    }

    private func handleTranslationRequest(_ request: SelectionTranslationRequest) {
        guard let dependencies else { return }
        guard dependencies.translationIsSupportedOS else {
            rejectTranslation(with: Self.translationMessage(for: .unsupportedOS))
            return
        }
        switch request {
        case .translate(let source, let target):
            choseTranslation = true
            chosenRecipeID = nil
            translateSelection(
                targetCode: target?.languageCode ?? translationTarget?.languageCode, spokenSource: source?.languageCode)
        case .unsupportedLanguage:
            rejectTranslation(with: Self.unsupportedLanguageMessage)
        case .unsupportedCombination:
            rejectTranslation(with: Self.unsupportedCombinationMessage)
        }
    }

    private func translateSelection(targetCode: String?, spokenSource: String? = nil) {
        guard let dependencies else { return }
        guard dependencies.translationIsSupportedOS else {
            rejectTranslation(with: Self.translationMessage(for: .unsupportedOS))
            return
        }
        guard let source = detectedLanguage ?? spokenSource, let targetCode else {
            rejectTranslation(with: Self.translationMessage(for: .unknownLanguage))
            return
        }
        guard source != targetCode else {
            rejectTranslation(with: Self.translationMessage(for: .sameLanguage))
            return
        }
        let text = original
        offerPreview {
            switch await dependencies.translate(text, source, targetCode) {
            case .translated(let translated): .text(translated)
            case .kept(let skip): .refused(Self.translationMessage(for: skip))
            }
        }
    }

    /// The selection's own spaces and line breaks at both ends, which the translator drops.
    private func keepingEdges(around text: String) -> String {
        let start = original.prefix(while: \.isWhitespace)
        let end = original.reversed().prefix(while: \.isWhitespace).reversed()
        return start + text + String(end)
    }

    private func rejectTranslation(with message: String) {
        choseTranslation = false
        notice = message
        phase = .choosing
        armKeys()
        show()
    }
}
