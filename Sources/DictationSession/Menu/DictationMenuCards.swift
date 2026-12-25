import DictationKit
import SwiftUI

/// The last dictation, shown only while Paste Last can still deliver it.
struct DictationMenuLastCard: View {
    let dictation: DictationFeature
    let entry: DictationLastText.Entry
    let inTargetApp: @MainActor (@escaping @MainActor () -> Void) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(DictationMenuFormat.eyebrow(app: entry.app))
                    .lineLimit(1)
                Spacer(minLength: 0)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(DictationMenuFormat.age(of: entry.storedAt, now: context.date))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .secreteoEyebrow()
            Text(entry.text)
                .font(.secreteoSerif(18))
                .foregroundStyle(SecreteoDesign.text)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("menu-last-dictation-text")
            Divider()
            Button {
                inTargetApp { dictation.pasteLast() }
            } label: {
                HStack {
                    Text("Paste Last Dictation")
                        .font(.secreteo(.body, .semibold))
                        .foregroundStyle(SecreteoDesign.accent)
                    Spacer(minLength: 8)
                    if let shortcut = dictation.pasteLastShortcutLabel {
                        Text(shortcut)
                            .font(DictationMenuStyle.shortcut)
                            .foregroundStyle(SecreteoDesign.tertiaryText)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.secreteoPress(radius: 6, outset: 4))
            .settingsFocusRing(radius: 6)
            .accessibilityLabel(L10n.text("Paste Last Dictation"))
            .accessibilityIdentifier("menu-bar-paste-last")
            if dictation.canPasteUnpolished {
                alternate(L10n.text("Paste Without Polish"), identifier: "menu-bar-paste-unpolished")
            }
            if dictation.canPasteOriginal {
                alternate(L10n.text("Paste the Original"), identifier: "menu-bar-paste-original")
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(SecreteoPalette.card.color, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).strokeBorder(SecreteoDesign.hairline).allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu-last-dictation")
    }

    private func alternate(_ title: String, identifier: String) -> some View {
        Button {
            inTargetApp { dictation.pasteLast(alternate: true) }
        } label: {
            Text(title)
                .font(.secreteo(.footnote))
                .foregroundStyle(SecreteoDesign.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.secreteoPress(radius: 5, outset: 4))
        .settingsFocusRing(radius: 5)
        .accessibilityIdentifier(identifier)
    }
}

/// Today's words over the last seven days, with today's bar in amber.
struct DictationMenuToday: View {
    let today: DictationStatsTotals
    let days: [DictationStatsDay]
    let earlierWords: Int?
    /// False until the view shows, so the bars rise from their baseline.
    @State private var hasRisen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Only ever rolls upward, so a new day does not count down from yesterday.
    private var shownWords: Int {
        hasRisen ? today.words : min(earlierWords ?? today.words, today.words)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Today")
                    .secreteoEyebrow()
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(shownWords.formatted(.number.locale(AppLanguage.current.locale)))
                        .font(.secreteoSerif(38))
                        .monospacedDigit()
                        .foregroundStyle(SecreteoDesign.text)
                        .contentTransition(.numericText(value: Double(shownWords)))
                    Text(today.words == 1 ? L10n.text("word") : L10n.text("words"))
                        .font(.secreteoSerif(20, italic: true))
                        .foregroundStyle(SecreteoDesign.secondaryText)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("menu-today-words")
                Text(DictationMenuFormat.detail(today))
                    .font(.secreteo(.caption))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("menu-today-detail")
            }
            Spacer(minLength: 0)
            bars
        }
        .padding(.horizontal, 4)
        .animation(SecreteoMotion.gentle.animation(reduceMotion: reduceMotion), value: shownWords)
        .onAppear { hasRisen = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu-today")
    }

    private var bars: some View {
        let heights = DictationMenuFormat.bars(days)
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(heights.enumerated()), id: \.offset) { index, height in
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(index == heights.count - 1 ? SecreteoPalette.amberMark.color : SecreteoPalette.dayBar.color)
                    .frame(width: 8, height: max(3, 36 * (hasRisen ? height : 0)))
                    .animation(
                        SecreteoMotion.gentle.animation(reduceMotion: reduceMotion)?
                            .delay(DictationMenuFormat.barDelay(index)),
                        value: hasRisen)
            }
        }
        .frame(height: 36, alignment: .bottom)
        .padding(.bottom, 4)
        .accessibilityHidden(true)
    }
}
