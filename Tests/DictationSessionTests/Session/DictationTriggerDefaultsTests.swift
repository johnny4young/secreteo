import Carbon.HIToolbox
import Foundation
import Testing

@testable import DictationSession

/// The scratch suite opposes `.standard`, where the test process leaves these keys unset.
@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct DictationTriggerDefaultsTests {
    @Test
    func syncHotkeyReadsTheInjectedDefaults() async throws {
        let suite = ScratchDefaults("trigger-hotkey")
        defer { suite.remove() }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)
        suite.defaults.set(true, forKey: DictationController.defaultsKey)
        suite.defaults.set(Int(kVK_ANSI_J), forKey: HotkeySetting.keyCodeKey)
        suite.defaults.set(Int(cmdKey | optionKey), forKey: HotkeySetting.modifiersKey)
        suite.defaults.set("⌥⌘J", forKey: HotkeySetting.labelKey)
        let harness = DictationControllerHarness(text: "So we ship it tomorrow.")
        defer { harness.controller.cancel() }
        harness.controller.toggle(using: harness.dependencies)
        try #require(await TestPolling.until { harness.controller.partialText == harness.text })

        harness.controller.syncHotkey(services: feature)

        #expect(harness.controller.isActive)
        #expect(harness.controller.shortcut.setting.keyCode == UInt32(kVK_ANSI_J))

        suite.defaults.set(false, forKey: DictationController.defaultsKey)
        harness.controller.syncHotkey(services: feature)

        #expect(harness.controller.phase == .idle)
    }

    @Test
    func theMouseButtonComesFromTheInjectedDefaults() throws {
        let suite = ScratchDefaults("trigger-mouse")
        defer { suite.remove() }
        suite.defaults.set(true, forKey: DictationController.defaultsKey)
        MouseButtonSetting.save(3, to: suite.defaults)
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)
        // Only a started owner may arm a trigger.
        feature.start()

        #expect(DictationController.armableMouseButton(services: feature) == 3)

        suite.defaults.set(false, forKey: DictationController.defaultsKey)

        #expect(DictationController.armableMouseButton(services: feature) == nil)
    }
}
