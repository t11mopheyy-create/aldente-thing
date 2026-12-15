#!/bin/zsh
# Build aldente-thing.app and install it to ~/Applications (no admin rights needed).
#   ./build.sh               build + install + relaunch
#   ./build.sh --no-install  build into ./build only
set -euo pipefail
cd "${0:A:h}"

NAME="aldente-thing"
BUNDLE_ID="studio.litvin.aldente-thing"
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
APP="build/$NAME.app"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  -import-objc-header Bridge.h \
  -framework AppKit -framework IOKit -framework ServiceManagement -framework SwiftUI \
  -L/usr/lib -lIOReport \
  main.swift AppDelegate.swift Power.swift FlowView.swift PowerView.swift \
  -o "$APP/Contents/MacOS/$NAME"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"

[[ "${1:-}" == "--no-install" ]] && { echo "Built $APP ($VERSION, build $BUILD_NUMBER)"; exit 0; }

# Install: stop the running menu bar copy (exact PIDs; leave --record/--snapshot runs alone), replace, launch.
for pid in $(pgrep -x "$NAME"); do
  ps -o args= -p "$pid" | grep -qE -- '--(record|snapshot)' || kill "$pid"
done
sleep 0.5
mkdir -p ~/Applications
rm -rf ~/Applications/"$NAME.app"
cp -R "$APP" ~/Applications/"$NAME.app"
open -n ~/Applications/"$NAME.app"   # -n: a --record copy with the same bundle id must not swallow the launch
echo "Installed ~/Applications/$NAME.app ($VERSION)"
