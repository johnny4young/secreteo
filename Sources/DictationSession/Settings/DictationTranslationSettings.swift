import DictationKit
import SwiftUI
import Translation

/// The default translation target and Apple's English and Spanish language packs. Dictation
/// never downloads them; this is the one deliberate place that does.
struct DictationTranslationSettings: View {
    let model: DictationTextSettingsModel
    var activations: Int = 0
    @State private var installed: Bool?
    @State private var download: TranslationSession.Configuration?
    @State private var downloadFailed = false

    var body: some View {
        SettingsRow(Text("Translate Dictation Into"), hidesTitleFromAccessibility: true) {
            SettingsSegments(
                identifier: "settings-dictation-translate", label: Text("Translate Dictation Into"),
                selection: Binding(
                    get: { model.globalTranslationTarget }, set: { model.setGlobalTranslationTarget($0) }),
                options: [
                    .init(value: DictationTranslationTarget.off, title: Text("Off"), suffix: "off"),
                    .init(value: .english, title: Text("English"), suffix: "en"),
                    .init(value: .spanish, title: Text("Spanish"), suffix: "es")
                ])
        }
        .task(id: activations) { await refresh() }
        .onChange(of: model.translationInUse) { _, inUse in
            if !inUse { downloadFailed = false }
        }
        if let status {
            Text(status)
                .foregroundStyle(downloadFailed ? SecreteoDesign.notSent : SecreteoDesign.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-dictation-translate-status")
        }
        if AppleDictationTranslator.isSupportedOS, installed == false, model.translationInUse {
            Button("Download English and Spanish") {
                downloadFailed = false
                download = TranslationSession.Configuration(
                    source: Locale.Language(identifier: "es"), target: Locale.Language(identifier: "en"))
            }
            .accessibilityIdentifier("settings-dictation-translate-download")
            .translationTask(download, action: Self.prepare { prepared in
                downloadFailed = !prepared
                await refresh()
                download = nil
            })
        }
    }

    /// Only a state that needs the user's action is shown.
    private var status: String? {
        guard model.translationInUse else { return nil }
        guard AppleDictationTranslator.isSupportedOS else {
            return L10n.text("On-device translation requires macOS 26 or later.")
        }
        if downloadFailed { return L10n.text("The languages were not downloaded. Try again when you are online.") }
        guard installed == false else { return nil }
        return L10n.text("English and Spanish are not downloaded yet, so dictation is pasted untranslated.")
    }

    /// Built outside the main actor so the session never crosses isolation.
    nonisolated private static func prepare(
        then finish: @escaping @MainActor @Sendable (Bool) async -> Void
    ) -> (TranslationSession) async -> Void {
        { session in
            let prepared = (try? await session.prepareTranslation()) != nil
            await finish(prepared)
        }
    }

    private func refresh() async {
        guard AppleDictationTranslator.isSupportedOS else {
            installed = false
            return
        }
        let availability = LanguageAvailability()
        let english = Locale.Language(identifier: "en")
        let spanish = Locale.Language(identifier: "es")
        let forward = await availability.status(from: spanish, to: english)
        let backward = await availability.status(from: english, to: spanish)
        let ready = forward == .installed && backward == .installed
        installed = ready
    }
}

extension DictationTextSettingsModel {
    /// The default or any readable application profile translates.
    var translationInUse: Bool {
        globalTranslationTarget != .off
            || (!hasInvalidProfiles && profiles.contains { ($0.translationTarget ?? .off) != .off })
    }
}
