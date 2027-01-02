import Foundation
import Testing
@testable import DictationKit

struct DictationLiteralEscapeTests {
    typealias Case = DictationSpokenQuantitiesTests.Case

    private static let lexicon = DictationLexicon { _, _ in false }

    private func clean(
        _ text: String, replacements: [DictationReplacement] = [], spokenCommands: Bool = true
    ) -> String {
        DictationTextRules.apply(
            text, replacements: replacements, removeFillers: true, spokenCommands: spokenCommands,
            vocabulary: ["Línea"], preservesCodeTokens: true, lexicon: Self.lexicon)
    }

    @Test(arguments: [
        Case("escribe literal nueva línea hoy", "escribe nueva línea hoy"),
        Case("escribe literal nueva li\u{301}nea hoy", "escribe nueva línea hoy"),
        Case("type literal new paragraph here", "type new paragraph here"),
        Case("escribe literal signo de interrogación", "escribe signo de interrogación"),
        Case("say literal scratch that aloud", "say scratch that aloud"),
        Case("di literal borra eso", "di borra eso"),
        Case("type literal github dot com slash secreteo", "type github dot com slash secreteo"),
        Case("type literal twenty dollars and fifty cents", "type twenty dollars and fifty cents"),
        Case("escribe literal arroba Sources slash Foo punto swift", "escribe arroba Sources slash Foo punto swift"),
        Case("say literal new line then new line done", "say new line then\ndone"),
        Case("literal question mark question mark", "question mark?"),
        Case("escribe, literal nueva línea", "escribe, nueva línea"),
        Case("um literal new line", "new line"),
        Case("say literal new line literal new paragraph", "say new line new paragraph"),
        Case("type literal new line and literal twenty dollars", "type new line and twenty dollars")
    ])
    func keepsTheCommandAsWords(_ item: Case) {
        #expect(clean(item.spoken) == item.written)
    }

    @Test(arguments: [
        "a literal translation", "literal translation", "una traducción literal del texto", "literal",
        "add a literal question mark", "agrega un literal signo de interrogación"
    ])
    func leavesTheAdjectiveAsHeard(_ phrase: String) {
        #expect(clean(phrase) == phrase)
    }

    @Test
    func theAdjectiveAfterItsNounDoesNotStopACommand() {
        #expect(clean("es una traducción literal punto y coma sigue") == "es una traducción literal; sigue")
        #expect(clean("en sentido literal, nueva línea sigue") == "en sentido literal\nsigue")
    }

    /// The word is lost only where it asks for an escape.
    @Test(arguments: [
        Case("me costó, literal veinte dólares", "me costó, literal $20"),
        Case("it was literal twenty dollars", "it was literal $20"),
        Case("in a string literal new line second", "in a string literal\nsecond")
    ])
    func anOrdinaryLiteralStaysAndTheCommandRuns(_ item: Case) {
        #expect(clean(item.spoken) == item.written)
    }

    @Test(arguments: [
        Case("Write literal first, check logs, second, run tests", "Write first, check logs, second, run tests"),
        Case("Literal primero, revisar logs, segundo, probar", "primero, revisar logs, segundo, probar"),
        Case("first, check logs, literal second, run tests", "first, check logs, second, run tests"),
        Case("Ana llegó literal primero, Pedro, segundo", "Ana llegó literal primero, Pedro, segundo"),
        Case("Literal primero, luego hablamos", "Literal primero, luego hablamos"),
        Case("first, literal question mark, second, run tests", "- question mark\n- Run tests")
    ])
    func keepsAListCueAsWords(_ item: Case) {
        #expect(DictationTextRules.apply(
            item.spoken, replacements: [], removeFillers: true, spokenCommands: true, lexicon: Self.lexicon)
            == item.written)
    }

    @Test
    func keepsAListCueAsWordsWhereListsAreOff() {
        let spoken = "Write literal first, check logs, second, run tests"
        for preservesCodeTokens in [false, true] {
            #expect(DictationTextRules.apply(
                spoken, replacements: [], removeFillers: true, spokenCommands: true,
                preservesCodeTokens: preservesCodeTokens, formatsLists: false, lexicon: Self.lexicon)
                == "Write first, check logs, second, run tests")
        }
    }

    @Test
    func iconsInReplacementsAreNotMarks() {
        for icon in ["\u{F0000}", "\u{F02A2}", "\u{F14DE}"] {
            let rules = [DictationReplacement(trigger: "git icon", replacement: icon)]
            #expect(clean("literal new line git icon", replacements: rules) == "new line \(icon)")
            #expect(clean("\(icon) literal new line git icon", replacements: rules) == "\(icon) new line \(icon)")
        }
    }

    @Test
    func userTriggersAndLiteralModeWin() {
        let phrase = "literal new line"
        #expect(clean(phrase, spokenCommands: false) == phrase)
        #expect(clean(phrase, replacements: [.init(trigger: phrase, replacement: "LF")]) == "LF")
        #expect(clean("literal question mark", replacements: [.init(trigger: "literal", replacement: "exact")])
            == "exact?")
    }

    @Test
    func listsTheKeptPhrasesForPolish() {
        let phrases = DictationTextRules.literalPhrases(
            in: "type literal new line and literal twenty dollars", replacements: [], preservesCodeTokens: false)
        #expect(phrases == ["new line", "twenty dollars"])
    }

    @Test(arguments: [2_000, 20_000])
    func hostileTextStaysLinear(_ length: Int) {
        for unit in ["literal ", "literal first, a, second, b. ", "literal a ", "literal x dot ", "literal one ", "a", "9", "-"] {
            let text = String(repeating: unit, count: length / unit.count)
            let elapsed = ContinuousClock().measure {
                _ = DictationLiteralEscape(text, triggers: { _ in [] }, preservesCodeTokens: true,
                                           lexicon: Self.lexicon)
            }
            #expect(elapsed < .seconds(3), "\(unit) took \(elapsed)")
        }
    }
}
