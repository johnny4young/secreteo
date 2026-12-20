import AppKit
import Foundation

extension DictationFeature {
    /// A disposable launch has its own fixtures, so it needs no model.
    var canPractice: Bool { environment.models == nil || speechModelIsInstalled || !speechModelIsRequired }
    var practiceIsShown: Bool { isEnabled && canPractice }

    /// The window holds the practice field, because the form's rows come and go as it scrolls.
    public func practiceWindowChanged(_ holder: UUID, isKey: Bool) {
        practice.show(holder, isKey: isKey)
        if !practice.isArmed { cancelPracticeTap() }
        // Another window gets the key's release, so the hold ends with the words it has.
        if !practice.isArmed, ownsPracticeHold { handlePracticeHold(.release) }
    }

    public func practiceWindowClosed(_ holder: UUID) {
        practice.hide(holder)
        if !practice.isArmed {
            cancelPracticeTap()
            cancelPracticeSession()
        }
    }

    public func settingsPracticeChanged(isKey: Bool, showsPractice: Bool) {
        if showsPractice {
            practiceWindowChanged(settingsWindowHolder, isKey: isKey)
        } else {
            practiceWindowClosed(settingsWindowHolder)
        }
    }

    public func settingsWindowChanged(isKey: Bool, showsPractice: Bool = true) {
        settingsPracticeChanged(isKey: isKey, showsPractice: showsPractice)
        // Coming back from System Settings › Keyboard is the moment the 🌐 choice may have changed.
        if isKey {
            refreshFnKey()
            settingsActivations += 1
        }
    }

    public func settingsWindowClosed() {
        practiceWindowClosed(settingsWindowHolder)
    }

    /// Starts or finishes a hold-to-talk practice dictation when global triggers are not yet armed.
    func handlePracticeHold(_ event: MousePTTGesture.Event, at instant: ContinuousClock.Instant = .now) {
        guard practiceIsShown else { return }
        controller.handleModifier(event, at: instant) { [weak self] in
            guard let self else { return }
            self.controller.start(services: self)
        }
    }

    func cancelPracticeHold() {
        if ownsPracticeHold { controller.cancel() }
    }

    func cancelPracticeSession() {
        if ownsPracticeHold || ownsPracticeLatch { controller.cancel() }
    }

    func handlePracticeChord(at instant: ContinuousClock.Instant = .now) {
        guard practiceIsShown, controller.modifierTrigger.ptt == nil else { return }
        controller.handleModifierChord(at: instant)
    }

    func handlePracticeTap(at instant: ContinuousClock.Instant = .now) {
        guard practiceIsShown, controller.modifierTrigger.ptt == nil else { return }
        controller.handleModifierTap(at: instant) { [weak self] in
            self?.toggleDictation()
        }
    }

    func cancelPracticeTap() {
        if controller.modifierTrigger.ptt == nil {
            controller.cancelPendingModifierTap()
        }
    }

    /// A hold or latch from the global tap belongs to whichever app is in front, not to a practice window.
    private var ownsPracticeHold: Bool {
        controller.modifierTrigger.ownsSession && controller.modifierTrigger.ptt == nil && controller.isActive
    }

    private var ownsPracticeLatch: Bool {
        controller.modifierTrigger.ptt == nil && controller.isActive
            && controller.modifierTrigger.latchedSessionID != nil
            && controller.modifierTrigger.latchedSessionID == controller.activeSessionID
    }
}
