import DictationKit
import SwiftUI

/// A day's heading, or the line before the rows found by meaning.
struct DictationHistoryDivider: View {
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Text(title.uppercased(with: AppLanguage.current.locale))
                .font(.secreteo(.caption, .medium, design: .monospaced))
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
    @State private var cachedDiff: DictationTextDiff?
    @State private var teachRequest: TeachRequest?
    @State private var learned = false
    @Environment(\.colorSchemeContrast) private var contrast

    private struct TeachRequest: Identifiable, Equatable {
        let id = UUID()
        let heard: String
        let replacement: String
    }

    private var isNotDelivered: Bool { record.delivery == .notDelivered }

    private var distinctOriginal: String? {
        guard let original = record.originalText,
              DictationTextDiff.hasMeaningfulDifference(original: original, delivered: record.text) else {
            return nil
        }
        return original
    }

    private var activeDiff: DictationTextDiff? {
        guard showsOriginal, let diff = cachedDiff, !diff.isTruncatedFallback else { return nil }
        return diff
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(DictationHistoryFormat.time(record.createdAt))
                .font(.secreteo(.body, .medium, design: .monospaced))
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
                deliveredBlock
                if showsOriginal, let original = distinctOriginal {
                    heardBlock(original: original)
                }
                HStack(spacing: 8) {
                    Text(details).accessibilityIdentifier("dictation-history-details-\(index)")
                    if distinctOriginal != nil { originalToggle }
                }
                .font(.secreteo(.footnote))
                .foregroundStyle(SecreteoDesign.tertiaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
        .onChange(of: record) { _, _ in refreshCachedDiff() }
    }

    @ViewBuilder
    private var deliveredBlock: some View {
        if let diff = activeDiff {
            VStack(alignment: .leading, spacing: 0) {
                Text(DictationHistoryDiffStyle.delivered(diff.deliveredRuns))
                    .font(.secreteo(.lead))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("dictation-history-text-\(index)")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dictation-history-diff-delivered-\(index)")
        } else {
            Text(record.text)
                .font(.secreteo(.lead))
                .lineSpacing(3)
                .textSelection(.enabled)
                .lineLimit(showsOriginal ? nil : 6)
                .accessibilityIdentifier("dictation-history-text-\(index)")
        }
    }

    @ViewBuilder
    private func heardBlock(original: String) -> some View {
        if let diff = activeDiff {
            let teachable = diff.teachCandidates.filter { canTeach($0.heard, $0.delivered) }
            VStack(alignment: .leading, spacing: 8) {
                Text(DictationHistoryDiffStyle.heard(diff.originalRuns))
                    .font(.secreteoSerif(18.5, italic: true))
                    .foregroundStyle(SecreteoDesign.tertiaryText)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("dictation-history-heard-\(index)")
                if !teachable.isEmpty {
                    teachCandidateChips(teachable)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dictation-history-diff-heard-\(index)")
        } else {
            Text(original)
                .font(.secreteoSerif(18.5, italic: true))
                .foregroundStyle(SecreteoDesign.tertiaryText)
                .textSelection(.enabled)
                .accessibilityIdentifier("dictation-history-heard-\(index)")
        }
    }

    private func teachCandidateChips(_ candidates: [DictationTextDiff.TeachCandidate]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(candidates.enumerated()), id: \.element) { chipIndex, candidate in
                    Button {
                        teachRequest = TeachRequest(heard: candidate.heard, replacement: candidate.delivered)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "text.badge.plus")
                                .font(.system(size: 10, weight: .semibold))
                                .accessibilityHidden(true)
                            Text(verbatim: DictationHistoryDiffStyle.chipLabel(for: candidate))
                        }
                    }
                    .buttonStyle(.secreteo(size: .small))
                    .dictationHistoryFocusRing()
                    .help(L10n.text("Teach Replacement"))
                    .accessibilityLabel(L10n.format(
                        "Teach replacement: %@ to %@", candidate.heard, candidate.delivered))
                    .accessibilityIdentifier("dictation-history-diff-teach-\(index)-\(chipIndex)")
                }
            }
        }
    }

    private func refreshCachedDiff() {
        guard showsOriginal, let original = distinctOriginal else {
            cachedDiff = nil
            if distinctOriginal == nil { showsOriginal = false }
            return
        }
        cachedDiff = DictationTextDiff.compute(original: original, delivered: record.text)
    }

    private var originalToggle: some View {
        Button {
            if showsOriginal {
                showsOriginal = false
            } else {
                cachedDiff = distinctOriginal.map {
                    DictationTextDiff.compute(original: $0, delivered: record.text)
                }
                showsOriginal = true
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: "·").accessibilityHidden(true)
                Text("Original")
                Image(systemName: showsOriginal ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.secreteoPress(radius: 5, outset: 4))
        .dictationHistoryFocusRing()
        .accessibilityLabel(L10n.text("Original"))
        .accessibilityValue(showsOriginal ? L10n.text("Expanded") : L10n.text("Collapsed"))
        .accessibilityIdentifier("dictation-history-original-\(index)")
    }

    private var actions: some View {
        HStack(spacing: 4) {
            Button {
                teachRequest = teachRequest == nil ? TeachRequest(heard: "", replacement: "") : nil
            } label: {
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
            .popover(item: $teachRequest, arrowEdge: .bottom) { request in
                DictationHistoryTeachPopover(
                    context: .init(
                        sourceText: record.originalText ?? record.text,
                        vocabulary: vocabularyTerms(),
                        replacementCount: replacementCount(),
                        initialHeard: request.heard,
                        initialReplacement: request.replacement),
                    canSaveRule: canTeach,
                    onCancel: { teachRequest = nil },
                    onSave: { heard, replacement in
                        guard onTeach(heard, replacement) else { return }
                        learned = true
                        teachRequest = nil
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
        .buttonStyle(.secreteoPress(radius: 7))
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
                .font(.secreteo(.body, .semibold))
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
    struct Context {
        let sourceText: String
        let vocabulary: [String]
        let replacementCount: Int
        let initialHeard: String
        let initialReplacement: String
    }

    let sourceText: String
    let vocabulary: [String]
    let replacementCount: Int
    let canSaveRule: @MainActor (String, String) -> Bool
    let onCancel: () -> Void
    let onSave: (String, String) -> Void
    @State private var heard: String
    @State private var replacement: String
    @FocusState private var focusedField: Field?

    private enum Field { case heard, replacement }

    init(
        context: Context,
        canSaveRule: @escaping @MainActor (String, String) -> Bool,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String, String) -> Void
    ) {
        sourceText = context.sourceText
        vocabulary = context.vocabulary
        replacementCount = context.replacementCount
        self.canSaveRule = canSaveRule
        self.onCancel = onCancel
        self.onSave = onSave
        _heard = State(initialValue: context.initialHeard)
        _replacement = State(initialValue: context.initialReplacement)
    }

    private var words: [String] { DictationHistoryQuickPick.words(in: sourceText) }

    private var canSave: Bool {
        canSaveRule(heard, replacement)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Teach Replacement")
                .font(.secreteo(.body, .bold))
            if !words.isEmpty {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 6) {
                        ForEach(Array(words.enumerated()), id: \.offset) { chipIndex, word in
                            Button(word) { appendHeard(word) }
                                .buttonStyle(.secreteo(size: .small))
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
                                .buttonStyle(.secreteo(size: .small))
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
                    .buttonStyle(.secreteo(.primary, size: .small))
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
        .onAppear { focusedField = heard.isEmpty ? .heard : .replacement }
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
