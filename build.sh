#!/bin/bash
# Builds ~/Applications/Set.app from main.swift, with an S + orange dot icon. Needs Xcode command line tools.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/Set.app"; C="$APP/Contents"
rm -rf "$APP"; mkdir -p "$C/MacOS" "$C/Resources"
swiftc -O "$HERE/main.swift" -o "$C/MacOS/Set"
"$C/MacOS/Set" --test
mkdir -p "$C/Resources/songs"; cp "$HERE"/songs/*.mp3 "$C/Resources/songs/" 2>/dev/null || true  # the two songs Set opens with (not in git)
T="$(mktemp -d)"; python3 ~/Projects/letter-icons/icon.py S "#ff9f0a" "$T/set" 1024 --bg "#000000" --ink "#ffffff" >/dev/null
mkdir -p "$T/Set.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$T/set-1024.png" --out "$T/Set.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$T/set-1024.png" --out "$T/Set.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$T/Set.iconset" -o "$C/Resources/Set.icns"
cat > "$C/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Set</string>
  <key>CFBundleIdentifier</key><string>dev.zac.set</string>
  <key>CFBundleExecutable</key><string>Set</string>
  <key>CFBundleIconFile</key><string>Set</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
~/Projects/letter-icons/glass/apply.sh Set "$APP" keep || true  # layered icon
echo "$APP"
