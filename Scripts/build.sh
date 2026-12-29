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
sign_args=(--force --options runtime --sign "$identity")
if [[ "$identity" != "-" ]]; then
    sign_args+=(--timestamp)
fi
mkdir -p "$app/Contents/"{MacOS,Resources,Library/LaunchDaemons}
Scripts/prepare-mihomo.sh "$(lipo "$bin/Clashit" -archs)" "$app/Contents"
codesign "${sign_args[@]}" --identifier app.clashit.macos.mihomo "$app/Contents/MacOS/mihomo"
cp "$bin/ClashitTunnel" "$app/Contents/MacOS/"
cp Resources/app.clashit.macos.tunnel.plist "$app/Contents/Library/LaunchDaemons/"
codesign "${sign_args[@]}" --identifier app.clashit.macos.tunnel "$app/Contents/MacOS/ClashitTunnel"
cp "$bin/Clashit" "$app/Contents/MacOS/Clashit"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [[ -n "${CLASHIT_VERSION:-}" ]]; then
    version="${CLASHIT_VERSION#v}"
    plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
fi
if [[ -n "${CLASHIT_BUILD:-}" ]]; then
    plutil -replace CFBundleVersion -string "$CLASHIT_BUILD" "$app/Contents/Info.plist"
fi
if [[ -n "${CLASHIT_TEAM_ID:-}" ]]; then
    plutil -replace ClashitTeamIdentifier -string "$CLASHIT_TEAM_ID" "$app/Contents/Info.plist"
fi
if [[ -n "${CLASHIT_RELEASE_REPO:-}" ]]; then
    plutil -replace ClashitReleaseRepository -string "$CLASHIT_RELEASE_REPO" "$app/Contents/Info.plist"
fi
cp -f "$scratch/checkouts/Yams/LICENSE" "$app/Contents/Resources/Yams-LICENSE"
for lproj in Sources/ClashL10n/Resources/*.lproj; do
    name="$(basename "$lproj")"
    rm -rf "$app/Contents/Resources/$name"
    cp -R "$lproj" "$app/Contents/Resources/$name"
done
swiftc Scripts/Icon.swift Sources/Clashit/IconArtwork.swift -o "$scratch/ClashitIconExporter"
"$scratch/ClashitIconExporter" "$scratch/Clashit.iconset"
iconutil -c icns "$scratch/Clashit.iconset" -o "$app/Contents/Resources/Clashit.icns"
codesign "${sign_args[@]}" "$app"
codesign --verify --deep --strict "$app"
echo "$app"
