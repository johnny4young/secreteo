import Foundation
import DictationKit
import LiveSpeech

/// Dictation defaults to Ultra, which falls back to v3 until the person downloads it.
enum LiveSpeechSelection: String, CaseIterable {
    case parakeet
    case parakeetUltra
    case appleSpeech

    static let dictationKey = "dictationLiveSpeechEngine"
    /// Every engine must keep dictation within these, Auto included.
    static let dictationLanguages: Set<String> = ["es", "en"]

    /// Off by default: Apple's vocabulary model writes fewer commas, periods and capitals.
    static let appleVocabularyKey = "dictationAppleSpeechVocabulary"

    static func defaultEngine(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> Self {
        physicalMemory <= DictationModelMemory.lightweightMemoryFloorBytes ? .parakeet : .parakeetUltra
    }

    /// Apple Speech needs macOS 26, so a Mac before it never lists or keeps that choice.
    static func selectable(appleSpeechIsSupported: Bool = SpeechAnalyzerLiveEngine.isSupportedOS) -> [Self] {
        appleSpeechIsSupported ? allCases : allCases.filter { $0 != .appleSpeech }
    }

    static func dictation(
        defaults: UserDefaults = .standard,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        appleSpeechIsSupported: Bool = SpeechAnalyzerLiveEngine.isSupportedOS
    ) -> Self {
        let stored = Self(rawValue: defaults.string(forKey: dictationKey) ?? "")
        if let stored, selectable(appleSpeechIsSupported: appleSpeechIsSupported).contains(stored) { return stored }
        return defaultEngine(physicalMemory: physicalMemory)
    }

    init(checkpoint: ParakeetCheckpoint) {
        self = checkpoint == .ultra ? .parakeetUltra : .parakeet
    }
}

@MainActor
enum LiveSpeechPurpose {
    case dictation

    func selectedEngine(
        in defaults: UserDefaults,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> LiveSpeechSelection {
        LiveSpeechSelection.dictation(defaults: defaults, physicalMemory: physicalMemory)
    }

    func language(in defaults: UserDefaults) -> String? {
        let value = defaults.string(forKey: DictationController.languageKey)
        return value.flatMap { LiveSpeechSelection.dictationLanguages.contains($0) ? $0 : nil }
    }
}

enum LiveSpeechFailureMessage {
    static func dictation(_ error: Error) -> String {
        guard let readiness = error as? SpeechAnalyzerLiveReadiness else {
            return L10n.format("Dictation failed: %@", error.localizedDescription)
        }
        switch readiness {
        case .languageRequired:
            return L10n.text("Choose English or Spanish for Apple Speech in Dictation settings.")
        case .unavailable:
            return L10n.text("Apple Speech is unavailable. Choose Parakeet in Dictation settings.")
        case .unsupported:
            return L10n.text("Apple Speech does not support this language. Choose Parakeet in Dictation settings.")
        case .needsDownload(let localeID):
            switch Locale(identifier: localeID).language.languageCode?.identifier ?? localeID {
            case "en":
                return L10n.text("Prepare the English Apple Speech asset in Dictation settings first.")
            case "es":
                return L10n.text("Prepare the Spanish Apple Speech asset in Dictation settings first.")
            default:
                return L10n.text("Prepare the Apple Speech language asset in Dictation settings first.")
            }
        case .ready:
            return L10n.text("Apple Speech could not start. Try Parakeet in Dictation settings.")
        }
    }
}
