import Foundation

/// Portable, offline JSON pack carrying optional metadata, Personal Vocabulary,
/// Text Replacements, and custom Polish Recipes. Never carries history, stats, or credentials.
public struct DictationPack: Equatable, Sendable {
    public static let formatIdentifier = "secreteo-pack/1"
    public static let currentVersion = 1
    public static let maximumBytes = DictationDictionaryBackup.maximumBytes
    public static let maximumMetadataNameLength = 80
    public static let maximumMetadataDescriptionLength = 280
    public static let maximumMetadataAuthorLength = 80
    public static let maximumMetadataLanguages = 12
    public static let maximumMetadataLanguageLength = 32
    public static let maximumRecipeIDLength = 128
    public static let maximumRawVocabularyCount = 10_000
    public static let maximumRawReplacementsCount = 10_000
    public static let maximumRawRecipesCount = 500

    public typealias Failure = DictationDictionaryBackup.Failure

    public let metadata: Metadata?
    public let vocabulary: [String]
    public let replacements: [DictationReplacement]
    public let recipes: [DictationRecipe]
    let rawVocabulary: [String]
    let rawReplacements: [DictationReplacement]
    let rawRecipes: [DictationRecipe]

    public init(
        metadata: Metadata? = nil,
        vocabulary: [String],
        replacements: [DictationReplacement],
        recipes: [DictationRecipe] = []
    ) {
        self.metadata = metadata.flatMap { $0.isEmpty ? nil : $0 }
        rawVocabulary = vocabulary
        rawReplacements = replacements
        rawRecipes = recipes
        let backup = DictationDictionaryBackup(vocabulary: vocabulary, replacements: replacements)
        self.vocabulary = backup.vocabulary
        self.replacements = backup.replacements
        self.recipes = Self.canonicalRecipes(recipes).recipes
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.metadata == rhs.metadata
            && lhs.vocabulary == rhs.vocabulary
            && lhs.replacements == rhs.replacements
            && lhs.recipes == rhs.recipes
    }

    /// The incoming recipes, in order, that still fit beside the stored ones under the count and byte caps.
    public static func fittingRecipes(
        _ incoming: [DictationRecipe], beside stored: [DictationRecipe]
    ) -> [DictationRecipe] {
        var combined = stored
        for recipe in incoming where combined.count < DictationRecipe.maximumCustomRecipes {
            let bytes = (try? JSONEncoder().encode(combined + [recipe]).count) ?? Int.max
            if bytes <= DictationRecipe.maximumEncodedBytes { combined.append(recipe) }
        }
        return Array(combined.dropFirst(stored.count))
    }

    public func encode() throws -> Data {
        let validMetadata = try metadata?.validated()
        let payload = PackEncodedPayload(
            format: Self.formatIdentifier,
            metadata: validMetadata,
            vocabulary: vocabulary.isEmpty ? nil : vocabulary,
            replacements: replacements.isEmpty ? nil : replacements,
            recipes: recipes.isEmpty ? nil : recipes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
        return data
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        let raw: PackRawPayload
        do {
            raw = try JSONDecoder().decode(PackRawPayload.self, from: data)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.invalidFormat
        }
        guard raw.hasFormat else {
            _ = try DictationDictionaryBackup.decode(data)
            return Self(vocabulary: raw.vocabulary ?? [], replacements: raw.replacements ?? [])
        }
        guard let format = raw.format else { throw Failure.invalidFormat }
        let version = try parseFormatVersion(format)
        if version > currentVersion { throw Failure.unsupportedVersion(version) }
        if version < currentVersion { throw Failure.invalidFormat }
        guard raw.vocabulary != nil || raw.replacements != nil || raw.recipes != nil else {
            throw Failure.invalidFormat
        }
        let metadata = try Metadata.decodeValidated(raw.metadata)
        let pack = Self(
            metadata: metadata,
            vocabulary: raw.vocabulary ?? [],
            replacements: raw.replacements ?? [],
            recipes: raw.recipes ?? [])
        let probe = pack.merging(intoVocabulary: "", replacements: [], recipes: [])
        guard !probe.newVocabulary.isEmpty || !probe.newReplacements.isEmpty || !probe.newRecipes.isEmpty
            || probe.skipped.tooLong > 0 || probe.skipped.builtInRecipes > 0 || probe.skipped.invalidRecipes > 0
        else { throw Failure.empty }
        return pack
    }
}

extension DictationPack {
    public struct Metadata: Codable, Equatable, Sendable {
        public let name: String?
        public let description: String?
        public let languages: [String]?
        public let author: String?

