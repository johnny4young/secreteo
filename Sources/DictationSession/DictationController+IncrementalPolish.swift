import DictationKit
import Foundation

extension DictationController {
    func configureIncrementalPolish(dependencies: DictationSessionDependencies) {
        // Left unconfigured, the runner sends nothing before Stop.
        guard dependencies.mayPolishLive() else { return }
        let polish = chunkPolisher(dependencies)
        incrementalPolish.configure { @MainActor text, policy, literalPhrases in
            // Asked again for each chunk: the engine or the Mac's state may have changed since the last one.
            guard dependencies.mayPolishLive() else { return .kept(.failed) }
            return await polish(text, policy, literalPhrases)
        }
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
        guard textPolicy.mode == .polish,
              textPolicy.polishRecipe == nil,
              !textPolicySealed,
              screenVocabularyTask == nil,
              browserDomainTask == nil else { return }
        incrementalPolish.schedule(policy: currentPolishPolicyKey()) { [textPolicy] in
            (textPolicy.applying(to: rawConfirmed), textPolicy.literalPhrases(in: rawConfirmed))
        }
    }

    func handleIncrementalPolishPolicyChange() {
        if textPolicy.mode == .polish, textPolicy.polishRecipe == nil {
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
        await incrementalPolish.finish(
            cleanText: clean,
            literalPhrases: textPolicy.literalPhrases(in: original),
            policy: currentPolishPolicyKey(),
            polisher: chunkPolisher(dependencies))
    }

    private func chunkPolisher(
        _ dependencies: DictationSessionDependencies
    ) -> DictationIncrementalPolish.ChunkPolisher {
        { @MainActor text, policy, literalPhrases in
            await dependencies.polishDictation(
                text, policy.replacements, policy.vocabulary, policy.recipe, literalPhrases)
        }
    }
}
