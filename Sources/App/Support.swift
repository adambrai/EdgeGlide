import AppKit
import os

/// The real system, as seen by the gesture engine.
final class SystemEnvironment: GestureEnvironment {
    func isMouseButtonDown() -> Bool {
        CGEventSource.buttonState(.hidSystemState, button: .left)
            || CGEventSource.buttonState(.hidSystemState, button: .right)
    }

    func secondsSinceKeyDown() -> Double {
        let seconds = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        return seconds.isFinite ? seconds : .greatestFiniteMagnitude
    }
}

/// Remembers when the last trackpad frame arrived (thread-safe), for the watchdog.
final class FrameClock {
    private let last = OSAllocatedUnfairLock(initialState: 0.0)

    func mark() {
        let now = ProcessInfo.processInfo.systemUptime
        last.withLock { $0 = now }
    }

    var secondsSinceLastFrame: Double {
        let now = ProcessInfo.processInfo.systemUptime
        return now - last.withLock { $0 }
    }
}

/// Runs what the engine asks for, in order, on the main thread (media keys are built
/// with AppKit's NSEvent). Called from the trackpad thread.
final class ActionPerformer: @unchecked Sendable {
    private let hapticsOn = OSAllocatedUnfairLock(initialState: true)
    /// Main thread only.
    private var stepsSinceTick = 0

    var hapticsEnabled: Bool {
        get { hapticsOn.withLock { $0 } }
        set { hapticsOn.withLock { $0 = newValue } }
    }

    func handle(_ event: GestureEvent) {
        DispatchQueue.main.async { [self] in
            switch event {
            case .began:
                stepsSinceTick = 0
                tick()
            case .steps(let action, let up, let count):
                SystemControls.perform(action, up: up, count: count)
                // A light tick for every full step (4 quarter steps), like a detent.
                stepsSinceTick += count
                if stepsSinceTick >= 4 {
                    stepsSinceTick %= 4
                    tick()
                }
            case .ended:
                break
            }
        }
    }

    func handle(_ event: SwitcherEvent) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                switch event {
                case .open(let forward):
                    AppSwitcherKeys.open(forward: forward)
                    tick()
                case .step(let forward):
                    AppSwitcherKeys.step(forward: forward)
                    tick()
                case .close:
                    AppSwitcherKeys.close()
                }
            }
        }
    }

    private func tick() {
        guard hapticsEnabled else { return }
        Haptics.tick()
    }
}

enum Haptics {
    /// Main thread.
    static func tick() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

enum Log {
    /// Lifecycle messages only: never touches or positions.
    static let app = Logger(subsystem: "io.github.edgeglide", category: "app")
}
