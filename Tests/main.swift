import Foundation

// Tests for the gesture engine, with fake fingers.
// Built and run by build.sh before the app is assembled: a failure stops the build.

// MARK: - Fakes

final class FakeGate: InputGateControl {
    var isActive = true
    var held = false
    var scrollBlocked = false
    var pointer = 0
    var scroll = 0
    var holds = 0
    var releases: [(replay: Bool, momentum: Bool)] = []

    func hold(blockScroll: Bool) {
        held = true
        scrollBlocked = blockScroll
        pointer = 0
        scroll = 0
        holds += 1
    }

    func release(replayPointer: Bool, blockMomentum: Bool) {
        held = false
        scrollBlocked = false
        releases.append((replayPointer, blockMomentum))
    }

    func activitySinceHold() -> (pointer: Int, scroll: Int) { (pointer, scroll) }
}

final class FakeEnvironment: GestureEnvironment {
    var buttonDown = false
    var sinceKey = 100.0
    func isMouseButtonDown() -> Bool { buttonDown }
    func secondsSinceKeyDown() -> Double { sinceKey }
}

/// A finger that lands at `land`, moves in a straight line from `from` to `to`
/// between `moveStart` and `moveEnd`, and lifts at `lift`. Millimetres, y up.
struct Finger {
    var id: Int32
    var from: (Double, Double)
    var to: (Double, Double)
    var land = 0.0
    var moveStart = 0.05
    var moveEnd = 0.45
    var lift = 0.6
    var firstState: Int32 = 4

    func position(at t: Double) -> (Double, Double) {
        let k: Double
        if t <= moveStart { k = 0 } else if t >= moveEnd { k = 1 } else { k = (t - moveStart) / (moveEnd - moveStart) }
        return (from.0 + (to.0 - from.0) * k, from.1 + (to.1 - from.1) * k)
    }
}

struct Result {
    var events: [GestureEvent] = []
    var gate = FakeGate()

    var began: [Edge] { events.compactMap { if case .began(let e, _) = $0 { return e } else { return nil } } }
    var endedCount: Int { events.filter { $0 == .ended }.count }
    func steps(_ action: EdgeAction, up: Bool) -> Int {
        events.reduce(0) { sum, e in
            if case .steps(let a, let u, let n) = e, a == action, u == up { return sum + n }
            return sum
        }
    }
    var totalSteps: Int {
        events.reduce(0) { sum, e in if case .steps(_, _, let n) = e { return sum + n } else { return sum } }
    }
    var fired: Bool { totalSteps > 0 || !began.isEmpty }
}

struct Run {
    var settings = EngineSettings.defaults
    var enabled = true
    var size = TrackpadSize(width: 122, height: 74)
    var env = FakeEnvironment()
    var gateActive = true
    /// Simulate macOS turning finger motion into pointer moves / scrolls.
    var macOSSeesMotion = true
    var frameInterval = 0.008
    /// Optional hook called before each frame (time) — to change the environment mid-touch.
    var beforeFrame: ((Double, GestureEngine, FakeEnvironment) -> Void)? = nil

    func run(_ fingers: [Finger]) -> Result {
        var result = Result()
        let gate = result.gate
        gate.isActive = gateActive
        var events: [GestureEvent] = []
        let engine = GestureEngine(gate: gate, environment: env) { events.append($0) }
        engine.setTrackpadSize(size)
        engine.configure(settings, enabled: enabled)

        let end = (fingers.map(\.lift).max() ?? 0) + 0.05
        // Keyed by the finger's index, so two fingers may reuse the same contact id
        // one after the other, like the real trackpad does.
        var seen = Set<Int>()
        var last: [Int: (Double, Double)] = [:]
        var t = 0.0
        while t <= end {
            beforeFrame?(t, engine, env)
            var touches: [Touch] = []
            var moved = false
            for (i, f) in fingers.enumerated() where t >= f.land && t < f.lift {
                let p = f.position(at: t)
                let state: Int32 = seen.contains(i) ? 5 : f.firstState
                seen.insert(i)
                touches.append(Touch(id: f.id, state: state,
                                     x: Float(p.0 / size.width), y: Float(p.1 / size.height)))
                if let l = last[i], hypot(l.0 - p.0, l.1 - p.1) > 0.01 { moved = true }
                last[i] = p
            }
            // What macOS would do with this frame: one moving finger moves the pointer,
            // two moving fingers scroll.
            if macOSSeesMotion && moved && gate.held {
                if touches.count == 1 { gate.pointer += 1 }
                if touches.count == 2 { gate.scroll += 1 }
            }
            engine.process(touches, at: t)
            t += frameInterval
        }
        engine.process([], at: t)
        result.events = events
        return result
    }
}

