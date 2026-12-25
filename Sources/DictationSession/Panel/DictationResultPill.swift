import SwiftUI

/// The capsule after words went out with something to read or press: it contracts to its words.
struct DictationResultPill: View {
    let controller: DictationController
    let words: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false
    @State private var faded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DictationPanelLayout.noticeSpacing) {
            pill
            if let notice = controller.polishNotice {
                Text(notice)
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoPalette.capsuleSecondaryText.color)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("dictation-panel-polish-notice")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(SecreteoPalette.lacquer.color.opacity(0.94), in: RoundedRectangle(cornerRadius: 11))
            }
        }
        .frame(width: DictationPanelLayout.width, alignment: .leading)
        .opacity(faded || (reduceMotion && !settled) ? 0 : 1)
        .onAppear {
            withAnimation(.easeInOut(duration: DictationPanelLayout.resultContraction)) { settled = true }
        }
        .task(id: fades) {
            faded = false
            guard fades else { return }
            try? await Task.sleep(for: DictationPanelLayout.resultHold)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: DictationPanelLayout.resultFadeSeconds)) { faded = true }
        }
    }

    private var fades: Bool {
        DictationPanelLayout.resultFades(
            showsNotice: controller.polishNotice != nil, offersCorrection: controller.learnableCorrection != nil)
    }

    private var pill: some View {
        HStack(spacing: 8) {
            SecreteoGlyph(face, ink: SecreteoPalette.capsuleText.color)
                .frame(width: 28, height: 26)
            Text(controller.correctionSummary ?? insertedTitle)
                .font(.secreteo(.headline, .medium))
                .foregroundStyle(SecreteoPalette.capsuleText.color)
                .lineLimit(1)
                .accessibilityIdentifier("dictation-panel-delivery-status")
                // Read right after the title and from its place, never from an empty spot.
                .overlay(alignment: .leading) { if !controller.historySaveFailed { kept(visible: false) } }
            if controller.historySaveFailed { kept(visible: true).fixedSize() }
            if let learnable = controller.learnableCorrection {
                Button { controller.learnCorrection() } label: {
                    Text(L10n.format("Always write “%@”", learnable.rule.replacement))
                        .lineLimit(1)
                        .modifier(DictationCapsuleChip(ink: SecreteoPalette.capsuleAccent.color))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(L10n.format(
                    "Adds “%@” → “%@” to your text replacements.", learnable.rule.trigger, learnable.rule.replacement))
                .accessibilityIdentifier("dictation-panel-learn-correction")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, controller.learnableCorrection == nil ? 22 : 14)
        // Reduce Motion skips the contraction: the pill cross-fades in at its own width.
        .frame(maxWidth: settled || reduceMotion ? nil : .infinity, alignment: .leading)
        .frame(height: DictationPanelLayout.capsuleHeight)
        .background { DictationLacquer() }
        .clipShape(Capsule())
        .overlay { DictationRimStroke(style: DictationCapsuleRim(face: face), outline: Capsule(), end: 0.16) }
    }

    /// What Secreteo kept is read aloud on every pill and drawn only when saving failed.
    private func kept(visible: Bool) -> some View {
        Text(controller.deliveryPrivacyLine)
            .font(.secreteo(visible ? .footnote : .headline, visible ? .regular : .medium))
            .foregroundStyle(visible ? SecreteoPalette.capsuleNotSent.color : .clear)
            .lineLimit(1)
            .frame(maxWidth: visible ? nil : .infinity, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityIdentifier("dictation-panel-delivery-detail")
    }

    private var face: SecreteoGlyphFace { Self.face(for: controller.phase) }

    /// A paste that could not be read back only claims to have been sent.
    nonisolated static func face(for phase: DictationController.Phase) -> SecreteoGlyphFace {
        if case .dispatched = phase { .sent } else { .inserted }
    }

    private var insertedTitle: String {
        switch (face == .sent, words == 1, controller.targetApp) {
        case (true, true, let target?): L10n.format("1 word sent to %@", target)
        case (true, true, nil): L10n.text("1 word sent.")
        case (true, false, let target?): L10n.format("%d words sent to %@", words, target)
        case (true, false, nil): L10n.format("%d words sent.", words)
        case (false, true, let target?): L10n.format("1 word in %@", target)
        case (false, true, nil): L10n.text("1 word inserted.")
        case (false, false, let target?): L10n.format("%d words in %@", words, target)
        case (false, false, nil): L10n.format("%d words inserted.", words)
        }
    }
}
