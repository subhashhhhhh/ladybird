#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-33 (find in page): ⌘F opens a bar with the keyboard in it; typing finds as you
# type and says "N of M"; Return, ⇧Return, ⌘G and ⇧⌘G step through the matches and wrap; Aa matches case; no match says
# so; a match far down scrolls into view; Escape or Done closes the bar and gives the keyboard back to the page; ⌘F with
# a selection searches for it; each tab keeps its own bar. The builder must not edit this file. If a check is wrong,
# message the tester.
#
# Section 1 reads the menu bar in the background. Section 2 types, so it takes over the mouse and keyboard and runs
# only with FOCUS_OK=1, given the user's OK.
#
# Not tested: the highlight's look (it's drawn by the engine).
#
# Usage: Tests/SwiftUIFrontend/lad33_find.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad33-tests.XXXXXX")"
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

echo "LAD-33 acceptance suite"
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

# ---------------------------------------------------------------------------------------------------------------------
menus() { "$D" "$P" menu-items '*' 2>/dev/null >"$WORK/menus.txt"; }
item() { awk -F '\t' -v m="$1" -v t="$2" '$1 == m && $2 == t { print $3 "\t" $4; exit }' "$WORK/menus.txt"; }
shortcut_is() { [[ "$(item "$1" "$2" | cut -f1)" == "$3" ]]; }

section "1. The menu items (accessibility)"

relaunch "$B/find.html" || fail "app-starts"
wait_for 15 tab-title "Find" || fail "first-page-loads" "$(show)"
menus
expect "edit-has-find" "Edit > Find…: '$(item Edit "Find…")'" shortcut_is Edit "Find…" "⌘F"
expect "edit-has-find-next" "Edit > Find Next: '$(item Edit "Find Next")'" shortcut_is Edit "Find Next" "⌘G"
expect "edit-has-find-previous" "Edit > Find Previous: '$(item Edit "Find Previous")'" shortcut_is Edit "Find Previous" "⇧⌘G"
expect "no-find-bar-at-first" "find-bar is there" bash -c "! '$D' $P exists find-bar"

