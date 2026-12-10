#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != "Darwin" ]]; then echo 'Compile o app em um Mac.' >&2; exit 1; fi
swift build -c release
APP="dist/CITSmart Watch.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/CITSmartMac "$APP/Contents/MacOS/CITSmartWatch"
# Ícone do app e da barra de menus. No Mac o icns é refeito a partir do master
# Resources/icon/icon-1024.png; o icns versionado serve de reserva.
if command -v iconutil >/dev/null; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s Resources/icon/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) Resources/icon/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o Resources/icon/icon.icns
fi
cp Resources/icon/icon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/icon/menubar-18.png "$APP/Contents/Resources/menubar.png"
cp Resources/icon/menubar-36.png "$APP/Contents/Resources/menubar@2x.png"
cp Resources/icon/menubar-54.png "$APP/Contents/Resources/menubar@3x.png"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>CITSmart Watch</string>
<key>CFBundleDisplayName</key><string>CITSmart Watch</string>
<key>CFBundleIdentifier</key><string>br.gov.saude.citsmart-watch.native</string>
<key>CFBundleExecutable</key><string>CITSmartWatch</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2.0</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Criado: $APP"
