import DictationKit
import SwiftUI

/// The private dictation history, newest first. Nothing is listed until the
/// user turns history on; rows can be copied or deleted one by one or all.
public struct DictationHistoryView: View {
    private let model: DictationHistoryModel
    private let stats: DictationStatsModel
    private let vocabularyTerms: @MainActor () -> [String]
    private let replacementCount: @MainActor () -> Int
    private let canTeachReplacement: @MainActor (String, String) -> Bool
    private let onTeachReplacement: @MainActor (String, String) -> Bool
    @State private var confirmingDeleteAll = false
    @State private var query = ""
    @State private var days = DictationHistoryDays()
    @FocusState private var searchIsFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(dictation: DictationFeature) {
        self.init(
            history: dictation.history,
            stats: dictation.stats,
            vocabularyTerms: { dictation.customVocabularyTerms },
            replacementCount: { dictation.replacementRuleCount },
            canTeachReplacement: { dictation.canLearnReplacement(heard: $0, as: $1) },
            onTeachReplacement: { dictation.learnReplacement(heard: $0, as: $1) })
    }

    init(
        history: DictationHistoryModel,
        stats: DictationStatsModel,
        vocabularyTerms: @escaping @MainActor () -> [String] = { [] },
        replacementCount: @escaping @MainActor () -> Int = { 0 },
        canTeachReplacement: @escaping @MainActor (String, String) -> Bool = {
            DictationTextRules.learning($0, as: $1, into: []) != nil
        },
        onTeachReplacement: @escaping @MainActor (String, String) -> Bool = { _, _ in false }
    ) {
        model = history
        self.stats = stats
        self.vocabularyTerms = vocabularyTerms
        self.replacementCount = replacementCount
        self.canTeachReplacement = canTeachReplacement
        self.onTeachReplacement = onTeachReplacement
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if stats.isEnabled { DictationStatsPanel(model: stats).padding(.top, 10) }
                if showsFilters { filters }
                if let failure = model.failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(SecreteoDesign.notSent)
                        .padding(.top, 12)
                        .accessibilityIdentifier("dictation-history-error")
                }
                content.padding(.top, 10)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: 1_100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(SecreteoDesign.text)
        .background(SecreteoDesign.windowBackground)
        .frame(minWidth: 620, minHeight: 420)
        .accessibilityIdentifier("dictation-history")
        .task {
            await model.load()
            await stats.load()
        }
        // A search set from outside, such as a Shortcut, fills the field.
        .onChange(of: model.filter.query, initial: true) { _, words in
            if query != words { query = words }
        }
        .task(id: query) {
            // Typing settles before the query runs; each keystroke cancels the last wait.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            var filter = model.filter
            // A row opened from a Shortcut pins the list to it; a different search lets go.
            if filter.query != query { filter.recordID = nil }
            filter.query = query
            await model.apply(filter)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            refreshForCalendarChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            refreshForCalendarChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in
            refreshForCalendarChange()
        }
        .confirmationDialog(
            Text("Delete every saved dictation?"), isPresented: $confirmingDeleteAll, titleVisibility: .visible
        ) {
            Button("Delete All", role: .destructive) {
                query = ""
                Task { await model.deleteAll() }
            }
                .accessibilityIdentifier("dictation-history-delete-all-confirm")
        }
        .secreteoLocalized()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsFilters {
                search.frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text("Dictations")
                    .font(.secreteoSerif(46))
                    .accessibilityIdentifier("dictation-history-title")
                if model.isLoaded || model.failure == nil {
                    Text(model.policy.isEnabled
                         ? L10n.format("Kept on this Mac for %d days", model.policy.retentionDays)
                         : L10n.text("History is off. New dictations are not saved."))
                        .font(.secreteo(.body))
                        .foregroundStyle(SecreteoDesign.tertiaryText)
                        .accessibilityIdentifier("dictation-history-status")
                }
                Spacer(minLength: 0)
                if stats.isEnabled { DictationStatsRangePicker(model: stats) }
            }
            .padding(.horizontal, 6)
        }
    }

    private var search: some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .accessibilityHidden(true)
            TextField("Search Dictations", text: $query)
                .textFieldStyle(.plain)
                .foregroundStyle(SecreteoDesign.text)
                .focused($searchIsFocused)
                .onKeyPress(keys: [.escape], phases: [.down]) { press in
                    guard press.modifiers.chord.isEmpty, !query.isEmpty else { return .ignored }
                    query = ""
                    return .handled
                }
                .accessibilityLabel(L10n.text("Search Dictations"))
                .accessibilityIdentifier("dictation-history-search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.secreteoPress(radius: 5))
                .settingsFocusRing(radius: 5)
                .accessibilityLabel(L10n.text("Clear Search"))
                .accessibilityIdentifier("dictation-history-search-clear")
                .help(L10n.text("Clear Search"))
            }
        }
        .font(.secreteo(.callout))
        .padding(.horizontal, 10)
        .frame(width: 230, height: 30)
        .background(SecreteoDesign.field, in: shape)
        .overlay(
            shape.strokeBorder(SecreteoDesign.controlBorder, lineWidth: SecreteoDesign.borderWidth(contrast))
                .allowsHitTesting(false))
        .overlay {
            if searchIsFocused {
                SettingsFocusOutline(radius: 9)
            }
        }
    }

    @ViewBuilder private var content: some View {
        if !model.isLoaded {
            if model.failure == nil {
                ProgressView().controlSize(.small).padding(.horizontal, 6)
            }
        } else if model.records.isEmpty, !model.filter.isUnfiltered {
            DictationHistoryEmptyState(face: .noSpeech) {
                Text("No dictations match.")
                    .accessibilityIdentifier("dictation-history-no-results")
            }
        } else if model.records.isEmpty, !model.policy.isEnabled {
            DictationHistoryEmptyState(face: .notSaved) {
                Button("Turn On History") { Task { await model.update(isEnabled: true) } }
                    .buttonStyle(.secreteo(.primary))
                    .accessibilityIdentifier("dictation-history-enable")
            }
        } else if model.records.isEmpty {
            DictationHistoryEmptyState(face: .ready) {
                Text("Your dictations will appear here.")
                    .accessibilityIdentifier("dictation-history-empty")
            }
        } else {
            log
        }
    }

    private var log: some View {
        let log = days.log(records: model.records, meaningCount: model.meaningCount)
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(log.sections.enumerated()), id: \.element.id) { index, section in
                DictationHistoryDivider(
                    title: DictationHistoryFormat.title(of: section, now: days.now, calendar: days.calendar))
                    .accessibilityIdentifier("dictation-history-day-\(index)")
                ForEach(section.entries) { row($0, datesRow: false) }
            }
            if !log.meaning.isEmpty {
                DictationHistoryDivider(title: L10n.text("Close in meaning"))
                    .accessibilityIdentifier("dictation-history-meaning-divider")
                ForEach(log.meaning) { row($0, datesRow: true) }
            }
            if model.hasMore {
                Button("Show Older Dictations") { Task { await model.loadMore() } }
                    .buttonStyle(.secreteo(size: .small))
                    .padding(.horizontal, 6)
                    .padding(.top, 10)
                    .accessibilityIdentifier("dictation-history-more")
            }
        }
        // A deleted or filtered-out row fades while the rows under it close the gap.
        .animation(
            SecreteoMotion.standard.animation(reduceMotion: reduceMotion), value: model.records.map(\.id))
    }

    private func row(_ entry: DictationDayLog.Entry, datesRow: Bool) -> some View {
        DictationHistoryRow(
            record: entry.record, index: entry.index, day: datesRow ? days : nil,
            vocabularyTerms: vocabularyTerms,
            replacementCount: replacementCount,
            canTeach: canTeachReplacement,
            onTeach: onTeachReplacement,
            onDelete: { Task { await model.delete(entry.record.id) } })
            .transition(.opacity)
    }

    private func refreshForCalendarChange() {
        days.refresh()
        Task { await stats.load() }
    }

    private var showsFilters: Bool {
        !model.records.isEmpty || !model.applications.isEmpty || !model.filter.isUnfiltered
    }

    private var filters: some View {
        HStack(spacing: 10) {
            SettingsMenu(
                identifier: "dictation-history-app-filter", label: Text("App"),
                selection: filterBinding(\.applicationName),
                options: [.init(value: String?.none, title: L10n.text("All Apps"))]
                    + model.applications.map { .init(value: Optional($0), title: $0) })
            Toggle("Only Not Delivered", isOn: filterBinding(\.onlyNotDelivered))
                .toggleStyle(SettingsChipToggleStyle())
                .accessibilityIdentifier("dictation-history-undelivered-filter")
            Spacer(minLength: 0)
            if !model.records.isEmpty {
                Button("Delete All", role: .destructive) { confirmingDeleteAll = true }
                    .buttonStyle(.secreteoPress(radius: 5, outset: 4))
                    .font(.secreteo(.body, .medium))
                    .foregroundStyle(SecreteoDesign.notSent)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                    .dictationHistoryFocusRing()
                    .accessibilityIdentifier("dictation-history-delete-all")
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 16)
    }

    private func filterBinding<Value>(_ keyPath: WritableKeyPath<DictationRecordFilter, Value>) -> Binding<Value> {
        Binding(
            get: { model.filter[keyPath: keyPath] },
            set: { value in
                var filter = model.filter
                filter[keyPath: keyPath] = value
                filter.recordID = nil
                Task { await model.apply(filter) }
            })
    }
}

/// What the page shows in place of the log: the glyph's face for the reason, over the line or the action.
private struct DictationHistoryEmptyState<Content: View>: View {
    let face: SecreteoGlyphFace
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 18) {
            // Untinted: history that is off is a choice, not a failure.
            SecreteoGlyph(face, ink: SecreteoDesign.tertiaryText, tinted: false)
                .frame(width: 48, height: 44)
                .accessibilityHidden(true)
            content
                .font(.secreteoSerif(24))
                .foregroundStyle(SecreteoDesign.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }
}
