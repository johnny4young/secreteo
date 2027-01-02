import DictationKit
import Foundation

/// A verified "change X to Y" or post-paste edit the dictionary does not know yet, offered once in the strip.
struct DictationLearnableCorrection {
    let rule: DictationReplacement
    let defaults: UserDefaults
    let temporary: Bool
    let wait: @MainActor (Duration) async throws -> Void
}

extension DictationLearnableCorrection {
    @MainActor
    init?(
        _ command: DictationCorrectionCommand, edit: DictationCorrectionCommand.Edit, in text: String,
        dependencies: DictationSessionDependencies
    ) {
        guard case .replace = command else { return nil }
        let rawHeard = (text as NSString).substring(with: edit.range).trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip fluke recognizer pause punctuation between words so the learned rule matches future clean phrases too.
        let heard = rawHeard.replacingOccurrences(
            of: #"(?<=[\p{L}\p{N}])[.,][ \t]+"#, with: " ", options: .regularExpression)
        guard let rules = DictationTextPreferences.storedReplacements(in: dependencies.defaults),
              DictationTextRules.learning(heard, as: edit.replacement, into: rules) != nil else { return nil }
        rule = DictationReplacement(trigger: heard, replacement: edit.replacement)
        defaults = dependencies.defaults
        temporary = dependencies.storesPreferencesTemporarily
        wait = dependencies.waitForFeedbackDismissal
    }

    @MainActor
    init?(rule: DictationReplacement, dependencies: DictationSessionDependencies) {
        guard let rules = DictationTextPreferences.storedReplacements(in: dependencies.defaults),
              DictationTextRules.learning(rule.trigger, as: rule.replacement, into: rules) != nil else { return nil }
        self.rule = rule
        defaults = dependencies.defaults
        temporary = dependencies.storesPreferencesTemporarily
        wait = dependencies.waitForFeedbackDismissal
    }
}

// Spoken corrections and opt-in post-paste edit learning.
extension DictationController {
    /// True when this dictation was a correction command, applied or refused; it is never pasted.
    func correctsLastInsertion(
        original: String, sessionID: UUID, dependencies: DictationSessionDependencies
    ) async -> Bool {
        // A terminal insertion is never verified, so the phrase could only be refused there.
        guard !dependencies.deliversInternally, dependencies.admissionKind == .global,
              !DictationProfilePreset.isTerminal(bundleIdentifier: destination?.bundleIdentifier),
              DictationCorrections.isEnabled(in: dependencies.defaults),
              let parsed = DictationCorrectionCommand.parse(
                  DictationTextRules.apply(original, replacements: [], removeFillers: true)),
              let pasted = lastText.current else { return false }
        let command = normalizedCorrectionCommand(parsed)
        // Sleep, lock or 15 minutes end Paste last, and with it the right to edit that text.
        let reference = lastInsertion?.text ?? pasted
        guard let edit = command.edit(in: reference) else { return false }
        guard let last = lastInsertion, last.text == reference, last.isFresh(at: dependencies.now()), last.isIntact()
        else {
            measurement?.finish(.deliveryRejected)
            // The phrase may have been meant as text, so Copy offers it; Paste last keeps the text it refers to.
            failSession(
                id: sessionID,
                message: L10n.text(
                    "Secreteo can correct only its last insertion while it is unchanged in a field it can read."),
                keepsWords: true, renewsPasteLast: false)
            return true
        }
        dispatched = (sessionID, false)
        guard let updated = await last.edit(edit.range, edit.replacement) else {
            guard activeSessionID == sessionID else { return true }
            measurement?.finish(.deliveryRejected)
            failSession(
                id: sessionID,
                message: L10n.text("This field did not accept the correction. Nothing changed."),
                keepsWords: true, renewsPasteLast: false)
            return true
        }
        guard activeSessionID == sessionID else { return true }
        if updated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lastInsertion = nil
            lastText.clear()
        } else {
            lastInsertion = updated
            if renewsPasteLast(sessionID) {
                lastText.remember(
                    updated.text, app: destination?.name,
                    lists: lastText.lists.map { _ in .corrected(to: updated.text) })
            }
        }
        correctionSummary = Self.correctionSummary(for: command, edit: edit, in: reference)
        learnableCorrection = DictationLearnableCorrection(
            command, edit: edit, in: reference, dependencies: dependencies)
        measurement?.finishDelivery(.dispatched)
        completeSession(id: sessionID)
        destination = nil
        phase = .verified(0)
        showPanel()
        // Long enough to choose "Always write"; nothing is learned unless it is pressed.
        scheduleFeedbackDismiss(
            after: learnableCorrection == nil ? Self.resultFeedbackDuration : Self.failureFeedbackDuration,
            wait: dependencies.waitForFeedbackDismissal)
        return true
    }

