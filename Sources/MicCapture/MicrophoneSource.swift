import AudioToolbox
import AVFAudio
import Foundation
import SpeechCore
import os

enum AudioInputFormatPolicy {
    static func isUsable(sampleRate: Double, channelCount: AVAudioChannelCount) -> Bool {
        CapturePCMGeometry.isUsable(sampleRate: sampleRate) && channelCount > 0
    }

    static func isUsable(_ format: AVAudioFormat) -> Bool {
        isUsable(sampleRate: format.sampleRate, channelCount: format.channelCount)
    }
}

/// Input taps observe the hardware route instead of attempting to configure it.
///
/// A route can change between reading `outputFormat` and installing a tap.
/// Passing that earlier format back to AVFAudio can therefore raise an
/// Objective-C format-mismatch exception. A nil requested format leaves the
/// bus untouched; each delivered buffer is then resampled from its actual rate.
enum AudioInputTapPolicy {
    static var requestedFormat: AVAudioFormat? {
        nil
    }

    static func sourceSampleRate(for bufferFormat: AVAudioFormat) -> Double? {
        guard AudioInputFormatPolicy.isUsable(bufferFormat) else {
            return nil
        }
        return bufferFormat.sampleRate
    }
}

/// The microphone at the device's native format, downmixed to mono and never voice-processed. A device
/// change stops the engine silently, so the tap is reinstalled and the gap padded to keep the timeline.
///
/// `@unchecked Sendable`: the engine and continuation are mutated only from
/// `start()`/`stop()` and the serial `restartQueue`; the tap block runs
/// serialized on the render thread and closes over its own continuation.
public final class MicrophoneSource: CaptureReportingSource, @unchecked Sendable {
    struct RestartPolicy: Sendable {
        let settleDelay: TimeInterval
        let retryDelay: TimeInterval
        let maximumRetries: Int
        let maximumRecoveryWindow: Duration

        static let production = Self(
            settleDelay: AudioRouteTransitionTiming.settleDelay,
            retryDelay: AudioRouteTransitionTiming.retryDelay,
            maximumRetries: AudioRouteTransitionTiming.maximumRetries,
            maximumRecoveryWindow: AudioRouteTransitionTiming.maximumRecoveryWindow)
    }

    public let channel: AudioChannel = .microphone

    private var engine = AVAudioEngine()
    private let clock = HostClock()
    private let deviceIdentifier: String?
    private let restartPolicy: RestartPolicy
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    private let customRebuildEngine: (@Sendable () -> Bool)?
    #if DEBUG
    private let deviceControl: DeviceControl?
    #endif
    private let restartQueue = DispatchQueue(label: "com.johnny4young.secreteo.mic-restart")
    private let delivery = CaptureDeliveryBuffer(channel: .microphone)
    private var continuation: CaptureDeliveryBuffer?
    private struct ActiveRecovery {
        let startedAt: ContinuousClock.Instant
        let acceptedFramesAtStart: Int64
        var attempts: Int
        var recoveredWithoutAudio: Bool
    }

    private let failureHandler = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    private var activeRecovery: ActiveRecovery?

    public var captureReport: CaptureChannelReport {
        delivery.report()
    }

    public func setCaptureFailureHandler(_ handler: @escaping @Sendable () -> Void) {
        failureHandler.withLock { $0 = handler }
    }

    private func observeDeliveryFailure() {
        delivery.setFailureHandler { [weak self] in
            guard let self else { return }
            self.failureHandler.withLock { $0 }?()
            // Never mutate the hardware graph from its realtime callback.
            self.restartQueue.async { [weak self] in self?.teardown() }
        }
    }
    private var observer: (any NSObjectProtocol)?
    private var tapInstalled = false
    private var pinnedDeviceApplied = false
    private var routeTransitions = AudioRouteTransitionGate()
    /// Rate of the first device; the stream promises this rate for its whole
    /// life, so replacement devices get resampled to it. Written once.
    private var streamSampleRate: Double = 0
    private struct DeliveredState {
        var samplesDelivered = 0
        var resampler = LinearResampler()
    }