        public init(
            name: String? = nil,
            description: String? = nil,
            languages: [String]? = nil,
            author: String? = nil
        ) {
            self.name = Self.clean(name)
            self.description = Self.clean(description)
            self.languages = Self.cleanLanguages(languages)
            self.author = Self.clean(author)
        }

        public var isEmpty: Bool {
            name == nil && description == nil && (languages?.isEmpty ?? true) && author == nil
        }

        public func validated() throws -> Metadata? {
            if let name, name.count > DictationPack.maximumMetadataNameLength {
                throw Failure.invalidFormat
            }
            if let description, description.count > DictationPack.maximumMetadataDescriptionLength {
                throw Failure.invalidFormat
            }
            if let author, author.count > DictationPack.maximumMetadataAuthorLength {
                throw Failure.invalidFormat
            }
            if let languages {
                guard languages.count <= DictationPack.maximumMetadataLanguages,
                      languages.allSatisfy({ $0.count <= DictationPack.maximumMetadataLanguageLength })
                else { throw Failure.invalidFormat }
            }
            return isEmpty ? nil : self
        }

        static func decodeValidated(_ raw: PackRawMetadata?) throws -> Metadata? {
            guard let raw else { return nil }
            if let languages = raw.languages, languages.count > DictationPack.maximumMetadataLanguages {
                throw Failure.invalidFormat
            }
            return try Metadata(
                name: raw.name,
                description: raw.description,
                languages: raw.languages,
                author: raw.author).validated()
        }

        private static func clean(_ value: String?) -> String? {
            guard let value else { return nil }
            var normalized = ""
            normalized.reserveCapacity(value.count)
            for scalar in value.unicodeScalars {
                if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                    normalized.append(" ")
                } else if !DictationPack.isDisallowedControlScalar(scalar, allowingNewlines: false) {
                    normalized.unicodeScalars.append(scalar)
                }
            }
            let collapsed = normalized.precomposedStringWithCanonicalMapping
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            return collapsed.isEmpty ? nil : collapsed
        }

        private static func cleanLanguages(_ values: [String]?) -> [String]? {
            guard let values else { return nil }
            var seen = Set<String>()
            var result: [String] = []
            for value in values {
                guard let cleaned = clean(value) else { continue }
                if seen.insert(cleaned.lowercased()).inserted {
                    result.append(cleaned)
                }
            }
            return result.isEmpty ? nil : result
        }
    }

    public struct Skipped: Equatable, Sendable {
        public let vocabularyAtLimit: Int
        public let replacementsAtLimit: Int
        public let recipesAtLimit: Int
        public let tooLong: Int
        public let builtInRecipes: Int
        public let invalidRecipes: Int
        public let replacementsUnreadable: Bool
        public let recipesUnreadable: Bool

        public init(
            vocabularyAtLimit: Int = 0,
            replacementsAtLimit: Int = 0,
            recipesAtLimit: Int = 0,
            tooLong: Int = 0,
            builtInRecipes: Int = 0,
            invalidRecipes: Int = 0,
            replacementsUnreadable: Bool = false,
            recipesUnreadable: Bool = false
        ) {
            self.vocabularyAtLimit = vocabularyAtLimit
            self.replacementsAtLimit = replacementsAtLimit
            self.recipesAtLimit = recipesAtLimit
            self.tooLong = tooLong
            self.builtInRecipes = builtInRecipes
            self.invalidRecipes = invalidRecipes
            self.replacementsUnreadable = replacementsUnreadable
            self.recipesUnreadable = recipesUnreadable
        }
    }

