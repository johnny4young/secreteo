import DictationKit
import SwiftUI

/// What the rim of a capsule, pill or card says about the phase.
enum DictationCapsuleRim: Equatable {
    case quiet, loading, voice, polish, rewrite, notSent, verified, sent

    /// `transforms`: polishing or translating. A plain paste shares their face but not their light.
    init(face: SecreteoGlyphFace, transforms: Bool = false) {
        switch face {
        case .listening: self = .voice
        case .loading: self = .loading
        case .polishing: self = transforms ? .polish : .quiet
        case .notSent: self = .notSent
        case .inserted: self = .verified
        case .sent: self = .sent
        default: self = .quiet
        }
    }

    /// While you speak the parenthesis is open: only its leading end is lit, and the outcome closes it.
    var isOpen: Bool { self == .voice }

    /// The colour of each end; the long edges between them carry only a trace of it.
    var ends: (leading: Color, trailing: Color) {
        ends(opaque: false)
    }

    func ends(opaque: Bool) -> (leading: Color, trailing: Color) {
        let quiet = SecreteoPalette.capsuleSecondaryText.color.opacity(opaque ? 0.8 : 0.6)
        switch self {
        case .quiet, .loading: return (quiet, quiet)
        case .voice: return (SecreteoPalette.capsuleAmber.color, quiet)
        case .polish: return (SecreteoPalette.capsuleText.color, SecreteoPalette.capsuleText.color)
        case .rewrite: return (SecreteoPalette.capsuleVoiceCrest.color, SecreteoPalette.capsuleText.color)
        case .notSent: return (SecreteoPalette.capsuleNotSent.color, SecreteoPalette.capsuleNotSent.color)
        case .verified: return (SecreteoPalette.capsuleVerified.color, SecreteoPalette.capsuleVerified.color)
        case .sent: return (SecreteoPalette.capsuleAmber.color, SecreteoPalette.capsuleAmber.color)
        }
    }

    var glows: Bool { self == .voice || self == .polish || self == .rewrite || self == .notSent }
}

/// Both ends light up like parentheses; the edges between them stay a hairline.
struct DictationRimStroke<Outline: InsettableShape>: View {
    let style: DictationCapsuleRim
    let outline: Outline
    /// How much of the width each lit end takes.
    var end = 0.056
    var opaque = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let ends = style.ends(opaque: opaque)
        let edgeOpacity = opaque ? (contrast == .increased ? 0.4 : 0.28) : 0.14
        let gradient = LinearGradient(
            stops: [
                .init(color: ends.leading, location: 0), .init(color: ends.leading.opacity(edgeOpacity), location: end),
                .init(color: ends.trailing.opacity(edgeOpacity), location: 1 - end),
                .init(color: ends.trailing, location: 1)
            ],
            startPoint: .leading, endPoint: .trailing)
        let dash: [CGFloat] = style == .loading ? [3, 4] : []
        ZStack {
            if style.glows, !opaque {
                outline.strokeBorder(gradient, lineWidth: 2.4).blur(radius: 3).opacity(0.75)
            }
            outline.strokeBorder(gradient, style: StrokeStyle(lineWidth: 1.2, dash: dash))
        }
        // The glow's blur would otherwise spill past the corners and square off the window's shadow.
        .clipShape(outline)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The capsule family's dark glass, solid when preferred or under Reduce Transparency or Increase Contrast.
struct DictationLacquer: View {
    var tint = 0.8
    var opaque: Bool?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var isOpaque: Bool {
        DictationPanelSurface.resolveOpaque(
            override: opaque, reduceTransparency: reduceTransparency, contrast: contrast)
    }

    var body: some View {
        if isOpaque {
            SecreteoPalette.lacquer.color
        } else {
            Rectangle().fill(.ultraThinMaterial)
            SecreteoPalette.lacquer.color.opacity(tint)
        }
    }
}

/// When the capsule may animate. Once the microphone has closed, every frame competes with the
/// stop tail and the paste, so nothing does.
enum DictationCapsuleMotion {
    static func settle(microphoneIsOpen: Bool) -> Animation? {
        microphoneIsOpen ? .easeOut(duration: 0.14) : nil
    }

