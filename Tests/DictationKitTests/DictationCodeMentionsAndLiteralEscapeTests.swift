import Foundation
import Testing
@testable import DictationKit

struct DictationCodeMentionsAndLiteralEscapeTests {
    private static let lexicon = DictationLexicon { word, spanish in
        let english: Set<String> = [
            "check", "review", "look", "at", "home", "work", "docs", "file", "the", "a", "an",
            "please", "for", "me", "and", "or", "in", "on", "to", "add", "type", "say", "write",
            "today", "hello", "world", "morning", "tomorrow", "friday", "monday", "next", "node",
            "question", "mark", "new", "line"
        ]
        let spanishWords: Set<String> = [
            "revisa", "mira", "por", "favor", "esto", "hoy", "escribe", "pon", "agrega",
            "el", "la", "los", "las", "un", "una", "de", "del", "en", "con", "para", "y",
            "empresa", "hola", "mundo", "ma\u{F1}ana", "nueva", "l\u{ED}nea", "signo",
            "interrogaci\u{F3}n", "borra", "eso"
        ]
        return spanish ? spanishWords.contains(word.lowercased()) : english.contains(word.lowercased())
    }

    private func clean(
        _ text: String,
        replacements: [DictationReplacement] = [],
        removeFillers: Bool = false,
        spokenCommands: Bool = true,
        vocabulary: [String] = [],
        preservesCodeTokens: Bool = true
    ) -> String {
        DictationTextRules.apply(
            text,
            replacements: replacements,
            removeFillers: removeFillers,
            spokenCommands: spokenCommands,
            vocabulary: vocabulary,
            preservesCodeTokens: preservesCodeTokens,
            lexicon: Self.lexicon)
    }

    // MARK: - @file and @symbol Code Mentions

