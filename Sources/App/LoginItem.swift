import ServiceManagement

/// Launch at login (placeholder: the main app as a login item).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func setEnabled(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.app.error("Launch at login change failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Turned on once, the first time the app runs; after that the user decides.
    static func setUpOnFirstLaunch() {
        guard !Preferences.loginSetUp else { return }
        setEnabled(true)
        Preferences.loginSetUp = true
    }
}
