#!/bin/zsh
# Compila Sede.app (ventana nativa del panel de la Sede) en ~/Applications. Reutiliza el servidor de Makoy.
set -e
cd "$(dirname "$0")/.."
A="${MAKOY_APP_DIR:-$HOME/Applications}/Sede.app"
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
d=$(mktemp -d "${TMPDIR:-/tmp}/sede-build.XXXXXX"); trap 'rm -rf "$d"' EXIT
swiftc -O mac/Sede.swift -o "$d/Sede" -target arm64-apple-macos13.0
mv "$d/Sede" "$A/Contents/MacOS/Sede"
[ -f mac/Sede.icns ] && cp mac/Sede.icns "$A/Contents/Resources/Sede.icns"
cat > "$A/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Sede</string><key>CFBundleDisplayName</key><string>Sede</string>
<key>CFBundleIdentifier</key><string>local.makoy.sede</string><key>CFBundleExecutable</key><string>Sede</string>
<key>CFBundleIconFile</key><string>Sede</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string><key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/><key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PL
codesign --force --deep -s - "$A"
echo "Sede.app lista en $A"