    private func normalizedCorrectionCommand(_ command: DictationCorrectionCommand) -> DictationCorrectionCommand {
        guard textPolicy.mode.appliesCleanRules, case .replace(let target, with: let replacement) = command else {
            return command
        }
        let normalized = DictationTextRules.apply(
            replacement,
            replacements: textPolicy.replacements,
            removeFillers: false,
            spokenCommands: true,
            vocabulary: textPolicy.effectiveVocabulary,
            preservesCodeTokens: textPolicy.preservesCodeTokens,
            writesAmounts: textPolicy.writesAmounts,
            // The replacement lands inside a sentence, where a list would break the line.
            formatsLists: false,
            lexicon: textPolicy.lexicon)
        // "change JSON to Jason" undoes a rule; rewriting it back to the target would be a no-op.
        guard !normalized.isEmpty,
              normalized.compare(target, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
        else { return command }
        return .replace(target, with: normalized)
    }

    private static func correctionSummary(
        for command: DictationCorrectionCommand, edit: DictationCorrectionCommand.Edit, in text: String
    ) -> String {
        let removed = (text as NSString).substring(with: edit.range).trimmingCharacters(in: .whitespacesAndNewlines)
        switch command {
        case .replace: return L10n.format("Changed “%@” to “%@”.", removed, edit.replacement)
        case .delete: return L10n.format("Deleted “%@”.", removed)
        case .deleteLast: return L10n.text("Deleted the last dictation.")
        }
    }

    func scheduleEditLearning(dependencies: DictationSessionDependencies, sourceDeliveryID: UUID) {
        cancelEditLearning()
        guard !dependencies.deliversInternally, dependencies.admissionKind == .global,
              DictationEditLearning.isEnabled(in: dependencies.defaults),
              let insertion = lastInsertion else { return }
        let observedAt = insertion.insertedAt
        let anchorAtPaste = panelAnchor ?? dependencies.locatePanelAnchor()
        let readEdit = { @MainActor [weak self] () -> String? in
            guard let self, !Task.isCancelled, activeSessionID == nil, !hasPendingOutput,
                  !isRetryingDelivery, retryDeliveryTask == nil,
                  DictationEditLearning.isEnabled(in: dependencies.defaults),
                  dependencies.admission.isEligible(),
                  lastInsertion?.insertedAt == observedAt else { return nil }
            return insertion.readEditedSpan()
        }
        editLearningTask = Task { [weak self] in
            guard let self else { return }
            await self.observeEditCheckpoints(
                pasted: insertion.text, sourceDeliveryID: sourceDeliveryID,
                anchorAtPaste: anchorAtPaste, dependencies: dependencies, readEdit: readEdit)
        }
    }

    private func observeEditCheckpoints(
        pasted: String,
        sourceDeliveryID: UUID,
        anchorAtPaste: DictationPanelAnchor?,
        dependencies: DictationSessionDependencies,
        readEdit: @MainActor () -> String?
    ) async {
        let delays = DictationEditLearning.observationDelays
        for (index, delay) in delays.enumerated() {
            guard await waitEditLearning(delay, using: dependencies), let first = readEdit() else { return }
            if first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            if first == pasted { continue }
            guard let edited = await settleEditedSpan(
                initial: first, isFinalCheckpoint: index == delays.count - 1,
                dependencies: dependencies, readEdit: readEdit) else {
                if index == delays.count - 1 { return }
                continue
            }
            if edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            guard let rules = DictationTextPreferences.storedReplacements(in: dependencies.defaults) else { return }
            if let candidate = DictationEditLearner.extract(pasted: pasted, edited: edited, existing: rules),
               let offer = DictationLearnableCorrection(rule: candidate, dependencies: dependencies) {
                presentLearnedEdit(
                    offer: offer, sourceDeliveryID: sourceDeliveryID,
                    anchorAtPaste: anchorAtPaste, dependencies: dependencies)
                return
            }
            if edited.count > pasted.count + 80 { return }
        }
    }

    private func waitEditLearning(_ delay: Duration, using dependencies: DictationSessionDependencies) async -> Bool {
        do {
            try await dependencies.waitForEditLearning(delay)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    private func settleEditedSpan(
        initial: String,
        isFinalCheckpoint: Bool,
        dependencies: DictationSessionDependencies,
        readEdit: @MainActor () -> String?
    ) async -> String? {
        guard await waitEditLearning(DictationEditLearning.settleDelay, using: dependencies),
              let edited = readEdit() else { return nil }
        if edited == initial { return edited }
        guard isFinalCheckpoint,
              await waitEditLearning(DictationEditLearning.settleDelay, using: dependencies),
              let settled = readEdit(), settled == edited else { return nil }
        return settled
    }

    private func presentLearnedEdit(
        offer: DictationLearnableCorrection,
        sourceDeliveryID: UUID,
        anchorAtPaste: DictationPanelAnchor?,
        dependencies: DictationSessionDependencies
    ) {
        guard !Task.isCancelled, activeSessionID == nil, !hasPendingOutput,
              phase == .idle || isVerifiedPhase else { return }
        deliveryID = sourceDeliveryID
        panelAnchor = anchorAtPaste
        learnableCorrection = offer
        correctionSummary = L10n.format("Changed “%@” to “%@”.", offer.rule.trigger, offer.rule.replacement)
        phase = .verified(0)
        showPanel()
        scheduleFeedbackDismiss(after: Self.failureFeedbackDuration, wait: dependencies.waitForFeedbackDismissal)
    }

    private var isVerifiedPhase: Bool {
        if case .verified = phase { return true }
        return false
    }

    func cancelEditLearning() {
        editLearningTask?.cancel()
        editLearningTask = nil
    }

    /// Adds the offered correction to text replacements (and personal vocabulary when appropriate).
    func learnCorrection() {
        cancelEditLearning()
        guard let learnable = learnableCorrection else { return }
        learnableCorrection = nil
        let rule = learnable.rule
        guard let existing = DictationTextPreferences.storedReplacements(in: learnable.defaults),
              let learned = DictationTextRules.learning(rule.trigger, as: rule.replacement, into: existing)
        else { return }
        DictationTextPreferences.store(
            DictationTextRules.encode(learned), forKey: Self.replacementsKey,
            in: learnable.defaults, temporary: learnable.temporary)
        let currentVocabulary = learnable.defaults.string(forKey: Self.vocabularyKey) ?? ""
        if let updatedVocabulary = DictationVocabularyNormalizer.mergingLearnedTerm(
            trigger: rule.trigger, replacement: rule.replacement, into: currentVocabulary) {
            DictationTextPreferences.store(
                updatedVocabulary, forKey: Self.vocabularyKey,
                in: learnable.defaults, temporary: learnable.temporary)
        }
        DictationPreferenceSignal.shared.revision += 1
        onDictionaryLearned?()
        correctionSummary = L10n.format("From now on, “%@” is written “%@”.", rule.trigger, rule.replacement)
        scheduleFeedbackDismiss(after: Self.resultFeedbackDuration, wait: learnable.wait)
    }
}
