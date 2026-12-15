import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let gate = InputGate()
    private let performer = ActionPerformer()
    private let frameClock = FrameClock()
    private lazy var engine = GestureEngine(gate: gate, environment: SystemEnvironment()) { [performer] event in
        performer.handle(event)
    }
    private lazy var switcher = AppSwitchRecognizer(environment: SystemEnvironment()) { [performer] event in
        performer.handle(event)
    }
    private var multitouch: Multitouch?
    private var watcher: TrackpadWatcher?
    private var trackpadCount = 0
    private var restartWork: DispatchWorkItem?
    private var timer: Timer?
    private var ticks = 0
    private var trusted = false
    private var sessionActive = true
    private var screenLocked = false
    private var termSource: DispatchSourceSignal?
    /// Whether the front app was in full screen when last checked.
    private var frontFullScreen = false

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        Preferences.removeOldKeys()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        applySettings()

        let engine = self.engine, switcher = self.switcher, clock = frameClock
        Multitouch.handler = { touches, timestamp in
            clock.mark()
            engine.process(touches, at: timestamp)
            switcher.process(touches, at: timestamp)
        }
        multitouch = Multitouch()
        if multitouch == nil { Log.app.error("MultitouchSupport could not be loaded") }
        restartTrackpad()

        watcher = TrackpadWatcher { [weak self] in
            MainActor.assumeIsolated { self?.scheduleTrackpadRestart(after: 1.0) }
        }
        watcher?.start()
        observeSystem()
        handleTermination()

        trusted = AppDelegate.checkAccessibility(prompt: true)
        gate.ensureTap(trusted: trusted)

        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        LoginItem.setUpOnFirstLaunch()
        updateIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Never leave the cursor held.
        engine.reset()
        switcher.reset()
        AppSwitcherKeys.close()
        multitouch?.stop()
    }

    /// Quit cleanly on SIGTERM (logout, `kill`, launchd) so the cursor is released.
    private func handleTermination() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        source.resume()
        termSource = source
    }

    // MARK: - Watchdog and health (every 0.5 s)

    private func tick() {
        ticks += 1

        // Failsafe: the cursor or scrolling is never held without fresh trackpad frames,
        // and never for absurdly long.
        if engine.isHolding, frameClock.secondsSinceLastFrame > 2 || gate.holdDuration > 30 {
            Log.app.notice("Releasing a stale hold")
            engine.reset()
        }
        // Same for ⌘ held by the app switcher.
        if AppSwitcherKeys.isHeld, frameClock.secondsSinceLastFrame > 2 || AppSwitcherKeys.heldDuration > 30 {
            Log.app.notice("Closing a stale app switcher")
            switcher.reset()
            AppSwitcherKeys.close()
        }
        if !engine.isHolding, gate.holdDuration > 2 {
            gate.release(replayPointer: false, blockMomentum: false)
        }

        // Every 2 s: Accessibility access, the event tap, who owns three-finger swipes.
        if ticks % 4 == 0 {
            updateSwipeOwner()
            let nowTrusted = AXIsProcessTrusted()
            if nowTrusted != trusted {
                trusted = nowTrusted
                updateIcon()
            }
            gate.ensureTap(trusted: trusted)
        }
    }

    // MARK: - Trackpad

    private func scheduleTrackpadRestart(after delay: TimeInterval) {
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.restartTrackpad() } }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func restartTrackpad() {
        engine.reset()
        switcher.reset()
        guard let multitouch, sessionActive else {
            multitouch?.stop()
            return
        }
        let (count, size) = multitouch.start()
        trackpadCount = count
        engine.setTrackpadSize(size)
        switcher.setTrackpadSize(size)
        updateIcon()
    }

    // MARK: - System events

    private func observeSystem() {
        // Observers run on the main queue, so they are on the main actor.
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor (AppDelegate) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    body(self)
                }
            }
        }
        let ws = NSWorkspace.shared.notificationCenter
        on(ws, NSWorkspace.willSleepNotification) { app in
            app.engine.reset()
            app.switcher.reset()
            app.multitouch?.stop()
        }
        // The front app or space changed: check again for full screen (after the animation).
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            on(ws, name) { app in
                app.updateSwipeOwner(refreshFullScreen: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak app] in
                    MainActor.assumeIsolated { app?.updateSwipeOwner(refreshFullScreen: true) }
                }
            }
        }
        on(ws, NSWorkspace.didWakeNotification) { $0.scheduleTrackpadRestart(after: 1.0) }
        on(ws, NSWorkspace.screensDidWakeNotification) { $0.scheduleTrackpadRestart(after: 1.0) }
        // Another user took over the screen (fast user switching): stand down.
        on(ws, NSWorkspace.sessionDidResignActiveNotification) { app in
            app.sessionActive = false
            app.applySettings()
            app.restartTrackpad()
        }
        on(ws, NSWorkspace.sessionDidBecomeActiveNotification) { app in
            app.sessionActive = true
            app.applySettings()
            app.scheduleTrackpadRestart(after: 0.5)
        }
        // No gestures on the lock screen.
        let dnc = DistributedNotificationCenter.default()
        on(dnc, .init("com.apple.screenIsLocked")) { app in
            app.screenLocked = true
            app.applySettings()
        }
        on(dnc, .init("com.apple.screenIsUnlocked")) { app in
            app.screenLocked = false
            app.applySettings()
        }
    }

    /// In a full-screen app, macOS's own three-finger swipe (if it is on) wins:
    /// EdgeGlide switches apps everywhere else.
    /// `refreshFullScreen`: ask the front app again (Accessibility call, only when the
    /// front app or space changed); otherwise use the last answer.
    private func updateSwipeOwner(refreshFullScreen: Bool = false) {
        guard Preferences.appSwitcher, trusted else {
            switcher.setSystemOwnsSwipe(false)
            return
        }
        if refreshFullScreen { frontFullScreen = AppSwitcherKeys.frontAppIsFullScreen }
        switcher.setSystemOwnsSwipe(frontFullScreen && AppSwitcherKeys.systemThreeFingerSwipeOn)
    }

    private func applySettings() {
        let active = Preferences.enabled && sessionActive && !screenLocked
        engine.configure(Preferences.engineSettings, enabled: active)
        switcher.configure(enabled: active && Preferences.appSwitcher, inverted: false,
                            sensitivity: Preferences.appSwitcherSensitivity)
        performer.hapticsEnabled = Preferences.haptics
        updateIcon()
    }

    // MARK: - Menu bar icon

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        let paused = !Preferences.enabled
        let warning = !trusted || trackpadCount == 0
        button.image = Self.icon(paused: paused, warning: warning)
        button.toolTip = paused ? "EdgeGlide (paused)" : warning ? "EdgeGlide needs attention" : "EdgeGlide"
    }

    /// A small trackpad outline with the three edge bars, drawn as a template image so
    /// it follows the menu bar's appearance. Crossed out when paused, with a dot when
    /// something needs attention.
    private static func icon(paused: Bool, warning: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
            NSColor.black.withAlphaComponent(paused ? 0.45 : 1).set()
            let pad = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 1.5, width: 17, height: 13), xRadius: 3, yRadius: 3)
            pad.lineWidth = 1.4
            pad.stroke()
            for r in [NSRect(x: 4, y: 4.5, width: 1.6, height: 7),
                      NSRect(x: 14.4, y: 4.5, width: 1.6, height: 7),
                      NSRect(x: 6.5, y: 11, width: 7, height: 1.6)] {
                NSBezierPath(roundedRect: r, xRadius: 0.8, yRadius: 0.8).fill()
            }
            NSColor.black.set()
            if paused {
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 2, y: 1))
                slash.line(to: NSPoint(x: 18, y: 15))
                slash.lineWidth = 1.6
                slash.stroke()
            }
            if warning {
                NSBezierPath(ovalIn: NSRect(x: 8, y: 4, width: 4, height: 4)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "EdgeGlide"
        return image
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let settings = Preferences.engineSettings

        menu.addItem(disabled("EdgeGlide"))
        if !trusted {
            menu.addItem(item("⚠️ Allow Accessibility Access…", #selector(openAccessibilitySettings)))
        }
        if multitouch == nil || trackpadCount == 0 {
            menu.addItem(disabled("⚠️ No built-in trackpad found"))
        }
        menu.addItem(item("Enable Edge Gestures", #selector(toggleEnabled), on: Preferences.enabled))
        menu.addItem(.separator())

        for edge in Edge.allCases {
            let cfg = settings.config(for: edge)
            let summary = cfg.action == .none ? "Off" : "\(cfg.action.title), \(cfg.fingers.shortTitle)"
            let parent = NSMenuItem(title: "\(edge.title): \(summary)", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for action in EdgeAction.allCases {
                sub.addItem(item(action.title, #selector(chooseAction(_:)), on: cfg.action == action,
                                 value: "\(edge.rawValue):\(action.rawValue)"))
            }
            sub.addItem(.separator())
            for fingers in FingerCount.allCases {
                let i = item(fingers.title, #selector(chooseFingers(_:)), on: cfg.fingers == fingers,
                             value: "\(edge.rawValue):\(fingers.rawValue)")
                i.isEnabled = cfg.action != .none
                sub.addItem(i)
            }
            sub.addItem(.separator())
            for inverted in [false, true] {
                let i = item(inverted ? edge.invertedTitle : edge.increaseTitle, #selector(chooseDirection(_:)),
                             on: cfg.inverted == inverted, value: "\(edge.rawValue):\(inverted)")
                i.isEnabled = cfg.action != .none
                sub.addItem(i)
            }
            parent.submenu = sub
            menu.addItem(parent)
        }
        menu.addItem(.separator())

        let switchOn = Preferences.appSwitcher
        let switchParent = NSMenuItem(title: "Three-Finger Swipe: \(switchOn ? "Switch Apps" : "Off")", action: nil, keyEquivalent: "")
        let switchSub = NSMenu()
        switchSub.addItem(item("Switch Apps", #selector(toggleAppSwitcher), on: switchOn))
        switchSub.addItem(.separator())
        switchSub.addItem(disabled("Sensitivity"))
        for s in Sensitivity.allCases {
            let i = item(s.title, #selector(chooseSwitcherSensitivity(_:)),
                         on: Preferences.appSwitcherSensitivity == s, value: s.rawValue)
            i.isEnabled = switchOn
            i.indentationLevel = 1
            switchSub.addItem(i)
        }
        switchParent.submenu = switchSub
        menu.addItem(switchParent)
        menu.addItem(.separator())

        menu.addItem(choiceMenu("Edge Sensitivity", Sensitivity.allCases, selected: settings.sensitivity,
                                title: \.title, action: #selector(chooseSensitivity(_:))))
        menu.addItem(choiceMenu("Edge Zone", EdgeSize.allCases, selected: settings.edgeSize,
                                title: \.title, action: #selector(chooseEdgeSize(_:))))
        menu.addItem(item("Faster When Swiping Fast", #selector(toggleAcceleration), on: settings.acceleration))
        if DisplayAutoBrightness.isAvailable {
            menu.addItem(item("Auto Display Brightness", #selector(toggleDisplayAuto), on: DisplayAutoBrightness.isEnabled))
        }
        if KeyboardAutoBrightness.isAvailable {
            menu.addItem(item("Auto Keyboard Brightness", #selector(toggleKeyboardAuto), on: KeyboardAutoBrightness.isEnabled))
        }
        menu.addItem(item("Haptic Feedback", #selector(toggleHaptics), on: Preferences.haptics))
        menu.addItem(item("Launch at Login", #selector(toggleLogin), on: LoginItem.isEnabled))
        menu.addItem(.separator())
        menu.addItem(item("Reset to Defaults", #selector(resetDefaults)))
        menu.addItem(item("About EdgeGlide", #selector(openAbout)))
        let quit = NSMenuItem(title: "Quit EdgeGlide", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private func item(_ title: String, _ action: Selector, on: Bool? = nil, value: String? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        if let on { i.state = on ? .on : .off }
        i.representedObject = value
        return i
    }

    private func choiceMenu<T: RawRepresentable & Equatable>(_ title: String, _ options: [T], selected: T,
                                                             title optionTitle: KeyPath<T, String>,
                                                             action: Selector) -> NSMenuItem where T.RawValue == String {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for option in options {
            sub.addItem(item(option[keyPath: optionTitle], action, on: option == selected, value: option.rawValue))
        }
        parent.submenu = sub
        return parent
    }

    /// Splits "edge:value" from a menu item.
    private func edgeValue(_ sender: NSMenuItem) -> (Edge, String)? {
        guard let raw = sender.representedObject as? String else { return nil }
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let edge = Edge(rawValue: parts[0]) else { return nil }
        return (edge, parts[1])
    }

    private func updateEdge(_ sender: NSMenuItem, _ change: (inout EdgeConfig, String) -> Bool) {
        guard let (edge, value) = edgeValue(sender) else { return }
        var settings = Preferences.engineSettings
        var cfg = settings.config(for: edge)
        guard change(&cfg, value) else { return }
        settings.edges[edge] = cfg
        Preferences.engineSettings = settings
        applySettings()
    }

    @objc private func chooseAction(_ sender: NSMenuItem) {
        updateEdge(sender) { cfg, value in
            guard let action = EdgeAction(rawValue: value) else { return false }
            cfg.action = action
            return true
        }
    }

    @objc private func chooseFingers(_ sender: NSMenuItem) {
        updateEdge(sender) { cfg, value in
            guard let n = Int(value), let fingers = FingerCount(rawValue: n) else { return false }
            cfg.fingers = fingers
            return true
        }
    }

    @objc private func chooseDirection(_ sender: NSMenuItem) {
        updateEdge(sender) { cfg, value in
            guard let inverted = Bool(value) else { return false }
            cfg.inverted = inverted
            return true
        }
    }

    @objc private func chooseSensitivity(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let s = Sensitivity(rawValue: raw) else { return }
        var settings = Preferences.engineSettings
        settings.sensitivity = s
        Preferences.engineSettings = settings
        applySettings()
    }

    @objc private func chooseEdgeSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let size = EdgeSize(rawValue: raw) else { return }
        var settings = Preferences.engineSettings
        settings.edgeSize = size
        Preferences.engineSettings = settings
        applySettings()
    }

    @objc private func toggleEnabled() {
        Preferences.enabled.toggle()
        applySettings()
    }

    @objc private func toggleAcceleration() {
        var settings = Preferences.engineSettings
        settings.acceleration.toggle()
        Preferences.engineSettings = settings
        applySettings()
    }

    @objc private func toggleAppSwitcher() {
        Preferences.appSwitcher.toggle()
        applySettings()
    }

    @objc private func chooseSwitcherSensitivity(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let s = Sensitivity(rawValue: raw) else { return }
        Preferences.appSwitcherSensitivity = s
        applySettings()
    }

    @objc private func toggleDisplayAuto() {
        if !DisplayAutoBrightness.setEnabled(!DisplayAutoBrightness.isEnabled) {
            Log.app.error("Could not change automatic display brightness")
        }
    }

    @objc private func toggleKeyboardAuto() {
        let target = !KeyboardAutoBrightness.isEnabled
        if !KeyboardAutoBrightness.setEnabled(target) {
            Log.app.error("Could not change automatic keyboard brightness")
        }
    }

    @objc private func toggleHaptics() {
        Preferences.haptics.toggle()
        applySettings()
    }

    @objc private func toggleLogin() {
        LoginItem.setEnabled(!LoginItem.isEnabled)
    }

    @objc private func resetDefaults() {
        Preferences.resetGestureSettings()
        applySettings()
    }

    /// True when the user has given EdgeGlide Accessibility access. With `prompt`,
    /// macOS asks for it if needed.
    private static func checkAccessibility(prompt: Bool) -> Bool {
        // The value of kAXTrustedCheckOptionPrompt, spelled out (the global isn't concurrency-safe).
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }

    @objc private func openAccessibilitySettings() {
        _ = AppDelegate.checkAccessibility(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string:
                "Swipe along the edges of your trackpad to change volume, display brightness and keyboard backlight. Swipe three fingers sideways to switch apps.\nFree and open source (MIT).")
        ])
    }
}
