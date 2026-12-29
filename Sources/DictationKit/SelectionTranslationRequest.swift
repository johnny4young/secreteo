import Foundation

/// Parsed intent of a spoken "Say how" rewrite instruction when it asks for translation.
public enum SelectionTranslationRequest: Equatable, Sendable {
    /// `source` is set only when the user named it.
    case translate(source: DictationTranslationTarget? = nil, target: DictationTranslationTarget?)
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

    private static let polite = #"(?:please|por favor|okay|ok|hey|oye|just|now|ahora|me|que|l[oa]s?"#
        + #"|(?:can|could|would) you|puedes?|podrias?|quiero|quisiera|necesito"#
        + #"|i (?:want|need)(?: you)? to|i'd like(?: you)? to)"#
    private static let closing = #"(?: (?:please|por favor|for me|para mi|now|ahora|thanks|thank you|gracias))*"#
    private static let clitics = "(?:me)?(?:l[oa]s?)?"
    private static let translate = #"(?:translate|tradu(?:ce|cir|ces|zcan?|zcas)\#(clitics))"#
    /// "Pásalo a inglés" asks for a translation; "pásalo a viñetas" does not.
    private static let turnInto = #"(?:(?:pas(?:a|e|ar)|pon(?:er|ga)?|cambi(?:a|e|ar)|convier(?:te|ta)|convertir"#
        + #"|(?:re)?escrib(?:e|a|ir))\#(clitics)|dilo|put|turn|change|convert|switch|(?:re)?write|say)"#
    /// The whole selection, never a part of it such as "the names".
    private static let object = #"(?: (?:it|this|that|esto|eso|everything|all of (?:it|this)|todo(?: esto)?"#
        + #"|(?:todo )?(?:(?:the|this|el|la|est[ea]) )?(?:(?:whole|selected) )?"#
        + #"(?:text|selection|message|email|paragraph|sentence|texto|seleccion|mensaje|correo|parrafo|frase)"#
        + #"(?: seleccionad[oa])?))?"#
    private static let language =
        "(" + english.union(spanish).union(otherLanguages).joined(separator: "|") + ")"
    private static let destination =
        #"(?: (?:from|de|del|in|en) \#(language))? (?:to|into|in|a|al|en) \#(language)"#

    private static let plain = try? NSRegularExpression(
        pattern: "^(?:\(polite) )*(?:(\(translate))|\(turnInto))\(object)(?:\(destination))?\(closing)$")
    /// A clear translation with something else asked before it, after it, or of the language itself.
    private static let combined = [
        "^(?:\(polite) )*(?:\(translate)\(object)(?:\(destination))?|\(turnInto)\(object)\(destination))"
            + " (?:and|but|then|y|pero|luego|don't|without|no|sin) ",
        #"^(?!.*\b(?:don't|never|not?|without|sin)\b).+ (?:and|then|y|luego) "#
            + "(?:\(polite) )*(?:\(translate)|\(turnInto))\(object)\(destination)\(closing)$",
        #"^(?:\#(polite) )*\#(translate)\#(object) (?:to|into|a|al) (?!plain )(?:\w+ \#(language)|\#(language) \w+)$"#
    ].joined(separator: "|")

    /// Parses only the spoken instruction. Any doubt returns nil, and the instruction goes to Polish. So does
    /// "write it in English" when the selection is already in English: that asks for a rewrite.
    public static func parse(_ instruction: String, selectionLanguage: String? = nil) -> SelectionTranslationRequest? {
        let text = normalized(instruction)
        let named = Set(text.split(separator: " ").map(String.init))
            .intersection(english.union(spanish).union(otherLanguages))
        let staysInLanguage = !named.isEmpty && named.allSatisfy {
            !otherLanguages.contains($0) && supported($0).languageCode == selectionLanguage
        }
        if let match = plain?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
            let groups = (1...3).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
            if !otherLanguages.isDisjoint(with: groups[1...].compactMap(\.self)) { return .unsupportedLanguage }
            if groups[0] != nil || (groups[2] != nil && !staysInLanguage) {
                return .translate(source: groups[1].map(supported), target: groups[2].map(supported))
            }
        }
        if staysInLanguage { return nil }
        return text.range(of: combined, options: .regularExpression) == nil ? nil : .unsupportedCombination
    }

    private static func supported(_ language: String) -> DictationTranslationTarget {
        english.contains(language) ? .english : .spanish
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
