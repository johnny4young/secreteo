import Foundation
import SwiftUI
import Testing

@testable import DictationSession

/// The meter redraws every frame, and a slow window server blocks the main thread on each
/// one, so it must stop the moment Stop is pressed and leave the main thread to delivery.
@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct DictationMeterTests {
    @Test
    func theMeterFollowsTheOpenMicrophoneAndFreezesAtStop() async throws {
        let harness = DictationControllerHarness(text: "no borres estas notas")
        defer { harness.controller.cancel() }
        let tail = ControlledTestSleep()
        harness.waitForStopTail = { try await tail.wait(for: $0) }
        #expect(!DictationWaveform.animates(for: harness.controller))

        harness.controller.toggle(using: harness.dependencies)
        try #require(await TestPolling.until { harness.controller.partialText == harness.text })
        #expect(DictationWaveform.animates(for: harness.controller))
        #expect(DictationCapsuleMotion.settle(microphoneIsOpen: true) != nil)

        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: harness.dependencies)
        #expect(await tail.waitUntilCallCount(1))
        #expect(harness.controller.phase == .listening, "the stop tail is still capturing")
        #expect(!DictationWaveform.animates(for: harness.controller))
        let open = DictationWaveform.animates(for: harness.controller)
        #expect(DictationCapsuleMotion.settle(microphoneIsOpen: open) == nil, "tail captions land unanimated")
        #expect(DictationCapsuleMotion.phaseChange(microphoneIsOpen: open, reduceMotion: false) == nil)
        #expect(DictationLiquidShape.motion(microphoneIsOpen: open, reduceMotion: false) == .frozen)
        _ = await tail.resumeCall(at: 0)
    }
}
