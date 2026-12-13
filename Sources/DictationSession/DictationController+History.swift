import Foundation
import Observation
import DictationKit
import SpeechCore

/// Saves one dictation, admitted with the consent generation read when it started.
typealias DictationHistoryWriter = @MainActor (DictationRecord) async -> Bool

/// The history entry of one session. It exists only when history was on at start.
@MainActor
@Observable
final class DictationHistorySession {
    enum State: Equatable {
        case pending
        case saving
        case saved
        case failed
        /// Never saved: a secure field, an empty or cancelled delivery.
        case skipped
    }

    let sessionID: UUID
    private(set) var state = State.pending
    @ObservationIgnored private let write: DictationHistoryWriter
    @ObservationIgnored private let pendingWrites: DictationPendingWrites?
    @ObservationIgnored private var draft: DictationRecord?
    @ObservationIgnored var onSaveFailed: (@MainActor () -> Void)?

    init(sessionID: UUID, write: @escaping DictationHistoryWriter, pendingWrites: DictationPendingWrites? = nil) {
        self.sessionID = sessionID
        self.write = write
        self.pendingWrites = pendingWrites
    }

    func prepare(_ draft: DictationRecord) {
        self.draft = draft
    }

    var hasDraft: Bool { draft != nil }

    func forgetDraft() {
        draft = nil
    }

    func revise(text: String, originalText: String, mode: DictationTextMode) {
        draft = draft?.with(text: text, originalText: originalText, mode: mode)
    }

    /// A retry of the same dictation updates its delivery instead of adding a row.
    func record(_ result: DictationDeliveryOutcome) {
        guard let draft, let delivery = Self.delivery(for: result) else {
            if state == .pending { state = .skipped }
            return
        }
        state = .saving
        let write = write
        let finished = pendingWrites?.begin()
        Task { @MainActor [weak self] in
            defer { finished?() }
            let saved = await write(draft.with(delivery: delivery))
            self?.state = saved ? .saved : .failed
            if !saved { self?.onSaveFailed?() }
        }
    }

    static func delivery(for result: DictationDeliveryOutcome) -> DictationRecordDelivery? {
        switch result {
        case .verified: .verified
        case .dispatched: .dispatched
        case .refused(.secureField), .refused(.emptyText), .refused(.cancelled): nil
        case .refused: .notDelivered
        }
    }
}

/// A delivered dictation whose history save failed after the panel had closed.
@MainActor
@Observable
final class DictationHistoryFailure {
    private(set) var isShown = false
    @ObservationIgnored private var hold: Task<Void, Never>?

    func show(for duration: Duration, wait: (@MainActor (Duration) async throws -> Void)?) {
        isShown = true
        hold?.cancel()
        let wait = wait ?? { try await Task.sleep(for: $0) }
        hold = Task { [weak self] in
            try? await wait(duration)
            guard !Task.isCancelled else { return }
            self?.isShown = false
        }
    }

    func clear() {
        hold?.cancel()
        hold = nil
        isShown = false
    }
}

extension DictationController {
    var historyFailureShown: Bool { historyFailure.isShown }

    /// Also prepares the statistics, which count a session without its text.
    func prepareHistory(
        original: String, text: String, dependencies: DictationSessionDependencies, spoken: DateInterval
    ) {
        if let sessionID = activeSessionID {
            prepareStats(text: text, sessionID: sessionID, dependencies: dependencies, spoken: spoken)
        }
        guard let history else { return }
        history.prepare(DictationRecord(
            id: DictationRecordID(rawValue: history.sessionID),
            createdAt: spoken.start,
            duration: spoken.duration,
            text: text,
            originalText: original,
            mode: textMode,
            language: sessionLanguage,
            engine: (sessionEngine ?? LiveSpeechPurpose.dictation.selectedEngine(in: dependencies.defaults)).rawValue,
            applicationName: destination?.name,
            applicationBundleID: destination?.bundleIdentifier,
            delivery: .notDelivered))
    }

    /// What Polish settled on: the delivered text and the mode that produced it.
    func reviseHistory(text: String, original: String, mode: DictationTextMode) {
        if let sessionID = activeSessionID, statsDraft?.sessionID == sessionID {
            statsDraft?.words = DictationStatsCalendar.wordCount(text)
        }
        history?.revise(text: text, originalText: original, mode: mode)
    }

    func recordHistory(_ result: DictationDeliveryOutcome, id: UUID) {
        recordStats(result, id: id)
        guard let history, history.sessionID == id else { return }
        if result == .verified || result == .dispatched {
            // Words that went out leave no panel, so a failed save shows on the menu bar for a moment.
            let wait = dependencies?.waitForFeedbackDismissal
            history.onSaveFailed = { [weak self] in
                self?.historyFailure.show(for: Self.noticeFeedbackDuration, wait: wait)
            }
        }
        history.record(result)
    }

    /// What Secreteo kept of the delivery the panel shows.
    var deliveryPrivacyLine: String {
        guard let history, history.sessionID == deliveryID else { return L10n.text("Nothing was saved in Secreteo.") }
        return switch history.state {
        case .pending, .skipped: L10n.text("Nothing was saved in Secreteo.")
        case .saving: L10n.text("Saving to your dictation history…")
        case .saved: L10n.text("Saved to your dictation history.")
        case .failed: L10n.text("Not saved to your dictation history.")
        }
    }

    /// Whether the shown delivery's words outlive this run of the app.
    var historyKeptDelivery: Bool {
        guard let history, history.sessionID == deliveryID else { return false }
        return history.state == .saved
    }

    /// The one privacy outcome worth drawing on the result pill.
    var historySaveFailed: Bool {
        guard let history, history.sessionID == deliveryID else { return false }
        return history.state == .failed
    }
}
