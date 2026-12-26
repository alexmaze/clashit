#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
config="${1:-release}"
scratch="${CLASHIT_BUILD_DIR:-.build}"
swift build --scratch-path "$scratch" -c "$config" --product Clashit
swift build --scratch-path "$scratch" -c "$config" --product ClashitTunnel
bin="$(swift build --scratch-path "$scratch" -c "$config" --show-bin-path)"
app="${CLASHIT_APP:-$PWD/dist/Clashit.app}"
identity="${CLASHIT_SIGN_IDENTITY:--}"
mkdir -p "$app/Contents/"{MacOS,Resources,Library/LaunchDaemons}
Scripts/prepare-mihomo.sh "$(lipo -archs "$bin/Clashit")" "$app/Contents"
codesign --force --options runtime --sign "$identity" --identifier app.clashit.macos.mihomo "$app/Contents/MacOS/mihomo"
cp "$bin/ClashitTunnel" "$app/Contents/MacOS/"
cp Resources/app.clashit.macos.tunnel.plist "$app/Contents/Library/LaunchDaemons/"
codesign --force --options runtime --sign "$identity" --identifier app.clashit.macos.tunnel "$app/Contents/MacOS/ClashitTunnel"
cp "$bin/Clashit" "$app/Contents/MacOS/Clashit"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp -f "$scratch/checkouts/Yams/LICENSE" "$app/Contents/Resources/Yams-LICENSE"
swift Scripts/Icon.swift .build/Clashit.iconset
iconutil -c icns .build/Clashit.iconset -o "$app/Contents/Resources/Clashit.icns"
codesign --force --options runtime --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
echo "$app"
