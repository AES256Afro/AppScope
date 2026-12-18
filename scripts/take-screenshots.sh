#!/bin/bash
# Builds a screenshot library of AppScope in screenshots/.
# Captures only AppScope's own windows (screencapture -l <window id>), never the whole screen.
# Needs Screen Recording permission for your terminal (System Settings › Privacy & Security).
set -uo pipefail
exec 2> >(grep -v Terminated >&2)
cd "$(dirname "$0")/.."
OUT=screenshots
APP=build/AppScope.app/Contents/MacOS/AppScope
CLI=.build/release/appscope
mkdir -p "$OUT" .build
swiftc -O -o .build/winlist scripts/winlist.swift 2>/dev/null || { echo "couldn't build winlist"; exit 1; }

# The app's main process: its executable is <App>.app/Contents/MacOS/<name> of the outermost app.
pid_of() { "$CLI" list --json 2>/dev/null | /usr/bin/python3 -c "
import json,sys,re
want=sys.argv[1]
ps=[p for p in json.load(sys.stdin) if (p.get('bundle') or {}).get('identifier')==want
    and re.match(r'^/Applications/[^/]+\.app/Contents/MacOS/[^/]+$', p.get('executablePath') or '')]
ps.sort(key=lambda p:p['pid']); print(ps[0]['pid'] if ps else '')" "$1"; }

# shot <file> <seconds to wait> <which: main|sheet> <launch args...>
shot() {
  local file=$1 wait=$2 which=$3; shift 3
  pkill -x AppScope 2>/dev/null; sleep 1
  # Light unless the shot asks otherwise, so the set doesn't depend on the Mac's appearance.
  case " $* " in *" -Appearance "*) ;; *) set -- "$@" -Appearance light ;; esac
  APPSCOPE_CHECKS="$PWD/checks" "$APP" "$@" >/dev/null 2>&1 &
  local app=$!
  sleep "$wait"
  local ids; ids=$(.build/winlist "$app") || { echo "  $file: no AppScope window"; return; }
  local id
  if [ "$which" = main ]; then id=$(echo "$ids" | head -1 | cut -d' ' -f1)
  else id=$(echo "$ids" | sed -n 2p | cut -d' ' -f1); [ -z "$id" ] && id=$(echo "$ids" | head -1 | cut -d' ' -f1); fi
  screencapture -x -o -l "$id" "$OUT/$file" && echo "  $OUT/$file"
}

CLAUDE=$(pid_of com.anthropic.claudefordesktop)
CHROME=$(pid_of com.google.Chrome)
[ -z "$CLAUDE" ] && { echo "Claude isn't running; open it first."; exit 1; }
echo "Claude PID $CLAUDE, Chrome PID ${CHROME:-not running}"

shot 01-overview.png        8 main  -AppScopeSelect "$CLAUDE" -AppScopeFilter Claude -AppScopeTab overview
shot 02-output-logs.png     9 main  -AppScopeSelect "$CLAUDE" -AppScopeFilter Claude -AppScopeTab output
shot 03-dependencies.png    8 main  -AppScopeSelect "$CLAUDE" -AppScopeFilter Claude -AppScopeTab dependencies
shot 04-logs-and-files.png  8 main  -AppScopeSelect "$CLAUDE" -AppScopeFilter Claude -AppScopeTab logs
shot 05-network.png         9 main  -AppScopeSelect "$CLAUDE" -AppScopeFilter Claude -AppScopeTab network
shot 06-health.png          8 main  -AppScopeSelect "$CLAUDE" -AppScopeFilter Claude -AppScopeTab health
[ -n "$CHROME" ] && shot 07-health-check-profile.png 9 main -AppScopeSelect "$CHROME" -AppScopeFilter Chrome -AppScopeTab health
shot 08-export-configuration.png 10 sheet -AppScopeSelect "$CLAUDE" -AppScopeFilter Claude -AppScopeSheet deploy
shot 09-run-all-checks.png  12 sheet -AppScopeFilter Claude -AppScopeSheet checks
[ -f ~/Downloads/Claude.pkg ] && shot 10-install-preflight.png 14 sheet -AppScopeFilter Claude -AppScopeSheet "install:$HOME/Downloads/Claude.pkg"
shot 11-settings-branding.png 9 sheet -AppScopeFilter Claude -AppScopeSheet settings -AppScopeSettingsTab branding
shot 12-settings-appearance.png 9 sheet -AppScopeFilter Claude -AppScopeSheet settings -AppScopeSettingsTab appearance
shot 13-dark-mode.png       8 main  -AppScopeSelect "$CLAUDE" -AppScopeFilter Claude -AppScopeTab overview -Appearance dark
pkill -x AppScope

# The command line, as text.
{ echo '$ appscope export-config Claude --list'; "$CLI" export-config Claude --list; } > "$OUT/cli-export-config.txt" 2>&1
{ echo '$ appscope install --preflight ~/Downloads/Claude.pkg'; "$CLI" install --preflight ~/Downloads/Claude.pkg; } > "$OUT/cli-install-preflight.txt" 2>&1
{ echo '$ appscope check --checks checks'; "$CLI" check --checks checks; } > "$OUT/cli-check.txt" 2>&1
{ echo '$ appscope profile Claude'; "$CLI" profile Claude --no-files; } > "$OUT/cli-profile.txt" 2>&1
echo "Done: $OUT/"
