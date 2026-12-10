#!/usr/bin/env bash
#
# TESTER-OWNED regression suite for the crash of 2026-12-10: the installed build ended (SIGABRT in AppKit's
# performKeyEquivalent:) when ⌘, was pressed while the page view held the keyboard with no page behind it. The builder
# must not edit this file. If a check is wrong, message the tester.
#
# Keys are pressed where there is no page to take them: the window with no tab, one of Spinne's own pages (Settings)
# over the engine's hidden page, and a window just restored. In each: ⌘, (the user's key), a held key with its
# repeats, plain typing, and seventy shortcuts no menu has. The app must live through all of it, leave no crash report,
# and ⌘, must show Settings. Afterwards a real page must still get what is typed: the fix must not leave the page deaf.
#
# The whole suite takes over the keyboard and brings a test copy to the front, so it runs only with FOCUS_OK=1, given
# the user's OK. Keys are posted only while the test copy is frontmost (InputPoster refuses otherwise).
#
# Usage: FOCUS_OK=1 Tests/SwiftUIFrontend/lad_keys_without_page.sh [build-dir]

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"

echo "Keys without a page: regression suite"
echo "  build: $BUILD_DIR"
if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this suite takes over the keyboard. Run it with FOCUS_OK=1, with the user's OK."
    exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad-keys.XXXXXX")"
# Only the test build's reports (by its bundle identifier; a report hides the path under the home folder): the user's
# own Spinne (/Applications) may crash while a suite runs.
crash_reports() { local f; for f in ~/Library/Logs/DiagnosticReports/Spinne-*; do [[ -f "$f" ]] && grep -q -m1 -F '"CFBundleIdentifier":"org.spinne.Spinne.Development"' "$f" 2>/dev/null && basename "$f"; done | sort; }
CRASH_REPORTS_BEFORE="$(crash_reports)"
PROFILE="$WORK/profile"
DEFAULTS_DOMAIN="org.spinne.Spinne.Development"
defaults export "$DEFAULTS_DOMAIN" "$WORK/defaults.plist" 2>/dev/null

