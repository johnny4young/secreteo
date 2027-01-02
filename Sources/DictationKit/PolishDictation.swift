import Foundation

/// Why a dictation kept its clean text instead of the polished one.
public enum DictationPolishSkip: Equatable, Sendable {
    case tooShort
    case tooLong
    case unavailable(String)
    case timedOut
    case failed
    case changedMeaning(DictationPolishFidelity.Violation)

    /// A fixed tag for the timing log: never dictated text or an engine's message.
    public var diagnosticTag: String {
        switch self {
        case .tooShort: "tooShort"
        case .tooLong: "tooLong"
        case .unavailable: "unavailable"
        case .timedOut: "timedOut"
        case .failed: "failed"
        case .changedMeaning(let violation): "changedMeaning.\(violation)"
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
    /// False after Clean, which already wrote every list the destination may take.
    @TaskLocal public static var mayStartList = true
    /// Spelling hints read near the cursor for this session, sent to the model but never protected.
    @TaskLocal public static var contextTerms: [String] = []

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
        guard DictationPolishFidelity.words(in: clean).count >= Self.minimumWords else { return .kept(.tooShort) }
        guard clean.count <= Self.maximumCharacters else { return .kept(.tooLong) }
        let candidate: String
        do {
            guard let result = try await withDeadline(timeout, {
                try await polisher.polish(
                    clean, recipe: recipe, vocabulary: literalPhrases + vocabulary,
                    accentCorrections: accentCorrections)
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
        var seen = Set<String>()
        let allProtected = (protectedTerms + vocabulary + accentCorrections.map(\.replacement))
            .filter { seen.insert($0).inserted }
        func violation(in candidate: String) -> DictationPolishFidelity.Violation? {
            DictationPolishFidelity.violation(
                original: clean, candidate: candidate, protectedTerms: allProtected, literalPhrases: literalPhrases,
                contextTerms: Self.contextTerms, allowsRestructuring: recipe != nil, mayStartList: Self.mayStartList)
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
