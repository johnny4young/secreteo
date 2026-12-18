import DictationKit
import Foundation
import LiveSpeech
import Observation
import Synchronization

/// Injectable Apple Speech locale readiness and installation actions.
/// The flag says whether the person also wants the vocabulary model.
struct AppleSpeechAssets: Sendable {
    var readiness: @Sendable (String, Bool) async throws -> SpeechAnalyzerLiveReadiness
    var install: @Sendable (String, Bool) async throws -> Void

    static let live = Self(
        readiness: { try await SpeechAnalyzerLiveEngine.readiness(language: $0, includesVocabulary: $1) },
        install: { try await SpeechAnalyzerEngine.installAssets(language: $0, includesVocabulary: $1) })

    static let ready = Self(
        readiness: { language, _ in .ready(language) },
        install: { _, _ in })

    static let unavailable = Self(
        readiness: { _, _ in .unavailable },
        install: { _, _ in })

    /// Fixture stub whose install stays visible long enough to observe, then fails.
    static let failingInstall = Self(
        readiness: { language, _ in .needsDownload(language) },
        install: { _, _ in
            try await Task.sleep(for: .seconds(2))
            throw URLError(.notConnectedToInternet)
        })

    /// Fixture stub whose missing set clears each language once installed.
    /// `onlyVocabulary` leaves the speech models installed.
    static func missing(_ initial: Set<String>, onlyVocabulary: Bool = false) -> Self {
        let missing = Mutex(initial)
        return Self(
            readiness: { language, includesVocabulary in
                let isMissing = (includesVocabulary || !onlyVocabulary)
                    && missing.withLock { $0.contains(language) }
                return isMissing ? .needsDownload(language) : .ready(language)
            },
            install: { language, _ in
                _ = missing.withLock { $0.remove(language) }
            })
    }
}

/// Tracks missing Apple Speech assets across the global language and Application Profiles.
@MainActor
@Observable
final class AppleSpeechAssetPreparation {
    private(set) var missingLanguages: [String] = []
    private(set) var isUnavailable = false
    private(set) var preparingLanguage: String?
    private(set) var failedLanguage: String?
    /// Ends an install that `clear` or a newer `prepare` replaced.
    @ObservationIgnored private var generation = 0
    /// Only drops an older readiness read.
    @ObservationIgnored private var refreshToken = 0
    /// Equal to `refreshToken` while `missingLanguages` reflects the latest refresh.
    @ObservationIgnored private var appliedToken = 0
    @ObservationIgnored private var installTask: Task<Void, Never>?

    /// Global concrete language first, followed by any other concrete language used in an Application Profile.
    static func requiredLanguages(in defaults: UserDefaults) -> [String] {
        var result: [String] = []
        let global = LiveSpeechPurpose.dictation.language(in: defaults)
            ?? DictationFeature.preferredConcreteLanguage()
        if LiveSpeechSelection.dictationLanguages.contains(global) {
            result.append(global)
        }
        for profile in DictationTextPreferences.profiles(in: defaults) {
            guard let code = profile.language?.rawValue,
                  LiveSpeechSelection.dictationLanguages.contains(code),
                  !result.contains(code) else { continue }
            result.append(code)
        }
        return result
    }

    private static func includesVocabulary(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: LiveSpeechSelection.appleVocabularyKey)
    }

    func clear() {
        generation += 1
        refreshToken += 1
        installTask?.cancel()
        installTask = nil
        missingLanguages = []
        isUnavailable = false
        preparingLanguage = nil
        failedLanguage = nil
    }

    /// False when a newer refresh, `clear`, or cancellation superseded this one.
    @discardableResult
    func refresh(defaults: UserDefaults, assets: AppleSpeechAssets) async -> Bool {
        refreshToken += 1
        let token = refreshToken
        let required = Self.requiredLanguages(in: defaults)
        let includesVocabulary = Self.includesVocabulary(in: defaults)
        var missing: [String] = []
        var unavailable = false
        for language in required {
            guard !Task.isCancelled, token == refreshToken else { return false }
            switch try? await assets.readiness(language, includesVocabulary) {
            case .needsDownload:
                missing.append(language)
            case .unavailable:
                unavailable = true
            default:
                break
            }
        }
        guard !Task.isCancelled, token == refreshToken else { return false }
        isUnavailable = unavailable && missing.isEmpty
        missingLanguages = missing
        appliedToken = token
        if let failedLanguage, !missing.contains(failedLanguage) {
            self.failedLanguage = nil
        }
        return true
    }

    func prepare(_ language: String, defaults: UserDefaults, assets: AppleSpeechAssets) {
        guard preparingLanguage == nil, LiveSpeechSelection.dictationLanguages.contains(language) else { return }
        preparingLanguage = language
        failedLanguage = nil
        generation += 1
        refreshToken += 1
        let current = generation
        let includesVocabulary = Self.includesVocabulary(in: defaults)
        installTask = Task { [weak self] in
            var installFailed = false
            do {
                try await assets.install(language, includesVocabulary)
            } catch {
                installFailed = true
            }
            guard let self, self.generation == current, !Task.isCancelled else { return }
            // Stay locked until readiness is re-read, so the stale row cannot start a second install.
            await self.refresh(defaults: defaults, assets: assets)
            guard self.generation == current else { return }
            self.preparingLanguage = nil
            self.installTask = nil
            // Asking for vocabulary during the install leaves a model missing that nobody tried to get.
            let asksForTheSame = Self.includesVocabulary(in: defaults) == includesVocabulary
            let isMissing = self.missingLanguages.contains(language)
            // A newer refresh may have replaced this one, and may or may not be done.
            let isCurrent = self.appliedToken == self.refreshToken
            if isCurrent, isMissing, installFailed || asksForTheSame {
                self.failedLanguage = language
            } else if installFailed, !isCurrent, Self.requiredLanguages(in: defaults).contains(language) {
                // The refresh still reading drops this if the language turns out ready.
                self.failedLanguage = language
            }
        }
    }
}
