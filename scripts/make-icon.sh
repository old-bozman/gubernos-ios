#!/bin/bash
# The app icon from the web app's icon (gubernos public/icons) → Gubernos/Assets.xcassets/AppIcon (one 1024 px image).
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
GUBERNOS_APP="${GUBERNOS_APP:-$HERE/../gubernos}"
SET="$HERE/Gubernos/Assets.xcassets/AppIcon.appiconset"
mkdir -p "$SET"
# render the SVG at full size (Quick Look); fall back to upscaling the 512 px PNG
tmp=$(mktemp -d)
if qlmanage -t -s 1024 -o "$tmp" "$GUBERNOS_APP/public/icons/icon.svg" >/dev/null 2>&1 && [[ -f "$tmp/icon.svg.png" ]]; then
  sips -s format png -z 1024 1024 "$tmp/icon.svg.png" --out "$SET/icon-1024.png" >/dev/null
else
  sips -s format png -z 1024 1024 "$GUBERNOS_APP/public/icons/icon-512.png" --out "$SET/icon-1024.png" >/dev/null
fi
rm -rf "$tmp"
cat > "$SET/Contents.json" <<'J'
{ "images": [ { "filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024" } ], "info": { "author": "xcode", "version": 1 } }
J
cat > "$HERE/Gubernos/Assets.xcassets/Contents.json" <<'J'
{ "info": { "author": "xcode", "version": 1 } }
J
# the watch app: the same image (GubernosWatch/Assets.xcassets)
WSET="$HERE/GubernosWatch/Assets.xcassets/AppIcon.appiconset"
mkdir -p "$WSET"
cp "$SET/icon-1024.png" "$WSET/icon-1024.png"
cat > "$WSET/Contents.json" <<'J'
{ "images": [ { "filename": "icon-1024.png", "idiom": "universal", "platform": "watchos", "size": "1024x1024" } ], "info": { "author": "xcode", "version": 1 } }
J
cat > "$HERE/GubernosWatch/Assets.xcassets/Contents.json" <<'J'
{ "info": { "author": "xcode", "version": 1 } }
J
