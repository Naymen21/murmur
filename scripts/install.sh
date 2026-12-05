#!/bin/bash
# Builds Murmur, replaces /Applications/Murmur.app and relaunches it.
# Permissions carry over because every build has the same signing identity.
set -euo pipefail
cd "$(dirname "$0")/.."
./build.sh
pkill -x Murmur 2>/dev/null || true
sleep 1
rm -rf /Applications/Murmur.app
cp -R Murmur.app /Applications/
open /Applications/Murmur.app
echo "Installed and launched /Applications/Murmur.app"
