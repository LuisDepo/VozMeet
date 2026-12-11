#!/bin/zsh
# Compila "VozMeet 2.app" (release) y la firma ad-hoc. Uso: Scripts/build-app.sh [carpeta-destino]
# Se llama "VozMeet 2" para no reemplazar la v1 ("VozMeet.app") al arrastrarla a Aplicaciones.
set -euo pipefail
ROOT="${0:A:h:h}"
DEST="${1:-$ROOT/dist}"
VERSION="$(cat "$ROOT/VERSION")"
cd "$ROOT/App"
swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="$DEST/VozMeet 2.app"
rm -rf "$APP" "$DEST/VozMeet.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/VozMeet" "$APP/Contents/MacOS/VozMeet"
cp "$ROOT/App/Resources/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
cp "$ROOT/App/Resources/VozMeet.icns" "$APP/Contents/Resources/VozMeet.icns"
# Sparkle (actualizaciones automáticas)
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
# Recursos de paquetes Swift (si los hay)
for b in "$BIN"/*.bundle(N); do cp -R "$b" "$APP/Contents/Resources/"; done
# Firma ad-hoc de dentro hacia fuera (sin pagar Apple Developer Program).
SP="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for x in "$SP/XPCServices/"*.xpc(N) "$SP/Autoupdate" "$SP/Updater.app"; do [[ -e "$x" ]] && codesign --force -s - "$x"; done
codesign --force -s - "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force -s - "$APP"
echo "$APP"
