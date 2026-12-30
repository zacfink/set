#!/bin/bash
# Builds ~/Applications/Set.app from main.swift. Needs Xcode command line tools.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/Set.app"; C="$APP/Contents"
rm -rf "$APP"; mkdir -p "$C/MacOS" "$C/Resources"
swiftc -O "$HERE/main.swift" -o "$C/MacOS/Set"
"$C/MacOS/Set" --test
mkdir -p "$C/Resources/songs"; cp "$HERE"/songs/*.mp3 "$C/Resources/songs/" 2>/dev/null || true  # the two songs Set opens with (not in git)
cp "$HERE/Set.icns" "$C/Resources/"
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
~/Projects/letter-icons/glass/apply.sh Set "$APP" keep 2>/dev/null || true  # my layered icon, if this Mac has it
echo "$APP"
