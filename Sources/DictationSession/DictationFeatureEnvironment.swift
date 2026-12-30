import AppKit
import ApplicationServices
import DictationOwnership
import LiveSpeech
import MicCapture
import Polish

/// What the feature asks of the system, which a disposable launch and a test replace.
struct DictationFeatureEnvironment {
    var microphoneState: @Sendable () -> MicrophonePermissionState
    var accessibilityIsGranted: @Sendable () -> Bool
    var askForMicrophone: @Sendable () async -> Void
    /// Calls back once the grant arrives, so readiness need not wait for the next poll.
    var askForAccessibility: @MainActor (_ onGranted: @escaping @MainActor () -> Void) -> Void
    var openMicrophoneSettings: @MainActor () -> Void
    /// macOS's “Press 🌐 key to” choice, nil when it was never set.
    var fnKeyUsage: @Sendable () -> Int? = { nil }
    /// macOS Dictation's active double-press shortcut, `.off` when Dictation or its shortcut is off.
    var systemDictationShortcut: @Sendable () -> SystemDictationShortcut = { .off }
    var openKeyboardSettings: @MainActor () -> Void = {}
    var ollamaInstallation: @Sendable () -> OllamaService.InstallationState = { .installedNotRunning }
    var openOllama: @MainActor () -> Void = {}
    var openOllamaDownload: @MainActor () -> Void = {}
    var pullOllamaModel: @Sendable (
        _ model: String,
        _ onProgress: @escaping @Sendable (OllamaService.PullProgress) async -> Void
    ) async throws -> Void = { _, _ in }
    /// Nil when no real model is involved.
    var models: DictationModels?
    var appleSpeechAssets: AppleSpeechAssets = .ready
    /// Portavoz's saved settings, read only when Settings asks.
    var portavozPreferences: @MainActor () -> [String: Any] = { [:] }

    static func live(microphone: MicrophonePermissionClient, models: DictationModels) -> Self {
        Self(
            microphoneState: { microphone.state() },
            accessibilityIsGranted: { AXIsProcessTrusted() },
            askForMicrophone: { _ = await microphone.authorizeIfNeeded() },
            askForAccessibility: { onGranted in
                AccessibilityGrantGuide.shared.show(
                    opensSystemSettings: true, isGranted: { AXIsProcessTrusted() }, onGranted: onGranted)
            },
            openMicrophoneSettings: {
                let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
                if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
            },
            fnKeyUsage: { ModifierKeySetting.systemFnUsage() },
            systemDictationShortcut: { SystemDictationShortcut.current() },
            openKeyboardSettings: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            },
            ollamaInstallation: { OllamaService.installationState() },
            openOllama: {
                if let appURL = OllamaService.installedAppURL() {
                    NSWorkspace.shared.open(appURL)
                } else {
                    NSWorkspace.shared.open(OllamaService.downloadURL)
                }
            },
            openOllamaDownload: {
                NSWorkspace.shared.open(OllamaService.downloadURL)
            },
            pullOllamaModel: { model, onProgress in
                try await OllamaService.pull(model: model, onProgress: onProgress)
            },
            models: models,
            appleSpeechAssets: .live,
            portavozPreferences: {
                UserDefaults.standard.persistentDomain(forName: PortavozPreferenceImport.domain) ?? [:]
            })
    }

    /// A disposable launch reads its fixtures from its arguments.
    static func disposable(arguments: [String], shelf: () -> DictationModels) -> Self {
        let seedsPreferences = arguments.contains("-seed-portavoz-preferences")
        let seedsVocabulary = arguments.contains("-seed-portavoz-vocabulary")
        let seedsRecipes = arguments.contains("-seed-portavoz-recipes")
        var environment = disposable(
            permissionsAreMissing: arguments.contains("-seed-dictation-permissions-missing"),
            portavozPreferences: {
                var fixture: [String: Any] = seedsPreferences ? PortavozPreferenceImport.fixture : [:]
                if seedsVocabulary {
                    fixture.merge(PortavozPreferenceImport.vocabularyMergeFixture) { _, newer in newer }
                }
                if seedsRecipes {
                    fixture.merge(PortavozPreferenceImport.recipesFixture) { _, newer in newer }
                }
                return fixture
            },
            fnKeyIsFree: arguments.contains("-seed-fn-key-free"),
            models: arguments.contains("-seed-model-download-held") ? .heldDownload
                : arguments.contains("-seed-model-shelf") ? shelf() : nil,
            appleSpeechAssets: arguments.contains("-simulate-no-apple-speech") ? .unavailable
                : arguments.contains("-seed-apple-speech-install-fails") ? .failingInstall
                : arguments.contains("-seed-apple-speech-missing") ? .missing(["en", "es"])
                : arguments.contains("-seed-apple-speech-vocabulary-missing")
                    ? .missing(["en", "es"], onlyVocabulary: true) : .ready)
        if arguments.contains("-seed-system-dictation-double-tap-fn") {
            environment.systemDictationShortcut = { .globeTwice }
        } else if arguments.contains("-seed-system-dictation-double-tap-right-command") {
            environment.systemDictationShortcut = { .rightCommandTwice }
        }
        if arguments.contains("-seed-ollama-not-installed") {
            environment.ollamaInstallation = { .notInstalled }
        }
        return environment
    }

    /// A disposable launch never reads a real Portavoz install, only the fixture.
    static func disposable(
        permissionsAreMissing: Bool, seedsPortavozPreferences: Bool = false, fnKeyIsFree: Bool = false,
        models: DictationModels? = nil, appleSpeechAssets: AppleSpeechAssets = .ready
    ) -> Self {
        disposable(
            permissionsAreMissing: permissionsAreMissing,
            portavozPreferences: { seedsPortavozPreferences ? PortavozPreferenceImport.fixture : [:] },
            fnKeyIsFree: fnKeyIsFree,
            models: models,
            appleSpeechAssets: appleSpeechAssets)
    }

    private static func disposable(
        permissionsAreMissing: Bool, portavozPreferences: @escaping @MainActor () -> [String: Any],
        fnKeyIsFree: Bool, models: DictationModels?, appleSpeechAssets: AppleSpeechAssets
    ) -> Self {
        Self(
            microphoneState: { permissionsAreMissing ? .notDetermined : .authorized },
            accessibilityIsGranted: { !permissionsAreMissing },
            askForMicrophone: {},
            // Shows the guide so it can be tested, without opening System Settings.
            askForAccessibility: { onGranted in
                AccessibilityGrantGuide.shared.show(
                    opensSystemSettings: false, isGranted: { !permissionsAreMissing }, onGranted: onGranted)
            },
            openMicrophoneSettings: {},
            fnKeyUsage: { fnKeyIsFree ? 0 : nil },
            models: models,
            appleSpeechAssets: appleSpeechAssets,
            portavozPreferences: portavozPreferences)
    }
}

/// Why turning dictation on or taking it over did not work, when the user can act on it.
enum HandoffProblem: Equatable {
    case shortcutTaken
    case failed

    /// Not ready yet, or another owner in place, is not a failure: Settings shows what to do next.
    init?(_ outcome: HandoffOutcome) {
        switch outcome {
        case .triggerConflict: self = .shortcutTaken
        case .timedOut, .targetNotReady, .busy, .ioError: self = .failed
        case .completed, .alreadyOwner, .notConfirmed, .notAvailable, .superseded, .cancelled: return nil
        }
    }
}
