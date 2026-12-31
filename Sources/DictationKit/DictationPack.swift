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

    public enum Failure: Error, Equatable, Sendable {
        case tooLarge
        case unsupportedVersion(Int)
        case invalidFormat
        case empty
    }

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

    init(
        metadata: Metadata?,
        rawVocabulary: [String],
        rawReplacements: [DictationReplacement],
        rawRecipes: [DictationRecipe]
    ) {
        self.metadata = metadata
        self.rawVocabulary = rawVocabulary
        self.rawReplacements = rawReplacements
        self.rawRecipes = rawRecipes
        let backup = DictationDictionaryBackup(vocabulary: rawVocabulary, replacements: rawReplacements)
        vocabulary = backup.vocabulary
        replacements = backup.replacements
        recipes = Self.canonicalRecipes(rawRecipes).recipes
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.metadata == rhs.metadata
            && lhs.vocabulary == rhs.vocabulary
            && lhs.replacements == rhs.replacements
            && lhs.recipes == rhs.recipes
    }

    public static func encodedRecipeBytes(_ recipes: [DictationRecipe]) -> Int {
        (try? JSONEncoder().encode(recipes).count) ?? Int.max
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
            return try decodeLegacy(data: data, raw: raw)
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
            rawVocabulary: raw.vocabulary ?? [],
            rawReplacements: raw.replacements ?? [],
            rawRecipes: raw.recipes ?? [])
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

        public var hasAny: Bool {
            vocabularyAtLimit > 0 || replacementsAtLimit > 0 || recipesAtLimit > 0
                || tooLong > 0 || builtInRecipes > 0 || invalidRecipes > 0
                || replacementsUnreadable || recipesUnreadable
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
        let dictPreview = DictationDictionaryMerge.merge(
            vocabulary: rawVocabulary, replacements: rawReplacements,
            intoVocabulary: storedVocabulary, replacements: storedReplacements)
        let storedVocabKeys = Set(DictationVocabularyNormalizer.parse(storedVocabulary).map(Self.vocabularyKey))
        let vocabDupes = Self.countDuplicateVocabulary(raw: rawVocabulary, storedKeys: storedVocabKeys)
        let vocabSlots = max(0, DictationDictionaryBackup.maximumVocabularyTerms - storedVocabKeys.count)

        let storedRuleKeys = storedReplacements.map {
            Set(DictationTextRules.canonical($0).map { Self.triggerKey($0.trigger) })
        }
        let ruleDupes = storedRuleKeys.map {
            Self.countDuplicateReplacements(raw: rawReplacements, storedKeys: $0)
        } ?? 0
        let ruleSlots = storedRuleKeys.map {
            max(0, DictationDictionaryBackup.maximumReplacements - $0.count)
        } ?? 0

        let sanitizedNewReplacements = dictPreview.newReplacements.filter(Self.isSafeReplacement)
        let vocabApplied = Self.applyVocabulary(
            stored: storedVocabulary, newEntries: dictPreview.newVocabulary,
            selected: selectedVocabulary, limit: DictationDictionaryBackup.maximumVocabularyTerms)
        let rulesApplied = Self.applyReplacements(
            stored: storedReplacements, newEntries: sanitizedNewReplacements,
            selected: selectedReplacements, limit: DictationDictionaryBackup.maximumReplacements)
        let recipeOutcome = Self.mergeRecipes(
            incoming: rawRecipes, stored: storedRecipes, selectedIDs: selectedRecipeIDs)

        return MergeResult(
            vocabulary: vocabApplied.merged,
            replacements: rulesApplied.merged,
            recipes: recipeOutcome.merged,
            importedVocabularyCount: vocabApplied.imported,
            importedReplacementCount: rulesApplied.imported,
            importedRecipeCount: recipeOutcome.imported,
            newVocabulary: dictPreview.newVocabulary,
            newReplacements: sanitizedNewReplacements,
            newRecipes: recipeOutcome.newRecipes,
            duplicateVocabularyCount: vocabDupes,
            duplicateReplacementCount: ruleDupes,
            duplicateRecipeCount: recipeOutcome.duplicates,
            existingRecipeIDConflicts: recipeOutcome.idConflicts,
            vocabularySlots: vocabSlots,
            replacementSlots: ruleSlots,
            recipeSlots: recipeOutcome.slots,
            skipped: Skipped(
                vocabularyAtLimit: vocabApplied.atLimit,
                replacementsAtLimit: rulesApplied.atLimit,
                recipesAtLimit: recipeOutcome.atLimit,
                tooLong: dictPreview.skipped.tooLong + recipeOutcome.tooLong,
                builtInRecipes: recipeOutcome.builtIn,
                invalidRecipes: recipeOutcome.invalid,
                replacementsUnreadable: dictPreview.skipped.replacementsUnreadable,
                recipesUnreadable: recipeOutcome.unreadable))
    }

    private static func decodeLegacy(data: Data, raw: PackRawPayload) throws -> Self {
        do {
            _ = try DictationDictionaryBackup.decode(data)
        } catch DictationDictionaryBackup.Failure.tooLarge {
            throw Failure.tooLarge
        } catch DictationDictionaryBackup.Failure.unsupportedVersion(let version) {
            throw Failure.unsupportedVersion(version)
        } catch DictationDictionaryBackup.Failure.empty {
            throw Failure.empty
        } catch {
            throw Failure.invalidFormat
        }
        return Self(
            metadata: nil,
            rawVocabulary: raw.vocabulary ?? [],
            rawReplacements: raw.replacements ?? [],
            rawRecipes: [])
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

    private static func vocabularyKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func triggerKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }

    private static func countDuplicateVocabulary(raw: [String], storedKeys: Set<String>) -> Int {
        var seen = Set<String>()
        var duplicates = 0
        for term in raw {
            let cleaned = term.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty,
                  cleaned.count <= DictationDictionaryBackup.maximumVocabularyTermCharacters,
                  !cleaned.contains(","),
                  !cleaned.contains(where: \.isNewline),
                  cleaned.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }),
                  !cleaned.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  seen.insert(vocabularyKey(cleaned)).inserted else { continue }
            if storedKeys.contains(vocabularyKey(cleaned)) { duplicates += 1 }
        }
        return duplicates
    }

    private static func countDuplicateReplacements(
        raw: [DictationReplacement], storedKeys: Set<String>
    ) -> Int {
        let filtered = raw.filter { rule in
            let trigger = rule.trigger.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let body = rule.replacement.precomposedStringWithCanonicalMapping
            return !trigger.isEmpty
                && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !trigger.contains(where: \.isNewline)
                && trigger.count <= DictationDictionaryBackup.maximumTriggerCharacters
                && body.count <= DictationDictionaryBackup.maximumReplacementCharacters
                && isSafeReplacement(rule)
        }
        return DictationTextRules.canonical(filtered).filter { storedKeys.contains(triggerKey($0.trigger)) }.count
    }

    private static func applyVocabulary(
        stored: String, newEntries: [String], selected: Set<String>?, limit: Int
    ) -> (merged: String, imported: Int, atLimit: Int) {
        var vocabList: [String] = []
        var seen = Set<String>()
        for term in DictationVocabularyNormalizer.parse(stored)
        where seen.insert(vocabularyKey(term)).inserted {
            vocabList.append(term)
        }
        var imported = 0
        var atLimit = 0
        for term in newEntries where selected?.contains(term) ?? true {
            if vocabList.count < limit {
                vocabList.append(term)
                imported += 1
            } else {
                atLimit += 1
            }
        }
        return (vocabList.joined(separator: ", "), imported, atLimit)
    }

    private static func applyReplacements(
        stored: [DictationReplacement]?, newEntries: [DictationReplacement],
        selected: Set<String>?, limit: Int
    ) -> (merged: [DictationReplacement], imported: Int, atLimit: Int) {
        guard let stored else { return ([], 0, 0) }
        var merged = DictationTextRules.canonical(stored)
        var imported = 0
        var atLimit = 0
        for rule in newEntries where selected?.contains(rule.trigger) ?? true {
            if merged.count < limit {
                merged.append(rule)
                imported += 1
            } else {
                atLimit += 1
            }
        }
        return (DictationTextRules.canonical(merged), imported, atLimit)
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
        var merged = stored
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
        var imported = 0
        var atLimit = 0
        for recipe in newRecipes where selectedIDs?.contains(recipe.id) ?? true {
            let candidate = merged + [recipe]
            if candidate.count <= DictationRecipe.maximumCustomRecipes
                && encodedRecipeBytes(candidate) <= DictationRecipe.maximumEncodedBytes {
                merged = candidate
                imported += 1
            } else {
                atLimit += 1
            }
        }
        return PackRecipeMergeOutcome(
            merged: merged, newRecipes: newRecipes, imported: imported, atLimit: atLimit,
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
