import AppKit

/// Volume, display brightness and keyboard backlight, changed with the same media
/// keys as the keyboard. macOS applies them to the right device and shows its usual
/// on-screen indicator. Option+Shift makes each press a quarter step (1/64 of the range).
enum SystemControls {
    // Media key codes from IOKit's ev_keymap.h.
    private static let soundUp: Int32 = 0
    private static let soundDown: Int32 = 1
    private static let brightnessUp: Int32 = 2
    private static let brightnessDown: Int32 = 3
    private static let illuminationUp: Int32 = 21
    private static let illuminationDown: Int32 = 22

    /// Applies `count` quarter steps. Called on the actions queue.
    static func perform(_ action: EdgeAction, up: Bool, count: Int) {
        let key: Int32
        switch action {
        case .none: return
        case .volume: key = up ? soundUp : soundDown
        case .displayBrightness: key = up ? brightnessUp : brightnessDown
        case .keyboardBrightness: key = up ? illuminationUp : illuminationDown
        }
        for _ in 0..<max(0, min(count, 16)) { postMediaKey(key) }
    }

    private static func postMediaKey(_ key: Int32) {
        let fine = NSEvent.ModifierFlags.option.rawValue | NSEvent.ModifierFlags.shift.rawValue
        for down in [true, false] {
            let flags = (down ? 0xA00 : 0xB00) | fine
            let data1 = Int((key << 16) | ((down ? 0xA : 0xB) << 8))
            guard let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                timestamp: 0, windowNumber: 0, context: nil,
                subtype: 8, data1: data1, data2: -1) else { continue }
            event.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
