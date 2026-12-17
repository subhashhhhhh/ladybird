#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-27 (named containers, Zen style): containers of the user's own, made from New
# Tab's menu (here through new-tab-button's accessibility actions) or Settings; a tab opened in one keeps its sites apart
# from the default and from every other container; its row says so; it may sit in any Space; it comes back in its
# container after Reopen Closed Tab and a relaunch; removing a container asks, closes its tabs and deletes its data.
# The builder must not edit this file. If a check is wrong, message the tester.
#
# Background, through accessibility. Not tested here: the right-click menus themselves and "Reopen in Container" (menus
# only), a private window (offers no containers).
#
# Usage: Tests/SwiftUIFrontend/lad27_named_containers.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad27c-tests.XXXXXX")"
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
# Named containers.
ntb_act() { "$D" "$P" nth new-tab-button 1 act "$1" >/dev/null 2>&1; }
ntb_actions() { "$D" "$P" nth new-tab-button 1 actions 2>/dev/null | paste -sd ';' -; }
named() { sj "[c['name'] for c in j.get('containers', [])]"; }
cid_of() { sj "[c['id'] for c in j.get('containers', []) if c['name'] == '$1'][0]"; }
# add_container <name> <colour> <icon>
add_container() {
    ntb_act "Add New Container"; until_ 5 has container-editor || return 1
    "$D" "$P" type container-name-field "$1" >/dev/null 2>&1; sleep 0.2
    "$D" "$P" press "container-color-$2" >/dev/null 2>&1; "$D" "$P" press "container-icon-$3" >/dev/null 2>&1; sleep 0.2
    "$D" "$P" press container-done-button >/dev/null 2>&1
    until_ 5 bash -c "! '$D' $P exists container-editor"
}
# tab_in <container> <url>: New Tab in that container, the address given to its command bar.
tab_in() {
    ntb_act "New Tab in $1"; until_ 5 has command-bar-field || return 1
    "$D" "$P" submit command-bar-field "$2" >/dev/null 2>&1
}
# row_value <title>: the AXValue of the last tab row with that title. A row's label is its title; "read" gives its value
# first ("container Work"), so rows are found by their labels.
row_value() {
    local n; n="$("$D" "$P" labels tab-row 2>/dev/null | grep -n -x -F -- "$1" | tail -1 | cut -d: -f1)"
    [[ -n "$n" ]] && "$D" "$P" nth tab-row "$n" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'
}
row_in() { [[ "$(row_value "$1")" == *"container $2"* ]]; }
row_plain() { local v; v="$(row_value "$1")"; [[ -n "$("$D" "$P" labels tab-row 2>/dev/null | grep -x -F -- "$1")" && "$v" != *container* ]]; }
rows() { "$D" "$P" labels tab-row 2>/dev/null | paste -sd '|' -; }
set_c() { tab_in "$1" "$L/c/set.html?$2"; until_ 15 reported cset "v=$2"; }
get_c() { tab_in "$1" "$L/c/get.html?$2"; until_ 15 reported cget "who=$2&"; }
has_all() { for i in "$@"; do has "$i" || echo "$i"; done | paste -sd ' ' -; }
EDITOR_IDS=(container-name-field container-color-blue container-color-red container-icon-briefcase container-done-button container-cancel-button)

section "1. Making containers"

