import AppKit
import DictationKit
import SwiftUI

/// Resolves a saved bundle identifier to its installed macOS app name and icon,
/// falling back to the raw identifier when the app is not present on disk.
struct DictationApplicationDisplay {
    let name: String
    let icon: NSImage?

    static func resolve(
        bundleIdentifier: String,
        knownURL: URL? = nil,
        applicationURL: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        displayName: (String) -> String = { FileManager.default.displayName(atPath: $0) },
        icon: (String) -> NSImage = { NSWorkspace.shared.icon(forFile: $0) }
    ) -> Self {
        let url = applicationURL(bundleIdentifier).flatMap { fileExists($0.path) ? $0 : nil }
            ?? knownURL.flatMap { fileExists($0.path) ? $0 : nil }
        guard let url else {
            return Self(name: bundleIdentifier, icon: nil)
        }
        let raw = displayName(url.path)
        let cleaned = raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
        let name = cleaned.isEmpty ? bundleIdentifier : cleaned
        return Self(name: name, icon: icon(url.path))
    }

    static func isInstalled(
        bundleIdentifier: String,
        applicationURL: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Bool {
        guard let url = applicationURL(bundleIdentifier) else { return false }
        return fileExists(url.path)
    }
}

/// A text mode and translation per application (or browser domain), saved by bundle identifier.
struct DictationProfileSettings: View {
    let model: DictationTextSettingsModel
    let selectApplication: @MainActor () async -> Void
    @State private var showsProfiles = false
    @State private var showsDomainComposer = false
    @State private var selectedBrowser = "com.apple.Safari"
    @State private var newDomain = ""

    var body: some View {
        Button {
            showsProfiles.toggle()
            if showsProfiles {
                model.refreshInstalledPresets()
                syncSelectedBrowser()
            }
        } label: {
            HStack {
                Text("Application Profiles")
                Spacer()
                Image(systemName: showsProfiles ? "chevron.down" : "chevron.right")
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.secreteoPress(radius: 6, outset: 4))
        .settingsFocusRing(radius: 6, inset: -4)
        .accessibilityValue(showsProfiles ? Text("Expanded") : Text("Collapsed"))
        .accessibilityHint(L10n.text("Shows or hides rules for specific apps and websites."))
        .accessibilityIdentifier("settings-dictation-profiles")
        if showsProfiles { profiles }
    }

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.hasInvalidProfiles {
                Text("Application profiles could not be read. Dictation uses the default mode until you reset them.")
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("settings-dictation-profiles-invalid")
                Button("Reset Application Profiles") { model.resetProfiles() }
                    .accessibilityIdentifier("settings-dictation-profile-reset")
            } else {
                ForEach(model.profiles) { profile in
                    profileRow(profile)
                }
                if showsDomainComposer {
                    domainComposerRow
                }
                actionButtons
            }
            if let error = model.selectionError {
                selectionErrorText(error)
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.notSent)
                    .accessibilityIdentifier("settings-dictation-profile-error")
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button("Add Application Profile…") { Task { await selectApplication() } }
                .disabled(model.isSelectingApplication
                    || model.profiles.count >= DictationTextPreferences.maximumProfiles)
                .accessibilityIdentifier("settings-dictation-profile-add")
            Button("Add Website…") {
                if showsDomainComposer {
                    showsDomainComposer = false
                    model.clearSelectionError()
                } else {
                    model.ensureBrowserInstallCache()
                    syncSelectedBrowser()
                    model.clearSelectionError()
                    showsDomainComposer = true
                }
            }
            .disabled(model.isSelectingApplication
                || model.profiles.count >= DictationTextPreferences.maximumProfiles)
            .accessibilityIdentifier("settings-dictation-profile-domain-new")
            Menu {
                ForEach(DictationProfilePreset.allCases) { preset in
                    let available = model.availableBundleIdentifiers(for: preset)
                    Button(Self.presetTitle(preset)) {
                        model.applyPreset(preset)
                    }
                    .disabled(available.isEmpty
                        || model.profiles.count >= DictationTextPreferences.maximumProfiles)
                    .accessibilityIdentifier("settings-dictation-profile-preset-" + preset.rawValue)
                }
            } label: {
                Text("Add Preset")
            }
            .fixedSize()
            .disabled(model.isSelectingApplication
                || model.profiles.count >= DictationTextPreferences.maximumProfiles)
            .accessibilityIdentifier("settings-dictation-profile-presets")
        }
    }

