#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-55, the command bar. The builder must not edit this file. If a check is wrong,
# message the tester.
#
# Background (through accessibility and the menu bar): File > New Tab and Open Location… open the bar; what it finds
# (open tabs in every Space, the shown one left out; commands only when available; Spaces); choosing a row; a new tab
# from the bar; the sidebar's field taking over; compact mode. With FOCUS_OK=1 (the user's OK): the keys, ↓/↑, Return,
# ⌘Return, Tab, Esc.
#
# Usage: Tests/SwiftUIFrontend/lad55_command_bar.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad55-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
crash_reports() { ls ~/Library/Logs/DiagnosticReports/ 2>/dev/null | grep '^Spinne-' | sort; }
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

echo "LAD-55 command bar suite"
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
    open -n -g "$APP" --args -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO "$@"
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
editor_closed() { until_ 5 bash -c "! '$D' $P exists space-name-field"; }
theme() { local i; i="$("$D" "$P" selected space-theme-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" nth space-theme-button "$i" read 2>/dev/null; }
pick_theme() { local i; i="$("$D" "$P" read-all space-theme-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1)"; "$D" "$P" nth space-theme-button "$i" press >/dev/null 2>&1; }
bar_open() { has command-bar; }
bar_shut() { until_ 5 bash -c "! '$D' $P exists command-bar"; }
bar_field() { read_ command-bar-field; }
bar_type() { "$D" "$P" type command-bar-field "$1" >/dev/null 2>&1; sleep 0.6; }
# bar_rows: one line per row, "value|label|hint".
bar_rows() {
    local n i; n="$("$D" "$P" count command-bar-row 2>/dev/null)"; n="${n:-0}"
    paste -d '|' <(for ((i = 1; i <= n; i++)); do "$D" "$P" nth command-bar-row "$i" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; done) \
        <("$D" "$P" labels command-bar-row 2>/dev/null) \
        <(for ((i = 1; i <= n; i++)); do "$D" "$P" nth command-bar-row "$i" help 2>/dev/null; done)
}
shown_rows() { bar_rows | paste -sd ';' -; }
row_no() { bar_rows | grep -n -E -- "$1" | head -1 | cut -d: -f1; }  # first row matching an ERE on "value|label|hint"
has_row() { bar_rows | grep -q -E -- "$1"; }
choose() { local n; n="$(row_no "$1")"; [[ -n "$n" ]] && "$D" "$P" nth command-bar-row "$n" press >/dev/null 2>&1; }
# File's items are disabled with no key window (the app in the background), so New Tab goes through the sidebar's
# new-tab button, which opens the bar the same way. The menu itself is checked with FOCUS_OK=1.
open_new() { "$D" "$P" menu File "New Tab" >/dev/null 2>&1 || "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 3 bar_open; }
open_loc() { "$D" "$P" menu File "Open Location…" >/dev/null 2>&1; until_ 3 bar_open; }
close_bar() { "$D" "$P" focus address-field >/dev/null 2>&1; leave_field; bar_shut; }

section "1. Opening the bar"

relaunch "$B/a.html" || fail "app-starts"
wait_for 15 tab-title "Page A"
expect "closed-at-the-start" "command-bar is there" bash -c "! '$D' $P exists command-bar"
expect "file-new-tab-is-in-the-menu" "File: $("$D" "$P" menu-items File 2>/dev/null | cut -f1 | paste -sd ';' -)" bash -c "'$D' $P menu-items File | cut -f1 | grep -q -x 'New Tab'"
n0="$(rows)"
open_new
expect "new-tab-opens-the-bar" "no command-bar" bar_open
expect "its-label-is-command-bar" "labels: $("$D" "$P" labels command-bar 2>/dev/null)" is "Command Bar" "$D" "$P" labels command-bar
expect "new-tab-starts-empty" "field '$(bar_field)'" is "" bar_field
expect "the-bar-has-the-keyboard" "focused: $("$D" "$P" focused command-bar-field 2>&1)" is yes "$D" "$P" focused command-bar-field
expect "opening-adds-no-row" "rows $n0 then $(rows)" is "$n0" rows
expect "the-sidebar-field-is-unchanged" "address-field '$(read_ address-field)'" bash -c "[[ '$(read_ address-field)' == *'a.html'* || '$(read_ address-field)' == '$SITE'* ]]"
close_bar
expect "leaving-it-closes-it" "command-bar still there" bar_shut
expect "an-abandoned-new-tab-adds-no-row" "rows $n0 then $(rows)" is "$n0" rows

section "2. Going somewhere"

open_new
"$D" "$P" submit command-bar-field "$B/b.html" >/dev/null 2>&1
expect "a-url-from-new-tab-opens-a-new-tab" "rows $n0 then $(rows): $(row_titles)" until_ 10 is "$((n0 + 1))" rows
expect "and-loads-it" "$(show)" wait_for 10 tab-title "Page B"
expect "the-bar-closes" "command-bar still there" bar_shut
expect "page-a-stays" "rows: $(row_titles)" bash -c "'$D' $P read-all tab-row | grep -q -x 'Page A'"

# The sidebar field taking the keyboard closes the bar; a pending new tab carries over to it.
open_new
bar_type "zzz-unused"
"$D" "$P" submit address-field "$B/w/kilo.html" >/dev/null 2>&1
expect "the-sidebar-field-takes-over" "command-bar still there" bar_shut
expect "and-the-new-tab-carries-over" "rows $(rows): $(row_titles)" until_ 10 bash -c "'$D' $P read-all tab-row | grep -q -x 'Kilo page'"
expect "as-one-more-row" "rows $(rows)" is "$((n0 + 2))" rows

section "3. Open tabs"

# Rows now: Welcome?, Page A, Page B, Kilo page (shown).
open_new
bar_type "page"
expect "finds-open-tabs-by-title" "rows: $(shown_rows)" until_ 3 has_row '^tab\|Page A\|'
expect "every-matching-tab" "rows: $(shown_rows)" has_row '^tab\|Page B\|'
# After New Tab the shown tab is found too (choosing it only closes the bar); after Open Location… it's left out (focused).
bar_type "kilo"
expect "new-tab-finds-the-shown-tab-too" "rows: $(shown_rows)" until_ 3 has_row '^tab\|Kilo page\|'
rk="$(rows)"
choose '^tab\|Kilo page\|'
expect "choosing-the-shown-tab-closes-the-bar" "command-bar still there" bar_shut
expect "and-changes-nothing" "rows $rk then $(rows); $(show)" bash -c "[[ \$('$D' $P count tab-row) == $rk && \$('$D' $P read tab-title) == 'Kilo page' ]]"
open_new
bar_type "b.html"
expect "finds-by-url" "rows: $(shown_rows)" until_ 3 has_row '^tab\|Page B\|'
# Words match anywhere in the title or URL ("a" is in "page"), so the second word is the URL's own.
bar_type "PAGE A.HTML"
expect "ignores-case" "rows: $(shown_rows)" until_ 3 has_row '^tab\|Page A\|'
expect "all-words-must-match" "rows: $(shown_rows)" bash -c "! '$D' $P labels command-bar-row | grep -q -x -E 'Page B|Kilo page'"
expect "tab-rows-come-first" "rows: $(shown_rows)" bash -c "[[ \$('$D' $P nth command-bar-row 1 attrs | awk -F '\t' '\$1 == \"AXValue\" { print \$2 }') == tab ]]"
rows_before="$(rows)"
choose '^tab\|Page A\|'
expect "choosing-a-tab-shows-it" "$(show)" until_ 5 is "Page A" read_ tab-title
expect "without-a-new-tab" "rows $rows_before then $(rows)" is "$rows_before" rows
expect "and-closes-the-bar" "command-bar still there" bar_shut
for i in 1 2 3 4 5; do submit "$B/a.html?$i" >/dev/null 2>&1; done
open_new; bar_type "a.html"
ntabs="$(bar_rows | grep -c '^tab|')"
expect "at-most-four-tabs" "tab rows: $ntabs; $(shown_rows)" test "${ntabs:-0}" -le 4 -a "${ntabs:-0}" -ge 1
close_bar

section "4. Commands"

open_new; bar_type "duplicate"
expect "finds-a-command-by-name" "rows: $(shown_rows)" until_ 3 has_row '^command\|Duplicate Tab\|'
expect "its-hint-says-command" "rows: $(shown_rows)" has_row '^command\|Duplicate Tab\|Command'
r1="$(rows)"; t1="$(read_ tab-title)"
choose '^command\|Duplicate Tab\|'
expect "choosing-it-runs-it" "rows $r1 then $(rows)" until_ 5 is "$((r1 + 1))" rows
expect "the-duplicate-is-the-same-page" "$(show) (was '$t1')" until_ 10 is "$t1" read_ tab-title
expect "duplicate-tab-is-in-the-tabs-menu" "Tabs: $("$D" "$P" menu-items Tabs 2>/dev/null | cut -f1 | paste -sd ';' -)" bash -c "'$D' $P menu-items Tabs | cut -f1 | grep -q -x 'Duplicate Tab'"
bar_shut
open_new; bar_type "x"
ncmd="$(bar_rows | grep -c '^command|')"
expect "at-most-five-commands" "command rows: $ncmd; $(shown_rows)" test "${ncmd:-0}" -le 5
# Commands are offered only when available. Reopen Closed Tab: not before a tab is closed, then yes. (The File item
# stays on regardless: its state isn't observable, so only the bar is checked.)
bar_type "reopen"
expect "no-reopen-with-nothing-closed" "rows: $(shown_rows)" bash -c "sleep 0.3; ! '$D' $P labels command-bar-row | grep -q -x 'Reopen Closed Tab'"
close_bar
rc="$(rows)"
"$D" "$P" nth tab-row "$rc" act "Close Tab" >/dev/null 2>&1
until_ 5 is "$((rc - 1))" rows
open_new; bar_type "reopen"
expect "reopen-once-a-tab-is-closed" "rows: $(shown_rows)" until_ 3 bash -c "'$D' $P labels command-bar-row | grep -q -x 'Reopen Closed Tab'"
choose '^command\|Reopen Closed Tab\|'
expect "and-it-reopens-it" "rows $((rc - 1)) then $(rows)" until_ 10 is "$rc" rows
bar_shut
# Every command row is a real menu item somewhere (one registry). The menu's toggle "Tabs on the Right" is
# "Put Tabs on the Left/Right" in the bar, and the Space rows are the bar's own.
open_new; bar_type "tab"
menus="$(for m in File Edit View History Bookmarks Tabs Window; do "$D" "$P" menu-items "$m" 2>/dev/null | cut -f1; done)"
missing="$(bar_rows | awk -F '|' '$1 == "command" { print $2 }' | grep -v -E '^(Switch to Space|Move Tab to) |^Put Tabs on the (Left|Right)$' | while read -r c; do grep -q -x -F -- "$c" <<<"$menus" || echo "$c"; done | paste -sd ';' -)"
expect "commands-are-the-menus-items" "not in any menu: $missing" test -z "$missing"
close_bar

section "5. Spaces"

"$D" "$P" press new-space-button >/dev/null 2>&1; editor_open
"$D" "$P" type space-name-field "Reading" >/dev/null 2>&1
"$D" "$P" press space-editor-done-button >/dev/null 2>&1; editor_closed
until_ 5 is "Personal|Reading" spaces
submit "$B/w/lima.html" >/dev/null 2>&1; until_ 10 is "Reading" active
wait_for 10 tab-title "Lima page"
go_space Personal
open_new; bar_type "lima"
expect "finds-tabs-in-other-spaces" "rows: $(shown_rows)" until_ 3 has_row '^tab\|Lima page\|'
choose '^tab\|Lima page\|'
expect "choosing-it-goes-to-its-space" "active '$(active)', $(show)" until_ 5 is "Reading" active
expect "and-shows-it" "$(show)" until_ 5 is "Lima page" read_ tab-title
go_space Personal
open_new; bar_type "reading"
expect "offers-switch-to-space" "rows: $(shown_rows)" until_ 3 has_row '^command\|Switch to Space Reading\|'
expect "and-move-tab-to" "rows: $(shown_rows)" has_row '^command\|Move Tab to Reading\|'
expect "not-to-the-space-it-is-in" "rows: $(shown_rows)" bash -c "! '$D' $P labels command-bar-row | grep -q 'Personal'"
moved="$(read_ tab-title)"; pr="$(rows)"
choose '^command\|Move Tab to Reading\|'
expect "move-tab-moves-it" "Personal rows $pr then $(rows)" until_ 5 is "$((pr - 1))" rows
go_space Reading
expect "it-is-in-reading" "Reading rows: $(row_titles)" until_ 5 bash -c "'$D' $P read-all tab-row | grep -q -x -F '$moved'"
go_space Personal
open_new; bar_type "switch reading"
choose '^command\|Switch to Space Reading\|'
expect "switch-to-space-switches" "active '$(active)'" until_ 5 is "Reading" active
go_space Personal

# Show Next/Previous Tab need more than one visible tab: Reading has one now.
go_space Reading
until_ 5 is 1 rows || { while [[ "$(rows)" -gt 1 ]]; do "$D" "$P" nth tab-row "$(rows)" act "Close Tab" >/dev/null 2>&1; sleep 0.5; done; }
open_new; bar_type "show"
expect "no-next-or-previous-tab-with-one-tab" "rows: $(shown_rows)" bash -c "sleep 0.3; ! '$D' $P labels command-bar-row | grep -q -E -x 'Show (Next|Previous) Tab'"
close_bar
open_new; "$D" "$P" submit command-bar-field "$B/b.html" >/dev/null 2>&1; until_ 10 is 2 rows
open_new; bar_type "show next"
expect "next-tab-with-two" "rows: $(shown_rows)" until_ 3 bash -c "'$D' $P labels command-bar-row | grep -q -x 'Show Next Tab'"
close_bar
go_space Personal

# A separate Space: moving a tab into it reopens the tab there, after asking (LAD-54).
"$D" "$P" press new-space-button >/dev/null 2>&1; editor_open
"$D" "$P" type space-name-field "Apart" >/dev/null 2>&1
"$D" "$P" press space-keeps-sites-apart-toggle >/dev/null 2>&1; sleep 0.3
"$D" "$P" press space-editor-done-button >/dev/null 2>&1; editor_closed
until_ 5 is "Personal|Reading|Apart" spaces
submit "$B/a.html?apart" >/dev/null 2>&1; sleep 1
go_space Personal
open_new; bar_type "apart"
expect "offers-switch-to-a-separate-space" "rows: $(shown_rows)" until_ 3 has_row '^command\|Switch to Space Apart\|'
expect "move-into-it-asks-first" "rows: $(shown_rows)" bash -c "'$D' $P labels command-bar-row | grep -q -x 'Move Tab to Apart…' && ! '$D' $P labels command-bar-row | grep -q -x 'Move Tab to Apart'"
close_bar
ra="$("$D" "$P" nth tab-row 1 actions 2>/dev/null | grep -o 'Name:Move to [^|]*' | sed 's/ *$//' | paste -sd ';' -)"
expect "the-row-menu-says-move-to-apart-with-an-ellipsis" "moves: $ra" bash -c "grep -q 'Move to Apart…' <<<\"\$0\" && grep -q 'Move to Reading' <<<\"\$0\" && ! grep -q 'Move to Reading…' <<<\"\$0\"" "$ra"

# A new tab from the bar opens in the active Space's container.
go_space Apart
open_new; "$D" "$P" submit command-bar-field "$L/c/set.html?apart" >/dev/null 2>&1
until_ 10 bash -c "grep -q '^/c/set.html?apart' '$WORK/requests.log'"
go_space Personal
open_new; "$D" "$P" submit command-bar-field "$L/c/get.html?personal" >/dev/null 2>&1
until_ 15 bash -c "grep -q '^/event?kind=cget&who=personal' '$WORK/requests.log'"
leak="$(grep '^/event?kind=cget' "$WORK/requests.log" | grep 'personal' | grep -c 'apart')"
expect "a-new-tab-from-the-bar-stays-in-its-space" "personal tab saw apart's data $leak times: $(grep '^/event?kind=cget' "$WORK/requests.log" | tail -2)" test "${leak:-0}" -eq 0

# Moving a tab into Apart: it asks; Cancel leaves it; Reopen closes it here and opens its URL at the end of Apart's
# list, in Apart's container, without switching Space.
typed_here() { open_new; "$D" "$P" submit command-bar-field "$1" >/dev/null 2>&1; bar_shut; }
typed_here "$L/c/get.html?moved"
until_ 15 bash -c "grep -q '^/event?kind=cget&who=moved&' '$WORK/requests.log'"
pm="$(rows)"; am_before="$(grep -c '^/event?kind=cget&who=moved&' "$WORK/requests.log")"
open_new; bar_type "move apart"
choose '^command\|Move Tab to Apart…\|'
expect "it-asks" "no container-move-confirm-button" until_ 5 has container-move-confirm-button
expect "naming-the-space" "alert: $("$D" "$P" dump 2>/dev/null | grep -o 'Reopen the tab in[^"]*' | head -1)" bash -c "'$D' $P dump | grep -q 'Reopen the tab in “Apart”?'"
"$D" "$P" press container-move-cancel-button >/dev/null 2>&1
expect "cancel-closes-the-alert" "container-move-confirm-button still there" until_ 5 bash -c "! '$D' $P exists container-move-confirm-button"
expect "and-leaves-the-tab" "rows $pm then $(rows); $(show)" bash -c "[[ \$('$D' $P count tab-row) == $pm ]] && '$D' $P read-all tab-row | grep -q -x 'Container get'"
open_new; bar_type "move apart"
choose '^command\|Move Tab to Apart…\|'
until_ 5 has container-move-confirm-button
"$D" "$P" press container-move-confirm-button >/dev/null 2>&1
expect "reopen-closes-it-here" "rows $pm then $(rows)" until_ 5 is "$((pm - 1))" rows
expect "the-window-stays-on-its-space" "active '$(active)'" is Personal active
until_ 15 bash -c "[[ \$(grep -c '^/event?kind=cget&who=moved&' '$WORK/requests.log') -gt $am_before ]]"
mc="$(grep '^/event?kind=cget&who=moved&' "$WORK/requests.log" | tail -1 | sed -E 's/.*[?&]cookie=([^&]*).*/\1/')"
expect "it-reopens-in-the-target-container" "reopened tab saw cookie '$mc'" test "$mc" == apart
go_space Apart
expect "at-the-end-of-aparts-list" "Apart rows: $(row_titles)" bash -c "[[ \$('$D' $P read-all tab-row | tail -1) == 'Container get' ]]"
go_space Personal