    /// Total samples yielded so far and resampler phase, touched from the render
    /// thread and the restart queue.
    private let delivered = OSAllocatedUnfairLock(initialState: DeliveredState())
    /// When muted, the tap yields silence instead of the captured samples so the
    /// timeline stays aligned without recording audio.
    private let muteState = OSAllocatedUnfairLock(initialState: false)

    /// Mute or unmute the mic for Secreteo only. Thread-safe; takes effect on
    /// the next buffer.
    public func setMuted(_ value: Bool) {
        muteState.withLock { $0 = value }
    }

    private var isMuted: Bool {
        muteState.withLock { $0 }
    }

    /// - Parameters:
    ///   - deviceIdentifier: UID or name of the input device to use (macOS).
    ///     Nil uses the system default input.
    public init(deviceIdentifier: String? = nil) {
        self.deviceIdentifier = deviceIdentifier
        self.restartPolicy = .production
        self.monotonicNow = { .now }
        self.customRebuildEngine = nil
        #if DEBUG
        self.deviceControl = nil
        #endif
    }

    #if DEBUG
    init(
        deviceIdentifier: String? = nil,
        restartPolicy: RestartPolicy = .production,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        rebuildEngine: (@Sendable () -> Bool)? = nil,
        deviceControl: DeviceControl? = nil
    ) {
        self.deviceIdentifier = deviceIdentifier
        self.restartPolicy = restartPolicy
        self.monotonicNow = now
        self.customRebuildEngine = rebuildEngine
        self.deviceControl = deviceControl
    }
    #endif

    /// Starts the engine WITHOUT a tap while the caller prepares the rest of
    /// its pipeline. Yields no chunks and the session clock still anchors at
    /// the first real tap callback. Safe to skip —
    /// `start()` does the full setup itself when the engine isn't warm.
    public func warmUp() async {
        restartQueue.sync {
            guard delivery.isAccepting, continuation == nil, !engineIsRunning else { return }
            do {
                try applyPinnedDeviceIfNeeded(required: true)
            } catch {
                return
            }
            // AVAudioEngine.prepare() can raise an Objective-C exception
            // instead of a Swift error when the current input route has no
            // hardware format. Fail closed and let start() surface the typed
            // no-input-device failure once the user actually starts capture.
            guard hasUsableInputFormat else {
                pinnedDeviceApplied = false
                return
            }
            prepareEngine()
            do {
                try startEngine()
            } catch {
                pinnedDeviceApplied = false
            }
        }
    }

