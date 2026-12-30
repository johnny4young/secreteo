import Foundation
import LiveSpeech
import LocalModelStore
import Observation
import SwiftUI

/// The shared model folder as Settings shows it.
@MainActor
@Observable
final class DictationModelList {
    private(set) var entries: [DictationModelEntry] = []
    private(set) var removalFailed = false
    var pendingRemoval: DictationModelEntry?

    func refresh(_ models: DictationModels) async {
        entries = await models.inventory()
    }

    /// Drops this app's claim, then reads the folder again so the row shows what is left.
    func remove(_ entry: DictationModelEntry, models: DictationModels) async {
        do {
            _ = try await models.release(entry.id)
            removalFailed = false
        } catch {
            removalFailed = true
        }
        await refresh(models)
    }
}

extension DictationFeature {
    nonisolated static func storeConsumer(bundleIdentifier: String) -> StoreConsumer {
        let name = storeConsumerDisplayName(
            bundleIdentifier: bundleIdentifier,
            displayName: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        return StoreConsumer(bundleID: bundleIdentifier, displayName: name)
    }

    /// Distinguishes Dev/Debug builds from the release app in shared store claims.
    nonisolated static func storeConsumerDisplayName(bundleIdentifier: String, displayName: String?) -> String {
        switch bundleIdentifier {
        case "com.johnny4young.secreteo.dev":
            "Secreteo Dev"
        case "com.johnny4young.secreteo.debug":
            "Secreteo Debug"
        default:
            if let displayName, !displayName.isEmpty, displayName.hasPrefix("Secreteo") {
                displayName
            } else {
                "Secreteo"
            }
        }
    }

    var showsDownloadableUltraInModelList: Bool {
        guard let models = environment.models else { return false }
        let ultraKey = models.key(.speechUltra)
        return !ultraKey.isEmpty && !modelList.entries.contains { $0.id == ultraKey }
    }

    /// Only a model this build pins and dictation is not using: a model in use would be claimed
    /// again on the next readiness check, and an older revision's claim retires on its own.
    func canRemove(_ entry: DictationModelEntry) -> Bool {
        guard entry.isClaimedByThisApp, let models = environment.models else { return false }
        let pinned = Set(DictationModels.Part.allCases.map(models.key))
        let inUse = Set(modelsInUse.map(models.key))
        return pinned.contains(entry.id) && !inUse.contains(entry.id)
    }

    func removeModel(_ entry: DictationModelEntry) {
        guard let models = environment.models else { return }
        switch warmPart(loadedFrom: entry, models: models) {
        case .speechDetector?: warmSpeechDetector.release()
        case .some: warmEngine.release()
        case nil: break
        }
        adoptedParts.removeAll()
        Task { @MainActor in
            await modelList.remove(entry, models: models)
            if entry.id == models.key(.speechUltra), !modelList.removalFailed {
                ultra.markRemoved()
            }
            await refreshReadiness()
        }
    }

    /// The warm model that may hold this entry's files. Ultra falls back to v3, but v3 never loads Ultra.
    func warmPart(loadedFrom entry: DictationModelEntry, models: DictationModels) -> DictationModels.Part? {
        let speech: [DictationModels.Part] = speechEngine == .parakeetUltra ? [.speechUltra, .speech] : [.speech]
        return ([.speechDetector] + speech).first { models.key($0) == entry.id }
    }
}

struct DictationModelListSection: View {
    let dictation: DictationFeature

    var body: some View {
        if !dictation.modelList.entries.isEmpty || dictation.showsDownloadableUltraInModelList {
            SettingsEyebrow(Text("Speech Models"))
            SettingsCard {
                ForEach(Array(dictation.modelList.entries.enumerated()), id: \.element.id) {
                    row($1, index: $0)
                }
                if dictation.showsDownloadableUltraInModelList, let models = dictation.environment.models {
                    ultraDownloadRow(sizeBytes: models.size(.speechUltra))
                }
                if dictation.modelList.removalFailed {
                    Text("Could not remove the model.")
                        .foregroundStyle(SecreteoDesign.notSent)
                        .accessibilityIdentifier("settings-model-remove-failed")
                }
            }
        }
    }

    @ViewBuilder
    private func ultraDownloadRow(sizeBytes: Int) -> some View {
        let locale = AppLanguage.current.locale
        let name = ModelCatalog.parakeetUltra.displayName
        HStack(spacing: 8) {
            Text(verbatim: name)
                .accessibilityIdentifier("settings-model-ultra-name")
            Spacer()
            if dictation.ultra.state == .downloading {
                ProgressView(value: dictation.ultra.fraction)
                    .frame(width: 96)
                    .accessibilityLabel(L10n.text("Downloading Parakeet Ultra…"))
                    .accessibilityIdentifier("settings-model-ultra-progress")
                if let fraction = dictation.ultra.fraction {
                    Text(verbatim: fraction.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityHidden(true)
                }
            } else {
                if sizeBytes > 0 {
                    Text(verbatim: Int64(sizeBytes).formatted(.byteCount(style: .file).locale(locale)))
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityIdentifier("settings-model-ultra-size")
                }
                Button("Download") { dictation.downloadUltra() }
                    .buttonStyle(SecreteoLinkStyle())
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityLabel(L10n.format("Download %@", name))
                    .accessibilityIdentifier("settings-model-download-ultra")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-model-ultra-available")
        if dictation.ultra.state == .failed {
            Text("The download failed.")
                .foregroundStyle(SecreteoDesign.notSent)
                .accessibilityIdentifier("settings-model-ultra-failed")
        }
    }

    private func row(_ entry: DictationModelEntry, index: Int) -> some View {
        let locale = AppLanguage.current.locale
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.name)
                    .accessibilityIdentifier("settings-model-name-\(index)")
                if !entry.sharedWith.isEmpty {
                    Text(verbatim: L10n.format(
                        "Also used by %@", entry.sharedWith.formatted(.list(type: .and).locale(locale))))
                        .font(.secreteo(.micro))
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityIdentifier("settings-model-shared-\(index)")
                }
            }
            Spacer()
            if let bytes = entry.bytes {
                Text(verbatim: Int64(bytes).formatted(.byteCount(style: .file).locale(locale)))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("settings-model-size-\(index)")
            }
            if dictation.canRemove(entry) {
                Button("Remove") { dictation.modelList.pendingRemoval = entry }
                    .buttonStyle(SecreteoLinkStyle())
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityLabel(L10n.format("Remove %@", entry.name))
                    .accessibilityIdentifier("settings-model-remove-\(index)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-model-\(index)")
    }
}

/// Lives on a view that always shows, so the list keeps refreshing after its last row goes away.
struct DictationModelListHost: ViewModifier {
    let dictation: DictationFeature

    func body(content: Content) -> some View {
        content
            .task {
                guard let models = dictation.environment.models else { return }
                await dictation.modelList.refresh(models)
                for await _ in models.changes() { await dictation.modelList.refresh(models) }
            }
            .confirmationDialog(
                Text(verbatim: dictation.modelList.pendingRemoval.map { L10n.format("Remove %@?", $0.name) } ?? ""),
                isPresented: Binding(
                    get: { dictation.modelList.pendingRemoval != nil },
                    set: { if !$0 { dictation.modelList.pendingRemoval = nil } }),
                presenting: dictation.modelList.pendingRemoval
            ) { entry in
                Button("Remove", role: .destructive) { dictation.removeModel(entry) }
                    .accessibilityIdentifier("settings-model-remove-confirm")
            }
    }
}
