import AppKit

/// Drives the macOS app switcher with the same keys as the keyboard: hold ⌘, press Tab
/// (or ⇧Tab to go back), let go of ⌘ to pick the app. Main thread only.
@MainActor
enum AppSwitcherKeys {
    private static let command: CGKeyCode = 0x37
    private static let shift: CGKeyCode = 0x38
    private static let tab: CGKeyCode = 0x30

    private(set) static var isHeld = false
    private static var heldSince = 0.0

    static func open(forward: Bool) {
        if !isHeld {
            post(command, down: true, flags: .maskCommand)
            isHeld = true
            heldSince = ProcessInfo.processInfo.systemUptime
        }
        press(forward: forward)
    }

    static func step(forward: Bool) {
        guard isHeld else { return }
        press(forward: forward)
    }

    static func close() {
        guard isHeld else { return }
        post(command, down: false, flags: [])
        isHeld = false
    }

    static var heldDuration: Double {
        isHeld ? ProcessInfo.processInfo.systemUptime - heldSince : 0
    }

    private static func press(forward: Bool) {
        if forward {
            post(tab, down: true, flags: .maskCommand)
            post(tab, down: false, flags: .maskCommand)
        } else {
            let both: CGEventFlags = [.maskCommand, .maskShift]
            post(shift, down: true, flags: both)
            post(tab, down: true, flags: both)
            post(tab, down: false, flags: both)
            post(shift, down: false, flags: .maskCommand)
        }
    }

    private static func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    /// True when macOS's own horizontal three-finger swipe is on (to change spaces or pages).
    static var systemThreeFingerSwipeOn: Bool {
        for domain in ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"] {
            CFPreferencesAppSynchronize(domain as CFString)
            if let v = CFPreferencesCopyAppValue("TrackpadThreeFingerHorizSwipeGesture" as CFString, domain as CFString) as? Int {
                return v != 0
            }
        }
        return false
    }

    /// True when the focused window of the front app is in full screen.
    static var frontAppIsFullScreen: Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.2)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXFocusedWindow" as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return false }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, "AXFullScreen" as CFString, &value) == .success else {
            return false
        }
        return (value as? Bool) ?? false
    }
}
