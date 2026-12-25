import SwiftUI

/// The dictation half of the menu: the state, the one primary action, the last
/// dictation while it can still be pasted, and today's count.
public struct DictationMenuDashboard: View {
    private let dictation: DictationFeature
    private let openSettings: () -> Void
    /// Runs an action whose words go to the app with focus.
    private let inTargetApp: @MainActor (@escaping @MainActor () -> Void) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        dictation: DictationFeature, openSettings: @escaping () -> Void,
        inTargetApp: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void
    ) {
        self.dictation = dictation
        self.openSettings = openSettings
        self.inTargetApp = inTargetApp
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            primaryAction
            if let entry = dictation.lastDictation {
                DictationMenuLastCard(dictation: dictation, entry: entry, inTargetApp: inTargetApp)
                    .transition(DictationMenuStyle.entrance)
            }
            if dictation.showsMenuToday, let today = dictation.stats.today {
                DictationMenuToday(
                    today: today, days: dictation.stats.week.days, earlierWords: dictation.menuOpening.earlierWords)
                    // A new view per opening, so the bars and the count move again.
                    .id(dictation.menuOpening.number)
                    .transition(.opacity)
            }
        }
        .animation(SecreteoMotion.gentle.animation(reduceMotion: reduceMotion), value: dictation.menuArrangement)
        .task { await dictation.stats.refreshWeek() }
    }

    private var header: some View {
        let owns = dictation.menuState == .ready || dictation.menuState == .live
        return HStack(spacing: 12) {
            ZStack {
                SecreteoGlyph(
                    dictation.statusFace,
                    ink: (owns ? SecreteoPalette.capsuleText : SecreteoPalette.capsuleSecondaryText).color)
                    .frame(width: 26, height: 24)
                    // A new face is a new view, so one fades into the next.
                    .id(dictation.statusFace.rawValue + (owns ? "+" : "-"))
                    .transition(.opacity)
            }
            .frame(width: 44, height: 44)
            .background(DictationMenuStyle.well, in: Circle())
            .overlay { Circle().strokeBorder(DictationMenuStyle.rim) }
            .shadow(color: SecreteoDesign.amber.opacity(owns ? 0.45 : 0), radius: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(dictation.menuTitle)
                    .font(.secreteoSerif(30))
                    .foregroundStyle(SecreteoDesign.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    // Without this the well's height counts as too little room and shrinks the title.
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .accessibilityIdentifier("menu-state-title")
                if let detail = dictation.menuDetail {
                    Text(detail)
                        .font(.secreteo(.caption))
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                        .transition(.opacity)
                        .accessibilityIdentifier("menu-state-detail")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if dictation.showsMenuSwitch {
                Toggle(isOn: Binding(get: { dictation.isEnabled }, set: { dictation.setEnabled($0) })) {
                    Text("Dictate Anywhere")
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(L10n.text("Dictate Anywhere"))
                .transition(.opacity)
                .accessibilityIdentifier("menu-dictation-enabled")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu-state")
    }

    /// The key caps, as VoiceOver reads them.
    private var triggers: String {
        [dictation.holdKeyLabel.map { "\(L10n.text("hold")) \($0)" }, dictation.dictationShortcutLabel]
            .compactMap { $0 }.joined(separator: ", ")
    }

    @ViewBuilder private var primaryAction: some View {
        switch dictation.menuState {
        case .standingBy:
            Button(action: dictation.takeOwnership) {
                Text("Use Secreteo for Dictation")
                    .font(.secreteo(.body, .semibold))
                    .foregroundStyle(SecreteoPalette.capsuleInk.color)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(SecreteoPalette.capsuleAccent.color, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.secreteoPress(.dark, radius: 9))
            .settingsFocusRing(radius: 9)
            .accessibilityIdentifier("menu-bar-take-ownership")
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DictationMenuStyle.capsule, in: RoundedRectangle(cornerRadius: 14))
            // A border that took clicks would cover the button under it.
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(DictationMenuStyle.rim).allowsHitTesting(false) }
            .transition(.opacity)
        case .ready, .live, .setUp, .notReady:
            // One capsule for every state, so it stays put while its words change.
            capsule
            if dictation.menuArrangement.offersKeyboardSettings {
                Button(action: dictation.openKeyboardSettings) {
                    HStack(spacing: 8) {
                        Text("Set 🌐 Key to Do Nothing…")
                            .font(.secreteo(.footnote, .medium))
                            .foregroundStyle(SecreteoDesign.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(SecreteoDesign.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(SecreteoDesign.control, in: RoundedRectangle(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(SecreteoDesign.controlBorder) }
                    .contentShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.secreteoPress(radius: 9))
                .settingsFocusRing(radius: 9)
                .transition(.opacity)
                .accessibilityIdentifier("menu-bar-fn-key-settings")
            }
        }
    }

    private var capsule: some View {
        let dictates = dictation.menuState == .ready || dictation.menuState == .live
        // Another app or a damaged state has its own instruction in Settings, not a setup step.
        let step = dictates || dictation.unavailableMessage != nil ? nil : dictation.setupStep
        let action = dictation.isActive ? L10n.text("Stop Dictating") : L10n.text("Dictate")
        let title = dictates ? action : step?.title ?? L10n.text("Set Up Dictation…")
        return Button {
            if dictates {
                inTargetApp { dictation.toggleDictation() }
            } else if let step {
                dictation.perform(step, openSettings: openSettings)
            } else {
                openSettings()
            }
        } label: {
            DictationMenuCapsuleLabel(
                title: title, showsGlyph: dictates, holdKey: dictates ? dictation.holdKeyLabel : nil,
                shortcut: dictates ? dictation.dictationShortcutLabel : nil,
                progress: step == .downloadingModel ? .some(dictation.modelDownloadFraction) : nil)
        }
        .buttonStyle(SecreteoPressStyle(wash: .light, outline: AnyShape(Capsule()), dimsWhenDisabled: false))
        .settingsFocusRing(radius: 23)
        .disabled(step == .downloadingModel)
        .accessibilityLabel(title)
        .accessibilityValue(dictates ? triggers : downloadProgressAnnouncement(step: step))
        .accessibilityIdentifier(dictates ? "menu-bar-dictate" : "menu-bar-set-up-dictation")
    }

    private func downloadProgressAnnouncement(step: DictationSetupStep?) -> String {
        guard step == .downloadingModel, let fraction = dictation.modelDownloadFraction else { return "" }
        return fraction.formatted(.percent.precision(.fractionLength(0)))
    }
}

enum DictationMenuStyle {
    static let capsule = LinearGradient(
        colors: [SecreteoPalette.capsuleHighlight.color, SecreteoPalette.lacquer.color],
        startPoint: .top, endPoint: .bottom)
    static let well = RadialGradient(
        colors: [SecreteoPalette.capsuleHighlight.color, SecreteoPalette.lacquer.color],
        center: UnitPoint(x: 0.5, y: 0.4), startRadius: 0, endRadius: 24)
    /// Keeps the dark surfaces apart from a dark window.
    static let rim = SecreteoPalette.capsuleText.color.opacity(0.12)
    static let shortcut = Font.secreteo(.footnote, design: .monospaced)
    /// How a block of the menu arrives: it fades in while settling down from just above its place.
    static var entrance: AnyTransition { .opacity.combined(with: .scale(scale: 0.96, anchor: .top)) }
}

/// The always-dark capsule: the action on the left, its real triggers as key caps on the right.
private struct DictationMenuCapsuleLabel: View {
    let title: String
    let showsGlyph: Bool
    let holdKey: String?
    let shortcut: String?
    /// Set while a download runs; an inner nil is a download that has not reported bytes yet.
    var progress: Double??

    /// How much of the triggers is spelled out; the action's name never gives way to them.
    enum Hints: CaseIterable {
        case words, keys, firstKey, none
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(Hints.allCases.enumerated()), id: \.offset) { row(hints: $0.element) }
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(DictationMenuStyle.capsule, in: Capsule())
        .overlay { Capsule().strokeBorder(DictationMenuStyle.rim) }
        .contentShape(Capsule())
    }

    private func row(hints: Hints) -> some View {
        HStack(spacing: 7) {
            if showsGlyph {
                SecreteoGlyph(.listening, ink: SecreteoPalette.capsuleText.color)
                    .frame(width: 22, height: 20)
                    .transition(.opacity)
            }
            Text(title)
                .font(.secreteo(.callout, .medium))
                .foregroundStyle(SecreteoPalette.capsuleText.color)
                .lineLimit(1)
                .contentTransition(.opacity)
                .padding(.leading, showsGlyph ? 3 : 0)
            Spacer(minLength: 4)
            if let holdKey, hints != .none {
                if hints == .words { word(L10n.text("hold")) }
                keyCap(holdKey, isHeld: true)
                if shortcut != nil, hints == .words { word(L10n.text("or")) }
            }
            if let shortcut, hints == .words || hints == .keys || (hints == .firstKey && holdKey == nil) {
                keyCap(shortcut, isHeld: false)
            }
            if let progress {
                ProgressView(value: progress)
                    .controlSize(.small)
                    .frame(width: 60)
                    .tint(SecreteoPalette.capsuleAmber.color)
                    .accessibilityHidden(true)
            }
        }
    }

    private func word(_ text: String) -> some View {
        Text(text)
            .font(.secreteo(.caption))
            .foregroundStyle(SecreteoPalette.capsuleSecondaryText.color)
    }

    private func keyCap(_ label: String, isHeld: Bool) -> some View {
        Text(label)
            .font(.secreteo(.caption, isHeld ? .semibold : .medium))
            .foregroundStyle((isHeld ? SecreteoPalette.capsuleInk : SecreteoPalette.capsuleText).color)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(isHeld ? SecreteoPalette.capsuleAmber.color : .clear, in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                if !isHeld {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(SecreteoPalette.capsuleText.color.opacity(0.25))
                }
            }
    }
}
