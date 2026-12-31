import Foundation

/// Why a dictation kept its clean text instead of the polished one.
public enum DictationPolishSkip: Equatable, Sendable {
    case tooShort
    case tooLong
    case unavailable(String)
    case timedOut
    case failed
    case changedMeaning(DictationPolishFidelity.Violation)

    /// Fixed content-free tag for timing logs and diagnostics; never includes dictated text or error strings.
    public var diagnosticTag: String {
        switch self {
        case .tooShort: "tooShort"
        case .tooLong: "tooLong"
        case .unavailable: "unavailable"
        case .timedOut: "timedOut"
        case .failed: "failed"
        case .changedMeaning(.numbers): "changedMeaning.numbers"
        case .changedMeaning(.identifiers): "changedMeaning.identifiers"
        case .changedMeaning(.protectedTerm): "changedMeaning.protectedTerm"
        case .changedMeaning(.negation): "changedMeaning.negation"
        case .changedMeaning(.length): "changedMeaning.length"
        case .changedMeaning(.language): "changedMeaning.language"
        case .changedMeaning(.preamble): "changedMeaning.preamble"
        case .changedMeaning(.empty): "changedMeaning.empty"
        case .changedMeaning(.answeredQuestion): "changedMeaning.answeredQuestion"
        case .changedMeaning(.addedContent): "changedMeaning.addedContent"
        case .changedMeaning(.repeatedContext): "changedMeaning.repeatedContext"
        }
    }
}

public enum DictationPolishOutcome: Equatable, Sendable {
    case polished(String)
    case kept(DictationPolishSkip)
}

/// Polishes one clean dictation within a deadline. Every failure keeps the clean text:
/// the caller pastes either the validated rewrite or exactly what clean produced.
public struct PolishDictation: Sendable {
    public static let timeout: Duration = .seconds(5)
    public static let minimumWords = 3
    public static let maximumCharacters = 2_000

    /// False while amounts stay in words, so none is written to save a rewrite.
    @TaskLocal public static var writesAmounts = true

    private let polisher: any DictationTextPolishing
    private let timeout: Duration

    public init(polisher: any DictationTextPolishing, timeout: Duration = Self.timeout) {
        self.polisher = polisher
        self.timeout = timeout
    }

    /// A `recipe` reshapes the text as the user asked; facts and personal vocabulary stay fixed.
    public func callAsFunction(
        _ clean: String,
        protectedTerms: [String] = [],
        vocabulary: [String] = [],
        literalPhrases: [String] = [],
        recipe: String? = nil,
        accentCorrections: [DictationReplacement] = []
    ) async -> DictationPolishOutcome {
        await callAsFunction(
            clean,
            options: DictationPolishOptions(
                protectedTerms: protectedTerms,
                vocabulary: vocabulary,
                literalPhrases: literalPhrases,
                recipe: recipe,
                accentCorrections: accentCorrections))
    }

    public func callAsFunction(
        _ clean: String,
        options: DictationPolishOptions
    ) async -> DictationPolishOutcome {
        guard DictationPolishFidelity.words(in: clean).count >= Self.minimumWords else { return .kept(.tooShort) }
        guard clean.count <= Self.maximumCharacters else { return .kept(.tooLong) }
        let candidate: String
        do {
            guard let result = try await withDeadline(timeout, {
                try await polisher.polish(clean, options: options)
            })
            else {
                return .kept(.timedOut)
            }
            candidate = result.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let unavailable as DictationPolishUnavailable {
            return .kept(.unavailable(unavailable.reason))
        } catch {
            return .kept(.failed)
        }
        if let context = options.previousContext?.trimmingCharacters(in: .whitespacesAndNewlines),
           !context.isEmpty,
           DictationPolishFidelity.repeatsContextPrefix(original: clean, candidate: candidate, context: context) {
            return .kept(.changedMeaning(.repeatedContext))
        }
        var seen = Set<String>()
        let allProtected = (options.protectedTerms + options.vocabulary + options.accentCorrections.map(\.replacement))
            .filter { seen.insert($0).inserted }
        func violation(in candidate: String) -> DictationPolishFidelity.Violation? {
            DictationPolishFidelity.violation(
                original: clean, candidate: candidate, protectedTerms: allProtected,
                literalPhrases: options.literalPhrases, allowsRestructuring: options.recipe != nil)
        }
        guard let broken = violation(in: candidate) else { return .polished(candidate) }
        guard Self.writesAmounts else { return .kept(.changedMeaning(broken)) }
        // Models like to spell "$20" out again.
        let formatted = DictationSpokenQuantities.applying(to: candidate)
        if broken == .numbers, formatted != candidate, violation(in: formatted) == nil { return .polished(formatted) }
        return .kept(.changedMeaning(broken))
    }

    /// Nil when the deadline wins; the losing branch is cancelled either way.
    private func withDeadline(
        _ limit: Duration, _ operation: @escaping @Sendable () async throws -> String
    ) async throws -> String? {
        try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: limit)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { return nil }
            return first
        }
    }
}