    public func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        try restartQueue.sync {
            guard delivery.isAccepting, continuation == nil else {
                throw CaptureDeliveryFailure(cause: .sourceFailed)
            }
            let needsPinnedPolicy = deviceIdentifier != nil && !pinnedDeviceApplied
            if !engineIsRunning || needsPinnedPolicy {
                if engineIsRunning {
                    stopEngine()
                }
                // Cold start or an unverified running engine must enforce pinned selection.
                try applyPinnedDeviceIfNeeded(required: true)
            }

            guard let sampleRate = inputSampleRate() else {
                throw AudioCaptureError.noInputDevice
            }

            observeDeliveryFailure()
            let stream = delivery.stream()
            let continuation = delivery
            self.continuation = continuation
            streamSampleRate = sampleRate
            routeTransitions.activate()
            installTap()

            if !engineIsRunning {
                prepareEngine()
                do {
                    try startEngine()
                } catch {
                    teardown()
                    throw error
                }
            }
            installConfigurationObserver()
            return stream
        }
    }

    public func stop() async {
        restartQueue.sync {
            teardown()
        }
    }

    /// Must run on `restartQueue` (or before the stream exists, in `start`).
    private func teardown() {
        routeTransitions.deactivate()
        activeRecovery = nil
        discardCurrentEngine()
        continuation?.finish()
        continuation = nil
        failureHandler.withLock { $0 = nil }
    }

    /// Stops and detaches the current graph without ending the capture stream.
    /// Must run on `restartQueue`.
    private func discardCurrentEngine() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
        pinnedDeviceApplied = false
        stopEngine()
        if tapInstalled {
            removeTap()
            tapInstalled = false
        }
    }

    private func installConfigurationObserver() {
        #if DEBUG
        if let deviceControl {
            deviceControl.installObserver()
            return
        }
        #endif
        let observedEngine = engine
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: observedEngine,
            queue: nil
        ) { [weak self] _ in
            self?.requestRestart()
        }
    }

    /// Installs the tap at the CURRENT device format, resampling to the
    /// stream's original rate when they differ, and padding any capture gap
    /// (device switch downtime) with silence to keep the timeline aligned.
    private func installTap() {
        // A replacement device starts a new stream: the carried sample belongs
        // to the retired device, on the far side of the silence pad, and the
        // carried phase is expressed in the old device's frames. Interpolating
        // across that boundary blends two unrelated streams.
        delivered.withLock { $0.resampler.reset() }
        #if DEBUG
        if let deviceControl {
            deviceControl.installTap()
            tapInstalled = true
            return
        }
        #endif
        let input = engine.inputNode
        let target = streamSampleRate
        guard
            target.isFinite,
            target > 0,
            let continuation
        else {
            return
        }

        input.installTap(
            onBus: 0,
            bufferSize: 4096,
            format: AudioInputTapPolicy.requestedFormat,
            block: makeInputTap(target: target, continuation: continuation))
        tapInstalled = true
    }

    /// The exact native callback, independent of graph installation so format
    /// transitions can be exercised with real PCM buffers without microphone access.
    func makeInputTap(target: Double, continuation: CaptureDeliveryBuffer) -> AVAudioNodeTapBlock {
        let clock = clock
        return { [weak self] buffer, when in
            guard let self, continuation.isAccepting else { return }
            guard let native = AudioInputTapPolicy.sourceSampleRate(
                for: buffer.format
            ) else {
                return
            }
            var samples: [Float]
            let elapsed: TimeInterval
            let plan: CapturePCMGeometry.Delivery
            let muted: Bool
            do {
                samples = try Downmix.mono(from: buffer) { frames in
                    try continuation.admitNativeFrames(frames, sourceRate: native, targetRate: target)
                }
                guard !samples.isEmpty else { return }
                elapsed = clock.elapsed(hostTime: when.hostTime)
                // Local mute preserves the raw file's timeline, not the call's input.
                muted = self.isMuted
                if muted { samples = [Float](repeating: 0, count: samples.count) }
                samples = try self.resampled(samples, from: native, to: target, muted: muted)
                plan = try CapturePCMGeometry.delivery(
                    elapsed: elapsed, sampleRate: target,
                    delivered: self.deliveredSnapshot(), incoming: samples.count)
            } catch Downmix.InputError.unavailable {
                // Disabled native input keeps its stream/route recovery alive.
                return
            } catch let failure as CaptureDeliveryFailure {
                continuation.finish(failure: failure.cause)
                return
            } catch {
                continuation.finish(failure: .invalidFormat)
                return
            }
            if continuation.append(samples: samples, rate: target, timestamp: elapsed, plan: plan, isMuted: muted) {
                self.setDelivered(plan.deliveredFrameCount)
            }
        }
    }

    /// A configuration change means the engine stopped (device switched or
    /// disappeared). The notification is delivered on AVFAudio's internal
    /// queue, so only enqueue a generation-fenced handoff here. A fresh engine
    /// owns exactly one tap and avoids AVFAudio's process-terminating
    /// "one tap per bus" precondition when route notifications arrive in a
    /// burst. Gap padding covers the handoff downtime.
    private func requestRestart() {
        restartQueue.async { [weak self] in
            self?.handleRouteChangeRequest()
        }
    }

    private func handleRouteChangeRequest() {
        let accepted = delivery.acceptedFrameCount
        if let existing = activeRecovery, accepted > existing.acceptedFramesAtStart {
            // Audio flowed after the previous rebuild, so a later route switch gets a fresh budget.
            activeRecovery = nil
        }
        if let existing = activeRecovery {
            let elapsed = existing.startedAt.duration(to: monotonicNow())
            // A rebuild that just started may still be waiting for its first buffer, so it gets one more try.
            if existing.attempts >= restartPolicy.maximumRetries
                || (elapsed >= restartPolicy.maximumRecoveryWindow && !existing.recoveredWithoutAudio) {
                failRouteRecovery()
                return
            }
        }
        guard let ticket = routeTransitions.request() else { return }
        if var existing = activeRecovery {
            if existing.recoveredWithoutAudio {
                existing.attempts += 1
                existing.recoveredWithoutAudio = false
                activeRecovery = existing
                delivery.recordRestartRetry()
            }
        } else {
            activeRecovery = ActiveRecovery(
                startedAt: monotonicNow(),
                acceptedFramesAtStart: accepted,
                attempts: 0,
                recoveredWithoutAudio: false)
        }
        scheduleRestart(
            ticket: ticket,
            delay: restartPolicy.settleDelay
        )
    }

    private func scheduleRestart(
        ticket: AudioRouteTransitionGate.Ticket,
        delay: TimeInterval
    ) {
        restartQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard
                let self,
                self.continuation != nil,
                self.routeTransitions.admits(ticket)
            else {
                return
            }

            let recovered: Bool
            if let customRebuildEngine = self.customRebuildEngine {
                recovered = customRebuildEngine()
            } else {
                recovered = self.rebuildHardwareEngine()
            }
            if recovered {
                // Keep activeRecovery armed until real audio arrives so a flapping device cannot reset its budget.
                self.activeRecovery?.recoveredWithoutAudio = true
                self.failIfNoAudioArrives(ticket: ticket)
                return
            }

            let recovery = self.activeRecovery ?? ActiveRecovery(
                startedAt: self.monotonicNow(),
                acceptedFramesAtStart: self.delivery.acceptedFrameCount,
                attempts: 0,
                recoveredWithoutAudio: false)
            let elapsed = recovery.startedAt.duration(to: self.monotonicNow())
            if recovery.attempts < self.restartPolicy.maximumRetries,
               elapsed < self.restartPolicy.maximumRecoveryWindow {
                self.activeRecovery = ActiveRecovery(
                    startedAt: recovery.startedAt,
                    acceptedFramesAtStart: recovery.acceptedFramesAtStart,
                    attempts: recovery.attempts + 1,
                    recoveredWithoutAudio: false)
                self.delivery.recordRestartRetry()
                self.scheduleRestart(
                    ticket: ticket,
                    delay: self.restartPolicy.retryDelay
                )
            } else {
                self.failRouteRecovery()
            }
        }
    }

    /// A rebuild that starts but delivers nothing for a whole recovery window fails like one that never started.
    private func failIfNoAudioArrives(ticket: AudioRouteTransitionGate.Ticket) {
        let framesAtRebuild = delivery.acceptedFrameCount
        let window = restartPolicy.maximumRecoveryWindow.components
        let seconds = Double(window.seconds) + Double(window.attoseconds) * 1e-18
        restartQueue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self,
                  self.continuation != nil,
                  self.routeTransitions.admits(ticket),
                  self.delivery.acceptedFrameCount == framesAtRebuild
            else { return }
            self.failRouteRecovery()
        }
    }

    private func rebuildHardwareEngine() -> Bool {
        discardCurrentEngine()
        #if DEBUG
        if deviceControl == nil {
            engine = AVAudioEngine()
        }
        #else
        engine = AVAudioEngine()
        #endif
        try? applyPinnedDeviceIfNeeded(required: false)
        guard hasUsableInputFormat else {
            return false
        }
        installTap()
        prepareEngine()
        do {
            try startEngine()
            installConfigurationObserver()
            return true
        } catch {
            discardCurrentEngine()
            return false
        }
    }

    /// Marks the session failed on `restartQueue` so no later route notification
    /// can revive it, discards the audio graph, and surfaces `.routeUnavailable`.
    private func failRouteRecovery() {
        routeTransitions.markFailed()
        activeRecovery = nil
        discardCurrentEngine()
        delivery.finish(failure: .routeUnavailable)
    }

    private func resampled(
        _ samples: [Float],
        from source: Double,
        to target: Double,
        muted: Bool
    ) throws -> [Float] {
        try delivered.withLock { state in
            if muted { state.resampler.discardCarriedSample() }
            return try state.resampler.resample(samples, from: source, to: target)
        }
    }

    private func deliveredSnapshot() -> Int {
        delivered.withLock { $0.samplesDelivered }
    }

    private func setDelivered(_ count: Int) {
        delivered.withLock { $0.samplesDelivered = count }
    }
}

