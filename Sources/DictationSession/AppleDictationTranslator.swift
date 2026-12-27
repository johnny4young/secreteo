import Foundation
import Translation
import DictationKit
import LiveSpeech

/// The system translator, only for a language pair already on this Mac. A missing pair is
/// reported, never downloaded here; Settings owns the deliberate download.
struct AppleDictationTranslator: DictationTextTranslating {
    static var isSupportedOS: Bool {
        guard !ProcessInfo.processInfo.arguments.contains(SpeechAnalyzerLiveEngine.simulatedUnsupportedOSArgument)
        else { return false }
        if #available(macOS 26, *) { return true }
        return false
    }

    func translate(_ text: String, from source: String, to target: String) async throws -> String {
        guard Self.isSupportedOS, #available(macOS 26, *) else {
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
