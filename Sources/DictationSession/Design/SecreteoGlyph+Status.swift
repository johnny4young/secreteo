extension DictationController {
    var statusFace: SecreteoGlyphFace {
        if historyFailureShown, !isActive { return .notSaved }
        return Self.statusFace(for: phase, isLoadingModel: isLoadingModel, isMuted: isSpaceMuted)
    }

    nonisolated static func statusFace(
        for phase: Phase, isLoadingModel: Bool, isMuted: Bool = false
    ) -> SecreteoGlyphFace {
        switch phase {
        case .idle: .ready
        case .preparing: .loading
        case .listening: isLoadingModel ? .loading : (isMuted ? .muted : .listening)
        case .delivering: .polishing
        case .verified: .inserted
        case .dispatched: .sent
        case .noSpeech: .noSpeech
        case .failed, .recovery: .notSent
        }
    }
}

extension SecreteoGlyphFace {
    /// Read by VoiceOver on the menu bar icon, after the app's name.
    public var accessibilityName: String {
        switch self {
        case .ready: L10n.text("Ready")
        case .listening: L10n.text("Listening…")
        case .muted: L10n.text("Muted")
        case .loading: L10n.text("Loading the speech model")
        case .polishing: L10n.text("Polishing…")
        case .inserted: L10n.text("Inserted")
        case .sent: L10n.text("Sent, not verified")
        case .notSent: L10n.text("Text wasn’t sent")
        case .notSaved: L10n.text("Not saved to your dictation history.")
        case .noSpeech: L10n.text("No speech detected")
        case .notOwner: L10n.text("Another app handles dictation")
        }
    }
}