    public struct MergeResult: Equatable, Sendable {
        public let vocabulary: String
        public let replacements: [DictationReplacement]
        public let recipes: [DictationRecipe]
        public let importedVocabularyCount: Int
        public let importedReplacementCount: Int
        public let importedRecipeCount: Int
        public let newVocabulary: [String]
        public let newReplacements: [DictationReplacement]
        public let newRecipes: [DictationRecipe]
        public let duplicateVocabularyCount: Int
        public let duplicateReplacementCount: Int
        public let duplicateRecipeCount: Int
        public let existingRecipeIDConflicts: Int
        public let vocabularySlots: Int
        public let replacementSlots: Int
        public let recipeSlots: Int
        public let skipped: Skipped
    }
}

extension DictationPack {
    public func merging(
        intoVocabulary storedVocabulary: String,
        replacements storedReplacements: [DictationReplacement]?,
        recipes storedRecipes: [DictationRecipe]?,
        selectedVocabulary: Set<String>? = nil,
        selectedReplacements: Set<String>? = nil,
        selectedRecipeIDs: Set<String>? = nil
    ) -> MergeResult {
        let safeReplacements = rawReplacements.filter(Self.isSafeReplacement)
        let preview = DictationDictionaryMerge.merge(
            vocabulary: rawVocabulary, replacements: safeReplacements,
            intoVocabulary: storedVocabulary, replacements: storedReplacements)
        // Against an empty library every distinct usable entry is new, so the difference is what it already has.
        let distinct = DictationDictionaryMerge.merge(
            vocabulary: rawVocabulary, replacements: safeReplacements, intoVocabulary: "", replacements: [])
        let applied = DictationDictionaryMerge.merge(
            vocabulary: preview.newVocabulary.filter { selectedVocabulary?.contains($0) ?? true },
            replacements: preview.newReplacements.filter { selectedReplacements?.contains($0.trigger) ?? true },
            intoVocabulary: storedVocabulary, replacements: storedReplacements)
        let storedTermCount = DictationVocabularyNormalizer.parse(applied.vocabulary).count
            - applied.importedVocabularyCount
        let storedRuleCount = applied.replacements.count - applied.importedReplacementCount
        let recipeOutcome = Self.mergeRecipes(
            incoming: rawRecipes, stored: storedRecipes, selectedIDs: selectedRecipeIDs)

        return MergeResult(
            vocabulary: applied.vocabulary,
            replacements: applied.replacements,
            recipes: recipeOutcome.merged,
            importedVocabularyCount: applied.importedVocabularyCount,
            importedReplacementCount: applied.importedReplacementCount,
            importedRecipeCount: recipeOutcome.imported,
            newVocabulary: preview.newVocabulary,
            newReplacements: preview.newReplacements,
            newRecipes: recipeOutcome.newRecipes,
            duplicateVocabularyCount: distinct.newVocabulary.count - preview.newVocabulary.count,
            duplicateReplacementCount: storedReplacements == nil
                ? 0 : distinct.newReplacements.count - preview.newReplacements.count,
            duplicateRecipeCount: recipeOutcome.duplicates,
            existingRecipeIDConflicts: recipeOutcome.idConflicts,
            vocabularySlots: max(0, DictationDictionaryBackup.maximumVocabularyTerms - storedTermCount),
            replacementSlots: storedReplacements == nil
                ? 0 : max(0, DictationDictionaryBackup.maximumReplacements - storedRuleCount),
            recipeSlots: recipeOutcome.slots,
            skipped: Skipped(
                vocabularyAtLimit: applied.skipped.vocabularyAtLimit,
                replacementsAtLimit: applied.skipped.replacementsAtLimit,
                recipesAtLimit: recipeOutcome.atLimit,
                tooLong: preview.skipped.tooLong + recipeOutcome.tooLong,
                builtInRecipes: recipeOutcome.builtIn,
                invalidRecipes: recipeOutcome.invalid,
                replacementsUnreadable: preview.skipped.replacementsUnreadable,
                recipesUnreadable: recipeOutcome.unreadable))
    }

