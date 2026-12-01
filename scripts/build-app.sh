#!/bin/bash
# Builds DevBar.app (release) into ./build.
#   ./scripts/build-app.sh --install         installs it to ~/Applications through install-app.sh and starts it
#   ./scripts/build-app.sh --install --yes   the same, replacing a running copy without asking (needed without a terminal)
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/DevBar.app"
# Must match the release tag (vX.Y.Z); publish-public.sh refuses a release where it does not.
VERSION="0.1.2"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/DevBar"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DevBar"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>DevBar</string>
    <key>CFBundleDisplayName</key><string>DevBar</string>
    <key>CFBundleIdentifier</key><string>io.github.biggie239.DevBar</string>
    <key>CFBundleExecutable</key><string>DevBar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleDevelopmentRegion</key><string>de</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature: enough for a local tool and for "launch at login".
codesign --force --sign - --timestamp=none "$APP"
echo "Gebaut: $APP"

if [ "${1:-}" = "--install" ]; then
    status=0
    scripts/install-app.sh "$APP" "$HOME/Applications" "${2:-}" || status=$?
    # 3 = installed, only the backup rotation failed (paths were printed): still start the app.
    [ "$status" = 0 ] || [ "$status" = 3 ] || exit "$status"
    scripts/launch-app.sh "$HOME/Applications/DevBar.app"
    echo "Installiert und gestartet: ~/Applications/DevBar.app"
fi
