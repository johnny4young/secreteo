import AppKit
import SwiftUI

/// A menu's closed face: the choice, then the two chevrons of a pop-up.
struct SettingsMenuLabel<Title: View>: View {
    let title: Title

    var body: some View {
        HStack(spacing: 6) {
            title
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(SecreteoDesign.secondaryText)
                .accessibilityHidden(true)
        }
        .font(.secreteo(.footnote, .medium))
        .foregroundStyle(SecreteoDesign.text)
        .padding(.horizontal, 9)
        .frame(height: SettingsMetrics.menuHeight)
        .contentShape(Rectangle())
    }
}

/// The app's control chrome around a menu, in place of the system's pop-up button.
private struct SettingsMenuChrome: ViewModifier {
    /// A long choice, such as a microphone's name, truncates here instead of pushing the row's label out.
    static let widest: CGFloat = 250
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        DictationCappedWidth(limit: Self.widest) {
            content
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
        }
        .background(SecreteoDesign.control, in: shape)
        .overlay(
            shape.strokeBorder(SecreteoDesign.controlBorder, lineWidth: SecreteoDesign.borderWidth(contrast))
                .allowsHitTesting(false))
        .modifier(SecreteoButtonResponse(isPressed: false, wash: .ink, outline: AnyShape(shape)))
        .settingsFocusRing(radius: 7)
    }
}

extension View {
    func settingsMenuChrome() -> some View { modifier(SettingsMenuChrome()) }

    /// For a menu the capsule shares: it wears the Settings face only inside Settings.
    func settingsMenuChromeInSettings() -> some View { modifier(SettingsSharedMenuChrome()) }
}

extension EnvironmentValues {
    /// True inside a Settings card, where a shared menu takes the Settings face.
    @Entry var usesSettingsMenuFace = false
}

/// The closed face of a menu the capsule shares: its own there, the Settings face inside Settings.
struct SettingsSharedMenuLabel<Title: View>: View {
    @ViewBuilder let title: Title
    @Environment(\.usesSettingsMenuFace) private var usesSettingsFace

    var body: some View {
        if usesSettingsFace { SettingsMenuLabel(title: title) } else { title }
    }
}

private struct SettingsSharedMenuChrome: ViewModifier {
    @Environment(\.usesSettingsMenuFace) private var usesSettingsFace

    func body(content: Content) -> some View {
        if usesSettingsFace { content.settingsMenuChrome() } else { content }
    }
}

/// Holds the check's place beside the rows that are not chosen, so every title starts on one line.
@MainActor
private enum SettingsMenuMark {
    static let none = NSImage(size: NSSize(width: 14, height: 14))
}

/// One choice from a list. The list is the system's menu, with a check beside the chosen row.
struct SettingsMenu<Value: Hashable>: View {
    struct Option {
        let value: Value
        let title: String
    }

    let identifier: String
    let label: Text
    @Binding var selection: Value
    let options: [Option]

    var body: some View {
        Menu {
            // Plain actions with a drawn check: toggle rows come up disabled in the Settings window.
            ForEach(options, id: \.value) { option in
                Button { selection = option.value } label: {
                    Label {
                        Text(verbatim: option.title)
                    } icon: {
                        option.value == selection
                            ? Image(systemName: "checkmark") : Image(nsImage: SettingsMenuMark.none)
                    }
                }
            }
        } label: {
            SettingsMenuLabel(title: Text(verbatim: chosen))
        }
        // On the menu itself: the chrome around it is not the control.
        .accessibilityLabel(label)
        .accessibilityValue(chosen)
        .accessibilityIdentifier(identifier)
        .settingsMenuChrome()
    }

    private var chosen: String {
        options.first { $0.value == selection }?.title ?? ""
    }
}

/// A filter that is on or off, drawn as a chip beside a menu: checked and washed while it is on.
struct SettingsChipToggleStyle: ToggleStyle {
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 5) {
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .accessibilityHidden(true)
                }
                configuration.label
            }
            .font(.secreteo(.footnote, .medium))
            .foregroundStyle(isOn ? SecreteoDesign.accent : SecreteoDesign.text)
            .padding(.horizontal, 9)
            .frame(height: SettingsMetrics.menuHeight)
            .background(isOn ? SecreteoDesign.accentWash : SecreteoDesign.control, in: shape)
            .overlay(
                shape.strokeBorder(
                    isOn ? SecreteoDesign.selectedBorder : SecreteoDesign.controlBorder,
                    lineWidth: SecreteoDesign.borderWidth(contrast))
                    .allowsHitTesting(false))
            .contentShape(shape)
        }
        .buttonStyle(.secreteoPress(radius: 7))
        .settingsFocusRing(radius: 7)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
