import Foundation

/// Settings saved in UserDefaults. Every value is checked when read: a wrong type or
/// an unknown value (for example written with `defaults write`) falls back to the default.
enum Preferences {
    private static var store: UserDefaults { .standard }

    private enum Key {
        static let enabled = "enabled"
        static let haptics = "haptics"
        static let acceleration = "acceleration"
        static let sensitivity = "sensitivity"
        static let edgeSize = "edgeSize"
        static let loginSetUp = "loginSetUp"
        static let appSwitcher = "appSwitcher.enabled"
        static let appSwitcherSensitivity = "appSwitcher.sensitivity"
        static func action(_ e: Edge) -> String { "edge.\(e.rawValue).action" }
        static func fingers(_ e: Edge) -> String { "edge.\(e.rawValue).fingers" }
        static func inverted(_ e: Edge) -> String { "edge.\(e.rawValue).inverted" }
    }

    private static func bool(_ key: String, default value: Bool) -> Bool {
        store.object(forKey: key) as? Bool ?? value
    }

    private static func choice<T: RawRepresentable>(_ key: String, default value: T) -> T where T.RawValue == String {
        (store.object(forKey: key) as? String).flatMap(T.init(rawValue:)) ?? value
    }

    static var enabled: Bool {
        get { bool(Key.enabled, default: true) }
        set { store.set(newValue, forKey: Key.enabled) }
    }

    static var haptics: Bool {
        get { bool(Key.haptics, default: true) }
        set { store.set(newValue, forKey: Key.haptics) }
    }

    /// Three-finger swipe to switch apps (off by default: macOS uses three-finger swipes too).
    static var appSwitcher: Bool {
        get { bool(Key.appSwitcher, default: false) }
        set { store.set(newValue, forKey: Key.appSwitcher) }
    }

    /// How far three fingers travel for each next app.
    static var appSwitcherSensitivity: Sensitivity {
        get { choice(Key.appSwitcherSensitivity, default: .medium) }
        set { store.set(newValue.rawValue, forKey: Key.appSwitcherSensitivity) }
    }

    /// Whether launch at login was already turned on once (the user may turn it off later).
    static var loginSetUp: Bool {
        get { bool(Key.loginSetUp, default: false) }
        set { store.set(newValue, forKey: Key.loginSetUp) }
    }

    static var engineSettings: EngineSettings {
        get {
            var s = EngineSettings.defaults
            for edge in Edge.allCases {
                let fallback = EngineSettings.defaults.config(for: edge)
                let fingers = (store.object(forKey: Key.fingers(edge)) as? Int).flatMap(FingerCount.init(rawValue:))
                s.edges[edge] = EdgeConfig(
                    action: choice(Key.action(edge), default: fallback.action),
                    fingers: fingers ?? fallback.fingers,
                    inverted: bool(Key.inverted(edge), default: fallback.inverted))
            }
            s.sensitivity = choice(Key.sensitivity, default: EngineSettings.defaults.sensitivity)
            s.edgeSize = choice(Key.edgeSize, default: EngineSettings.defaults.edgeSize)
            s.acceleration = bool(Key.acceleration, default: EngineSettings.defaults.acceleration)
            return s
        }
        set {
            for edge in Edge.allCases {
                let c = newValue.config(for: edge)
                store.set(c.action.rawValue, forKey: Key.action(edge))
                store.set(c.fingers.rawValue, forKey: Key.fingers(edge))
                store.set(c.inverted, forKey: Key.inverted(edge))
            }
            store.set(newValue.sensitivity.rawValue, forKey: Key.sensitivity)
            store.set(newValue.edgeSize.rawValue, forKey: Key.edgeSize)
            store.set(newValue.acceleration, forKey: Key.acceleration)
        }
    }

    /// Back to the defaults (keeps the launch-at-login choice).
    static func resetGestureSettings() {
        engineSettings = .defaults
        enabled = true
        haptics = true
        appSwitcher = false
        appSwitcherSensitivity = .medium
    }

    /// Removes keys written by version 1.0 that are no longer used.
    static func removeOldKeys() {
        for key in ["didSetUpLoginItem", "appSwitcher.inverted"] { store.removeObject(forKey: key) }
    }
}
