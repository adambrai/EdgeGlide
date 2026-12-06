<p align="center">
  <img src="docs/icon.png" width="110" alt="">
</p>

<h1 align="center">EdgeGlide</h1>

<p align="center">
  Slide along the edge of your MacBook trackpad to change volume, screen brightness and keyboard backlight.
</p>

<p align="center">
  <a href="https://github.com/adambrai/EdgeGlide/releases/latest"><img src="https://img.shields.io/github/v/release/adambrai/EdgeGlide?label=download" alt="Download"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black" alt="macOS 13+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT"></a>
</p>

Small menu bar app, free and open source.

| Edge | Default |
|---|---|
| Right | Volume |
| Left | Display brightness |
| Top | Keyboard backlight |
| Bottom | Off |

Put two fingers on the edge and slide. The cursor doesn't move while you do it.

## Install

1. Download `EdgeGlide.zip` from [Releases](https://github.com/adambrai/EdgeGlide/releases/latest), unzip, move the app to Applications.
2. The app isn't notarized, so macOS blocks it the first time. Open *System Settings → Privacy & Security* and click **Open Anyway**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/EdgeGlide.app
   ```
3. Give it Accessibility access when asked. It needs it to send the volume/brightness keys and hold the cursor.

It starts at login by default. You can turn that off in the menu.

## Settings

From the menu bar icon you can change, for each edge, the action, one or two fingers, and the direction. There's also sensitivity, edge zone width, faster steps on quick swipes, and haptic feedback.

## Build

```bash
git clone https://github.com/adambrai/EdgeGlide.git
cd EdgeGlide
./build.sh install
```

Needs the Xcode command line tools. After each rebuild, toggle EdgeGlide off and on in the Accessibility list.

## Notes

- Built-in MacBook trackpad only, no Magic Trackpad for now.
- It reads the trackpad through `MultitouchSupport`, a private Apple framework, so a future macOS update could break it.
- No network access, nothing is logged or saved except your settings.

## License

MIT
