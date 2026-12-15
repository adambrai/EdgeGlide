import Foundation

/// Keeps the cursor still and swallows trackpad scrolling while a touch might be,
/// or is, an edge gesture. Implemented by InputGate in the app and by a fake in the tests.
/// Called from the trackpad thread.
protocol InputGateControl: AnyObject {
    /// True when input events can be watched and blocked (the event tap is running).
    var isActive: Bool { get }
    /// Keep the cursor where it is and, if `blockScroll`, swallow trackpad scrolling.
    /// Resets the activity counters.
    func hold(blockScroll: Bool)
    /// Stop holding. `replayPointer` moves the cursor by the motion that was held back
    /// (the touch was not a gesture after all). `blockMomentum` swallows the momentum
    /// scrolling that macOS sends after a two-finger swipe.
    func release(replayPointer: Bool, blockMomentum: Bool)
    /// Pointer moves and scroll events macOS produced since the last hold().
    func activitySinceHold() -> (pointer: Int, scroll: Int)
}

/// What the engine needs to know about the rest of the system.
protocol GestureEnvironment: AnyObject {
    func isMouseButtonDown() -> Bool
    /// Seconds since the last key press on any keyboard.
    func secondsSinceKeyDown() -> Double
}

/// Thresholds of the detector. Distances in millimetres, times in seconds.
enum Tuning {
    /// Travel along the edge before a gesture is recognized.
    static let commitDistance = 4.0
    /// When recognized, sideways travel must be at most this fraction of the
    /// travel along the edge (about 27°).
    static let maxSidewaysRatio = 0.5
    /// Cancel when sideways travel exceeds both this and the travel along the edge.
    static let sidewaysCancel = 3.0
    /// Cancel when the fingers went this far without moving straight along the edge.
    static let maxTravelBeforeCommit = 14.0
    /// Before recognition, the finger nearest the edge may drift this far past the edge zone.
    static let wanderAllowance = 6.0
    /// A touch must become a gesture within this time (a resting finger never does).
    static let commitTimeout = 0.9
    /// Two fingers must land within this time of each other.
    static let pairWindow = 0.3
    /// While waiting for a second finger, the first one may move at most this much.
    static let pairMaxMove = 3.0
    /// Two fingers: the finger nearest the edge may be this much past the edge zone…
    static let outerSlack = 2.0
    /// …and the other finger must be within the edge zone plus this distance.
    static let innerReach = 30.0
    /// Two fingers: cancel when the distance between them changes this much (pinch).
    static let pinchTolerance = 6.0
    /// Two fingers: once one has moved 2 mm along the edge, both must move the same
    /// way, the slower at least this fraction of the faster.
    static let minFingerAgreement = 0.35
    /// Ignore touches that start this soon after a key press (palms while typing).
    static let typingGuard = 0.4
    /// Acceleration: no boost below the low speed, full boost above the high speed (mm/s).
    static let accelLowSpeed = 40.0
    static let accelHighSpeed = 250.0
    static let accelMaxGain = 3.0
    /// Safety cap on the steps sent for one trackpad frame.
    static let maxStepsPerFrame = 16
    /// Frames with more contacts than this are treated as garbage.
    static let maxContacts = 32
}

/// Turns raw trackpad touches into edge gestures.
///
/// A touch becomes a gesture only when every condition holds:
/// - it starts on an empty trackpad, not right after typing, with no click held;
/// - the finger(s) land in an edge zone set up for that number of fingers
///   (two fingers: both land within `pairWindow` of each other);
/// - within `commitTimeout`, the finger(s) travel `commitDistance` along the edge,
///   in a straight line, without leaving the edge zone, without pinching;
/// - macOS itself saw a real finger move (pointer or scroll events), which reuses
///   its palm rejection.
/// Anything else cancels, and the cursor gets back the motion that was held.
/// Thread-safe: every entry point takes `lock` (frames arrive on the trackpad thread,
/// settings and resets come from the main thread).
final class GestureEngine: @unchecked Sendable {
    private struct Point {
        var x: Double
        var y: Double
        static func - (a: Point, b: Point) -> Point { Point(x: a.x - b.x, y: a.y - b.y) }
    }

