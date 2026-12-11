#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-17 (session restore): what the windows held comes back on the next launch,
# after a quit or a crash, with each tab's history, the shown tab and the window's frame; three unclean exits in a row
# turn restoring into an offer; URLs given at launch join the restored window; a temporary profile keeps nothing.
# The builder must not edit this file. If a check is wrong, message the tester.
#
# The background part launches the app with open -g and never activates it. It kills (SIGKILL) only copies of the app
# it started, to stand for crashes. The profile is a fresh folder in the suite's work folder (--profile-path), removed
# at the end, and the app's saved window frames are put back.
#
# The focused part (⇧⌘T, several windows, private windows) takes over the mouse and keyboard and runs only with
# FOCUS_OK=1, given the user's OK.
#
# Usage: Tests/SwiftUIFrontend/lad17_session.sh [build-dir]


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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad17-tests.XXXXXX")"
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
    rm -rf "${WORK:?}"
}
trap cleanup EXIT

echo "LAD-17 acceptance suite"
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
    # SUITE_STDERR=prefix saves each launch's stderr to prefix.<time>.<random>; SUITE_ARGS adds flags (e.g. -LadybirdLogWindows YES).
    local io=(); [[ -n "${SUITE_STDERR:-}" ]] && io=(--stderr "$SUITE_STDERR.$(date +%s).$RANDOM")
    open -n -g "${io[@]}" "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO ${SUITE_ARGS:-} "$@"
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
section "1. A session is recorded"

if ! relaunch "$B/a.html" "$B/c.html" || ! until_ 20 bash -c "'$D' $P read-all tab-row | grep -q -x 'Page C'"; then
    fail "first-launch" "never showed the launch tabs: $(row_titles)"
    exit 1
fi
pass "first-launch"
until_ 15 bash -c "! '$D' $P read-all tab-row | grep -q -x 'about:blank'" # Welcome's title arrives after its row.
first_rows="$(row_titles)"
echo "       rows: $first_rows"
"$D" "$P" nth tab-row "$(row_of 'Page C')" press >/dev/null
until_ 5 is "$B/c.html" read_ tab-url
submit "$B/b.html" >/dev/null 2>&1
until_ 10 is "Page B" read_ tab-title
expected_rows="${first_rows/Page C/Page B}"
expected_sel="$(sel)"
"$D" "$P" move 120 90 >/dev/null; "$D" "$P" resize 820 560 >/dev/null
sleep 1
expected_frame="$(frame_)"
echo "       before quitting: rows $(row_titles), selected $expected_sel, frame $expected_frame"
sleep 2
# visits <url>: the history's count for the page (read only; the app may have the file open).
visits() { sqlite3 "file:$PROFILE/data/History.db?mode=ro" "SELECT visit_count FROM History WHERE url = '$1'" 2>/dev/null; }
visits_a="$(visits "$B/a.html")"; visits_b="$(visits "$B/b.html")"
quit_
expect "quit-ends-the-app" "still running" bash -c "! kill -0 $P"
db="$(store)"
expect "store-is-in-the-profile" "no Sessions.db under $PROFILE: $(find "$PROFILE" -maxdepth 3 | head -20 | tr '\n' ' ')" test -n "$db"
dump="$(store_text)"
expect "store-holds-every-tab" "a.html: $(grep -c "$B/a.html" <<<"$dump"), b.html: $(grep -c "$B/b.html" <<<"$dump")" \
    bash -c "grep -q '$B/a.html' <<<\"\$0\" && grep -q '$B/b.html' <<<\"\$0\"" "$dump"
expect "store-holds-history" "c.html (back in the B tab) is not in the store" bash -c "grep -q '$B/c.html' <<<\"\$0\"" "$dump"

# ---------------------------------------------------------------------------------------------------------------------
section "2. It comes back after a quit"

relaunch || { fail "relaunch-after-quit" "the app never showed a window"; exit 1; }
expect "tabs-come-back-in-order" "rows: $(row_titles), expected $expected_rows" until_ 20 is "$expected_rows" row_titles
expect "shown-tab-comes-back" "selected $(sel), expected $expected_sel; url '$(read_ tab-url)'" \
    bash -c "[[ \$('$D' $P selected tab-row) == '$expected_sel' && \$('$D' $P read tab-url) == '$B/b.html' ]]"
