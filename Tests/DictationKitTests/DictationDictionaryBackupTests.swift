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
    func mergeAddsNoReplacementsToAnUnreadableList() {
        func merge(_ rules: [DictationReplacement]) -> DictationDictionaryBackup.MergeResult {
            DictationDictionaryMerge.merge(
                vocabulary: ["FastAPI"], replacements: rules, intoVocabulary: "Secreteo", replacements: nil)
        }
        let long = String(repeating: "x", count: DictationDictionaryBackup.maximumTriggerCharacters + 1)
        let overlong = DictationReplacement(trigger: long, replacement: "ok")

        let mixed = merge([DictationReplacement(trigger: "sig", replacement: "Signature"), overlong])
        #expect(mixed.vocabulary == "Secreteo, FastAPI")
        #expect(mixed.importedReplacementCount == 0)
        #expect(mixed.skipped == .init(tooLong: 1, replacementsUnreadable: true))
        #expect(mixed.skipped.needsDictionaryEdit)

        // With no rule to add, the unreadable list is not worth a notice.
        #expect(merge([]).skipped == .init())
        #expect(merge([overlong]).skipped == .init(tooLong: 1))
    }

    @Test
    func aMergeListsEveryNewEntryEvenWhenOnlySomeFit() {
        let stored = (1..<DictationDictionaryBackup.maximumVocabularyTerms).map { "Own\($0)" }

        let merged = DictationDictionaryMerge.merge(
            vocabulary: ["own1", "Alpha", "alpha", "Beta"],
            replacements: [
                DictationReplacement(trigger: "Mine", replacement: "Other"),
                DictationReplacement(trigger: "new", replacement: "New")
            ],
            intoVocabulary: stored.joined(separator: ", "),
            replacements: [DictationReplacement(trigger: "mine", replacement: "Mine")])

        #expect(merged.newVocabulary == ["Alpha", "Beta"])
        #expect(merged.importedVocabularyCount == 1)
        #expect(merged.newReplacements == [DictationReplacement(trigger: "new", replacement: "New")])
    }

    @Test
    func decodeImportAcceptsPortavozSettingsV1AndIgnoresUnrelatedSettings() throws {
        let payload: [String: Any] = [
            "format": "portavoz-settings",
            "version": 1,
            "settings": [
                "menuBarVisible": true,
                "interfaceLanguage": "es",
                "titleTemplate": "Meeting",
                "vocabulary": "FastAPI, Kubernetes",
                "glossary": #"""
                [
                    {"canonical":"OpenTelemetry","kind":"product","aliases":["OTel"],"roleOrNote":"Tracing"},
                    {"canonical":"Johnny","kind":"future_kind","extra":42}
                ]
                """#,
                "replacements": #"[{"trigger":"fase api","replacement":"FastAPI"}]"#
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let imported = try DictationDictionaryBackup.decodeImport(data)
        #expect(imported.vocabulary == ["FastAPI", "Kubernetes", "OpenTelemetry", "Johnny"])
        #expect(imported.replacements == [DictationReplacement(trigger: "fase api", replacement: "FastAPI")])
        #expect(throws: DictationDictionaryBackup.Failure.invalidFormat) {
            _ = try DictationDictionaryBackup.decode(data)
        }
    }

    @Test
    func decodeImportAcceptsEmptyGlossaryStringAndRejectsInvalidPortavozPayloads() throws {
        let emptyGlossary: [String: Any] = [
            "format": "portavoz-settings",
            "version": 1,
            "settings": [
                "menuBarVisible": false,
                "vocabulary": "Secreteo",
                "glossary": "",
                "replacements": "   "
            ]
        ]
        let decoded = try DictationDictionaryBackup.decodeImport(JSONSerialization.data(withJSONObject: emptyGlossary))
        #expect(decoded.vocabulary == ["Secreteo"])
        #expect(decoded.replacements.isEmpty)

        let v2Data = try JSONSerialization.data(withJSONObject: [
            "format": "portavoz-settings", "version": 2, "settings": ["vocabulary": "Secreteo"]
        ] as [String: Any])
        #expect(throws: DictationDictionaryBackup.Failure.unsupportedVersion(2)) {
            _ = try DictationDictionaryBackup.decodeImport(v2Data)
        }

        let v2Restructured = try JSONSerialization.data(withJSONObject: [
            "format": "portavoz-settings", "version": 2, "settings": ["array-layout"]
        ] as [String: Any])
        #expect(throws: DictationDictionaryBackup.Failure.unsupportedVersion(2)) {
            _ = try DictationDictionaryBackup.decodeImport(v2Restructured)
        }

        for badSettings in [
            ["vocabulary": 123],
            ["glossary": "{not json"],
            ["glossary": #"{"canonical":"not array"}"#],
            ["replacements": #"[{"trigger":"broken""#],
            ["replacements": true]
        ] as [[String: Any]] {
            let badData = try JSONSerialization.data(withJSONObject: [
                "format": "portavoz-settings", "version": 1, "settings": badSettings
            ] as [String: Any])
            #expect(throws: DictationDictionaryBackup.Failure.invalidFormat) {
                _ = try DictationDictionaryBackup.decodeImport(badData)
            }
        }
    }
}
