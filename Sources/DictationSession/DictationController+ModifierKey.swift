import Foundation

/// The held-modifier trigger and whether it started or latched the active session.
struct ModifierTriggerState {
    var ptt: ModifierKeyPTT?
    var setting = ModifierKeySetting.off
    var allowsDoubleTap = false
    var ownsSession = false
    /// Session started hands-free by a double tap so the next isolated tap ends it.
    var latchedSessionID: UUID?
    /// Outlives the session so a quick tap after a stop cannot pair into a new one.
    var suppressTapUntil: ContinuousClock.Instant?
    /// Selected but the event tap could not be created, usually missing Accessibility.
    var unavailable = false

    mutating func resetSessionState() {
        ownsSession = false
        latchedSessionID = nil
    }
}

extension DictationController {
    static func resolvedModifierConfiguration(
        triggersMayArm: Bool, in defaults: UserDefaults
    ) -> (setting: ModifierKeySetting, allowsDoubleTap: Bool) {
        guard triggersMayArm, defaults.bool(forKey: Self.defaultsKey) else { return (.off, false) }
        return ModifierKeySetting.resolved(in: defaults)
    }

    /// Arms the held-modifier trigger to match Settings. It shares the mouse
    /// trigger's Accessibility trust and its retry when the app reactivates.
    func syncModifierPTT(services: AppServices, promptIfNeeded: Bool = false) {
        let desired = Self.resolvedModifierConfiguration(
            triggersMayArm: services.dictationTriggersMayArm, in: services.defaults)
        if modifierTrigger.ptt != nil,
           modifierTrigger.setting == desired.setting,
           modifierTrigger.allowsDoubleTap == desired.allowsDoubleTap {
            return
        }
        let wasArmed = modifierTrigger.ptt != nil
        // Rebinding while the modifier owns capture would strand its release.
        if modifierTrigger.ownsSession { retireTriggerOwnedSession() }
        modifierTrigger.ptt?.invalidate()
        modifierTrigger.ptt = nil
        modifierTrigger.setting = .off
        modifierTrigger.allowsDoubleTap = false
        modifierTrigger.unavailable = false
        modifierTrigger.suppressTapUntil = nil
        if wasArmed, services.usesTemporaryMeetingStore || !desired.allowsDoubleTap {
            modifierTrigger.latchedSessionID = nil
        }
        guard !services.usesTemporaryMeetingStore, desired.setting != .off else { return }
        if promptIfNeeded { _ = TextInserter.canInsert(promptIfNeeded: true) }
        guard let ptt = ModifierKeyPTT(
            setting: desired.setting,
            allowsDoubleTap: desired.allowsDoubleTap,
            // Delivered FIFO onto the main queue with the physical event-tap timestamp.
            handlers: ModifierKeyPTT.Handlers(
                onPress: { [weak self, weak services] instant in
                    guard let self, let services else { return }
                    self.handleModifier(.press, at: instant) { self.start(services: services) }
                },
                onRelease: { [weak self, weak services] instant in
                    guard let self, let services else { return }
                    self.handleModifier(.release, at: instant) { self.start(services: services) }
                },
                onChord: { [weak self] instant in
                    self?.handleModifierChord(at: instant)
                },
                onTap: { [weak self, weak services] instant, isDoubleTap in
                    guard let self, let services else { return }
                    self.handleModifierTap(at: instant, isDoubleTap: isDoubleTap) {
                        self.toggle(using: services.makeDictationSessionDependencies())
                    }
                }))
        else {
            modifierTrigger.unavailable = true
            return
        }
        modifierTrigger.ptt = ptt
        modifierTrigger.setting = desired.setting
        modifierTrigger.allowsDoubleTap = desired.allowsDoubleTap
    }

    func handleModifier(
        _ event: MousePTTGesture.Event,
        at instant: ContinuousClock.Instant = .now,
        start beginSession: () -> Void
    ) {
        let owns = modifierTrigger.ownsSession
        // A held key controls only the dictation it started; resting a finger or typing Fn
        // shortcuts during a hands-free session must neither restart nor stop it.
        if isActive, !owns {
            modifierTrigger.suppressTapUntil = instant + ModifierKeySetting.doubleTapWindow
            return
        }
        modifierTrigger.suppressTapUntil = nil
        switch MousePTTGesture.action(for: event, isListening: isActive, mouseOwnsSession: owns) {
        case .start:
            modifierTrigger.latchedSessionID = nil
            modifierTrigger.ownsSession = true
            beginSession()
            if !isActive { modifierTrigger.ownsSession = false }
        case .finish:
            modifierTrigger.ownsSession = false
            finishAndInsert(isHeld: true)
        case .ignore:
            break
        }
    }

    func handleModifierChord(at instant: ContinuousClock.Instant = .now) {
        if isActive, !modifierTrigger.ownsSession {
            modifierTrigger.suppressTapUntil = instant + ModifierKeySetting.doubleTapWindow
            return
        }
        // A shortcut typed while holding the key was never dictation.
        guard modifierTrigger.ownsSession, isActive else { return }
        cancel()
    }

    func handleModifierTap(
        at instant: ContinuousClock.Instant,
        isDoubleTap: Bool,
        toggle toggleSession: () -> Void
    ) {
        if let suppressUntil = modifierTrigger.suppressTapUntil {
            if instant <= suppressUntil { return }
            modifierTrigger.suppressTapUntil = nil
        }
        if isActive {
            guard phase == .preparing || phase == .listening,
                  !modifierTrigger.ownsSession, !mouseOwnsSession,
                  pressedSessionID != activeSessionID,
                  let latched = activeSessionID, modifierTrigger.latchedSessionID == latched
            else { return }
            modifierTrigger.suppressTapUntil = instant + ModifierKeySetting.doubleTapWindow
            toggleSession()
            if !isActive || activeSessionID != latched || stopIssuedSessionID == latched || phase == .delivering {
                modifierTrigger.latchedSessionID = nil
            }
            return
        }
        modifierTrigger.latchedSessionID = nil
        guard isDoubleTap else { return }
        toggleSession()
        if isActive, !modifierTrigger.ownsSession {
            modifierTrigger.latchedSessionID = activeSessionID
        }
    }
}