    static func phaseChange(microphoneIsOpen: Bool, reduceMotion: Bool) -> Animation? {
        microphoneIsOpen && !reduceMotion ? .easeOut(duration: 0.2) : nil
    }

    /// The small indicator's faces cross-fade and its capsule grows only while the microphone is open.
    static func indicatorChange(microphoneIsOpen: Bool, duration: TimeInterval) -> Animation? {
        microphoneIsOpen ? .easeOut(duration: duration) : nil
    }

    /// A settled outcome has no delivery left to hold back, so the indicator may grow into the
    /// card of a refusal, no speech, or a failure with words to keep. Never on the way into or out of delivering.
    static func settledChange(
        to phase: DictationController.Phase, hasRecoveryWords: Bool = false, duration: TimeInterval
    ) -> Animation? {
        switch phase {
        case .recovery, .noSpeech: .easeOut(duration: duration)
        case .failed where hasRecoveryWords: .easeOut(duration: duration)
        default: nil
        }
    }

    /// The elapsed time reads the moment of Stop from then on.
    static func clock(tick: Date, stoppedAt: Date?) -> Date { stoppedAt ?? tick }
}

/// How the capsule's one line is shared: the words always keep their part, and the chips give way first.
enum DictationCapsuleBudget {
    static let leading: CGFloat = 16
    static let trailing: CGFloat = 7
    static let spacing: CGFloat = 8
    static let face: CGFloat = 28
    static let cancel: CGFloat = 28
    static let wordsShare: CGFloat = 0.45

    static var content: CGFloat { DictationPanelLayout.width - leading - trailing }
    static var words: CGFloat { (content * wordsShare).rounded(.up) }
    static var chips: CGFloat { content - face - cancel - 3 * spacing - words }

    /// What the chips give up, in order, before the words lose a point.
    enum Density { case full, compact, tight, minimal }
}

/// The dictation as one dark-glass parenthesis: its face on the left, the words in the middle,
/// the voice as light rising from below.
struct DictationCapsuleView: View {
    let controller: DictationController
    var opaque: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var isOpaque: Bool {
        DictationPanelSurface.resolveOpaque(
            override: opaque, reduceTransparency: reduceTransparency, contrast: contrast)
    }

    var body: some View {
        VStack(spacing: DictationPanelLayout.noticeSpacing) {
            HStack(spacing: DictationCapsuleBudget.spacing) {
                face
                words.frame(minWidth: DictationCapsuleBudget.words, alignment: .leading).layoutPriority(-1)
                DictationCappedWidth(limit: DictationCapsuleBudget.chips) {
                    ViewThatFits(in: .horizontal) {
                        chips(.full)
                        chips(.compact)
                        chips(.tight)
                        chips(.minimal)
                    }
                }
                cancel
            }
            .padding(.leading, DictationCapsuleBudget.leading)
            .padding(.trailing, DictationCapsuleBudget.trailing)
            .frame(width: DictationPanelLayout.width, height: DictationPanelLayout.capsuleHeight)
            .background { glass }
            .clipShape(Capsule())
            .overlay { rim }
            .animation(
                DictationCapsuleMotion.phaseChange(microphoneIsOpen: microphoneIsOpen, reduceMotion: reduceMotion),
                value: controller.statusFace)
            if let notice = controller.microphoneNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(SecreteoPalette.capsuleSecondaryText.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 12)
                    .frame(height: DictationPanelLayout.noticeHeight)
                    .dictationNoticeSurface(in: Capsule(), opaque: isOpaque)
                    .accessibilityIdentifier("dictation-panel-microphone-notice")
            }
        }
        .frame(
            width: DictationPanelLayout.width,
            height: DictationPanelLayout.capsuleHeight(showsNotice: controller.microphoneNotice != nil))
        // Dark over any app and in either appearance, so the words stay legible.
        .environment(\.colorScheme, .dark)
    }

