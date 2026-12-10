#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-51 (tab folders): a tab can go into a new folder, which is named on the spot;
# folders collapse and expand (keeping the selected tab in sight); tabs move into, between and out of folders; folders
# nest, rename and delete (keeping their tabs); a tab opened from a folder joins it; Clear spares folders; moving a tab
# to another Space or pinning it takes it out; folders survive a relaunch. The builder must not edit this file. If a
# check is wrong, message the tester.
#
# It works through accessibility in the background.
#
# Not tested: dragging (focused), indentation's look.
#
# Usage: Tests/SwiftUIFrontend/lad51_folders.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad51-tests.XXXXXX")"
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

echo "LAD-51 acceptance suite"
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

spaces() { "$D" "$P" read-all space-button 2>/dev/null | paste -sd '|' -; }
space_count() { "$D" "$P" count space-button 2>/dev/null; }
space_of() { "$D" "$P" read-all space-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
active() { local i; i="$("$D" "$P" selected space-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" nth space-button "$i" read 2>/dev/null; }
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
# A folder row's name is its label (AXDescription, or only AXAttributedDescription); read gives its value.
folder_names() { "$D" "$P" labels tab-folder 2>/dev/null; }
sorted_folders() { folder_names | sort | paste -sd '|' -; }
has_folder() { folder_names | grep -q -x -F -- "$1"; }
no_folder() { ! has_folder "$1"; }
both() { "$1" "$2" && "$3" "$4"; }  # both <f> <arg> <g> <arg>
folders() { folder_names | paste -sd '|' -; }
folder_of() { folder_names | grep -n -x -F -- "$1" | head -1 | cut -d: -f1; }
fstate() { "$D" "$P" nth tab-folder "$(folder_of "$1")" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'; }
fact() { "$D" "$P" nth tab-folder "$(folder_of "$1")" act "$2" >/dev/null 2>&1; }
rowact() { "$D" "$P" nth tab-row "$(row_of "$1")" act "$2" >/dev/null 2>&1; }
row_has() { "$D" "$P" read-all tab-row 2>/dev/null | grep -q -x -F -- "$1"; }
row_x() { "$D" "$P" nth tab-row "$(row_of "$1")" frame 2>/dev/null | cut -d' ' -f1; }
# The folder a tab's row is in, from Sidebar.json (by name).
in_folder_json() { sj "sorted(f['name'] for w in j['windows'].values() for f in w.get('folders', []))"; }

# indent <title>: how far the tab's row is indented from the top level (empty if no such row).
indent() { local x; x="$(row_x "$1")"; [[ -n "$x" ]] && echo $((x - x_top)); }
indented() { local n; n="$(indent "$1")"; [[ -n "$n" ]] && ((n >= ${2:-10})); }
top_level() { is 0 indent "$1"; }
# name_folder <name>: waits for the name field to have the keyboard, then saves the name.
name_folder() { until_ 3 is yes "$D" "$P" focused folder-name-field; "$D" "$P" submit folder-name-field "$1" >/dev/null 2>&1; }
row_shown() { "$D" "$P" read-all tab-row 2>/dev/null | grep -q -x -F -- "$1"; }
row_hidden() { ! row_shown "$1"; }

section "1. A folder"

relaunch "$B/a.html" "$B/b.html" "$B/c.html" || fail "app-starts"
until_ 15 bash -c "'$D' $P read-all tab-row | grep -q 'Page C'"
x_top="$(row_x 'Page A')"
rowact "Page A" "New Folder with Tab"
expect "new-folder-with-tab-makes-a-folder" "folders: '$(folders)'" until_ 3 is "New Folder" folders
expect "its-name-is-ready-to-type" "focused: $("$D" "$P" focused folder-name-field 2>&1)" until_ 2 is yes "$D" "$P" focused folder-name-field
name_folder Work
expect "return-saves-the-name" "folders: '$(folders)'" until_ 3 is "Work" folders
expect "the-tab-is-indented-inside" "Page A x $(row_x 'Page A'), was $x_top" indented "Page A" 10
expect "the-folder-starts-expanded" "value '$(fstate Work)'" is "expanded" fstate Work
rowact "Page B" "Move to Folder “Work”"
expect "move-to-folder-puts-a-tab-in" "Page B x $(row_x 'Page B')" until_ 3 indented "Page B" 10
rowact "Page C" "New Folder with Tab"; until_ 3 has_folder 'New Folder'
name_folder Play
expect "a-second-folder" "folders: '$(folders)'" until_ 3 is "Play|Work" sorted_folders

section "2. Collapsing"

"$D" "$P" nth tab-row "$(row_of 'Page C')" press >/dev/null 2>&1; sleep 0.5 # select a tab outside Work
"$D" "$P" nth tab-folder "$(folder_of Work)" press >/dev/null 2>&1
expect "pressing-a-folder-collapses-it" "value '$(fstate Work)'" until_ 3 is "collapsed" fstate Work
expect "a-collapsed-folder-hides-its-tabs" "rows: $(row_titles)" until_ 3 both row_hidden "Page A" row_hidden "Page B"
"$D" "$P" nth tab-folder "$(folder_of Work)" press >/dev/null 2>&1
expect "pressing-again-expands-it" "rows: $(row_titles)" until_ 3 row_shown "Page A"
"$D" "$P" nth tab-row "$(row_of 'Page A')" press >/dev/null 2>&1; sleep 0.5
"$D" "$P" nth tab-folder "$(folder_of Work)" press >/dev/null 2>&1; sleep 0.5
expect "the-selected-tab-stays-in-sight" "rows: $(row_titles)" both row_shown "Page A" row_hidden "Page B"
"$D" "$P" nth tab-folder "$(folder_of Work)" press >/dev/null 2>&1; sleep 0.5

section "3. Moving, nesting, renaming, deleting"

rowact "Page B" "Remove from Folder"
expect "remove-from-folder-takes-it-out" "Page B x $(row_x 'Page B'), top $x_top" until_ 3 top_level "Page B"
fact Work "New Folder Inside"
until_ 3 has_folder 'New Folder'
name_folder Inner; sleep 0.5
rowact "Page B" "Move to Folder “Work › Inner”"
expect "nested-folders-get-a-path-title" "Page B actions: $("$D" "$P" nth tab-row "$(row_of 'Page B')" actions | grep -o 'Move to Folder[^|]*' | paste -sd ';' -)" \
    until_ 3 indented "Page B" 24
fact Play "Rename Folder"
name_folder Fun
expect "rename-renames" "folders: '$(folders)'" until_ 3 both has_folder Fun no_folder Play
fact Work "Delete Folder"
expect "delete-removes-the-folder" "folders: '$(folders)'" until_ 3 no_folder Work
expect "its-tabs-stay" "rows: $(row_titles)" both row_shown "Page A" row_shown "Page B"
expect "its-subfolder-moves-up" "folders: '$(folders)'" until_ 3 has_folder Inner

section "4. Opening, Clear, Spaces, pinning, relaunch"

n_before="$(rows)"
"$D" "$P" nth tab-row "$(row_of 'Page C')" press >/dev/null 2>&1; sleep 0.5 # Page C is in Fun
submit "$B/new-tab-opener.html" >/dev/null 2>&1; wait_for 10 tab-title "New tab opener"   # Page C's tab, in Fun
# NB: an AX press on a target=_blank link opens nothing (reported); this needs it.
until_ 5 "$D" "$P" tree-press page-view AXLink "Open Kilo"
until_ 10 row_shown "Kilo page"
expect "a-tab-opened-from-a-folder-joins-it" "Kilo page x $(row_x 'Kilo page'), top $x_top; rows: $(row_titles)" until_ 3 indented "Kilo page" 10
quit_
relaunch || fail "app-restarts"
until_ 15 has_folder Fun
expect "folders-survive-a-relaunch" "folders: '$(folders)'" both has_folder Fun has_folder Inner
expect "tabs-stay-in-their-folders-after-a-relaunch" "New tab opener x $(row_x 'New tab opener'), top $x_top" indented "New tab opener" 10
"$D" "$P" nth space-button "$("$D" "$P" selected space-button 2>/dev/null | awk '{print $1}')" act "Clear" >/dev/null 2>&1; sleep 1
expect "clear-spares-tabs-in-folders" "rows: $(row_titles)" both row_shown "New tab opener" row_shown "Page B"
expect "clear-closes-tabs-outside-folders" "rows: $(row_titles)" row_hidden "Page A"
rowact "Kilo page" "Pin Tab"
expect "pinning-takes-a-tab-out-of-its-folder" "tiles: $("$D" "$P" read-all pinned-tile | paste -sd '|' -); rows: $(row_titles)" until_ 3 bash -c "'$D' $P read-all pinned-tile | grep -q -x 'Kilo page'"
create_space "Space 2"; sleep 0.5
go_space Personal
rowact "Page B" "Move to Space 2"
go_space "Space 2"
expect "moving-to-another-space-takes-it-out" "rows: $(row_titles); Page B x $(row_x 'Page B'), top $x_top" top_level "Page B"
expect "never-crashes" "pid $P gone" kill -0 "$P"
quit_

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
