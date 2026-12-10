#!/usr/bin/env bash
#
# TESTER-OWNED memory budget suite: how much memory the browser takes, so that a change (ours or upstream's) that makes
# it much heavier fails the day it lands. The builder must not edit this file; if a budget is wrong, message the tester.
#
# Memory is phys_footprint (Activity Monitor's Memory column), summed over the app and every process under it: the Hub,
# the GPU, network and image processes, and each page's render process.
#
# The budgets use local pages served by the suite (lad10_server.py's /heavy.html), which are the same every run. Real
# sites change from week to week, so they are measured against the user's 1 GB limit for 5 tabs only, and skipped when
# offline. Budgets were set from the measured numbers at 6750ac1db2 with about 30% headroom; raise one only with a reason.
#
# The app is launched in the background (open -g) with a temporary profile and never activated.
#
# Usage: Tests/SwiftUIFrontend/lad_memory.sh [build-dir]

# Budgets, in MB. Measured at 6750ac1db2 (two runs): empty 150, five heavy pages 425-433, leak 8-14, five real sites 678.
BUDGET_EMPTY=190         # One window, one empty new tab.
BUDGET_FIVE_LOCAL=560      # Five tabs of /heavy.html.
BUDGET_FIVE_REAL=1024    # Five real sites (the user's limit).
BUDGET_LEAK=40            # Growth after opening and closing a heavy tab 10 times, over the same window before.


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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad-memory-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
# Only the test build's reports (by its bundle identifier; a report hides the path under the home folder): the user's
# own Spinne (/Applications) may crash while a suite runs.
crash_reports() { local f; for f in ~/Library/Logs/DiagnosticReports/Spinne-*; do [[ -f "$f" ]] && grep -q -m1 -F '"CFBundleIdentifier":"org.spinne.Spinne.Development"' "$f" 2>/dev/null && basename "$f"; done | sort; }
CRASH_REPORTS_BEFORE="$(crash_reports)"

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
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "Memory budget suite"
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

