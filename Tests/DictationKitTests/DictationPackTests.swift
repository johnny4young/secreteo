import DictationKit
import Foundation
import Testing

struct DictationPackTests {
    @Test
    func roundTripEncodesAllowlistedKeysAndRejectsLegacyDictionaryDecode() throws {
        let metadata = DictationPack.Metadata(
            name: "  Swift\u{0007} Team  ",
            description: "  Shared terms\nfor code reviews  ",
            languages: ["  en ", "es", "EN", ""],
            author: "  Johnny\u{0000}  ")
        let recipe = DictationRecipe(
            id: "recipe-status",
            name: "Status",
            instruction: "Line one\nLine two")
        let pack = DictationPack(
            metadata: metadata,
            vocabulary: ["FastAPI", "fastapi", "SwiftUI"],
            replacements: [
                DictationReplacement(trigger: "fase api", replacement: "FastAPI\nSecond line")
            ],
            recipes: [recipe])

        let encoded = try pack.encode()
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(json.keys) == ["format", "metadata", "vocabulary", "replacements", "recipes"])
        #expect(json["format"] as? String == DictationPack.formatIdentifier)
        #expect(json["version"] == nil)

        // Packs must not silently bypass preview through legacy Dictionary Backup import.
        #expect(throws: DictationDictionaryBackup.Failure.invalidFormat) {
            _ = try DictationDictionaryBackup.decode(encoded)
        }

        let decoded = try DictationPack.decode(encoded)
        #expect(decoded.metadata == DictationPack.Metadata(
            name: "Swift Team",
            description: "Shared terms for code reviews",
            languages: ["en", "es"],
            author: "Johnny"))
        #expect(decoded.vocabulary == ["FastAPI", "SwiftUI"])
        #expect(decoded.replacements == [
            DictationReplacement(trigger: "fase api", replacement: "FastAPI\nSecond line")
        ])
        #expect(decoded.recipes == [recipe])
    }

    @Test
    func legacyDictionaryBackupDecodesPreservingRawArraysForCounts() throws {
        let existingVocab = (1...50).map { "Term\($0)" }.joined(separator: ", ")
        let long = String(repeating: "a", count: DictationDictionaryBackup.maximumVocabularyTermCharacters + 1)
        let incomingVocab = (1...50).map { "Term\($0)" } + (51...120).map { "Term\($0)" } + [long]
        let data = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "vocabulary": incomingVocab
        ] as [String: Any])

        let pack = try DictationPack.decode(data)
        #expect(pack.metadata == nil)
        #expect(pack.recipes.isEmpty)

        let merged = pack.merging(intoVocabulary: existingVocab, replacements: [], recipes: [])
        #expect(merged.importedVocabularyCount == 50)
        #expect(merged.duplicateVocabularyCount == 50)
        #expect(merged.skipped == DictationPack.Skipped(vocabularyAtLimit: 20, tooLong: 1))
    }

    @Test
    func decodeRejectsUnknownFormatFutureVersionMalformedOversizeAndEmpty() throws {
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.decode(
                Data(#"{"format":"other/1","version":1,"vocabulary":["Swift"]}"#.utf8))
        }
        #expect(throws: DictationPack.Failure.unsupportedVersion(2)) {
            _ = try DictationPack.decode(
                Data(#"{"format":"secreteo-pack/2","vocabulary":["Swift"]}"#.utf8))
        }
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.decode(
                Data(#"{"format":"secreteo-pack/1","version":1,"vocabulary":["Swift"]}"#.utf8))
        }
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.decode(
                Data(#"{"format":"secreteo-pack/01","vocabulary":["Swift"]}"#.utf8))
        }
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.decode(
                Data(#"{"format":"secreteo-pack/0","vocabulary":["Swift"]}"#.utf8))
        }
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.decode(
                Data(#"{"format":1,"vocabulary":["Swift"]}"#.utf8))
        }
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.decode(Data("not json".utf8))
        }
        #expect(throws: DictationPack.Failure.tooLarge) {
            _ = try DictationPack.decode(Data(repeating: 0x20, count: DictationPack.maximumBytes + 1))
        }
        #expect(throws: DictationPack.Failure.empty) {
            _ = try DictationPack.decode(
                Data(#"{"format":"secreteo-pack/1","vocabulary":[],"replacements":[],"recipes":[]}"#.utf8))
        }
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.decode(
                Data(#"{"format":"secreteo-pack/1","metadata":{"name":"Only"}}"#.utf8))
        }
    }

    @Test
    func metadataBoundsRejectOversizedValuesAndNormalizeAllBlankToNil() throws {
        let tooLongName = String(repeating: "n", count: DictationPack.maximumMetadataNameLength + 1)
        let tooLongDesc = String(repeating: "d", count: DictationPack.maximumMetadataDescriptionLength + 1)
        let tooLongAuthor = String(repeating: "a", count: DictationPack.maximumMetadataAuthorLength + 1)
        let tooManyLangs = (1...(DictationPack.maximumMetadataLanguages + 1)).map { "l\($0)" }
        let tooLongLang = String(repeating: "x", count: DictationPack.maximumMetadataLanguageLength + 1)

        for meta: [String: Any] in [
            ["name": tooLongName],
            ["description": tooLongDesc],
            ["author": tooLongAuthor],
            ["languages": tooManyLangs],
            ["languages": [tooLongLang]]
        ] {
            let data = try JSONSerialization.data(withJSONObject: [
                "format": "secreteo-pack/1",
                "metadata": meta,
                "vocabulary": ["Swift"]
            ] as [String: Any])
            #expect(throws: DictationPack.Failure.invalidFormat) {
                _ = try DictationPack.decode(data)
            }
        }

        let blankData = try JSONSerialization.data(withJSONObject: [
            "format": "secreteo-pack/1",
            "metadata": ["name": "   ", "description": "\u{0000}", "author": "\n", "languages": [" ", ""]],
            "vocabulary": ["Swift"]
        ] as [String: Any])
        #expect(try DictationPack.decode(blankData).metadata == nil)
    }

    @Test
    func recipeValidationClassifiesBuiltInInvalidTooLongAndKeepsAllSkippedPayloads() throws {
        let longID = String(repeating: "i", count: DictationPack.maximumRecipeIDLength + 1)
        let longInstruction = String(repeating: "x", count: DictationRecipe.maximumInstructionLength + 1)
        let rawRecipes: [[String: String]] = [
            ["id": "ok-1", "name": "Valid", "instruction": "Keep facts."],
            ["id": "builtin.formal", "name": "Formal", "instruction": "Be formal."],
            ["id": "   ", "name": "Blank ID", "instruction": "Invalid."],
            ["id": "bad\u{0001}id", "name": "Control ID", "instruction": "Invalid."],
            ["id": longID, "name": "Long ID", "instruction": "Invalid."],
            ["id": "blank-name", "name": "  ", "instruction": "Invalid."],
            ["id": "blank-inst", "name": "No Body", "instruction": "  "],
            ["id": "too-long", "name": "Huge", "instruction": longInstruction]
        ]
        let data = try JSONSerialization.data(withJSONObject: [
            "format": "secreteo-pack/1",
            "recipes": rawRecipes
        ] as [String: Any])

        let pack = try DictationPack.decode(data)
        let merged = pack.merging(intoVocabulary: "", replacements: [], recipes: [])
        #expect(merged.newRecipes == [DictationRecipe(id: "ok-1", name: "Valid", instruction: "Keep facts.")])
        #expect(merged.skipped == DictationPack.Skipped(tooLong: 1, builtInRecipes: 1, invalidRecipes: 5))

        let onlySkipped = try JSONSerialization.data(withJSONObject: [
            "format": "secreteo-pack/1",
            "recipes": [["id": "builtin.code", "name": "Code", "instruction": "Keep code."]]
        ] as [String: Any])
        let skippedPack = try DictationPack.decode(onlySkipped)
        let skippedMerge = skippedPack.merging(intoVocabulary: "", replacements: [], recipes: [])
        #expect(skippedMerge.newRecipes.isEmpty)
        #expect(skippedMerge.skipped.builtInRecipes == 1)
    }

    @Test
    func recipeDedupHandlesDuplicatesIDConflictsAndIntraPackOrder() throws {
        let stored = [
            DictationRecipe(id: "mine-1", name: "Brief", instruction: "Make it brief."),
            DictationRecipe(id: "shared-id", name: "My Rule", instruction: "Keep my wording.")
        ]
        let incoming = [
            DictationRecipe(id: "other-id", name: " Brief ", instruction: " Make it brief. "),
            DictationRecipe(id: "shared-id", name: "Pack Rule", instruction: "Different text."),
            DictationRecipe(id: "new-1", name: "Email", instruction: "Write as email."),
            DictationRecipe(id: "new-1", name: "Email Alt", instruction: "Should lose to first."),
            DictationRecipe(id: "new-2", name: "Email", instruction: "Write as email.")
        ]
        let pack = DictationPack(vocabulary: [], replacements: [], recipes: incoming)
        let decoded = try DictationPack.decode(try pack.encode())
        let merged = decoded.merging(intoVocabulary: "", replacements: [], recipes: stored)

        #expect(merged.duplicateRecipeCount == 1)
        #expect(merged.existingRecipeIDConflicts == 1)
        #expect(merged.newRecipes == [DictationRecipe(id: "new-1", name: "Email", instruction: "Write as email.")])
        #expect(merged.recipes.first { $0.id == "shared-id" }?.name == "My Rule")
    }

    @Test
    func unreadableStoredCategoriesLeaveDuplicatesZeroAndSkipWrites() throws {
        let pack = DictationPack(
            vocabulary: ["Swift"],
            replacements: [DictationReplacement(trigger: "sig", replacement: "Signature")],
            recipes: [DictationRecipe(id: "r1", name: "Short", instruction: "Shorten.")])
        let merged = pack.merging(intoVocabulary: "", replacements: nil, recipes: nil)

        #expect(merged.newVocabulary == ["Swift"])
        #expect(merged.newReplacements.isEmpty)
        #expect(merged.newRecipes.isEmpty)
        #expect(merged.duplicateReplacementCount == 0)
        #expect(merged.duplicateRecipeCount == 0)
        #expect(merged.existingRecipeIDConflicts == 0)
        #expect(merged.skipped.replacementsUnreadable)
        #expect(merged.skipped.recipesUnreadable)
    }

    @Test
    func selectiveMergeRespectsSlotCapsAndMultibyteRecipeByteCap() throws {
        let storedVocab = (1...DictationDictionaryBackup.maximumVocabularyTerms)
            .map { "Term\($0)" }
            .joined(separator: ", ")
        let storedRecipes = (1...19).map {
            DictationRecipe(id: "s-\($0)", name: "S\($0)", instruction: "Keep.")
        }
        let pack = DictationPack(
            vocabulary: ["Extra"],
            replacements: [],
            recipes: [
                DictationRecipe(id: "p-1", name: "One", instruction: "First."),
                DictationRecipe(id: "p-2", name: "Two", instruction: "Second.")
            ])

        let preview = pack.merging(intoVocabulary: storedVocab, replacements: [], recipes: storedRecipes)
        #expect(preview.vocabularySlots == 0)
        #expect(preview.recipeSlots == 1)
        #expect(preview.skipped.vocabularyAtLimit == 1)
        #expect(preview.skipped.recipesAtLimit == 1)

        let picked = pack.merging(
            intoVocabulary: storedVocab,
            replacements: [],
            recipes: storedRecipes,
            selectedVocabulary: [],
            selectedReplacements: [],
            selectedRecipeIDs: ["p-2"])
        #expect(picked.recipes.contains { $0.id == "p-2" })
        #expect(!picked.recipes.contains { $0.id == "p-1" })
        #expect(picked.skipped.vocabularyAtLimit == 0)
        #expect(picked.skipped.recipesAtLimit == 0)

        // Multibyte UTF-8 recipes near the 32 KiB JSON limit: each emoji is 4 UTF-8 bytes.
        let heavyInstruction = String(repeating: "😀", count: 480)
        let heavyStored = (1...16).map {
            DictationRecipe(id: "h-\($0)", name: "Heavy\($0)", instruction: heavyInstruction)
        }
        let heavyPack = DictationPack(
            vocabulary: [],
            replacements: [],
            recipes: (1...4).map {
                DictationRecipe(id: "x-\($0)", name: "Extra\($0)", instruction: heavyInstruction)
            })
        let byteCapped = heavyPack.merging(intoVocabulary: "", replacements: [], recipes: heavyStored)
        #expect(DictationPack.encodedRecipeBytes(byteCapped.recipes) <= DictationRecipe.maximumEncodedBytes)
        #expect(byteCapped.importedRecipeCount < 4)
        #expect(byteCapped.skipped.recipesAtLimit == 4 - byteCapped.importedRecipeCount)
    }

    @Test
    func decodeRejectsRawArrayCountsBeyondSafetyCap() throws {
        let tooManyTerms = Array(repeating: "a", count: DictationPack.maximumRawVocabularyCount + 1)
        let data = try JSONSerialization.data(withJSONObject: [
            "format": "secreteo-pack/1",
            "vocabulary": tooManyTerms
        ] as [String: Any])
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.decode(data)
        }
    }

    @Test
    func rejectsControlBidiAndZeroWidthCharactersAndNormalizesStoredRecipeIDs() throws {
        let nfdID = "cafe\u{0301}-id"
        let nfcID = "caf\u{00E9}-id"
        let stored = [DictationRecipe(id: "  \(nfdID)  ", name: "Mine", instruction: "Keep mine.")]
        let packJSON: [String: Any] = [
            "format": "secreteo-pack/1",
            "replacements": [
                ["trigger": "ok", "replacement": "Fine\nLine two"],
                ["trigger": "bad\u{202E}trigger", "replacement": "Nope"],
                ["trigger": "zw", "replacement": "Bad\u{200B}text"]
            ],
            "recipes": [
                ["id": nfcID, "name": "Conflict", "instruction": "Different."],
                ["id": "bad-name", "name": "Line\nBreak", "instruction": "Invalid."],
                ["id": "bad-esc", "name": "Esc", "instruction": "Bad\u{001B}seq"],
                ["id": "bidi", "name": "Bidi\u{202E}Name", "instruction": "Invalid."],
                ["id": "good-nl", "name": "Good", "instruction": "Line 1\nLine 2"]
            ]
        ]
        let pack = try DictationPack.decode(JSONSerialization.data(withJSONObject: packJSON))
        let merged = pack.merging(intoVocabulary: "", replacements: [], recipes: stored)
        #expect(merged.newReplacements == [DictationReplacement(trigger: "ok", replacement: "Fine\nLine two")])
        #expect(merged.existingRecipeIDConflicts == 1)
        #expect(merged.newRecipes == [DictationRecipe(id: "good-nl", name: "Good", instruction: "Line 1\nLine 2")])
        #expect(merged.skipped.invalidRecipes == 3)
    }

    @Test
    func strictReplacementEncodingMatchesEncodeAndValidatesMetadata() throws {
        let rules = [DictationReplacement(trigger: "sig", replacement: "Signature")]
        #expect(try DictationTextRules.encodeStrict(rules) == DictationTextRules.encode(rules))
        let tooLong = String(repeating: "x", count: DictationPack.maximumMetadataNameLength + 1)
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.Metadata(name: tooLong).validated()
        }
    }

    @Test
    func preservesZWJEmojiInMetadataReplacementsAndRecipes() throws {
        let dev = "👩\u{200D}💻"
        let family = "👨\u{200D}👩\u{200D}👧\u{200D}👦"
        let flag = "🏳\u{FE0F}\u{200D}🌈"
        let pack = DictationPack(
            metadata: .init(name: "Team \(dev)", description: "Icons \(family) \(flag)", languages: ["en"], author: dev),
            vocabulary: ["SwiftUI"],
            replacements: [DictationReplacement(trigger: "dev", replacement: "\(dev) coder")],
            recipes: [DictationRecipe(id: "emoji-recipe", name: "Friendly \(flag)", instruction: "Keep \(family)")]
        )
        let decoded = try DictationPack.decode(try pack.encode())
        #expect(decoded.metadata?.name == "Team \(dev)")
        #expect(decoded.metadata?.description == "Icons \(family) \(flag)")
        #expect(decoded.replacements == [DictationReplacement(trigger: "dev", replacement: "\(dev) coder")])
        #expect(decoded.recipes == [
            DictationRecipe(id: "emoji-recipe", name: "Friendly \(flag)", instruction: "Keep \(family)")
        ])

        // ZWJ remains disallowed in recipe identifiers.
        let badID = try JSONSerialization.data(withJSONObject: [
            "format": "secreteo-pack/1",
            "recipes": [["id": "bad\(dev)id", "name": "Ok", "instruction": "Ok."]]
        ] as [String: Any])
        let badMerged = try DictationPack.decode(badID).merging(intoVocabulary: "", replacements: [], recipes: [])
        #expect(badMerged.newRecipes.isEmpty)
        #expect(badMerged.skipped.invalidRecipes == 1)
    }

    @Test
    func decodeStopsEarlyOnOversizedEmptyStringArray() throws {
        let huge = Array(repeating: "", count: DictationPack.maximumRawVocabularyCount + 500)
        let data = try JSONSerialization.data(withJSONObject: [
            "format": "secreteo-pack/1",
            "vocabulary": huge
        ] as [String: Any])
        #expect(throws: DictationPack.Failure.invalidFormat) {
            _ = try DictationPack.decode(data)
        }
    }
}
