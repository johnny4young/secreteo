import AppKit
import Carbon.HIToolbox
import DictationKit
import Foundation
import SwiftUI

/// Optional fixed shortcut for rewriting the selection; off by default.
enum RewriteSelectionShortcut {
    static let defaultsKey = "dictationRewriteSelectionHotkey"
    static let setting = HotkeySetting(
        keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(controlKey | optionKey | cmdKey), label: "⌃⌥⌘R")
}

extension DictationFeature {
    public func rewriteSelection() {
        controller.cancelEditLearning()
        selectionRewrite.start(using: makeSelectionRewriteDependencies())
    }

    func makeDictationSessionDependencies(capturesInstruction: Bool) -> DictationSessionDependencies {
        let routed = practice.route(
            unroutedDependencies(), appIsActive: NSApplication.shared.isActive && practiceIsShown,
            isStillShown: { [weak self] in self?.practiceIsShown == true })
        // A rewrite waiting for "Say how" takes the next session's words as its instruction.
        return capturesInstruction && selectionRewrite.capturesInstruction
            ? selectionRewrite.instructionDependencies(routed) : routed
    }

    func syncRewriteSelectionShortcut() {
        rewriteSelectionRegistration?.unregister()
        rewriteSelectionRegistration = nil
        let wanted = !isRecordingShortcut && dictationTriggersMayArm
            && defaults.bool(forKey: DictationController.defaultsKey)
            && defaults.bool(forKey: RewriteSelectionShortcut.defaultsKey)
        guard wanted, let fixedShortcutRegistrar else {
            rewriteSelectionShortcutIsUnavailable = false
            return
        }
        rewriteSelectionRegistration = fixedShortcutRegistrar(
            RewriteSelectionShortcut.setting, { [weak self] in self?.rewriteSelection() }, {})
        rewriteSelectionShortcutIsUnavailable = rewriteSelectionRegistration == nil
    }

    var rewriteSelectionShortcutBinding: Binding<Bool> {
        Binding(
            get: {
                _ = self.preferenceRevision
                return self.defaults.bool(forKey: RewriteSelectionShortcut.defaultsKey)
            },
            set: {
                self.store([RewriteSelectionShortcut.defaultsKey: $0])
                self.syncRewriteSelectionShortcut()
            })
    }

    func makeSelectionRewriteDependencies() -> SelectionRewriteController.Dependencies {
        let defaults = defaults
        let recipes = { DictationTextPreferences.recipes(in: defaults) }
        let replacements = {
            DictationTextRules.decode(replacements: defaults.string(forKey: DictationController.replacementsKey) ?? "")
        }
        let vocabulary = {
            DictationVocabularyNormalizer.parse(defaults.string(forKey: DictationController.vocabularyKey) ?? "")
        }
        var dependencies = usesTemporaryMeetingStore
            ? SelectionRewriteUITestFixture(arguments: launchArguments)
                .dependencies(admission: dictationAdmission, recipes: recipes)
            : liveSelectionRewriteDependencies(recipes: recipes, replacements: replacements, vocabulary: vocabulary)
        dependencies.startDictation = { [weak self] in self?.toggleDictation() }
        dependencies.finishDictation = { [weak self] in self?.controller.finishAndInsert() }
        dependencies.cancelDictation = { [weak self] in self?.controller.cancel() }
        dependencies.isDictating = { [weak self] in self?.controller.isActive ?? false }
        dependencies.capsuleIsShown = { [weak self] in self?.controller.panel.isShown ?? false }
        dependencies.liveInstruction = { [weak self] in
            (self?.controller.confirmedText ?? "", self?.controller.partialText ?? "")
        }
        return dependencies
    }

    private func liveSelectionRewriteDependencies(
        recipes: @escaping () -> [DictationRecipe],
        replacements: @escaping () -> [DictationReplacement],
        vocabulary: @escaping () -> [String]
    ) -> SelectionRewriteController.Dependencies {
        SelectionRewriteController.Dependencies(
            admission: dictationAdmission,
            capture: { await TextInserter.captureSelection() },
            polish: Self.selectionRewritePolish(
                polisher: dictationPolisher, replacements: replacements, vocabulary: vocabulary),
            recipes: recipes,
            protectedTerms: { replacements().map(\.replacement) },
            copyText: { TextInserter.copy($0) },
            registerKey: { keyCode, onPress in GlobalHotkey(keyCode: keyCode, modifiers: 0, onPress: onPress) })
    }
}

extension DictationFeature {
    /// Rewrite gets the same vocabulary and accent hints as dictation Polish.
    static func selectionRewritePolish(
        polisher: any DictationTextPolishing,
        replacements: @escaping () -> [DictationReplacement],
        vocabulary: @escaping () -> [String]
    ) -> (String, [String], String?) async -> DictationPolishOutcome {
        { text, protectedTerms, recipe in
            await PolishDictation(polisher: polisher, timeout: SelectionRewriteController.timeout)(
                text, protectedTerms: protectedTerms, vocabulary: vocabulary(), recipe: recipe,
                accentCorrections: replacements())
        }
    }
}

/// Disposable launches rewrite a fixed selection with no Accessibility, clipboard or engine.
@MainActor
struct SelectionRewriteUITestFixture {
    static let text = "Don't delete these notes."
    let selectsNothing: Bool
    let selectionChanges: Bool
    let wholeLine: Bool

    init(arguments: [String]) {
        selectsNothing = arguments.contains("-seed-rewrite-nothing-selected")
        selectionChanges = arguments.contains("-seed-rewrite-selection-changes")
        wholeLine = arguments.contains("-seed-rewrite-whole-line")
    }

    func dependencies(
        admission: DictationAdmission, recipes: @escaping () -> [DictationRecipe]
    ) -> SelectionRewriteController.Dependencies {
        let selectsNothing = selectsNothing
        let selectionChanges = selectionChanges
        let wholeLine = wholeLine
        return SelectionRewriteController.Dependencies(
            admission: admission,
            capture: {
                guard !selectsNothing else { return .failure(.nothingSelected) }
                let text = wholeLine ? Self.text + "\n" : Self.text
                return .success(CapturedSelection(
                    text: text, applicationName: "Rewrite test receiver",
                    revalidate: { selectionChanges ? .selectionChanged : nil },
                    destination: CapturedDictationDestination(
                        name: "Rewrite test receiver", canRetry: false) { _ in .verified },
                    requiresWholeLineConfirmation: wholeLine))
            },
            polish: { text, terms, recipe in
                let replacements = terms.map { DictationReplacement(trigger: $0, replacement: $0) }
                let request = DictationPolishRequest(text: text, replacements: replacements, recipe: recipe)
                return await DictationUITestFixture.polishing(nil, formatSpokenQuantities: false)(request)
            },
            recipes: recipes,
            protectedTerms: { [] },
            copyText: { _ in true },
            wait: DictationUITestFixture.waitHoldingFeedback)
    }
}