    private static func parseFormatVersion(_ format: String) throws -> Int {
        let prefix = "secreteo-pack/"
        guard format.hasPrefix(prefix) else { throw Failure.invalidFormat }
        let suffix = String(format.dropFirst(prefix.count))
        guard !suffix.isEmpty,
              !suffix.hasPrefix("0"),
              suffix.allSatisfy({ $0.isASCII && $0.isNumber }),
              let version = Int(suffix) else { throw Failure.invalidFormat }
        return version
    }

    static func isDisallowedControlScalar(_ scalar: Unicode.Scalar, allowingNewlines: Bool) -> Bool {
        let value = scalar.value
        if value == 0x200D { return false }
        if allowingNewlines, value == 0x0A || value == 0x0D { return false }
        if CharacterSet.controlCharacters.contains(scalar) { return true }
        return (0x200B...0x200C).contains(value)
            || value == 0xFEFF
            || (0x202A...0x202E).contains(value)
            || (0x2066...0x2069).contains(value)
    }

    private static func hasDisallowedControlScalar(_ text: String, allowingNewlines: Bool) -> Bool {
        text.unicodeScalars.contains { isDisallowedControlScalar($0, allowingNewlines: allowingNewlines) }
    }

    private static func isSafeReplacement(_ rule: DictationReplacement) -> Bool {
        !hasDisallowedControlScalar(rule.trigger, allowingNewlines: false)
            && !hasDisallowedControlScalar(rule.replacement, allowingNewlines: true)
    }

    private static func canonicalRecipes(_ raw: [DictationRecipe]) -> PackClassifiedRecipes {
        var builtIn = 0
        var invalid = 0
        var tooLong = 0
        var seenIDs = Set<String>()
        var seenContent = Set<PackRecipeContentKey>()
        var result: [DictationRecipe] = []

        for item in raw {
            let id = item.id.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = item.name.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            let instruction = item.instruction.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let hasControlID = id.unicodeScalars.contains {
                $0.value == 0x200D || isDisallowedControlScalar($0, allowingNewlines: false)
            }
            if id.isEmpty || id.count > maximumRecipeIDLength || hasControlID {
                invalid += 1
                continue
            }
            if id.hasPrefix(DictationRecipe.builtInPrefix) {
                builtIn += 1
                continue
            }
            if name.isEmpty || instruction.isEmpty
                || hasDisallowedControlScalar(name, allowingNewlines: false)
                || hasDisallowedControlScalar(instruction, allowingNewlines: true) {
                invalid += 1
                continue
            }
            if name.count > DictationRecipe.maximumNameLength
                || instruction.count > DictationRecipe.maximumInstructionLength {
                tooLong += 1
                continue
            }
            let content = PackRecipeContentKey(name: name, instruction: instruction)
            guard seenIDs.insert(id).inserted, seenContent.insert(content).inserted else { continue }
            result.append(DictationRecipe(id: id, name: name, instruction: instruction))
        }
        return PackClassifiedRecipes(recipes: result, builtIn: builtIn, invalid: invalid, tooLong: tooLong)
    }