// MARK: - Tiny test runner

var failures = 0
var passes = 0

@MainActor
func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    if condition {
        passes += 1
    } else {
        failures += 1
        print("FAIL: \(name) \(detail())")
    }
}

func settings(allFingers fingers: FingerCount, _ change: ((inout EngineSettings) -> Void)? = nil) -> EngineSettings {
    var s = EngineSettings.defaults
    for e in Edge.allCases { s.edges[e]!.fingers = fingers }
    change?(&s)
    return s
}

let W = 122.0, H = 74.0

// Two fingers side by side near the right edge, sliding up by `dy`.
func rightPair(dy: Double, y: Double = 20, outer: Double = 5, inner: Double = 24,
               moveStart: Double = 0.05, moveEnd: Double = 0.45, lift: Double = 0.6) -> [Finger] {
    [Finger(id: 1, from: (W - outer, y), to: (W - outer, y + dy), moveStart: moveStart, moveEnd: moveEnd, lift: lift),
     Finger(id: 2, from: (W - inner, y + 3), to: (W - inner, y + 3 + dy), moveStart: moveStart, moveEnd: moveEnd, lift: lift)]
}

// MARK: - Two-finger mode (default settings)

do {
    let r = Run().run(rightPair(dy: 30))
    check("2F right up fires volume up", r.began == [.right] && r.steps(.volume, up: true) > 15 && r.steps(.volume, up: false) == 0,
          "\(r.events)")
    check("2F right up blocks scroll while held", r.gate.holds >= 1)
    check("2F right up: released once, no replay, momentum blocked",
          r.gate.releases.count == 1 && r.gate.releases[0].replay == false && r.gate.releases[0].momentum == true,
          "\(r.gate.releases)")
    check("2F right up ends once", r.endedCount == 1)
}
do {
    let r = Run().run(rightPair(dy: -30, y: 50))
    check("2F right down fires volume down", r.steps(.volume, up: false) > 15 && r.steps(.volume, up: true) == 0, "\(r.events)")
}
do {
    let f = [Finger(id: 1, from: (5, 20), to: (5, 50)), Finger(id: 2, from: (24, 23), to: (24, 53))]
    let r = Run().run(f)
    check("2F left up fires display brightness up", r.began == [.left] && r.steps(.displayBrightness, up: true) > 15, "\(r.events)")
}
do {
    let f = [Finger(id: 1, from: (40, H - 5), to: (70, H - 5)), Finger(id: 2, from: (58, H - 8), to: (88, H - 8))]
    let r = Run().run(f)
    check("2F top right fires keyboard up", r.began == [.top] && r.steps(.keyboardBrightness, up: true) > 15, "\(r.events)")
    let back = Run().run(f.map { var g = $0; swap(&g.from, &g.to); return g })
    check("2F top left fires keyboard down", back.steps(.keyboardBrightness, up: false) > 15, "\(back.events)")
}
do {
    let f = [Finger(id: 1, from: (50, 20), to: (50, 50)), Finger(id: 2, from: (70, 22), to: (70, 52))]
    let r = Run().run(f)
    check("2F scroll in the middle does nothing", !r.fired && r.gate.holds == 0, "\(r.events)")
}
do {
    let f = [Finger(id: 1, from: (W - 30, 20), to: (W - 30, 50)), Finger(id: 2, from: (W - 50, 22), to: (W - 50, 52))]
    let r = Run().run(f)
    check("2F scroll on the right half (not at the edge) does nothing", !r.fired && r.gate.holds == 0, "\(r.events)")
}
do {
    let r = Run().run([Finger(id: 1, from: (W - 5, 20), to: (W - 5, 50))])
    check("1 finger at right edge in 2-finger mode does nothing", !r.fired && r.gate.holds == 0, "\(r.events)")
}
do {
    let f = [Finger(id: 1, from: (W - 5, 20), to: (W - 5, 50)), Finger(id: 2, from: (W - 52, 22), to: (W - 52, 52))]
    let r = Run().run(f)
    check("2F with inner finger too far from the edge does nothing", !r.fired, "\(r.events)")
}
do {
    var f = rightPair(dy: 30)
    f[1].land = 0.5; f[1].moveStart = 0.55; f[1].moveEnd = 0.9; f[1].lift = 1.0
    f[0].moveStart = 0.55; f[0].moveEnd = 0.9; f[0].lift = 1.0
    let r = Run().run(f)
    check("2F landing 0.5 s apart does nothing", !r.fired, "\(r.events)")
}
do {
    let f = [Finger(id: 1, from: (W - 6, 30), to: (W - 6, 12)), Finger(id: 2, from: (W - 14, 40), to: (W - 14, 60))]
    let r = Run().run(f)
    check("2F pinch at the edge does nothing", !r.fired, "\(r.events)")
}
do {
    let f = [Finger(id: 1, from: (W - 5, 30), to: (W - 5, 45)), Finger(id: 2, from: (W - 24, 40), to: (W - 24, 37))]
    let r = Run().run(f)
    check("2F fingers moving opposite ways does nothing", !r.fired, "\(r.events)")
}
do {
    var f = rightPair(dy: 40, moveEnd: 0.8, lift: 1.0)
    f.append(Finger(id: 3, from: (60, 30), to: (60, 30), land: 0.4, moveStart: 0.4, moveEnd: 0.4, lift: 1.0))
    var stepsAfter = 0
    var landedThird = false
    var events: [GestureEvent] = []
    let r = Run().run(f)
    events = r.events
    if let endIndex = events.firstIndex(of: .ended) {
        stepsAfter = events[(endIndex + 1)...].reduce(0) { s, e in if case .steps(_, _, let n) = e { return s + n } else { return s } }
        landedThird = true
    }
    check("2F third finger ends the gesture", landedThird && r.endedCount == 1 && stepsAfter == 0 && r.steps(.volume, up: true) > 5, "\(events)")
}
do {
    var f = rightPair(dy: 40, moveEnd: 0.8, lift: 1.0)
    f[1].lift = 0.4
    let r = Run().run(f)
    let endIndex = r.events.firstIndex(of: .ended) ?? r.events.count
    let after = r.events[endIndex...].reduce(0) { s, e in if case .steps(_, _, let n) = e { return s + n } else { return s } }
    check("2F one finger lifts mid-gesture: no more steps", r.endedCount == 1 && after == 0, "\(r.events)")
    check("2F one finger lifts mid-gesture: cursor released only at the end", r.gate.releases.count == 1, "\(r.gate.releases)")
}
do {
    var run = Run(); run.macOSSeesMotion = false
    let r = run.run(rightPair(dy: 30))
    check("2F without macOS scroll (palm) does nothing", !r.fired, "\(r.events)")
    check("2F palm: cursor released with replay", r.gate.releases.first?.replay == true, "\(r.gate.releases)")
}
do {
    let run = Run(); run.env.sinceKey = 0.1
    let r = run.run(rightPair(dy: 30))
    check("2F right after typing does nothing", !r.fired && r.gate.holds == 0, "\(r.events)")
}
do {
    let run = Run(); run.env.buttonDown = true
    let r = run.run(rightPair(dy: 30))
    check("2F with click held does nothing", !r.fired, "\(r.events)")
}
do {
    let r = Run().run(rightPair(dy: 30, moveStart: 1.2, moveEnd: 1.6, lift: 1.7))
    check("2F resting 1.2 s before moving does nothing", !r.fired, "\(r.events)")
}
do {
    var run = Run(); run.settings.edges[.right]!.inverted = true
    let r = run.run(rightPair(dy: 30))
    check("2F inverted: swipe up turns volume down", r.steps(.volume, up: false) > 15 && r.steps(.volume, up: true) == 0, "\(r.events)")
}
do {
    var run = Run(); run.settings.edges[.right]!.action = .none
    let r = run.run(rightPair(dy: 30))
    check("2F edge set to Off does nothing", !r.fired, "\(r.events)")
}
do {
    var run = Run(); run.enabled = false
    let r = run.run(rightPair(dy: 30))
    check("Disabled engine does nothing", !r.fired && r.gate.holds == 0, "\(r.events)")
}
do {
    let f = [Finger(id: 1, from: (W - 5, 20), to: (W - 35, 50)), Finger(id: 2, from: (W - 24, 23), to: (W - 54, 53))]
    let r = Run().run(f)
    check("2F diagonal swipe from the edge does nothing", !r.fired, "\(r.events)")
}
do {
    let r = Run().run(rightPair(dy: 2))
    check("2F 2 mm wiggle does nothing", !r.fired, "\(r.events)")
}
do {
    var slow = Run(), fast = Run()
    slow.settings.acceleration = true; fast.settings.acceleration = true
    let s = slow.run(rightPair(dy: 30, moveStart: 0.05, moveEnd: 0.85, lift: 0.95)).steps(.volume, up: true)
    let f = fast.run(rightPair(dy: 30, moveStart: 0.05, moveEnd: 0.13, lift: 0.3)).steps(.volume, up: true)
    check("Acceleration: fast swipe changes more than slow swipe", f > s + 10, "slow \(s) fast \(f)")
    var plain = Run(); plain.settings.acceleration = false
    let p = plain.run(rightPair(dy: 30, moveStart: 0.05, moveEnd: 0.13, lift: 0.3)).steps(.volume, up: true)
    check("No acceleration: 30 mm at 1 mm/step gives about 30 steps", (28...30).contains(p), "got \(p)")
}
do {
    var low = Run(), high = Run()
    low.settings.sensitivity = .low; high.settings.sensitivity = .high
    let l = low.run(rightPair(dy: 30)).steps(.volume, up: true)
    let h = high.run(rightPair(dy: 30)).steps(.volume, up: true)
    check("High sensitivity changes more than low", h > l, "low \(l) high \(h)")
}
do {
    let corner = [Finger(id: 1, from: (W - 5, H - 5), to: (W - 5, H - 35)), Finger(id: 2, from: (W - 20, H - 7), to: (W - 20, H - 37))]
    let r = Run().run(corner)
    check("2F top-right corner moving down picks the right edge", r.began == [.right] && r.steps(.volume, up: false) > 10, "\(r.events)")
    let corner2 = [Finger(id: 1, from: (W - 5, H - 5), to: (W - 40, H - 5)), Finger(id: 2, from: (W - 20, H - 7), to: (W - 55, H - 7))]
    let r2 = Run().run(corner2)
    check("2F top-right corner moving left picks the top edge", r2.began == [.top] && r2.steps(.keyboardBrightness, up: false) > 10, "\(r2.events)")
}