section "2. Finding (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
    quit_
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    front() { "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done; return 1; }
    front || fail "app-comes-to-the-front"
    k() { "$X" key "$P" "$@"; sleep 0.4; }
    t() { "$X" type "$P" "$1"; sleep 0.8; }
    result() { read_ find-result; }
    result_is() { [[ "$(result)" == "$1" ]]; }
    in_find() { [[ "$("$D" "$P" focused find-field 2>/dev/null)" == yes ]]; }
    bar() { has find-bar; }
    no_bar() { ! has find-bar; }
    enabled_() { [[ "$("$D" "$P" enabled "$1" 2>/dev/null)" == yes ]]; }
    scrolled() { events_of scroll w | tail -1; }
    read -r px py _ _ <<<"$(frame page-view)"
    "$X" click "$P" $((px + 120)) $((py + 35)); sleep 0.3 # into #i
    t "q"

    k f cmd
    expect "command-f-opens-the-bar" "no find-bar" until_ 2 bar
    expect "the-keyboard-goes-to-the-bar" "focused: $("$D" "$P" focused find-field)" until_ 2 in_find
    expect "no-result-before-a-query" "result '$(result)'" result_is ""
    expect "next-is-off-without-a-query" "enabled: $("$D" "$P" enabled find-next-button)" bash -c "! [[ \$('$D' $P enabled find-next-button) == yes ]]"
    t "apple"
    expect "typing-finds-as-you-type" "result '$(result)'" until_ 3 result_is "1 of 3"
    expect "typing-in-the-bar-does-not-reach-the-page" "page field '$(value_of i)'" is "q" value_of i
    k return
    expect "return-goes-to-the-next-match" "result '$(result)'" until_ 2 result_is "2 of 3"
    k return; k return
    expect "it-wraps-to-the-first" "result '$(result)'" until_ 2 result_is "1 of 3"
    k return shift
    expect "shift-return-goes-back-and-wraps" "result '$(result)'" until_ 2 result_is "3 of 3"
    k g cmd
    expect "command-g-goes-to-the-next" "result '$(result)'" until_ 2 result_is "1 of 3"
    k g cmd,shift
    expect "shift-command-g-goes-to-the-previous" "result '$(result)'" until_ 2 result_is "3 of 3"
    "$D" "$P" press find-next-button >/dev/null 2>&1; sleep 0.4
    expect "the-next-button-works" "result '$(result)'" until_ 2 result_is "1 of 3"
    "$D" "$P" press find-case-button >/dev/null 2>&1; sleep 0.5
    expect "match-case-counts-only-exact-case" "result '$(result)'" until_ 2 bash -c "[[ \$('$D' $P read find-result) == *' of 2' ]]"
    "$D" "$P" press find-case-button >/dev/null 2>&1; sleep 0.5
    expect "turning-match-case-off-counts-all-again" "result '$(result)'" until_ 2 bash -c "[[ \$('$D' $P read find-result) == *' of 3' ]]"
    k a cmd; t "zzz"
    expect "no-match-says-so" "result '$(result)'" until_ 2 result_is "No matches"
    expect "next-is-off-with-no-matches" "enabled: $("$D" "$P" enabled find-next-button)" bash -c "! [[ \$('$D' $P enabled find-next-button) == yes ]]"
    k a cmd; k delete
    expect "an-empty-query-clears-the-result" "result '$(result)'" until_ 2 result_is ""
    t "kiwi"
    expect "a-far-match-is-found" "result '$(result)'" until_ 2 result_is "1 of 1"
    expect "a-far-match-scrolls-into-view" "last scrollY '$(scrolled)'" until_ 3 bash -c "[[ \$(grep -c '^/event?kind=scroll&id=w&v=[0-9][0-9][0-9][0-9]' '$WORK/requests.log') -gt 0 ]]"
    k escape
    expect "escape-closes-the-bar" "find-bar still there" until_ 2 no_bar
    t "z"
    expect "the-keyboard-goes-back-to-the-page" "page field '$(value_of i)'" until_ 2 is "qz" value_of i

    k g cmd
    expect "command-g-with-the-bar-closed-opens-it" "no find-bar" until_ 2 bar
    "$D" "$P" press find-close-button >/dev/null 2>&1
    expect "done-closes-the-bar" "find-bar still there" until_ 2 no_bar

    "$D" "$P" menu Edit "Find…" >/dev/null 2>&1
    expect "find-from-the-menu-opens-the-bar" "no find-bar" until_ 2 bar
    k a cmd; t "cherry"
    "$X" click "$P" $((px + 400)) $((py + 300)); sleep 0.3 # the page takes the keyboard
    k f cmd
    expect "command-f-again-puts-the-keyboard-in-the-bar" "focused: $("$D" "$P" focused find-field)" until_ 2 in_find
    expect "with-its-text-selected" "selection '$("$D" "$P" selection find-field)'" is "cherry" "$D" "$P" selection find-field
    k escape

    # A selection is what ⌘F searches for.
    load_ "$B/find.html?sel" "Find"
    sleep 0.5
    k f cmd
    expect "command-f-searches-for-the-selection" "field '$(read_ find-field)', result '$(result)'" until_ 3 bash -c "[[ \$('$D' $P read find-field) == banana && \$('$D' $P read find-result) == '1 of 1' ]]"

    # Each tab keeps its own.
    k a cmd; t "apple"
    k t cmd; sleep 0.5; t "$B/find.html"; k return
    wait_for 10 tab-title "Find"
    expect "a-new-tab-has-no-bar" "find-bar is there" until_ 2 no_bar
    k f cmd; t "cherry"
    until_ 3 result_is "1 of 1"
    k 1 cmd; sleep 0.8
    expect "the-first-tab-keeps-its-query" "field '$(read_ find-field)', result '$(result)'" bash -c "[[ \$('$D' $P read find-field) == apple && \$('$D' $P read find-result) == *' of 3' ]]"
    k 2 cmd; sleep 0.8
    expect "the-second-tab-keeps-its-own" "field '$(read_ find-field)', result '$(result)'" bash -c "[[ \$('$D' $P read find-field) == cherry && \$('$D' $P read find-result) == '1 of 1' ]]"
    expect "finding-never-crashes" "pid $P gone" kill -0 "$P"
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
