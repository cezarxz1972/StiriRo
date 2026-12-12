#!/bin/zsh
# Builds a release StiriRO.app bundle in the project directory.
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
APP="$ROOT/StiriRO.app"
BUILD_DIR="$ROOT/.build/package"

CONFIG=${CONFIG:-release}
echo "→ Building $CONFIG binary…"
swift build -c "$CONFIG" --arch arm64 --product StiriRO
BIN_DIR=$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)

echo "→ Rendering app icon…"
rm -rf "$BUILD_DIR" && mkdir -p "$BUILD_DIR"
swift "$ROOT/scripts/make-icon.swift" "$BUILD_DIR/AppIcon.iconset" >/dev/null
iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$BUILD_DIR/AppIcon.icns"

echo "→ Assembling bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/StiriRO" "$APP/Contents/MacOS/StiriRO"
cp "$BUILD_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# Copy any SwiftPM resource bundles next to the executable's resources.
for bundle in "$BIN_DIR"/*.bundle(N); do
  cp -R "$bundle" "$APP/Contents/Resources/"
done

VERSION=${VERSION:-1.0}
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ȘtiriRO</string>
  <key>CFBundleDisplayName</key><string>ȘtiriRO</string>
  <key>CFBundleIdentifier</key><string>ro.stiri.app</string>
  <key>CFBundleExecutable</key><string>StiriRO</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>CFBundleDevelopmentRegion</key><string>ro</string>
  <key>CFBundleLocalizations</key><array><string>ro</string></array>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.news</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><true/>
  <key>NSSupportsSuddenTermination</key><true/>
  <key>NSHumanReadableCopyright</key><string>Știri de la Digi24, Știrile ProTV și Observator.</string>
</dict>
</plist>
PLIST

echo "→ Ad-hoc signing…"
codesign --force --deep --sign - "$APP"
codesign --verify --verbose=1 "$APP"
echo "✓ $APP ($(du -sh "$APP" | cut -f1))"
