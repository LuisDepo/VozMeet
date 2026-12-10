#!/bin/zsh
# Compila VozMeet.app (release) y la firma ad-hoc. Uso: Scripts/build-app.sh [carpeta-destino]
set -euo pipefail
ROOT="${0:A:h:h}"
DEST="${1:-$ROOT/dist}"
cd "$ROOT/App"
swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="$DEST/VozMeet.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/VozMeet" "$APP/Contents/MacOS/VozMeet"
cp "$ROOT/App/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/App/Resources/VozMeet.icns" "$APP/Contents/Resources/VozMeet.icns"
# Recursos de paquetes Swift (si los hay)
for b in "$BIN"/*.bundle(N); do cp -R "$b" "$APP/Contents/Resources/"; done
codesign --force --deep -s - "$APP"
echo "$APP"
