import AppKit
import os

/// Keeps the cursor still and swallows trackpad scrolling while the engine holds it.
///
/// It uses an event tap (needs Accessibility access) that runs on its own thread, so
/// a busy main thread can never slow the mouse down for the whole system. The tap
/// only looks at mouse-moved and scroll events; it never records or logs them.
///
/// Thread-safe: shared state is behind `state`'s lock; `runLoop` is set once in init;
/// `source` and tap creation/removal are main-thread only.
final class InputGate: InputGateControl, @unchecked Sendable {
    private struct State {
        var holding = false
        var anchor: CGPoint?
        var heldX = 0.0
        var heldY = 0.0
        var blockScroll = false
        var momentumUntil = 0.0
        var pointerEvents = 0
        var scrollEvents = 0
        var holdStartedAt = 0.0
        /// The cursor was put back at least once during this hold.
        var warped = false
        var tap: TapRef?
        var tapRunning = false
    }

    /// The tap's mach port. Other threads only enable it again after macOS disabled it
    /// (CGEvent.tapEnable is thread-safe), so sharing the reference is safe.
    private struct TapRef: @unchecked Sendable {
        let port: CFMachPort
    }

    /// The gate thread's run loop, handed over once at start.
    private final class RunLoopBox: @unchecked Sendable {
        var loop: CFRunLoop?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private var runLoop: CFRunLoop?
    private var source: CFRunLoopSource?

    // Scroll phase values (CGEventField 99 and 123).
    private static let phaseBegan: Int64 = 1
    private static let phaseChanged: Int64 = 2
    private static let phaseMayBegin: Int64 = 128
    private static let momentumEnd: Int64 = 3
    /// After a two-finger swipe, momentum scrolling is swallowed for at most this long.
    private static let momentumWindow = 1.5

    init() {
        startThread()
    }

    // MARK: - InputGateControl (trackpad thread)

    var isActive: Bool { state.withLock { $0.tapRunning } }

    func hold(blockScroll: Bool) {
        let cursor = CGEvent(source: nil)?.location
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock { s in
            if !s.holding {
                s.anchor = cursor
                s.heldX = 0
                s.heldY = 0
                s.holdStartedAt = now
                s.warped = false
            }
            s.holding = true
            s.blockScroll = blockScroll
            s.pointerEvents = 0
            s.scrollEvents = 0
            s.momentumUntil = 0
        }
    }