// MARK: - Swipe keeps going while fingers stay down

do {
    let run = Run()
    func pair(lift2: Double) -> [Finger] {
        [Finger(id: 1, from: (W - 5, 15), to: (W - 5, 60), moveEnd: 0.8, lift: 0.9),
         Finger(id: 2, from: (W - 24, 18), to: (W - 24, 63), moveEnd: 0.8, lift: lift2)]
    }
    let full = run.run(pair(lift2: 0.9))
    let oneLifts = run.run(pair(lift2: 0.35))
    check("2F one finger lifting mid-swipe keeps the swipe going",
          oneLifts.totalSteps >= full.totalSteps * 7 / 10 && oneLifts.endedCount == 1,
          "\(oneLifts.totalSteps) vs \(full.totalSteps)")

    // The trackpad loses finger 2 for a moment and reports it again with a new id.
    let y2 = 18 + 45 * (0.33 - 0.05) / 0.75
    let flicker = run.run([
        Finger(id: 1, from: (W - 5, 15), to: (W - 5, 60), moveEnd: 0.8, lift: 0.9),
        Finger(id: 2, from: (W - 24, 18), to: (W - 24, 63), moveEnd: 0.8, lift: 0.3),
        Finger(id: 3, from: (W - 24, y2), to: (W - 24, 63), land: 0.33, moveStart: 0.33, moveEnd: 0.8, lift: 0.9),
    ])
    check("2F finger lost and found again keeps the swipe going",
          flicker.totalSteps >= full.totalSteps * 8 / 10 && flicker.endedCount == 1 && flicker.began.count == 1,
          "\(flicker.totalSteps) vs \(full.totalSteps)")

    // A palm touches the middle of the trackpad during the swipe.
    var withPalm = pair(lift2: 0.9)
    withPalm.append(Finger(id: 9, from: (40, 10), to: (40, 10), land: 0.3, lift: 0.7))
    let palm = run.run(withPalm)
    check("2F palm landing mid-swipe doesn't stop it",
          palm.totalSteps >= full.totalSteps * 9 / 10 && palm.endedCount == 1,
          "\(palm.totalSteps) vs \(full.totalSteps)")
}