section "6. The omnibox"

open_new; bar_type "$SITE/w/ki"
expect "omnibox-rows-follow" "rows: $(shown_rows)" until_ 5 bash -c "'$D' $P count command-bar-row | grep -q -v '^0$' && ! '$D' $P nth command-bar-row 1 attrs | awk -F '\t' '\$1 == \"AXValue\" { print \$2 }' | grep -q -x command"
kinds="$(bar_rows | cut -d'|' -f1 | sort -u | paste -sd ' ' -)"
expect "rows-say-their-kind" "kinds: $kinds" bash -c "[[ -n '$kinds' ]] && ! grep -q -v -E '^(tab|command|address|history|bookmark|search)$' <<<\"\$(tr ' ' '\n' <<<'$kinds')\""
close_bar
"$D" "$P" type address-field "$SITE/w/ki" >/dev/null 2>&1; sleep 0.8
sk="$(for i in $(seq 1 "$("$D" "$P" count address-suggestion 2>/dev/null || echo 0)"); do "$D" "$P" nth address-suggestion "$i" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; done | sort -u | paste -sd ' ' -)"
expect "the-sidebar-rows-carry-kinds-too" "sidebar row values: '$sk'" bash -c "[[ -n \$0 ]] && ! tr ' ' '\n' <<<\"\$0\" | grep -q -v -E '^(address|history|bookmark|search)$'" "$sk"
leave_field

