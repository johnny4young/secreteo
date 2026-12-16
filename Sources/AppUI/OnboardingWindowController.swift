import AppKit
import DictationSession
import SwiftUI

/// Whether first-run setup is behind the user. A disposable launch never writes it.
struct FirstRunOnboardingRecord {
    static let key = "hasCompletedOnboarding"
    let defaults: UserDefaults
    let isDisposable: Bool

    var hasCompleted: Bool { defaults.bool(forKey: Self.key) }

    func markCompleted() {
        guard !isDisposable else { return }
        defaults.set(true, forKey: Self.key)
    }
}

/// Closing the window counts as finishing, because a user who closes it does not want it again.
@MainActor
final class OnboardingWindowController {
    private let dictation: DictationFeature
    private let onClose: @MainActor () -> Void
    private let practiceHolder = UUID()
    private var window: NSWindow?
    private var observers: [any NSObjectProtocol] = []
    private var isKey = false
    private var showsPractice = false

    var isOpen: Bool { window != nil }

    init(dictation: DictationFeature, onClose: @escaping @MainActor () -> Void) {
        self.dictation = dictation
        self.onClose = onClose
    }

    func show() {
        if window == nil {
            let view = OnboardingView(
                dictation: dictation,
                practiceShown: { [weak self] in self?.practiceShown($0) },
                onFinish: { [weak self] in self?.window?.close() })
            let hosting = NSHostingController(rootView: view.tint(SecreteoDesign.tint))
            // The progress sits beside the window's buttons, in the title bar.
            hosting.safeAreaRegions = []
            let created = NSWindow(contentViewController: hosting)
            created.title = String(localized: "Set Up Secreteo")
            created.styleMask = [.titled, .closable, .fullSizeContentView]
            // The title stays for VoiceOver and the Window menu; the paper runs to the top edge.
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.backgroundColor = SecreteoPalette.window.nsColor
            created.isReleasedWhenClosed = false
            created.center()
            observe(created)
            window = created
        }
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
        // An agent app needs both, or the window can open behind the active app.
        NSApp.activate()
        NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    /// The window holds the field only on the practice step, or the shortcut would type into a hidden field.
    private func practiceShown(_ shown: Bool) {
        showsPractice = shown
        if shown {
            dictation.practiceWindowChanged(practiceHolder, isKey: isKey)
        } else {
            dictation.practiceWindowClosed(practiceHolder)
        }
    }

    private func keyChanged(_ key: Bool) {
        isKey = key
        if showsPractice { dictation.practiceWindowChanged(practiceHolder, isKey: key) }
    }

    private func closed() {
        practiceShown(false)
        onClose()
        // Closing does not take the SwiftUI tree down, and its permission check would run until quit.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            window?.contentViewController = nil
            window = nil
        }
    }

    private func observe(_ window: NSWindow) {
        let events: [(Notification.Name, @MainActor (OnboardingWindowController) -> Void)] = [
            (NSWindow.didBecomeKeyNotification, { $0.keyChanged(true) }),
            (NSWindow.didResignKeyNotification, { $0.keyChanged(false) }),
            (NSWindow.willCloseNotification, { $0.closed() })
        ]
        observers = events.map { name, event in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self { event(self) }
                }
            }
        }
    }
}
