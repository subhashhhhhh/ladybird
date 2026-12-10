#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-55, the command bar. The builder must not edit this file. If a check is wrong,
# message the tester.
#
# Background (through accessibility and the menu bar): File > New Tab and Open Location… open the bar; what it finds
# (open tabs in every Space, the shown one left out; commands only when available; Spaces); choosing a row; a new tab
# from the bar; the sidebar's field taking over; compact mode. With FOCUS_OK=1 (the user's OK): the keys, ↓/↑, Return,
# ⌘Return, Tab, Esc. Section 7 (LAD-58): the empty list, geometry, ranking, typos, site search, the foot's hint,
# refusing, learning and private windows in the background; Actions, the site chip, drafts, ⇧⌫ and ⌥Return focused.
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
    # LAD55_STDERR=<prefix> keeps each launch's stderr in <prefix>.<n>; LAD55_ARGS adds launch flags (both for diagnosis only).
    local io=(); [[ -n "${LAD55_STDERR:-}" ]] && { LAUNCHES=$(( ${LAUNCHES:-0} + 1 )); io=(--stderr "$LAD55_STDERR.$LAUNCHES"); }
    # shellcheck disable=SC2086
    open -n -g "${io[@]}" "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO ${LAD55_ARGS:-} "$@"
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
# LAD-63: New Space shows a create form for a draft Space; Create names it.
create_space() {
    "$D" "$P" press new-space-button >/dev/null 2>&1; until_ 5 has create-space-form
    "$D" "$P" type create-space-name-field "$1" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press create-space-create-button >/dev/null 2>&1; until_ 5 bash -c "! '$D' $P exists create-space-form"
}
theme() { local i; i="$("$D" "$P" selected space-theme-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" nth space-theme-button "$i" read 2>/dev/null; }
pick_theme() { local i; i="$("$D" "$P" read-all space-theme-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1)"; "$D" "$P" nth space-theme-button "$i" press >/dev/null 2>&1; }
bar_open() { has command-bar; }
bar_shut() { until_ 5 bash -c "! '$D' $P exists command-bar"; }
# The field's AXValue only: "read" falls back to the AX label, which is the placeholder.
bar_field() { "$D" "$P" nth command-bar-field 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; }
# bar_type: types into a bar that has just opened; types again if the text didn't land (the field can still be settling).
bar_type() {
    local i
    for i in 1 2 3; do
        "$D" "$P" type command-bar-field "$1" >/dev/null 2>&1; sleep 0.6
        [[ "$(bar_field)" == "$1"* ]] && return 0
    done
}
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
# LAD-58: one ranked list. The tab comes before every search row (a completed page or an exact command may lead).
tpos="$(row_no '^tab\|Page A\|')"; spos="$(row_no '^search\|')"
expect "the-tab-comes-before-the-search-rows" "tab row $tpos, first search row $spos; rows: $(shown_rows)" test -n "$tpos" -a \( -z "$spos" -o "${tpos:-99}" -lt "${spos:-0}" \)
rows_before="$(rows)"
choose '^tab\|Page A\|'
expect "choosing-a-tab-shows-it" "$(show)" until_ 5 is "Page A" read_ tab-title
expect "without-a-new-tab" "rows $rows_before then $(rows)" is "$rows_before" rows
expect "and-closes-the-bar" "command-bar still there" bar_shut
for i in 1 2 3 4 5; do submit "$B/a.html?$i" >/dev/null 2>&1; done
open_new; bar_type "a.html"
ntabs="$(bar_rows | grep -c '^tab|')"
expect "at-most-two-tabs-when-typing" "tab rows: $ntabs; $(shown_rows)" test "${ntabs:-0}" -le 2 -a "${ntabs:-0}" -ge 1
close_bar

section "4. Commands"

open_new; bar_type "duplicate"
expect "finds-a-command-by-name" "rows: $(shown_rows)" until_ 3 has_row '^command\|Duplicate Tab\|'
expect "its-hint-says-command" "rows: $(shown_rows)" has_row '^command\|Duplicate Tab\|[Cc]ommand'
r1="$(rows)"; t1="$(read_ tab-title)"
choose '^command\|Duplicate Tab\|'
expect "choosing-it-runs-it" "rows $r1 then $(rows)" until_ 5 is "$((r1 + 1))" rows
expect "the-duplicate-is-the-same-page" "$(show) (was '$t1')" until_ 10 is "$t1" read_ tab-title
expect "duplicate-tab-is-in-the-tabs-menu" "Tabs: $("$D" "$P" menu-items Tabs 2>/dev/null | cut -f1 | paste -sd ';' -)" bash -c "'$D' $P menu-items Tabs | cut -f1 | grep -q -x 'Duplicate Tab'"
bar_shut
open_new; bar_type "x"
ncmd="$(bar_rows | grep -c '^command|')"
expect "no-commands-from-one-letter" "command rows: $ncmd; $(shown_rows)" test "${ncmd:-0}" -eq 0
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