expect "window-frame-comes-back" "frame $(frame_), expected $expected_frame" near "$(frame_)" "$expected_frame"
expect "one-window-comes-back" "windows: $("$D" "$P" windows)" test "$("$D" "$P" windows)" == 1
expect "no-second-welcome-tab" "rows: $(row_titles)" bash -c "[[ \$('$D' $P read-all tab-row | grep -c -x Welcome) -le 1 ]]"
expect "history-comes-back" "back enabled: $("$D" "$P" enabled tab-back)" until_ 5 is yes "$D" "$P" enabled tab-back
"$D" "$P" press tab-back >/dev/null 2>&1
expect "back-goes-to-the-restored-history" "url '$(read_ tab-url)'" until_ 10 is "$B/c.html" read_ tab-url
expect "forward-after-back" "forward enabled: $("$D" "$P" enabled tab-forward)" until_ 5 is yes "$D" "$P" enabled tab-forward
other="$(row_of 'Page A')"
"$D" "$P" nth tab-row "$other" press >/dev/null
expect "other-restored-tab-loads" "url '$(read_ tab-url)' title '$(read_ tab-title)'" until_ 10 is "Page A" read_ tab-title
# A tab that comes back with the session is not a visit to its page (the count rose at every launch until 2026-12-12);
# going there again is one.
sleep 1.5
expect "the-pages-were-counted-before-the-quit" "a.html '$visits_a', b.html '$visits_b'" test "${visits_a:-0}" -ge 1 -a "${visits_b:-0}" -ge 1
expect "a-restored-tab-is-not-a-visit" "visit counts before the quit: a.html $visits_a, b.html $visits_b; after the restore: a.html $(visits "$B/a.html"), b.html $(visits "$B/b.html")" \
    test "$(visits "$B/a.html")" == "$visits_a" -a "$(visits "$B/b.html")" == "$visits_b"
submit "$B/a.html" >/dev/null 2>&1
expect "going-there-again-is-a-visit" "a.html: $visits_a before, $(visits "$B/a.html") now" until_ 8 bash -c "[[ \$(sqlite3 'file:$PROFILE/data/History.db?mode=ro' \"SELECT visit_count FROM History WHERE url = '$B/a.html'\") -eq $((${visits_a:-0} + 1)) ]]"
until_ 10 is "Page A" read_ tab-title

# ---------------------------------------------------------------------------------------------------------------------
section "3. It comes back after a crash"

"$D" "$P" nth tab-row "$(row_of 'Page C')" press >/dev/null 2>&1 || "$D" "$P" nth tab-row "$(row_of 'Page B')" press >/dev/null 2>&1
submit "$B/js-title.html" >/dev/null 2>&1
until_ 10 is "After script" read_ tab-title
crash_rows="$(row_titles)"
sleep 3 # A person doesn't crash within a moment of their last click either.
crash
relaunch || { fail "relaunch-after-crash" "the app never showed a window"; exit 1; }
expect "tabs-come-back-after-a-crash" "rows: $(row_titles), before the crash $crash_rows" until_ 20 is "$crash_rows" row_titles
expect "latest-page-comes-back-after-a-crash" "url '$(read_ tab-url)'" until_ 10 is "$B/js-title.html" read_ tab-url

# ---------------------------------------------------------------------------------------------------------------------
section "4. URLs given at launch join the restored window"

restored="$(row_titles)"
quit_
relaunch "$B/named-ticker.html?cli"
expect "launch-url-adds-a-tab" "rows: $(row_titles), before $restored" until_ 20 is "$restored|Ticker cli" row_titles
expect "launch-url-tab-is-shown" "url '$(read_ tab-url)'" until_ 5 is "$B/named-ticker.html?cli" read_ tab-url
expect "launch-url-opens-no-window" "windows: $("$D" "$P" windows)" test "$("$D" "$P" windows)" == 1

# ---------------------------------------------------------------------------------------------------------------------
section "5. A window comes back on a screen"

read -r sx sy sw sh <<<"$("$D" "$$" screens | head -1)"
"$D" "$P" move $((sx + sw - 120)) $((sy + sh - 80)) >/dev/null # Nearly off the bottom right corner.
sleep 1
echo "       moved to $(frame_) on a screen of $sx $sy $sw $sh"
quit_
relaunch
read -r fx fy fw fh <<<"$(frame_)"
expect "restored-window-fits-the-screen" "frame $fx $fy $fw $fh, screen $sx $sy $sw $sh" \
    bash -c "[[ $fx -ge $sx && $fy -ge $((sy - 1)) && $((fx + fw)) -le $((sx + sw)) && $((fy + fh)) -le $((sy + sh)) ]]"
