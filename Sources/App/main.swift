import AppKit

// Only one copy may run. The lock is held for the life of the process and released by
// the system when it exits, even after a crash.
let lockPath = FileManager.default.temporaryDirectory.appendingPathComponent("io.github.edgeglide.lock").path
let lockFile = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
if lockFile < 0 || flock(lockFile, LOCK_EX | LOCK_NB) != 0 {
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
