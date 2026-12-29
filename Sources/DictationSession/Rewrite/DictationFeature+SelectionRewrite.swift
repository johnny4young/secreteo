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
            registerKey: { keyCode, onPress in GlobalHotkey(keyCode: keyCode, modifiers: 0, onPress: onPress) },
            translate: Self.selectionRewriteTranslate(
                translator: AppleDictationTranslator(), replacements: replacements, vocabulary: vocabulary))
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

    /// Rewrite translation protects vocabulary and name-like replacements while allowing prose replacements to translate.
    static func selectionRewriteTranslate(
        translator: any DictationTextTranslating,
        replacements: @escaping () -> [DictationReplacement],
        vocabulary: @escaping () -> [String]
    ) -> (String, String?, String) async -> DictationTranslationOutcome {
        { text, source, target in
            var seen: Set<String> = []
            let protectedTerms = (vocabulary() + DictationPolishFidelity.nameLikeReplacements(replacements()))
                .filter { seen.insert($0).inserted }
            return await TranslateDictation(translator: translator, timeout: SelectionRewriteController.timeout)(
                text, source: source, target: target, checksFidelity: true, protectedTerms: protectedTerms)
        }
    }
}

/// Disposable launches rewrite a fixed selection with no Accessibility, clipboard or engine.
@MainActor
struct SelectionRewriteUITestFixture {
    nonisolated static let text = "Don't delete these notes."
    nonisolated static let spanishText = "No borres estas notas."
    let selectsNothing: Bool
    let selectionChanges: Bool
    let wholeLine: Bool
    let spanish: Bool
    let translationIsMissing: Bool

    init(arguments: [String]) {
        selectsNothing = arguments.contains("-seed-rewrite-nothing-selected")
        selectionChanges = arguments.contains("-seed-rewrite-selection-changes")
        wholeLine = arguments.contains("-seed-rewrite-whole-line")
        spanish = arguments.contains("-seed-rewrite-spanish")
        translationIsMissing = arguments.contains("-seed-dictation-translate-missing")
    }

    func dependencies(
        admission: DictationAdmission, recipes: @escaping () -> [DictationRecipe]
    ) -> SelectionRewriteController.Dependencies {
        let selectsNothing = selectsNothing
        let selectionChanges = selectionChanges
        let wholeLine = wholeLine
        let spanish = spanish
        let translator = FixtureTranslator(isMissing: translationIsMissing)
        let translate = TranslateDictation(translator: translator, timeout: SelectionRewriteController.timeout)
        return SelectionRewriteController.Dependencies(
            admission: admission,
            capture: {
                guard !selectsNothing else { return .failure(.nothingSelected) }
                let baseText = spanish ? Self.spanishText : Self.text
                let text = wholeLine ? baseText + "\n" : baseText
                return .success(CapturedSelection(
                    text: text, applicationName: "Rewrite test receiver",
                    revalidate: { selectionChanges ? .selectionChanged : nil },
                    destination: CapturedDictationDestination(
                        name: "Rewrite test receiver", canRetry: false) { _ in .verified },
                    requiresWholeLineConfirmation: wholeLine))
            },
            polish: { text, terms, recipe in
                let replacements = terms.map { DictationReplacement(trigger: $0, replacement: $0) }
                return await DictationUITestFixture.polishing(nil)(text, replacements, [], recipe, [])
            },
            recipes: recipes,
            protectedTerms: { [] },
            copyText: { _ in true },
            wait: DictationUITestFixture.waitHoldingFeedback,
            translate: { text, source, target in
                await translate(text, source: source, target: target, checksFidelity: true)
            },
            translationIsSupportedOS: AppleDictationTranslator.isSupportedOS)
    }

    private struct FixtureTranslator: DictationTextTranslating {
        let isMissing: Bool

        func translate(_ text: String, from source: String, to target: String) async throws -> String {
            guard AppleDictationTranslator.isSupportedOS else {
                throw DictationTranslationUnavailable(.unsupportedOS)
            }
            guard !isMissing else { throw DictationTranslationUnavailable(.notInstalled) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let pairs = [SelectionRewriteUITestFixture.spanishText: SelectionRewriteUITestFixture.text]
            return pairs[trimmed] ?? pairs.first { $0.value == trimmed }?.key ?? "[\(target)] \(trimmed)"
        }
    }
}