    private struct Contact {
        let start: Point
        var position: Point
        let landedAt: Double
    }

    private struct Candidate {
        let fingers: FingerCount
        let ids: [Int32]
        let edges: [Edge]
        let start: Point
        let fingerStarts: [Point]
        let spread: Double
        let startedAt: Double
    }

    private struct Active {
        let edge: Edge
        let config: EdgeConfig
        var ids: [Int32]
        /// How many fingers the swipe started with.
        let wanted: Int
        var last: Point
        var lastTime: Double
        var speed: Double
        var accumulator: Double
    }

    private enum Phase {
        /// The touch may still become a gesture.
        case idle
        case candidate(Candidate)
        case active(Active)
        /// Nothing more until every finger has lifted.
        case finished
    }

    private let lock = NSLock()
    private let gate: InputGateControl
    private let environment: GestureEnvironment
    private let output: (GestureEvent) -> Void

    private var settings = EngineSettings.defaults
    private var enabled = true
    private var size = TrackpadSize.fallback

    private var contacts: [Int32: Contact] = [:]
    /// Contacts seen near the surface but not touching yet (states 1–3) in the last frame.
    private var approaching: Set<Int32> = []
    /// Fingers that landed since the trackpad was last empty.
    private var landedThisTouch = 0
    private var phase = Phase.idle
    private var holding = false
    private var holdingTwoFingers = false

    init(gate: InputGateControl, environment: GestureEnvironment, output: @escaping (GestureEvent) -> Void) {
        self.gate = gate
        self.environment = environment
        self.output = output
    }

    // MARK: - Configuration (any thread)

    func configure(_ newSettings: EngineSettings, enabled newEnabled: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard newSettings != settings || newEnabled != enabled else { return }
        settings = newSettings
        enabled = newEnabled
        abandonTouch()
    }

    func setTrackpadSize(_ newSize: TrackpadSize) {
        lock.lock(); defer { lock.unlock() }
        guard newSize != size else { return }
        size = newSize
        abandonTouch()
    }

