import AppKit
import DictationSession
import Testing
@testable import AppUI

@MainActor
@Suite(.serialized)
struct SettingsWindowFitTests {
    private let model = AppModel(launchController: InMemoryLaunchAtLogin(failure: CocoaError(.featureUnsupported)))

    /// Shows the prepared window unseen and counts what it does to its frame afterwards.
    private func resizesAfterShowing(_ window: NSWindow) async throws -> Int {
        let resizes = Counter()
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: nil
        ) { _ in MainActor.assumeIsolated { resizes.count += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(0.5))
        window.orderOut(nil)
        return resizes.count
    }

    @MainActor private final class Counter { var count = 0 }

    @Test func theWindowHasItsHeightBeforeItIsShown() async throws {
        let controller = SettingsWindowController(model: model)
        let window = controller.prepared()
        let opened = window.frame.height
        #expect(try await resizesAfterShowing(window) == 0)

        model.setLaunchAtLogin(true)
        #expect(controller.prepared().frame.height > opened, "The failure row is measured while the window is closed")
        #expect(try await resizesAfterShowing(window) == 0)
    }

    @Test func aHeightThatComesBackDuringTheResizeWins() async throws {
        let controller = SettingsWindowController(model: model)
        let window = controller.prepared()
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        let settled = window.frame

        controller.fit(height: settled.height + 80)
        controller.fit(height: settled.height)
        try await Task.sleep(for: .seconds(0.6))
        #expect(window.frame == settled)
    }
}
