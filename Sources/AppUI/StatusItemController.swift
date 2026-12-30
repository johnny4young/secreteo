import AppKit
import DictationSession
import SwiftUI

/// An `NSStatusItem` rather than `MenuBarExtra`, whose scene can stay registered on
/// macOS 26 without painting. There is no autosave name, because saved customization
/// is what can keep a hidden item registered.
@MainActor
public final class StatusItemController: NSObject, NSPopoverDelegate {
    private let model: AppModel
    private var statusItem: NSStatusItem?
    private var visibility: NSKeyValueObservation?
    private let popover = NSPopover()
    private let focusReturn = MenuFocusReturn()
    private var images: [SecreteoGlyphFace: NSImage] = [:]

    public init(model: AppModel) {
        self.model = model
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        let content = MenuContentView(model: model) { [weak self] action in
            self?.popover.performClose(nil)
            self?.focusReturn.run(action)
        }
        let host = NSHostingController(rootView: content)
        // The dashboard grows and shrinks with the last dictation and today's count.
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
    }

    /// Runs when either half of `hasVisibleAffordance` may have changed.
    public var onAffordanceChange: (() -> Void)?

    /// False once macOS or the user removes the icon.
    public var hasVisibleAffordance: Bool {
        guard let statusItem, statusItem.isVisible else { return false }
        return statusItem.button?.window != nil
    }

    public func attach() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // Dragging the icon out of the menu bar quits the app.
        item.behavior = .terminationOnRemoval
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.isVisible = true
        visibility = item.observe(\.isVisible) { [weak self] _, _ in
            Task { @MainActor in self?.onAffordanceChange?() }
        }
        item.button?.addSubview(WindowSentinel { [weak self] in self?.onAffordanceChange?() })
        statusItem = item
        showFace()
    }

    /// Draws the capsule's face for the current phase and redraws whenever it changes.
    private func showFace() {
        let (face, label) = withObservationTracking {
            // No feature means nothing on this Mac can dictate through Secreteo right now.
            let face = model.dictation?.statusFace ?? .notOwner
            let label = model.dictation?.statusAccessibilityName ?? SecreteoGlyphFace.notOwner.accessibilityName
            return (face, label)
        } onChange: { [weak self] in
            Task { @MainActor in self?.showFace() }
        }
        guard let button = statusItem?.button else { return }
        button.image = image(for: face)
        button.setAccessibilityLabel("Secreteo, \(label)")
    }

    private func image(for face: SecreteoGlyphFace) -> NSImage {
        if let image = images[face] { return image }
        let image = face.templateImage()
        images[face] = image
        return image
    }

    public func closeMenu() {
        popover.performClose(nil)
    }

    public func popoverDidClose(_ notification: Notification) {
        model.resetMenuHover()
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            focusReturn.remember()
            model.dictation?.menuWillOpen()
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}

/// AppKit posts nothing when the status button leaves its window, but every subview hears it.
final class WindowSentinel: NSView {
    private let onMove: () -> Void

    init(onMove: @escaping () -> Void) {
        self.onMove = onMove
        super.init(frame: .zero)
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMove()
    }
}