# footprint_mb <pid>: the pid's and its descendants' phys_footprint, in MB; with VERBOSE=1 also each process.
descendants() { local p; for p in $(pgrep -P "$1"); do echo "$p"; descendants "$p"; done; }
footprint_mb() {
    local total=0 p kb
    for p in "$1" $(descendants "$1"); do
        kb="$(footprint -p "$p" 2>/dev/null | awk '/phys_footprint:/ { v = $2; u = $3; if (u == "MB") v *= 1024; else if (u == "GB") v *= 1048576; else if (u == "B") v /= 1024; print int(v); exit }')"
        [[ -z "$kb" ]] && kb="$(ps -o rss= -p "$p" 2>/dev/null | tr -d ' ')"
        [[ -z "$kb" ]] && continue
        [[ "${VERBOSE:-}" == 1 ]] && printf '         %-20s %5d MB\n' "$(basename "$(ps -o comm= -p "$p")")" $((kb / 1024)) >&2
        total=$((total + kb))
    done
    echo $((total / 1024))
}
# settle: waits for memory to stop moving (two readings 3 s apart within 3 MB, at most 30 s); prints the last.
settle() {
    local a b i
    a="$(footprint_mb "$P")"
    for i in $(seq 1 10); do
        sleep 3
        b="$(footprint_mb "$P")"
        (( b - a <= 3 && a - b <= 3 )) && break
        a="$b"
    done
    echo "$b"
}
rows() { "$D" "$P" count tab-row 2>/dev/null; }
until_() { local i n=$(($1 * 5)); shift; for ((i = 0; i < n; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
within() { # name measured budget detail
    if [[ "$3" -le 0 ]]; then echo "  MEASURED $1: $2 MB (no budget set yet)"; return; fi
    expect "$1" "$2 MB, budget $3 MB. ${4:-}" test "$2" -le "$3"
    echo "       $2 MB of a $3 MB budget"
}

# ---------------------------------------------------------------------------------------------------------------------
section "1. An empty window"

launch -ApplePersistenceIgnoreState YES --temporary-profile && until_ 30 "$D" "$P" exists address-field
sleep 5
empty="$(VERBOSE=1 settle)"
within "empty-window-within-budget" "$empty" "$BUDGET_EMPTY"
finish "$P"

# ---------------------------------------------------------------------------------------------------------------------
section "2. Five heavy local pages"

launch -ApplePersistenceIgnoreState YES --temporary-profile "$B/heavy.html?1" "$B/heavy.html?2" "$B/heavy.html?3" "$B/heavy.html?4" "$B/heavy.html?5"
until_ 60 bash -c "[[ \$('$D' $P read-all tab-row | grep -c '^Heavy ') -ge 5 ]]"
expect "five-heavy-pages-load" "rows: $("$D" "$P" read-all tab-row | paste -sd '|' -)" bash -c "[[ \$('$D' $P read-all tab-row | grep -c '^Heavy ') -ge 5 ]]"
# Each page is shown once, as a person looks at their tabs; a page that was never shown may not have painted.
for n in 1 2 3 4 5; do
    r="$("$D" "$P" read-all tab-row | grep -n -x "Heavy $n" | head -1 | cut -d: -f1)"
    [[ -n "$r" ]] && "$D" "$P" nth tab-row "$r" press >/dev/null 2>&1
    sleep 1.5
done
five="$(VERBOSE=1 settle)"
within "five-heavy-pages-within-budget" "$five" "$BUDGET_FIVE_LOCAL"

# ---------------------------------------------------------------------------------------------------------------------
section "3. Opening and closing a heavy tab gives the memory back"

# First a round that isn't counted, so caches that fill once are full before the window before.
open_and_close() {
    local i r
    for i in $(seq 1 "$1"); do
        "$D" "$P" press new-tab-button >/dev/null 2>&1
        sleep 0.3
        submit "$B/heavy.html?leak$i" >/dev/null 2>&1
        until_ 15 bash -c "'$D' $P read-all tab-row | grep -q -x 'Heavy leak$i'"
        sleep 1
        r="$("$D" "$P" read-all tab-row | grep -n -x "Heavy leak$i" | head -1 | cut -d: -f1)"
        "$D" "$P" nth tab-row "$r" act "Close Tab" >/dev/null 2>&1
        until_ 10 bash -c "! '$D' $P read-all tab-row | grep -q -x 'Heavy leak$i'"
    done
}
open_and_close 2
sleep 5
before_leak="$(settle)"
open_and_close 10
sleep 5
after_leak="$(VERBOSE=1 settle)"
echo "       before: $before_leak MB, after 10 heavy tabs opened and closed: $after_leak MB"
renders="$(for p in $(descendants "$P"); do ps -o comm= -p "$p"; done | grep -c render)"
# A tab has a render process (a site with frames from other sites has more); a few spares are fine, ten dead tabs' not.
expect "closed-tabs-leave-no-render-processes" "$renders render processes with $(rows) tabs open" test "$renders" -le $(( $(rows) * 2 + 2 ))
within "closed-tabs-give-memory-back" "$((after_leak - before_leak))" "$BUDGET_LEAK" "before $before_leak MB, after $after_leak MB"
finish "$P"

# ---------------------------------------------------------------------------------------------------------------------
section "4. Five real sites (the user's 1 GB limit)"

if ! curl -s -o /dev/null -m 5 https://example.com; then
    echo "  NOT RUN: no internet"
else
    launch -ApplePersistenceIgnoreState YES --temporary-profile https://example.com https://en.wikipedia.org/wiki/Web_browser \
        https://github.com/LadybirdBrowser/ladybird https://news.ycombinator.com https://www.apple.com
    until_ 30 "$D" "$P" exists address-field
    sleep 10
    for r in $(seq 1 "$(rows)"); do "$D" "$P" nth tab-row "$r" press >/dev/null 2>&1; sleep 3; done
    real="$(VERBOSE=1 settle)"
    echo "       rows: $("$D" "$P" read-all tab-row | paste -sd '|' -)"
    within "five-real-sites-within-budget" "$real" "$BUDGET_FIVE_REAL"
    finish "$P"
fi

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