relaunch "$B/a.html" || { fail "app-starts"; exit 1; }
wait_for 15 tab-title "Page A"
acts="$(ntb_actions)"
expect "new-tab-offers-to-add-and-manage-containers" "actions: $acts" bash -c "[[ \$0 == *'Add New Container'* && \$0 == *'Manage Containers'* ]]" "$acts"
ntb_act "Add New Container"
expect "the-editor-opens" "no container-editor" until_ 5 has container-editor
expect "it-has-a-name-field-colours-and-icons" "missing: $(has_all "${EDITOR_IDS[@]}")" test -z "$(has_all "${EDITOR_IDS[@]}")"
"$D" "$P" type container-name-field "Nope" >/dev/null 2>&1; sleep 0.2
"$D" "$P" press container-cancel-button >/dev/null 2>&1
until_ 5 bash -c "! '$D' $P exists container-editor"; sleep 0.5
expect "cancel-makes-none" "containers: $(named)" bash -c "[[ \$0 != *Nope* ]]" "$(named)"
add_container Work blue briefcase
add_container Bank green fingerprint
expect "two-containers-are-kept" "containers in Sidebar.json: $(named)" until_ 3 is '["Work", "Bank"]' named
acts="$(ntb_actions)"
expect "new-tab-offers-each" "actions: $acts" bash -c "[[ \$0 == *'New Tab in Work'* && \$0 == *'New Tab in Bank'* ]]" "$acts"
ntb_act "New Tab in Work"
expect "a-container-tab-opens-the-command-bar-with-its-chip" "no command-bar-container-chip" until_ 5 has command-bar-container-chip
echo "       (the chip reads '$(read_ command-bar-container-chip)')"
"$D" "$P" submit command-bar-field "$L/a.html" >/dev/null 2>&1
expect "the-tab-loads" "title '$(read_ tab-title)'" wait_for 10 tab-title "Page A"
expect "its-row-says-its-container" "value '$(row_value 'Page A')'" until_ 3 row_in "Page A" Work
expect "the-address-field-shows-the-badge" "no address-container-badge" has address-container-badge
WORK_ID="$(cid_of Work)"
expect "the-tab-is-recorded-in-its-container" "Work's id '$WORK_ID'; tabContainers: $(sj "[w.get('tabContainers') for w in j['windows'].values()]")" \
    until_ 5 bash -c "[[ -n '$WORK_ID' ]] && grep -q -F '$WORK_ID' \"\$(find '$PROFILE' -name Sidebar.json | head -1)\" && [[ \$(grep -o -F '$WORK_ID' \"\$(find '$PROFILE' -name Sidebar.json | head -1)\" | wc -l) -ge 2 ]]"

section "2. Nothing is shared"

tab "$L/c/set.html?plain"; until_ 15 reported cset "v=plain"
expect "an-ordinary-tabs-row-says-no-container" "value '$(row_value 'Set plain')'" row_plain 'Set plain'
get_c Work work-before
expect "a-container-sees-nothing-of-the-default" "cookie|ls|idb|cache: $(all_of work-before)" is "|||" all_of work-before
set_c Work work
get_c Work work-after
expect "it-keeps-its-own" "cookie|ls|idb|cache: $(all_of work-after)" is "work|work|work|work" all_of work-after
get_c Bank bank-before
expect "another-container-sees-nothing-of-it" "cookie|ls|idb|cache: $(all_of bank-before)" is "|||" all_of bank-before
set_c Bank bank
get_in "$L" plain-after
expect "the-default-keeps-its-own" "cookie|ls|idb|cache: $(all_of plain-after)" is "plain|plain|plain|plain" all_of plain-after
get_c Work work-again
expect "and-the-first-container-still-its-own" "cookie|ls|idb|cache: $(all_of work-again)" is "work|work|work|work" all_of work-again
# The pop-up opens on the other host name: the container's data for it first.
tab_in Work "$I/c/set.html?work127"; until_ 15 reported cset "v=work127"
tab_in Work "$L/c/popup.html?popup-work"; wait_for 10 tab-title "Pop-up opener"
until_ 10 "$D" "$P" tree-press page-view AXButton "Open pop-up"
expect "a-pop-up-stays-in-the-container" "ls '$(got popup-work ls)', cookie '$(got popup-work cookie)'" until_ 15 bash -c "grep -q '^/event?kind=cget&who=popup-work&.*ls=work127' '$WORK/requests.log'"
until_ 5 bash -c "'$D' $P window-titles | grep -q 'Got popup-work'"
AXDRIVER_WINDOW="Got popup-work" "$D" "$P" close-window >/dev/null 2>&1
expect "the-pop-up-closes" "windows: $("$D" "$P" window-titles | paste -sd '|' -)" until_ 5 bash -c "! '$D' $P window-titles | grep -q 'Got popup-work'"
echo "       (history rows for the container's pages: $(sqlite3 "file:$PROFILE/data/History.db?mode=ro" "select count(*) from History where url like '%/c/get.html?work%'" 2>/dev/null); not judged: history is profile-wide by design, as far as the builder knows)"