PASSED=0
FAILED=0
FAILED_NAMES=()
pass() { PASSED=$((PASSED + 1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() {
    FAILED=$((FAILED + 1))
    FAILED_NAMES+=("$1")
    printf '  \033[31mFAIL\033[0m %s\n' "$1"
    [[ -n "${2:-}" ]] && printf '       %s\n' "$2"
}
expect() { local name="$1" detail="$2"; shift 2; if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name" "$detail"; fi; }
section() { printf '\n== %s\n' "$1"; }

STARTED_PIDS=""
cleanup() {
    for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null; done
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    if [[ -n "${KEEP_WORK:-}" ]]; then echo "Kept $WORK"; else rm -rf "${WORK:?}"; fi
}
trap cleanup EXIT

# ---------------------------------------------------------------------------------------------------------------------
section "0. Setup"

D="$WORK/axdriver"; X="$WORK/inputposter"
if ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/AXDriver.swift" -o "$D" >"$WORK/compile.log" 2>&1 ||
    ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >>"$WORK/compile.log" 2>&1; then
    fail "tools-compile" "$(grep -m3 error "$WORK/compile.log" | tr '\n' ' ')"
    exit 1
fi
pass "tools-compile"
"$D" $$ windows >/dev/null 2>&1
if [[ $? -eq 4 ]]; then
    fail "accessibility-permission" "the terminal running this suite needs Accessibility permission"
    exit 1
fi

# A page that says in its title what was typed into it.
mkdir -p "$WORK/pages"
cat >"$WORK/pages/typed.html" <<'PAGE'
<!doctype html><title>typed nothing</title>
<body style="margin:0"><textarea id="t" autofocus style="width:100vw;height:100vh;font-size:30px"></textarea>
<script>const t = document.getElementById("t"); t.addEventListener("input", () => { document.title = "typed " + t.value; });</script>
PAGE
PAGE_URL="file://$WORK/pages/typed.html"

launch() {
    P=""
    local before
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g "$APP" --args -LadybirdSkipWelcome YES -ApplePersistenceIgnoreState YES -LadybirdCompactMode NO --profile-path "$PROFILE" "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -z "$P" ]] && return 1
    STARTED_PIDS+=" $P"
    return 0
}
finish() {
    "$D" "$P" quit >/dev/null 2>&1 || kill -TERM "$P" 2>/dev/null
    for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || return 0; sleep 0.25; done
    kill -9 "$P" 2>/dev/null
    sleep 1
    return 1
}
until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.25; done; }
has() { "$D" "$P" exists "$1" 2>/dev/null; }
alive() { kill -0 "$P" 2>/dev/null; }
title() { "$D" "$P" window-title 2>/dev/null; }
title_is() { [[ "$(title)" == "$1" ]]; }
front() {
    "$X" activate "$P" >/dev/null 2>&1
    for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    return 1
}
k() { "$X" key "$P" "$@" 2>/dev/null; sleep 0.15; }
new_crashes() { comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' '; }
# The keys of the crash and around it, in whatever the window shows now. <label>
storm() {
    local label="$1" i
    # A key held down: the first press and thirty repeats.
    "$X" hold "$P" j 2900 2>/dev/null
    expect "$label-lives-through-a-held-key" "the app ended" alive
    "$X" type "$P" "the quick brown fox 0123456789" 2>/dev/null
    expect "$label-lives-through-typing" "the app ended" alive
    # Seventy shortcuts that no menu has: more than the 63 the crash needed.
    for i in $(seq 1 35); do "$X" key "$P" "'" cmd 2>/dev/null; "$X" key "$P" ";" cmd,opt 2>/dev/null; done
    sleep 0.5
    expect "$label-lives-through-seventy-unused-shortcuts" "the app ended" alive
}

# ---------------------------------------------------------------------------------------------------------------------
section "1. A window with no tab"

rm -rf "$PROFILE"; mkdir -p "$PROFILE"
if launch && until_ 30 has new-tab-button && front; then
    pass "empty-window-is-in-front"
    storm "empty-window"
    k , cmd
    expect "empty-window-lives-through-command-comma" "the app ended" alive
    expect "command-comma-shows-settings" "window title '$(title)', native-page-settings: $(has native-page-settings && echo there || echo missing)" until_ 5 has native-page-settings
    storm "settings-from-an-empty-window"
    k , cmd; k , cmd
    expect "command-comma-again-keeps-one-settings-tab" "tab rows: $("$D" "$P" count tab-row 2>/dev/null)" bash -c "[[ \$('$D' $P count tab-row) -eq 1 ]]"
    finish || fail "empty-window-quits" "still running 10 s after Quit"
else
    fail "empty-window-is-in-front" "no launch, no window, or the test copy would not come forward"
fi
expect "no-crash-report-so-far-1" "new crash reports: $(new_crashes)" bash -c "sleep 3; [[ -z \"\$(comm -13 <(echo '$CRASH_REPORTS_BEFORE') <(ls ~/Library/Logs/DiagnosticReports/ | grep '^Spinne-' | sort))\" ]]"

# ---------------------------------------------------------------------------------------------------------------------
section "2. Settings over a page, and the page afterwards"

rm -rf "$PROFILE"; mkdir -p "$PROFILE"
if launch "$PAGE_URL" && until_ 30 title_is "typed nothing" && front; then
    pass "page-is-in-front"
    k , cmd
    expect "page-lives-through-command-comma" "the app ended" alive
    expect "command-comma-shows-settings-over-a-page" "window title '$(title)'" until_ 5 has native-page-settings
    storm "settings-over-a-page"
    expect "the-hidden-page-got-none-of-it" "tab titles: $("$D" "$P" read-all tab-row 2>/dev/null | paste -sd '|' -)" bash -c "'$D' $P read-all tab-row | grep -qx 'typed nothing'"
    # Back to the page, by its tab row and with no click in the page: it must have the keyboard again (its text field
    # had it before Settings was shown).
    "$D" "$P" nth tab-row 1 press >/dev/null 2>&1
    expect "the-page-is-shown-again" "window title '$(title)'" until_ 5 title_is "typed nothing"
    front
    "$X" type "$P" "abc" 2>/dev/null
    expect "the-page-gets-what-is-typed-without-a-click" "window title '$(title)', wanted 'typed abc'" until_ 4 title_is "typed abc"
    # And after a click in it, whatever the last check found.
    read -r px py pw ph <<<"$("$D" "$P" frame page-view 2>/dev/null)"
    [[ -n "${pw:-}" ]] && "$X" click "$P" $((px + pw / 2)) $((py + ph / 2)) 2>/dev/null
    sleep 0.4
    before="$(title)"
    "$X" type "$P" "d" 2>/dev/null
    expect "the-page-gets-what-is-typed-after-a-click" "window title '$(title)', wanted '${before}d'" until_ 4 title_is "${before}d"
    # Once more through Settings and back, with the keyboard only: ⌘, then the tab's own shortcut, ⌘1.
    before="$(title)"
    k , cmd
    until_ 5 has native-page-settings
    k x; k y
    k 1 cmd
    until_ 5 bash -c "[[ \"\$('$D' $P window-title)\" == typed* ]]"
    expect "keys-typed-over-settings-never-reach-the-page" "window title '$(title)', wanted '$before'" title_is "$before"
    "$X" type "$P" "e" 2>/dev/null
    expect "the-page-has-the-keyboard-after-command-1" "window title '$(title)', wanted '${before}e'" until_ 4 title_is "${before}e"
    finish || fail "page-quits" "still running 10 s after Quit"
else
    fail "page-is-in-front" "no launch, no page, or the test copy would not come forward; window title '$(title)'"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "3. A window just restored"

# The same profile again: the tabs come back, and keys arrive before their pages have.
if launch; then
    if until_ 30 has tab-row && front; then
        k , cmd
        expect "restored-window-lives-through-command-comma" "the app ended" alive
        storm "restored-window"
        expect "restored-window-shows-settings" "window title '$(title)'" until_ 5 has native-page-settings
    else
        fail "restored-window-is-in-front" "no tab came back, or the test copy would not come forward"
    fi
    finish || fail "restored-window-quits" "still running 10 s after Quit"
else
    fail "restored-window-launches"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "Summary"

sleep 5 # ReportCrash takes a few seconds to write a report.
expect "nothing-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $(new_crashes)" test -z "$(new_crashes)"
echo
echo "$PASSED passed, $FAILED failed"
if [[ $FAILED -gt 0 ]]; then
    echo "Failed:"
    for n in "${FAILED_NAMES[@]}"; do echo "  $n"; done
    exit 1
fi
