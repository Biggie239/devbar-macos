#!/bin/bash
# Builds DevBar.app (release) into ./build.
#   ./scripts/build-app.sh --install         installs it to ~/Applications through install-app.sh and starts it
#   ./scripts/build-app.sh --install --yes   the same, replacing a running copy without asking (needed without a terminal)
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/DevBar.app"
# Must match the release tag (vX.Y.Z); publish-public.sh refuses a release where it does not.
VERSION="0.2.0"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/DevBar"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DevBar"

# App icon: rasterized from the logo SVG with macOS tools only (AppKit via swiftc, iconutil).
ICON_SVG="Resources/AppIcon.svg"
ICON_KEY=""
if [ -f "$ICON_SVG" ]; then
    ICON_WORK="$(mktemp -d)"
    trap 'rm -rf "$ICON_WORK"' EXIT
    cat > "$ICON_WORK/raster.swift" <<'SWIFT'
import AppKit
let args = CommandLine.arguments
guard args.count == 4, let size = Int(args[3]), size > 0,
      let image = NSImage(contentsOf: URL(fileURLWithPath: args[1])),
      let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
    FileHandle.standardError.write(Data("Fehler: Zeichenkontext für das App-Icon nicht erstellbar.\n".utf8))
    exit(1)
}
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high
image.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .sourceOver, fraction: 1)
NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: args[2]))
SWIFT
    swiftc -O "$ICON_WORK/raster.swift" -o "$ICON_WORK/raster"
    mkdir "$ICON_WORK/AppIcon.iconset"
    for size in 16 32 128 256 512; do
        "$ICON_WORK/raster" "$ICON_SVG" "$ICON_WORK/AppIcon.iconset/icon_${size}x${size}.png" "$size"
        "$ICON_WORK/raster" "$ICON_SVG" "$ICON_WORK/AppIcon.iconset/icon_${size}x${size}@2x.png" "$((size * 2))"
    done
    iconutil -c icns "$ICON_WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
    ICON_KEY="<key>CFBundleIconFile</key><string>AppIcon</string>"
else
    echo "Fehler: $ICON_SVG fehlt." >&2
    exit 1
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>DevBar</string>
    <key>CFBundleDisplayName</key><string>DevBar</string>
    <key>CFBundleIdentifier</key><string>io.github.biggie239.DevBar</string>
    <key>CFBundleExecutable</key><string>DevBar</string>
    ${ICON_KEY}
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