if [[ "${FOCUS_OK:-}" == 1 ]]; then
    section "8. Keys (focused)"
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    k() { "$X" key "$P" "$@"; sleep 0.3; }
    t() { "$X" type "$P" "$1"; sleep 0.8; }
    "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && break; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    go_space Personal
    k t cmd
    expect "command-t-opens-it" "no command-bar" until_ 3 bar_open
    expect "empty" "field '$(bar_field)'" is "" bar_field
    k escape
    expect "escape-closes-it" "command-bar still there" bar_shut
    r2="$(rows)"; u2="$(read_ tab-url)"
    expect "escape-changes-nothing" "rows $r2 then $(rows), url $u2 then $(read_ tab-url)" bash -c "[[ \$('$D' $P count tab-row) == $r2 && \$('$D' $P read tab-url) == '$u2' ]]"
    k l cmd
    expect "command-l-opens-it-with-the-url" "field '$(bar_field)'" until_ 3 is "$u2" bar_field
    t "$B/b.html"
    expect "typing-replaces-the-selected-url" "field '$(bar_field)'" is "$B/b.html" bar_field
    k return
    expect "return-goes-there" "$(show)" wait_for 10 tab-title "Page B"
    expect "in-the-same-tab" "rows $r2 then $(rows)" is "$r2" rows
    k l cmd; t "$B/c.html"; k return cmd
    expect "command-return-opens-a-new-tab-even-after-command-l" "rows $r2 then $(rows); $(show)" until_ 10 is "$((r2 + 1))" rows
    k t cmd; t "page a"
    first="$(bar_rows | head -1)"
    k down
    sel1="$("$D" "$P" selected command-bar-row 2>/dev/null)"
    k return
    expect "down-then-return-does-the-chosen-row" "first row '$first', selected $sel1; $(show)" until_ 5 bash -c "[[ '$first' == tab* ]] && [[ \$('$D' $P read tab-title) == 'Page A' ]]"
    k t cmd; t "$SITE/w/ki"
    k tab
    expect "tab-takes-the-inline-completion" "field '$(bar_field)'" until_ 2 bash -c "[[ \$('$D' $P read command-bar-field) == *kilo.html ]]"
    k escape; bar_shut
    k t cmd; t "duplicate"
    k down; k down; k up
    expect "up-and-down-move-through-the-rows" "selected: $("$D" "$P" selected command-bar-row 2>/dev/null); rows: $(shown_rows)" bash -c "[[ -n \$('$D' $P selected command-bar-row) ]]"
    k escape; bar_shut

    section "9. Open Location… and compact mode (focused)"
    u9="$(read_ tab-url)"
    k l cmd
    expect "open-location-opens-the-bar" "no command-bar" until_ 3 bar_open
    expect "it-holds-the-full-url" "field '$(bar_field)', tab $u9" is "$u9" bar_field
    t "kilo"
    expect "open-location-leaves-the-shown-tab-out" "rows: $(shown_rows); $(show)" bash -c "[[ \$('$D' $P read tab-title) != 'Kilo page' ]] || ! '$D' $P labels command-bar-row | grep -q -x 'Kilo page'"
    k escape; bar_shut
    "$D" "$P" press compact-mode-button >/dev/null 2>&1
    until_ 3 bash -c "! '$D' $P exists address-field"
    k t cmd
    expect "the-bar-opens-in-compact-mode" "no command-bar" until_ 3 bar_open
    expect "without-bringing-the-sidebar-out" "address-field reachable" bash -c "! '$D' $P exists address-field"
    "$D" "$P" submit command-bar-field "$B/b.html" >/dev/null 2>&1
    expect "and-works" "$(show)" wait_for 10 tab-title "Page B"
    expect "the-sidebar-stays-hidden" "address-field reachable" bash -c "sleep 1; ! '$D' $P exists address-field"
    k s cmd
fi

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
