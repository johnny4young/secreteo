import Darwin
import Foundation
import notify

/// Re-derives the state on every hint, and on its own timer where a hint might not come.
public actor OwnershipObserver {
    public struct Snapshot: Equatable, Sendable {
        public let state: ParticipantState
        /// The live intent, for a holder to act on.
        public let intent: OwnershipIntent?
        /// Can change while the state stays `available`.
        public let owner: String?
    }

    private static let holderInterval: TimeInterval = 1

    private let ownership: DictationOwnership
    private let onChange: @Sendable (Snapshot) -> Void
    private let sleep: @Sendable (Duration) async throws -> Void
    private var isRunning = false
    private var isHoldingLease = false
    private var last: Snapshot?
    private var timer: Task<Void, Never>?
    private var token: Int32?

    // The continuous clock counts sleep, so a timer that came due asleep fires on wake.
    public init(ownership: DictationOwnership, onChange: @escaping @Sendable (Snapshot) -> Void) {
        self.init(ownership: ownership, sleep: { try await Task.sleep(for: $0, clock: .continuous) },
                  onChange: onChange)
    }

    /// Tests release the timer themselves, so a loaded host cannot stretch what they measure.
    init(
        ownership: DictationOwnership,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        onChange: @escaping @Sendable (Snapshot) -> Void
    ) {
        self.ownership = ownership
        self.sleep = sleep
        self.onChange = onChange
    }

    deinit {
        if let token { notify_cancel(token) }
        timer?.cancel()
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        var registered: Int32 = 0
        let name = ownership.changeNotificationName
        let status = notify_register_dispatch(name, &registered, .global()) { [weak self] _ in
            guard let self else { return }
            Task { await self.reevaluate() }
        }
        if status == NOTIFY_STATUS_OK { token = registered }
        reevaluate()
    }

    public func stop() {
        isRunning = false
        if let token { notify_cancel(token) }
        token = nil
        timer?.cancel()
        timer = nil
    }

    /// A holder re-reads every second, so a missed notification cannot hide an intent.
    public func setHoldingLease(_ holding: Bool) {
        isHoldingLease = holding
        reevaluate()
    }

    /// Also call this on activation, wake, and any change of the preference or readiness.
    public func reevaluate() {
        guard isRunning else { return }
        let evaluated = ownership.evaluate()
        let intent = evaluated.file?.intent.flatMap { $0.isLive(at: evaluated.time) ? $0 : nil }
        let snapshot = Snapshot(state: evaluated.state, intent: intent, owner: evaluated.file?.owner)
        if snapshot != last {
            last = snapshot
            onChange(snapshot)
        }
        schedule(after: nextCheck(intent: intent, now: evaluated.time))
    }

    private func nextCheck(intent: OwnershipIntent?, now: Date) -> TimeInterval? {
        let untilExpiry = intent.map { $0.expiresAt.timeIntervalSince(now) }
        let holder = isHoldingLease ? Self.holderInterval : nil
        return [untilExpiry, holder].compactMap { $0 }.min()
    }

    private func schedule(after interval: TimeInterval?) {
        timer?.cancel()
        timer = nil
        guard let interval else { return }
        let sleep = sleep
        timer = Task { [weak self] in
            do {
                try await sleep(.seconds(max(interval, 0.01)))
            } catch {
                return
            }
            await self?.reevaluate()
        }
    }
}
