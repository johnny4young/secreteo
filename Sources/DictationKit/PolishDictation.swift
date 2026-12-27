import Foundation

/// Why a dictation kept its clean text instead of the polished one.
public enum DictationPolishSkip: Equatable, Sendable {
    case tooShort
    case tooLong
    case unavailable(String)
    case timedOut
    case failed
    case changedMeaning(DictationPolishFidelity.Violation)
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
        recipe: String? = nil,
        accentCorrections: [DictationReplacement] = [],
        literalTerms: [String] = [],
        formatSpokenQuantities: Bool = false
    ) async -> DictationPolishOutcome {
        guard DictationPolishFidelity.words(in: clean).count >= Self.minimumWords else { return .kept(.tooShort) }
        guard clean.count <= Self.maximumCharacters else { return .kept(.tooLong) }
        let candidate: String
        do {
            guard let result = try await withDeadline(timeout, {
                try await polisher.polish(
                    clean, recipe: recipe, vocabulary: vocabulary, accentCorrections: accentCorrections)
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
        let formattedCandidate: String
        if formatSpokenQuantities {
            let precomposed = candidate.precomposedStringWithCanonicalMapping
            let excluded = Self.excludedSpans(
                for: literalTerms + protectedTerms + accentCorrections.map(\.replacement),
                in: precomposed)
            let formatted = DictationSpokenQuantities.applying(to: precomposed, excludedRanges: excluded)
            formattedCandidate = formatted == precomposed ? candidate : formatted
        } else {
            formattedCandidate = candidate
        }
        let allowsRestructuring = recipe != nil
        if let violation = DictationPolishFidelity.violation(
            original: clean,
            candidate: formattedCandidate,
            protectedTerms: allProtected,
            literalTerms: literalTerms,
            allowsRestructuring: allowsRestructuring) {
            if violation == .numbers, formattedCandidate != candidate {
                let rawViolation = DictationPolishFidelity.violation(
                    original: clean,
                    candidate: candidate,
                    protectedTerms: allProtected,
                    literalTerms: literalTerms,
                    allowsRestructuring: allowsRestructuring)
                guard let rawViolation else { return .polished(candidate) }
                return .kept(.changedMeaning(rawViolation))
            }
            return .kept(.changedMeaning(violation))
        }
        return .polished(formattedCandidate)
    }

    private static func excludedSpans(for terms: [String], in text: String) -> [Range<String.Index>] {
        let unique = Array(Set(terms.map {
            $0.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }))
        guard !unique.isEmpty, !text.isEmpty else { return [] }
        let alternatives = unique.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        let pattern = "(?<![\\p{L}\\p{N}])(?:\(alternatives))(?![\\p{L}\\p{N}])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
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