extension MicrophoneSource {
    #if DEBUG
    struct DeviceControl: Sendable {
        let applyPinnedDevice: @Sendable (_ identifier: String, _ required: Bool) throws -> Void
        let isEngineRunning: @Sendable () -> Bool
        let hasUsableFormat: @Sendable () -> Bool
        var sampleRate: @Sendable () -> Double = { 48_000 }
        var prepareEngine: @Sendable () -> Void = {}
        var startEngine: @Sendable () throws -> Void = {}
        var stopEngine: @Sendable () -> Void = {}
        var installTap: @Sendable () -> Void = {}
        var installObserver: @Sendable () -> Void = {}
    }

    /// Activates the delivery buffer and route gate without opening hardware audio,
    /// so unit tests can exercise bounded restart recovery deterministically.
    func beginSyntheticRouteRecoveryForTesting() {
        restartQueue.sync {
            observeDeliveryFailure()
            continuation = delivery
            routeTransitions.activate()
        }
    }

    func triggerRouteChangeForTesting() {
        restartQueue.sync {
            handleRouteChangeRequest()
        }
    }
    #endif

    private var engineIsRunning: Bool {
        #if DEBUG
        if let deviceControl { return deviceControl.isEngineRunning() }
        #endif
        return engine.isRunning
    }

