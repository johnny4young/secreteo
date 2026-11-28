import DictationKit
import Foundation
import Testing

struct DictationCorrectionCommandTests {
    @Test(arguments: [
        ("Change Friday to Monday.", DictationCorrectionCommand.replace("Friday", with: "Monday")),
        ("replace the draft with the final version", .replace("the draft", with: "the final version")),
        ("Cambia viernes por lunes.", .replace("viernes", with: "lunes")),
        ("reemplaza borrador por versión final", .replace("borrador", with: "versión final")),
        ("Delete Friday", .delete("Friday")),
        ("borra viernes", .delete("viernes")),
        ("Scratch that.", .deleteLast),
        ("borra eso", .deleteLast),
        ("Bórralo", .deleteLast)
    ])
    func spokenCommandsParseInEnglishAndSpanish(_ example: (String, DictationCorrectionCommand)) {
        #expect(DictationCorrectionCommand.parse(example.0) == example.1)
    }

    @Test(arguments: ["Let's meet on Friday", "No borres estas notas", "", "change"])
    func ordinaryDictationIsNotACommand(_ text: String) {
        #expect(DictationCorrectionCommand.parse(text) == nil)
    }

    @Test
    func aCommandAppliesOnlyToWhatTheInsertionContains() {
        let inserted = "Ship it on Friday, then tell Ana on Friday evening."
        let edit = DictationCorrectionCommand.replace("friday", with: "monday").edit(in: inserted)
        #expect(edit?.range == (inserted as NSString).range(of: "Friday", options: .backwards))
        #expect(edit?.replacement == "Monday")
        #expect(DictationCorrectionCommand.replace("of plans", with: "monday").edit(in: inserted) == nil)
        #expect(DictationCorrectionCommand.replace("Fri", with: "Mon").edit(in: inserted) == nil)
        let deletion = DictationCorrectionCommand.delete("then").edit(in: inserted)
        #expect(deletion?.range == (inserted as NSString).range(of: "then "))
        #expect(DictationCorrectionCommand.deleteLast.edit(in: inserted)?.range
            == NSRange(location: 0, length: inserted.utf16.count))
    }

    @Test
    func spokenCorrectionsMatchAcrossPausePunctuationAccentsAndPreserveBrandCasing() {
        let paused = "🚀 Desplegar fases. PI y no, JS en Macos."
        let fastEdit = DictationCorrectionCommand.replace("fases PI", with: "FastAPI").edit(in: paused)
        #expect(fastEdit?.range == (paused as NSString).range(of: "fases. PI"))
        #expect(fastEdit?.replacement == "FastAPI")

        let nodeEdit = DictationCorrectionCommand.replace("no JS", with: "Node.js").edit(in: paused)
        #expect(nodeEdit?.range == (paused as NSString).range(of: "no, JS"))
        #expect(nodeEdit?.replacement == "Node.js")

        // Brand camelCase and dotted domains keep their explicit casing even when replacing a capitalized word.
        let macEdit = DictationCorrectionCommand.replace("macos", with: "macOS").edit(in: paused)
        #expect(macEdit?.range == (paused as NSString).range(of: "Macos"))
        #expect(macEdit?.replacement == "macOS")

        let domainEdit = DictationCorrectionCommand.replace("Macos", with: "github.com").edit(in: paused)
        #expect(domainEdit?.replacement == "github.com")
        let periodEdit = DictationCorrectionCommand.replace("Macos", with: "monday.").edit(in: paused)
        #expect(periodEdit?.replacement == "Monday.")
        // A dotted target never matches the same words separated only by a space.
        #expect(DictationCorrectionCommand.replace("github.com", with: "gitlab.com").edit(in: "open github com now") == nil)

        // Diacritic-insensitive fallback preserves exact UTF-16 range after emoji surrogates.
        let accented = "📝 Habla con José mañana."
        let accentEdit = DictationCorrectionCommand.replace("Jose", with: "Johnny").edit(in: accented)
        #expect(accentEdit?.range == (accented as NSString).range(of: "José"))
        #expect(accentEdit?.replacement == "Johnny")

        // Decomposed NFD combining marks match whole graphemes without leaving orphaned marks.
        let decomposed = "Habla con Jose\u{0301} y Pen\u{0303}a hoy."
        let nfdJose = DictationCorrectionCommand.replace("Jose", with: "Johnny").edit(in: decomposed)
        #expect(nfdJose?.range == (decomposed as NSString).range(of: "Jose\u{0301}"))
        let nfdPena = DictationCorrectionCommand.replace("Pena", with: "Juan").edit(in: decomposed)
        #expect(nfdPena?.range == (decomposed as NSString).range(of: "Pen\u{0303}a"))
        let nfcTargetOnNfd = DictationCorrectionCommand.replace("José", with: "Johnny").edit(in: decomposed)
        #expect(nfcTargetOnNfd?.range == (decomposed as NSString).range(of: "Jose\u{0301}"))

        // Symbol-bearing targets must never fall back to stripping symbols.
        let prose = "We use C with 100 items and foo, bar works."
        #expect(DictationCorrectionCommand.replace("C++", with: "Rust").edit(in: prose) == nil)
        #expect(DictationCorrectionCommand.replace("C#", with: "Rust").edit(in: prose) == nil)
        #expect(DictationCorrectionCommand.replace("$100", with: "$200").edit(in: prose) == nil)
        #expect(DictationCorrectionCommand.replace("foo-bar", with: "baz").edit(in: prose) == nil)

        // Multi-word sentence-initial replacement with later uppercase still capitalizes its first word.
        let sentence = "Friday looks good."
        let multi = DictationCorrectionCommand.replace("Friday", with: "next Monday").edit(in: sentence)
        #expect(multi?.replacement == "Next Monday")
    }
}