"$D" "$P" move 120 90 >/dev/null

# ---------------------------------------------------------------------------------------------------------------------
section "6. Two crashes in a row turn restoring into an offer"

# Upstream's session store stops restoring at launch after 2 unclean exits in a row
# (UNCLEAN_EXITS_THAT_STOP_LAUNCH_RESTORE in UI/Qt/SessionStore.cpp).
before="$(row_titles)"
sleep 3
crash
relaunch
expect "crash-1-still-restores" "rows: $(row_titles), expected $before" until_ 20 is "$before" row_titles
expect "crash-1-offers-nothing" "restore-tabs-button after one crash" bash -c "! '$D' $P exists restore-tabs-button"
sleep 3
crash
relaunch
expect "crash-2-offers-to-restore" "no restore-tabs-button; rows: $(row_titles)" until_ 10 has restore-tabs-button
expect "crash-2-does-not-restore-by-itself" "rows: $(row_titles)" bash -c "[[ \$('$D' $P read-all tab-row | paste -sd '|' -) != '$before' ]]"
expect "the-offer-says-what-it-does" "button reads '$(read_ restore-tabs-button)'" bash -c "[[ \$('$D' $P read restore-tabs-button) == *[Rr]estore* ]]"
"$D" "$P" press restore-tabs-button >/dev/null 2>&1
expect "the-offer-restores-the-tabs" "rows: $(row_titles), expected $before" until_ 20 is "$before" row_titles
expect "the-offer-goes-once-used" "restore-tabs-button still there" until_ 5 bash -c "! '$D' $P exists restore-tabs-button"
expect "restored-tabs-are-in-one-window" "windows: $("$D" "$P" windows)" test "$("$D" "$P" windows)" == 1
quit_
relaunch
expect "a-clean-quit-resets-the-crash-count" "rows: $(row_titles); offer shown: $(has restore-tabs-button && echo yes || echo no)" \
    until_ 20 bash -c "! '$D' $P exists restore-tabs-button && [[ \$('$D' $P read-all tab-row | paste -sd '|' -) == '$before' ]]"

# "Not now" dismisses the offer without restoring.
sleep 3; crash; relaunch; sleep 3; crash; relaunch
until_ 10 has restore-tabs-button
until_ 10 bash -c "! '$D' $P read-all tab-row | grep -q -x 'about:blank'" # The start page's title arrives.
sleep 1
start_rows="$(row_titles)"
"$D" "$P" press dismiss-restore-tabs-button >/dev/null 2>&1
expect "not-now-dismisses-the-offer" "offer still shown" until_ 5 bash -c "! '$D' $P exists restore-tabs-button && ! '$D' $P exists dismiss-restore-tabs-button"
expect "not-now-restores-nothing" "rows: $(row_titles), before $start_rows" is "$start_rows" row_titles
quit_

# ---------------------------------------------------------------------------------------------------------------------
section "7. A temporary profile keeps nothing"

launch -ApplePersistenceIgnoreState YES --temporary-profile "$B/named-ticker.html?temp" && until_ 20 is "Ticker temp" read_ tab-title
finish "$P"
launch -ApplePersistenceIgnoreState YES --temporary-profile && until_ 30 "$D" "$P" exists address-field
sleep 3
expect "temporary-profile-restores-nothing" "rows: $(row_titles)" bash -c "! '$D' $P read-all tab-row | grep -q 'Ticker temp'"
finish "$P"