    private static func mergeRecipes(
        incoming: [DictationRecipe], stored: [DictationRecipe]?, selectedIDs: Set<String>?
    ) -> PackRecipeMergeOutcome {
        let classified = canonicalRecipes(incoming)
        guard let stored else {
            return PackRecipeMergeOutcome(
                merged: [], newRecipes: [], imported: 0, atLimit: 0,
                duplicates: 0, idConflicts: 0, tooLong: classified.tooLong,
                builtIn: classified.builtIn, invalid: classified.invalid,
                slots: 0, unreadable: !classified.recipes.isEmpty)
        }
        let storedIDs = Set(stored.map {
            $0.id.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        })
        let storedContent = Set(stored.map {
            PackRecipeContentKey(
                name: $0.name.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines),
                instruction: $0.instruction.precomposedStringWithCanonicalMapping
                    .trimmingCharacters(in: .whitespacesAndNewlines))
        })
        var duplicates = 0
        var idConflicts = 0
        var newRecipes: [DictationRecipe] = []
        for recipe in classified.recipes {
            let key = PackRecipeContentKey(name: recipe.name, instruction: recipe.instruction)
            if storedContent.contains(key) {
                duplicates += 1
            } else if storedIDs.contains(recipe.id) {
                idConflicts += 1
            } else {
                newRecipes.append(recipe)
            }
        }
        let chosen = newRecipes.filter { selectedIDs?.contains($0.id) ?? true }
        let accepted = fittingRecipes(chosen, beside: stored)
        return PackRecipeMergeOutcome(
            merged: stored + accepted, newRecipes: newRecipes,
            imported: accepted.count, atLimit: chosen.count - accepted.count,
            duplicates: duplicates, idConflicts: idConflicts, tooLong: classified.tooLong,
            builtIn: classified.builtIn, invalid: classified.invalid,
            slots: max(0, DictationRecipe.maximumCustomRecipes - stored.count), unreadable: false)
    }
}

private struct PackRecipeContentKey: Hashable {
    let name: String
    let instruction: String
}

private struct PackClassifiedRecipes {
    let recipes: [DictationRecipe]
    let builtIn: Int
    let invalid: Int
    let tooLong: Int
}

private struct PackRecipeMergeOutcome {
    let merged: [DictationRecipe]
    let newRecipes: [DictationRecipe]
    let imported: Int
    let atLimit: Int
    let duplicates: Int
    let idConflicts: Int
    let tooLong: Int
    let builtIn: Int
    let invalid: Int
    let slots: Int
    let unreadable: Bool
}

private struct PackEncodedPayload: Encodable {
    let format: String
    let metadata: DictationPack.Metadata?
    let vocabulary: [String]?
    let replacements: [DictationReplacement]?
    let recipes: [DictationRecipe]?
}

struct PackRawMetadata: Decodable {
    let name: String?
    let description: String?
    let languages: [String]?
    let author: String?
}

private struct PackRawPayload: Decodable {
    let hasFormat: Bool
    let format: String?
    let metadata: PackRawMetadata?
    let vocabulary: [String]?
    let replacements: [DictationReplacement]?
    let recipes: [DictationRecipe]?

    private enum CodingKeys: String, CodingKey {
        case format, version, metadata, vocabulary, replacements, recipes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasFormat = container.contains(.format)
        if hasFormat, container.contains(.version) {
            throw DictationPack.Failure.invalidFormat
        }
        format = hasFormat ? try container.decode(String.self, forKey: .format) : nil
        metadata = try container.decodeIfPresent(PackRawMetadata.self, forKey: .metadata)
        vocabulary = try Self.decodeBoundedArray(
            String.self, from: container, forKey: .vocabulary,
            limit: DictationPack.maximumRawVocabularyCount)
        replacements = try Self.decodeBoundedArray(
            DictationReplacement.self, from: container, forKey: .replacements,
            limit: DictationPack.maximumRawReplacementsCount)
        recipes = try Self.decodeBoundedArray(
            DictationRecipe.self, from: container, forKey: .recipes,
            limit: DictationPack.maximumRawRecipesCount)
    }

    private static func decodeBoundedArray<T: Decodable>(
        _ type: T.Type,
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys,
        limit: Int
    ) throws -> [T]? {
        guard container.contains(key), try !container.decodeNil(forKey: key) else { return nil }
        var array = try container.nestedUnkeyedContainer(forKey: key)
        var items: [T] = []
        while !array.isAtEnd {
            guard items.count < limit else { throw DictationPack.Failure.invalidFormat }
            items.append(try array.decode(T.self))
        }
        return items
    }
}
