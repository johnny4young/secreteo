import AppKit
import DictationKit
import Observation

/// The last dictated text, kept only in memory so it can be pasted again.
/// It expires after `lifetime` and is dropped when the Mac locks or sleeps.
@MainActor
@Observable
final class DictationLastText {
    static let lifetime: TimeInterval = 15 * 60

    private var text: String?
    /// The clean text a polished or translated dictation started from, under the same lifetime.
    private var alternate: String?
    /// True when that text is the untranslated original rather than the unpolished one.
    private(set) var alternateIsOriginal = false
    /// The same words with and without list formatting, under the same lifetime.
    private(set) var lists: DictationListForms?
    /// True while a field may still hold the start of these words from a typed delivery that stopped.
    private(set) var isPartlyTyped = false
    private var storedAt: Date?
    /// The app the words were dictated into, for the menu's card.
    private var app: String?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let waitForExpiry: @MainActor (Duration) async -> Void
    @ObservationIgnored private var expiry: Task<Void, Never>?

    var hasStoredText: Bool { text != nil }
    /// Runs on every clear, so the words can leave wherever else they are held.
    @ObservationIgnored var onClear: (() -> Void)?
    /// System sleep ends capture; display sleep and ordinary expiry only forget Paste last.
    @ObservationIgnored var onSystemSleep: (() -> Void)?

    init(
        now: @escaping () -> Date = Date.init, observesSystem: Bool = true,
        waitForExpiry: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        workspaceNotifications: NotificationCenter? = nil,
        distributedNotifications: NotificationCenter? = nil
    ) {
        self.now = now
        self.waitForExpiry = waitForExpiry
        guard observesSystem else { return }
        let workspace = workspaceNotifications ?? NSWorkspace.shared.notificationCenter
        let distributed = distributedNotifications ?? DistributedNotificationCenter.default()
        let events: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.willSleepNotification),
            (workspace, NSWorkspace.screensDidSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (distributed, Notification.Name("com.apple.screenIsLocked"))
        ]
        for (center, name) in events {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == NSWorkspace.willSleepNotification { self?.onSystemSleep?() }
                    self?.clear()
                }
            }
            observers.append(token)
        }
    }

    /// Read-only, so a view can ask without mutating state while it renders.
    var current: String? {
        guard let text, let storedAt, now().timeIntervalSince(storedAt) < Self.lifetime else { return nil }
        return text
    }

    var currentAlternate: String? { current == nil ? nil : alternate }

    /// The text with where and when it was dictated, under the same lifetime as `current`.
    var currentEntry: Entry? {
        guard let text = current, let storedAt else { return nil }
        return Entry(text: text, app: app, storedAt: storedAt)
    }

    struct Entry: Equatable {
        let text: String
        let app: String?
        let storedAt: Date
    }

    /// The current text, dropping an expired one so its menu action disappears.
    func takeCurrent() -> String? {
        if current == nil, text != nil { clear() }
        return current
    }

    func takeCurrentAlternate() -> String? {
        if current == nil, text != nil { clear() }
        return currentAlternate
    }

    func remember(
        _ value: String, app: String? = nil, alternate: String? = nil, isOriginal: Bool = false,
        lists: DictationListForms? = nil
    ) {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clear()
            return
        }
        text = value
        self.app = app
        self.alternate = alternate == value ? nil : alternate
        alternateIsOriginal = self.alternate != nil && isOriginal
        self.lists = lists
        isPartlyTyped = false
        storedAt = now()
        expiry?.cancel()
        // Expired text leaves memory on time, whether or not anything asks for it.
        expiry = Task { [weak self, waitForExpiry] in
            await waitForExpiry(.seconds(Self.lifetime))
            guard !Task.isCancelled else { return }
            self?.clear()
        }
    }

    /// The same words sent again keep the alternate stored with them; a replay brings none of its own.
    func renew(_ value: String, app: String? = nil, lists: DictationListForms? = nil) {
        let kept = current == value ? alternate : nil
        let wasPartlyTyped = isPartlyTyped
        remember(value, app: app, alternate: kept, isOriginal: kept != nil && alternateIsOriginal, lists: lists)
        isPartlyTyped = wasPartlyTyped
    }

    /// A refusal that sent nothing leaves what an earlier attempt typed.
    func noteDelivery(_ outcome: DictationDeliveryOutcome) {
        switch outcome {
        case .refused(.typingInterrupted): isPartlyTyped = true
        case .refused: break
        case .verified, .dispatched: isPartlyTyped = false
        }
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        text = nil
        alternate = nil
        alternateIsOriginal = false
        lists = nil
        isPartlyTyped = false
        storedAt = nil
        app = nil
        onClear?()
    }
}
