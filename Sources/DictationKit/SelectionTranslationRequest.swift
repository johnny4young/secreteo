import Foundation

/// Parsed intent of a spoken "Say how" rewrite instruction when it asks for translation.
public enum SelectionTranslationRequest: Equatable, Sendable {
    case translate(target: DictationTranslationTarget?)
    case unsupportedLanguage
    case unsupportedCombination

    private static let leadingPoliteWrappers: [[String]] = [
        ["can", "you", "please"], ["could", "you", "please"],
        ["me", "lo", "puedes"], ["me", "la", "puedes"], ["me", "los", "puedes"], ["me", "las", "puedes"],
        ["me", "lo", "podrias"], ["me", "la", "podrias"], ["me", "los", "podrias"], ["me", "las", "podrias"],
        ["can", "you"], ["could", "you"], ["por", "favor"], ["me", "puedes"], ["me", "podrias"],
        ["lo", "puedes"], ["la", "puedes"], ["los", "puedes"], ["las", "puedes"],
        ["lo", "podrias"], ["la", "podrias"], ["los", "podrias"], ["las", "podrias"],
        ["please"], ["puedes"], ["podrias"]
    ]
    private static let trailingPoliteWrappers: [[String]] = [["por", "favor"], ["please"]]

    private static let directTranslationVerbs: Set<String> = ["translate", "traduce", "traducir"]
    private static let cliticTranslationVerbs: Set<String> = [
        "traducelo", "traducela", "traducelos", "traducelas",
        "traducirlo", "traducirla", "traducirlos", "traducirlas"
    ]
    private static let genericSwitchVerbs: Set<String> = [
        "pasa", "pasar", "pon", "poner", "cambia", "cambiar", "convierte", "convertir",
        "put", "turn", "change", "convert", "switch"
    ]
    private static let cliticSwitchVerbs: Set<String> = [
        "pasalo", "pasala", "pasalos", "pasalas", "pasarlo", "pasarla", "pasarlos", "pasarlas",
        "ponlo", "ponla", "ponlos", "ponlas", "ponerlo", "ponerla", "ponerlos", "ponerlas",
        "cambialo", "cambiala", "cambialos", "cambialas", "cambiarlo", "cambiarla", "cambiarlos", "cambiarlas",
        "conviertelo", "conviertela", "conviertelos", "conviertelas",
        "convertirlo", "convertirla", "convertirlos", "convertirlas"
    ]
    private static let optionalObjects: [[String]] = [
        ["the", "selected", "text"], ["this", "selected", "text"], ["el", "texto", "seleccionado"],
        ["this", "text"], ["the", "text"], ["the", "selection"], ["this", "selection"],
        ["selected", "text"], ["these", "words"], ["this", "sentence"], ["this", "paragraph"],
        ["el", "texto"], ["este", "texto"], ["la", "seleccion"], ["esta", "seleccion"],
        ["estas", "palabras"], ["esta", "frase"], ["este", "parrafo"],
        ["this"], ["it"], ["that"], ["esto"], ["eso"]
    ]
    private static let sourcePrepositions: Set<String> = ["from", "de", "del"]
    private static let prepositions: Set<String> = ["to", "into", "in", "a", "al", "en"]
    private static let singleNegations: Set<String> = ["don't", "never", "no", "sin", "not", "without"]
    private static let doubleNegations: [[String]] = [
        ["do", "not"], ["not", "to"], ["no", "lo"], ["no", "la"], ["no", "los"], ["no", "las"],
        ["sin", "lo"], ["sin", "la"], ["sin", "los"], ["sin", "las"]
    ]
    private static let metalinguisticPrefixes: Set<String> = ["word", "palabra"]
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
        if let plain = plainRequest(for: tokens) { return plain }
        return containsPositiveTranslationTrigger(tokens) ? .unsupportedCombination : nil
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
        if tokens.count == 2, prepositions.contains(tokens[0]) {
            return languageRequest(for: tokens[1])
        }
        if tokens.count == 4, sourcePrepositions.contains(tokens[0]), prepositions.contains(tokens[2]),
           let source = languageRequest(for: tokens[1]), let target = languageRequest(for: tokens[3]) {
            if source == .unsupportedLanguage || target == .unsupportedLanguage {
                return .unsupportedLanguage
            }
            return target
        }
        return nil
    }

    private static func languageRequest(for name: String) -> SelectionTranslationRequest? {
        if englishNames.contains(name) { return .translate(target: .english) }
        if spanishNames.contains(name) { return .translate(target: .spanish) }
        if otherLanguages.contains(name) { return .unsupportedLanguage }
        return nil
    }

    private static func containsPositiveTranslationTrigger(_ tokens: [String]) -> Bool {
        for index in tokens.indices {
            if isNegatedOrMetalinguistic(at: index, in: tokens) { continue }
            let word = tokens[index]
            if directTranslationVerbs.contains(word) || cliticTranslationVerbs.contains(word) {
                return true
            }
            if genericSwitchVerbs.contains(word),
               startsWithDestination(droppingObjectFrom: Array(tokens[(index + 1)...])) {
                return true
            }
            if cliticSwitchVerbs.contains(word), startsWithDestination(Array(tokens[(index + 1)...])) {
                return true
            }
        }
        return false
    }

    private static func isNegatedOrMetalinguistic(at index: Int, in tokens: [String]) -> Bool {
        if index > 0, metalinguisticPrefixes.contains(tokens[index - 1]) { return true }
        if index > 0, singleNegations.contains(tokens[index - 1]) { return true }
        if index >= 2 {
            let pair = [tokens[index - 2], tokens[index - 1]]
            if doubleNegations.contains(pair) { return true }
        }
        return false
    }

    private static func startsWithDestination(droppingObjectFrom tokens: [String]) -> Bool {
        for object in optionalObjects where tokens.starts(with: object) {
            return startsWithDestination(Array(tokens.dropFirst(object.count)))
        }
        return startsWithDestination(tokens)
    }

    private static func startsWithDestination(_ tokens: [String]) -> Bool {
        if tokens.count >= 2, prepositions.contains(tokens[0]), languageRequest(for: tokens[1]) != nil {
            return true
        }
        return tokens.count >= 4
            && sourcePrepositions.contains(tokens[0]) && languageRequest(for: tokens[1]) != nil
            && prepositions.contains(tokens[2]) && languageRequest(for: tokens[3]) != nil
    }
}
