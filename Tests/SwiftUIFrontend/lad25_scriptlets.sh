#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-25 (scriptlets: uBlock Origin's ##+js(...) rules). Spinne runs uBO 1.77.4's
# scriptlets, pinned by commit and by each file's SHA-256 (Libraries/LibWebView/ContentBlockerScriptlets.cpp). This
# suite checks:
#   1. With the pinned sources seeded and updates off: a +js(set-constant) rule changes what the page reads back; a
#      trusted-* rule from the user's filters does nothing; a site with blocking off runs no scriptlet; no connection
#      to raw.githubusercontent.com.
#   2. With one seeded byte changed: scriptlets stay off, and the log says the kept file doesn't match its pin.
#   3. With nothing seeded and updates on: the 35 files are fetched, match their pins, and scriptlets work.
# uBO's code is GPL-3.0: the suite fetches it at test time into its scratch folder, and none of it goes into Tests/.
# The builder must not edit this file. If a check is wrong, message the tester.
#
# Background, through accessibility. Needs the network for raw.githubusercontent.com (sections 1–3 say NOT RUN
# without it).
#
# Usage: Tests/SwiftUIFrontend/lad25_scriptlets.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad25-tests.XXXXXX")"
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

echo "LAD-25 acceptance suite"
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

# The app's stderr (and so the Hub's, which inherits it) goes to $WORK/app-<n>.log; LOG is the current launch's.
LAUNCHES=0
launch() {
    P=""
    local before
    LAUNCHES=$((LAUNCHES + 1)); LOG="$WORK/app-$LAUNCHES.log"; : >"$LOG"
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g --stderr "$LOG" "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -z "$P" ]] && return 1
    STARTED_PIDS+=" $P"
    return 0
}
CPP="$SOURCE_DIR/Libraries/LibWebView/ContentBlockerScriptlets.cpp"
COMMIT="$(sed -n 's/.*pinned_commit = "\([0-9a-f]\{40\}\)"sv;.*/\1/p' "$CPP")"
sed -n 's/.*PinnedSource { "\([^"]*\)"sv, "\([0-9a-f]\{64\}\)"sv }.*/\1 \2/p' "$CPP" >"$WORK/pins.txt"
SEEDS="$WORK/ubo"
sources_dir() { echo "$1/data/ContentBlocking/Lists/ScriptletSources/$COMMIT"; }
settings() { # settings <profile> <updates true|false>
    mkdir -p "$1/config"
    cat >"$1/config/Settings.json" <<JSON
{
  "backgroundNetworking": { "enabled": true, "features": { "contentBlockerSubscriptionUpdates": $2 } },
  "contentBlockers": {
    "enabled": true,
    "disabledSites": [ "127.0.0.1" ],
    "customFilters": "localhost,127.0.0.1##+js(set-constant, adTimer, 0)\\nlocalhost##+js(trusted-set-constant, trustedValue, 7)"
  }
}
JSON
}
# The last report from /scriptlet.html on <host>: "<ad> <trusted>".
report() { grep "^/event?kind=scriptlet&host=$1&" "$WORK/requests.log" | tail -1 | sed 's/.*&ad=\([^&]*\)&trusted=\([^&]*\).*/\1 \2/'; }
reports() { grep -c "^/event?kind=scriptlet&host=$1&" "$WORK/requests.log"; }
visit() { # visit <host:port> → waits for a new report from that host
    local h="${1%%:*}" n; n="$(reports "$h")"
    submit "http://$1/scriptlet.html?$RANDOM" >/dev/null 2>&1
    until_ 15 bash -c "[[ \$(grep -c '^/event?kind=scriptlet&host=$h&' '$WORK/requests.log') -gt $n ]]"
}
descendants() { local c; for c in $(pgrep -P "$1"); do echo "$c"; descendants "$c"; done; }
# Connections from this app's processes to raw.githubusercontent.com's addresses.
github_conns() {
    local ips pids
    ips="$(dig +short raw.githubusercontent.com A raw.githubusercontent.com AAAA 2>/dev/null | grep -E '^[0-9a-f:.]+$' | paste -sd '|' -)"
    [[ -n "$ips" ]] || return 0
    pids="$( (echo "$P"; descendants "$P") | paste -sd ',' -)"
    lsof -n -P -a -i -p "$pids" 2>/dev/null | grep -E -- "->(\[?)($ips)" || true
}

section "0. The pinned sources"

expect "the-pin-table-is-readable" "commit '$COMMIT', $(wc -l <"$WORK/pins.txt" | tr -d ' ') files" bash -c "[[ ${#COMMIT} == 40 && \$(wc -l <'$WORK/pins.txt') -eq 35 ]]"
NET=1
mkdir -p "$SEEDS"
while read -r path sum; do
    out="$SEEDS/${path//\//__}"
    curl -fsS --max-time 30 -o "$out" "https://raw.githubusercontent.com/gorhill/uBlock/$COMMIT/src/js/$path" 2>/dev/null || { NET=0; break; }
    [[ "$(shasum -a 256 "$out" | cut -d' ' -f1)" == "$sum" ]] || echo "$path" >>"$WORK/mismatch.txt"
done <"$WORK/pins.txt"
if [[ $NET == 0 ]]; then
    echo "  NOT RUN (sections 1–3): raw.githubusercontent.com isn't reachable."