# ---------------------------------------------------------------------------------------------------------------------
section "8. Reopening closed tabs and windows, several windows, private windows (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    front() { "$X" activate "$P" 2>/dev/null; until_ 10 is "$P" "$X" frontmost; }
    page_click() { local x y w h; read -r x y w h <<<"$("$D" "$P" frame page-view)"; "$X" click "$P" $((x + w / 2)) $((y + h / 2)); }

    relaunch "$B/a.html" # After "Not now" the session may hold only a start page; this gives a page to work with.
    until_ 20 bash -c "[[ \$('$D' $P count tab-row) -ge 2 ]]"
    front || fail "app-comes-to-the-front" "frontmost is $("$X" frontmost)"
    page_click
    # ⇧⌘T brings back a closed tab, at its place, with its history.
    "$D" "$P" nth tab-row "$(row_of 'Page A')" press >/dev/null
    submit "$B/b.html" >/dev/null 2>&1; until_ 10 is "Page B" read_ tab-title
    page_click
    pos="$(sel)"
    before="$(row_titles)"
    "$X" key "$P" w cmd
    until_ 5 bash -c "[[ \$('$D' $P count tab-row) -lt $(rows) ]]"
    "$X" key "$P" t cmd,shift
    expect "command-shift-t-reopens-the-tab" "rows: $(row_titles), before $before" until_ 10 is "$before" row_titles
    expect "reopened-tab-is-shown-at-its-place" "selected $(sel), was $pos; url '$(read_ tab-url)'" \
        bash -c "[[ \$('$D' $P selected tab-row) == '$pos' && \$('$D' $P read tab-url) == '$B/b.html' ]]"
    expect "reopened-tab-has-its-history" "back enabled: $("$D" "$P" enabled tab-back)" until_ 5 is yes "$D" "$P" enabled tab-back

    # A second window, recorded and restored with its own tabs.
    "$X" key "$P" n cmd
    until_ 5 is 2 "$D" "$P" windows
    sleep 0.5
    "$X" type "$P" "$B/named-ticker.html?second"; "$X" key "$P" return
    until_ 10 bash -c "'$D' $P window-titles | grep -q -x 'Ticker second'"
    AXDRIVER_WINDOW="Ticker second" "$D" "$P" move 700 200 >/dev/null
    second_frame="$(AXDRIVER_WINDOW="Ticker second" "$D" "$P" window-frame)"
    # A private window is never recorded.
    "$X" key "$P" n cmd,shift
    until_ 5 is 3 "$D" "$P" windows
    sleep 0.5
    "$X" type "$P" "$B/named-ticker.html?privatemarker"; "$X" key "$P" return
    expect "private-page-loads" "windows: $("$D" "$P" window-titles | paste -sd '|' -)" until_ 10 bash -c "'$D' $P window-titles | grep -q 'Ticker privatemarker'"
    sleep 4
    expect "private-tabs-never-reach-the-store" "the store mentions privatemarker" bash -c "! grep -q privatemarker <<<\"\$0\"" "$(store_text)"
    quit_
    pm_before="$(grep -c privatemarker "$WORK/requests.log")"
    relaunch
    until_ 20 is 2 "$D" "$P" windows
    expect "both-normal-windows-come-back" "windows: $("$D" "$P" window-titles | paste -sd '|' -)" is 2 "$D" "$P" windows
    expect "second-window-has-its-tab" "windows: $("$D" "$P" window-titles | paste -sd '|' -)" bash -c "'$D' $P window-titles | grep -q -x 'Ticker second'"
    expect "second-window-frame-comes-back" "frame $(AXDRIVER_WINDOW="Ticker second" "$D" "$P" window-frame), was $second_frame" \
        near "$(AXDRIVER_WINDOW="Ticker second" "$D" "$P" window-frame)" "$second_frame"
    expect "private-window-does-not-come-back" "windows: $("$D" "$P" window-titles | paste -sd '|' -)" bash -c "! '$D' $P window-titles | grep -q -i private"
    expect "private-page-is-not-loaded-again" "privatemarker requested after the relaunch" bash -c "sleep 2; [[ \$(grep -c privatemarker '$WORK/requests.log') -eq $pm_before ]]"

    # ⇧⌘T after closing a window brings the window back.
    front
    AXDRIVER_WINDOW="Ticker second" "$D" "$P" raise >/dev/null
    "$X" click "$P" $(AXDRIVER_WINDOW="Ticker second" "$D" "$P" frame page-view | awk '{print $1 + $3 / 2, $2 + $4 / 2}')
    "$X" key "$P" w cmd,shift
    until_ 5 is 1 "$D" "$P" windows
    "$X" key "$P" t cmd,shift
    expect "command-shift-t-reopens-a-closed-window" "windows: $("$D" "$P" window-titles | paste -sd '|' -)" \
        until_ 10 bash -c "'$D' $P window-titles | grep -q -x 'Ticker second'"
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