    private var domainComposerRow: some View {
        let browsers = model.availableBrowsers()
        return HStack(spacing: 6) {
            SettingsMenu(
                identifier: "settings-dictation-profile-domain-browser", label: Text("Browser"),
                selection: $selectedBrowser,
                options: browsers.map { .init(value: $0, title: model.applicationDisplay(for: $0).name) })
            TextField(text: $newDomain, prompt: Text(verbatim: "github.com")) {
                Text("Website")
            }
            .labelsHidden()
            .onSubmit(submitDomainProfile)
            .onExitCommand {
                showsDomainComposer = false
                model.clearSelectionError()
            }
            .accessibilityLabel(Text("Website"))
            .accessibilityIdentifier("settings-dictation-profile-domain-field")
            Button("Add", action: submitDomainProfile)
                .disabled(DictationBrowserDomain.normalize(newDomain) == nil
                    || model.profiles.count >= DictationTextPreferences.maximumProfiles)
                .accessibilityIdentifier("settings-dictation-profile-domain-add")
        }
    }

    private func profileRow(_ profile: DictationApplicationTextProfile) -> some View {
        let display = model.applicationDisplay(for: profile.bundleIdentifier)
        let title = profile.domain.map { "\(display.name) · \($0)" } ?? display.name
        let tooltip = profile.domain.map { "\(profile.bundleIdentifier) (\($0))" } ?? profile.bundleIdentifier
        let rowID = profile.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let icon = display.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 18, height: 18)
                        .accessibilityHidden(true)
                }
                Text(verbatim: title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 56, alignment: .leading)
                    .help(tooltip)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                codeToggleButton(profile: profile, displayName: title)
                Button("Remove") {
                    model.removeProfile(bundleIdentifier: profile.bundleIdentifier, domain: profile.domain)
                }
                .buttonStyle(SecreteoLinkStyle())
                .settingsFocusRing(radius: 5, inset: -4)
                .fixedSize()
                .accessibilityLabel(L10n.text("Remove Application Profile") + ": " + title)
                .accessibilityIdentifier("settings-dictation-profile-remove-" + rowID)
            }
            HStack(spacing: 6) {
                profilePickers(profile: profile, title: title)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                profileDeliveryControls(profile: profile, title: title)
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private func profileDeliveryControls(profile: DictationApplicationTextProfile, title: String) -> some View {
        let rowID = profile.id
        DictationInsertMethodPicker(
            identifier: "settings-dictation-profile-insert-" + rowID,
            label: Text(verbatim: L10n.text("Insert by") + ": " + title),
            selection: profile.effectiveInsertMethod,
            onSelect: {
                model.setProfile(
                    bundleIdentifier: profile.bundleIdentifier, domain: profile.domain, insertMethod: $0)
            })
            .labelsHidden()
        returnToggleButton(profile: profile, displayName: title)
    }

    private func returnToggleButton(profile: DictationApplicationTextProfile, displayName: String) -> some View {
        let terminalBlocked = profile.domain == nil
            && DictationProfilePreset.isTerminal(bundleIdentifier: profile.bundleIdentifier)
        let active = !terminalBlocked && profile.pressesReturnAfterInsert
        return Button {
            model.setProfile(
                bundleIdentifier: profile.bundleIdentifier,
                domain: profile.domain,
                pressReturnAfterInsert: !profile.pressesReturnAfterInsert)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "return")
                    .font(.system(size: 10, weight: .semibold))
                Text("Press Return")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(active ? SecreteoDesign.onAccent : SecreteoDesign.secondaryText)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(
                active ? SecreteoDesign.accent : SecreteoDesign.control,
                in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(active ? SecreteoDesign.accent : SecreteoDesign.controlBorder)
            }
            .contentShape(RoundedRectangle(cornerRadius: 5))
            .opacity(terminalBlocked ? 0.55 : 1)
        }
        .buttonStyle(.secreteoPress(active ? .onAccent : .ink, radius: 5))
        .settingsFocusRing(radius: 5)
        .disabled(terminalBlocked)
        .help(terminalBlocked ? L10n.text("Unavailable in terminals") : L10n.text("Press Return"))
        .accessibilityLabel(L10n.text("Press Return") + ": " + displayName)
        .accessibilityValue(active ? Text("On") : Text("Off"))
        .accessibilityIdentifier("settings-dictation-profile-return-" + profile.id)
    }

    @ViewBuilder
    private func profilePickers(profile: DictationApplicationTextProfile, title: String) -> some View {
        let rowID = profile.id
        DictationLanguagePicker(
            identifier: "settings-dictation-profile-language-" + rowID,
            label: Text(verbatim: L10n.text("Language") + ": " + title),
            selection: profile.language,
            onSelect: {
                model.setProfile(
                    bundleIdentifier: profile.bundleIdentifier, domain: profile.domain, language: $0)
            })
            .labelsHidden()
        DictationTextModePicker(
            identifier: "settings-dictation-profile-mode-" + rowID,
            label: Text(verbatim: L10n.text("Text Mode") + ": " + title), selection: Binding(
                get: { profile.choice },
                set: {
                    model.setProfile(
                        bundleIdentifier: profile.bundleIdentifier, domain: profile.domain, choice: $0)
                }),
            recipes: model.recipes)
            .labelsHidden()
        DictationTranslationPicker(
            identifier: "settings-dictation-profile-translate-" + rowID,
            label: Text(verbatim: L10n.text("Translate Into") + ": " + title),
            selection: Binding(
                get: { profile.translationTarget ?? model.globalTranslationTarget },
                set: {
                    model.setProfile(
                        bundleIdentifier: profile.bundleIdentifier, domain: profile.domain, translationTarget: $0)
                }),
            followsDefault: profile.translationTarget == nil,
            onFollowDefault: {
                model.setProfile(
                    bundleIdentifier: profile.bundleIdentifier, domain: profile.domain, translationTarget: nil)
            })
            .labelsHidden()
    }

    private func codeToggleButton(profile: DictationApplicationTextProfile, displayName: String) -> some View {
        let active = profile.keepsCodeTokens
        return Button {
            model.setProfile(
                bundleIdentifier: profile.bundleIdentifier,
                domain: profile.domain,
                preservesCodeTokens: !profile.keepsCodeTokens)
        } label: {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? SecreteoDesign.onAccent : SecreteoDesign.secondaryText)
                .frame(width: 24, height: 20)
                .background(
                    active ? SecreteoDesign.accent : SecreteoDesign.control,
                    in: RoundedRectangle(cornerRadius: 5))
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(active ? SecreteoDesign.accent : SecreteoDesign.controlBorder)
                }
                .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.secreteoPress(active ? .onAccent : .ink, radius: 5))
        .settingsFocusRing(radius: 5)
        .help(L10n.text("Code"))
        .accessibilityLabel(L10n.text("Code") + ": " + displayName)
        .accessibilityValue(profile.keepsCodeTokens ? Text("On") : Text("Off"))
        .accessibilityIdentifier("settings-dictation-profile-code-" + profile.id)
    }

    private func syncSelectedBrowser() {
        let browsers = model.availableBrowsers()
        if !browsers.contains(selectedBrowser), let first = browsers.first {
            selectedBrowser = first
        }
    }

    private func submitDomainProfile() {
        syncSelectedBrowser()
        guard model.addDomainProfile(bundleIdentifier: selectedBrowser, rawDomain: newDomain) else { return }
        newDomain = ""
        showsDomainComposer = false
    }

    private static func presetTitle(_ preset: DictationProfilePreset) -> String {
        switch preset {
        case .chat: L10n.text("Chat")
        case .email: L10n.text("Email")
        case .code: L10n.text("Code / Terminal")
        }
    }

    private func selectionErrorText(_ error: DictationTextSettingsModel.SelectionError) -> Text {
        switch error {
        case .invalidApplication:
            Text("Choose an application with a valid bundle identifier. Profiles are limited to 64.")
        case .invalidDomain:
            Text("Enter a valid domain such as github.com. Profiles are limited to 64.")
        case .unavailableWindow:
            Text("The application chooser needs a Settings window. Open Settings and try again.")
        }
    }
}