    private var face: some View {
        SecreteoGlyph(controller.statusFace, ink: SecreteoPalette.capsuleText.color)
            .frame(width: DictationCapsuleBudget.face, height: 26)
            .background {
                // The face is the state; its name is there to be read, not seen.
                Text(title)
                    .font(.system(size: 1))
                    .foregroundStyle(.clear)
                    .lineLimit(1)
                    .frame(width: DictationCapsuleBudget.face, height: 26)
                    .clipped()
                    .accessibilityIdentifier("dictation-panel-state")
            }
            .background {
                if showsModelLoading {
                    Color.clear
                        .accessibilityElement()
                        .accessibilityLabel(L10n.text("Loading the speech model"))
                        .accessibilityIdentifier("dictation-panel-loading")
                }
            }
    }

    @ViewBuilder private var words: some View {
        if case .failed(let message) = controller.phase {
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SecreteoPalette.capsuleText.color)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
        } else if hasWords {
            DictationCapsuleTranscript(
                identifier: "dictation-panel-transcript",
                confirmed: controller.confirmedText, partial: controller.partialText,
                spoken: DictationAssembler.text(confirmed: controller.confirmedText, partial: controller.partialText),
                settle: DictationCapsuleMotion.settle(microphoneIsOpen: microphoneIsOpen))
        } else {
            // No words yet: the state says what is happening, and the hint what to do.
            VStack(alignment: .leading, spacing: 1) {
                stateTitle(size: 13, ink: SecreteoPalette.capsuleText.color)
                if let hint {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(SecreteoPalette.capsuleSecondaryText.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityIdentifier("dictation-panel-hint")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Seen here, read from the face: one element carries the state for assistive tech.
    private func stateTitle(size: CGFloat, ink: Color) -> some View {
        Text(title)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(ink)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityHidden(true)
    }

    private func chips(_ density: DictationCapsuleBudget.Density) -> some View {
        HStack(spacing: density == .tight || density == .minimal ? 4 : 6) {
            if hasWords, controller.phase == .delivering || showsModelLoading {
                stateTitle(size: 12, ink: SecreteoPalette.capsuleSecondaryText.color)
            }
            if let target = controller.targetApp, controller.isActive {
                targetChip(target, named: density == .full)
            }
            if controller.isActive, controller.phase != .delivering,
               density != .minimal, let badge = languageOverrideBadge {
                Text(verbatim: badge.code)
                    .lineLimit(1)
                    .fixedSize()
                    .modifier(DictationCapsuleChip(opaque: isOpaque))
                    .accessibilityLabel(L10n.text("Language"))
                    .accessibilityValue(badge.accessibilityValue)
                    .accessibilityIdentifier("dictation-panel-language")
            }
            if controller.isActive, controller.phase != .delivering {
                pickers(modeLimit: density == .tight || density == .minimal ? 44 : 116)
            } else if controller.isPolishing {
                skip(
                    word: L10n.text("unpolished"), action: L10n.text("Paste without polish"),
                    identifiers: ("dictation-panel-skip-polish", "dictation-panel-polish-hint"))
            } else if controller.isTranslating {
                skip(
                    word: L10n.text("untranslated"), action: L10n.text("Paste untranslated"),
                    identifiers: ("dictation-panel-skip-translation", "dictation-panel-translate-hint"))
                if density != .tight, density != .minimal {
                    Text(verbatim: "→ " + (density == .full ? translationName : translationCode))
                        .lineLimit(1)
                        .fixedSize()
                        .modifier(DictationCapsuleChip(opaque: isOpaque))
                }
            }
            if controller.phase == .listening {
                DictationCapsuleElapsed(start: controller.captureStartedAt, isRunning: microphoneIsOpen)
            }
        }
    }

    private var languageOverrideBadge: (code: String, accessibilityValue: String)? {
        switch controller.textPolicy.languageOverride {
        case nil: return nil
        case .english: return ("EN", L10n.text("English"))
        case .spanish: return ("ES", L10n.text("Spanish"))
        case .automatic: return ("Auto", L10n.text("Automatic"))
        }
    }

    /// The app the words go to. Short of room it is only the pencil, and the name moves to its help.
    @ViewBuilder
    private func targetChip(_ target: String, named: Bool) -> some View {
        if named {
            DictationCappedWidth(limit: 96) {
                HStack(spacing: 3) {
                    Image(systemName: "pencil").font(.system(size: 9, weight: .semibold))
                    Text(target)
                        .lineLimit(1)
                        .accessibilityIdentifier("dictation-panel-target")
                }
            }
            .modifier(DictationCapsuleChip(ink: SecreteoPalette.capsuleAccent.color, opaque: isOpaque))
        } else {
            Image(systemName: "pencil")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(SecreteoPalette.capsuleAccent.color)
                .frame(width: 14, height: 24)
                .help(target)
                .accessibilityElement()
                .accessibilityLabel(target)
                .accessibilityIdentifier("dictation-panel-target")
        }
    }

    @ViewBuilder
    private func pickers(modeLimit: CGFloat) -> some View {
        DictationTextModePicker(
            identifier: "dictation-panel-text-mode", label: Text("Text mode"),
            selection: Binding(get: { controller.textChoice }, set: { controller.selectTextChoice($0) }),
            recipes: controller.availableRecipes)
            .modifier(DictationCapsuleMenu(maxWidth: modeLimit, opaque: isOpaque))
            .disabled(!controller.canChangeTextMode)
        DictationTranslationPicker(
            identifier: "dictation-panel-translate", label: Text("Translate into"),
            selection: Binding(
                get: { controller.translationTarget }, set: { controller.selectTranslationTarget($0) }),
            offSymbol: "translate")
            .modifier(DictationCapsuleMenu(maxWidth: 56, opaque: isOpaque))
            .disabled(!controller.canChangeTextMode)
    }

    /// The Esc key drawn as a key: pressing it or clicking it pastes the words as they were said.
    @ViewBuilder
    private func skip(word: String, action: String, identifiers: (button: String, word: String)) -> some View {
        Button { controller.skipPolish() } label: {
            Text(verbatim: "esc")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(SecreteoPalette.capsuleText.color)
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(.white.opacity(isOpaque ? 0.11 : 0.08), in: RoundedRectangle(cornerRadius: 4))
                .overlay {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(isOpaque ? 0.28 : 0.22))
                }
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action)
        .accessibilityIdentifier(identifiers.button)
        Text(word)
            .font(.system(size: 12))
            .foregroundStyle(SecreteoPalette.capsuleSecondaryText.color)
            .fixedSize()
            .accessibilityIdentifier(identifiers.word)
    }

    private var cancel: some View {
        Button { controller.cancel() } label: {
            DictationCapsuleCloseGlyph(opaque: isOpaque)
                .frame(width: DictationCapsuleBudget.cancel, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A posted paste cannot be recalled; cancelling would only hide its outcome.
        .disabled(controller.phase == .delivering)
        .opacity(controller.phase == .delivering ? 0.4 : 1)
        .accessibilityLabel(L10n.text("Cancel dictation"))
        .accessibilityIdentifier("dictation-panel-cancel")
    }

    @ViewBuilder private var glass: some View {
        DictationLacquer(opaque: isOpaque)
        if controller.phase == .listening {
            DictationCapsuleVoice(
                controller: controller,
                motion: DictationLiquidShape.motion(microphoneIsOpen: microphoneIsOpen, reduceMotion: reduceMotion),
                paused: !microphoneIsOpen, dimmed: showsModelLoading, opaque: isOpaque)
            // Kept under the controls so it never covers one for assistive tech.
            Color.clear
                .frame(height: 6)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .accessibilityElement()
                .accessibilityLabel(L10n.text("Audio level"))
                .accessibilityIdentifier("dictation-panel-meter")
        }
    }

    private var rim: some View {
        DictationRimStroke(
            style: DictationCapsuleRim(
                face: controller.statusFace, transforms: controller.isPolishing || controller.isTranslating),
            outline: Capsule(), opaque: isOpaque)
    }

    private var showsModelLoading: Bool { controller.phase == .listening && controller.isLoadingModel }

    private var microphoneIsOpen: Bool { DictationWaveform.animates(for: controller) }

    private var hasWords: Bool { !controller.confirmedText.isEmpty || !controller.partialText.isEmpty }

    private var translationName: String {
        controller.translationTarget == .spanish ? L10n.text("Spanish") : L10n.text("English")
    }

    private var translationCode: String { controller.translationTarget.rawValue.uppercased() }

    private var hint: String? {
        switch controller.phase {
        case .preparing: L10n.text("Preparing microphone…")
        case .listening where showsModelLoading:
            L10n.text("Keep talking. Your words appear once the model is ready.")
        case .listening: L10n.text("Listening…")
        default: nil
        }
    }

    private var title: String {
        switch controller.phase {
        case .preparing:
            return L10n.text("Preparing dictation…")
        case .listening:
            return showsModelLoading ? L10n.text("Loading speech model…") : L10n.text("Dictating")
        case .delivering:
            if controller.isTranslating { return L10n.text("Translating…") }
            return controller.isPolishing ? L10n.text("Polishing…") : L10n.text("Inserting…")
        case .failed(let message):
            return message
        case .idle, .verified, .dispatched, .noSpeech, .recovery:
            return ""
        }
    }
}

/// A quiet chip on the dark glass.
struct DictationCapsuleChip: ViewModifier {
    var ink = SecreteoPalette.capsuleText.color
    var opaque = false

    func body(content: Content) -> some View {
        content
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(ink)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(.white.opacity(opaque ? 0.11 : 0.08), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(opaque ? 0.22 : 0.14)) }
    }
}

/// The circular close icon shared by the capsule and the rewrite card.
struct DictationCapsuleCloseGlyph: View {
    var opaque = false

    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(SecreteoPalette.capsuleSecondaryText.color)
            .frame(width: 18, height: 18)
            .background(.white.opacity(opaque ? 0.11 : 0.08), in: Circle())
            .overlay { if opaque { Circle().strokeBorder(.white.opacity(0.2)) } }
    }
}

extension View {
    func dictationNoticeSurface<S: InsettableShape>(in shape: S, opaque: Bool) -> some View {
        background(opaque ? SecreteoPalette.lacquer.color : SecreteoPalette.lacquer.color.opacity(0.94), in: shape)
            .overlay {
                if opaque { shape.strokeBorder(SecreteoPalette.capsuleText.color.opacity(0.22)) }
            }
    }
}

/// The same chip around a picker, without the system's button chrome.
private struct DictationCapsuleMenu: ViewModifier {
    let maxWidth: CGFloat
    var opaque = false

    func body(content: Content) -> some View {
        DictationCappedWidth(limit: maxWidth) {
            content
                .labelsHidden()
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .lineLimit(1)
        }
        .modifier(DictationCapsuleChip(opaque: opaque))
    }
}

/// Hugs its content up to a width, then lets it truncate.
struct DictationCappedWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(ProposedViewSize(width: limit, height: proposal.height))
        return CGSize(width: min(size.width, limit), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The time since the first audio. It stops counting at Stop instead of ticking through the delivery.
private struct DictationCapsuleElapsed: View {
    let start: Date?
    let isRunning: Bool
    @State private var stoppedAt: Date?

    var body: some View {
        Group {
            if isRunning {
                TimelineView(.periodic(from: .now, by: 1)) { label(at: $0.date) }
            } else {
                label(at: .now)
            }
        }
        .onChange(of: isRunning, initial: true) { stoppedAt = isRunning ? nil : .now }
    }

    private func label(at tick: Date) -> some View {
        Text(DictationCompactIndicator.elapsed(
            since: start, now: DictationCapsuleMotion.clock(tick: tick, stoppedAt: stoppedAt)))
            .font(.system(size: 13, weight: .medium, design: .monospaced))
            .foregroundStyle(SecreteoPalette.capsuleSecondaryText.color)
            .lineLimit(1)
            .fixedSize()
            .accessibilityIdentifier("dictation-panel-elapsed")
    }
}

/// Reads the microphone level in a view of its own, so each buffer redraws the light and not the capsule.
private struct DictationCapsuleVoice: View {
    let controller: DictationController
    let motion: DictationLiquidShape.Motion
    let paused: Bool
    let dimmed: Bool
    let opaque: Bool

    var body: some View {
        DictationLiquidLevel(level: controller.micLevel, motion: motion, paused: paused, dimmed: dimmed, opaque: opaque)
            .equatable()
    }
}
