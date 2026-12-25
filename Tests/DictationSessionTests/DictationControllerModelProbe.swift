import DictationKit
import Foundation
import LiveSpeech

@testable import DictationSession

@MainActor
enum DictationControllerModelProbe {
    struct Result {
        // Not Encodable: only the controller lane's local receipt keeps the proposed output.
        let proposedText: String
        let measurement: DictationSessionMeasurement
        let footprint: DictationFootprintObservation.Receipt
        let frames: Int
        let inputCompleted: Bool
    }

    static func run(
        samples: [Float], acquireRuntime: @escaping () async throws -> LiveTranscriptionRuntime,
        pace: @escaping DictationModelProbe.Pace = { try await ContinuousClock().sleep(until: $0) },
        usage: @escaping DictationFootprintObservation.Usage = ResourceProbeUsage.current
    ) async throws -> Result {
        try DictationPCMFeeder.validate(samples)
        try Task.checkCancellation()
        let footprint = try DictationFootprintObservation(usage: usage)
        let microphone = DictationControllerPCMSource(samples: samples, pace: pace)
        let controller = DictationController(presentsPanel: false)
        let (measurements, measured) = AsyncStream.makeStream(
            of: DictationSessionMeasurement.self, bufferingPolicy: .bufferingOldest(1))
        let (releases, released) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingOldest(1))
        var runtimeAcquired = false
        var proposedText = ""
        var inputCompleted = false
        let suite = ScratchDefaults("dictation-controller-probe")
        // The domain is process-wide, so a key left here is read by whichever suite runs next.
        let originalArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer {
            UserDefaults.standard.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain)
            suite.remove()
        }
        let defaults = suite.defaults
        defaults.setVolatileDomain([
            DictationController.fillerFilterKey: false,
            DictationController.languageKey: "auto",
            DictationController.replacementsKey: "[]", "customVocabulary": ""
        ], forName: UserDefaults.argumentDomain)
        let dependencies = DictationSessionDependencies(
            authorizeMicrophone: { true },
            makeMicrophone: { .init(source: microphone, warmUp: {}) },
            acquireRuntime: {
                let runtime = try await acquireRuntime()
                runtimeAcquired = true
                return LiveTranscriptionRuntime(engine: runtime.engine) {
                    runtime.finish()
                    released.yield(true)
                    released.finish()
                }
            },
            canInsert: { true },
            captureDestination: {
                CapturedDictationDestination(name: nil, canRetry: true) { text in
                    proposedText = text
                    // No native permission/focus inspection, clipboard or key event.
                    return .refused(.focusUnavailable)
                }
            },
            copyText: { _ in false },
            defaults: defaults,
            // The lane measures the real Stop, tail included.
            waitForStopTail: { try await Task.sleep(for: $0) },
            admission: DictationAdmission.open,
            beginCapture: { {} },
            measurementSink: { measured.yield($0); measured.finish() })
        controller.toggle(using: dependencies)
        let stopDriver = Task {
            for await complete in microphone.completion {
                inputCompleted = complete
                guard complete else { break }
                // EOF can precede the controller's asynchronous first-buffer admission.
                while controller.phase == .preparing, controller.captureStartedAt == nil, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(1))
                }
                // Silent input keeps the session preparing; the stop gesture still finishes it.
                guard !Task.isCancelled, controller.phase == .preparing || controller.phase == .listening else { break }
                controller.finishAndInsert()
            }
        }
        var iterator = measurements.makeAsyncIterator()
        let receipt = await iterator.next()
        stopDriver.cancel()
        controller.cancel()
        await microphone.stop()
        await stopDriver.value
        if runtimeAcquired {
            var releases = releases.makeAsyncIterator()
            _ = await releases.next()
        }
        let resource = try await footprint.finish()
        try Task.checkCancellation()
        guard let receipt else { throw DictationModelProbe.Failure.invalidInput }
        return Result(
            proposedText: proposedText, measurement: receipt, footprint: resource,
            frames: microphone.frames, inputCompleted: inputCompleted)
    }
}
