#!/bin/bash
# Removes what scripts/make-test-installers.sh's installers put on the Mac.
# Use sudo if you installed the .pkg (it writes to /Applications and /Library).
rm -rf "/Applications/AppScope Sample.app" "$HOME/Applications/AppScope Sample.app" "$(dirname "$0")/../build/test/root"
rm -f /Library/LaunchAgents/com.example.appscope.sample.agent.plist /Library/Preferences/com.example.appscope.sample.plist
pkgutil --forget com.example.appscope.sample.pkg >/dev/null 2>&1 || true
echo "Removed the AppScope Sample test installs."
