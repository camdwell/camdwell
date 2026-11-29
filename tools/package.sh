#!/bin/zsh
# Builds the app for release and wraps it in a disk image for direct download.
#   tools/package.sh                 build, sign and make the disk image
#   tools/package.sh --notarize P    also send it to Apple for notarisation, using the notarytool keychain profile P
#                                    (create one once with: xcrun notarytool store-credentials P)
# Signs with "Developer ID Application" when that certificate is in the keychain (needed for anyone else's Mac to open
# the app); otherwise with "Apple Development", which only proves the pipeline works on this Mac.
set -e
cd "$(dirname "$0")/../App"
export PATH=/opt/homebrew/bin:$PATH
ID="Apple Development"
if security find-identity -v -p codesigning | grep -q "Developer ID Application"; then ID="Developer ID Application"; fi
echo "signing with: $ID"
xcodegen generate >/dev/null
rm -rf build-release
# arm64 only (Apple silicon), and without the DEVTOOLS test hooks
xcodebuild -project Camdwell.xcodeproj -scheme Camdwell -configuration Release -derivedDataPath build-release \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS="" CODE_SIGN_IDENTITY="$ID" \
  OTHER_CODE_SIGN_FLAGS="--timestamp" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO build 2>&1 | grep -E "error|BUILD" | sort -u
APP="build-release/Build/Products/Release/Camdwell.app"
[ -x "$APP/Contents/MacOS/Camdwell" ] || { echo "ERROR: the build failed, nothing was packaged"; exit 1; }
codesign --verify --deep --strict "$APP" && echo "signature ok"
if strings "$APP/Contents/MacOS/Camdwell" | grep -q -- "--dev-setup"; then echo "ERROR: test hooks are in the release build"; exit 1; fi
VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
OUT="../dist"; mkdir -p "$OUT"
DMG="$OUT/Camdwell-$VER.dmg"
STAGE=$(mktemp -d); cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Camdwell" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --sign "$ID" --timestamp "$DMG"
echo "made $DMG ($(du -h "$DMG" | cut -f1))"
if [ "$1" = "--notarize" ] && [ -n "$2" ]; then
  [ "$ID" = "Developer ID Application" ] || { echo "notarisation needs the Developer ID Application certificate"; exit 1; }
  xcrun notarytool submit "$DMG" --keychain-profile "$2" --wait
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG"
fi
