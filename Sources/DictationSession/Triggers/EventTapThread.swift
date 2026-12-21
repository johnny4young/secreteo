import CoreGraphics
import Foundation

/// One `CGEvent` tap served on a dedicated background run loop, so main-thread stalls never delay
/// input across macOS. Each trigger supplies its events, its routing and an optional install hook.
/// `@unchecked Sendable`: every mutable field is read and written only under `lock`; the Core
/// Foundation handles are stopped via thread-safe `CGEvent.tapEnable` and `CFRunLoopStop` and
/// released after `CFRunLoopRun` exits.
final class EventTapThread: @unchecked Sendable {
    struct Response: Sendable {
        var passThrough: Bool
        var reenableTap: Bool
    }

    typealias Handler = @Sendable (CGEventTapProxy, CGEventType, CGEvent) -> Response
    typealias TapFactory = @Sendable (CGEventMask, CGEventTapCallBack, UnsafeMutableRawPointer) -> CFMachPort?

    static let sessionTap: TapFactory = { mask, callback, userInfo in
        CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo)
    }

    private let threadName: String
    private let mask: CGEventMask
    private let makeTap: TapFactory
    private let onInstalled: (@Sendable (EventTapThread) -> Void)?
    private let handler: Handler
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var started = false
    private var stopped = false

    /// `onInstalled` runs once the tap exists and before its thread starts.
    init(
        threadName: String,
        events: [CGEventType],
        makeTap: @escaping TapFactory = EventTapThread.sessionTap,
        onInstalled: (@Sendable (EventTapThread) -> Void)? = nil,
        handler: @escaping Handler
    ) {
        self.threadName = threadName
        self.mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        self.makeTap = makeTap
        self.onInstalled = onInstalled
        self.handler = handler
    }

    /// C event-tap callback kept outside `@MainActor` so Swift 6 does not assert
    /// main-queue isolation when SkyLight invokes it on the background tap thread.
    static let eventTapCallback: CGEventTapCallBack = { proxy, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let thread = Unmanaged<EventTapThread>.fromOpaque(userInfo).takeUnretainedValue()
        let response = thread.handler(proxy, type, event)
        if response.reenableTap { thread.reenableTap() }
        return response.passThrough ? Unmanaged.passUnretained(event) : nil
    }

    func installAndStart() -> Bool {
        lock.lock()
        guard !started, !stopped else {
            lock.unlock()
            return false
        }
        started = true
        lock.unlock()

        let pointer = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = makeTap(mask, Self.eventTapCallback, pointer) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            return false
        }

        install(tap: tap, source: source)
        onInstalled?(self)
        let ready = DispatchSemaphore(value: 0)
        // The thread closure retains self until CFMachPortInvalidate finishes.
        let thread = Thread {
            self.runOnCurrentThread(ready: ready)
        }
        thread.name = threadName
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    private func install(tap: CFMachPort, source: CFRunLoopSource) {
        lock.lock()
        self.tap = tap
        self.source = source
        lock.unlock()
    }

    private func reenableTap() {
        lock.lock()
        if !stopped, let activeTap = tap {
            CGEvent.tapEnable(tap: activeTap, enable: true)
        }
        lock.unlock()
    }

    private func runOnCurrentThread(ready: DispatchSemaphore) {
        guard let runLoop = CFRunLoopGetCurrent() else {
            ready.signal()
            return
        }
        lock.lock()
        let activeTap = tap
        let activeSource = source
        let canStart = !stopped && activeTap != nil && activeSource != nil
        if canStart { self.runLoop = runLoop }
        lock.unlock()
        if canStart, let activeTap, let activeSource {
            CFRunLoopAddSource(runLoop, activeSource, .commonModes)
            CGEvent.tapEnable(tap: activeTap, enable: true)
            // Signal once CFRunLoopRun has entered its loop so stop() cannot miss it.
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                ready.signal()
            }
            CFRunLoopRun()
            CFRunLoopRemoveSource(runLoop, activeSource, .commonModes)
        } else {
            ready.signal()
        }
        if let activeTap {
            CGEvent.tapEnable(tap: activeTap, enable: false)
            CFMachPortInvalidate(activeTap)
        }
        lock.lock()
        tap = nil
        source = nil
        self.runLoop = nil
        lock.unlock()
    }

    func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        let activeTap = tap
        let loop = runLoop
        runLoop = nil
        lock.unlock()
        if let activeTap { CGEvent.tapEnable(tap: activeTap, enable: false) }
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(loop)
            }
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
    }
}
