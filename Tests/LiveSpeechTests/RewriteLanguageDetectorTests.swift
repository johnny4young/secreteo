import Testing
import LiveSpeech

struct RewriteLanguageDetectorTests {
    @Test(arguments: [
        ("Don't delete these notes.", "en"),
        ("No borres estas notas.", "es"),
        ("Ship it tomorrow morning.", "en"),
        ("Check this draft before noon.", "en"),
        ("Please review the attached notes.", "en"),
        ("Nos vemos mañana temprano.", "es"),
        ("Envíame el reporte hoy.", "es"),
        ("Por favor revisa este borrador.", "es"),
        ("Por favor.", "es"),
        ("Good morning!", "en"),
        ("Hola amigo.", "es"),
        ("Bonjour, merci beaucoup pour votre aide aujourd'hui.", nil),
        ("Veuillez ne pas supprimer ces notes avant la réunion.", nil),
        ("Por favor não apague estas notas antes da reunião.", nil),
        ("Obrigado pela ajuda com este documento hoje.", nil),
        ("Danke schön!", nil),
        ("Das ist sehr gut.", nil),
        ("Guten Tag!", nil),
        ("Merci beaucoup!", nil),
        ("Obrigado amigo.", nil),
        ("Tudo bem com você?", nil),
        ("Ciao grazie mille", nil),
        ("ok sí", nil),
        ("hi", nil)
    ] as [(String, String?)])
    func detectsEnglishAndSpanishWhileRejectingThirdLanguages(text: String, expected: String?) {
        #expect(SpokenLanguageDetector.rewriteLanguage(in: text) == expected)
    }
}
