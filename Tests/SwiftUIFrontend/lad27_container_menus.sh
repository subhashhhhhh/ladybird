#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-27's right-click menus (the user's own words: "right clicking on new tab opens a
# dialog"): New Tab's menu lists the containers and opens a tab in one; a tab's "Reopen in Container" moves it in and
# out; a link's "Open Link in Container" opens it there behind the current tab; a private window's menu has none.
# The builder must not edit this file. If a check is wrong, message the tester.
#
# In front, with FOCUS_OK=1 and the user's OK: it right-clicks and types in a test copy.
#
# Usage: FOCUS_OK=1 Tests/SwiftUIFrontend/lad27_container_menus.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad27m-tests.XXXXXX")"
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

echo "LAD-27 named containers acceptance suite"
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
# What the page reported, decoded: events <kind> <id> [field]: one line each, the field (v, d, k or c) of each event.
events_of() {
    grep "^/event?kind=$1&id=$2&" "$WORK/requests.log" \
        | python3 -I -c 'import sys, urllib.parse as u; [print(u.parse_qs(l.strip().split("?", 1)[1], keep_blank_values=True).get(sys.argv[1], [""])[0]) for l in sys.stdin]' "${3:-v}"
}
value_of() { events_of input "$1" | tail -1; }  # the field's value at its last input event
count_events() { grep -c "^/event?kind=$1&id=$2&" "$WORK/requests.log"; }
mark() { MARK="$(wc -l <"$WORK/requests.log")"; }  # later_ reads only what came after the mark
later_() { tail -n +"$((MARK + 1))" "$WORK/requests.log"; }
later_has() { later_ | grep -q -- "$1"; }
later_last() { [[ "$(later_events "$1" "$2" "$3" | tail -1)" == "$4" ]]; }  # kind id field expected
later_any() { later_events "$1" "$2" "$3" | grep -q -- "$4"; }            # kind id field substring
no_stray() { ! later_events input i v | grep -q -E '´é|eé|ée'; }
later_events() { later_ | grep "^/event?kind=$1&id=$2&" | python3 -I -c 'import sys, urllib.parse as u; [print(u.parse_qs(l.strip().split("?", 1)[1], keep_blank_values=True).get(sys.argv[1], [""])[0]) for l in sys.stdin]' "${3:-v}"; }