create_space "Reading"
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
create_space "Apart"
space_act Apart "Edit Space"; editor_open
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
expect "and-leaves-the-tab" "rows $pm then $(rows); $(show)" bash -c "[[ \$('$D' $P count tab-row) == $pm ]] && '$D' $P read-all tab-row | grep -q -x 'Got moved'"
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
expect "at-the-end-of-aparts-list" "Apart rows: $(row_titles)" bash -c "[[ \$('$D' $P read-all tab-row | tail -1) == 'Got moved' ]]"
go_space Personal

section "6. The omnibox"

open_new; bar_type "$SITE/w/ki"
expect "omnibox-rows-follow" "rows: $(shown_rows)" until_ 5 bash -c "'$D' $P count command-bar-row | grep -q -v '^0$' && ! '$D' $P nth command-bar-row 1 attrs | awk -F '\t' '\$1 == \"AXValue\" { print \$2 }' | grep -q -x command"
kinds="$(bar_rows | cut -d'|' -f1 | sort -u | paste -sd ' ' -)"
expect "rows-say-their-kind" "kinds: $kinds" bash -c "[[ -n '$kinds' ]] && ! grep -q -v -E '^(tab|command|address|history|bookmark|search|site-search|choose-search-engine)$' <<<\"\$(tr ' ' '\n' <<<'$kinds')\""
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
    # A draft of what was typed before is kept for 45 s: clear it, so the bar starts empty.
    k t cmd; until_ 3 bar_open; k a cmd; k delete; k escape; bar_shut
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
    # LAD-58: with typed text the first row that isn't site search starts chosen; Return does it, ↓ moves on.
    k t cmd; t "page a"
    chosen="$(bar_rows | grep -E ', selected$' | head -1)"
    k down
    moved="$(bar_rows | grep -n -E ', selected$' | head -1 | cut -d: -f1)"
    k up
    back="$(bar_rows | grep -E ', selected$' | head -1)"
    expect "down-moves-the-choice-and-up-brings-it-back" "chosen '$chosen', after down row $moved, after up '$back'" test -n "$chosen" -a "$back" == "$chosen" -a "${moved:-1}" -gt 1
    k return
    expect "return-does-the-chosen-row" "chosen '$chosen'; $(show)" until_ 5 is "Page A" read_ tab-title
    expect "the-chosen-row-was-page-a" "chosen '$chosen'" bash -c "[[ \$0 == *'|Page A|'* ]]" "$chosen"
    # Upstream completes only text that isn't yet an address (a host with a port is one), so type part of the host.
    # Inline completion needs two typed visits to the site (AutocompleteRanker's has_strong_intent).
    open_new; "$D" "$P" submit command-bar-field "$L/a.html" >/dev/null 2>&1; wait_for 10 tab-title "Page A"
    open_new; "$D" "$P" submit command-bar-field "$L/w/kilo.html" >/dev/null 2>&1; wait_for 10 tab-title "Kilo page"
    k t cmd; t "localh"
    k tab
    expect "tab-takes-the-inline-completion" "field '$(bar_field)'" until_ 2 bash -c "v=\$('$D' $P nth command-bar-field 1 attrs | awk -F '\t' '\$1 == \"AXValue\" { print \$2; exit }'); [[ \$v == localhost?* ]]"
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
    # The shown tab (its title and host) is never offered; a same-titled tab on another host may be.
    h9="${u9#*://}"; h9="${h9%%/*}"; t9="$(read_ tab-title)"
    not_shown_offered() { ! shown_offered; }
    shown_offered() { bar_rows | grep -q -F -x -- "tab|$t9|Switch to tab, $h9" || bar_rows | grep -q -F -- "tab|$t9|Switch to tab, $h9, selected"; }
    expect "open-location-leaves-the-shown-tab-out" "shown '$t9' on $h9; rows: $(shown_rows)" not_shown_offered
    k escape; bar_shut
    "$D" "$P" press compact-mode-button >/dev/null 2>&1
    until_ 3 bash -c "! '$D' $P exists address-field"
    k t cmd
    expect "the-bar-opens-in-compact-mode" "no command-bar" until_ 3 bar_open
    expect "without-bringing-the-sidebar-out" "address-field reachable" bash -c "! '$D' $P exists address-field"
    "$D" "$P" submit command-bar-field "$B/b.html" >/dev/null 2>&1
    # The sidebar is hidden in compact mode, so the window's title says where the tab went.
    expect "and-works" "window title '$("$D" "$P" window-title 2>/dev/null)'" until_ 10 bash -c "'$D' $P window-title | grep -q 'Page B'"
    expect "the-sidebar-stays-hidden" "address-field reachable" bash -c "sleep 1; ! '$D' $P exists address-field"
    k s cmd
