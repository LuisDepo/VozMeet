#!/bin/zsh
# Arma una versión para publicar: DMG + appcast.xml firmados con la clave EdDSA de Sparkle
# (guardada en el llavero de este Mac, cuenta co.luisdepo.vozmeet2).
# Uso: Scripts/release.sh            (usa el número de VERSION)
# Resultado en dist/release/<versión>/: VozMeet-<versión>.dmg y appcast.xml.
# Publicar = crear el release "v<versión>" en github.com/LuisDepo/VozMeet y subir ambos archivos.
set -euo pipefail
ROOT="${0:A:h:h}"
VERSION="$(cat "$ROOT/VERSION")"
REPO="LuisDepo/VozMeet"
OUT="$ROOT/dist/release/$VERSION"
SPARKLE_BIN="$ROOT/App/.build/artifacts/sparkle/Sparkle/bin"
rm -rf "$OUT"; mkdir -p "$OUT"

"$ROOT/Scripts/build-app.sh" "$OUT/stage" >/dev/null
cp "$ROOT/Docs/Cómo instalar VozMeet 2.txt" "$OUT/stage/"
ln -s /Applications "$OUT/stage/Aplicaciones"
DMG="$OUT/VozMeet-$VERSION.dmg"
hdiutil create -volname "VozMeet 2" -srcfolder "$OUT/stage" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$OUT/stage"

SIG="$("$SPARKLE_BIN/sign_update" --account co.luisdepo.vozmeet2 "$DMG")"   # sparkle:edSignature="…" length="…"
NOTES="$ROOT/Docs/notas-$VERSION.md"
DESC=""
if [[ -f "$NOTES" ]]; then DESC="<description><![CDATA[$(cat "$NOTES")]]></description>"; fi
cat > "$OUT/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>VozMeet 2</title>
    <item>
      <title>VozMeet $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>27.0</sparkle:minimumSystemVersion>
      $DESC
      <enclosure url="https://github.com/$REPO/releases/download/v$VERSION/VozMeet-$VERSION.dmg"
                 type="application/octet-stream" $SIG />
    </item>
  </channel>
</rss>
XML
echo "$DMG"
echo "$OUT/appcast.xml"