    /// Forgets everything and gives the cursor back (sleep, trackpad restarted,
    /// frames stopped). A touch already on the trackpad will not start a gesture.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        if case .active = phase { output(.ended) }
        release(replay: false, momentum: false)
        contacts = [:]
        approaching = []
        landedThisTouch = 0
        phase = .idle
    }

    /// True while the engine holds the cursor or scrolling (for the watchdog).
    var isHolding: Bool {
        lock.lock(); defer { lock.unlock() }
        return holding
    }

    // MARK: - Frames (trackpad thread)

    func process(_ touches: [Touch], at time: Double) {
        lock.lock(); defer { lock.unlock() }
        guard time.isFinite, touches.count <= Tuning.maxContacts else { return }

        var current: [Int32: Contact] = [:]
        var landed: [Int32] = []
        var lateArrival = false
        var nowApproaching: Set<Int32> = []
        for t in touches where t.isValid {
            guard t.isDown else {
                if (1...3).contains(t.state) { nowApproaching.insert(t.id) }
                continue
            }
            let p = point(t)
            if var c = contacts[t.id] {
                c.position = p
                current[t.id] = c
            } else {
                current[t.id] = Contact(start: p, position: p, landedAt: time)
                landed.append(t.id)
                // A finger first seen already "touching" (state 5), without having been
                // seen approaching, landed while we were not watching (after a reset):
                // it must not start a gesture.
                if t.state != 4 && !approaching.contains(t.id) { lateArrival = true }
            }
        }
        approaching = nowApproaching
        let lifted = contacts.keys.filter { current[$0] == nil }
        contacts = current

        if contacts.isEmpty {
            endTouch()
            return
        }

        if landedThisTouch == 0 {
            // First finger(s) of a new touch.
            phase = .idle
            if !enabled || lateArrival || environment.isMouseButtonDown()
                || environment.secondsSinceKeyDown() < Tuning.typingGuard {
                phase = .finished
            }
        } else if lateArrival, case .idle = phase {
            phase = .finished
        }
        landedThisTouch += landed.count

        switch phase {
        case .finished:
            return
        case .idle:
            startIfPossible(landed: landed, time: time)
        case .candidate(let c):
            updateCandidate(c, landed: landed, lifted: lifted, time: time)
        case .active(var a):
            // The swipe keeps going until every finger has lifted. If the trackpad
            // loses one of the fingers for a moment (light touch, fast swipe), follow
            // the ones still down, or a finger that comes back near the edge.
            if followFingers(&a, time: time) {
                advance(&a, time: time)
            }
            phase = .active(a)
        }
    }

    // MARK: - Starting

    private func startIfPossible(landed: [Int32], time: Double) {
        switch contacts.count {
        case 1:
            let (id, c) = contacts.first!
            if landed.contains(id) {
                let edges = edges(oneFinger: c.position)
                if !edges.isEmpty {
                    begin(.one, ids: [id], edges: edges, time: time)
                } else if !hasTwoFingerEdges {
                    phase = .finished
                }
                // Otherwise wait: a second finger may join for a two-finger gesture.
            } else if time - c.landedAt > Tuning.pairWindow || distance(c.position, c.start) > Tuning.pairMaxMove {
                phase = .finished
            }
        case 2:
            if !beginTwoFinger(time: time) { phase = .finished }
        default:
            phase = .finished
        }
    }

    /// Starts a two-finger candidate if the two fingers on the trackpad qualify.
    private func beginTwoFinger(time: Double) -> Bool {
        guard landedThisTouch == 2, contacts.count == 2 else { return false }
        let ids = contacts.keys.sorted()
        let a = contacts[ids[0]]!, b = contacts[ids[1]]!
        guard abs(a.landedAt - b.landedAt) <= Tuning.pairWindow,
              distance(a.position, a.start) <= Tuning.pairMaxMove,
              distance(b.position, b.start) <= Tuning.pairMaxMove else { return false }
        let edges = edges(twoFingers: a.position, b.position)
        guard !edges.isEmpty else { return false }
        begin(.two, ids: ids, edges: edges, time: time)
        return true
    }

    private func begin(_ fingers: FingerCount, ids: [Int32], edges: [Edge], time: Double) {
        let points = ids.map { contacts[$0]!.position }
        phase = .candidate(Candidate(
            fingers: fingers, ids: ids, edges: edges,
            start: centroid(points), fingerStarts: points,
            spread: points.count == 2 ? distance(points[0], points[1]) : 0,
            startedAt: time))
        gate.hold(blockScroll: fingers == .two)
        holding = true
        holdingTwoFingers = holdingTwoFingers || fingers == .two
    }

    // MARK: - Deciding

    private func updateCandidate(_ c: Candidate, landed: [Int32], lifted: [Int32], time: Double) {
        if !landed.isEmpty {
            // One finger at the edge, then a second one: maybe a two-finger gesture.
            if c.fingers == .one, beginTwoFinger(time: time) { return }
            cancel()
            return
        }
        guard !c.ids.contains(where: lifted.contains),
              time - c.startedAt <= Tuning.commitTimeout,
              !environment.isMouseButtonDown() else {
            cancel()
            return
        }

        let fingers = c.ids.compactMap { contacts[$0]?.position }
        guard fingers.count == c.ids.count else { cancel(); return }
        let move = centroid(fingers) - c.start

        if c.fingers == .two, abs(distance(fingers[0], fingers[1]) - c.spread) > Tuning.pinchTolerance {
            cancel()
            return
        }

        var alive = false
        for edge in c.edges {
            let along = alongComponent(move, edge)
            let sideways = abs(sidewaysComponent(move, edge))
            let nearest = fingers.map { distanceToEdge($0, edge) }.min() ?? .infinity
            guard nearest <= settings.edgeSize.band + Tuning.wanderAllowance,
                  sideways <= max(Tuning.sidewaysCancel, abs(along)),
                  hypot(along, sideways) <= Tuning.maxTravelBeforeCommit
                    || sideways <= Tuning.maxSidewaysRatio * abs(along),
                  c.fingers == .one || fingersAgree(fingers, starts: c.fingerStarts, edge: edge)
            else { continue }
            alive = true

            if abs(along) >= Tuning.commitDistance,
               sideways <= Tuning.maxSidewaysRatio * abs(along),
               macOSSawMotion(c.fingers) {
                commit(c, edge: edge, along: along, at: centroid(fingers), time: time)
                return
            }
        }
        if !alive { cancel() }
    }

    /// Both fingers move the same way along the edge (not a pinch or a rotation).
    private func fingersAgree(_ fingers: [Point], starts: [Point], edge: Edge) -> Bool {
        let a = alongComponent(fingers[0] - starts[0], edge)
        let b = alongComponent(fingers[1] - starts[1], edge)
        let larger = max(abs(a), abs(b))
        guard larger >= 2 else { return true }
        return (a > 0) == (b > 0) && min(abs(a), abs(b)) >= Tuning.minFingerAgreement * larger
    }

    /// macOS turned this touch into pointer motion (one finger) or scrolling (two
    /// fingers): it is a real finger, not a resting palm. Skipped when events can't be watched.
    private func macOSSawMotion(_ fingers: FingerCount) -> Bool {
        guard gate.isActive else { return true }
        let seen = gate.activitySinceHold()
        return fingers == .one ? seen.pointer > 0 : seen.scroll > 0
    }

    private func commit(_ c: Candidate, edge: Edge, along: Double, at point: Point, time: Double) {
        let config = settings.config(for: edge)
        var a = Active(edge: edge, config: config, ids: c.ids, wanted: c.ids.count, last: point, lastTime: time,
                       speed: 0, accumulator: along)
        output(.began(edge, config.action))
        emitSteps(&a)
        phase = .active(a)
    }

    // MARK: - Running

    private func advance(_ a: inout Active, time: Double) {
        let fingers = a.ids.compactMap { contacts[$0]?.position }
        guard !fingers.isEmpty, fingers.count == a.ids.count else { return }
        let p = centroid(fingers)
        let delta = alongComponent(p - a.last, a.edge)
        let dt = time - a.lastTime
        if dt > 0 {
            let instant = abs(delta) / dt
            a.speed = a.speed == 0 ? instant : 0.6 * a.speed + 0.4 * instant
        }
        a.accumulator += delta * (settings.acceleration ? gain(forSpeed: a.speed) : 1)
        a.last = p
        a.lastTime = time
        emitSteps(&a)
    }

    /// Keeps `a.ids` pointing at fingers that are on the trackpad. Returns false when
    /// the set changed: the position is taken again from there, so nothing jumps.
    private func followFingers(_ a: inout Active, time: Double) -> Bool {
        let wanted = a.wanted
        var ids = a.ids.filter { contacts[$0] != nil }
        if ids.count < wanted {
            let reach = settings.edgeSize.band + Tuning.innerReach
            let others = contacts
                .filter { !ids.contains($0.key) && distanceToEdge($0.value.position, a.edge) <= reach }
                .sorted { distanceToEdge($0.value.position, a.edge) < distanceToEdge($1.value.position, a.edge) }
                .map(\.key)
            ids += others.prefix(wanted - ids.count)
        }
        guard Set(ids) != Set(a.ids) else { return true }
        a.ids = ids
        if !ids.isEmpty {
            a.last = centroid(ids.compactMap { contacts[$0]?.position })
            a.lastTime = time
        }
        return false
    }

    private func gain(forSpeed speed: Double) -> Double {
        guard speed.isFinite, speed > Tuning.accelLowSpeed else { return 1 }
        let t = min(1, (speed - Tuning.accelLowSpeed) / (Tuning.accelHighSpeed - Tuning.accelLowSpeed))
        return 1 + (Tuning.accelMaxGain - 1) * t
    }

    private func emitSteps(_ a: inout Active) {
        let step = settings.sensitivity.millimetresPerStep
        guard a.accumulator.isFinite else { a.accumulator = 0; return }
        let whole = (abs(a.accumulator) / step).rounded(.down)
        guard whole >= 1 else { return }
        let forward = a.accumulator > 0
        a.accumulator -= (forward ? 1 : -1) * whole * step
        let count = Int(min(whole, Double(Tuning.maxStepsPerFrame)))
        guard a.config.action != .none else { return }
        output(.steps(a.config.action, up: forward != a.config.inverted, count: count))
    }

    // MARK: - Ending

    private func endTouch() {
        switch phase {
        case .candidate:
            release(replay: true, momentum: false)
        case .active:
            output(.ended)
            release(replay: false, momentum: holdingTwoFingers)
        case .idle, .finished:
            release(replay: false, momentum: holdingTwoFingers)
        }
        phase = .idle
        landedThisTouch = 0
        holdingTwoFingers = false
    }

    /// Not a gesture: give the cursor its held motion back and ignore the rest of this touch.
    private func cancel() {
        release(replay: true, momentum: false)
        holdingTwoFingers = false
        phase = .finished
    }

    /// Settings changed in the middle of a touch: stop cleanly.
    private func abandonTouch() {
        if case .active = phase { output(.ended) }
        release(replay: false, momentum: false)
        phase = contacts.isEmpty ? .idle : .finished
    }

    private func release(replay: Bool, momentum: Bool) {
        guard holding else { return }
        gate.release(replayPointer: replay, blockMomentum: momentum)
        holding = false
    }

    // MARK: - Geometry (millimetres, y pointing up)

    private func point(_ t: Touch) -> Point {
        Point(x: Double(t.x) * size.width, y: Double(t.y) * size.height)
    }

    private func distance(_ a: Point, _ b: Point) -> Double { hypot(a.x - b.x, a.y - b.y) }

    private func centroid(_ points: [Point]) -> Point {
        let n = Double(max(points.count, 1))
        return Point(x: points.reduce(0) { $0 + $1.x } / n, y: points.reduce(0) { $0 + $1.y } / n)
    }

    private func distanceToEdge(_ p: Point, _ edge: Edge) -> Double {
        switch edge {
        case .right: return size.width - p.x
        case .left: return p.x
        case .top: return size.height - p.y
        case .bottom: return p.y
        }
    }

    private func alongComponent(_ v: Point, _ edge: Edge) -> Double { edge.swipesVertically ? v.y : v.x }
    private func sidewaysComponent(_ v: Point, _ edge: Edge) -> Double { edge.swipesVertically ? v.x : v.y }

    private var hasTwoFingerEdges: Bool {
        Edge.allCases.contains { settings.config(for: $0).fingers == .two && settings.config(for: $0).action != .none }
    }

    private func edges(oneFinger p: Point) -> [Edge] {
        Edge.allCases.filter { edge in
            let cfg = settings.config(for: edge)
            return cfg.action != .none && cfg.fingers == .one && distanceToEdge(p, edge) <= settings.edgeSize.band
        }
    }

    private func edges(twoFingers a: Point, _ b: Point) -> [Edge] {
        Edge.allCases.filter { edge in
            let cfg = settings.config(for: edge)
            guard cfg.action != .none, cfg.fingers == .two else { return false }
            let da = distanceToEdge(a, edge), db = distanceToEdge(b, edge)
            return min(da, db) <= settings.edgeSize.band + Tuning.outerSlack
                && max(da, db) <= settings.edgeSize.band + Tuning.innerReach
        }
    }
}
