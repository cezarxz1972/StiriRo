#!/bin/zsh
# Builds a release app bundle in the project directory, and a DMG with DMG=1.
#
# The app's name comes from Sources/StiriCore/Brand.swift. The SwiftPM product is still called
# StiriRO, and the bundle id stays ro.stiri.app, so settings and the database in
# ~/Library/Application Support/StiriRO carry over whatever the app is called.
#
# Icon: assets/icon/AppIcon.icns, original artwork. To use your own on this Mac (never
# committed), put it at ./AppIcon.icns or pass ICON_ICNS=/path/to/icon.icns.
#
# Everything else is optional, and set by .github/workflows/release-mac.yml:
#   VERSION=1.2             version people see
#   ARCHS="arm64 x86_64"    one app for Apple silicon and Intel (default: arm64)
#   SIGN_IDENTITY="Developer ID Application: …"   real signature (default: ad-hoc)
#   UPDATE_FEED_URL=… UPDATE_PUBLIC_KEY=…         turn on in-app updates (both or neither)
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
APP_NAME=$(sed -nE 's/.*static let name = "(.*)".*/\1/p' Sources/StiriCore/Brand.swift)
[[ -n "$APP_NAME" ]] || { echo "No app name in Sources/StiriCore/Brand.swift" >&2; exit 1; }
APP="$ROOT/$APP_NAME.app"
PRODUCT="StiriRO"
CONFIG=${CONFIG:-release}
VERSION=${VERSION:-1.0}
BUILD_NUMBER=${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}
ARCH_LIST=(${=ARCHS:-arm64})
SIGN_IDENTITY=${SIGN_IDENTITY:--}
UPDATE_FEED_URL=${UPDATE_FEED_URL:-}
UPDATE_PUBLIC_KEY=${UPDATE_PUBLIC_KEY:-}
ICON_ICNS=${ICON_ICNS:-}
[[ -z "$ICON_ICNS" && -f "$ROOT/AppIcon.icns" ]] && ICON_ICNS="$ROOT/AppIcon.icns"
[[ -z "$ICON_ICNS" ]] && ICON_ICNS="$ROOT/assets/icon/AppIcon.icns"

if [[ -n "$UPDATE_FEED_URL" && -z "$UPDATE_PUBLIC_KEY" ]] || [[ -z "$UPDATE_FEED_URL" && -n "$UPDATE_PUBLIC_KEY" ]]; then
  echo "UPDATE_FEED_URL and UPDATE_PUBLIC_KEY go together" >&2
  exit 1
fi

# Each architecture is copied aside: both builds can land in the same products folder.
SLICES=$(mktemp -d)
for arch in $ARCH_LIST; do
  echo "→ Building $CONFIG binary ($arch)…"
  swift build -c "$CONFIG" --arch "$arch" --product "$PRODUCT"
  BIN_DIR=$(swift build -c "$CONFIG" --arch "$arch" --show-bin-path)
  cp "$BIN_DIR/$PRODUCT" "$SLICES/$arch"
done

echo "→ Assembling bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
lipo -create "$SLICES"/* -output "$APP/Contents/MacOS/$APP_NAME"
rm -rf "$SLICES"
cp "$ICON_ICNS" "$APP/Contents/Resources/AppIcon.icns"
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
# Copy the app's SwiftPM resource bundles next to the executable's resources. Test bundles
# (StiriRO_StiriCoreTests.bundle: HTML / RSS fixtures) never ship in the release app.
for bundle in "$BIN_DIR"/*.bundle(N); do
  case "${bundle:t}" in
    *Tests.bundle) continue ;;
  esac
  cp -R "$bundle" "$APP/Contents/Resources/"
done

PLIST="$APP/Contents/Info.plist"
cat > "$PLIST" <<XML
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
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleDevelopmentRegion</key><string>ro</string>
  <key>CFBundleLocalizations</key><array><string>ro</string></array>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.news</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><true/>
  <key>NSSupportsSuddenTermination</key><true/>
  <key>NSHumanReadableCopyright</key><string>Știri de la Digi24, Știrile ProTV, Observator, Agerpres, Kanal D și HotNews.</string>
</dict>
</plist>
XML
if [[ -n "$UPDATE_FEED_URL" ]]; then
  plutil -insert SUFeedURL -string "$UPDATE_FEED_URL" "$PLIST"
  plutil -insert SUPublicEDKey -string "$UPDATE_PUBLIC_KEY" "$PLIST"
fi

# Signed from the inside out. The hardened runtime (needed for notarization) goes only with a
# real identity: with an ad-hoc signature it would refuse to load Sparkle.framework.
SIGN=(codesign --force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "→ Ad-hoc signing…"
else
  echo "→ Signing as $SIGN_IDENTITY…"
  SIGN+=(--options runtime --timestamp)
fi
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
$SIGN "$SPARKLE/XPCServices/Installer.xpc"
$SIGN --preserve-metadata=entitlements "$SPARKLE/XPCServices/Downloader.xpc"
$SIGN "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app"
$SIGN "$APP/Contents/Frameworks/Sparkle.framework"
$SIGN "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"
echo "✓ $APP ($(du -sh "$APP" | cut -f1), $(lipo -archs "$APP/Contents/MacOS/$APP_NAME"))"

if [[ -n "${DMG:-}" ]]; then
  echo "→ Building DMG…"
  STAGE=$(mktemp -d)
  ditto "$APP" "$STAGE/$APP_NAME.app"
  ln -s /Applications "$STAGE/Applications"
  mkdir -p dist
  # Fixed file name: the download page links to it whatever the app is called.
  hdiutil create -quiet -ov -volname "$APP_NAME" -srcfolder "$STAGE" -format UDZO dist/mac.dmg
  rm -rf "$STAGE"
  [[ "$SIGN_IDENTITY" == "-" ]] || codesign --sign "$SIGN_IDENTITY" --timestamp dist/mac.dmg
  echo "✓ dist/mac.dmg ($(du -h dist/mac.dmg | cut -f1))"
fi
