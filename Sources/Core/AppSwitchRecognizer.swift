import Foundation

/// What the app switcher recognizer asks the app to do.
enum SwitcherEvent: Equatable, Sendable {
    /// Open the app switcher (hold ⌘, press Tab) and move one app forward or back.
    case open(forward: Bool)
    /// Move one more app forward or back.
    case step(forward: Bool)
    /// Let go of ⌘: macOS brings the selected app to the front.
    case close
}

/// Thresholds of the three-finger swipe. Millimetres and seconds.
enum SwitchTuning {
    /// When the leading finger is this close to the side of the trackpad, the
    /// switcher keeps moving on its own, so you can reach every app in one swipe.
    static let edgeRepeatZone = 9.0
    /// First automatic step after reaching the side, then one every `repeatInterval`.
    static let repeatDelay = 0.35
    static let repeatInterval = 0.22
    /// Before opening, vertical travel must stay under this fraction of the sideways travel.
    static let maxVerticalRatio = 0.6
    /// Give up when the fingers moved this far vertically (a three-finger drag or scroll).
    static let verticalCancel = 10.0
    /// The three fingers must land within this time of the first one.
    static let landWindow = 0.5
    /// The swipe must start within this time of the third finger landing.
    static let commitTimeout = 1.0
    /// Ignore touches that start this soon after a key press.
    static let typingGuard = 0.4
    static let maxStepsPerFrame = 8
}

/// Turns a horizontal three-finger swipe anywhere on the trackpad into the ⌘Tab app
/// switcher, like on Windows. Lifting a finger picks the selected app.
/// Thread-safe: frames come from the trackpad thread, settings from the main thread.
final class AppSwitchRecognizer: @unchecked Sendable {
    private enum Phase {
        case idle
        case tracking(ids: Set<Int32>, startX: Double, startY: Double, since: Double)
        case active(ids: Set<Int32>, anchorX: Double, lastX: Double, edgeSince: Double?, lastRepeat: Double)
        /// Nothing more until every finger has lifted.
        case finished
    }

    private let lock = NSLock()
    private let environment: GestureEnvironment
    private let output: (SwitcherEvent) -> Void

    private var enabled = false
    /// macOS handles three-finger swipes right now (its own gesture is on and the
    /// front app is full screen): stay out of its way.
    private var systemOwnsSwipe = false
    private var inverted = false
    /// Sideways travel before the switcher opens, then for each next app (mm).
    private var commitDistance = Sensitivity.medium.switcherDistances.open
    private var stepDistance = Sensitivity.medium.switcherDistances.step
    private var size = TrackpadSize.fallback
    private var phase = Phase.idle
    private var firstLandAt: Double?

    init(environment: GestureEnvironment, output: @escaping (SwitcherEvent) -> Void) {
        self.environment = environment
        self.output = output
    }

    /// `inverted`: swiping left moves forward instead of right.
    func configure(enabled newEnabled: Bool, inverted newInverted: Bool, sensitivity: Sensitivity = .medium) {
        lock.lock(); defer { lock.unlock() }
        (commitDistance, stepDistance) = sensitivity.switcherDistances
        enabled = newEnabled
        inverted = newInverted
        if !enabled { finish() }
    }

    func setSystemOwnsSwipe(_ owns: Bool) {
        lock.lock(); defer { lock.unlock() }
        systemOwnsSwipe = owns
    }

    func setTrackpadSize(_ newSize: TrackpadSize) {
        lock.lock(); defer { lock.unlock() }
        size = newSize
    }

    /// True while ⌘ is held for the switcher.
    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        if case .active = phase { return true }
        return false
    }

    /// Closes the switcher if it is open and forgets the current touch.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        if case .active = phase { output(.close) }
        phase = .idle
        firstLandAt = nil
    }

    func process(_ touches: [Touch], at time: Double) {
        lock.lock(); defer { lock.unlock() }
        guard time.isFinite, touches.count <= Tuning.maxContacts else { return }

        let down = touches.filter { $0.isDown && $0.isValid }
        if down.isEmpty {
            if case .active = phase { output(.close) }
            phase = .idle
            firstLandAt = nil
            return
        }
        let firstLand = firstLandAt ?? time
        firstLandAt = firstLand
        guard enabled else { finish(); return }

        let ids = Set(down.map(\.id))
        let n = Double(down.count)
        let x = down.reduce(0) { $0 + Double($1.x) } / n * size.width
        let y = down.reduce(0) { $0 + Double($1.y) } / n * size.height

        switch phase {
        case .finished:
            return

        case .idle:
            if down.count > 3 { phase = .finished; return }
            guard down.count == 3 else { return }
            guard !systemOwnsSwipe,
                  time - firstLand <= SwitchTuning.landWindow,
                  !environment.isMouseButtonDown(),
                  environment.secondsSinceKeyDown() >= SwitchTuning.typingGuard else {
                phase = .finished
                return
            }
            phase = .tracking(ids: ids, startX: x, startY: y, since: time)

        case .tracking(let trackedIDs, let startX, let startY, let since):
            guard ids == trackedIDs else { phase = .finished; return }
            let dx = x - startX, dy = y - startY
            if abs(dy) > SwitchTuning.verticalCancel && abs(dy) > abs(dx) {
                phase = .finished
            } else if abs(dx) >= commitDistance && abs(dy) <= SwitchTuning.maxVerticalRatio * abs(dx) {
                output(.open(forward: (dx > 0) != inverted))
                phase = .active(ids: ids, anchorX: x, lastX: x, edgeSince: nil, lastRepeat: 0)
            } else if time - since > SwitchTuning.commitTimeout {
                phase = .finished
            }

        case .active(let activeIDs, var anchorX, let lastX, var edgeSince, var lastRepeat):
            // Lifting the fingers picks the selected app. Down to one finger counts as
            // lifted; while two or more stay down, a finger the trackpad loses for a
            // moment (or a palm) doesn't close the switcher.
            guard down.count >= 2 else { finish(); return }
            if ids != activeIDs {
                // The centre point jumps when the set of fingers changes: move the
                // anchor with it so no app is skipped.
                anchorX += x - lastX
            }
            var sent = 0
            while x - anchorX >= stepDistance && sent < SwitchTuning.maxStepsPerFrame {
                output(.step(forward: !inverted))
                anchorX += stepDistance
                sent += 1
            }
            while anchorX - x >= stepDistance && sent < SwitchTuning.maxStepsPerFrame {
                output(.step(forward: inverted))
                anchorX -= stepDistance
                sent += 1
            }
            // Leading finger at the side of the trackpad: keep going in that direction.
            let xs = down.map { Double($0.x) * size.width }
            let atRight = (xs.max() ?? 0) >= size.width - SwitchTuning.edgeRepeatZone
            let atLeft = (xs.min() ?? size.width) <= SwitchTuning.edgeRepeatZone
            if atRight != atLeft {
                let since = edgeSince ?? time
                edgeSince = since
                let due = lastRepeat > since ? lastRepeat + SwitchTuning.repeatInterval : since + SwitchTuning.repeatDelay
                if time >= due && sent == 0 {
                    output(.step(forward: atRight != inverted))
                    lastRepeat = time
                }
            } else {
                edgeSince = nil
            }
            phase = .active(ids: ids, anchorX: anchorX, lastX: x, edgeSince: edgeSince, lastRepeat: lastRepeat)
        }
    }

    /// Call with the lock held.
    private func finish() {
        if case .active = phase { output(.close) }
        phase = .finished
    }
}
