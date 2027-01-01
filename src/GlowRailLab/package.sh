#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p ../../build
out=$(mktemp -d "$PWD/../../build/Kajo.XXXXXX")
app="$out/Kajo.app"
root="$app/Contents"
res="$root/Resources"
mkdir -p "$root/MacOS" "$res/marks"
KAJO_REQUIRE_ZSTD=1 sh make.sh "$root/MacOS/Kajo" "$res"
cp panel.html "$res/"
cp Agent-Visor-LICENSE.txt "$res/"
cp marks/*.png marks/*.txt "$res/marks/"

icons="$out/Kajo.iconset"
mkdir -p "$icons"
for side in 16 32 128 256 512; do
  for scale in 1 2; do
    size=$((side * scale))
    suffix=""
    if [ "$scale" -eq 2 ]; then suffix="@2x"; fi
    sips -s format png -z "$size" "$size" ../../website/dist/icon.svg \
      --out "$icons/icon_${side}x${side}${suffix}.png" >/dev/null
  done
done
iconutil -c icns "$icons" -o "$res/Kajo.icns"
cat > "$root/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Kajo</string>
  <key>CFBundleDisplayName</key><string>Kajo</string>
  <key>CFBundleExecutable</key><string>Kajo</string>
  <key>CFBundleIdentifier</key><string>local.sessionsidebar.glowrail23</string>
  <key>CFBundleIconFile</key><string>Kajo.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>点击 Codex CLI 会话时，Kajo 需要选择原终端窗口、标签页和分屏。</string>
</dict></plist>
PLIST
chmod -R u+rwX,go+rX "$app"
plutil -lint "$root/Info.plist"
cmp panel.html "$res/panel.html"
for mark in marks/*; do cmp "$mark" "$res/$mark"; done
"$root/MacOS/Kajo" --offline
ditto -c -k --keepParent --norsrc "$app" "$out/Kajo-Mac.zip"
unzip -tq "$out/Kajo-Mac.zip"
printf '%s\n' "$app"
