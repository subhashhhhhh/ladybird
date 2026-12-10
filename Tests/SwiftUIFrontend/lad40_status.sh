#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-40 (the crash screen and the bars over the page): a default launch shows no
# bar and no crash screen; --disable-sandbox and --devtools show their bars, which take room from the page and give it
# back when closed; a page whose renderer dies shows the crash screen with the page's address, and Reload brings it
# back; the app survives. The builder must not edit this file. If a check is wrong, message the tester.
#
# It works through accessibility in the background. To crash a page it kills only ladybird-render processes under the
# app copy this suite started.
#
# Not tested: the out-of-memory wording (no way to make a renderer hit its limit on purpose), the CPU-painting bar
# (nothing forces CPU painting), DevTools' client.
#
# Usage: Tests/SwiftUIFrontend/lad40_status.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad40-tests.XXXXXX")"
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

echo "LAD-40 acceptance suite"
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
# descendants <pid>: every process under it.
descendants() {
    local all; all="$(ps -A -o pid=,ppid=)"
    local queue="$1" out="" p c
    while [[ -n "$queue" ]]; do
        set -- $queue; p="$1"; shift; queue="$*"
        for c in $(awk -v p="$p" '$2 == p { print $1 }' <<<"$all"); do out+=" $c"; queue+=" $c"; done
    done
    echo $out
}
renderers() { for c in $(descendants "$P"); do ps -p "$c" -o comm= 2>/dev/null | grep -q 'ladybird-render\|WebContent' && echo "$c"; done; }
page_y() { set -- $(frame page-view); echo "${2:-}"; }
bars_none() { for b in cpu-painting-bar sandbox-off-bar devtools-bar crash-screen; do has "$b" && return 1; done; return 0; }

section "1. A default launch"

relaunch "$B/a.html" || fail "app-starts"
wait_for 15 tab-title "Page A" || fail "first-page-loads" "$(show)"
expect "no-bars-and-no-crash-screen" "$(for b in cpu-painting-bar sandbox-off-bar devtools-bar crash-screen; do has $b && printf '%s ' $b; done)" bars_none
y_plain="$(page_y)"
quit_

section "2. The sandbox and DevTools bars"

launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" --disable-sandbox "$B/a.html" || fail "app-starts-without-sandbox"
until_ 30 has address-field; wait_for 15 tab-title "Page A"
expect "no-sandbox-shows-its-bar" "no sandbox-off-bar" until_ 5 has sandbox-off-bar
expect "the-sandbox-bar-says-why" "message '$(read_ sandbox-off-bar-message)'" bash -c "[[ \$0 == *'sandbox is off'* ]]" "$(read_ sandbox-off-bar-message)"
expect "the-bar-takes-room-from-the-page" "page y $(page_y), was $y_plain" bash -c "[[ $(page_y) -gt ${y_plain:-0} ]]"
quit_
launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" --devtools=6987 "$B/a.html" || fail "app-starts-with-devtools"
until_ 30 has address-field; wait_for 15 tab-title "Page A"
expect "devtools-shows-its-bar" "no devtools-bar" until_ 5 has devtools-bar
expect "the-devtools-bar-names-the-port" "message '$(read_ devtools-bar-message)'" bash -c "[[ \$0 == *6987* ]]" "$(read_ devtools-bar-message)"
expect "it-offers-the-client" "no devtools-open-client" has devtools-open-client
y_bar="$(page_y)"
"$D" "$P" press devtools-disable >/dev/null 2>&1
expect "disabling-removes-the-bar" "devtools-bar still there" until_ 3 bash -c "! '$D' $P exists devtools-bar"
expect "the-page-gets-its-room-back" "page y $(page_y), with the bar $y_bar, plain $y_plain" until_ 3 bash -c "[[ \$(set -- \$('$D' $P frame page-view); echo \$2) == $y_plain ]]"
quit_

section "3. A crashed page"

relaunch "$B/a.html" "$L/b.html" || fail "app-restarts"
until_ 15 bash -c "'$D' $P read-all tab-row | grep -q 'Page B'"
"$D" "$P" nth tab-row "$(row_of 'Page A')" press >/dev/null 2>&1; wait_for 10 tab-title "Page A"
r="$(renderers | paste -sd ' ' -)"
expect "the-page-has-renderers-to-kill" "descendants of $P: $(for c in $(descendants "$P"); do ps -p $c -o comm= ; done | xargs -n1 basename 2>/dev/null | paste -sd ' ' -)" test -n "$r"
[[ -n "$r" ]] && kill -9 $r
expect "a-dead-renderer-shows-the-crash-screen" "no crash-screen; $(show)" until_ 10 has crash-screen
expect "the-crash-screen-says-crashed" "title '$(read_ crash-title)'" is "This tab crashed" read_ crash-title
expect "it-shows-the-pages-address" "url '$(read_ crash-url)'" bash -c "[[ \$0 == *a.html* ]]" "$(read_ crash-url)"
expect "it-explains" "message '$(read_ crash-message)'" test -n "$(read_ crash-message)"
expect "the-app-survives-a-crash" "pid $P gone" kill -0 "$P"
"$D" "$P" press crash-reload-button >/dev/null 2>&1
expect "reload-brings-the-page-back" "$(show)" wait_for 15 tab-title "Page A"
expect "the-crash-screen-goes" "crash-screen still there" until_ 5 bash -c "! '$D' $P exists crash-screen"
n0="$(requests /a.html)"
submit "$B/a.html" >/dev/null 2>&1
expect "the-reloaded-tab-loads-pages" "requests $n0 then $(requests /a.html)" until_ 10 bash -c "[[ \$(grep -c -x /a.html '$WORK/requests.log') -gt $n0 ]]"
"$D" "$P" nth tab-row "$(row_of 'Page B')" press >/dev/null 2>&1; sleep 1
# The other tab (another origin, so maybe another renderer) may have crashed too; if so, Reload brings it back.
has crash-screen && "$D" "$P" press crash-reload-button >/dev/null 2>&1
expect "the-other-tab-shows-its-page" "$(show)" wait_for 15 tab-title "Page B"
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