// MARK: - One-finger mode

let one = settings(allFingers: .one)
do {
    var run = Run(); run.settings = one
    let r = run.run([Finger(id: 1, from: (W - 4, 20), to: (W - 4, 50))])
    check("1F right up fires volume up", r.began == [.right] && r.steps(.volume, up: true) > 15, "\(r.events)")
    check("1F holds the cursor without blocking scroll, releases without replay",
          r.gate.holds == 1 && r.gate.releases.count == 1 && r.gate.releases[0].replay == false && r.gate.releases[0].momentum == false,
          "\(r.gate.releases)")
}
do {
    var run = Run(); run.settings = one
    let r = run.run([Finger(id: 1, from: (4, 50), to: (4, 20))])
    check("1F left down fires display brightness down", r.steps(.displayBrightness, up: false) > 15, "\(r.events)")
}
do {
    var run = Run(); run.settings = one
    let r = run.run([Finger(id: 1, from: (30, H - 4), to: (70, H - 4))])
    check("1F top right fires keyboard up", r.steps(.keyboardBrightness, up: true) > 15, "\(r.events)")
}
do {
    var run = Run(); run.settings = one
    let r = run.run([Finger(id: 1, from: (60, 30), to: (62, 55))])
    check("1F ordinary pointer move in the middle does nothing", !r.fired && r.gate.holds == 0, "\(r.events)")
}
do {
    var run = Run(); run.settings = one
    let r = run.run([Finger(id: 1, from: (W - 15, 50), to: (W - 15, 20))])
    check("1F pointer move 15 mm from the edge does nothing", !r.fired && r.gate.holds == 0, "\(r.events)")
}
do {
    var run = Run(); run.settings = one
    let r = run.run([Finger(id: 1, from: (W - 4, 40), to: (W - 50, 38))])
    check("1F starting at the edge and moving inward does nothing", !r.fired, "\(r.events)")
    check("1F inward move: cursor gets its motion back", r.gate.releases.first?.replay == true, "\(r.gate.releases)")
}
do {
    var run = Run(); run.settings = one
    let r = run.run([Finger(id: 1, from: (W - 4, 50), to: (W - 30, 20))])
    check("1F diagonal pointer move from the edge does nothing", !r.fired, "\(r.events)")
}
do {
    var run = Run(); run.settings = one
    let r = run.run([Finger(id: 1, from: (W - 4, 20), to: (W - 4, 50), moveStart: 1.2, moveEnd: 1.6, lift: 1.7)])
    check("1F resting finger then moving does nothing", !r.fired, "\(r.events)")
}
do {
    var run = Run(); run.settings = one; run.macOSSeesMotion = false
    let r = run.run([Finger(id: 1, from: (W - 4, 20), to: (W - 4, 50))])
    check("1F without macOS pointer motion (palm) does nothing", !r.fired, "\(r.events)")
}
do {
    var run = Run(); run.settings = one
    let r = run.run([Finger(id: 1, from: (60, 40), to: (70, 40), lift: 0.5),
                     Finger(id: 1, from: (W - 4, 20), to: (W - 4, 50), land: 0.7, moveStart: 0.75, moveEnd: 1.1, lift: 1.2)])
    check("1F reused contact id after a normal touch still fires", r.steps(.volume, up: true) > 15, "\(r.events)")
}
do {
    // Straight up along the edge, then (once recognized) drifting inward: the gesture
    // owns the finger until it lifts, so it keeps working and the cursor stays still.
    var run = Run(); run.settings = one
    run.beforeFrame = nil
    let up = Finger(id: 1, from: (W - 4, 15), to: (W - 4, 45), moveStart: 0.05, moveEnd: 0.3, lift: 0.3)
    let r = run.run([up])
    check("1F straight swipe works", r.steps(.volume, up: true) > 15, "\(r.events)")
}
do {
    var run = Run(); run.settings = one
    let f = [Finger(id: 1, from: (W - 4, 20), to: (W - 4, 50), moveStart: 0.15),
             Finger(id: 2, from: (60, 30), to: (60, 30), land: 0.05, moveStart: 0.05, moveEnd: 0.05)]
    let r = run.run(f)
    check("1F mode: a second finger cancels", !r.fired, "\(r.events)")
}
do {
    var run = Run()
    run.settings = settings(allFingers: .two) { s in s.edges[.right]!.fingers = .one }
    run.frameInterval = 0.008
    let oneLeft = run.run([Finger(id: 1, from: (4, 20), to: (4, 50))])
    check("Mixed: one finger on a two-finger edge does nothing", !oneLeft.fired, "\(oneLeft.events)")
    let twoLeft = run.run([Finger(id: 1, from: (5, 20), to: (5, 50)), Finger(id: 2, from: (24, 23), to: (24, 53))])
    check("Mixed: two fingers on the two-finger edge fire", twoLeft.steps(.displayBrightness, up: true) > 15, "\(twoLeft.events)")
    let oneRight = run.run([Finger(id: 1, from: (W - 4, 20), to: (W - 4, 50))])
    check("Mixed: one finger on the one-finger edge fires", oneRight.steps(.volume, up: true) > 15, "\(oneRight.events)")
}
do {
    var run = Run(); run.settings = one
    var f = Finger(id: 1, from: (W - 4, 20), to: (W - 4, 50)); f.firstState = 5
    let r = run.run([f])
    check("Finger first seen already touching (missed landing) does nothing", !r.fired, "\(r.events)")
}
do {
    // Some trackpads may go from "hovering" (state 3) straight to "touching" (5):
    // that is still a fresh landing.
    var events: [GestureEvent] = []
    let gate = FakeGate()
    gate.pointer = 0
    let engine = GestureEngine(gate: gate, environment: FakeEnvironment()) { events.append($0) }
    engine.configure(settings(allFingers: .one), enabled: true)
    engine.setTrackpadSize(TrackpadSize(width: 122, height: 74))
    engine.process([Touch(id: 3, state: 3, x: Float((122.0 - 4) / 122), y: 0.3)], at: 0)
    var t = 0.01
    var y = 0.3
    while y < 0.7 {
        engine.process([Touch(id: 3, state: 5, x: Float((122.0 - 4) / 122), y: Float(y))], at: t)
        gate.pointer += 1
        y += 0.01; t += 0.01
    }
    engine.process([], at: t)
    let steps = events.reduce(0) { s, e in if case .steps(_, _, let n) = e { return s + n } else { return s } }
    check("Hover (3) then touching (5) counts as a fresh landing", steps > 15, "\(events)")
}
do {
    var events: [GestureEvent] = []
    let gate = FakeGate()
    let engine = GestureEngine(gate: gate, environment: FakeEnvironment()) { events.append($0) }
    engine.process([Touch(id: 1, state: 4, x: .nan, y: 0.5), Touch(id: 2, state: 4, x: 5, y: -3)], at: 0)
    engine.process([Touch(id: 1, state: 5, x: .infinity, y: 0.5)], at: 0.01)
    engine.process(Array(repeating: Touch(id: 9, state: 4, x: 0.99, y: 0.5), count: 40), at: 0.02)
    engine.process([], at: .nan)
    engine.process([], at: 0.03)
    check("Garbage touches are ignored", events.isEmpty && gate.holds == 0, "\(events)")
}
do {
    var run = Run(); run.settings = one; run.gateActive = false; run.macOSSeesMotion = false
    let r = run.run([Finger(id: 1, from: (W - 4, 20), to: (W - 4, 50))])
    check("Without the event tap, gestures still work", r.steps(.volume, up: true) > 15, "\(r.events)")
}
do {
    var run = Run(); run.settings = one; run.size = TrackpadSize(width: 160, height: 100)
    let near = run.run([Finger(id: 1, from: (160 - 8, 30), to: (160 - 8, 60))])
    let far = run.run([Finger(id: 1, from: (160 - 15, 30), to: (160 - 15, 60))])
    check("Large trackpad: 8 mm from the edge fires, 15 mm does not", near.fired && !far.fired, "near \(near.events) far \(far.events)")
}
do {
    var run = Run(); run.settings = one
    run.beforeFrame = { t, engine, _ in if abs(t - 0.3) < 0.004 { engine.reset() } }
    let r = run.run([Finger(id: 1, from: (W - 4, 15), to: (W - 4, 60), moveEnd: 0.6, lift: 0.7)])
    let endIndex = r.events.firstIndex(of: .ended) ?? r.events.count
    let after = r.events[endIndex...].reduce(0) { s, e in if case .steps(_, _, let n) = e { return s + n } else { return s } }
    check("reset() mid-gesture ends it, releases the cursor, and the touch can't restart", r.endedCount == 1 && after == 0 && r.gate.releases.count == 1,
          "\(r.events) \(r.gate.releases)")
}
do {
    var run = Run(); run.settings = one
    var changed = false
    run.beforeFrame = { t, engine, _ in
        if t > 0.3 && !changed { changed = true; engine.configure(settings(allFingers: .two), enabled: true) }
    }
    let r = run.run([Finger(id: 1, from: (W - 4, 15), to: (W - 4, 60), moveEnd: 0.6, lift: 0.7)])
    check("Settings change mid-gesture ends it and releases the cursor", r.endedCount == 1 && r.gate.releases.count == 1 && !r.gate.held,
          "\(r.events)")
}
do {
    var run = Run(); run.settings = one
    run.beforeFrame = { t, _, env in env.buttonDown = t > 0.1 && t < 0.2 }
    let r = run.run([Finger(id: 1, from: (W - 4, 20), to: (W - 4, 50), moveStart: 0.15)])
    check("1F click pressed before recognition cancels", !r.fired, "\(r.events)")
}