fi

expect "never-crashes" "pid $P gone" kill -0 "$P"
quit_

# ---------------------------------------------------------------------------------------------------------------------
# LAD-58: the bar made like the reference browsers'. A fresh profile, after the main app has quit, so the tabs' order of
# use is known. The contract is the builder's message of 2026-12-09 (rows: value = kind; AXHelp ends ", selected" on the
# chosen row; command-bar's AXValue is "nowhere-to-go" from a refused Return until the next key).
section "7. Polish (LAD-58)"

PROFILE7="$WORK/profile7"
LJ="$PROFILE7/CommandBarLearning.json"
chosen_no() { bar_rows | grep -n -E ', selected$' | head -1 | cut -d: -f1; }
chosen_row() { bar_rows | grep -E ', selected$' | head -1; }
first_other() { bar_rows | cut -d'|' -f1 | grep -n -v -x 'site-search' | head -1 | cut -d: -f1; }
row_kinds() { bar_rows | cut -d'|' -f1 | paste -sd ' ' -; }
go_hint() { "$D" "$P" labels command-bar-go-hint 2>/dev/null; }
# A SwiftUI group's accessibilityValue arrives as AXValueDescription; take either.
bar_value() { "$D" "$P" nth command-bar 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" || $1 == "AXValueDescription" { print $2; exit }'; }
# within <a> <b> <tolerance>
within() { awk -v a="$1" -v b="$2" -v t="$3" 'BEGIN { exit !(a != "" && b != "" && a - b <= t && b - a <= t) }'; }
# learned <pattern>: the learning file's count for the first command id matching (case ignored); empty if none.
learned() { python3 -I -c 'import json, re, sys
d = json.load(open(sys.argv[1]))
m = [v for k, v in d.items() if re.search(sys.argv[2], k, re.I)]
print(m[0] if m else "")' "$LJ" "$1" 2>/dev/null; }
learned_values() { python3 -I -c 'import json, sys; print(" ".join(str(v) for v in json.load(open(sys.argv[1])).values()))' "$LJ" 2>/dev/null; }
# The hint Return's destination needs for the chosen row's kind.
hint_for() {
    case "$1" in
    tab) echo "Return: Switch to Tab" ;;
    command) echo "Return: Run" ;;
    history | bookmark | address) echo "Return: Open" ;;
    *) echo "" ;;
    esac
}

launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE7" "$B/a.html" || fail "lad58-app-starts"
until_ 30 "$D" "$P" exists address-field
wait_for 15 tab-title "Page A"
"$D" "$P" resize 1200 800 >/dev/null 2>&1; sleep 1
open_new; "$D" "$P" submit command-bar-field "$B/b.html" >/dev/null 2>&1; wait_for 10 tab-title "Page B"; bar_shut
open_new; "$D" "$P" submit command-bar-field "$B/c.html" >/dev/null 2>&1; wait_for 10 tab-title "Page C"; bar_shut
# A page on another host (localhost), then closed: a frequent site that isn't open.
open_new; "$D" "$P" submit command-bar-field "$L/w/kilo.html" >/dev/null 2>&1; wait_for 10 tab-title "Kilo page"; bar_shut
"$D" "$P" nth tab-row "$(row_of "Kilo page")" act "Close Tab" >/dev/null 2>&1
until_ 5 bash -c "! '$D' $P read-all tab-row | grep -q -x 'Kilo page'"
wait_for 5 tab-title "Page C"
open_new; bar_type "page a"; choose '^tab\|Page A\|'; bar_shut
wait_for 5 tab-title "Page A"

