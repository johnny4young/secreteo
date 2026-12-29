import Foundation

/// Parsed intent of a spoken "Say how" rewrite instruction when it asks for translation.
public enum SelectionTranslationRequest: Equatable, Sendable {
    case translate(target: DictationTranslationTarget?)
    case unsupportedLanguage
    case unsupportedCombination

    private static let english: Set<String> = ["english", "ingles"]
    private static let spanish: Set<String> = ["spanish", "espanol", "castellano"]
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

    private static let polite =
        #"(?:please|por favor|(?:can|could) you|(?:me )?(?:l[oa]s? )?(?:puedes|podrias))"#
    private static let translate = #"(?:translate|traduc(?:e|ir)(?:l[oa]s?)?)"#
    /// "Pásalo a inglés" asks for a translation; "pásalo a viñetas" does not.
    private static let turnInto =
        #"(?:(?:pasar?|pon(?:er)?|cambiar?|convierte|convertir)(?:l[oa]s?)?|put|turn|change|convert|switch)"#
    private static let object = #"(?: (?:it|this|that|esto|eso"#
        + #"|(?:(?:the|this|these|el|este|la|esta|estas) )?(?:selected )?"#
        + #"(?:text|selection|words|sentence|paragraph|texto|seleccion|palabras|frase|parrafo)(?: seleccionado)?))?"#
    private static let destination: String = {
        let language = "(" + english.union(spanish).union(otherLanguages).joined(separator: "|") + ")"
        return "(?: (?:from|de|del) \(language))? (?:to|into|in|a|al|en) \(language)"
    }()

    /// The whole instruction is a request to translate, with an optional source and target.
    private static let plain = try? NSRegularExpression(
        pattern: "^(?:\(polite) )*(?:(\(translate))|\(turnInto))\(object)(?:\(destination))?(?: (?:please|por favor))*$")
    /// A request to translate among others, unless it is denied or only mentions the word.
    private static let mention = #"(?<!\b(?:don't|never|not|not to|without|(?:no|sin)(?: l[oa]s?)?|word|palabra) )"#
        + #"\b(?:\#(translate)|\#(turnInto)\#(object)\#(destination))\b"#

    /// Parses only the spoken instruction; returns nil when the instruction belongs to Polish.
    public static func parse(_ instruction: String) -> SelectionTranslationRequest? {
        let text = normalized(instruction)
        if let match = plain?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
            let groups = (1...3).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
            let languages = groups[1...].compactMap(\.self)
            if !otherLanguages.isDisjoint(with: languages) { return .unsupportedLanguage }
            if let target = languages.last {
                return .translate(target: english.contains(target) ? .english : .spanish)
            }
            if groups[0] != nil { return .translate(target: nil) }
        }
        return text.range(of: mention, options: .regularExpression) == nil ? nil : .unsupportedCombination
    }

    /// Folded words with one space between them; an apostrophe stays only inside a word.
    private static func normalized(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(
                of: #"(?:[^\p{L}\p{N}']|(?<!\p{L})'|'(?!\p{L}))+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
