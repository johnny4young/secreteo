import DictationKit
import SwiftUI

/// A day's heading, or the line before the rows found by meaning.
struct DictationHistoryDivider: View {
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Text(title.uppercased(with: AppLanguage.current.locale))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .tracking(1.5)
                .foregroundStyle(SecreteoDesign.tertiaryText)
            Rectangle().fill(SecreteoDesign.hairline).frame(height: 1).accessibilityHidden(true)
        }
        .padding(.horizontal, 6)
        .padding(.top, 14)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

enum DictationHistoryFormat {
    static func title(of section: DictationDayLog.Section, now: Date, calendar: Calendar = .current) -> String {
        let date = date(section.start, now: now, calendar: calendar)
        let title = switch section.day {
        case .today: L10n.text("Today") + " · " + date
        case .yesterday: L10n.text("Yesterday")
        case .earlier: date
        }
        return title.uppercased(with: AppLanguage.current.locale)
    }

    /// The weekday, day and month, with the year once it is not this one.
    static func date(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let locale = AppLanguage.current.locale
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated).day().month(.abbreviated)
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
        return date.formatted(style)
    }

    /// The system's locale, so the 12 or 24-hour choice in System Settings holds whatever the app language.
    static func time(
        _ date: Date, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        date.formatted(Date.FormatStyle(locale: locale, timeZone: timeZone).hour().minute())
    }

    static func words(_ count: Int) -> String {
        count == 1 ? L10n.text("1 word") : L10n.format("%d words", count)
    }

    /// The noun alone, beside a numeral set in another face.
    static func wordsNoun(_ count: Int) -> String {
        count == 1 ? L10n.text("word") : L10n.text("words")
    }

    /// What happened to the text; the mode is told in words beside it.
    static func face(for delivery: DictationRecordDelivery) -> SecreteoGlyphFace {
        switch delivery {
        case .verified: .inserted
        case .dispatched: .sent
        case .notDelivered: .notSent
        }
    }
}

struct DictationHistoryRow: View {
    let record: DictationRecord
    let index: Int
    /// Rows found by meaning are ranked, so each says its own day against this one.
    let day: DictationHistoryDays?
    var vocabularyTerms: @MainActor () -> [String] = { [] }
    var replacementCount: @MainActor () -> Int = { 0 }
    var canTeach: @MainActor (String, String) -> Bool = { DictationTextRules.learning($0, as: $1, into: []) != nil }
    var onTeach: @MainActor (String, String) -> Bool = { _, _ in false }
    let onDelete: () -> Void
    @State private var copied = false
    @State private var showsOriginal = false
    @State private var showsTeach = false
    @State private var learned = false
    @Environment(\.colorSchemeContrast) private var contrast

    private var isNotDelivered: Bool { record.delivery == .notDelivered }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(DictationHistoryFormat.time(record.createdAt))
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(SecreteoDesign.tertiaryText)
                .lineLimit(1)
                .fixedSize()
                .frame(width: 72, alignment: .trailing)
                .padding(.top, 3)
            SecreteoGlyph(face, ink: SecreteoDesign.accent)
                .frame(width: 18, height: 18)
                .padding(.top, 3)
                .accessibilityElement()
                .accessibilityLabel(face.accessibilityName)
                .accessibilityIdentifier("dictation-history-state-\(index)")
            VStack(alignment: .leading, spacing: 6) {
                Text(record.text)
                    .font(.system(size: 16.5))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .lineLimit(6)
                    .accessibilityIdentifier("dictation-history-text-\(index)")
                if showsOriginal, let original = record.originalText {
                    Text(original)
                        .font(.secreteoSerif(18.5, italic: true))
                        .foregroundStyle(SecreteoDesign.tertiaryText)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("dictation-history-heard-\(index)")
                }
                HStack(spacing: 8) {
                    Text(details).accessibilityIdentifier("dictation-history-details-\(index)")
                    if record.originalText != nil { originalToggle }
                }
                .font(.system(size: 12))
                .foregroundStyle(SecreteoDesign.tertiaryText)
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background {
            if isNotDelivered {
                RoundedRectangle(cornerRadius: 14)
                    .fill(SecreteoDesign.card)
                    .strokeBorder(SecreteoDesign.notSentBorder, lineWidth: contrast == .increased ? 2 : 1.5)
            }
        }
        .padding(.top, isNotDelivered ? 4 : 0)
    }

