import Foundation
import ObjectiveC

/// Turns macOS's automatic keyboard backlight (adjust in low light) on and off, the
/// same setting as System Settings → Keyboard. Uses CoreBrightness, a private framework:
/// if it is missing or changes, `isAvailable` is false and the menu item is hidden.
@MainActor
enum KeyboardAutoBrightness {
    private typealias CopyIDs = @convention(c) (AnyObject, Selector) -> Unmanaged<NSArray>?
    private typealias IsAuto = @convention(c) (AnyObject, Selector, UInt64) -> Bool
    private typealias SetAuto = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool

    private static let copyIDsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
    private static let isAutoSel = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
    private static let setAutoSel = NSSelectorFromString("enableAutoBrightness:forKeyboard:")

    private static let client: NSObject? = {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let object = cls.init()
        for sel in [copyIDsSel, isAutoSel, setAutoSel] where !object.responds(to: sel) { return nil }
        return object
    }()

    private static func imp<T>(_ sel: Selector, as fn: T.Type) -> T? {
        guard let client, let method = class_getInstanceMethod(type(of: client), sel) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: fn)
    }

    /// The built-in keyboard's backlight, if there is one.
    private static var keyboardID: UInt64? {
        guard let client, let copy = imp(copyIDsSel, as: CopyIDs.self),
              let ids = copy(client, copyIDsSel)?.takeRetainedValue() else { return nil }
        return (ids.firstObject as? NSNumber)?.uint64Value
    }

    static var isAvailable: Bool { client != nil && keyboardID != nil }

    static var isEnabled: Bool {
        guard let client, let id = keyboardID, let get = imp(isAutoSel, as: IsAuto.self) else { return false }
        return get(client, isAutoSel, id)
    }

    /// Returns true when macOS reports the new value.
    @discardableResult
    static func setEnabled(_ on: Bool) -> Bool {
        guard let client, let id = keyboardID, let set = imp(setAutoSel, as: SetAuto.self) else { return false }
        _ = set(client, setAutoSel, on, id)
        return isEnabled == on
    }
}

/// Turns macOS's automatic display brightness on and off, the same setting as
/// System Settings → Displays → "Automatically adjust brightness". Uses CoreBrightness
/// with the key System Settings itself sends; hidden from the menu if unavailable.
@MainActor
enum DisplayAutoBrightness {
    private typealias CopyProperty = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
    private typealias SetProperty = @convention(c) (AnyObject, Selector, AnyObject, NSString) -> Bool

    private static let copySel = NSSelectorFromString("copyPropertyForKey:")
    private static let setSel = NSSelectorFromString("setProperty:forKey:")
    /// Read: the current state. Write: the key System Settings uses (writing the
    /// read key is silently ignored by the brightness daemon).
    private static let stateKey = "DisplayBrightnessAuto" as NSString
    private static let enableKey = "CBAutoBrightnessEnabled" as NSString

    private static func newClient() -> NSObject? {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        guard let cls = NSClassFromString("BrightnessSystemClient") as? NSObject.Type else { return nil }
        let object = cls.init()
        guard object.responds(to: copySel), object.responds(to: setSel) else { return nil }
        return object
    }

    private static let client = newClient()

    private static func imp<T>(_ sel: Selector, as fn: T.Type) -> T? {
        guard let client, let method = class_getInstanceMethod(type(of: client), sel) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: fn)
    }

    /// The built-in display reports the setting (it has an ambient light sensor).
    private static var state: Bool? {
        guard let client, let copy = imp(copySel, as: CopyProperty.self),
              let value = copy(client, copySel, stateKey)?.takeRetainedValue() as? NSNumber else { return nil }
        return value.boolValue
    }

    static var isAvailable: Bool { state != nil }
    static var isEnabled: Bool { state ?? false }

    /// Returns true when macOS reports the new value (checked with a fresh client).
    @discardableResult
    static func setEnabled(_ on: Bool) -> Bool {
        guard let client, let set = imp(setSel, as: SetProperty.self) else { return false }
        _ = set(client, setSel, NSNumber(value: on), enableKey)
        return isEnabled == on
    }
}