    @Test
    func assemblesSpanishArrobaFileAndSymbolMentions() {
        #expect(clean("revisa arroba Sources slash ParakeetEngine punto swift")
            == "revisa @Sources/ParakeetEngine.swift")
        #expect(clean("revisa arroba Package punto Swift.") == "revisa @Package.swift.")
        #expect(clean("revisa arroba punto env") == "revisa @.env")
        #expect(clean("revisa arroba punto github slash workflows slash ci punto yml")
            == "revisa @.github/workflows/ci.yml")
        #expect(clean("revisa arroba DictationCleanCommands+NaturalRepairs.swift")
            == "revisa @DictationCleanCommands+NaturalRepairs.swift")
        #expect(clean("arroba johnny revisa esto") == "@johnny revisa esto")
        #expect(clean("arroba Sources slash LiveSpeech por favor") == "@Sources/LiveSpeech por favor")
    }

    @Test
    func assemblesEnglishAtMentionsWithStrictProseAndFrameworkGuards() {
        #expect(clean("check at Sources slash ParakeetEngine dot swift")
            == "check @Sources/ParakeetEngine.swift")
        #expect(clean("check at Package.swift") == "check @Package.swift")
        #expect(clean("check at Sources/Foo.swift") == "check @Sources/Foo.swift")
        #expect(clean("check at .env") == "check @.env")
        // Ordinary English "at" prose stays untouched.
        #expect(clean("see you at home tomorrow") == "see you at home tomorrow")
        #expect(clean("meet at work please") == "meet at work please")
        // JS frameworks are excluded from bare English "at" without a slash.
        #expect(clean("look at Next.js docs") == "look at Next.js docs")
        #expect(clean("look at Node.js docs") == "look at Node.js docs")
        // Explicit arroba can still bind a framework name.
        #expect(clean("revisa arroba Next.js") == "revisa @Next.js")
    }

    @Test
    func normalizesMentionSegmentsWithVocabularyAndGuardsUnjoinedInteriorWords() {
        let vocab = ["ParakeetEngine", "DictationTextRules"]
        #expect(clean("revisa arroba parakeetengine punto swift", vocabulary: vocab)
            == "revisa @ParakeetEngine.swift")
        #expect(clean("revisa arroba Sources slash parakeet engine punto swift", vocabulary: vocab)
            == "revisa @Sources/ParakeetEngine.swift")
        #expect(clean("revisa arroba parakeet engine por favor", vocabulary: vocab)
            == "revisa @ParakeetEngine por favor")
        // Interior multi-word segment that does not join via vocabulary aborts the whole mention.
        #expect(clean("revisa arroba my cool file punto swift", vocabulary: vocab)
            == "revisa arroba my cool file punto swift")
    }

    @Test
    func guardsEmailsURLsProseAndDisabledCodeTokensOnMentions() {
        // Unlisted-TLD email stays untouched.
        #expect(clean("maria arroba empresa punto es") == "maria arroba empresa punto es")
        // Standard web domain stays untouched by mention assembly.
        #expect(clean("revisa arroba github punto com") == "revisa arroba github.com")
        // Determiner before arroba stays prose.
        #expect(clean("escribe una arroba aqu\u{ED}") == "escribe una arroba aqu\u{ED}")
        // Function word after bare arroba stays prose.
        #expect(clean("pon arroba para empezar") == "pon arroba para empezar")
        // preservesCodeTokens: false never assembles code mentions.
        #expect(clean("revisa arroba Sources slash ParakeetEngine punto swift", preservesCodeTokens: false)
            == "revisa arroba Sources slash ParakeetEngine punto swift")
        #expect(clean("check at Package.swift", preservesCodeTokens: false) == "check at Package.swift")
        // Literal mode never assembles code mentions.
        #expect(clean("revisa arroba Sources slash ParakeetEngine punto swift", spokenCommands: false)
            == "revisa arroba Sources slash ParakeetEngine punto swift")
        // Code mentions already in text are protected from vocabulary rewrites.
        #expect(clean("check @Sources/parakeetengine.swift", vocabulary: ["ParakeetEngine"])
            == "check @Sources/parakeetengine.swift")
    }

    // MARK: - Inline "literal" Escape Hatch

    @Test
    func escapesSpokenCommandsDomainsMentionsAndQuantitiesWithLiteral() {
        #expect(clean("escribe literal nueva l\u{ED}nea hoy", preservesCodeTokens: false)
            == "escribe nueva l\u{ED}nea hoy")
        #expect(clean("type literal new paragraph here", preservesCodeTokens: false)
            == "type new paragraph here")
        #expect(clean("add literal question mark", preservesCodeTokens: false)
            == "add question mark")
        #expect(clean("add literal: question mark", preservesCodeTokens: false)
            == "add question mark")
        #expect(clean("say literal scratch that aloud", preservesCodeTokens: false)
            == "say scratch that aloud")
        #expect(clean("di literal no espera en la llamada", preservesCodeTokens: false)
            == "di no espera en la llamada")
        #expect(clean("type literal github dot com", preservesCodeTokens: false)
            == "type github dot com")
        #expect(clean("type literal twenty dollars", preservesCodeTokens: false)
            == "type twenty dollars")
        #expect(clean("escribe literal arroba Sources slash Foo punto swift", preservesCodeTokens: true)
            == "escribe arroba Sources slash Foo punto swift")
    }

    @Test
    func preservesDeterminerFramedLiteralAndHandlesDuplicateAndCompoundUtterances() {
        // Determiner before "literal" keeps "literal" while still protecting the command phrase.
        #expect(clean("add a literal question mark", preservesCodeTokens: false)
            == "add a literal question mark")
        #expect(clean("agrega un literal signo de interrogaci\u{F3}n", preservesCodeTokens: false)
            == "agrega un literal signo de interrogaci\u{F3}n")
        // Duplicate command: escaped first, active second.
        #expect(clean("say literal new line then new line done", preservesCodeTokens: false)
            == "say new line then\ndone")
        // Trailing self-correction discards earlier literal cleanly.
        #expect(clean("type literal question mark, scratch that", preservesCodeTokens: false)
            == "")
        // Parallel repair preserves literal inside kept clause.
        #expect(clean("en lunes, no espera, en literal veinte d\u{F3}lares", preservesCodeTokens: false)
            == "en veinte d\u{F3}lares")
        // Implicit question prepends ¿ while keeping escaped phrase protected.
        #expect(clean("c\u{F3}mo escribo literal signo de interrogaci\u{F3}n", preservesCodeTokens: false)
            == "\u{BF}c\u{F3}mo escribo signo de interrogaci\u{F3}n?")
    }

    @Test
    func literalEscapeRespectsNFDUserTriggersCodeSpansAndLiteralMode() {
        let nfd = "escribe literal nueva li\u{0301}nea hoy"
        #expect(clean(nfd, preservesCodeTokens: false) == "escribe nueva l\u{ED}nea hoy")
        // Literal mode is a complete no-op.
        #expect(clean("escribe literal nueva l\u{ED}nea hoy", spokenCommands: false)
            == "escribe literal nueva l\u{ED}nea hoy")
        // User trigger claiming "literal" wins over the escape hatch.
        #expect(clean(
            "literal new line",
            replacements: [DictationReplacement(trigger: "literal", replacement: "LITERAL")],
            preservesCodeTokens: false) == "LITERAL\n")
        // Code spans stay untouched.
        #expect(clean("use `literal new line` here", preservesCodeTokens: false)
            == "use `literal new line` here")
    }

    @Test
    func metadataTracksSurvivingLiteralsAndPolishFidelityProtectsMentionsAndLiterals() {
        let kept = DictationTextRules.applyWithMetadata(
            "c\u{F3}mo escribo literal signo de interrogaci\u{F3}n",
            replacements: [],
            removeFillers: false,
            spokenCommands: true,
            preservesCodeTokens: false,
            lexicon: Self.lexicon)
        #expect(kept.text == "\u{BF}c\u{F3}mo escribo signo de interrogaci\u{F3}n?")
        #expect(kept.literalProtectedTerms == ["signo de interrogaci\u{F3}n"])

        let discarded = DictationTextRules.applyWithMetadata(
            "type literal question mark, scratch that",
            replacements: [],
            removeFillers: false,
            spokenCommands: true,
            preservesCodeTokens: false,
            lexicon: Self.lexicon)
        #expect(discarded.text.isEmpty)
        #expect(discarded.literalProtectedTerms.isEmpty)

        // Polish fidelity preserves full @file/@dotfile/@+path mentions as identifiers.
        #expect(DictationPolishFidelity.violation(
            original: "check @Sources/LiveSpeech/ParakeetEngine.swift and @.env please",
            candidate: "Check @Sources/LiveSpeech/ParakeetEngine.swift and @.env, please."
        ) == nil)
        #expect(DictationPolishFidelity.violation(
            original: "check @Sources/LiveSpeech/ParakeetEngine.swift please",
            candidate: "Check @Sources/LiveSpeech/Parakeet.swift please."
        ) == .identifiers)
        #expect(DictationPolishFidelity.violation(
            original: "check @DictationCleanCommands+NaturalRepairs.swift please",
            candidate: "Check @DictationCleanCommands+NaturalRepairs.swift, please."
        ) == nil)

        // Polish fidelity checks literalTerms on full text (including escaped identifiers) and multiset counts.
        #expect(DictationPolishFidelity.violation(
            original: "say new line and new line today",
            candidate: "Say new line today.",
            literalTerms: ["new line", "new line"]
        ) == .protectedTerm)
        #expect(DictationPolishFidelity.violation(
            original: "type @Package.swift today",
            candidate: "Type @Package.swift today.",
            literalTerms: ["@Package.swift"]
        ) == nil)
    }

    @Test
    func handlesMultiDotFilesLookaheadRecoverySlashAcronymsSpelledWebAndParallelRepairLiterals() {
        // #6: Multi-dot filenames and code-extension directories.
        #expect(clean("check at app.test.ts") == "check @app.test.ts")
        #expect(clean("check at Sources/app.config.ts") == "check @Sources/app.config.ts")
        #expect(clean("check at .env.local") == "check @.env.local")
        #expect(clean("check at next.js/page.tsx") == "check @next.js/page.tsx")
        #expect(clean("revisa arroba app punto test punto ts") == "revisa @app.test.ts")

        // #7: Later separators, URLs, or second mentions never abort an earlier valid mention.
        #expect(clean("check at Sources/LiveSpeech and at Package.swift")
            == "check @Sources/LiveSpeech and @Package.swift")
        #expect(clean("revisa arroba DictationTextRules y arroba Package punto swift")
            == "revisa @DictationTextRules y @Package.swift")
        #expect(clean("arroba johnny dime tu punto de vista") == "@johnny dime tu punto de vista")
        #expect(clean("arroba johnny mira https://github.com") == "@johnny mira https://github.com")

        // #8: English "at" guards slash acronyms, numeric ratios/dates, and time abbreviations.
        #expect(clean("works at CI/CD pipeline") == "works at CI/CD pipeline")
        #expect(clean("test at A/B testing") == "test at A/B testing")
        #expect(clean("good at I/O bound") == "good at I/O bound")
        #expect(clean("great at UI/UX design") == "great at UI/UX design")
        #expect(clean("runs at TCP/IP layer") == "runs at TCP/IP layer")
        #expect(clean("open at 24/7 store") == "open at 24/7 store")
        #expect(clean("due at 12/05") == "due at 12/05")
        #expect(clean("meet at p.m. today") == "meet at p.m. today")
        #expect(clean("meet at a.m. tomorrow") == "meet at a.m. tomorrow")

        // #9a: Literal escape covers spelled-out "w w www.apple.com".
        let spelledWeb = DictationTextRules.applyWithMetadata(
            "type literal w w www.apple.com",
            replacements: [],
            removeFillers: false,
            spokenCommands: true,
            preservesCodeTokens: false,
            lexicon: Self.lexicon)
        #expect(spelledWeb.text == "type w w www.apple.com")
        #expect(spelledWeb.literalProtectedTerms == ["w w www.apple.com"])

        // #13: Parallel repair preserves literalRanges starting right on the repeated anchor word.
        let atRepair = DictationTextRules.applyWithMetadata(
            "at Foo.swift, no wait, literal at Bar.swift",
            replacements: [],
            removeFillers: false,
            spokenCommands: true,
            preservesCodeTokens: true,
            lexicon: Self.lexicon)
        #expect(atRepair.text == "at Bar.swift")
        #expect(atRepair.literalProtectedTerms == ["at Bar.swift"])

        let aRepair = DictationTextRules.applyWithMetadata(
            "a ten, no wait, literal a hundred dollars",
            replacements: [],
            removeFillers: false,
            spokenCommands: true,
            preservesCodeTokens: false,
            lexicon: Self.lexicon)
        #expect(aRepair.text == "a hundred dollars")
        #expect(aRepair.literalProtectedTerms == ["a hundred dollars"])

        let unRepair = DictationTextRules.applyWithMetadata(
            "un euro, no espera, literal un mill\u{F3}n de d\u{F3}lares",
            replacements: [],
            removeFillers: false,
            spokenCommands: true,
            preservesCodeTokens: false,
            lexicon: Self.lexicon)
        #expect(unRepair.text == "un mill\u{F3}n de d\u{F3}lares")
        #expect(unRepair.literalProtectedTerms == ["un mill\u{F3}n de d\u{F3}lares"])
    }

    @Test
    func literalEscapeStaysLinearOnRepeatedLiteralTokens() {
        // #11: Guard against quadratic per-match re-tokenization and regex recompilation.
        let payload = String(repeating: "literal a ", count: 6_000)
        let clock = ContinuousClock()
        let start = clock.now
        let result = DictationTextRules.applyWithMetadata(
            payload,
            replacements: [],
            removeFillers: false,
            spokenCommands: true,
            preservesCodeTokens: true,
            lexicon: Self.lexicon)
        let elapsed = start.duration(to: clock.now)
        #expect(result.text == payload.trimmingCharacters(in: .whitespaces))
        #expect(result.literalProtectedTerms.isEmpty)
        #expect(elapsed < .seconds(1), "Literal escape must stay O(N); took \(elapsed)")
    }
}
