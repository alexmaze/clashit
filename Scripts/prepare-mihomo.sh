#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
arch="$1"
out="$2"
lock=Resources/Mihomo.lock.json
tag=$(plutil -extract tag raw "$lock")
name=$(plutil -extract "$arch.file" raw "$lock")
sha=$(plutil -extract "$arch.sha256" raw "$lock")
cache="${CLASHIT_KERNEL_CACHE:-.build/mihomo}"
mkdir -p "$cache" "$out/MacOS" "$out/Resources"
tmp=$(mktemp -d "$cache/.prepare.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
archive="$cache/$name"
if [[ ! -f "$archive" ]]; then
    curl --fail --location --silent --show-error --retry 2 --max-time 180 --proto '=https' \
        "https://github.com/MetaCubeX/mihomo/releases/download/$tag/$name" -o "$tmp/download"
    archive="$tmp/download"
fi
if [[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" != "$sha" ]]; then
    echo "Mihomo SHA-256 mismatch: $archive" >&2
    exit 1
fi
gzip -dc "$archive" > "$tmp/mihomo"
lipo "$tmp/mihomo" -verify_arch "$arch"
if [[ "$archive" == "$tmp/download" ]]; then mv "$archive" "$cache/$name"; fi
install -m 755 "$tmp/mihomo" "$out/MacOS/mihomo"
cp "$lock" Resources/Mihomo-LICENSE "$out/Resources/"
cat > "$out/Resources/Mihomo-NOTICE" <<NOTICE
Mihomo $tag — MetaCubeX / Mihomo contributors. GNU GPL v3, see Mihomo-LICENSE.
Unmodified upstream executable (signed during packaging).
Source and build scripts: https://github.com/MetaCubeX/mihomo/tree/$tag
Source archive: https://github.com/MetaCubeX/mihomo/archive/refs/tags/$tag.tar.gz
NOTICE