    private var hasUsableInputFormat: Bool {
        #if DEBUG
        if let deviceControl { return deviceControl.hasUsableFormat() }
        #endif
        return AudioInputFormatPolicy.isUsable(engine.inputNode.outputFormat(forBus: 0))
    }

    private func inputSampleRate() -> Double? {
        #if DEBUG
        if let deviceControl {
            return deviceControl.hasUsableFormat() ? deviceControl.sampleRate() : nil
        }
        #endif
        let format = engine.inputNode.outputFormat(forBus: 0)
        return AudioInputFormatPolicy.isUsable(format) ? format.sampleRate : nil
    }

    private func prepareEngine() {
        #if DEBUG
        if let deviceControl {
            deviceControl.prepareEngine()
            return
        }
        #endif
        engine.prepare()
    }

    private func startEngine() throws {
        #if DEBUG
        if let deviceControl {
            try deviceControl.startEngine()
            return
        }
        #endif
        try engine.start()
    }

    private func stopEngine() {
        #if DEBUG
        if let deviceControl {
            deviceControl.stopEngine()
            return
        }
        #endif
        engine.stop()
    }

    private func removeTap() {
        #if DEBUG
        if deviceControl != nil { return }
        #endif
        engine.inputNode.removeTap(onBus: 0)
    }

    /// Re-selects the pinned input device. `required` start fails hard on a
    /// missing device; a mid-recording restart falls back to the default
    /// input instead (the pinned device may be the one that vanished).
    private func applyPinnedDeviceIfNeeded(required: Bool) throws {
        guard let deviceIdentifier else { return }
        pinnedDeviceApplied = false
        #if DEBUG
        if let deviceControl {
            try deviceControl.applyPinnedDevice(deviceIdentifier, required)
            pinnedDeviceApplied = true
            return
        }
        #endif
        #if os(macOS)
        guard
            let device = try? AudioDeviceCatalog.inputDevice(matching: deviceIdentifier),
            let audioUnit = engine.inputNode.audioUnit
        else {
            if required { throw AudioCaptureError.noInputDevice }
            return
        }
        var deviceID = device.id
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioObjectID>.size)
        )
        guard status == noErr else {
            if required {
                throw AudioCaptureError.coreAudioError(
                    operation: "select input device '\(device.name)'",
                    status: status
                )
            }
            return
        }
        pinnedDeviceApplied = true
        #endif
    }
}
