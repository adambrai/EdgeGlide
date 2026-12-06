<p align="center">
  <img src="docs/icon.png" width="128" alt="EdgeGlide icon">
</p>

<h1 align="center">EdgeGlide</h1>

<p align="center">
  <b>Trackpad edge gestures for macOS: slide two fingers along the edge to change volume, screen brightness and keyboard backlight.</b><br>
  Free and open source. A tiny menu bar app. No account, no tracking, no network.
</p>

<p align="center">
  <a href="https://github.com/adambrai/EdgeGlide/releases/latest"><img src="https://img.shields.io/github/v/release/adambrai/EdgeGlide?label=download&color=orange" alt="Download"></a>
  <a href="https://github.com/adambrai/EdgeGlide/releases"><img src="https://img.shields.io/github/downloads/adambrai/EdgeGlide/total?color=blue" alt="Downloads"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-lightgrey" alt="Universal">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT"></a>
</p>

---

Your MacBook trackpad has edges. EdgeGlide turns them into sliders:

| Edge | Swipe | Default action | Fingers |
|---|---|---|---|
| Right | up / down | 🔊 Volume | 2 |
| Left | up / down | 🔆 Display brightness | 2 |
| Top | right / left | ⌨️ Keyboard backlight | 2 |
| Bottom | right / left | Off | 2 |

Put two fingers at the very edge of the trackpad and slide them along it. The cursor stays still and the page doesn't scroll. macOS shows its usual volume or brightness indicator, and the trackpad gives a light tick at each step.

No more reaching for the F-keys or opening Control Center. A free, focused alternative to paid gesture apps like BetterTouchTool for this one job.

## Download

1. Download **EdgeGlide.zip** from the [latest release](https://github.com/adambrai/EdgeGlide/releases/latest) and unzip it.
2. Move **EdgeGlide.app** to your Applications folder and open it.
3. The app isn't notarized by Apple (that needs a paid developer account), so macOS blocks it the first time. Go to *System Settings → Privacy & Security*, scroll down and click **Open Anyway**. Or run once in Terminal: `xattr -dr com.apple.quarantine /Applications/EdgeGlide.app`
4. Allow **Accessibility** access when asked (*System Settings → Privacy & Security → Accessibility*).

Prefer to build it yourself? See [Build from source](#build-from-source): it takes one command.

## Settings

Everything is in the menu bar icon:

- **Each edge:** the action (Volume, Display Brightness, Keyboard Brightness or Off), one or two fingers, and the direction (for example, swipe down to turn the volume up).
- **Sensitivity:** how far you slide for each step.
- **Edge Zone:** how close to the edge a swipe must start (Narrow, Normal, Wide).
- **Faster When Swiping Fast:** a quick swipe changes more than a slow one.
- **Haptic Feedback**, **Launch at Login**, **Enable Edge Gestures** (pause), **Reset to Defaults**.

## How it tells a gesture from normal use

A touch only becomes a gesture if all of these hold:

1. It starts on an empty trackpad, not within 0.4 s of a key press (palms while typing), with no click held.
2. The finger, or both fingers, land in the edge zone of an edge set up for that number of fingers. With two fingers, the one nearest the edge must be in the zone and the other within 3 cm of it, and both must land within 0.3 s of each other.
3. Within 0.9 s, the fingers slide at least 4 mm along the edge, in a straight line (no more than about 27° off), without leaving the edge zone. Two fingers must move together: a pinch or a rotation doesn't count.
4. macOS itself saw a real finger move: it produced pointer motion (one finger) or scrolling (two fingers). This reuses Apple's own palm rejection.

Anything else cancels it right away. If the cursor was held during that short wait, it gets the held motion back, so normal pointing feels unchanged. Distances are in millimetres, using the trackpad's real size, so this works the same on every MacBook.

While a gesture runs, EdgeGlide holds the cursor and swallows the trackpad scrolling it causes, including the momentum after you lift your fingers. Several safety nets make sure the cursor is always given back: when the fingers lift, when the trackpad stops reporting, after sleep, when the screen locks, when you switch users, and when the app quits.

## Build from source

Needs the Xcode command line tools (`xcode-select --install`):

```bash
git clone https://github.com/adambrai/EdgeGlide.git
cd EdgeGlide
./build.sh install
```

This runs the tests, builds `EdgeGlide.app`, installs it in `/Applications` and starts it. It also starts at login (you can turn that off in its menu).

On first launch, macOS asks for **Accessibility** access. Turn EdgeGlide on in *System Settings → Privacy & Security → Accessibility*. EdgeGlide needs it to send the volume and brightness keys and to hold the cursor during a gesture. After each rebuild, macOS sees a new app: turn EdgeGlide off and on again in that list.

## FAQ

**Does it work with one finger?** Yes. Pick *One Finger* for any edge in the menu. Two fingers is the default because it never gets in the way of normal pointing.

**I swipe up and I want the volume to go down.** Each edge has a *Swipe Down to Increase* option.

**Does it work with a Magic Trackpad?** Not yet, only the built-in MacBook trackpad.

**Does it slow my Mac down?** No. It only does work while your fingers touch the trackpad, and its event handling runs on its own thread.

**Is it safe?** It's under 2,000 lines of Swift you can read, with no network access. See [Security and privacy](#security-and-privacy).

## Security and privacy

EdgeGlide has Accessibility access, so it is built to be a poor target:

- **No network, no files, no logs of your input.** It reads finger positions, mouse-move and scroll events only to recognize gestures, keeps nothing, and sends nothing anywhere. Its log (Console, subsystem `io.github.edgeglide`) only records start-up and errors.
- **Hardened runtime.** Other programs can't inject code into it (for example with `DYLD_INSERT_LIBRARIES`) to borrow its Accessibility access, and it can't be attached to by a debugger.
- **Tamper-evident signature.** macOS ties its Accessibility permission to the exact signed program. If the program is modified, the permission no longer applies.
- **No command-line options, no URL schemes, no scripting interface.** The tests are a separate program that never ships in the app.
- **Settings are checked when read.** Anything unexpected in its preferences falls back to the default.
- **Only one copy runs at a time.**

## Requirements

- A Mac with a built-in trackpad (MacBook), macOS 13 Ventura or later.
- Apple Silicon or Intel (the build is universal).

## Limits

- EdgeGlide reads the trackpad through `MultitouchSupport`, a private Apple framework. A future macOS update could change it. If that happens, gestures stop working, but the app falls back safely instead of crashing.
- Only the built-in trackpad is used (not a Magic Trackpad or Magic Mouse).
- It can't run in the App Store sandbox, which forbids reading the trackpad this way.

## Project layout

```
Sources/Core/          gesture logic, no system calls (tested)
  Model.swift            settings and data types
  GestureEngine.swift    turns touches into gestures
Sources/App/           the macOS app
  Multitouch.swift       reads the trackpad, watches for it coming and going
  InputGate.swift        holds the cursor and swallows scrolling during a gesture
  SystemControls.swift   volume, display brightness, keyboard backlight keys
  Support.swift          haptics, timing, system state
  Preferences.swift      saved settings, checked on read
  LoginItem.swift        launch at login
  AppDelegate.swift      menu bar icon, menu, sleep/lock/user-switch handling
  main.swift             single-instance start
Tests/main.swift       ~60 gesture scenarios with fake fingers
Resources/             Info.plist and app icon
build.sh               test, build, sign (and install)
```

## Contributing

Issues and pull requests are welcome. Run `./build.sh` before sending a change: the gesture tests must pass.

If EdgeGlide is useful to you, a ⭐ on GitHub helps other Mac users find it.

## License

MIT
