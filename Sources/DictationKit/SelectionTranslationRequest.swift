import Foundation

/// Parsed intent of a spoken "Say how" rewrite instruction when it asks for translation.
public enum SelectionTranslationRequest: Equatable, Sendable {
    case translate(target: DictationTranslationTarget?)
    case unsupportedLanguage
    case unsupportedCombination

    private static let leadingPoliteWrappers: [[String]] = [
        ["can", "you", "please"], ["could", "you", "please"],
        ["me", "lo", "puedes"], ["me", "la", "puedes"],
        ["me", "lo", "podrias"], ["me", "la", "podrias"],
        ["can", "you"], ["could", "you"], ["por", "favor"], ["me", "puedes"], ["me", "podrias"],
        ["please"], ["puedes"], ["podrias"]
    ]
    private static let trailingPoliteWrappers: [[String]] = [["por", "favor"], ["please"]]

    private static let exclusions: [[String]] = [
        ["don't", "translate"], ["do", "not", "translate"], ["never", "translate"], ["without", "translating"],
        ["no", "traduzcas"], ["no", "traducir"], ["no", "traduce"],
        ["no", "lo", "traduzcas"], ["no", "la", "traduzcas"], ["no", "los", "traduzcas"], ["no", "las", "traduzcas"],
        ["sin", "traducir"], ["sin", "traducirlo"], ["sin", "traducirla"],
        ["sin", "traducirlos"], ["sin", "traducirlas"],
        ["word", "translate"], ["word", "translation"], ["palabra", "traducir"], ["palabra", "traduccion"]
    ]

    private static let directTranslationVerbs: Set<String> = ["translate", "traduce", "traducir"]
    private static let cliticTranslationVerbs: Set<String> = [
        "traducelo", "traducela", "traducelos", "traducelas",
        "traducirlo", "traducirla", "traducirlos", "traducirlas"
    ]
    private static let genericSwitchVerbs: Set<String> = [
        "pasa", "pon", "cambia", "convierte", "put", "turn", "change", "convert", "switch"
    ]
    private static let cliticSwitchVerbs: Set<String> = [
        "pasalo", "pasala", "pasalos", "pasalas",
        "ponlo", "ponla", "ponlos", "ponlas",
        "cambialo", "cambiala", "cambialos", "cambialas",
        "conviertelo", "conviertela"
    ]
    private static let optionalObjects: [[String]] = [
        ["the", "selected", "text"], ["this", "selected", "text"], ["el", "texto", "seleccionado"],
        ["this", "text"], ["the", "text"], ["the", "selection"], ["this", "selection"],
        ["selected", "text"], ["these", "words"], ["this", "sentence"], ["this", "paragraph"],
        ["el", "texto"], ["este", "texto"], ["la", "seleccion"], ["esta", "seleccion"],
        ["estas", "palabras"], ["esta", "frase"], ["este", "parrafo"],
        ["this"], ["it"], ["that"], ["esto"], ["eso"]
    ]
    private static let prepositions: Set<String> = ["to", "into", "in", "a", "al", "en"]
    private static let englishNames: Set<String> = ["english", "ingles"]
    private static let spanishNames: Set<String> = ["spanish", "espanol", "castellano"]
    private static let otherLanguages: Set<String> = [
        "french", "frances", "german", "aleman", "portuguese", "portugues",
        "italian", "italiano", "japanese", "japones", "chinese", "chino", "mandarin",
        "korean", "coreano", "russian", "ruso", "arabic", "arabe",
        "dutch", "holandes", "neerlandes", "swedish", "sueco", "polish", "polaco",
        "turkish", "turco", "hindi", "catalan", "basque", "euskera", "galician", "gallego",
        "latin", "greek", "griego", "hebrew", "hebreo", "vietnamese", "vietnamita",
        "thai", "tailandes", "ukrainian", "ucraniano", "czech", "checo",
        "danish", "danes", "finnish", "finlandes", "norwegian", "noruego",
        "romanian", "rumano", "hungarian", "hungaro", "indonesian", "indonesio"
    ]

    /// Parses only the spoken instruction; returns nil when the instruction belongs to Polish.
    public static func parse(_ instruction: String) -> SelectionTranslationRequest? {
        let tokens = stripPoliteWrappers(normalizedTokens(from: instruction))
        guard !tokens.isEmpty else { return nil }
        if isExcluded(tokens) { return nil }
        if let plain = plainRequest(for: tokens) { return plain }
        return containsTranslationTrigger(tokens) ? .unsupportedCombination : nil
    }