# An address that a plain tab has open, given to a container's bar, opens in the container (it was switched to the
# plain tab before bcad059494).
plain_rows_before="$("$D" "$P" labels tab-row 2>/dev/null | grep -c -x 'Page B')"
tab "$L/b.html"; wait_for 10 tab-title "Page B"
n_before="$("$D" "$P" count tab-row)"
tab_in Work "$L/b.html"; sleep 3
expect "a-container-bar-opens-a-new-tab-for-an-address-already-open" "rows before $n_before, now $("$D" "$P" count tab-row): $(rows)" is $((n_before + 1)) "$D" "$P" count tab-row
expect "the-new-tab-is-in-the-container" "values of the Page B rows: $(n=0; for v in $("$D" "$P" labels tab-row | grep -n -x 'Page B' | cut -d: -f1); do printf '[%s] ' "$("$D" "$P" nth tab-row $v attrs | awk -F '\t' '$1 == "AXValue" { print $2 }')"; done)" \
    bash -c "for i in \$('$D' $P labels tab-row | grep -n -x 'Page B' | cut -d: -f1); do '$D' $P nth tab-row \$i attrs | awk -F '\t' '\$1 == \"AXValue\" { print \$2 }'; done | grep -q 'container Work'"
expect "and-the-plain-one-stays-plain" "Page B rows without a container: $(for i in $("$D" "$P" labels tab-row | grep -n -x 'Page B' | cut -d: -f1); do "$D" "$P" nth tab-row $i attrs | awk -F '\t' '$1 == "AXValue" { print $2 }'; done | grep -v -c container)" \
    bash -c "[[ \$(for i in \$('$D' $P labels tab-row | grep -n -x 'Page B' | cut -d: -f1); do '$D' $P nth tab-row \$i attrs | awk -F '\t' '\$1 == \"AXValue\" { print \$2 }'; done | grep -v -c container) -ge 1 ]]"

section "3. Any Space"

create_space Other
go_space Other
tab_in Work "$L/c/get.html?work-other"; until_ 15 reported cget "who=work-other&"
expect "a-container-tab-opens-in-another-space" "active '$(active)'; rows: $(rows)" is Other active
expect "and-sees-its-containers-data-there" "cookie|ls|idb|cache: $(all_of work-other)" is "work|work|work|work" all_of work-other
expect "its-row-says-its-container-there" "value '$(row_value 'Got work-other')'" until_ 3 row_in "Got work-other" Work

section "4. Reopen and relaunch"

# Menus act only on a key window, so the tab is closed by its row's action and reopened from the command bar.
wo="$("$D" "$P" labels tab-row 2>/dev/null | grep -n -x 'Got work-other' | tail -1 | cut -d: -f1)"
"$D" "$P" nth tab-row "${wo:-1}" act "Close Tab" >/dev/null 2>&1
expect "the-container-tab-closes" "rows: $(rows)" until_ 5 bash -c "! '$D' $P labels tab-row | grep -q -x 'Got work-other'"
"$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 5 has command-bar-field
"$D" "$P" type command-bar-field "reopen" >/dev/null 2>&1
until_ 5 bash -c "'$D' $P labels command-bar-row | grep -q -x 'Reopen Closed Tab'"
"$D" "$P" nth command-bar-row "$("$D" "$P" labels command-bar-row 2>/dev/null | grep -n -x 'Reopen Closed Tab' | head -1 | cut -d: -f1)" press >/dev/null 2>&1
expect "a-reopened-tab-comes-back" "rows: $(rows)" until_ 8 bash -c "'$D' $P labels tab-row | grep -q -x 'Got work-other'"
expect "in-its-container" "value '$(row_value 'Got work-other')'" until_ 5 row_in "Got work-other" Work
quit_
relaunch || fail "app-restarts"
until_ 15 bash -c "'$D' $P labels space-button | grep -q -x Other"
expect "the-containers-come-back" "containers: $(named)" is '["Work", "Bank"]' named
go_space Other
expect "a-restored-tab-is-in-its-container" "value '$(row_value 'Got work-other')'; rows $(rows)" until_ 10 row_in "Got work-other" Work
get_c Work work-relaunch
expect "the-container-keeps-its-data-over-a-relaunch" "cookie|ls|idb|cache: $(all_of work-relaunch)" is "work|work|work|work" all_of work-relaunch
get_in "$L" plain-relaunch
expect "and-the-default-its-own" "cookie|ls|idb|cache: $(all_of plain-relaunch)" is "plain|plain|plain|plain" all_of plain-relaunch

section "5. Settings, and removing a container"

