#!/bin/bash
# Builds Murmur.app next to this script.
#
# Every build is signed with the same certificate, so macOS keeps Murmur's permissions
# (Accessibility, Microphone) across rebuilds instead of asking again each time.
#   Local builds:   a self-made "Murmur Local Signing" certificate, created on first run.
#   Public release: SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
#                   then notarize (see README).
set -euo pipefail
cd "$(dirname "$0")"
SIGN_IDENTITY="${SIGN_IDENTITY:-Murmur Local Signing}"

swift build -c release
APP=Murmur.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Murmur "$APP/Contents/MacOS/Murmur"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/whisper_server.py Resources/AppIcon.icns "$APP/Contents/Resources/"

if [[ "$SIGN_IDENTITY" == "Murmur Local Signing" ]]; then
  ./scripts/setup_signing.sh "$SIGN_IDENTITY" >/dev/null
fi
EXTRA=()
[[ "$SIGN_IDENTITY" == Developer\ ID* ]] && EXTRA=(--timestamp)
codesign --force --sign "$SIGN_IDENTITY" --options runtime ${EXTRA[@]+"${EXTRA[@]}"} \
  --entitlements Resources/Murmur.entitlements "$APP"
echo "Built $(pwd)/$APP (signed with \"$SIGN_IDENTITY\")"