else
    expect "every-pinned-file-matches-its-hash" "mismatched: $(paste -sd ' ' - <"$WORK/mismatch.txt" 2>/dev/null)" test ! -s "$WORK/mismatch.txt"
fi

if [[ $NET == 1 ]]; then
section "1. Seeded, updates off"

PROFILE="$WORK/seeded"
settings "$PROFILE" false
mkdir -p "$(sources_dir "$PROFILE")"; cp "$SEEDS"/* "$(sources_dir "$PROFILE")/"
relaunch "http://$LSITE/scriptlet.html" || fail "app-starts"
until_ 15 bash -c "grep -q '^/event?kind=scriptlet&host=localhost&' '$WORK/requests.log'"
read -r ad trusted <<<"$(report localhost)"
expect "set-constant-changes-what-the-page-reads" "localhost reads adTimer=$ad (the page set 30)" test "$ad" = 0
expect "a-trusted-rule-from-the-users-filters-does-nothing" "trustedValue=$trusted (the page set 1)" test "$trusted" = 1
expect "the-title-shows-it" "title '$(read_ tab-title)'" until_ 3 is "adTimer=0" read_ tab-title
visit "127.0.0.1:$PORT"
read -r ad _ <<<"$(report 127.0.0.1)"
expect "a-site-with-blocking-off-runs-no-scriptlet" "127.0.0.1 reads adTimer=$ad" test "$ad" = 30
visit "$LSITE"
read -r ad _ <<<"$(report localhost)"
expect "it-runs-on-every-load" "localhost reads adTimer=$ad on a second load" test "$ad" = 0
sleep 3
expect "no-connection-to-github-when-seeded" "$(github_conns | head -3 | tr '\n' ';')" test -z "$(github_conns)"
expect "no-scriptlet-warnings" "$(grep 'Scriptlet resources' "$LOG" | head -3 | tr '\n' ';')" bash -c "! grep -q 'Scriptlet resources' '$LOG'"
expect "the-log-is-captured" "$LOG is empty: the --stderr capture doesn't reach the app" test -s "$LOG"
quit_

section "2. A changed byte turns scriptlets off"

f="$(sources_dir "$PROFILE")/resources__set-constant.js"
python3 -I -c 'import sys; p = sys.argv[1]; b = bytearray(open(p, "rb").read()); b[100] ^= 1; open(p, "wb").write(b)' "$f"
relaunch "http://$LSITE/scriptlet.html" || fail "app-restarts"
n0="$(reports localhost)"
until_ 15 bash -c "[[ \$(grep -c '^/event?kind=scriptlet&host=localhost&' '$WORK/requests.log') -gt 0 ]]"; sleep 1
read -r ad _ <<<"$(report localhost)"
expect "a-tampered-source-runs-nothing" "localhost reads adTimer=$ad" test "$ad" = 30
expect "the-log-says-it-doesnt-match" "log: $(grep 'Scriptlet' "$LOG" | head -2 | tr '\n' ';')" until_ 5 grep -q "doesn't match its pin" "$LOG"
expect "it-is-not-fetched-again-with-updates-off" "$(github_conns | head -3 | tr '\n' ';')" test -z "$(github_conns)"
expect "the-tampered-file-is-left-alone" "the file changed back" bash -c "[[ \$(shasum -a 256 '$f' | cut -d' ' -f1) != \$(grep '^resources/set-constant.js ' '$WORK/pins.txt' | cut -d' ' -f2) ]]"
quit_

section "3. Nothing seeded, updates on: fetched and pinned"

PROFILE="$WORK/fresh"
settings "$PROFILE" true
relaunch "http://$LSITE/scriptlet.html" || fail "app-starts-fresh"
D3="$(sources_dir "$PROFILE")"
expect "the-35-sources-are-fetched" "$(ls "$D3" 2>/dev/null | wc -l | tr -d ' ') files in $D3" until_ 60 bash -c "[[ \$(ls '$D3' 2>/dev/null | wc -l) -eq 35 ]]"
bad=""; while read -r path sum; do [[ "$(shasum -a 256 "$D3/${path//\//__}" 2>/dev/null | cut -d' ' -f1)" == "$sum" ]] || bad+="$path "; done <"$WORK/pins.txt"
expect "each-fetched-file-matches-its-pin" "mismatched: $bad" test -z "$bad"
visit "$LSITE"
read -r ad _ <<<"$(report localhost)"
expect "scriptlets-work-after-the-fetch" "localhost reads adTimer=$ad (a reload after the fetch)" until_ 10 bash -c "
    n=\$(grep -c '^/event?kind=scriptlet&host=localhost&' '$WORK/requests.log')
    [[ \$(grep '^/event?kind=scriptlet&host=localhost&' '$WORK/requests.log' | tail -1) == *'&ad=0&'* ]] && exit 0
    '$D' $P submit address-field 'http://$LSITE/scriptlet.html?again' >/dev/null 2>&1; sleep 1.5; exit 1"
expect "no-scriptlet-warnings-after-the-fetch" "$(grep 'Scriptlet resources' "$LOG" | head -3 | tr '\n' ';')" bash -c "! grep -q 'Scriptlet resources' '$LOG'"
quit_
fi

relaunch "$B/a.html" >/dev/null 2>&1 && { expect "never-crashes" "pid $P gone" kill -0 "$P"; quit_; }

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
