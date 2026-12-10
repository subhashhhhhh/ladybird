#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-57, the Home command: History > Home (⇧⌘H) and "Home" in the command bar load
# the new tab page in the current tab, which Back undoes; it is in the History menu with its shortcut. The builder must
# not edit this file. If a check is wrong, message the tester.
#
# It works through accessibility in the background, on its own profile. The command bar runs the command, as the
# menu's page items are off while a background copy has no key window.
#
# Not tested: ⇧⌘H as a key (focused; lad29 covers the menu's keys).
#
# Usage: Tests/SwiftUIFrontend/lad57_home.sh [build-dir]

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
# Use the spelling CMake recorded. The volume ignores case, but the path comparisons below don't, and a shell can reach
# this folder as .../developer/ladybird as well as .../Developer/ladybird.
if [[ -f "$BUILD_DIR/CMakeCache.txt" ]]; then
    cmake_source="$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$BUILD_DIR/CMakeCache.txt")"
    cmake_build="$(sed -n 's/^CMAKE_CACHEFILE_DIR:INTERNAL=//p' "$BUILD_DIR/CMakeCache.txt")"
    [[ -n "$cmake_source" && "$cmake_source" -ef "$SOURCE_DIR" ]] && SOURCE_DIR="$cmake_source"
    [[ -n "$cmake_build" && "$cmake_build" -ef "$BUILD_DIR" ]] && BUILD_DIR="$cmake_build"
fi
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad57-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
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
SERVER_PID=""
cleanup() {
    for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null; done
    [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    if [[ -n "${KEEP_WORK:-}" ]]; then echo "Kept $WORK"; else rm -rf "${WORK:?}"; fi
}
trap cleanup EXIT

echo "LAD-57 acceptance suite"
echo "  build: $BUILD_DIR"

# ---------------------------------------------------------------------------------------------------------------------
section "0. Setup"

D="$WORK/axdriver"
if ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/AXDriver.swift" -o "$D" >"$WORK/axdriver.log" 2>&1; then
    fail "driver-compiles" "$(grep -m3 error "$WORK/axdriver.log" | tr '\n' ' ')"
    exit 1
fi
"$D" "$$" windows >/dev/null 2>"$WORK/trust.log"
if [[ $? -eq 4 ]]; then
    fail "accessibility-permission" "the terminal running this suite needs Accessibility permission (System Settings > Privacy & Security)"
    exit 1
fi
pass "driver-ready"

python3 -I "$SOURCE_DIR/Tests/SwiftUIFrontend/lad10_server.py" "$WORK/port" "$WORK/requests.log" >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 20); do [[ -s "$WORK/port" ]] && break; sleep 0.25; done
PORT="$(cat "$WORK/port" 2>/dev/null)"
if [[ -z "$PORT" ]]; then
    fail "server-starts" "$(head -3 "$WORK/server.log")"
    exit 1
fi
B="http://127.0.0.1:$PORT"
pass "server-starts"
: >"$WORK/requests.log"

requests() { grep -c -- "^$1\$" "$WORK/requests.log"; } # exact path -> how many times it was requested

# Starts the app in the background with the given arguments; sets P to its pid (new pids only, so another copy that is
# already running is never mistaken for ours). Returns 1 if it never started.
launch() {
    P=""
    local before
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -z "$P" ]] && return 1
    STARTED_PIDS+=" $P"
    return 0
}
# Ends one app this suite started, and waits for it.
finish() {
    local pid="$1"
    "$D" "$pid" quit >/dev/null 2>&1 || kill -TERM "$pid" 2>/dev/null
    for _ in $(seq 1 40); do kill -0 "$pid" 2>/dev/null || return 0; sleep 0.25; done
    kill -TERM "$pid" 2>/dev/null
    sleep 2
    kill -9 "$pid" 2>/dev/null
}
read_() { "$D" "$P" read "$1" 2>/dev/null; }
has() { "$D" "$P" exists "$1" 2>/dev/null; }
# wait_for <seconds> <identifier> <expected text>: true once the element shows exactly that text.
wait_for() {
    local deadline=$(($(date +%s) + $1))
    while :; do
        [[ "$(read_ "$2")" == "$3" ]] && return 0
        [[ $(date +%s) -ge $deadline ]] && return 1
        sleep 0.2
    done
}
# wait_state <seconds> <regex>: true once the tab-state line matches.
wait_state() {
    local deadline=$(($(date +%s) + $1))
    while :; do
        [[ "$(read_ tab-state)" =~ $2 ]] && return 0
        [[ $(date +%s) -ge $deadline ]] && return 1
        sleep 0.1
    done
}
submit() { "$D" "$P" submit address-field "$1"; }
# Not while being edited, the address field shows the site (LAD-13): for http(s), the host and port.
SITE="127.0.0.1:$PORT"
LSITE="localhost:$PORT"
L="http://localhost:$PORT"
show() { echo "url='$(read_ tab-url)' title='$(read_ tab-title)' field='$(read_ address-field)' state='$(read_ tab-state)'"; }
is_() { local want="$1"; shift; [[ "$("$@")" == "$want" ]]; }
until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.2; done; }
rows() { "$D" "$P" count tab-row 2>/dev/null; }
cmd() { "$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.4; "$D" "$P" type command-bar-field "$1" >/dev/null 2>&1; sleep 0.8; "$D" "$P" submit command-bar-field "$1" >/dev/null 2>&1; sleep 0.8; }
url_() { read_ tab-url; }

section "1. Home"

launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" "$B/a.html" || { fail "app-starts"; exit 1; }
until_ 30 has address-field
wait_for 15 tab-title "Page A"
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.4; "$D" "$P" submit command-bar-field "$B/b.html" >/dev/null 2>&1
wait_for 10 tab-title "Page B"
hist="$("$D" "$P" menu-items History 2>/dev/null)"
expect "history-menu-has-home" "History: $(cut -f1,2 <<<"$hist" | paste -sd ';' -)" bash -c "awk -F '\t' '\$1 == \"Home\" && \$2 == \"⇧⌘H\" { f = 1 } END { exit !f }' <<<\"\$0\"" "$hist"
n0="$(rows)"
cmd "Home"
expect "home-loads-the-new-tab-page" "$(show)" until_ 5 bash -c "[[ \"\$('$D' $P read tab-url)\" == about:newtab* ]]"
expect "in-the-same-tab" "rows $n0 then $(rows)" is_ "$n0" rows
expect "the-command-bar-closed" "command-bar still there" until_ 3 bash -c "! '$D' $P exists command-bar"
"$D" "$P" press tab-back >/dev/null 2>&1
expect "back-returns-to-the-page" "$(show)" wait_for 10 tab-title "Page B"
# The command bar offers it by its other names.
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.4; "$D" "$P" type command-bar-field "start page" >/dev/null 2>&1; sleep 1
expect "start-page-finds-home" "rows: $("$D" "$P" labels command-bar-row 2>/dev/null | paste -sd '|' -)" until_ 3 bash -c "'$D' $P labels command-bar-row | grep -q -x Home"
"$D" "$P" focus page-view >/dev/null 2>&1
finish "$P"

sleep 3
new_crashes="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' ')"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_crashes" test -z "$new_crashes"
printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then printf 'Failed:\n'; printf '  %s\n' "${FAILED_NAMES[@]}"; exit 1; fi
