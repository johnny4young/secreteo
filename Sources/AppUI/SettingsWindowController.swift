import AppKit
import DictationSession
import SwiftUI

/// A plain window rather than a SwiftUI `Settings` scene, which an agent app with no
/// main menu cannot open reliably.
@MainActor
public final class SettingsWindowController {
    private let model: AppModel
    private var window: NSWindow?
    private var height: CGFloat?
    /// Where an animated resize ends: until then the window's own frame is somewhere on the way.
    private var target: NSRect?
    private var observers: [any NSObjectProtocol] = []
    private var isKey = false
    private var showsPractice = true

    public init(model: AppModel) {
        self.model = model
    }

    public func show(tab: SettingsTab? = nil) {
        prepared(tab: tab).makeKeyAndOrderFront(nil)
        // The first text field would take focus and scroll the form down to itself.
        window?.makeFirstResponder(nil)
        // An agent app needs both, or the window can open behind the active app.
        NSApp.activate()
        NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    /// The window at the tab's height, measured before anyone sees it.
    func prepared(tab: SettingsTab? = nil) -> NSWindow {
        if let tab { model.selectedSettingsTab = tab }
        let window = window ?? makeWindow()
        if !window.isVisible {
            window.contentView?.layoutSubtreeIfNeeded()
            fitToContent()
        }
        return window
    }

    private func makeWindow() -> NSWindow {
        // After the layout pass that measured it, so the frame never changes inside one.
        let view = SettingsView(
            model: model,
            heightChanged: { [weak self] height in
                self?.height = height
                DispatchQueue.main.async { self?.fitToContent() }
            },
            practiceShown: { [weak self] shown in
                self?.practiceShown(shown)
            })
        let hosting = NSHostingController(rootView: view)
        // The window follows the tab's height itself, so the top edge stays where it is.
        hosting.sizingOptions = []
        let created = NSWindow(contentViewController: hosting)
        created.title = String(localized: "Settings")
        created.styleMask = [.titled, .closable, .fullSizeContentView]
        created.titleVisibility = .hidden
        created.titlebarAppearsTransparent = true
        created.backgroundColor = SecreteoPalette.window.nsColor
        created.setContentSize(NSSize(width: SettingsMetrics.width, height: 560))
        created.isReleasedWhenClosed = false
        created.center()
        observe(created)
        window = created
        return created
    }

    /// The latest height, since showing the window may have used it ahead of the queue.
    private func fitToContent() {
        if let height { fit(height: height) }
    }

    func fit(height: CGFloat) {
        guard let window else { return }
        let current = target ?? window.frame
        let frame = Self.fitted(current, height: height, in: window.screen?.visibleFrame)
        guard frame != current else { return }
        guard window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            target = nil
            window.setFrame(frame, display: true)
            return
        }
        target = frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = SecreteoMotion.standard.duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if self?.target == frame { self?.target = nil }
            }
        }
    }

    /// The top edge stays put while the window fits on the screen. Otherwise it moves up, and a tab
    /// taller than the screen gets the screen's height, so it scrolls instead of hiding rows.
    nonisolated static func fitted(_ frame: NSRect, height: CGFloat, in visible: NSRect?) -> NSRect {
        let target = min(height, visible?.height ?? height)
        var fitted = NSRect(x: frame.minX, y: frame.maxY - target, width: SettingsMetrics.width, height: target)
        guard let visible else { return fitted }
        fitted.origin.y = min(max(fitted.minY, visible.minY), visible.maxY - target)
        return fitted
    }

    private func practiceShown(_ shown: Bool) {
        showsPractice = shown
        model.dictation?.settingsPracticeChanged(isKey: isKey, showsPractice: shown)
    }

    private func observe(_ window: NSWindow) {
        let events: [(Notification.Name, @MainActor (SettingsWindowController) -> Void)] = [
            (NSWindow.didBecomeKeyNotification, { controller in
                controller.isKey = true
                controller.model.refreshLaunchAtLogin()
                controller.model.dictation?.settingsWindowChanged(isKey: true, showsPractice: controller.showsPractice)
            }),
            (NSWindow.didResignKeyNotification, { controller in
                controller.isKey = false
                controller.model.dictation?.settingsWindowChanged(isKey: false, showsPractice: controller.showsPractice)
            }),
            // Posted for a drag, which makes the window's own place the one to resize from.
            (NSWindow.willMoveNotification, { $0.target = nil }),
            (NSWindow.willCloseNotification, { controller in
                controller.isKey = false
                controller.model.dictation?.settingsWindowClosed()
            })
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
