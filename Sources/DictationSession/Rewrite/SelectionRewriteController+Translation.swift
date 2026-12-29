import DictationKit
import Foundation

extension SelectionRewriteController {
    static var unsupportedLanguageMessage: String {
        L10n.text("On-device translation only supports English and Spanish.")
    }

    static var unsupportedCombinationMessage: String {
        L10n.text("Translate and replace first, then select the result to rewrite its tone or style.")
    }

    static func translationMessage(for skip: DictationTranslationSkip) -> String {
        switch skip {
        case .sameLanguage:
            L10n.text("The selection is already in that language.")
        case .unknownLanguage:
            L10n.text("The selection's language was not clear, so it was not translated.")
        case .notInstalled:
            L10n.text("Download English and Spanish in System Settings › Language & Region to translate on this Mac.")
        case .unsupported:
            L10n.text("This language pair is not available on this Mac.")
        case .unsupportedOS:
            L10n.text("On-device translation requires macOS 26 or later.")
        case .timedOut:
            L10n.text("The translation took too long. Try again.")
        case .failed:
            L10n.text("The translator could not translate it. Try again.")
        case .changedMeaning:
            L10n.text("The translation changed a fact, name or number, so it is not offered.")
        }
    }
}
