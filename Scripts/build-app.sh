#!/bin/bash
# Builds build/PaperKit.app from the SwiftPM package, signs it, and zips it.
#
#   Scripts/build-app.sh                 # unsigned local build (ad-hoc signature)
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" Scripts/build-app.sh
#   Scripts/build-app.sh --dmg           # also create build/PaperKit.dmg
#
# Notarization is a separate step; see README.md.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/PaperKit.app"
VERSION="${VERSION:-1.0.0}"
BUNDLE_ID="${BUNDLE_ID:-com.example.PaperKit}"

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/PaperKit"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PaperKit"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>PaperKit</string>
    <key>CFBundleDisplayName</key><string>PaperKit</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>PaperKit</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    # Hardened runtime + secure timestamp are required for notarization.
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
else
    # Ad-hoc signature: runs on this Mac; other Macs will need right-click > Open.
    codesign --force --sign - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"

rm -f build/PaperKit.zip
ditto -c -k --keepParent "$APP" build/PaperKit.zip
echo "Built $APP and build/PaperKit.zip"

if [[ "${1:-}" == "--dmg" ]]; then
    rm -f build/PaperKit.dmg
    STAGE="$(mktemp -d)"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname PaperKit -srcfolder "$STAGE" -ov -format UDZO build/PaperKit.dmg
    rm -rf "$STAGE"
    [[ -n "${SIGN_IDENTITY:-}" ]] && codesign --force --timestamp --sign "$SIGN_IDENTITY" build/PaperKit.dmg
    echo "Built build/PaperKit.dmg"
fi
