import Foundation

// Plain data types shared by the gesture engine, the app and the tests.
// Nothing in Sources/Core talks to the system, so the engine can be tested
// with fake touches.

/// One contact reported by the trackpad, in normalized coordinates:
/// x: 0 = left edge, 1 = right edge. y: 0 = bottom edge (near you), 1 = top edge (near the keyboard).
struct Touch: Equatable, Sendable {
    var id: Int32
    var state: Int32
    var x: Float
    var y: Float

    /// MultitouchSupport states 4 (touch down) and 5 (touching): the finger is on the surface.
    var isDown: Bool { state == 4 || state == 5 }

    /// Rejects garbage values (NaN, far outside the surface).
    var isValid: Bool {
        x.isFinite && y.isFinite && x >= -0.1 && x <= 1.1 && y >= -0.1 && y <= 1.1
    }
}

/// Physical size of the trackpad surface, in millimetres.
struct TrackpadSize: Equatable, Sendable {
    var width: Double
    var height: Double

    /// Used when the trackpad does not report its size (roughly a 13–14" MacBook).
    static let fallback = TrackpadSize(width: 130, height: 80)

    /// Accepts only plausible sizes (a trackpad is a few centimetres to ~20 cm wide).
    static func validated(width: Double, height: Double) -> TrackpadSize {
        guard width.isFinite, height.isFinite,
              (40...250).contains(width), (30...200).contains(height) else { return fallback }
        return TrackpadSize(width: width, height: height)
    }
}

/// What a swipe along an edge controls.
enum EdgeAction: String, CaseIterable, Sendable {
    case none, volume, displayBrightness, keyboardBrightness

    var title: String {
        switch self {
        case .none: return "Off"
        case .volume: return "Volume"
        case .displayBrightness: return "Display Brightness"
        case .keyboardBrightness: return "Keyboard Brightness"
        }
    }
}

/// The four edges of the trackpad. Side edges react to vertical swipes,
/// top and bottom edges to horizontal swipes.
enum Edge: String, CaseIterable, Sendable {
    case right, left, top, bottom

    var title: String {
        switch self {
        case .right: return "Right Edge"
        case .left: return "Left Edge"
        case .top: return "Top Edge"
        case .bottom: return "Bottom Edge"
        }
    }

    /// True when the swipe runs up/down (left and right edges).
    var swipesVertically: Bool { self == .right || self == .left }

    var increaseTitle: String { swipesVertically ? "Swipe Up to Increase" : "Swipe Right to Increase" }
    var invertedTitle: String { swipesVertically ? "Swipe Down to Increase" : "Swipe Left to Increase" }
}

/// How many fingers a gesture on an edge uses.
enum FingerCount: Int, CaseIterable, Sendable {
    case one = 1, two = 2

    var title: String { self == .one ? "One Finger" : "Two Fingers" }
    var shortTitle: String { self == .one ? "1 finger" : "2 fingers" }
}

struct EdgeConfig: Equatable, Sendable {
    var action: EdgeAction
    var fingers: FingerCount
    var inverted: Bool
}

/// Finger travel needed for one small step (1/64 of the full range).
enum Sensitivity: String, CaseIterable, Sendable {
    case low, medium, high

    var title: String { rawValue.capitalized }

    var millimetresPerStep: Double {
        switch self {
        case .low: return 1.5
        case .medium: return 1.0
        case .high: return 0.7
        }
    }
}

extension Sensitivity {
    /// Three-finger app switcher: travel to open it, then travel for each next app.
    var switcherDistances: (open: Double, step: Double) {
        switch self {
        case .low: return (12, 14)
        case .medium: return (10, 9)
        case .high: return (7, 6)
        }
    }
}

/// How close to the edge a gesture has to start.
enum EdgeSize: String, CaseIterable, Sendable {
    case narrow, normal, wide

    var title: String { rawValue.capitalized }

    /// Maximum distance from the edge to the finger's centre, in millimetres.
    var band: Double {
        switch self {
        case .narrow: return 7
        case .normal: return 10
        case .wide: return 14
        }
    }
}

struct EngineSettings: Equatable, Sendable {
    var edges: [Edge: EdgeConfig]
    var sensitivity: Sensitivity
    var edgeSize: EdgeSize
    var acceleration: Bool

    static let defaults = EngineSettings(
        edges: [
            .right: EdgeConfig(action: .volume, fingers: .two, inverted: false),
            .left: EdgeConfig(action: .displayBrightness, fingers: .two, inverted: false),
            .top: EdgeConfig(action: .keyboardBrightness, fingers: .two, inverted: false),
            .bottom: EdgeConfig(action: .none, fingers: .two, inverted: false),
        ],
        sensitivity: .medium,
        edgeSize: .normal,
        acceleration: true)

    func config(for edge: Edge) -> EdgeConfig {
        edges[edge] ?? EngineSettings.defaults.edges[edge]!
    }
}

/// What the engine reports to the app.
enum GestureEvent: Equatable, Sendable {
    /// A swipe was recognized on `edge`.
    case began(Edge, EdgeAction)
    /// Change `action` by `count` small steps (1/64 of the range each).
    case steps(EdgeAction, up: Bool, count: Int)
    /// The swipe is over.
    case ended
}
