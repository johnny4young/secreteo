import DictationKit
import Foundation
import Testing

struct DictationDictionaryBackupTests {
    @Test
    func roundTripEncodesDecodesAndMergesNonDestructively() throws {
        let backup = DictationDictionaryBackup(
            vocabulary: [
                "FastAPI", "fastapi", "C++", "C#", "snake_case", "TCP/IP", "@handle",
                "resume", "bad,comma", "line\nbreak", "...", "---", "'"
            ],
            replacements: [
                DictationReplacement(trigger: "fase API", replacement: "OldAPI"),
                DictationReplacement(trigger: "my snippet", replacement: "    let x = 1\n    return x"),
                DictationReplacement(trigger: "multi\nline", replacement: "Rejected")
            ])
        #expect(backup.vocabulary == ["FastAPI", "C++", "C#", "snake_case", "TCP/IP", "@handle", "resume"])
        #expect(backup.replacements == [
            DictationReplacement(trigger: "fase API", replacement: "OldAPI"),
            DictationReplacement(trigger: "my snippet", replacement: "    let x = 1\n    return x")
        ])

        let encoded = try backup.encode()
        let decoded = try DictationDictionaryBackup.decode(encoded)
        #expect(decoded == backup)

        // Existing user casing, accents, and replacement targets are preserved on import.
        let merged = decoded.merging(
            intoVocabulary: "fastapi, résumé, Kubernetes",
            replacements: [
                DictationReplacement(trigger: "fase api", replacement: "FastAPI"),
                DictationReplacement(trigger: "kubernetis", replacement: "Kubernetes")
            ])
        #expect(merged.vocabulary == "fastapi, résumé, Kubernetes, C++, C#, snake_case, TCP/IP, @handle, resume")
        #expect(merged.replacements == [
            DictationReplacement(trigger: "fase api", replacement: "FastAPI"),
            DictationReplacement(trigger: "kubernetis", replacement: "Kubernetes"),
            DictationReplacement(trigger: "my snippet", replacement: "    let x = 1\n    return x")
        ])
        #expect(merged.importedVocabularyCount == 6)
        #expect(merged.importedReplacementCount == 1)
        #expect(merged.skippedAtLimitCount == 0)
    }

    @Test
    func encodeHandlesMaximumAllowedEntriesWithinByteLimit() throws {
        let vocab = (1...DictationDictionaryBackup.maximumVocabularyTerms).map { "Term-\($0)" }
        let longBody = String(repeating: "a", count: DictationDictionaryBackup.maximumReplacementCharacters)
        let replacements = (1...DictationDictionaryBackup.maximumReplacements).map {
            DictationReplacement(trigger: "trigger \($0)", replacement: longBody)
        }
        let backup = DictationDictionaryBackup(vocabulary: vocab, replacements: replacements)
        let data = try backup.encode()
        let decoded = try DictationDictionaryBackup.decode(data)
        #expect(decoded.vocabulary.count == DictationDictionaryBackup.maximumVocabularyTerms)
        #expect(decoded.replacements.count == DictationDictionaryBackup.maximumReplacements)
    }

    @Test
    func decodeRejectsUnsupportedVersionOversizeEmptyAndMalformedPayloads() {
        #expect(throws: DictationDictionaryBackup.Failure.tooLarge) {
            _ = try DictationDictionaryBackup.decode(
                Data(repeating: 0x20, count: DictationDictionaryBackup.maximumBytes + 1))
        }
        #expect(throws: DictationDictionaryBackup.Failure.unsupportedVersion(99)) {
            _ = try DictationDictionaryBackup.decode(Data(#"{"version":99,"vocabulary":["Secreteo"]}"#.utf8))
        }
        #expect(throws: DictationDictionaryBackup.Failure.invalidFormat) {
            _ = try DictationDictionaryBackup.decode(Data(#"{"version":0,"vocabulary":["Secreteo"]}"#.utf8))
        }
        #expect(throws: DictationDictionaryBackup.Failure.invalidFormat) {
            _ = try DictationDictionaryBackup.decode(Data(#"{"version":1,"unrelated":true}"#.utf8))
        }
        #expect(throws: DictationDictionaryBackup.Failure.empty) {
            _ = try DictationDictionaryBackup.decode(Data(#"{"version":1,"vocabulary":[],"replacements":[]}"#.utf8))
        }
        #expect(throws: DictationDictionaryBackup.Failure.invalidFormat) {
            _ = try DictationDictionaryBackup.decode(Data("not json".utf8))
        }
    }

    @Test
    func mergeRespectsVocabularyAndReplacementCapsAndReportsSkippedCount() {
        let existingVocab = (1...100).map { "Term\($0)" }.joined(separator: ", ")
        let backup = DictationDictionaryBackup(vocabulary: ["ExtraTerm", "term1"], replacements: [])
        let merged = backup.merging(intoVocabulary: existingVocab, replacements: [])
        #expect(DictationVocabularyNormalizer.parse(merged.vocabulary).count == 100)
        #expect(merged.vocabulary.hasPrefix("Term1,"))
        #expect(!merged.vocabulary.contains("ExtraTerm"))
        #expect(merged.importedVocabularyCount == 0)
        #expect(merged.skippedAtLimitCount == 1)
    }

    @Test
    func decodedBackupDeduplicatesBeforeCappingAndCountsOverlongAndExcessEntries() throws {
        let existingVocab = (1...50).map { "Term\($0)" }.joined(separator: ", ")
        let incomingVocab = (1...50).map { "Term\($0)" }
            + (51...120).map { "Term\($0)" }
            + [String(repeating: "a", count: DictationDictionaryBackup.maximumVocabularyTermCharacters + 1)]
        let data = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "vocabulary": incomingVocab
        ] as [String: Any])

        let backup = try DictationDictionaryBackup.decode(data)
        let merged = backup.merging(intoVocabulary: existingVocab, replacements: [])
        #expect(DictationVocabularyNormalizer.parse(merged.vocabulary).count == 100)
        #expect(merged.importedVocabularyCount == 50)
        // 20 new terms beyond the 100 cap + 1 overlong entry.
        #expect(merged.skippedAtLimitCount == 21)
    }

    @Test
    func omittedCountNamesDistinctEntriesBeyondTheBackupLimits() {
        let vocabulary = (1...101).map { "T\($0)" } + ["🚀", "t1", String(repeating: "a", count: 65)]
        let replacements = [
            DictationReplacement(trigger: "sig", replacement: String(repeating: "x", count: 2_001)),
            DictationReplacement(trigger: "ok", replacement: "fine")
        ]
        #expect(DictationDictionaryBackup.omittedCount(vocabulary: vocabulary, replacements: replacements) == 4)
        #expect(DictationDictionaryBackup.omittedCount(vocabulary: ["FastAPI", "fastapi"], replacements: []) == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func decodeOfManyUniqueTriggersStaysLinear() throws {
        let rules = (0..<20_000).map { ["trigger": "t\($0)", "replacement": "x"] }
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "replacements": rules] as [String: Any])

        let clock = ContinuousClock()
        let elapsed = try clock.measure { _ = try DictationDictionaryBackup.decode(data) }
        #expect(elapsed < .seconds(2))
    }
}