quit_
relaunch -SpinneShow settings:containers || fail "app-restarts-with-settings"
expect "settings-lists-the-containers" "rows: $("$D" "$P" labels settings-container-row 2>/dev/null | paste -sd '|' -)" until_ 10 bash -c "[[ \$('$D' $P count settings-container-row) == 2 ]]"
bank_row="$("$D" "$P" labels settings-container-row 2>/dev/null | grep -n Bank | head -1 | cut -d: -f1)"
dirs_before="$(containers)"
echo "       (data/Containers holds $dirs_before folders)"
"$D" "$P" nth settings-container-remove "${bank_row:-2}" press >/dev/null 2>&1
expect "removing-asks-first" "no remove-container-confirm-button" until_ 5 has remove-container-confirm-button
alert="$("$D" "$P" dump 2>/dev/null | grep -i -E "can.t be undone|signed out|Remove \"Bank\"" | head -3 | tr '\n' ' ')"
expect "the-alert-says-it-cannot-be-undone" "alert text found: '$alert'" bash -c "[[ \$0 == *undone* ]]" "$alert"
"$D" "$P" press remove-container-cancel-button >/dev/null 2>&1; sleep 0.8
expect "cancel-keeps-it" "containers: $(named)" is '["Work", "Bank"]' named
"$D" "$P" nth settings-container-remove "${bank_row:-2}" press >/dev/null 2>&1; until_ 5 has remove-container-confirm-button
"$D" "$P" press remove-container-confirm-button >/dev/null 2>&1
expect "confirming-removes-it" "containers: $(named)" until_ 5 is '["Work"]' named
expect "its-data-goes" "data/Containers held $dirs_before, now $(containers)" until_ 60 bash -c "[[ \$(ls '$PROFILE/data/Containers' 2>/dev/null | wc -l) -lt $dirs_before ]]"
get_c Work work-end
expect "the-other-container-is-untouched" "cookie|ls|idb|cache: $(all_of work-end)" is "work|work|work|work" all_of work-end
expect "never-crashes" "pid $P gone" kill -0 "$P"
quit_

section "6. Bringing Zen's containers over"

# A Zen profile of the suite's own, never the user's: -LadybirdImportHome points the importer at it. Its containers:
# Work (by Zen's own label, so it meets this profile's Work), Banking by name, and Secret, not public, which stays.
# Its cookies, all for 127.0.0.1: one in each container, one in none, one partitioned in Banking, one expired in Work.
ZH="$WORK/zen-home"; ZP="$ZH/Library/Application Support/Zen/Profiles/zt12345.default-release"; mkdir -p "$ZP"
FF="$SOURCE_DIR/references/ardia/packages/import/fixtures/home/Library/Application Support/Firefox/Profiles/abcd1234.default-release"
cp "$FF/places.sqlite" "$ZP/" 2>/dev/null || sqlite3 "$ZP/places.sqlite" "CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT);"
cat >"$ZP/containers.json" <<'JSON'
{ "version": 5, "lastUserContextId": 3, "identities": [
  { "userContextId": 1, "public": true, "icon": "briefcase", "color": "orange", "l10nId": "userContextWork.label" },
  { "userContextId": 2, "public": true, "icon": "dollar", "color": "cyan", "name": "Banking" },
  { "userContextId": 3, "public": false, "icon": "fingerprint", "color": "red", "name": "Secret" } ] }
JSON
sqlite3 "$ZP/cookies.sqlite" "CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT, host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER, inBrowserElement INTEGER DEFAULT 0, sameSite INTEGER DEFAULT 0, rawSameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0, isPartitionedAttributeSet INTEGER DEFAULT 0);
INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, creationTime, isSecure, isHttpOnly) VALUES
 ('^userContextId=1', 'ck', 'zenwork', '127.0.0.1', '/', 4102444800, 1700000000000000, 1700000000000000, 0, 0),
 ('^userContextId=2', 'ck', 'zenbank', '127.0.0.1', '/', 4102444800, 1700000000000000, 1700000000000000, 0, 0),
 ('^userContextId=3', 'ck', 'zensecret', '127.0.0.1', '/', 4102444800, 1700000000000000, 1700000000000000, 0, 0),
 ('', 'ck', 'zendefault', '127.0.0.1', '/', 4102444800, 1700000000000000, 1700000000000000, 0, 0),
 ('^userContextId=2&partitionKey=%28http%2Cexample.com%29', 'pk', 'zenpart', '127.0.0.1', '/', 4102444800, 1700000000000000, 1700000000000000, 0, 0),
 ('^userContextId=1', 'old', 'zenold', '127.0.0.1', '/', 978307200, 1700000000000000, 1700000000000000, 0, 0);"