# The empty list: recent tabs (most recently shown first, never the front tab), then frequent sites not open.
open_new
until_ 3 bash -c "'$D' $P count command-bar-row | grep -q -v '^0$'"
erows="$(shown_rows)"
etabs="$(bar_rows | awk -F '|' '$1 == "tab" { print $2 }' | paste -sd ';' -)"
# A fresh profile's own about:welcome tab may follow; the front tab (Page A) never shows.
expect "empty-lists-recent-tabs-most-recent-first" "tabs '$etabs' (want Page C;Page B first, no Page A); rows: $erows" \
    bash -c "[[ \$0 == 'Page C;Page B' || \$0 == 'Page C;Page B;'* ]] && [[ \";\$0;\" != *';Page A;'* ]]" "$etabs"
expect "tabs-then-frequent-sites" "kinds: $(row_kinds)" bash -c "[[ \$0 =~ ^(tab\ )*tab(\ history)*$ ]]" "$(row_kinds)"
nh="$(bar_rows | grep -c '^history|')"
expect "a-frequent-site-that-isnt-open" "rows: $erows" bash -c "grep -q -i -E '^history\|.*(kilo|localhost)' <<<\"\$0\"" "$(bar_rows)"
expect "at-most-three-frequent-sites" "history rows: $nh" test "${nh:-0}" -le 3
expect "no-open-site-among-them" "rows: $erows" bash -c "! grep -q -E '^history\|Page (A|B|C)\|' <<<\"\$0\"" "$(bar_rows)"
expect "nothing-is-chosen-when-empty" "rows: $erows" test -z "$(chosen_no)"
expect "no-go-hint-when-return-would-refuse" "hint '$(go_hint)'" bash -c "! '$D' $P exists command-bar-go-hint"

# Geometry: top at 22% of the content height, 652 wide (774 at 1700 or wider), field 56, rows 36 on a 40 pitch.
read -r wx wy ww wh <<<"$(frame_)"
read -r bx by bw bh <<<"$(frame command-bar)"
read -r fx fy fw fh <<<"$(frame command-bar-field)"
rel=$((by - wy))
t1=$(awk -v h="$wh" 'BEGIN { printf "%d", h * 0.22 + 0.5 }'); t2=$(awk -v h="$wh" 'BEGIN { printf "%d", 28 + (h - 28) * 0.22 + 0.5 }')
expect "the-bar-sits-at-22-percent" "top $rel below the window's top (window ${ww}x$wh; want $t1, or $t2 under a title bar)" bash -c "within() { awk -v a=\"\$1\" -v b=\"\$2\" -v t=\"\$3\" 'BEGIN { exit !(a - b <= t && b - a <= t) }'; }; within $rel $t1 2 || within $rel $t2 2"
# Centred on the page's area, not the window: the sidebar (256 pt, on the left by default) is not covered (2026-12-10).
expect "it-is-centred-on-the-page-area" "bar x $bx w $bw, window x $wx w $ww, sidebar 256" within "$((bx - wx - 256))" "$((wx + ww - bx - bw))" 2
expect "it-is-652-wide" "width $bw" within "$bw" 652 1
expect "the-field-is-56-tall" "field frame $fx $fy $fw $fh" within "$fh" 56 2
read -r _ r1y _ r1h <<<"$("$D" "$P" nth command-bar-row 1 frame 2>/dev/null)"
read -r _ r2y _ _ <<<"$("$D" "$P" nth command-bar-row 2 frame 2>/dev/null)"
# LAD-67: two-line rows, 44 pt tall, a little apart.
expect "rows-are-44-tall" "row 1 height $r1h" within "$r1h" 44 1
expect "on-a-46-pitch" "rows at $r1y and $r2y" within "$((r2y - r1y))" 46 2
# Wide windows, if the screen has room.
read -r _ _ sw _ <<<"$("$D" "$P" screens 2>/dev/null | head -1)"
if [[ "${sw:-0}" -ge 1720 ]]; then
    # The window starts part-way across the screen: move it to the left edge first, or it can't be made that wide.
    "$D" "$P" move 0 60 >/dev/null 2>&1
    "$D" "$P" resize 1710 800 >/dev/null 2>&1
    expect "774-wide-at-1700-or-more" "width $(frame command-bar | awk '{print $3}'), window $(frame_)" until_ 3 bash -c "[[ \$('$D' $P frame command-bar | awk '{print \$3}') -ge 773 && \$('$D' $P frame command-bar | awk '{print \$3}') -le 775 ]]"
    "$D" "$P" resize 1200 800 >/dev/null 2>&1
    "$D" "$P" move "$wx" "$wy" >/dev/null 2>&1; sleep 1
