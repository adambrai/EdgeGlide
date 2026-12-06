#!/bin/bash
# Builds EdgeGlide.app (Apple Silicon + Intel) into ./build, after running the tests.
#
#   ./build.sh            run the tests, then build
#   ./build.sh install    same, then install to /Applications and start it
#
# Needs the Xcode command line tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

readonly NAME="EdgeGlide"
readonly BUNDLE_ID="io.github.edgeglide"
readonly MIN_MACOS="13.0"
readonly BUILD="build"
readonly APP="$BUILD/$NAME.app"
readonly FLAGS=(-O -swift-version 6)

rm -rf "$BUILD"
mkdir -p "$BUILD"

echo "==> Testing the gesture engine"
swiftc "${FLAGS[@]}" -target "$(uname -m)-apple-macos$MIN_MACOS" \
  Sources/Core/*.swift Tests/main.swift -o "$BUILD/EngineTests"
"$BUILD/EngineTests"

echo "==> Building"
for arch in arm64 x86_64; do
  swiftc "${FLAGS[@]}" -target "$arch-apple-macos$MIN_MACOS" \
    Sources/Core/*.swift Sources/App/*.swift -o "$BUILD/$NAME-$arch"
done
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$BUILD/$NAME-arm64" "$BUILD/$NAME-x86_64" -output "$APP/Contents/MacOS/$NAME"
rm -f "$BUILD/$NAME-arm64" "$BUILD/$NAME-x86_64" "$BUILD/EngineTests"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "==> Signing"
# Ad-hoc signature (no paid Apple account needed) with the hardened runtime, so no other
# program can inject code into EdgeGlide, which has Accessibility access.
codesign --force --sign - --options runtime --identifier "$BUNDLE_ID" --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"

if [ "${1:-}" = "install" ]; then
  readonly DEST="/Applications/$NAME.app"
  # Ask a running copy to quit (it releases the cursor and exits cleanly on SIGTERM).
  if pgrep -x "$NAME" >/dev/null; then
    pkill -TERM -x "$NAME" || true
    for _ in $(seq 50); do pgrep -x "$NAME" >/dev/null || break; sleep 0.1; done
  fi
  # Copy next to the old version, then swap, so a failed copy never leaves a broken app.
  rm -rf "$DEST.new"
  ditto "$APP" "$DEST.new"
  rm -rf "$DEST"
  mv "$DEST.new" "$DEST"
  open "$DEST"
  echo "Installed to $DEST and started."
  echo "If gestures don't respond, turn EdgeGlide off and on again in"
  echo "System Settings > Privacy & Security > Accessibility (each new build needs it)."
fi
