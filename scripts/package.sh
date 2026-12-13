#!/bin/zsh
# Builds a release NewsRo.app bundle in the project directory.
#
# The SwiftPM product is still called StiriRO (package and target names are unchanged so
# settings, the database in ~/Library/Application Support/StiriRO and the bundle id
# ro.stiri.app carry over); the bundle, its executable and every visible name are NewsRo.
#
# Icon: by default the original icon is rendered by scripts/make-icon.swift. To use your own
# (kept local, never committed), put it at ./AppIcon.icns or pass ICON_ICNS=/path/to/icon.icns.
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
APP_NAME="NewsRo"
APP="$ROOT/$APP_NAME.app"
PRODUCT="StiriRO"
ICON_ICNS=${ICON_ICNS:-}
[[ -z "$ICON_ICNS" && -f "$ROOT/AppIcon.icns" ]] && ICON_ICNS="$ROOT/AppIcon.icns"
BUILD_DIR="$ROOT/.build/package"

CONFIG=${CONFIG:-release}
echo "→ Building $CONFIG binary…"
swift build -c "$CONFIG" --arch arm64 --product "$PRODUCT"
BIN_DIR=$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)

rm -rf "$BUILD_DIR" && mkdir -p "$BUILD_DIR"
if [[ -n "$ICON_ICNS" ]]; then
  echo "→ Using local icon $ICON_ICNS"
  cp "$ICON_ICNS" "$BUILD_DIR/AppIcon.icns"
else
  echo "→ Rendering app icon…"
  swift "$ROOT/scripts/make-icon.swift" "$BUILD_DIR/AppIcon.iconset" >/dev/null
  iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$BUILD_DIR/AppIcon.icns"
fi

echo "→ Assembling bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$PRODUCT" "$APP/Contents/MacOS/$APP_NAME"
cp "$BUILD_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# Copy the app's SwiftPM resource bundles next to the executable's resources. Test bundles
# (StiriRO_StiriCoreTests.bundle: HTML / RSS fixtures) never ship in the release app.
for bundle in "$BIN_DIR"/*.bundle(N); do
  case "${bundle:t}" in
    *Tests.bundle) continue ;;
  esac
  cp -R "$bundle" "$APP/Contents/Resources/"
done

VERSION=${VERSION:-1.0}
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>ro.stiri.app</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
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
  <key>NSHumanReadableCopyright</key><string>Știri de la Digi24, Știrile ProTV, Observator, Agerpres, Kanal D și HotNews.</string>
</dict>
</plist>
PLIST

echo "→ Ad-hoc signing…"
codesign --force --deep --sign - "$APP"
codesign --verify --verbose=1 "$APP"
echo "✓ $APP ($(du -sh "$APP" | cut -f1))"
