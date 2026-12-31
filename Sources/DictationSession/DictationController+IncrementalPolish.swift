import DictationKit
import Foundation

extension DictationController {
    func configureIncrementalPolish(dependencies: DictationSessionDependencies) {
        // Left unconfigured, the runner sends nothing before Stop.
        guard let polishChunk = dependencies.polishChunk,
              dependencies.physicalMemory >= DictationModelMemory.liveCapturePolishFloorBytes else { return }
        incrementalPolish.configure(polisher: polishChunk)
    }

    func currentPolishPolicyKey() -> DictationPolishPolicyKey {
        DictationPolishPolicyKey(
            mode: textPolicy.mode,
            recipe: textPolicy.polishRecipe?.instruction,
            replacements: textPolicy.replacements,
            vocabulary: textPolicy.effectiveVocabulary,
            writesAmounts: textPolicy.writesAmounts)
    }

    func updateIncrementalPolish(rawConfirmed: String) {
        guard let dependencies,
              dependencies.polishChunk != nil,
              textPolicy.mode == .polish,
              textPolicy.polishRecipe == nil,
              !textPolicySealed,
              screenVocabularyTask == nil,
              browserDomainTask == nil else { return }
        incrementalPolish.schedule(policy: currentPolishPolicyKey()) { [textPolicy] in
            (textPolicy.applying(to: rawConfirmed), textPolicy.literalPhrases(in: rawConfirmed))
        }
    }

    func handleIncrementalPolishPolicyChange() {
        if textPolicy.mode == .polish, textPolicy.polishRecipe == nil, dependencies?.polishChunk != nil {
            updateIncrementalPolish(rawConfirmed: confirmedText)
        } else {
            incrementalPolish.invalidate()
        }
    }

    func runChunkedPolish(
        _ clean: String,
        original: String,
        dependencies: DictationSessionDependencies
    ) async -> DictationIncrementalPolishResult {
        let policy = currentPolishPolicyKey()
        let literalPhrases = textPolicy.literalPhrases(in: original)
        let fallbackPolisher: DictationIncrementalPolish.ChunkPolisher = { [weak self] text, options in
            await self?.invokeFallbackPolish(text: text, options: options, writesAmounts: policy.writesAmounts)
                ?? .kept(.failed)
        }
        return await incrementalPolish.finish(
            cleanText: clean,
            literalPhrases: literalPhrases,
            policy: policy,
            polisher: dependencies.polishChunk ?? fallbackPolisher)
    }

    private func invokeFallbackPolish(
        text: String,
        options: DictationPolishOptions,
        writesAmounts: Bool
    ) async -> DictationPolishOutcome {
        guard let dependencies else { return .kept(.failed) }
        return await PolishDictation.$writesAmounts.withValue(writesAmounts) {
            await dependencies.polishDictation(
                text, options.accentCorrections, options.vocabulary, options.recipe, options.literalPhrases)
        }
    }
}
