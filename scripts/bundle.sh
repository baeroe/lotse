#!/bin/bash
# Baut build/Lotse.app und signiert es mit der Identität aus LOTSE_SIGN_IDENTITY (Standard "Lotse Dev").
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${LOTSE_SIGN_IDENTITY:-Lotse Dev}"
if ! security find-identity -p codesigning | grep -qF "\"$IDENTITY\""; then
  echo "Signatur-Identität \"$IDENTITY\" fehlt. Erst \`make cert\` ausführen." >&2
  exit 1
fi

swift build
BIN="$(swift build --show-bin-path)"

APP=build/Lotse.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/Lotse" "$APP/Contents/MacOS/Lotse"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Übersetzungen (String Catalog aus LotseCore); Bundle.module und L10n suchen es unter Contents/Resources.
mkdir -p "$APP/Contents/Resources"
cp -R "$BIN/Lotse_LotseCore.bundle" "$APP/Contents/Resources/"
# Agent Skills zur Version dieses Builds (`Lotse skills list|get`).
cp -R skills "$APP/Contents/Resources/skills"

codesign --force --sign "$IDENTITY" --identifier dev.hauss.lotse "$APP"

# Test-App für Selbsttest und Eval, fester Ort neben Lotse.app.
cp "$BIN/ClickTarget" build/ClickTarget
codesign --force --sign "$IDENTITY" --identifier dev.hauss.clicktarget build/ClickTarget
