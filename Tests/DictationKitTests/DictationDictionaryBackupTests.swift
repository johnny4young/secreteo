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
        #expect(merged.skipped == DictationDictionaryBackup.Skipped())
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
        #expect(merged.skipped == DictationDictionaryBackup.Skipped(vocabularyAtLimit: 1))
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
        #expect(merged.skipped == DictationDictionaryBackup.Skipped(vocabularyAtLimit: 20, tooLong: 1))
    }

    @Test(arguments: [false, true], [false, true])
    func everyNewEntryIsImportedAtTheLimitOrTooLong(isVocabulary: Bool, isFull: Bool) {
        let limit = isVocabulary
            ? DictationDictionaryBackup.maximumVocabularyTerms : DictationDictionaryBackup.maximumReplacements
        let longest = isVocabulary
            ? DictationDictionaryBackup.maximumVocabularyTermCharacters
            : DictationDictionaryBackup.maximumTriggerCharacters
        let stored = isFull ? (1...limit).map { "Stored\($0)" } : []
        let long = String(repeating: "a", count: longest + 1)
        // The long entry is one new entry, however often it is repeated.
        let incoming = ["New1", "New2", long, " \(long.uppercased()) "]
        func rules(_ keys: [String]) -> [DictationReplacement] {
            keys.map { DictationReplacement(trigger: $0, replacement: "x") }
        }

        let merged = DictationDictionaryMerge.merge(
            vocabulary: isVocabulary ? incoming : [],
            replacements: isVocabulary ? [] : rules(incoming),
            intoVocabulary: isVocabulary ? stored.joined(separator: ", ") : "",
            replacements: isVocabulary ? [] : rules(stored))

        let imported = merged.importedVocabularyCount + merged.importedReplacementCount
        #expect(imported == (isFull ? 0 : 2))
        #expect(merged.skipped == DictationDictionaryBackup.Skipped(
            vocabularyAtLimit: isFull && isVocabulary ? 2 : 0,
            replacementsAtLimit: isFull && !isVocabulary ? 2 : 0,
            tooLong: 1))
        #expect(merged.skipped.hitsLimit == isFull)
    }

    @Test
    func anOverlongEntryTheUserAlreadyHasIsNotSkipped() {
        let term = String(repeating: "a", count: DictationDictionaryBackup.maximumVocabularyTermCharacters + 1)
        let rule = DictationReplacement(
            trigger: "sig",
            replacement: String(repeating: "b", count: DictationDictionaryBackup.maximumReplacementCharacters + 1))

        let merged = DictationDictionaryMerge.merge(
            vocabulary: [term.uppercased()], replacements: [rule], intoVocabulary: term, replacements: [rule])

        #expect(merged.skipped == DictationDictionaryBackup.Skipped())
    }

    @Test(arguments: [false, true])
    func aTriggerGivenBothOverlongAndFittingCountsOnce(isFull: Bool) {
        let stored = isFull
            ? (1...DictationDictionaryBackup.maximumReplacements).map {
                DictationReplacement(trigger: "t\($0)", replacement: "x")
            } : []
        let long = String(repeating: "b", count: DictationDictionaryBackup.maximumReplacementCharacters + 1)

        let merged = DictationDictionaryMerge.merge(
            vocabulary: [],
            replacements: [
                DictationReplacement(trigger: "sig", replacement: long),
                DictationReplacement(trigger: "Sig", replacement: "fits")
            ],
            intoVocabulary: "", replacements: stored)

        #expect(merged.importedReplacementCount == (isFull ? 0 : 1))
        #expect(merged.skipped == DictationDictionaryBackup.Skipped(replacementsAtLimit: isFull ? 1 : 0))
    }

    @Test(arguments: [false, true])
    func anOverlongRuleIsReportedWhenAnOlderOneTakesItsPlace(isStored: Bool) {
        let long = String(repeating: "b", count: DictationDictionaryBackup.maximumReplacementCharacters + 1)

        let merged = DictationDictionaryMerge.merge(
            vocabulary: [],
            replacements: [
                DictationReplacement(trigger: "sig", replacement: "old"),
                DictationReplacement(trigger: "Sig", replacement: long)
            ],
            intoVocabulary: "",
            replacements: isStored ? [DictationReplacement(trigger: "SIG", replacement: "mine")] : [])

        #expect(merged.replacements.map(\.replacement) == [isStored ? "mine" : "old"])
        #expect(merged.skipped == DictationDictionaryBackup.Skipped(tooLong: isStored ? 0 : 1))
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

    @Test
    func planListsCandidatesAndFreeSlotsWithoutMutatingStoredLists() {
        let limit = DictationDictionaryBackup.maximumVocabularyTerms
        let stored = (1...(limit - 2)).map { "Own\($0)" }.joined(separator: ", ")
        let longTerm = String(repeating: "a", count: DictationDictionaryBackup.maximumVocabularyTermCharacters + 1)
        let incomingVocab = ["Own1", "Alpha", "alpha", "Beta", "Gamma", longTerm]
        let storedRules = [DictationReplacement(trigger: "kognosus", replacement: "Cognosos")]
        let incomingRules = [
            DictationReplacement(trigger: "Kognosus", replacement: "Other"),
            DictationReplacement(trigger: "portavos", replacement: "Portavoz")
        ]

        let plan = DictationDictionaryMerge.plan(
            vocabulary: incomingVocab, replacements: incomingRules,
            intoVocabulary: stored, replacements: storedRules)

        #expect(plan.vocabularyCandidates == ["Alpha", "Beta", "Gamma"])
        #expect(plan.vocabularyFreeSlots == 2)
        #expect(plan.vocabularyOverflows)
        #expect(plan.replacementCandidates == [DictationReplacement(trigger: "portavos", replacement: "Portavoz")])
        #expect(plan.replacementFreeSlots == DictationDictionaryBackup.maximumReplacements - 1)
        #expect(!plan.replacementsOverflow)
        #expect(plan.hasSelectableEntries)
        #expect(plan.tooLongCount == 1)

        // Legacy over-limit stored lists clamp free slots to zero.
        let overLimitVocab = (1...(limit + 5)).map { "Legacy\($0)" }.joined(separator: ", ")
        let clamped = DictationDictionaryMerge.plan(
            vocabulary: ["Extra"], replacements: [], intoVocabulary: overLimitVocab, replacements: [])
        #expect(clamped.vocabularyFreeSlots == 0)
        #expect(clamped.vocabularyOverflows)
        #expect(!clamped.hasSelectableEntries)
    }

    @Test
    func vocabularyFullWithFreeReplacementSlotsAndNoCandidatesHasNoSelectableEntries() {
        let fullVocab = (1...DictationDictionaryBackup.maximumVocabularyTerms)
            .map { "Term\($0)" }.joined(separator: ", ")

        let plan = DictationDictionaryMerge.plan(
            vocabulary: ["Waiting1", "Waiting2"], replacements: [],
            intoVocabulary: fullVocab, replacements: [])

        #expect(plan.vocabularyFreeSlots == 0)
        #expect(plan.vocabularyOverflows)
        #expect(plan.replacementFreeSlots == DictationDictionaryBackup.maximumReplacements)
        #expect(!plan.replacementsOverflow)
        #expect(!plan.hasSelectableEntries)
    }

    @Test
    func selectedImportPicksChosenVocabularyTermInsteadOfRemovedPortavozTerm() {
        let limit = DictationDictionaryBackup.maximumVocabularyTerms
        let half = limit / 2
        let own = (1...half).map { "Own\($0)" }.joined(separator: ", ")
        let portavoz = (1...limit).map { "P\($0)" }

        let firstImport = DictationDictionaryMerge.merge(
            vocabulary: portavoz, replacements: [], intoVocabulary: own, replacements: [])
        #expect(firstImport.importedVocabularyCount == half)
        #expect(firstImport.skipped.vocabularyAtLimit == half)

        let afterRemoval = DictationVocabularyNormalizer.parse(firstImport.vocabulary)
            .filter { $0 != "P10" }
            .joined(separator: ", ")
        let plan = DictationDictionaryMerge.plan(
            vocabulary: portavoz, replacements: [], intoVocabulary: afterRemoval, replacements: [])
        #expect(plan.vocabularyFreeSlots == 1)
        #expect(plan.vocabularyOverflows)
        #expect(plan.vocabularyCandidates.first == "P10")
        #expect(plan.vocabularyCandidates.contains("P51"))

        let secondImport = DictationDictionaryMerge.merge(
            vocabulary: portavoz, replacements: [],
            intoVocabulary: afterRemoval, replacements: [],
            selecting: .init(vocabulary: ["P51"]))
        let finalTerms = DictationVocabularyNormalizer.parse(secondImport.vocabulary)
        #expect(finalTerms.count == limit)
        #expect(finalTerms.contains("P51"))
        #expect(!finalTerms.contains("P10"))
        #expect(secondImport.importedVocabularyCount == 1)
        #expect(secondImport.skipped == DictationDictionaryBackup.Skipped())
    }

    @Test
    func selectedImportPicksChosenReplacementInsteadOfRemovedPortavozRule() {
        let limit = DictationDictionaryBackup.maximumReplacements
        let half = limit / 2
        let own = (1...half).map { DictationReplacement(trigger: "own\($0)", replacement: "Own\($0)") }
        let portavoz = (1...limit).map { DictationReplacement(trigger: "r\($0)", replacement: "R\($0)") }

        let firstImport = DictationDictionaryMerge.merge(
            vocabulary: [], replacements: portavoz, intoVocabulary: "", replacements: own)
        #expect(firstImport.importedReplacementCount == half)
        #expect(firstImport.skipped.replacementsAtLimit == half)

        let afterRemoval = firstImport.replacements.filter { $0.trigger != "r10" }
        let plan = DictationDictionaryMerge.plan(
            vocabulary: [], replacements: portavoz, intoVocabulary: "", replacements: afterRemoval)
        #expect(plan.replacementFreeSlots == 1)
        #expect(plan.replacementsOverflow)
        #expect(plan.replacementCandidates.first?.trigger == "r10")
        #expect(plan.replacementCandidates.contains { $0.trigger == "r251" })

        let secondImport = DictationDictionaryMerge.merge(
            vocabulary: [], replacements: portavoz,
            intoVocabulary: "", replacements: afterRemoval,
            selecting: .init(replacementTriggers: ["r251"]))
        #expect(secondImport.replacements.count == limit)
        #expect(secondImport.replacements.contains { $0.trigger == "r251" })
        #expect(!secondImport.replacements.contains { $0.trigger == "r10" })
        #expect(secondImport.importedReplacementCount == 1)
        #expect(secondImport.skipped == DictationDictionaryBackup.Skipped())
    }

    @Test
    func emptySelectionImportsNothingAndReportsZeroLimitSkips() {
        let storedVocab = (1...(DictationDictionaryBackup.maximumVocabularyTerms - 1))
            .map { "Term\($0)" }.joined(separator: ", ")
        let storedRules = (1...(DictationDictionaryBackup.maximumReplacements - 1))
            .map { DictationReplacement(trigger: "t\($0)", replacement: "R\($0)") }
        let incomingRules = [
            DictationReplacement(trigger: "new1", replacement: "New1"),
            DictationReplacement(trigger: "new2", replacement: "New2")
        ]

        let merged = DictationDictionaryMerge.merge(
            vocabulary: ["NewA", "NewB"], replacements: incomingRules,
            intoVocabulary: storedVocab, replacements: storedRules,
            selecting: .init(vocabulary: [], replacementTriggers: []))

        #expect(merged.importedVocabularyCount == 0)
        #expect(merged.importedReplacementCount == 0)
        #expect(merged.skipped == DictationDictionaryBackup.Skipped())
        #expect(!merged.vocabulary.contains("NewA"))
        #expect(!merged.replacements.contains { $0.trigger == "new1" })
    }

    @Test
    func partialSelectionWithUnusedSlotsReportsZeroLimitSkips() {
        let storedVocab = (1...(DictationDictionaryBackup.maximumVocabularyTerms - 2))
            .map { "Term\($0)" }.joined(separator: ", ")

        let merged = DictationDictionaryMerge.merge(
            vocabulary: ["A", "B", "C", "D"], replacements: [],
            intoVocabulary: storedVocab, replacements: [],
            selecting: .init(vocabulary: ["C"]))

        let terms = DictationVocabularyNormalizer.parse(merged.vocabulary)
        #expect(merged.importedVocabularyCount == 1)
        #expect(terms.contains("C"))
        #expect(!terms.contains("A"))
        #expect(merged.skipped == DictationDictionaryBackup.Skipped())
    }

    @Test
    func selectionRespectsUnicodeNormalizationCaseFoldingAndLiveLimit() {
        let storedVocab = (1...(DictationDictionaryBackup.maximumVocabularyTerms - 2))
            .map { "Term\($0)" }.joined(separator: ", ")
        // Decomposed NFD matches canonical precomposed Café, while Masse and Maße stay distinct.
        let decomposedCafe = "cafe\u{0301}"
        let merged = DictationDictionaryMerge.merge(
            vocabulary: ["Café", "Masse", "Maße", "Extra"], replacements: [],
            intoVocabulary: storedVocab, replacements: [],
            selecting: .init(vocabulary: [decomposedCafe, "maße", "EXTRA"]))

        let terms = DictationVocabularyNormalizer.parse(merged.vocabulary)
        #expect(merged.importedVocabularyCount == 2)
        #expect(terms.contains("Café"))
        #expect(terms.contains("Maße"))
        #expect(!terms.contains("Masse"))
        #expect(!terms.contains("Extra"))
        // Only the one over-cap selected entry ("Extra") counts as limit-blocked; deselected "Masse" does not.
        #expect(merged.skipped == DictationDictionaryBackup.Skipped(vocabularyAtLimit: 1))
    }
}