    func release(replayPointer: Bool, blockMomentum: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let (warped, target): (Bool, CGPoint?) = state.withLock { s in
            let warped = s.holding && s.warped
            var target: CGPoint?
            if s.holding, replayPointer, let anchor = s.anchor, s.heldX != 0 || s.heldY != 0 {
                target = CGPoint(x: anchor.x + s.heldX, y: anchor.y + s.heldY)
            }
            s.holding = false
            s.anchor = nil
            s.heldX = 0
            s.heldY = 0
            s.blockScroll = false
            s.warped = false
            s.momentumUntil = blockMomentum ? now + InputGate.momentumWindow : 0
            return (warped, target)
        }
        if let target {
            // Not a gesture: the cursor gets the motion it was denied.
            CGWarpMouseCursorPosition(InputGate.onScreen(target))
        }
        if warped || target != nil {
            // A warp makes macOS ignore the mouse for a moment; this ends that pause.
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    func activitySinceHold() -> (pointer: Int, scroll: Int) {
        state.withLock { ($0.pointerEvents, $0.scrollEvents) }
    }

    /// How long the current hold has lasted (0 when not holding). For the watchdog.
    var holdDuration: Double {
        let now = ProcessInfo.processInfo.systemUptime
        return state.withLock { $0.holding ? now - $0.holdStartedAt : 0 }
    }

    // MARK: - Event tap (created on the main thread, runs on the gate thread)

    /// Creates the tap if needed and checks that it still works. Main thread.
    /// Returns true when the tap is running.
    @discardableResult
    func ensureTap(trusted: Bool) -> Bool {
        let existing = state.withLock { $0.tap }?.port
        guard trusted else {
            if existing != nil { removeTap() }
            return false
        }
        if let tap = existing {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            if CGEvent.tapIsEnabled(tap: tap) && CFMachPortIsValid(tap) {
                state.withLock { $0.tapRunning = true }
                return true
            }
            removeTap()
        }
        return installTap()
    }

    private func installTap() -> Bool {
        guard let runLoop else { return false }
        let mask = (CGEventMask(1) << CGEventType.mouseMoved.rawValue)
            | (CGEventMask(1) << CGEventType.scrollWheel.rawValue)
        // The gate lives as long as the app; the tap keeps an unretained pointer to it.
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: inputGateCallback, userInfo: refcon) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CFRunLoopWakeUp(runLoop)
        CGEvent.tapEnable(tap: tap, enable: true)
        let ref = TapRef(port: tap)
        state.withLock {
            $0.tap = ref
            $0.tapRunning = true
        }
        return true
    }

    private func removeTap() {
        let tap = state.withLock { s -> TapRef? in
            let t = s.tap
            s.tap = nil
            s.tapRunning = false
            return t
        }?.port
        if let source, let runLoop { CFRunLoopRemoveSource(runLoop, source, .commonModes) }
        source = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }

    private func startThread() {
        let ready = DispatchSemaphore(value: 0)
        let box = RunLoopBox()
        let thread = Thread {
            box.loop = CFRunLoopGetCurrent()
            ready.signal()
            // Keeps the run loop alive even while it has no source.
            let keepAlive = CFRunLoopTimerCreateWithHandler(nil, .greatestFiniteMagnitude, 0, 0, 0) { _ in }
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), keepAlive, .commonModes)
            while true { CFRunLoopRunInMode(.defaultMode, 3600, false) }
        }
        thread.name = "EdgeGlide input gate"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = box.loop
    }

    // MARK: - Events (gate thread). Must stay fast: every mouse move passes here.

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = state.withLock({ $0.tap })?.port { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)

        case .mouseMoved:
            let dx = event.getDoubleValueField(.mouseEventDeltaX)
            let dy = event.getDoubleValueField(.mouseEventDeltaY)
            let anchor: CGPoint? = state.withLock { s in
                guard s.holding, let anchor = s.anchor else { return nil }
                if dx != 0 || dy != 0 { s.pointerEvents += 1 }
                s.heldX += dx
                s.heldY += dy
                s.warped = true
                return anchor
            }
            guard let anchor else { return Unmanaged.passUnretained(event) }
            // Put the cursor back where the gesture started and hide the move from apps.
            CGWarpMouseCursorPosition(anchor)
            return nil

        case .scrollWheel:
            // Only trackpad-style (continuous) scrolling; a wheel mouse is never touched.
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else {
                return Unmanaged.passUnretained(event)
            }
            let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
            let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
            let now = ProcessInfo.processInfo.systemUptime
            let drop: Bool = state.withLock { s in
                if s.blockScroll {
                    if phase == InputGate.phaseBegan || phase == InputGate.phaseChanged { s.scrollEvents += 1 }
                    return true
                }
                guard now < s.momentumUntil else { return false }
                if phase == InputGate.phaseMayBegin || phase == InputGate.phaseBegan {
                    // The user started a new scroll: stop swallowing.
                    s.momentumUntil = 0
                    return false
                }
                if momentum == InputGate.momentumEnd { s.momentumUntil = 0 }
                // Momentum and leftover events of the swipe we consumed.
                return true
            }
            return drop ? nil : Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // MARK: - Helpers

    /// Keeps a point on a screen (the cursor must never be warped off-screen).
    private static func onScreen(_ point: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        CGGetDisplaysWithPoint(point, 0, nil, &count)
        if count > 0 { return point }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        let frames = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        guard let nearest = frames.min(by: { distance(point, $0) < distance(point, $1) }) else { return point }
        return CGPoint(x: min(max(point.x, nearest.minX), nearest.maxX - 1),
                       y: min(max(point.y, nearest.minY), nearest.maxY - 1))
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }
}

private func inputGateCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                               refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<InputGate>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
