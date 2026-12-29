import Foundation
import Testing
@testable import DictationKit

struct DictationCodeMentionsTests {
    typealias Case = DictationSpokenQuantitiesTests.Case

    private static let lexicon = DictationLexicon { word, spanish in
        spanish && ["para", "de", "empresa", "aquí", "funciona", "aparece"].contains(word)
    }

    private func clean(
        _ text: String, replacements: [DictationReplacement] = [], vocabulary: [String] = [],
        preservesCodeTokens: Bool = true
    ) -> String {
        DictationTextRules.apply(
            text, replacements: replacements, removeFillers: false, spokenCommands: true, vocabulary: vocabulary,
            preservesCodeTokens: preservesCodeTokens, lexicon: Self.lexicon)
    }

    @Test(arguments: [
        Case("revisa arroba Sources slash ParakeetEngine punto swift", "revisa @Sources/ParakeetEngine.swift"),
        Case("revisa arroba Package punto Swift.", "revisa @Package.swift."),
        Case("revisa arroba Sources barra LiveSpeech por favor", "revisa @Sources/LiveSpeech por favor"),
        Case("arroba johnny revisa esto", "@johnny revisa esto"),
        Case("arroba README punto md", "@README.md"),
        Case("revisa arroba punto env", "revisa @.env"),
        Case("mira arroba punto github slash workflows slash ci punto yml", "mira @.github/workflows/ci.yml"),
        Case("check at Package dot swift", "check @Package.swift"),
        Case("check at Sources slash LiveSpeech slash ParakeetEngine dot swift",
             "check @Sources/LiveSpeech/ParakeetEngine.swift"),
        Case("check at Sources/LiveSpeech and at Package.swift", "check @Sources/LiveSpeech and @Package.swift"),
        Case("check at app.test.ts, please", "check @app.test.ts, please"),
        Case("check at tsconfig.app.json", "check @tsconfig.app.json"),
        Case("check at next.js/page.tsx", "check @next.js/page.tsx"),
        Case("revisa arroba Package punto swift, cuesta veinte dólares", "revisa @Package.swift, cuesta $20")
    ])
    func assemblesFilesPathsAndSymbols(_ item: Case) {
        #expect(clean(item.spoken) == item.written)
        #expect(clean(item.spoken, preservesCodeTokens: false).contains("@") == false)
    }

    @Test(arguments: [
        "meet me at five", "look at the logs", "at home", "see you at home slash work", "works at CI/CD speed",
        "open at 24/7", "due at 12/05", "meet at p.m. today", "look at Next.js docs", "at github.com/foo/main.swift",
        "escribe una arroba aquí", "el símbolo arroba funciona", "pon arroba para empezar", "arroba aparece",
        "maria arroba empresa punto es", "juan arroba empresa punto com punto py",
        "escribe a maria arroba empresa.com", "arroba 5", "arroba"
    ])
    func leavesProseAndAddressesAsHeard(_ phrase: String) {
        #expect(clean(phrase) == phrase)
    }

    @Test
    func personalSpellingsReachTheMention() {
        let vocabulary = ["ParakeetEngine"]
        #expect(clean("arroba parakeet engine por favor", vocabulary: vocabulary) == "@ParakeetEngine por favor")
        #expect(clean("revisa arroba Sources slash parakeet engine punto swift", vocabulary: vocabulary)
            == "revisa @Sources/ParakeetEngine.swift")
    }

    @Test
    func userTriggersWin() {
        let rule = DictationReplacement(trigger: "arroba", replacement: "AT")
        #expect(clean("arroba johnny", replacements: [rule]) == "AT johnny")
    }

    @Test
    func polishMayNotChangeAMention() {
        let original = "check @Sources/ParakeetEngine.swift and @Package.swift please"
        #expect(DictationPolishFidelity.violation(
            original: original, candidate: "Check @Sources/ParakeetEngine.swift and @Package.swift, please.") == nil)
        #expect(DictationPolishFidelity.violation(
            original: original,
            candidate: "Check @Sources/ParakeetEngine.swift and @Package.json please.") == .identifiers)
    }

    @Test(arguments: [2_000, 20_000])
    func hostileTextStaysLinear(_ length: Int) {
        for unit in ["a", "9", "-", "at a slash ", "arroba a punto ", "at a/", "at a.", "at "] {
            let text = String(repeating: unit, count: length / unit.count)
            let elapsed = ContinuousClock().measure {
                _ = DictationCodeMentions.edits(in: text, lexicon: Self.lexicon)
            }
            #expect(elapsed < .seconds(2), "\(unit) took \(elapsed)")
        }
    }
}
