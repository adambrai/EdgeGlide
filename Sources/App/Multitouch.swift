import Foundation
import IOKit

/// Reads finger positions from the built-in trackpad through Apple's private
/// MultitouchSupport framework. It is loaded with dlopen from its fixed system path
/// (protected by System Integrity Protection), so no private headers are needed.
final class Multitouch {
    typealias FrameHandler = (_ touches: [Touch], _ timestamp: Double) -> Void

    // C signatures of the private functions used.
    private typealias CreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias RegisterFn = @convention(c) (UnsafeRawPointer, Callback) -> Void
    private typealias StartFn = @convention(c) (UnsafeRawPointer, Int32) -> Void
    private typealias StopFn = @convention(c) (UnsafeRawPointer) -> Void
    private typealias BuiltInFn = @convention(c) (UnsafeRawPointer) -> Bool
    private typealias DimensionsFn = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32

    private let createList: CreateListFn
    private let register: RegisterFn
    private let unregister: RegisterFn?
    private let startDevice: StartFn
    private let stopDevice: StopFn?
    private let isBuiltIn: BuiltInFn?
    private let dimensions: DimensionsFn?

    /// Keeps the device objects alive while they are running.
    private var deviceList: CFArray?
    private var devices: [UnsafeRawPointer] = []

    /// Set once, before any device starts; called on the framework's own thread.
    nonisolated(unsafe) static var handler: FrameHandler?

    // Layout of the framework's per-contact struct (96 bytes on arm64 and x86_64).
    private static let stride = 96
    private static let offsetID = 16
    private static let offsetState = 20
    private static let offsetX = 32
    private static let offsetY = 36
    private static let maxContacts: Int32 = 32

    private static let callback: Callback = { _, data, count, timestamp, _ in
        guard let handler = Multitouch.handler else { return 0 }
        guard count >= 0, count <= Multitouch.maxContacts else { return 0 }
        var touches: [Touch] = []
        if let data, count > 0 {
            touches.reserveCapacity(Int(count))
            for i in 0..<Int(count) {
                let base = data.advanced(by: i * stride)
                touches.append(Touch(
                    id: base.load(fromByteOffset: offsetID, as: Int32.self),
                    state: base.load(fromByteOffset: offsetState, as: Int32.self),
                    x: base.load(fromByteOffset: offsetX, as: Float.self),
                    y: base.load(fromByteOffset: offsetY, as: Float.self)))
            }
        }
        handler(touches, timestamp)
        return 0
    }

    init?() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let lib = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { return nil }
        func sym<T>(_ name: String, _: T.Type) -> T? {
            dlsym(lib, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let createList = sym("MTDeviceCreateList", CreateListFn.self),
              let register = sym("MTRegisterContactFrameCallback", RegisterFn.self),
              let startDevice = sym("MTDeviceStart", StartFn.self) else { return nil }
        self.createList = createList
        self.register = register
        self.startDevice = startDevice
        unregister = sym("MTUnregisterContactFrameCallback", RegisterFn.self)
        stopDevice = sym("MTDeviceStop", StopFn.self)
        isBuiltIn = sym("MTDeviceIsBuiltIn", BuiltInFn.self)
        dimensions = sym("MTDeviceGetSensorSurfaceDimensions", DimensionsFn.self)
    }

    /// Starts listening to the built-in trackpad. Main thread only.
    /// Returns how many trackpads were started and the surface size of the first one.
    @discardableResult
    func start() -> (count: Int, size: TrackpadSize) {
        stop()
        guard let list = createList()?.takeRetainedValue() else { return (0, .fallback) }
        deviceList = list
        var size = TrackpadSize.fallback
        for i in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, i) else { continue }
            // Only the MacBook's own trackpad: a Magic Mouse is a multitouch device too.
            guard let isBuiltIn, isBuiltIn(device) else { continue }
            if devices.isEmpty, let dimensions {
                var w: Int32 = 0, h: Int32 = 0
                if dimensions(device, &w, &h) == 0 || (w > 0 && h > 0) {
                    // Reported in hundredths of a millimetre.
                    size = TrackpadSize.validated(width: Double(w) / 100, height: Double(h) / 100)
                }
            }
            register(device, Multitouch.callback)
            startDevice(device, 0)
            devices.append(device)
        }
        return (devices.count, size)
    }

    /// Stops listening. Main thread only.
    func stop() {
        for device in devices {
            unregister?(device, Multitouch.callback)
            stopDevice?(device)
        }
        devices.removeAll()
        deviceList = nil
    }
}

/// Calls `onChange` (on the main thread) when a multitouch device appears or
/// disappears, for example after the trackpad driver restarts.
final class TrackpadWatcher {
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            // IOServiceMatching's dictionary is consumed by the call, so make one per call.
            let result = IOServiceAddMatchingNotification(
                port, type, IOServiceMatching("AppleMultitouchDevice"),
                { refcon, iterator in
                    TrackpadWatcher.drain(iterator)
                    guard let refcon else { return }
                    Unmanaged<TrackpadWatcher>.fromOpaque(refcon).takeUnretainedValue().onChange()
                },
                refcon, &iterator)
            guard result == KERN_SUCCESS else { continue }
            TrackpadWatcher.drain(iterator) // arms the notification
            iterators.append(iterator)
        }
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let object = IOIteratorNext(iterator), object != 0 {
            IOObjectRelease(object)
        }
    }

    deinit {
        iterators.forEach { IOObjectRelease($0) }
        if let port { IONotificationPortDestroy(port) }
    }
}
