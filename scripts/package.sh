#!/bin/bash
# Builds Murmur and packages it for a GitHub release:
#   dist/Murmur.dmg  the usual "drag Murmur to Applications" window
#   dist/Murmur.zip  a plain zip, for people who prefer it
# Upload both under Assets on a new release at github.com/<you>/murmur/releases/new.
# The website's Download button points to /releases/latest, so it always gets the newest one.
#
# With a Developer ID, sign and notarize first so people don't see the macOS warning:
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/package.sh
set -euo pipefail
cd "$(dirname "$0")/.."

./build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Murmur.app/Contents/Info.plist)
rm -rf dist && mkdir -p dist/stage

ditto -c -k --keepParent Murmur.app dist/Murmur.zip

cp -R Murmur.app dist/stage/
ln -s /Applications dist/stage/Applications
hdiutil create -volname "Murmur $VERSION" -srcfolder dist/stage -ov -format UDZO dist/Murmur.dmg >/dev/null
rm -rf dist/stage

echo "Murmur $VERSION packaged:"
ls -lh dist | awk 'NR>1 {print "  " $NF "  " $5}'