else
    echo "  (skipped 774-wide-at-1700-or-more: the screen is ${sw:-?} wide)"
fi

# Return with nothing chosen refuses: the bar stays, nothing loads, and says so.
nr="$(rows)"; mark
"$D" "$P" submit command-bar-field "" >/dev/null 2>&1
expect "return-on-an-empty-list-refuses" "bar value '$(bar_value)'" until_ 2 is "nowhere-to-go" bar_value
expect "and-stays-open" "command-bar gone" bar_open
expect "and-opens-nothing" "rows $nr then $(rows); requests: $(later_ | head -3 | paste -sd ' ' -)" bash -c "[[ \$('$D' $P count tab-row) == $nr ]] && ! grep -q -E '^/(a|b|c)\.html' <<<\"\$0\"" "$(later_)"

# Typed text: the first row that isn't site search is chosen, and the foot names where Return goes.
bar_type "histroy"
expect "a-typo-finds-show-all-history" "rows: $(shown_rows)" until_ 3 has_row '^command\|Show All History\|'
bar_type "bokmarks"
expect "a-typo-finds-show-all-bookmarks" "rows: $(shown_rows)" until_ 3 has_row '^command\|Show All Bookmarks\|'
bar_type "xist"
expect "but-the-first-letter-must-match" "rows: $(shown_rows)" bash -c "sleep 0.4; ! '$D' $P labels command-bar-row | grep -q -x 'Show All History'"
bar_type "show"
nc="$(bar_rows | grep -c '^command|')"
expect "at-most-four-commands" "command rows: $nc; $(shown_rows)" test "${nc:-0}" -ge 1 -a "${nc:-0}" -le 4
expect "commands-show-their-keys" "rows: $(shown_rows)" bash -c "grep -E '^command\|' <<<\"\$0\" | grep -q -E '[⌘⌥⇧⌃]'" "$(bar_rows)"
bar_type "Show All History"
expect "an-exact-command-leads" "rows: $(shown_rows)" until_ 3 bash -c "'$D' $P labels command-bar-row | head -1 | grep -q -x 'Show All History'"
expect "and-is-chosen" "chosen row $(chosen_no); rows: $(shown_rows)" is 1 chosen_no
expect "the-foot-says-run" "hint '$(go_hint)'" is "Return: Run" go_hint
bar_type "page b"
until_ 3 bash -c "'$D' $P count command-bar-row | grep -q -v '^0$'"
cr="$(chosen_row)"; ck="${cr%%|*}"
expect "typing-chooses-the-first-row" "chosen $(chosen_no), first $(first_other); rows: $(shown_rows)" bash -c "[[ -n \$0 && \$0 == \$1 ]]" "$(chosen_no)" "$(first_other)"
expect "the-foot-names-the-destination" "chosen '$cr', hint '$(go_hint)'" is "$(hint_for "$ck")" go_hint
bar_type "zebra quokka marmot"
until_ 3 bash -c "'$D' $P count command-bar-row | grep -q -v '^0$'"
# A fresh profile gets Google with suggestions, once (the user's choice, 2026-12-09): words search Google, and
# there is no "choose a search engine" row.
SJ="$(find "$WORK" -name Settings.json -newer "$WORK/port" 2>/dev/null | xargs grep -l '"Google"' 2>/dev/null | head -1)"
expect "a-fresh-profile-gets-google" "Settings.json: $(find "$WORK" -name Settings.json | head -3 | xargs cat 2>/dev/null | head -c 300)" test -n "$SJ"
expect "with-suggestions-on" "Settings.json: $(head -c 300 "$SJ" 2>/dev/null)" python3 -c "import json,sys; e=json.load(open(sys.argv[1]))['searchEngine']; sys.exit(0 if e.get('engine')=='Google' and e.get('suggestions') is True else 1)" "$SJ"
expect "and-the-default-is-set-only-once" "no SearchEngineDefaulted beside $SJ" test -e "$(dirname "$SJ")/SearchEngineDefaulted"
expect "no-choose-row-with-an-engine" "rows: $(shown_rows)" bash -c "! grep -q '^choose-search-engine|' <<<\"\$0\"" "$(bar_rows)"
expect "words-are-searched" "rows: $(shown_rows)" has_row '^search\|'
expect "the-search-row-is-chosen" "chosen '$(chosen_row)'" bash -c "[[ \$0 == search\|* ]]" "$(chosen_row)"
expect "the-foot-says-google" "hint '$(go_hint)'" bash -c "[[ \$0 == *Google* ]]" "$(go_hint)"
# Suggestions: Google's suggestions arrive as more search rows. The words are harmless test words.
bar_type "weather"
nsearch() { bar_rows | grep -c '^search|'; }
suggested() { [[ "$(nsearch)" -ge 2 ]]; }
# Every search row's label starts with the words typed (case aside).
suggestions_fit() { ! bar_rows | grep '^search|' | cut -d'|' -f2 | grep -v -i -q '^weather'; }
expect "google-suggests" "search rows $(nsearch); rows: $(shown_rows)" until_ 8 suggested
expect "suggestions-start-with-the-words" "rows: $(shown_rows)" suggestions_fit
bar_type "page"
until_ 3 bash -c "'$D' $P count command-bar-row | grep -q -v '^0$'"
expect "a-matching-tab-leads-the-search-rows" "rows: $(shown_rows)" bash -c "[[ \$0 == tab\|* ]]" "$(chosen_row)"
# Site search: 2+ letters, one word, the start of a known site or its short name.
for q in yout:YouTube yt:YouTube wiki:Wikipedia gh:GitHub; do
    bar_type "${q%%:*}"
    expect "site-search-for-${q%%:*}" "rows: $(shown_rows)" until_ 3 bash -c "'$D' $P nth command-bar-row 1 attrs | awk -F '\t' '\$1 == \"AXValue\" { print \$2 }' | grep -q -x site-search && '$D' $P labels command-bar-row | head -1 | grep -q '${q#*:}'"
