import Foundation
import Translation
import DictationKit

/// The system translator, only for a language pair already on this Mac. A missing pair is
/// reported, never downloaded here; Settings owns the deliberate download.
struct AppleDictationTranslator: DictationTextTranslating {
    static var isSupportedOS: Bool {
        if #available(macOS 26, *) { true } else { false }
    }

    func translate(_ text: String, from source: String, to target: String) async throws -> String {
        guard #available(macOS 26, *) else {
            throw DictationTranslationUnavailable(.unsupportedOS)
        }
        let source = Locale.Language(identifier: source)
        let target = Locale.Language(identifier: target)
        switch await LanguageAvailability().status(from: source, to: target) {
        case .installed:
            break
        case .supported:
            throw DictationTranslationUnavailable(.notInstalled)
        default:
            throw DictationTranslationUnavailable(.unsupported)
        }
        let session = TranslationSession(installedSource: source, target: target)
        return try await session.translate(text).targetText
    }
}
