import Foundation

/// Per-call hints and optional read-only context passed alongside a Polish chunk.
public struct DictationPolishOptions: Equatable, Sendable {
    public var protectedTerms: [String]
    public var vocabulary: [String]
    public var literalPhrases: [String]
    public var recipe: String?
    public var accentCorrections: [DictationReplacement]
    public var previousContext: String?

    public init(
        protectedTerms: [String] = [],
        vocabulary: [String] = [],
        literalPhrases: [String] = [],
        recipe: String? = nil,
        accentCorrections: [DictationReplacement] = [],
        previousContext: String? = nil
    ) {
        self.protectedTerms = protectedTerms
        self.vocabulary = vocabulary
        self.literalPhrases = literalPhrases
        self.recipe = recipe
        self.accentCorrections = accentCorrections
        self.previousContext = previousContext
    }
}