spaces() { "$D" "$P" labels space-button 2>/dev/null | paste -sd '|' -; }  # labels: a separate Space's value is "separate"
space_count() { "$D" "$P" count space-button 2>/dev/null; }
space_of() { "$D" "$P" labels space-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
active() { local i; i="$("$D" "$P" selected space-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" labels space-button 2>/dev/null | sed -n "${i}p"; }
go_space() { "$D" "$P" nth space-button "$(space_of "$1")" press >/dev/null 2>&1; until_ 5 is "$1" active; }
space_act() { "$D" "$P" nth space-button "$(space_of "$1")" act "$2" >/dev/null 2>&1; }  # space name, action
space_actions() { "$D" "$P" nth space-button "$(space_of "$1")" actions 2>/dev/null | paste -sd ';' -; }
space_line() { read_ space-state; }
editor_open() { until_ 5 has space-name-field; }
# LAD-63: New Space shows a create form for a draft Space; Create names it. A separate Space is then set in the editor.
create_space() {
    "$D" "$P" press new-space-button >/dev/null 2>&1; until_ 5 has create-space-form
    "$D" "$P" type create-space-name-field "$1" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press create-space-create-button >/dev/null 2>&1; until_ 5 bash -c "! '$D' $P exists create-space-form"
    if [[ "${2:-}" == separate ]]; then
        space_act "$1" "Edit Space"; until_ 5 has space-name-field
        "$D" "$P" press space-keeps-sites-apart-toggle >/dev/null 2>&1; sleep 0.3
        "$D" "$P" press space-editor-done-button >/dev/null 2>&1; until_ 5 bash -c "! '$D' $P exists space-name-field"
    fi
}
editor_closed() { until_ 5 bash -c "! '$D' $P exists space-name-field"; }
theme() { local i; i="$("$D" "$P" selected space-theme-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" nth space-theme-button "$i" read 2>/dev/null; }
pick_theme() { local i; i="$("$D" "$P" read-all space-theme-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1)"; "$D" "$P" nth space-theme-button "$i" press >/dev/null 2>&1; }
# The Sidebar.json the app keeps in the profile, and queries on it.
sidebar_file() { find "$PROFILE" -name Sidebar.json 2>/dev/null | head -1; }
# sj <python expression on j>: prints its value, from Sidebar.json read as j.
sj() {
    local f; f="$(sidebar_file)"; [[ -n "$f" ]] || return 1
    python3 -I -c 'import json, sys; j = json.load(open(sys.argv[1])); r = eval(sys.argv[2]); print(r if not isinstance(r, (list, dict)) else json.dumps(r, ensure_ascii=False, sort_keys=True))' "$f" "$1" 2>/dev/null
}
L="http://$LSITE"
I="http://127.0.0.1:$PORT"
# got <who> <field>: a field of the last cget report from <who>.
got() { grep "^/event?kind=cget&who=$1&" "$WORK/requests.log" | tail -1 | python3 -I -c 'import sys, urllib.parse as u; l = sys.stdin.read().strip(); print(u.parse_qs(l.split("?", 1)[1], keep_blank_values=True).get(sys.argv[1], [""])[0] if l else "NONE")' "$2"; }
all_of() { echo "$(got "$1" cookie)|$(got "$1" ls)|$(got "$1" idb)|$(got "$1" cache)"; }
reported() { grep -q "^/event?kind=$1&$2" "$WORK/requests.log"; }
tab() { "$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3; submit "$1" >/dev/null 2>&1; }
set_in() { tab "$L/c/set.html?$1"; until_ 15 reported cset "v=$1"; }
get_in() { tab "$1/c/get.html?$2"; until_ 15 reported cget "who=$2&"; }
cached_hits() { grep -c '^/c/cached.js' "$WORK/requests.log"; }
containers() { ls "$PROFILE/data/Containers" 2>/dev/null | wc -l | tr -d ' '; }
space_value() { "$D" "$P" nth space-button "$(space_of "$1")" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'; }


# ---------------------------------------------------------------------------------------------------------------------
# In front: it takes the keyboard and the pointer, so it runs only with FOCUS_OK=1 and the user's OK.
if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this suite clicks and types in a test copy in front. Run it with FOCUS_OK=1, with the user's OK."
    exit 2
fi
X="$WORK/inputposter"
xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >"$WORK/x.log" 2>&1 || { fail "inputposter-compiles" "$(head -3 "$WORK/x.log")"; exit 1; }
# The launch with the app's own log lines kept: the menus' items are read from them (an AppKit menu shows no items to
# accessibility; it is found as a window at the menu layer, 101, and chosen by typing its item's name).
launch() {
    P=""
    local before; before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g --stderr "$WORK/app.log" "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO \
        -LadybirdLogWindows YES -LadybirdLogContextMenu YES "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break; sleep 0.25
    done
    [[ -n "$P" ]] || return 1
    STARTED_PIDS+=" $P"
}
ntb_act() { "$D" "$P" nth new-tab-button 1 act "$1" >/dev/null 2>&1; }
add_container() {
    ntb_act "Add New Container"; until_ 5 has container-editor || return 1
    "$D" "$P" type container-name-field "$1" >/dev/null 2>&1; sleep 0.2
    "$D" "$P" press "container-color-$2" >/dev/null 2>&1; sleep 0.2
    "$D" "$P" press container-done-button >/dev/null 2>&1
    until_ 5 bash -c "! '$D' $P exists container-editor"
}
front() { "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done; return 1; }
k() { "$X" key "$P" "$@" >/dev/null 2>&1; sleep 0.3; }
menu_up() { "$D" "$P" cg-windows 2>/dev/null | grep -q '^101 '; }
menu_gone() { until_ 3 bash -c "! '$D' $P cg-windows | grep -q '^101 '"; }
# right_click <identifier> [n]: the middle of that element.
# A tab row is about 28 points high, though the first one's frame can be taller (the list's minimum height, 96), as
# lad12 and lad15 know: a taller frame is clicked 14 points down.
right_click() { local x y w h; read -r x y w h <<<"$("$D" "$P" nth "$1" "${2:-1}" frame 2>/dev/null)"; [[ -n "${h:-}" ]] || return 1; [[ $h -gt 40 ]] && h=28; "$X" click "$P" $((x + w / 2)) $((y + h / 2)) 1 >/dev/null 2>&1; until_ 3 menu_up; sleep 0.3; }
# choose <item> [submenu item]: types the item's name in the open menu, opens its submenu, and so on, then Return.
choose() { "$X" type "$P" "$1" >/dev/null 2>&1; sleep 0.3; if [[ -n "${2:-}" ]]; then k right; "$X" type "$P" "$2" >/dev/null 2>&1; sleep 0.3; fi; k return; sleep 0.6; }
last_log() { grep -o "$1.*" "$WORK/app.log" 2>/dev/null | tail -1; }
row_n() { "$D" "$P" labels tab-row 2>/dev/null | grep -n -x -F -- "$1" | tail -1 | cut -d: -f1; }
row_value_n() { "$D" "$P" nth tab-row "$1" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'; }
values_of() { local i; for i in $("$D" "$P" labels tab-row 2>/dev/null | grep -n -x -F -- "$1" | cut -d: -f1); do printf '[%s] ' "$(row_value_n "$i")"; done; }
rows() { "$D" "$P" labels tab-row 2>/dev/null | paste -sd '|' -; }
# all_rows: every row as title[value], for a failure's detail.
all_rows() { local i n; n="$("$D" "$P" count tab-row 2>/dev/null)"; for ((i = 1; i <= n; i++)); do printf '%s[%s] ' "$("$D" "$P" labels tab-row | sed -n "${i}p")" "$(row_value_n "$i")"; done; }

section "1. Setup"

relaunch "$B/a.html" || { fail "app-starts"; exit 1; }
wait_for 15 tab-title "Page A"
add_container Work blue; add_container Bank green
expect "two-containers-made" "containers: $(sj "[c['name'] for c in j.get('containers', [])]")" until_ 3 is '["Work", "Bank"]' sj "[c['name'] for c in j.get('containers', [])]"
front || { fail "the-test-copy-comes-to-the-front" "frontmost $("$X" frontmost)"; exit 1; }
pass "the-test-copy-comes-to-the-front"

section "2. New Tab's menu"

right_click new-tab-button
expect "right-clicking-new-tab-opens-a-menu" "windows: $("$D" "$P" cg-windows | cut -c1-50 | paste -sd ';' -)" menu_up
expect "it-lists-new-tab-the-containers-and-their-commands" "log: '$(last_log 'row menu opens: ')'" \
    is "row menu opens: New Tab|Work|Bank|Add New Container…|Manage Containers" last_log "row menu opens: "
choose Bank
expect "choosing-a-container-opens-the-bar-for-it" "chip: '$("$D" "$P" read command-bar-container-chip 2>/dev/null)'" until_ 5 bash -c "'$D' $P read command-bar-container-chip | grep -q Bank"
"$X" type "$P" "$L/b.html" >/dev/null 2>&1; k return
expect "the-page-opens-in-that-container" "Page B rows: $(values_of 'Page B')" until_ 10 bash -c "[[ '$(sleep 2; values_of 'Page B')' == *'container Bank'* ]]"
right_click new-tab-button
choose "Add New Container"
expect "add-new-container-opens-the-editor" "no container-editor" until_ 5 has container-editor
"$D" "$P" press container-cancel-button >/dev/null 2>&1; until_ 3 bash -c "! '$D' $P exists container-editor"
right_click new-tab-button
choose "Manage Containers"
expect "manage-containers-opens-their-settings" "pane: $("$D" "$P" count settings-container-row) rows; window '$("$D" "$P" window-title)'" until_ 8 bash -c "[[ \$('$D' $P count settings-container-row) -ge 2 ]]"

section "3. A tab's Reopen in Container"

n="$(row_n 'Page A')"
echo "       (rows before: $(all_rows); right-clicking row $n at [$("$D" "$P" nth tab-row "$n" frame)])"
right_click tab-row "$n"
expect "a-tabs-menu-opens" "windows: $("$D" "$P" cg-windows | cut -c1-50 | paste -sd ';' -)" menu_up
echo "       (the row menu: '$(last_log 'row menu opens: ')')"
expect "it-has-reopen-in-container-after-copy-link" "log: '$(last_log 'row menu opens: ')'" bash -c "[[ '$(last_log 'row menu opens: ')' == *'Copy Link|Reopen in Container'* ]]"
# A submenu is reached by arrows: the item's place in the logged menu, then Right, then the submenu's first item.
by_keys() { local items="$(last_log 'row menu opens: ' | sed 's/^row menu opens: //')" i; i="$(tr '|' '\n' <<<"$items" | grep -n -x -F -- "$1" | cut -d: -f1)"
    [[ -n "$i" ]] || return 1; for ((j = 0; j < i; j++)); do k down; done; k right; for ((j = 1; j < ${2:-1}; j++)); do k down; done; k return; sleep 0.6; }
by_keys "Reopen in Container" 1 # A plain tab's submenu: the containers, in the order made, so Work first.
expect "a-plain-tabs-submenu-starts-with-the-containers" "picked: '$(last_log 'row menu item picked: ')'" is "row menu item picked: Work" last_log "row menu item picked: "
echo "       (rows after it: $(sleep 2; all_rows))"
expect "the-tab-comes-back-in-the-container" "Page A rows: $(values_of 'Page A')" until_ 10 bash -c "[[ '$(sleep 2; values_of 'Page A')' == *'container Work'* ]]"
expect "and-the-plain-tab-is-gone" "Page A rows: $(values_of 'Page A')" is "[container Work] " values_of "Page A"
expect "in-the-same-place" "rows: $(all_rows)" is 1 row_n "Page A"
n="$(row_n 'Page A')"
right_click tab-row "$n"
echo "       (the row menu of a tab in Work: '$(last_log 'row menu opens: ')')"
by_keys "Reopen in Container" 1 # No Container, first for a tab in one
expect "no-container-takes-it-out-again" "Page A rows: $(values_of 'Page A')" until_ 10 bash -c "[[ '$(sleep 2; values_of 'Page A')' == '[] ' ]]"

section "4. A link's Open Link in Container"

"$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 5 has command-bar-field
"$X" type "$P" "$B/new-tab-opener.html" >/dev/null 2>&1; k return
until_ 15 bash -c "'$D' $P tree page-view | grep -q 'Open Kilo'"
before_rows="$(rows)"
"$D" "$P" tree-menu page-view AXLink "Open Kilo" >/dev/null 2>&1; until_ 3 menu_up; sleep 0.3
expect "a-links-menu-offers-open-link-in-container" "log: '$(last_log 'ContextMenu: showing ')'" bash -c "[[ '$(last_log 'ContextMenu: showing ')' == *'Open Link in Container'* ]]"
choose "Open Link in Container" Bank
expect "the-link-opens-in-the-container" "Kilo rows: $(values_of 'Kilo page'); rows: $(rows)" until_ 10 bash -c "[[ '$(sleep 2; values_of 'Kilo page')' == *'container Bank'* ]]"
expect "behind-the-current-tab" "title '$(read_ tab-title)'" is "New tab opener" read_ tab-title

section "5. A private window"

k n cmd,shift
until_ 5 bash -c "'$D' $P window-titles | grep -q 'Private'"; sleep 0.5
read -r x y w h <<<"$(AXDRIVER_WINDOW='Private' "$D" "$P" nth new-tab-button 1 frame 2>/dev/null)"
[[ -n "${h:-}" ]] && "$X" click "$P" $((x + w / 2)) $((y + h / 2)) 1 >/dev/null 2>&1; until_ 3 menu_up; sleep 0.3
expect "a-private-windows-new-tab-menu-has-no-containers" "log: '$(last_log 'row menu opens: ')'" is "row menu opens: New Tab" last_log "row menu opens: "
k escape; menu_gone
expect "never-crashes" "pid $P gone" kill -0 "$P"
quit_

sleep 5
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports: $new_reports" test -z "$new_reports"
printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then printf 'Failed:\n'; printf '  %s\n' "${FAILED_NAMES[@]}"; exit 1; fi
