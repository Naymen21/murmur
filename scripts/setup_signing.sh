#!/bin/bash
# Creates a permanent code-signing certificate for local builds, once.
#
# Why: macOS remembers permissions (Accessibility, Microphone) by the app's signature.
# Ad-hoc signatures change on every build, so macOS forgot Murmur each time. Signing every
# build with the same certificate keeps the signature's identity stable, so permissions stick.
#
# For a public release, use an Apple "Developer ID Application" certificate instead:
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
set -euo pipefail
NAME="${1:-Murmur Local Signing}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "Signing certificate \"$NAME\" already exists."
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cfg" <<CFG
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CFG

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cfg" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS=$(openssl rand -hex 16)
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/identity.p12" -passout "pass:$PASS"
# -T lets codesign use the key without a keychain prompt.
security import "$TMP/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created signing certificate \"$NAME\" in your login keychain."