// MARK: - Three-finger app switcher

func switcherRun(_ fingers: [Finger], enabled: Bool = true, inverted: Bool = false,
                 env: FakeEnvironment = FakeEnvironment()) -> [SwitcherEvent] {
    var events: [SwitcherEvent] = []
    let size = TrackpadSize(width: W, height: H)
    let r = AppSwitchRecognizer(environment: env) { events.append($0) }
    r.setTrackpadSize(size)
    r.configure(enabled: enabled, inverted: inverted)
    let end = (fingers.map(\.lift).max() ?? 0) + 0.05
    var seen = Set<Int>()
    var t = 0.0
    while t <= end {
        var touches: [Touch] = []
        for (i, f) in fingers.enumerated() where t >= f.land && t < f.lift {
            let p = f.position(at: t)
            touches.append(Touch(id: f.id, state: seen.contains(i) ? 5 : 4,
                                 x: Float(p.0 / size.width), y: Float(p.1 / size.height)))
            seen.insert(i)
        }
        r.process(touches, at: t)
        t += 0.008
    }
    r.process([], at: t)
    return events
}

/// Three fingers in the middle of the trackpad, moving by (dx, dy).
func trio(dx: Double, dy: Double = 0, lifts: [Double] = [0.6, 0.6, 0.6], lands: [Double] = [0, 0.02, 0.04]) -> [Finger] {
    (0..<3).map { i in
        let x = 45 + Double(i) * 15, y = 35 + Double(i % 2) * 4
        return Finger(id: Int32(i + 1), from: (x, y), to: (x + dx, y + dy), land: lands[i], lift: lifts[i])
    }
}