    private static func normalizedTokens(from text: String) -> [String] {
        let folded = text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let chars = Array(folded)
        var cleaned = ""
        cleaned.reserveCapacity(chars.count)
        for index in chars.indices {
            let char = chars[index]
            if char.isLetter || char.isNumber || char.isWhitespace {
                cleaned.append(char)
            } else if char == "'",
                      index > 0, index + 1 < chars.count,
                      chars[index - 1].isLetter, chars[index + 1].isLetter {
                cleaned.append(char)
            } else {
                cleaned.append(" ")
            }
        }
        return cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func stripPoliteWrappers(_ input: [String]) -> [String] {
        var tokens = input[...]
        var changed = true
        while changed {
            changed = false
            for wrapper in leadingPoliteWrappers where tokens.starts(with: wrapper) {
                tokens = tokens.dropFirst(wrapper.count)
                changed = true
                break
            }
            for wrapper in trailingPoliteWrappers where tokens.count >= wrapper.count
                && tokens.suffix(wrapper.count).elementsEqual(wrapper) {
                tokens = tokens.dropLast(wrapper.count)
                changed = true
                break
            }
        }
        return Array(tokens)
    }

    private static func isExcluded(_ tokens: [String]) -> Bool {
        exclusions.contains { containsSubsequence($0, in: tokens) }
    }

    private static func containsSubsequence(_ pattern: [String], in tokens: [String]) -> Bool {
        guard pattern.count <= tokens.count else { return false }
        for start in 0...(tokens.count - pattern.count)
            where tokens[start..<(start + pattern.count)].elementsEqual(pattern) {
            return true
        }
        return false
    }

    private static func plainRequest(for tokens: [String]) -> SelectionTranslationRequest? {
        guard let head = tokens.first else { return nil }
        let rest = Array(tokens.dropFirst())
        if directTranslationVerbs.contains(head) {
            return matchDestination(afterDroppingObject: rest, allowEmpty: true)
        }
        if cliticTranslationVerbs.contains(head) {
            return matchDestination(rest, allowEmpty: true)
        }
        if genericSwitchVerbs.contains(head) {
            return matchDestination(afterDroppingObject: rest, allowEmpty: false)
        }
        if cliticSwitchVerbs.contains(head) {
            return matchDestination(rest, allowEmpty: false)
        }
        return nil
    }

    private static func matchDestination(
        afterDroppingObject tokens: [String], allowEmpty: Bool
    ) -> SelectionTranslationRequest? {
        for object in optionalObjects where tokens.starts(with: object) {
            return matchDestination(Array(tokens.dropFirst(object.count)), allowEmpty: allowEmpty)
        }
        return matchDestination(tokens, allowEmpty: allowEmpty)
    }

    private static func matchDestination(_ tokens: [String], allowEmpty: Bool) -> SelectionTranslationRequest? {
        if tokens.isEmpty { return allowEmpty ? .translate(target: nil) : nil }
        guard tokens.count == 2, prepositions.contains(tokens[0]) else { return nil }
        return languageRequest(for: tokens[1])
    }

    private static func languageRequest(for name: String) -> SelectionTranslationRequest? {
        if englishNames.contains(name) { return .translate(target: .english) }
        if spanishNames.contains(name) { return .translate(target: .spanish) }
        if otherLanguages.contains(name) { return .unsupportedLanguage }
        return nil
    }

    private static func containsTranslationTrigger(_ tokens: [String]) -> Bool {
        for index in tokens.indices {
            let word = tokens[index]
            if directTranslationVerbs.contains(word) || cliticTranslationVerbs.contains(word) {
                return true
            }
            if genericSwitchVerbs.contains(word) {
                if startsWithPrepositionAndLanguage(droppingObjectFrom: Array(tokens[(index + 1)...])) {
                    return true
                }
            } else if cliticSwitchVerbs.contains(word) {
                if startsWithPrepositionAndLanguage(Array(tokens[(index + 1)...])) {
                    return true
                }
            }
        }
        return false
    }

    private static func startsWithPrepositionAndLanguage(droppingObjectFrom tokens: [String]) -> Bool {
        for object in optionalObjects where tokens.starts(with: object) {
            return startsWithPrepositionAndLanguage(Array(tokens.dropFirst(object.count)))
        }
        return startsWithPrepositionAndLanguage(tokens)
    }

    private static func startsWithPrepositionAndLanguage(_ tokens: [String]) -> Bool {
        guard tokens.count >= 2, prepositions.contains(tokens[0]) else { return false }
        return languageRequest(for: tokens[1]) != nil
    }
}
