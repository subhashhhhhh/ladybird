#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-38 (page zoom), LAD-41 (settings, appearance and internal pages) and LAD-46
# (no software updater pointed at Ladybird's feed). The builder must not edit this file. If a check is wrong, message
# the tester.
#
# LAD-38: View > Zoom In, Zoom Out and Actual Size change the page's zoom (the tab state's "zoom N%" and the page's own
# devicePixelRatio), per tab; run from the command bar, as the menu is off with no key window. LAD-41/76: Settings… opens Spinne's Settings in a tab, once; about:version loads; a page sees the app's
# light or dark appearance through prefers-color-scheme. LAD-46: the app carries no Sparkle and no Ladybird appcast.
#
# It works through accessibility in the background, on its own profile.
#
# Not tested: two-finger swipe and pinch (they need a real trackpad), the scrollbar style, the accent colour.
#
# Usage: Tests/SwiftUIFrontend/lad38_41_46_zoom_settings_updates.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad38-41-46-tests.XXXXXX")"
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

echo "LAD-38, LAD-41 and LAD-46 acceptance suite"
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

# A page that shows what it sees in its own title: its devicePixelRatio and whether it is in dark mode.
PROBE="data:text/html,<title>probe</title><script>const s = () => document.title = 'dpr=' + devicePixelRatio + ' dark=' + matchMedia('(prefers-color-scheme: dark)').matches; s(); setInterval(s, 200);</script><p>probe</p>"
title_() { read_ tab-title; }
dpr() { title_ | sed -n 's/^dpr=\([0-9.]*\) .*/\1/p'; }
dark() { title_ | sed -n -E 's/.* dark=(true|false)$/\1/p'; }
zoom() { read_ tab-state | sed -n 's/.*zoom \([0-9]*\)%.*/\1/p'; }
is_() { local want="$1"; shift; [[ "$("$@")" == "$want" ]]; }
until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.2; done; }
m() { "$D" "$P" menu "$1" "$2" >/dev/null 2>&1; sleep 0.6; }
gt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a != "" && b != "" && a + 0 > b + 0) }'; }
lt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a != "" && b != "" && a + 0 < b + 0) }'; }
rows() { "$D" "$P" count tab-row 2>/dev/null; }
# Runs a command by its exact title from the command bar: menu items for the page are off while a background copy
# has no key window, and the bar acts on the window's front tab.
cmd() { "$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.4; "$D" "$P" type command-bar-field "$1" >/dev/null 2>&1; sleep 0.8; "$D" "$P" submit command-bar-field "$1" >/dev/null 2>&1; sleep 0.8; }
row_urls() { "$D" "$P" read-all tab-row 2>/dev/null; }

# ---------------------------------------------------------------------------------------------------------------------
section "1. LAD-38: page zoom"

launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" "$PROBE" || { fail "app-starts"; exit 1; }
until_ 30 has address-field
expect "the-probe-loads" "$(show)" until_ 15 bash -c "[[ \"\$('$D' $P read tab-title)\" == dpr=* ]]"
d0="$(dpr)"
expect "it-starts-at-100-percent" "$(show)" is_ 100 zoom
cmd "Zoom In"
expect "zoom-in-zooms" "zoom $(zoom)%; $(show)" until_ 3 bash -c "z=\$('$D' $P read tab-state | sed -n 's/.*zoom \([0-9]*\)%.*/\1/p'); [[ -n \$z && \$z -gt 100 ]]"
expect "the-page-sees-it" "dpr $d0 then $(dpr)" until_ 3 bash -c "awk -v a=\"\$('$D' $P read tab-title | sed -n 's/^dpr=\([0-9.]*\) .*/\1/p')\" -v b='$d0' 'BEGIN { exit !(a + 0 > b + 0) }'"
z1="$(zoom)"
cmd "Zoom In"
expect "zoom-in-again-zooms-more" "zoom $z1% then $(zoom)%" until_ 3 bash -c "z=\$('$D' $P read tab-state | sed -n 's/.*zoom \([0-9]*\)%.*/\1/p'); [[ -n \$z && \$z -gt $z1 ]]"
cmd "Actual Size"
expect "actual-size-goes-back-to-100" "zoom $(zoom)%" until_ 3 is_ 100 zoom
expect "and-the-page-sees-it" "dpr $d0 then $(dpr)" until_ 3 is_ "$d0" dpr
cmd "Zoom Out"
expect "zoom-out-zooms-out" "zoom $(zoom)%" until_ 3 bash -c "z=\$('$D' $P read tab-state | sed -n 's/.*zoom \([0-9]*\)%.*/\1/p'); [[ -n \$z && \$z -lt 100 ]]"
zo="$(zoom)"
# Zoom belongs to the tab: a new tab starts at 100%, and the zoomed tab keeps its own.
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.4
"$D" "$P" submit command-bar-field "$B/a.html" >/dev/null 2>&1
wait_for 10 tab-title "Page A"
expect "a-new-tab-starts-at-100" "zoom $(zoom)%; $(show)" until_ 3 is_ 100 zoom
"$D" "$P" nth tab-row "$(row_urls | grep -n -m1 '^dpr=' | cut -d: -f1)" press >/dev/null 2>&1
expect "the-zoomed-tab-keeps-its-zoom" "zoom $(zoom)% (was $zo%); $(show)" until_ 3 is_ "$zo" zoom
cmd "Actual Size"
expect "actual-size-is-there-and-works" "zoom $(zoom)%" until_ 3 is_ 100 zoom

# ---------------------------------------------------------------------------------------------------------------------
section "2. LAD-41: settings, internal pages and appearance"

n0="$(rows)"
# LAD-76: Settings… shows Spinne's Settings in a tab of the browser window, once; about:settings, typed, is the same
# page and not the engine's.
settings_rows() { "$D" "$P" read-all tab-row 2>/dev/null | grep -c -x 'Settings'; }
windows_() { "$D" "$P" window-titles 2>/dev/null | paste -sd '|' -; }
m Spinne "Settings…"
expect "settings-opens-in-a-tab" "rows $n0 then $(rows); windows: $(windows_)" until_ 5 bash -c "'$D' $P exists native-page-settings && [[ \$('$D' $P count tab-row) -eq $((n0 + 1)) ]]"
expect "in-the-browser-window-not-its-own" "windows: $(windows_)" is_ 1 "$D" "$P" windows
expect "the-window-takes-its-title" "window title '$("$D" "$P" window-title)'" is_ Settings "$D" "$P" window-title
expect "the-address-is-about-settings" "field '$(read_ address-field)'" is_ about:settings read_ address-field
expect "it-has-eleven-panes" "panes: $("$D" "$P" dump 2>/dev/null | grep -o 'settings-pane-[A-Za-z]*' | sort -u | paste -sd ' ' -)" \
    bash -c "[[ \$('$D' $P dump | grep -o 'settings-pane-[A-Za-z]*' | sort -u | wc -l | tr -d ' ') -eq 11 ]]"
expect "the-engines-page-is-not-reachable-under-it" "page-view is in the tree" bash -c "! '$D' $P exists page-view"
m Spinne "Settings…"; sleep 1
expect "settings-again-keeps-one-tab" "tabs titled Settings: $(settings_rows); rows $(rows)" bash -c "[[ \$('$D' $P read-all tab-row | grep -c -x Settings) -eq 1 && \$('$D' $P count tab-row) -eq $((n0 + 1)) ]]"
# Another tab, then Settings… again: it goes back to the Settings tab it has.
"$D" "$P" nth tab-row 1 press >/dev/null 2>&1; sleep 0.5
expect "another-tab-hides-settings" "native-page-settings is still there" bash -c "! '$D' $P exists native-page-settings"
m Spinne "Settings…"
expect "settings-goes-back-to-its-tab" "tabs titled Settings: $(settings_rows); rows $(rows)" until_ 5 bash -c "'$D' $P exists native-page-settings && [[ \$('$D' $P count tab-row) -eq $((n0 + 1)) ]]"
# Only the shown tab has a close button.
"$D" "$P" press tab-close-button >/dev/null 2>&1
expect "closing-the-tab-closes-settings" "rows $(rows), wanted $n0; windows: $(windows_)" until_ 3 bash -c "! '$D' $P exists native-page-settings && [[ \$('$D' $P count tab-row) -eq $n0 ]]"
expect "and-leaves-the-browser-window" "windows: $(windows_)" is_ 1 "$D" "$P" windows
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.4
"$D" "$P" submit command-bar-field "about:settings" >/dev/null 2>&1
expect "about-settings-typed-shows-spinnes-settings" "field '$(read_ address-field)'; native-page-settings: $("$D" "$P" exists native-page-settings && echo there || echo missing)" \
    until_ 10 bash -c "'$D' $P exists native-page-settings && [[ \"\$('$D' $P read address-field)\" == about:settings ]]"

"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.4
"$D" "$P" submit command-bar-field "about:version" >/dev/null 2>&1
expect "about-version-loads" "$(show)" until_ 10 bash -c "[[ \"\$('$D' $P read tab-url)\" == about:version && \"\$('$D' $P read tab-state)\" == *idle* ]]"
expect "it-is-titled" "$(show)" bash -c "[[ -n \"\$('$D' $P read tab-title)\" && \"\$('$D' $P read tab-title)\" != about:version ]]"

# The page follows the app's appearance. The system's own setting is only read, never changed.
sys_dark=false; [[ "$(defaults read -g AppleInterfaceStyle 2>/dev/null)" == Dark ]] && sys_dark=true
"$D" "$P" nth tab-row "$(row_urls | grep -n -m1 '^dpr=' | cut -d: -f1)" press >/dev/null 2>&1
expect "a-page-follows-the-systems-appearance" "dark '$(dark)', the system's dark: $sys_dark" until_ 3 is_ "$sys_dark" dark
finish "$P"

launch -ApplePersistenceIgnoreState YES -AppleInterfaceStyle Dark --profile-path "$WORK/profile-dark" "$PROBE" || fail "dark-app-starts"
until_ 30 has address-field
expect "in-dark-mode-a-page-sees-dark" "$(show)" until_ 15 is_ true dark
finish "$P"

# ---------------------------------------------------------------------------------------------------------------------
section "3. LAD-46: no updater pointed at Ladybird's feed"

PLIST="$APP/Contents/Info.plist"
EXE="$APP/Contents/MacOS/Spinne"
expect "no-sparkle-framework" "$(ls "$APP/Contents/Frameworks" 2>/dev/null | grep -i sparkle)" bash -c "! ls '$APP/Contents/Frameworks' 2>/dev/null | grep -q -i sparkle"
expect "no-sparkle-keys-in-info-plist" "$(/usr/libexec/PlistBuddy -c Print "$PLIST" | grep -E '^\s*SU')" bash -c "! /usr/libexec/PlistBuddy -c Print '$PLIST' | grep -q -E '^\s*SU[A-Z]'"
expect "the-app-does-not-link-sparkle" "$(otool -L "$EXE" | grep -i sparkle)" bash -c "! otool -L '$EXE' | grep -q -i sparkle"
expect "no-ladybird-appcast-in-the-app" "found download.ladybird.org" bash -c "! grep -r -a -q 'download.ladybird.org' '$APP/Contents/MacOS' '$PLIST'"
launch -ApplePersistenceIgnoreState YES --profile-path "$WORK/profile-menu" about:blank || fail "menu-app-starts"
until_ 30 has address-field
apps="$("$D" "$P" menu-items Spinne 2>/dev/null | tr '\n' '|')"
expect "no-check-for-updates-item" "Spinne menu: $apps" bash -c "[[ -n \$0 && \$0 != *[Uu]pdate* ]]" "$apps"
finish "$P"

# ---------------------------------------------------------------------------------------------------------------------
section "Summary"

new_crashes="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' ')"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_crashes" test -z "$new_crashes"
echo
echo "$PASSED passed, $FAILED failed"
if [[ $FAILED -gt 0 ]]; then
    echo "Failed:"
    for n in "${FAILED_NAMES[@]}"; do echo "  $n"; done
    exit 1
fi
