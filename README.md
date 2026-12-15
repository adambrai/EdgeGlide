<p align="center">
  <img src="docs/icon.png" width="110" alt="">
</p>

<h1 align="center">EdgeGlide</h1>

<p align="center">
  <b>Your MacBook trackpad has four edges. Turn each one into a slider.</b><br>
  Volume, screen brightness, keyboard backlight, plus a three-finger app switcher. Free, open source, lives in the menu bar.
</p>

<p align="center">
  <a href="https://github.com/adambrai/EdgeGlide/actions/workflows/build.yml"><img src="https://github.com/adambrai/EdgeGlide/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <a href="https://github.com/adambrai/EdgeGlide/releases/latest"><img src="https://img.shields.io/github/v/release/adambrai/EdgeGlide?label=download" alt="Download"></a>
  <a href="https://github.com/adambrai/EdgeGlide/releases"><img src="https://img.shields.io/github/downloads/adambrai/EdgeGlide/total" alt="Downloads"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black" alt="macOS 13+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT"></a>
</p>

Touch the edge, slide, done. No F-keys, no Control Center. The cursor stays where it is while you do it.

## Make it yours

Right, left, top, bottom: you decide what each edge does.

- **Any action on any edge.** Volume, display brightness, keyboard backlight, or nothing.
- **One finger or two.** One is quicker. Two never gets confused with normal pointing.
- **Pick the direction.** Swipe up for louder, or down. Your call, per edge.
- **Switch apps with three fingers.** Swipe three fingers sideways anywhere on the trackpad to flip through your open apps, like on Windows. No full screen needed. Keep the fingers at the side of the trackpad to keep scrolling through them, lift to pick one. (Turn it on in the menu, with its own sensitivity.)
- **Auto brightness, one click away.** Turn automatic screen brightness and automatic keyboard backlight on or off right from the menu bar.
- **Tune the feel.** Sensitivity, how wide the edge zone is, faster changes on quick swipes, a small haptic tick on each step.

Out of the box: volume on the right, brightness on the left, keyboard backlight on top, two fingers.

## Install

1. Download `EdgeGlide.zip` from [Releases](https://github.com/adambrai/EdgeGlide/releases/latest), unzip, move the app to Applications.
2. The app isn't notarized, so macOS blocks it the first time. Open *System Settings → Privacy & Security* and click **Open Anyway**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/EdgeGlide.app
   ```
3. Give it Accessibility access when asked. It needs it to send the volume and brightness keys and to hold the cursor still.

It starts at login and stays out of the way. Everything else is in the menu bar icon.

## Build it yourself

```bash
git clone https://github.com/adambrai/EdgeGlide.git
cd EdgeGlide
./build.sh install
```

Needs the Xcode command line tools. After each rebuild, toggle EdgeGlide off and on in the Accessibility list.

## Good to know

- Works with the built-in trackpad of any MacBook Air or MacBook Pro, Apple Silicon or Intel. Magic Trackpad isn't supported yet.
- It won't fire while you type or point normally: a gesture has to start right on the edge and slide along it.
- If macOS's own three-finger swipe is on, it still works in full-screen apps. EdgeGlide switches apps everywhere else.
- No network access. Nothing is recorded except your settings.
- It reads the trackpad through `MultitouchSupport`, a private Apple framework, so a future macOS update could break it.

## Contributing

Issues and pull requests are welcome. If you like it, a star helps other people find it.

## License

MIT
