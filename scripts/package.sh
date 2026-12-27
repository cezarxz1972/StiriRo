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
# ARCHS="arm64 x86_64" makes one app for Apple silicon and Intel (default: arm64). Each slice is
# copied aside, because both builds can land in the same products folder.
rm -rf "$BUILD_DIR" && mkdir -p "$BUILD_DIR/slices"
for arch in ${=ARCHS:-arm64}; do
  echo "→ Building $CONFIG binary ($arch)…"
  swift build -c "$CONFIG" --arch "$arch" --product "$PRODUCT"
  BIN_DIR=$(swift build -c "$CONFIG" --arch "$arch" --show-bin-path)
  cp "$BIN_DIR/$PRODUCT" "$BUILD_DIR/slices/$arch"
  # macOS picks the window's look (Liquid Glass or the older one) by the SDK version recorded in the
  # binary. SwiftPM can record the minimum macOS there instead, so the real one is written.
  slice="$BUILD_DIR/slices/$arch"
  minimum=$(vtool -show-build "$slice" | awk '$1 == "minos" { print $2; exit }')
  recorded=$(vtool -show-build "$slice" | awk '$1 == "sdk" { print $2; exit }')
  sdk=$(xcrun --sdk macosx --show-sdk-version)
  echo "→ $arch: minimum macOS $minimum, recorded SDK $recorded, building SDK $sdk"
  if [[ "$recorded" != "$sdk" ]]; then
    vtool -set-build-version macos "$minimum" "$sdk" -replace -output "$slice.sdk" "$slice"
    mv "$slice.sdk" "$slice"
    chmod +x "$slice"
  fi
done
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
lipo -create "$BUILD_DIR"/slices/* -output "$APP/Contents/MacOS/$APP_NAME"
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
# MallocSpaceEfficient: the system allocator gives freed pages back instead of keeping them. Measured
# on macOS 27: 107 → 71 MB after scrolling, 130 → 86 MB with an article open.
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
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.news</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSEnvironment</key><dict><key>MallocSpaceEfficient</key><string>1</string></dict>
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
