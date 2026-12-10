#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-48 (pinned tiles): a grid of tiles under the address field holds pinned tabs.
# Pinning and unpinning, a tile's page staying loaded, the offer to go back to a tile's pinned site, Close Tab sending a
# tile home instead of removing it, Clear keeping tiles, and tiles coming back after a relaunch. The builder must not
# edit this file. If a check is wrong, message the tester.
#
# The background part drives the app through accessibility actions (Pin Tab, Unpin Tab, Close Tab), launched with
# open -g and never activated. The profile is a fresh folder in the suite's work folder (--profile-path), removed at the
# end, and the app's saved window frames are put back. The focused part (dragging, right-click menus, ⌘W, ⌘1-9 and
# ⌃Tab order, private windows) takes over the mouse and keyboard and runs only with FOCUS_OK=1, given the user's OK.
#
# Usage: Tests/SwiftUIFrontend/lad48_pinned.sh [build-dir]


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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad48-tests.XXXXXX")"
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

echo "LAD-48 acceptance suite"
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
leave_field() { "$D" "$P" focus page-view >/dev/null 2>&1; sleep 0.3; }
rows() { "$D" "$P" count tab-row 2>/dev/null; }
row_titles() { "$D" "$P" read-all tab-row 2>/dev/null | paste -sd '|' -; }
row() { "$D" "$P" nth tab-row "$@" 2>/dev/null; }
title() { "$D" "$P" window-title 2>/dev/null; }
frame() { "$D" "$P" frame "$1" 2>/dev/null; }
# wait_cmd <seconds> <expected> <command...>: true once the command prints exactly that.
wait_cmd() {
    local deadline=$(($(date +%s) + $1)) want="$2"
    shift 2
    while :; do
        [[ "$("$@")" == "$want" ]] && return 0
        [[ $(date +%s) -ge $deadline ]] && return 1
        sleep 0.2
    done
}
gone() { local deadline=$(($(date +%s) + $1)); while has "$2"; do [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.2; done; }
# appears <tenths of a second> <identifier>
appears() { local i; for ((i = 0; i < $1; i++)); do has "$2" && return 0; sleep 0.1; done; return 1; }
ticks_of() { grep -c "^/tick-$1?" "$WORK/requests.log"; }
# ticks_in <name> <seconds>
ticks_in() { local a b; a="$(ticks_of "$1")"; sleep "$2"; b="$(ticks_of "$1")"; echo $((b - a)); }
# load_ <url> <title>: loads in the shown tab and waits for the title.
load_() { submit "$1" >/dev/null 2>&1; wait_for 10 tab-title "$2"; }
# Is a below b on screen (top edges, in points)?
y_of() { local f; f="$(frame "$1")"; set -- $f; echo "${2:-}"; }
frontmost_pid() { "$D" "$$" frontmost 2>/dev/null; }


rows() { "$D" "$P" count tab-row 2>/dev/null; }
row_titles() { "$D" "$P" read-all tab-row 2>/dev/null | paste -sd '|' -; }
row_of() { "$D" "$P" read-all tab-row 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
sel() { "$D" "$P" selected tab-row 2>/dev/null; }
until_() { local i n=$(($1 * 5)); shift; for ((i = 0; i < n; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
is() { [[ "$("${@:2}")" == "$1" ]]; }
# relaunch [urls...]: starts the app on the suite's profile; waits for its window.
relaunch() {
    launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" "$@" || return 1
    until_ 30 "$D" "$P" exists address-field
}
quit_() { finish "$P"; }
crash() { kill -9 "$P"; for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || break; sleep 0.25; done; sleep 2; }
store() { find "$PROFILE" -name Sessions.db 2>/dev/null | head -1; }
# NB: The store is a WAL database; a read-only open fails once SQLite has removed the -wal and -shm files at a clean
#     close, so read a copy (with its -wal, if a running app has one).
store_text() {
    local db f
    db="$(store)"
    [[ -n "$db" ]] || return 1
    rm -rf "$WORK/store-copy"; mkdir -p "$WORK/store-copy"
    for f in "$db" "$db-wal"; do [[ -f "$f" ]] && cp "$f" "$WORK/store-copy/"; done
    sqlite3 "$WORK/store-copy/Sessions.db" .dump 2>/dev/null
}
frame_() { "$D" "$P" window-frame 2>/dev/null; }
# near "<x y w h>" "<x y w h>" [tolerance]: the two frames are within a few points.
near() {
    local a=($1) b=($2) t="${3:-3}" i
    [[ ${#a[@]} == 4 && ${#b[@]} == 4 ]] || return 1
    for i in 0 1 2 3; do (( ${a[$i]} - ${b[$i]} <= t && ${b[$i]} - ${a[$i]} <= t )) || return 1; done
}

# ---------------------------------------------------------------------------------------------------------------------
tiles() { "$D" "$P" count pinned-tile 2>/dev/null; }
tile_titles() { "$D" "$P" read-all pinned-tile 2>/dev/null | paste -sd '|' -; }
tile_of() { "$D" "$P" read-all pinned-tile 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
tile_sel() { "$D" "$P" selected pinned-tile 2>/dev/null; }
pinned_line() { read_ tab-pinned; }
offer() { has return-to-pinned-site-button; }
row_act() { "$D" "$P" nth tab-row "$(row_of "$1")" act "$2" >/dev/null 2>&1; }  # row title, action
tile_act() { "$D" "$P" nth pinned-tile "$(tile_of "$1")" act "$2" >/dev/null 2>&1; }  # tile title, action
show_row() { "$D" "$P" nth tab-row "$(row_of "$1")" press >/dev/null 2>&1; }
show_tile() { "$D" "$P" nth pinned-tile "$(tile_of "$1")" press >/dev/null 2>&1; }
L="http://localhost:$PORT"

# ---------------------------------------------------------------------------------------------------------------------
section "1. The tile grid"

if ! relaunch "$B/named-ticker.html?one" "$B/named-ticker.html?two" "$B/c.html" \
    || ! until_ 20 bash -c "'$D' $P read-all tab-row | grep -q -x 'Page C'"; then
    fail "launches" "rows: $(row_titles)"
    exit 1
fi
pass "launches"
until_ 15 bash -c "! '$D' $P read-all tab-row | grep -q -x 'about:blank'"
expect "empty-grid-is-there-as-a-drop-zone" "no pinned-tiles element" has pinned-tiles
expect "empty-grid-says-what-to-do" "label '$(read_ pinned-tiles)'" bash -c "[[ \$('$D' $P read pinned-tiles) == *[Pp]in* ]]"
expect "no-tiles-at-first" "tiles: $(tile_titles)" test "$(tiles)" == 0
read -r _ fy _ _ <<<"$("$D" "$P" frame address-field)"
read -r _ gy _ _ <<<"$("$D" "$P" frame pinned-tiles)"
read -r _ ly _ _ <<<"$("$D" "$P" frame tab-list)"
expect "grid-is-between-the-field-and-the-tab-list" "field y $fy, grid y $gy, list y $ly" bash -c "[[ ${fy:-0} -lt ${gy:-0} && ${gy:-0} -lt ${ly:-0} ]]"

# ---------------------------------------------------------------------------------------------------------------------
section "2. Pinning"

show_row "Ticker one"
until_ 5 is "$B/named-ticker.html?one" read_ tab-url
rows_before="$(rows)"
row_act "Ticker one" "Pin Tab"
expect "pin-tab-makes-a-tile" "tiles: $(tile_titles)" until_ 5 is "Ticker one" tile_titles
expect "pinned-tab-leaves-the-list" "rows: $(row_titles)" bash -c "[[ \$('$D' $P count tab-row) == $((rows_before - 1)) ]] && ! '$D' $P read-all tab-row | grep -q -x 'Ticker one'"
expect "pinning-the-shown-tab-keeps-it-shown" "url '$(read_ tab-url)', tile selected: '$(tile_sel)'" \
    bash -c "[[ \$('$D' $P read tab-url) == '$B/named-ticker.html?one' && \$('$D' $P selected pinned-tile) == 1 ]]"
expect "nothing-in-the-list-is-selected-while-a-tile-is" "selected rows: '$(sel)'" test -z "$(sel)"
expect "panel-says-pinned" "tab-pinned: '$(pinned_line)'" test "$(pinned_line)" == "pinned $B/named-ticker.html?one"
expect "pinned-page-was-not-reloaded" "requests: $(requests '/named-ticker.html?one')" test "$(requests '/named-ticker.html?one')" == 1
row_act "Page C" "Pin Tab"
expect "second-pin-goes-after-the-first" "tiles: $(tile_titles)" until_ 5 is "Ticker one|Page C" tile_titles
expect "pinning-a-hidden-tab-keeps-the-shown-one" "url '$(read_ tab-url)'" test "$(read_ tab-url)" == "$B/named-ticker.html?one"
expect "tile-has-its-actions" "actions: $("$D" "$P" nth pinned-tile 1 actions | tr '\n' ';')" \
    bash -c "a=\$('$D' $P nth pinned-tile 1 actions); grep -q 'Unpin Tab' <<<\"\$a\" && grep -q 'Close Tab' <<<\"\$a\" && grep -q 'Move to New Window' <<<\"\$a\""
expect "row-has-pin-tab" "actions: $("$D" "$P" nth tab-row 1 actions | tr '\n' ';')" bash -c "'$D' $P nth tab-row 1 actions | grep -q 'Pin Tab'"

# ---------------------------------------------------------------------------------------------------------------------
section "3. Showing tiles"

show_row "Ticker two"
expect "a-row-shows-over-a-tile" "url '$(read_ tab-url)', tile selected '$(tile_sel)', row selected '$(sel)'" \
    until_ 5 bash -c "[[ \$('$D' $P read tab-url) == '$B/named-ticker.html?two' && -z \$('$D' $P selected pinned-tile) && -n \$('$D' $P selected tab-row) ]]"
expect "panel-says-not-pinned" "tab-pinned: '$(pinned_line)'" test "$(pinned_line)" == "not pinned"
a="$(ticks_of one)"; sleep 3 # NB: The engine throttles timers in hidden pages to about one a second.
expect "hidden-tile-keeps-running" "ticks in 3 s: $(($(ticks_of one) - a))" test $(($(ticks_of one) - a)) -ge 1
show_tile "Page C"
expect "pressing-a-tile-shows-it" "url '$(read_ tab-url)', tile selected '$(tile_sel)'" \
    until_ 5 bash -c "[[ \$('$D' $P read tab-url) == '$B/c.html' && \$('$D' $P selected pinned-tile) == 2 ]]"
expect "window-title-follows-a-tile" "title '$("$D" "$P" window-title)'" until_ 5 is "Page C" "$D" "$P" window-title
expect "address-field-shows-the-tile-site" "field '$(read_ address-field)'" until_ 5 is "127.0.0.1:$PORT" read_ address-field

# ---------------------------------------------------------------------------------------------------------------------
section "4. Going back to a tile's pinned site"

submit "$B/a.html" >/dev/null 2>&1
until_ 10 is "Page A" read_ tab-title
expect "same-site-offers-nothing" "return-to-pinned-site-button shown on the same host" bash -c "sleep 1; ! '$D' $P exists return-to-pinned-site-button"
expect "tile-stays-pinned-to-its-address" "tab-pinned: '$(pinned_line)'" test "$(pinned_line)" == "pinned $B/c.html"
submit "$L/b.html" >/dev/null 2>&1
until_ 10 is "Page B" read_ tab-title
expect "another-site-offers-the-way-back" "no return-to-pinned-site-button on $L/b.html" until_ 5 offer
expect "the-offer-names-the-site" "button: '$(read_ return-to-pinned-site-button)'" bash -c "[[ \$('$D' $P read return-to-pinned-site-button) == *127.0.0.1* ]]"
expect "tile-title-follows-its-page" "tiles: $(tile_titles)" until_ 5 is "Ticker one|Page B" tile_titles
"$D" "$P" press return-to-pinned-site-button >/dev/null 2>&1
expect "the-offer-loads-the-pinned-address" "url '$(read_ tab-url)'" until_ 10 is "$B/c.html" read_ tab-url
expect "the-offer-goes-once-home" "button still shown" until_ 5 bash -c "! '$D' $P exists return-to-pinned-site-button"
expect "going-home-keeps-history" "back enabled: $("$D" "$P" enabled tab-back)" is yes "$D" "$P" enabled tab-back
"$D" "$P" press tab-back >/dev/null 2>&1
expect "back-from-home-returns-to-the-other-site" "url '$(read_ tab-url)'" until_ 10 is "$L/b.html" read_ tab-url
expect "the-offer-comes-back-with-back" "no button" until_ 5 offer

# ---------------------------------------------------------------------------------------------------------------------
section "5. Close Tab on a tile sends it home"

show_row "Ticker two"
show_tile "Page B"
until_ 5 is "$L/b.html" read_ tab-url
t_before="$(tiles)"
tile_act "Page B" "Close Tab"
expect "close-tab-keeps-the-tile" "tiles: $(tile_titles)" until_ 5 is "$t_before" tiles
expect "close-tab-sends-the-tile-home" "tiles: $(tile_titles)" until_ 10 is "Ticker one|Page C" tile_titles
expect "close-tab-on-a-tile-shows-the-last-row" "url '$(read_ tab-url)', selected row '$(sel)'" until_ 5 is "$B/named-ticker.html?two" read_ tab-url
show_tile "Ticker one"
until_ 5 is "$B/named-ticker.html?one" read_ tab-url
n_loads="$(grep -c "^/named-ticker.html?one" "$WORK/requests.log")"
tile_act "Ticker one" "Close Tab" # Already at home: it only hides.
expect "close-tab-at-home-keeps-the-tile-too" "tiles: $(tile_titles)" until_ 5 is "Ticker one|Page C" tile_titles
expect "close-tab-at-home-does-not-reload" "page loads of ?one: before $n_loads, now $(grep -c "^/named-ticker.html?one" "$WORK/requests.log")" test "$(grep -c "^/named-ticker.html?one" "$WORK/requests.log")" -eq "$n_loads"
a="$(ticks_of one)"; sleep 3 # NB: The engine throttles timers in hidden pages to about one a second.
expect "a-closed-tile-keeps-its-page-loaded" "ticks in 3 s: $(($(ticks_of one) - a)), page loads of ?one: before $n_loads, now $(grep -c "^/named-ticker.html?one" "$WORK/requests.log")" test $(($(ticks_of one) - a)) -ge 1

# ---------------------------------------------------------------------------------------------------------------------
section "6. Clear keeps tiles"

"$D" "$P" nth space-button "$("$D" "$P" selected space-button 2>/dev/null | awk '{print $1}')" act "Clear" >/dev/null 2>&1
expect "clear-closes-the-tabs" "rows: $(row_titles)" until_ 5 is 0 rows
expect "clear-keeps-the-tiles" "tiles: $(tile_titles)" is "Ticker one|Page C" tile_titles
a="$(ticks_of one)"; sleep 3 # NB: The engine throttles timers in hidden pages to about one a second.
expect "tiles-keep-running-after-clear" "ticks in 3 s: $(($(ticks_of one) - a))" test $(($(ticks_of one) - a)) -ge 1
ticks_two="$(ticks_of two)"; sleep 2
expect "cleared-tab-stopped" "ticks of two in 2 s: $(($(ticks_of two) - ticks_two))" test "$(ticks_of two)" -eq "$ticks_two"

# ---------------------------------------------------------------------------------------------------------------------
section "7. Unpinning"

show_tile "Page C"
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.4
submit "$B/a.html" >/dev/null 2>&1
until_ 10 is "Page A" read_ tab-title
c_before="$(requests /c.html)"
tile_act "Page C" "Unpin Tab"
expect "unpin-removes-the-tile" "tiles: $(tile_titles)" until_ 5 is "Ticker one" tile_titles
expect "unpinned-tab-goes-to-the-top-of-the-list" "rows: $(row_titles)" until_ 5 bash -c "[[ \$('$D' $P read-all tab-row | head -1) == 'Page C' ]]"
expect "unpinned-page-was-not-reloaded" "requests for c.html: before $c_before, now $(requests /c.html)" test "$(requests /c.html)" == "$c_before"
show_row "Page C"
expect "unpinned-tab-is-not-pinned" "tab-pinned: '$(pinned_line)'" until_ 5 is "not pinned" pinned_line
row_act "Page C" "Pin Tab"
until_ 5 is "Ticker one|Page C" tile_titles
show_tile "Page C"
submit "$L/b.html" >/dev/null 2>&1 # Leave it away from home for the relaunch.
until_ 10 is "Page B" read_ tab-title
show_row "Page A"
sleep 3

# ---------------------------------------------------------------------------------------------------------------------
section "8. Tiles come back after a relaunch"

quit_
expect "sidebar-file-is-in-the-profile" "no Sidebar.json under $PROFILE" test -n "$(find "$PROFILE" -name Sidebar.json | head -1)"
relaunch
expect "tiles-come-back-in-order" "tiles: $(tile_titles)" until_ 20 is "Ticker one|Page B" tile_titles
expect "the-shown-tab-comes-back" "url '$(read_ tab-url)', selected row '$(sel)'" until_ 10 is "$B/a.html" read_ tab-url
show_tile "Page B"
expect "a-tile-comes-back-on-its-page" "url '$(read_ tab-url)'" until_ 10 is "$L/b.html" read_ tab-url
expect "a-tile-remembers-its-pinned-address" "tab-pinned: '$(pinned_line)'" until_ 5 is "pinned $B/c.html" pinned_line
expect "the-offer-comes-back-too" "no return-to-pinned-site-button" until_ 5 offer
quit_
relaunch
until_ 20 is "Ticker one|Page B" tile_titles
show_tile "Ticker one"
expect "tiles-survive-two-relaunches" "tiles: $(tile_titles), url '$(read_ tab-url)', tile selected '$(tile_sel)', tab-pinned '$(pinned_line)'" until_ 10 is "$B/named-ticker.html?one" read_ tab-url
quit_

# ---------------------------------------------------------------------------------------------------------------------
section "9. Dragging, menus, keyboard order, private windows (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    front() { "$X" activate "$P" 2>/dev/null; until_ 10 is "$P" "$X" frontmost; }
    center() { local x y w h; read -r x y w h <<<"$("$D" "$P" nth "$1" "$2" frame)"; echo $((x + w / 2)) $((y + h / 2)); }
    page_click() { local x y w h; read -r x y w h <<<"$("$D" "$P" frame page-view)"; "$X" click "$P" $((x + w / 2)) $((y + h / 2)); }

    relaunch "$B/a.html"
    front || fail "app-comes-to-the-front" "frontmost is $("$X" frontmost)"
    "$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3; submit "$B/js-title.html" >/dev/null 2>&1
    until_ 10 is "After script" read_ tab-title
    # Drag a row onto the grid to pin it, and a tile onto the list to unpin it.
    read -r gx gy gw gh <<<"$("$D" "$P" frame pinned-tiles)"
    n_tiles="$(tiles)"
    "$X" drag "$P" $(center tab-row "$(row_of 'After script')") $((gx + gw / 2)) $((gy + gh / 2)) 40
    expect "dragging-a-row-onto-the-grid-pins-it" "tiles: $(tile_titles)" until_ 5 bash -c "'$D' $P read-all pinned-tile | grep -q -x 'After script'"
    read -r lx ly lw lh <<<"$("$D" "$P" frame tab-list)"
    "$X" drag "$P" $(center pinned-tile "$(tile_of 'After script')") $((lx + lw / 2)) $((ly + 10)) 40
    expect "dragging-a-tile-onto-the-list-unpins-it" "tiles: $(tile_titles), rows: $(row_titles)" \
        until_ 5 bash -c "! '$D' $P read-all pinned-tile | grep -q -x 'After script' && '$D' $P read-all tab-row | grep -q -x 'After script'"
    # The right-click menu on a tile, Unpin Tab picked with the keyboard by typing its name.
    first_tile="$("$D" "$P" nth pinned-tile 1 read)"
    echo "       before the right-click: tiles $(tile_titles), rows $(row_titles), tile 1 at $(center pinned-tile 1)"
    "$X" click "$P" $(center pinned-tile 1) 1
    sleep 0.8
    "$D" "$P" cg-windows >"$WORK/cg.txt"
    expect "right-click-on-a-tile-opens-its-menu" "on screen: $(tr '\n' ';' <"$WORK/cg.txt")" grep -q '^101 ' "$WORK/cg.txt"
    "$X" type "$P" "Unpin"; sleep 0.3; "$X" key "$P" return
    expect "tile-menu-unpins" "tiles: $(tile_titles), rows: $(row_titles)" \
        until_ 5 bash -c "! '$D' $P read-all pinned-tile | grep -q -x '$first_tile'"
    row_act "$first_tile" "Pin Tab"; until_ 5 bash -c "'$D' $P read-all pinned-tile | grep -q -x '$first_tile'"
    # ⌘1-9 and ⌃Tab go through the tiles first, then the tabs.
    page_click
    "$X" key "$P" 1 cmd
    expect "command-1-shows-the-first-tile" "tile selected '$(tile_sel)', row '$(sel)'" until_ 3 is 1 tile_sel
    "$X" key "$P" $(( $(tiles) + 1 )) cmd
    expect "the-number-after-the-tiles-shows-the-first-row" "tile selected '$(tile_sel)', row '$(sel)'" until_ 3 is 1 sel
    "$X" key "$P" tab ctrl,shift
    expect "control-shift-tab-from-the-first-row-goes-to-the-last-tile" "tile selected '$(tile_sel)' of $(tiles), row '$(sel)' of $(rows), url '$(read_ tab-url)'" until_ 3 is "$(tiles)" tile_sel
    # ⌘W on a tile away from home sends it home, and keeps it.
    show_tile "$first_tile"; page_click
    home="$(pinned_line)"; home="${home#pinned }"
    "$X" key "$P" l cmd; sleep 0.3; "$X" type "$P" "$L/a.html"; "$X" key "$P" return
    until_ 10 is "$L/a.html" read_ tab-url
    nt="$(tiles)"
    "$X" key "$P" w cmd
    expect "command-w-on-a-tile-keeps-it" "tiles: $(tile_titles)" until_ 5 is "$nt" tiles
    show_tile "$first_tile"
    expect "command-w-on-a-tile-sends-it-home" "url '$(read_ tab-url)', home $home" until_ 10 is "$home" read_ tab-url
    # The Tabs menu item follows the shown tab.
    sleep 1; "$D" "$P" menu-items Tabs >"$WORK/tabs-menu.txt"
    expect "tabs-menu-says-unpin-on-a-tile" "$(grep -i pin "$WORK/tabs-menu.txt")" grep -q "^Unpin Tab" "$WORK/tabs-menu.txt"
    show_row "$("$D" "$P" read-all tab-row | head -1)"
    sleep 1; "$D" "$P" menu-items Tabs >"$WORK/tabs-menu.txt"
    expect "tabs-menu-says-pin-on-a-row" "$(grep -i pin "$WORK/tabs-menu.txt")" grep -q "^Pin Tab" "$WORK/tabs-menu.txt"
    # A private window's tiles are never stored.
    "$X" key "$P" n cmd,shift
    until_ 5 bash -c "'$D' $P window-titles | grep -q '(Private)'"
    sleep 0.5
    "$X" type "$P" "$B/named-ticker.html?privatetile"; "$X" key "$P" return
    until_ 10 bash -c "'$D' $P window-titles | grep -q 'Ticker privatetile'"
    AXDRIVER_WINDOW="(Private)" "$D" "$P" nth tab-row 1 act "Pin Tab" >/dev/null 2>&1
    expect "private-window-can-pin" "private tiles: $(AXDRIVER_WINDOW="(Private)" "$D" "$P" read-all pinned-tile | paste -sd '|' -)" \
        until_ 5 bash -c "AXDRIVER_WINDOW='(Private)' '$D' $P read-all pinned-tile | grep -q 'Ticker privatetile'"
    sleep 4
    expect "private-tiles-never-reach-the-disk" "privatetile found in: $(grep -rl privatetile "$PROFILE" 2>/dev/null | tr '\n' ' ')" \
        bash -c "! grep -rq privatetile '$PROFILE' 2>/dev/null && ! grep -q privatetile <<<\"\$0\"" "$(store_text)"
    quit_
fi

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
