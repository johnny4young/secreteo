import DictationKit
import Foundation
import LiveSpeech
import Observation
import Synchronization

/// Injectable Apple Speech locale readiness and installation actions.
struct AppleSpeechAssets: Sendable {
    var readiness: @Sendable (String) async throws -> SpeechAnalyzerLiveReadiness
    var install: @Sendable (String) async throws -> Void

    static let live = Self(
        readiness: { try await SpeechAnalyzerLiveEngine.readiness(language: $0) },
        install: { _ = try await SpeechAnalyzerEngine.ensureAssets(language: $0) })

    static let ready = Self(
        readiness: { .ready($0) },
        install: { _ in })

    /// Fixture stub whose install stays visible long enough to observe, then fails.
    static let failingInstall = Self(
        readiness: { .needsDownload($0) },
        install: { _ in
            try await Task.sleep(for: .seconds(2))
            throw URLError(.notConnectedToInternet)
        })

    /// Fixture stub whose missing set clears each language once installed.
    static func missing(_ initial: Set<String>) -> Self {
        let missing = Mutex(initial)
        return Self(
            readiness: { language in
                let isMissing = missing.withLock { $0.contains(language) }
                return isMissing ? .needsDownload(language) : .ready(language)
            },
            install: { language in
                _ = missing.withLock { $0.remove(language) }
            })
    }
}

/// Tracks missing Apple Speech assets across the global language and Application Profiles.
@MainActor
@Observable
final class AppleSpeechAssetPreparation {
    private(set) var missingLanguages: [String] = []
    private(set) var preparingLanguage: String?
    private(set) var failedLanguage: String?
    /// Ends an install that `clear` or a newer `prepare` replaced.
    @ObservationIgnored private var generation = 0
    /// Only drops an older readiness read.
    @ObservationIgnored private var refreshToken = 0
    @ObservationIgnored private var installTask: Task<Void, Never>?

    /// Global concrete language first, followed by any other concrete language used in an Application Profile.
    static func requiredLanguages(in defaults: UserDefaults) -> [String] {
        var result: [String] = []
        let global = LiveSpeechPurpose.dictation.language(in: defaults)
            ?? DictationFeature.preferredConcreteLanguage()
        if LiveSpeechSelection.dictationLanguages.contains(global) {
            result.append(global)
        }
        if let stored = defaults.string(forKey: DictationTextPreferences.profilesKey),
           let profiles = try? DictationTextPreferences.decodeProfiles(stored) {
            for profile in profiles {
                guard let code = profile.language?.rawValue,
                      LiveSpeechSelection.dictationLanguages.contains(code),
                      !result.contains(code) else { continue }
                result.append(code)
            }
        }
        return result
    }

    func clear() {
        generation += 1
        refreshToken += 1
        installTask?.cancel()
        installTask = nil
        missingLanguages = []
        preparingLanguage = nil
        failedLanguage = nil
    }

    /// False when a newer refresh, `clear`, or cancellation superseded this one.
    @discardableResult
    func refresh(defaults: UserDefaults, assets: AppleSpeechAssets) async -> Bool {
        refreshToken += 1
        let token = refreshToken
        let required = Self.requiredLanguages(in: defaults)
        var missing: [String] = []
        for language in required {
            guard !Task.isCancelled, token == refreshToken else { return false }
            if case .needsDownload = try? await assets.readiness(language) {
                missing.append(language)
            }
        }
        guard !Task.isCancelled, token == refreshToken else { return false }
        missingLanguages = missing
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
        installTask = Task { [weak self] in
            do {
                try await assets.install(language)
                guard let self, self.generation == current, !Task.isCancelled else { return }
                // Stay locked until readiness is re-read, so the stale row cannot start a second install.
                let applied = await self.refresh(defaults: defaults, assets: assets)
                guard self.generation == current else { return }
                self.preparingLanguage = nil
                self.installTask = nil
                if applied, self.missingLanguages.contains(language) {
                    self.failedLanguage = language
                }
            } catch {
                guard let self, self.generation == current, !Task.isCancelled else { return }
                self.preparingLanguage = nil
                self.installTask = nil
                let stillRequired = Self.requiredLanguages(in: defaults).contains(language)
                guard stillRequired else { return }
                self.failedLanguage = language
                if !self.missingLanguages.contains(language) {
                    self.missingLanguages.append(language)
                }
            }
        }
    }
}