    private var originalToggle: some View {
        Button { showsOriginal.toggle() } label: {
            HStack(spacing: 4) {
                Text(verbatim: "·").accessibilityHidden(true)
                Text("Original")
                Image(systemName: showsOriginal ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dictationHistoryFocusRing()
        .accessibilityLabel(L10n.text("Original"))
        .accessibilityValue(showsOriginal ? L10n.text("Expanded") : L10n.text("Collapsed"))
        .accessibilityIdentifier("dictation-history-original-\(index)")
    }

    private var actions: some View {
        HStack(spacing: 4) {
            Button { showsTeach.toggle() } label: {
                Label("Teach Replacement", systemImage: learned ? "checkmark.circle.fill" : "text.badge.plus")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(learned ? SecreteoDesign.accent : SecreteoDesign.secondaryText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .dictationHistoryFocusRing()
            .help(L10n.text("Teach Replacement"))
            .accessibilityLabel(L10n.text("Teach Replacement"))
            .accessibilityValue(learned ? L10n.text("Saved") : "")
            .accessibilityIdentifier("dictation-history-teach-\(index)")
            .popover(isPresented: $showsTeach, arrowEdge: .bottom) {
                DictationHistoryTeachPopover(
                    sourceText: record.originalText ?? record.text,
                    vocabulary: vocabularyTerms(),
                    replacementCount: replacementCount(),
                    canSaveRule: canTeach,
                    onCancel: { showsTeach = false },
                    onSave: { heard, replacement in
                        guard onTeach(heard, replacement) else { return }
                        learned = true
                        showsTeach = false
                    })
            }
            Button { copied = TextInserter.copy(record.text) } label: {
                Label(copied ? L10n.text("Copied") : L10n.text("Copy"), systemImage: "doc.on.doc")
                    .labelStyle(DictationHistoryCopyStyle(showsTitle: isNotDelivered))
            }
            .dictationHistoryFocusRing()
            .help(L10n.text("Copy"))
            .accessibilityLabel(copied ? L10n.text("Copied") : L10n.text("Copy"))
            .accessibilityIdentifier("dictation-history-copy-\(index)")
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash").labelStyle(.iconOnly)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .dictationHistoryFocusRing()
            .help(L10n.text("Delete"))
            .accessibilityIdentifier("dictation-history-delete-\(index)")
        }
        .buttonStyle(.plain)
        .foregroundStyle(SecreteoDesign.secondaryText)
    }

    private var face: SecreteoGlyphFace { DictationHistoryFormat.face(for: record.delivery) }

    private var details: AttributedString {
        var parts: [AttributedString] = []
        if let day {
            parts.append(AttributedString(
                DictationHistoryFormat.date(record.createdAt, now: day.now, calendar: day.calendar)))
        }
        if let app = record.applicationName {
            var name = AttributedString(app)
            name.font = .system(size: 12, weight: .semibold)
            name.foregroundColor = SecreteoDesign.secondaryText
            parts.append(name)
        }
        if record.delivery != .verified {
            var delivery = AttributedString(
                isNotDelivered ? L10n.text("Not delivered") : L10n.text("Sent, not verified"))
            delivery.font = .system(size: 12, weight: .semibold)
            delivery.foregroundColor = isNotDelivered ? SecreteoDesign.notSent : SecreteoDesign.secondaryText
            parts.append(delivery)
        }
        let mode = switch record.mode {
        case .literal: L10n.text("Literal")
        case .clean: L10n.text("Clean")
        case .polish: L10n.text("Polish")
        }
        parts.append(AttributedString(mode))
        parts.append(AttributedString(
            DictationHistoryFormat.words(DictationStatsCalendar.wordCount(record.text))))
        let seconds = Int(record.duration.rounded())
        if seconds > 0 { parts.append(AttributedString("\(seconds) s")) }
        return parts.dropFirst().reduce(parts[0]) { $0 + AttributedString(" · ") + $1 }
    }
}

/// An icon on a quiet row; the board's labelled ink pill on a row that was not delivered.
private struct DictationHistoryCopyStyle: LabelStyle {
    let showsTitle: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        if showsTitle {
            configuration.title
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(SecreteoDesign.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(SecreteoDesign.accentWash, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            contrast == .increased ? SecreteoDesign.selectedBorder : .clear, lineWidth: 1)
                        .allowsHitTesting(false))
                .frame(minHeight: 28)
                .contentShape(Rectangle())
        } else {
            configuration.icon.frame(width: 28, height: 28).contentShape(Rectangle())
        }
    }
}

extension View {
    func dictationHistoryFocusRing() -> some View { settingsFocusRing(radius: 8) }
}

enum DictationHistoryQuickPick {
    private static let outerPunctuation = CharacterSet(charactersIn: ".,;:!?()[]{}\"'“”‘’«»¡¿…")

    /// Distinct words of an entry for the Teach chips; bare dashes and bullets are skipped.
    static func words(in text: String, limit: Int = 24) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in text.split(whereSeparator: \.isWhitespace) {
            let token = raw.trimmingCharacters(in: outerPunctuation)
            guard token.contains(where: { $0.isLetter || $0.isNumber }),
                  seen.insert(token.lowercased()).inserted else { continue }
            result.append(token)
            if result.count >= limit { break }
        }
        return result
    }
}

private struct DictationHistoryTeachPopover: View {
    let sourceText: String
    let vocabulary: [String]
    let replacementCount: Int
    let canSaveRule: @MainActor (String, String) -> Bool
    let onCancel: () -> Void
    let onSave: (String, String) -> Void
    @State private var heard = ""
    @State private var replacement = ""
    @FocusState private var focusedField: Field?

    private enum Field { case heard, replacement }

    private var words: [String] { DictationHistoryQuickPick.words(in: sourceText) }

    private var canSave: Bool {
        canSaveRule(heard, replacement)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Teach Replacement")
                .font(.headline)
            if !words.isEmpty {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 6) {
                        ForEach(Array(words.enumerated()), id: \.offset) { chipIndex, word in
                            Button(word) { appendHeard(word) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityHint(L10n.text("Appends this word to Heard."))
                                .accessibilityIdentifier("dictation-history-teach-word-\(chipIndex)")
                        }
                    }
                }
            }
            TextField("", text: $heard, prompt: Text("Heard"))
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .heard)
                .onSubmit { focusedField = .replacement }
                .accessibilityLabel(L10n.text("Heard"))
                .accessibilityIdentifier("dictation-history-teach-heard")
            TextField("", text: $replacement, prompt: Text("Type Instead"))
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .replacement)
                .onSubmit { saveIfValid() }
                .accessibilityLabel(L10n.text("Type Instead"))
                .accessibilityIdentifier("dictation-history-teach-replacement")
            if !vocabulary.isEmpty {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 6) {
                        ForEach(Array(vocabulary.prefix(24).enumerated()), id: \.offset) { chipIndex, term in
                            Button(term) { replacement = term }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityHint(L10n.text("Sets Type Instead to this vocabulary term."))
                                .accessibilityIdentifier("dictation-history-teach-vocab-\(chipIndex)")
                        }
                    }
                }
            }
            HStack {
                if replacementCount >= DictationDictionaryBackup.maximumReplacements {
                    DictionaryLimitLabel(
                        count: replacementCount, limit: DictationDictionaryBackup.maximumReplacements,
                        identifier: "dictation-history-teach-limit")
                }
                Spacer()
                Button("Save") { saveIfValid() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!canSave)
                    .accessibilityIdentifier("dictation-history-teach-save")
            }
        }
        .padding(14)
        .frame(width: 300)
        .tint(SecreteoDesign.tint)
        .onKeyPress(keys: [.escape], phases: [.down]) { press in
            guard press.modifiers.chord.isEmpty else { return .ignored }
            onCancel()
            return .handled
        }
        .onAppear { focusedField = .heard }
    }

    private func appendHeard(_ word: String) {
        let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        heard = trimmed.isEmpty ? word : trimmed + " " + word
    }

    private func saveIfValid() {
        guard canSave else { return }
        onSave(heard, replacement)
    }
}