func opens(_ e: [SwitcherEvent]) -> [Bool] { e.compactMap { if case .open(let f) = $0 { return f } else { return nil } } }
func stepsOf(_ e: [SwitcherEvent]) -> [Bool] { e.compactMap { if case .step(let f) = $0 { return f } else { return nil } } }
func closes(_ e: [SwitcherEvent]) -> Int { e.filter { $0 == .close }.count }

do {
    let e = switcherRun(trio(dx: 30))
    check("3F swipe right opens forward and closes once", opens(e) == [true] && closes(e) == 1, "\(e)")
    check("3F swipe right 30 mm moves two more apps", stepsOf(e) == [true, true], "\(e)")
}
do {
    let e = switcherRun(trio(dx: -14))
    check("3F swipe left opens backward", opens(e) == [false] && stepsOf(e).count <= 1 && closes(e) == 1, "\(e)")
}
do {
    let e = switcherRun(trio(dx: 30), inverted: true)
    check("3F inverted: swipe right goes back", opens(e) == [false] && stepsOf(e) == [false, false], "\(e)")
}
do {
    let e = switcherRun(trio(dx: 30), enabled: false)
    check("3F disabled does nothing", e.isEmpty, "\(e)")
}
do {
    let e = switcherRun(trio(dx: 3, dy: 30))
    check("3F vertical swipe does nothing", e.isEmpty, "\(e)")
}
do {
    let e = switcherRun(trio(dx: 6))
    check("3F short wiggle does nothing", e.isEmpty, "\(e)")
}
do {
    let e = switcherRun(trio(dx: 30, lands: [0, 0.02, 0.8]))
    check("3F third finger landing late does nothing", e.isEmpty, "\(e)")
}
do {
    var f = trio(dx: 30)
    f.append(Finger(id: 4, from: (100, 20), to: (100, 20), land: 0.03))
    let e = switcherRun(f)
    check("4 fingers do nothing", e.isEmpty, "\(e)")
}
do {
    let e = switcherRun(Array(trio(dx: 30).prefix(2)))
    check("2 fingers do nothing", e.isEmpty, "\(e)")
}
do {
    let env = FakeEnvironment(); env.sinceKey = 0.1
    let e = switcherRun(trio(dx: 30), env: env)
    check("3F right after typing does nothing", e.isEmpty, "\(e)")
}
do {
    let env = FakeEnvironment(); env.buttonDown = true
    let e = switcherRun(trio(dx: 30), env: env)
    check("3F with a click held does nothing", e.isEmpty, "\(e)")
}
do {
    // One finger lifts early, after the switcher opened: pick the app right then.
    let e = switcherRun(trio(dx: 30, lifts: [0.6, 0.6, 0.3]))
    check("3F lifting one finger closes once", opens(e).count == 1 && closes(e) == 1 && e.last == .close, "\(e)")
}
do {
    // Back and forth: right 40 mm, then left 40 mm.
    let f = (0..<3).map { i -> Finger in
        let x = 45 + Double(i) * 15
        return Finger(id: Int32(i + 1), from: (x, 35), to: (x + 40, 35), land: Double(i) * 0.02, moveEnd: 0.3, lift: 1.2)
    }
    var events: [SwitcherEvent] = []
    let r = AppSwitchRecognizer(environment: FakeEnvironment()) { events.append($0) }
    r.setTrackpadSize(TrackpadSize(width: W, height: H))
    r.configure(enabled: true, inverted: false)
    var t = 0.0
    while t < 1.0 {
        let back = t > 0.5 ? min((t - 0.5) / 0.3, 1) * 40 : 0
        let touches = f.map { fg -> Touch in
            let p = fg.position(at: t)
            return Touch(id: fg.id, state: t == 0 ? 4 : 5, x: Float((p.0 - back) / W), y: Float(p.1 / H))
        }
        r.process(touches, at: t)
        t += 0.008
    }
    let mid = events
    r.reset()
    check("3F back and forth steps both ways", stepsOf(mid).contains(true) && stepsOf(mid).contains(false), "\(mid)")
    check("3F reset closes an open switcher", events.last == .close && closes(events) == 1, "\(events)")
}
do {
    // Swipe right until the leading finger reaches the side, then hold there.
    let f = (0..<3).map { i -> Finger in
        let x = 50 + Double(i) * 15
        return Finger(id: Int32(i + 1), from: (x, 35), to: (x + 38, 35), land: Double(i) * 0.02, moveEnd: 0.3, lift: 2.0)
    }
    let e = switcherRun(f)
    check("3F holding at the side keeps going forward", stepsOf(e).count >= 8 && !stepsOf(e).contains(false), "\(stepsOf(e).count)")
}
do {
    var events: [SwitcherEvent] = []
    let r = AppSwitchRecognizer(environment: FakeEnvironment()) { events.append($0) }
    r.setTrackpadSize(TrackpadSize(width: W, height: H))
    r.configure(enabled: true, inverted: false)
    r.setSystemOwnsSwipe(true)
    let f = trio(dx: 30)
    var t = 0.0
    while t < 0.7 {
        r.process(f.filter { t >= $0.land && t < $0.lift }.map { fg in
            let p = fg.position(at: t)
            return Touch(id: fg.id, state: 5, x: Float(p.0 / W), y: Float(p.1 / H))
        }, at: t)
        t += 0.008
    }
    check("3F stays out of the way when macOS owns the swipe", events.isEmpty, "\(events)")
}
do {
    let f = trio(dx: 30)
    func count(_ s: Sensitivity) -> Int {
        var events: [SwitcherEvent] = []
        let r = AppSwitchRecognizer(environment: FakeEnvironment()) { events.append($0) }
        r.setTrackpadSize(TrackpadSize(width: W, height: H))
        r.configure(enabled: true, inverted: false, sensitivity: s)
        var t = 0.0
        while t < 0.7 {
            r.process(f.filter { t >= $0.land && t < $0.lift }.map { fg in
                let p = fg.position(at: t)
                return Touch(id: fg.id, state: 5, x: Float(p.0 / W), y: Float(p.1 / H))
            }, at: t)
            t += 0.008
        }
        return stepsOf(events).count
    }
    let low = count(.low), medium = count(.medium), high = count(.high)
    check("3F sensitivity: high moves more apps than low", high > medium && medium > low, "\(low) \(medium) \(high)")
}
do {
    // The trackpad loses one of the three fingers for a moment mid-swipe.
    var f = trio(dx: 40, lifts: [0.9, 0.9, 0.3])
    for i in 0..<3 { f[i].moveEnd = 0.8 }
    let x3 = 75 + 40 * (0.34 - 0.05) / 0.75
    f.append(Finger(id: 7, from: (x3, 35), to: (75 + 40, 35), land: 0.34, moveStart: 0.34, moveEnd: 0.8, lift: 0.9))
    let e = switcherRun(f)
    check("3F finger lost for a moment keeps the switcher open", closes(e) == 1 && e.last == .close
          && stepsOf(e).count >= 2 && !stepsOf(e).contains(false), "\(e)")
}
do {
    // Two fingers lift, one stays resting: the app is picked.
    let e = switcherRun(trio(dx: 30, lifts: [0.35, 0.35, 0.9]))
    check("3F down to one finger picks the app", opens(e).count == 1 && closes(e) == 1, "\(e)")
}
do {
    let e = switcherRun(trio(dx: 200))
    check("3F huge swipe stays capped and closes", closes(e) == 1, "\(e)")
}

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