done
bar_type "yout"
# Site search is never chosen first (row 2 or later, or nothing).
expect "site-search-is-never-chosen-first" "chosen $(chosen_no); rows: $(shown_rows)" bash -c "[[ -z \$0 || \$0 -ge 2 ]]" "$(chosen_no)"
for q in "y" "youtube cats"; do
    bar_type "$q"
    expect "no-site-search-for-'$q'" "rows: $(shown_rows)" bash -c "sleep 0.4; ! '$D' $P nth command-bar-row 1 attrs | awk -F '\t' '\$1 == \"AXValue\" { print \$2 }' | grep -q -x site-search"
done
close_bar

# Learning: +1 for the command picked, −1 for the other commands shown, within ±5, in the profile.
open_new; bar_type "duplicate"; choose '^command\|Duplicate Tab\|'; bar_shut
# The file sits beside Sessions.db, somewhere inside the profile.
for _ in $(seq 1 20); do f="$(find "$PROFILE7" -name CommandBarLearning.json 2>/dev/null | head -1)"; [[ -s "$f" ]] && { LJ="$f"; break; }; sleep 0.25; done
expect "learning-is-saved-in-the-profile" "no CommandBarLearning.json under $PROFILE7" test -s "$LJ"
expect "a-pick-counts-one" "file: $(cat "$LJ" 2>/dev/null)" is 1 learned duplicate
open_new; bar_type "show"
until_ 3 bash -c "'$D' $P labels command-bar-row 2>/dev/null | grep -q ."; sleep 0.4
show_state="bar open $(bar_open && echo yes || echo no), field '$(bar_field)', rows: $(shown_rows)"
shown_cmds="$(bar_rows | grep -c '^command|')"
first_cmd="$(bar_rows | grep '^command|' | head -1 | cut -d'|' -f2)"
before="$(learned_values)"
choose "^command\\|$first_cmd\\|"; sleep 1
bar_open && close_bar
minus="$(learned_values | tr ' ' '\n' | grep -c -x -- '-1')"
expect "the-others-shown-lose-one" "picked '$first_cmd' of $shown_cmds ($show_state); values before '$before', after '$(learned_values)'" test "$minus" -eq "$((shown_cmds - 1))"
for _ in 1 2 3 4 5 6; do open_new; bar_type "duplicate"; choose '^command\|Duplicate Tab\|'; bar_shut; sleep 0.3; done
expect "capped-at-five" "file: $(cat "$LJ" 2>/dev/null)" is 5 learned duplicate
expect "every-count-within-five" "values: $(learned_values)" bash -c "for v in \$0; do [[ \$v -ge -5 && \$v -le 5 ]] || exit 1; done" "$(learned_values)"
expect "the-file-holds-no-pages" "file: $(cat "$LJ" 2>/dev/null)" bash -c "! grep -q -E 'http|127\.0\.0\.1|localhost|Page ' '$LJ'"