zen_sum() { (cd "$ZH" && find . -type f -print0 | sort -z | xargs -0 shasum) | shasum | cut -c1-16; }
zen_before="$(zen_sum)"
relaunch -LadybirdImportHome "$ZH" -SpinneShow settings:containers || fail "app-restarts-for-the-bring-over"
expect "settings-offers-zens-containers" "no settings-containers-bring-over" until_ 10 has settings-containers-bring-over
expect "one-row-for-the-one-profile" "count $("$D" "$P" count settings-containers-bring-over)" is 1 "$D" "$P" count settings-containers-bring-over
"$D" "$P" press settings-containers-bring-over >/dev/null 2>&1
expect "the-public-ones-come-over-work-is-met" "containers: $(named)" until_ 10 is '["Work", "Banking"]' named
echo "       (the row now says: $("$D" "$P" dump 2>/dev/null | grep -i -m2 -E 'containers? added|already had' | tr '\n' ' ' | cut -c1-240))"
banking_colour="$(sj "[c.get('color') for c in j.get('containers', []) if c['name'] == 'Banking'][0]")"
expect "zens-cyan-is-turquoise-here" "Banking's colour '$banking_colour'" is turquoise sj "[c.get('color') for c in j.get('containers', []) if c['name'] == 'Banking'][0]"
tab_in Work "$I/c/get.html?zen-work"; until_ 15 reported cget "who=zen-work&"
expect "work-gets-its-zen-sign-in" "cookie '$(got zen-work cookie)'" is zenwork got zen-work cookie
tab_in Banking "$I/c/get.html?zen-bank"; until_ 15 reported cget "who=zen-bank&"
expect "banking-gets-its-own" "cookie '$(got zen-bank cookie)'" is zenbank got zen-bank cookie
get_in "$I" zen-plain
expect "the-default-gets-none-of-zens" "cookie '$(got zen-plain cookie)'" bash -c "[[ \$0 != zen* ]]" "$(got zen-plain cookie)"
# Every cookie value in Spinne's jars (each Ladybird.db, read from a copy with its -wal: the app has them open).
jar_values() {
    local db n=0
    for db in "$PROFILE"/data/Containers/*/Ladybird.db "$PROFILE"/data/Ladybird.db; do
        [[ -f "$db" ]] || continue; n=$((n + 1)); rm -rf "$WORK/jar$n"; mkdir -p "$WORK/jar$n"; cp "$db"* "$WORK/jar$n/" 2>/dev/null
        for t in Cookies PartitionedCookies HostOnlyKeyedCookies; do sqlite3 "$WORK/jar$n/Ladybird.db" "select value from $t" 2>/dev/null; done
    done
}
# The jars reach the disk some time after the import (about a minute, by the builder's check).
until_ 90 bash -c "$(declare -f jar_values); PROFILE='$PROFILE' WORK='$WORK'; [[ \$(jar_values | grep -c '^zen') -ge 2 ]]"; sleep 3
jar_rows="$(jar_values | grep '^zen' | sort | paste -sd ' ' -)"
expect "no-private-partitioned-expired-or-default-cookie-comes" "zen values in Spinne's jars: '$jar_rows'" is "zenbank zenwork" bash -c "echo '$jar_rows'"
# A second Bring Over makes nothing twice: the same containers, and each container's sign-in still once.
"$D" "$P" press settings-containers-bring-over >/dev/null 2>&1; sleep 3
expect "a-second-bring-over-makes-no-second-container" "containers: $(named)" is '["Work", "Banking"]' named
until_ 90 bash -c "$(declare -f jar_values); PROFILE='$PROFILE' WORK='$WORK'; [[ \$(jar_values | grep -c '^zen') -ge 2 ]]"; sleep 5
expect "nor-a-second-sign-in" "zen values in Spinne's jars: '$(jar_values | grep '^zen' | sort | paste -sd ' ' -)'" is "zenbank zenwork" bash -c "$(declare -f jar_values); PROFILE='$PROFILE' WORK='$WORK'; jar_values | grep '^zen' | sort | paste -sd ' ' -"
expect "the-zen-profile-is-not-changed" "sum $zen_before then $(zen_sum)" is "$zen_before" zen_sum
expect "never-crashes-after-the-bring-over" "pid $P gone" kill -0 "$P"
quit_

sleep 5
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports: $new_reports" test -z "$new_reports"
printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then printf 'Failed:\n'; printf '  %s\n' "${FAILED_NAMES[@]}"; exit 1; fi
