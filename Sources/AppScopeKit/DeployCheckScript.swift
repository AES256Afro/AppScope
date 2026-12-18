import Foundation

extension DeployPlan {
    public enum CheckFormat: String, Sendable {
        /// Jamf Pro extension attribute: prints `<result>…</result>`.
        case jamf
        /// Intune custom attribute (macOS shell script): prints the value alone.
        case intune
    }

    /// A self-contained bash script that checks a target Mac against this export, for a Jamf
    /// extension attribute or an Intune custom attribute. It needs nothing but macOS (no AppScope
    /// on the target) and reports `PASS`, `NOT INSTALLED`, or `FAIL: ` and what differs.
    public func checkScript(for format: CheckFormat) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let expectedPrefs: [String: [String: Any]] = preferences().mapValues { $0.mapValues(\.jsonObject) }
        let prefsJSON = (try? JSONSerialization.data(withJSONObject: expectedPrefs, options: [.sortedKeys])) ?? Data("{}".utf8)
        let home = AppSettings.home
        let files = settings.files.filter { selectedFiles.contains($0.path) && $0.path.hasPrefix(home + "/") }
            .map { String($0.path.dropFirst(home.count + 1)) }
        let where_ = format == .jamf
            ? "# Jamf Pro: Settings › Computer management › Extension attributes › New. Data type String, input type Script; paste this file.\n# Then make a smart group where this attribute is not PASS."
            : "# Intune: Devices › macOS › Custom attributes › Add. Upload this file, data type String; it runs as root about every 8 hours.\n# Report: Devices › macOS › Custom attributes › this attribute › Device status."
        let output = format == .jamf ? "echo \"<result>$1</result>\"" : "echo \"$1\""
        return """
        #!/bin/bash
        # Checks that \(appName) is installed and set up like export \(exportID) (\(AppScope.productName) \(AppScope.version)).
        \(where_)
        # Prints PASS, NOT INSTALLED, or FAIL: and up to five differences. Needs only macOS; runs as root.

        APP=\(q(appPath))
        BUNDLE_ID=\(q(bundleID))
        MIN_VERSION=\(q(requirements.version ?? ""))
        TEAM_ID=\(q(teamID ?? ""))
        NOTARIZED=\(requirements.notarized == true ? 1 : 0)
        PROFILE_ID=\(q(profileIdentifier))
        EXPORT_ID=\(q(exportID))
        PREFS_B64=\(q(prefsJSON.base64EncodedString()))
        FILES=(\(files.map(q).joined(separator: " ")))

        report() { \(output); exit 0; }
        FAILS=()
        fail() { FAILS+=("$1"); }

        # Same version or newer, compared number by number (1.10 > 1.9).
        version_ge() {
          local IFS=.; local -a a=($1) b=($2); local i
          for ((i = 0; i < ${#b[@]}; i++)); do
            local x=${a[i]:-0} y=${b[i]:-0}; x=${x//[^0-9]/}; y=${y//[^0-9]/}
            (( 10#${x:-0} > 10#${y:-0} )) && return 0
            (( 10#${x:-0} < 10#${y:-0} )) && return 1
          done
          return 0
        }

        [ -d "$APP" ] || report "NOT INSTALLED"
        INFO="$APP/Contents/Info.plist"
        id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO" 2>/dev/null)"
        [ "$id" = "$BUNDLE_ID" ] || fail "bundle ID is $id"
        version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO" 2>/dev/null)"
        if [ -n "$MIN_VERSION" ] && ! version_ge "$version" "$MIN_VERSION"; then fail "version $version is older than $MIN_VERSION"; fi
        if ! /usr/bin/codesign --verify "$APP" 2>/dev/null; then fail "signature is not valid"; fi
        if [ -n "$TEAM_ID" ]; then
          team="$(/usr/bin/codesign -dv "$APP" 2>&1 | /usr/bin/awk -F= '/^TeamIdentifier=/{print $2}')"
          [ "$team" = "$TEAM_ID" ] || fail "signed by team ${team:-none}, expected $TEAM_ID"
        fi
        if [ "$NOTARIZED" -eq 1 ] && ! /usr/sbin/spctl -a -vv -t exec "$APP" 2>&1 | /usr/bin/grep -q 'source=Notarized'; then
          fail "not accepted as notarized by Gatekeeper"
        fi

        # The configuration profile (installed by MDM, or by hand).
        if ! /usr/bin/profiles list -all 2>/dev/null | /usr/bin/grep -qF "$PROFILE_ID"; then fail "profile $PROFILE_ID not installed"; fi

        USER_NOW="$(/usr/bin/stat -f%Su /dev/console)"
        if [ -n "$USER_NOW" ] && [ "$USER_NOW" != "root" ] && [ "$USER_NOW" != "loginwindow" ]; then
          USER_HOME="$(/usr/bin/dscl . -read "/Users/$USER_NOW" NFSHomeDirectory 2>/dev/null | /usr/bin/awk '{print $2}')"
          # Preferences as the user sees them (managed values included), compared with the export.
          drift="$(/usr/bin/sudo -u "$USER_NOW" /usr/bin/osascript -l JavaScript - "$PREFS_B64" <<'JXA' 2>/dev/null
        ObjC.import('Foundation')
        function run(argv) {
          var want = JSON.parse($.NSString.alloc.initWithDataEncoding($.NSData.alloc.initWithBase64EncodedStringOptions(argv[0], 0), 4).js)
          var off = []
          function same(a, b) { return JSON.stringify(a) === JSON.stringify(b) }
          for (var domain in want) {
            var d = $.NSUserDefaults.alloc.initWithSuiteName(domain)
            for (var key in want[domain]) {
              var v = d.objectForKey(key)
              var have = (v === undefined || v === null || (v.isNil && v.isNil())) ? null : ObjC.deepUnwrap(v)
              if (!same(have, want[domain][key])) off.push(key)
            }
          }
          return off.join(',')
        }
        JXA
        )"
          [ -z "$drift" ] || fail "preferences differ: $drift"
          if [ ${#FILES[@]} -gt 0 ] && [ -n "$USER_HOME" ]; then
            for f in "${FILES[@]}"; do [ -f "$USER_HOME/$f" ] || fail "missing ~/$f"; done
          fi
        fi

        if [ ${#FAILS[@]} -eq 0 ]; then report "PASS"; fi
        msg="FAIL: ${FAILS[0]}"
        for ((i = 1; i < ${#FAILS[@]} && i < 5; i++)); do msg="$msg; ${FAILS[i]}"; done
        [ ${#FAILS[@]} -gt 5 ] && msg="$msg; and $(( ${#FAILS[@]} - 5 )) more"
        report "$msg"

        """
    }
}

extension PlistValue {
    /// The value as JSON would hold it (dates as ISO 8601 text, data as base64), for comparisons
    /// in scripts.
    var jsonObject: Any {
        switch self {
        case .string(let s): return s
        case .integer(let i): return i
        case .real(let r): return r
        case .bool(let b): return b
        case .date(let d): return ISO8601DateFormatter().string(from: d)
        case .data(let d): return d.base64EncodedString()
        case .array(let a): return a.map(\.jsonObject)
        case .dict(let d): return d.mapValues(\.jsonObject)
        }
    }
}