if [[ "${FOCUS_OK:-}" == 1 ]]; then
    section "7b. Polish keys (LAD-58, focused)"
    X="$WORK/inputposter"
    [[ -x "$X" ]] || xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    k() { "$X" key "$P" "$@"; sleep 0.3; }
    t() { "$X" type "$P" "$1"; sleep 0.8; }
    "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && break; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done

    # Keys typed before the field has the keyboard go in as typed.
    "$X" key "$P" t cmd; "$X" type "$P" "abc"; sleep 0.8
    expect "keys-typed-at-once-are-kept" "field '$(bar_field)'" is "abc" bar_field
    k escape; bar_shut
    # ↓ on the empty list chooses row 0; Return there goes; Return with nothing chosen refuses until the next key.
    k t cmd; until_ 3 bar_open
    k a cmd; k delete   # the "abc" draft
    k return
    expect "return-refuses-on-the-empty-list" "value '$(bar_value)'" until_ 2 is "nowhere-to-go" bar_value
    sleep 1.5
    expect "the-refusal-lasts-until-a-key" "value '$(bar_value)'" is "nowhere-to-go" bar_value
    k down
    expect "a-key-clears-it" "value '$(bar_value)'" until_ 2 is "" bar_value
    expect "down-chooses-the-first-row" "chosen $(chosen_no); rows: $(shown_rows)" is 1 chosen_no
    expect "and-the-foot-shows" "hint '$(go_hint)'" is "Return: Switch to Tab" go_hint
    want="$(chosen_row | cut -d'|' -f2)"
    k return
    expect "return-switches-to-it" "chosen '$want'; $(show)" until_ 5 bash -c "[[ -n '$want' && \$('$D' $P read tab-title) == '$want' ]]"
    bar_shut

    # Actions: Tab on the empty field; typing filters; ⌫ on empty leaves; Esc leaves, then closes.
    k t cmd; until_ 3 bar_open
    k tab
    expect "tab-on-empty-opens-actions" "no command-bar-actions-pill" until_ 2 has command-bar-actions-pill
    expect "actions-are-only-commands" "kinds: $(row_kinds)" bash -c "[[ -n \$0 ]] && ! tr ' ' '\n' <<<\"\$0\" | grep -q -v -x command" "$(row_kinds)"
    na="$("$D" "$P" count command-bar-row 2>/dev/null)"
    expect "actions-list-every-command" "rows $na" test "${na:-0}" -gt 8
    t "dupl"
    expect "typing-filters-actions" "rows: $(shown_rows)" until_ 2 bash -c "'$D' $P labels command-bar-row | head -1 | grep -q -x 'Duplicate Tab'"
    expect "still-in-actions" "no pill" has command-bar-actions-pill
    k delete; k delete; k delete; k delete
    k delete
    expect "backspace-on-empty-leaves-actions" "pill still there" until_ 2 bash -c "! '$D' $P exists command-bar-actions-pill"
    expect "and-the-bar-stays" "command-bar gone" bar_open
    k tab
    until_ 2 has command-bar-actions-pill
    k escape
    expect "escape-leaves-actions-first" "pill $(has command-bar-actions-pill && echo there || echo gone), bar $(bar_open && echo open || echo closed)" bash -c "! '$D' $P exists command-bar-actions-pill && '$D' $P exists command-bar"
    k escape
    expect "then-escape-closes" "command-bar still there" bar_shut
    # Learning: picks in Actions don't count against the others.
    before="$(learned_values)"
    k t cmd; k tab; t "dupl"; k return; sleep 1
    after="$(learned_values)"
    expect "actions-picks-dont-penalise" "before '$before', after '$after'" test "$(tr ' ' '\n' <<<"$after" | grep -c -- '-')" -eq "$(tr ' ' '\n' <<<"$before" | grep -c -- '-')"
    bar_open && { k escape; bar_shut; }

    # The site chip: Tab on a site-search row; the placeholder names it; Return on it empty refuses; ⌫ leaves.
    k t cmd; t "yout"
    k tab
    expect "tab-on-site-search-makes-a-chip" "no command-bar-site-chip" until_ 2 has command-bar-site-chip
    expect "the-field-empties" "field '$(bar_field)'" is "" bar_field
    expect "the-chip-names-youtube" "chip '$("$D" "$P" labels command-bar-site-chip 2>/dev/null)'" bash -c "'$D' $P labels command-bar-site-chip | grep -q YouTube"
    k return
    expect "return-on-an-empty-chip-refuses" "value '$(bar_value)'" until_ 2 is "nowhere-to-go" bar_value
    t "cats"
    expect "the-foot-says-search-youtube" "hint '$(go_hint)'" is "Return: Search YouTube" go_hint
    k delete; k delete; k delete; k delete
    k delete
    expect "backspace-on-empty-leaves-the-chip" "chip still there" until_ 2 bash -c "! '$D' $P exists command-bar-site-chip"
    k escape; bar_shut
    # Esc after moving through the rows: first back to the first choice, then close.
    k t cmd; t "page"
    c0="$(chosen_no)"
    k down
    k escape
    expect "escape-undoes-a-move-first" "chosen $(chosen_no) (was $c0), bar $(bar_open && echo open || echo closed)" bash -c "[[ \$0 == \$1 ]] && '$D' $P exists command-bar" "$(chosen_no)" "$c0"
    k escape
    expect "then-closes" "command-bar still there" bar_shut

    # A draft: typed text closed with Esc comes back on the next ⌘T, selected, with its rows.
    k t cmd; t "page b"
    k escape; bar_shut
    k t cmd
    expect "the-draft-comes-back" "field '$(bar_field)'" until_ 2 is "page b" bar_field
    expect "with-its-rows" "rows: $(shown_rows)" bash -c "'$D' $P labels command-bar-row | grep -q -x 'Page B'"
    t "x"
    expect "selected-so-typing-replaces-it" "field '$(bar_field)'" is "x" bar_field
    k escape; bar_shut

    # ⇧⌫ on a chosen history row forgets that page.
    k t cmd; t "kilo"
    hn="$(row_no '^history\|')"; cn="$(chosen_no)"
    if [[ -n "$hn" && -n "$cn" ]]; then
        for ((i = cn; i < hn; i++)); do k down; done
        expect "the-history-row-is-chosen" "chosen $(chosen_no), history row $hn; rows: $(shown_rows)" is "$hn" chosen_no
        k delete shift
        gone_ok=1; for _ in $(seq 1 10); do bar_rows | grep -q -i -E '^history\|.*kilo' || { gone_ok=0; break; }; sleep 0.2; done
        expect "shift-delete-removes-it" "rows: $(shown_rows)" test "$gone_ok" -eq 0
        k escape; k escape; bar_shut
        k t cmd; t "kilo"
        expect "and-it-stays-forgotten" "rows: $(shown_rows)" bash -c "sleep 0.5; ! grep -q -i -E '^history\|.*kilo' <<<\"\$0\"" "$(bar_rows)"
    else
        fail "a-closed-page-is-offered-from-history" "rows: $(shown_rows)"
    fi
    k escape; bar_shut

    # ⌥↩ opens the page in split view beside the front tab.
    k t cmd; t "$B/b.html"; k return opt
    expect "option-return-opens-split-view" "split panes: $("$D" "$P" count split-pane 2>/dev/null)" until_ 10 is 2 "$D" "$P" count split-pane
fi

finish "$P"

# A private window never lists history, empty or typed.
launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE7" --new-window --private "$B/b.html" || fail "private-app-starts"
until_ 30 "$D" "$P" exists address-field
expect "the-private-window-is-in-front" "titles: $("$D" "$P" window-titles 2>/dev/null | paste -sd ';' -)" until_ 15 bash -c "'$D' $P window-title | grep -q '(Private)'"
open_new
sleep 1
expect "private-empty-list-has-no-history" "rows: $(shown_rows)" bash -c "! grep -q '^history|' <<<\"\$0\"" "$(bar_rows)"
for q in kilo page localhost; do
    bar_type "$q"
    expect "private-'$q'-finds-no-history" "rows: $(shown_rows)" bash -c "! grep -q '^history|' <<<\"\$0\"" "$(bar_rows)"
done
close_bar
expect "private-never-crashes" "pid $P gone" kill -0 "$P"
finish "$P"

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
