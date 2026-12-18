#!/bin/bash
# Builds harmless installers for trying `appscope install` and `appscope watch`:
#   build/test/AppScope Sample.dmg   a disk image with "AppScope Sample.app" (copy install)
#   build/test/AppScope Sample.pkg   a package: the app in /Applications, a disabled LaunchAgent,
#                                    and a postinstall script that writes a preference file
# Remove everything they install with scripts/remove-test-installs.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=build/test
rm -rf "$OUT" && mkdir -p "$OUT/root/Applications" "$OUT/root/Library/LaunchAgents" "$OUT/scripts"

APP="$OUT/root/Applications/AppScope Sample.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchAgents"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.example.appscope.sample</string>
  <key>CFBundleName</key><string>AppScope Sample</string>
  <key>CFBundleExecutable</key><string>sample</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>100</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>Sample: reads files on the Desktop.</string>
</dict></plist>
PLIST
printf '#!/bin/sh\nexec sleep 3600\n' > "$APP/Contents/MacOS/sample"
chmod +x "$APP/Contents/MacOS/sample"
AGENT='<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.example.appscope.sample.agent</string>
  <key>ProgramArguments</key><array><string>/Applications/AppScope Sample.app/Contents/MacOS/sample</string></array>
  <key>Disabled</key><true/>
  <key>RunAtLoad</key><false/>
</dict></plist>'
echo "$AGENT" > "$APP/Contents/Library/LaunchAgents/com.example.appscope.sample.agent.plist"
echo "$AGENT" > "$OUT/root/Library/LaunchAgents/com.example.appscope.sample.agent.plist"
codesign --force --sign - "$APP" >/dev/null 2>&1

cat > "$OUT/scripts/postinstall" <<'SH'
#!/bin/sh
# Sample postinstall: writes a system-wide preference, as many vendor packages do.
/usr/bin/defaults write /Library/Preferences/com.example.appscope.sample ServerURL "https://example.invalid"
/usr/bin/defaults write /Library/Preferences/com.example.appscope.sample AutoUpdate -bool false
exit 0
SH
chmod +x "$OUT/scripts/postinstall"

pkgbuild --root "$OUT/root" --scripts "$OUT/scripts" --identifier com.example.appscope.sample.pkg \
  --version 1.0.0 --install-location / "$OUT/AppScope Sample.pkg" >/dev/null
mkdir -p "$OUT/dmg" && cp -R "$APP" "$OUT/dmg/"
hdiutil create -quiet -volname "AppScope Sample" -srcfolder "$OUT/dmg" -ov -format UDZO "$OUT/AppScope Sample.dmg"
rm -rf "$OUT/dmg"
# Don't leave a copy of the app behind: PackageKit would "relocate" the install onto it
# (same bundle ID) instead of installing to /Applications.
rm -rf "$OUT/root" "$OUT/scripts"
echo "Built $OUT/AppScope Sample.pkg and $OUT/AppScope Sample.dmg"
