import AppKit
import Observation

/// A recorder's armed state and event monitors. Only one recorder listens at a time: arming one stops the other.
@MainActor
@Observable
final class ShortcutCapture {
    private static weak var armed: ShortcutCapture?

    private(set) var isRecording = false
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var onChange: (Bool) -> Void = { _ in }

    func start(onChange: @escaping (Bool) -> Void, monitors: () -> [Any?]) {
        Self.armed?.stop()
        Self.armed = self
        self.onChange = onChange
        isRecording = true
        onChange(true)
        self.monitors = monitors().compactMap { $0 }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        Self.armed = nil
        onChange(false)
    }
}
