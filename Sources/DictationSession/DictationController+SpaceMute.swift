import Foundation

/// Session-scoped Hold Space to Mute trigger state.
struct SpaceMuteTriggerState {
    var monitor: (any SpaceMuteMonitoring)?
    var armedSessionID: UUID?
    var armedMonitorID: UUID?
    var isAudioMuted = false
    var isVisuallyMuted = false
    /// Enabled in Settings, but the session event tap could not be created (usually missing Accessibility).
    var unavailable = false
    /// Draining monitor kept alive after capture ends only until a held Space key is physically released.
    var drainingMonitor: (any SpaceMuteMonitoring)?
}

extension DictationController {
    var isSpaceMuted: Bool {
        phase == .listening && !isLoadingModel && spaceMute.isVisuallyMuted
    }

    /// Single shared predicate for hands-free listening: used by both auto-stop on pause and Hold Space to Mute.
    func isHandsFreeListening(sessionID: UUID) -> Bool {
        activeSessionID == sessionID
            && phase == .listening
            && !isLoadingModel
            && stopTask == nil
            && stopIssuedSessionID != sessionID
            && !mouseOwnsSession
            && !modifierTrigger.ownsSession
            && pressedSessionID != sessionID
    }

    func syncSpaceMute(services: AppServices, promptIfNeeded: Bool = false) {
        let enabled = SpaceMuteSetting.isEnabled(in: services.defaults)
        if !enabled || TextInserter.canInsert(promptIfNeeded: false) {
            spaceMute.unavailable = false
        }
        if promptIfNeeded, enabled, !services.usesTemporaryMeetingStore {
            _ = TextInserter.canInsert(promptIfNeeded: true)
        }
        syncSpaceMuteForActiveSession()
    }

    func syncSpaceMuteForActiveSession() {
        guard let sessionID = activeSessionID,
              let dependencies,
              isHandsFreeListening(sessionID: sessionID),
              dependencies.triggersMayArm(),
              SpaceMuteSetting.isEnabled(in: dependencies.defaults)
        else {
            disarmSpaceMuteForCaptureEnd(keepAudioMutedForStopTail: stopTask != nil)
            return
        }
        if spaceMute.monitor != nil, spaceMute.armedSessionID == sessionID { return }
        disarmSpaceMuteForCaptureEnd()
        guard !dependencies.storesPreferencesTemporarily else { return }
        let monitorID = UUID()
        guard let monitor = dependencies.makeSpaceMuteMonitor({ [weak self] event in
            self?.applySpaceMute(event, sessionID: sessionID, monitorID: monitorID)
        }) else {
            spaceMute.unavailable = true
            return
        }
        spaceMute.unavailable = false
        spaceMute.monitor = monitor
        spaceMute.armedSessionID = sessionID
        spaceMute.armedMonitorID = monitorID
    }

    /// Flushes any `< 250 ms` deferred Space and lets an active hold drain until key-up.
    /// When `keepAudioMutedForStopTail` is true, an active mute stays on the microphone through the 250 ms stop tail.
    func disarmSpaceMuteForCaptureEnd(keepAudioMutedForStopTail: Bool = false) {
        if let active = spaceMute.monitor {
            spaceMute.drainingMonitor?.invalidate()
            spaceMute.drainingMonitor = active
            spaceMute.monitor = nil
            spaceMute.armedSessionID = nil
            spaceMute.armedMonitorID = nil
            active.endCapture { [weak self, weak active] in
                if let self, let active, self.spaceMute.drainingMonitor === active {
                    self.spaceMute.drainingMonitor = nil
                }
            }
        }
        spaceMute.isVisuallyMuted = false
        if !keepAudioMutedForStopTail, spaceMute.isAudioMuted {
            microphone?.setMuted(false)
            spaceMute.isAudioMuted = false
        }
    }

    func unmuteSpaceMuteAfterStopTail() {
        if spaceMute.isAudioMuted {
            microphone?.setMuted(false)
            spaceMute.isAudioMuted = false
        }
    }

    /// A draining monitor outlives the session so a still-held Space never reaches the app; it ends at keyUp.
    func retireSpaceMute() {
        disarmSpaceMuteForCaptureEnd(keepAudioMutedForStopTail: false)
        microphone?.setMuted(false)
    }

    func adoptSessionMicrophone(
        _ input: DictationSessionDependencies.Microphone,
        measurement: DictationSessionMeasurementRecorder?
    ) {
        input.source.setMuted(false)
        microphone = input.source
        measurement?.observeCapture(input.source)
        measurement?.noteInput(input.transport, replacedBluetooth: input.replacesBluetooth)
        microphoneNotice = input.notice
    }

    /// Applies one mute transition from the active tap router (fenced by `monitorID`) or UI test fixture (`nil`).
    func applySpaceMute(_ event: SpaceMuteEvent, sessionID: UUID? = nil, monitorID: UUID? = nil) {
        if let monitorID {
            guard spaceMute.armedMonitorID == monitorID,
                  let sessionID,
                  spaceMute.armedSessionID == sessionID,
                  isHandsFreeListening(sessionID: sessionID)
            else { return }
        } else {
            if let sessionID, activeSessionID != sessionID { return }
            guard activeSessionID != nil, phase == .listening, stopTask == nil,
                  stopIssuedSessionID != activeSessionID else {
                microphone?.setMuted(false)
                spaceMute.isAudioMuted = false
                spaceMute.isVisuallyMuted = false
                return
            }
        }
        switch event {
        case .setAudioMuted(let muted):
            spaceMute.isAudioMuted = muted
            microphone?.setMuted(muted)
            if !muted, spaceMute.isVisuallyMuted {
                spaceMute.isVisuallyMuted = false
            }
        case .enterVisualMute:
            spaceMute.isAudioMuted = true
            spaceMute.isVisuallyMuted = true
            micLevel = 0
            microphone?.setMuted(true)
        case .exitVisualMute:
            spaceMute.isVisuallyMuted = false
        }
    }
}
