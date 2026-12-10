#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-39 part 1 (pointer lock, picture-in-picture, page fullscreen): a page may only
# take these from a click; pointer lock hides the cursor, sends movement, says so in a notice, and ends on Escape;
# picture-in-picture opens a floating "Picture-in-Picture" window without taking focus, and closes when the page leaves
# it; page fullscreen makes the window fullscreen without the sidebar, tells the page, says so, and Escape leaves it.
# The builder must not edit this file. If a check is wrong, message the tester.
#
# Section 1 runs in the background. Sections 2-3 click in the page, so they run only with FOCUS_OK=1. Section 4 also
# switches Spaces (a fullscreen window gets its own), so it needs FULLSCREEN_OK=1 as well, given the user's OK for that.
# The test video is made here with ffmpeg (no download).
#
# Not tested: the window's green button and tab switching leaving fullscreen, PiP's Back to tab and dragging, video
# fullscreen from the media menu.
#
# Usage: Tests/SwiftUIFrontend/lad39_exclusive.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad39-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
# Only the test build's reports (by its bundle identifier; a report hides the path under the home folder): the user's
# own Spinne (/Applications) may crash while a suite runs.
crash_reports() { local f; for f in ~/Library/Logs/DiagnosticReports/Spinne-*; do [[ -f "$f" ]] && grep -q -m1 -F '"CFBundleIdentifier":"org.spinne.Spinne.Development"' "$f" 2>/dev/null && basename "$f"; done | sort; }
CRASH_REPORTS_BEFORE="$(crash_reports)"
PROFILE="$WORK/profile"
export LAD_MEDIA_DIR="$WORK/media"; mkdir -p "$LAD_MEDIA_DIR"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc=size=320x180:rate=30 -t 5 -c:v libvpx-vp9 -b:v 200k "$LAD_MEDIA_DIR/v.webm" 2>/dev/null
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

echo "LAD-39 acceptance suite"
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
    [[ -n "${SUITE_ENV:-}" ]] && io+=(--env "$SUITE_ENV")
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
fs_events() { events_of fs "$1"; }
fs_last() { fs_events "$1" | tail -1; }
fs_is() { [[ "$(fs_last "$1")" == "$2" ]]; }
pip_last() { events_of pip "$1" | tail -1; }
notice() { read_ exclusive-access-notice; }
pip_window() { "$D" "$P" cg-windows 2>/dev/null | grep 'Picture-in-Picture$'; }

section "1. Nothing without a click (background)"

expect "the-test-video-was-made" "no $LAD_MEDIA_DIR/v.webm (ffmpeg with libvpx?)" test -s "$LAD_MEDIA_DIR/v.webm"
relaunch "$B/fs.html?do=lock" || fail "app-starts"
wait_for 15 tab-title "Exclusive" || fail "first-page-loads" "$(show)"
expect "no-notice-at-first" "notice '$(notice)'" bash -c "! '$D' $P exists exclusive-access-notice"
load_ "$B/video.html" "Video"
expect "the-video-plays" "video events: $(events_of pip video | paste -sd ';' -)" until_ 10 bash -c "[[ \$(grep -c '^/event?kind=pip&id=video&v=playing' '$WORK/requests.log') -gt 0 ]]"
expect "no-pip-window-without-a-click" "pip: $(pip_window)" test -z "$(pip_window)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN (sections 2-4): they click in the page. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    front() { "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done; return 1; }
    front || fail "app-comes-to-the-front"
    k() { "$X" key "$P" "$@"; sleep 0.5; }

    section "2. Pointer lock (focused)"

    load_ "$B/fs.html?do=lock" "Exclusive"
    read -r px py pw ph <<<"$(frame page-view)"
    "$X" click "$P" $((px + pw / 2)) $((py + ph / 2))
    expect "a-click-locks-the-pointer" "lock events: $(fs_events lock | paste -sd ';' -)" until_ 3 fs_is lock on
    expect "the-notice-says-so" "notice '$(notice)'" until_ 2 bash -c "[[ \$('$D' $P read exclusive-access-notice) == *'has control of your pointer'* && \$('$D' $P read exclusive-access-notice) == *'Press Esc to show your cursor'* ]]"
    expect "the-notice-names-the-host" "notice '$(notice)'" bash -c "[[ \$('$D' $P read exclusive-access-notice) == 127.0.0.1* ]]"
    "$X" move "$P" $((px + pw / 2 + 60)) $((py + ph / 2)); sleep 0.3
    "$X" move "$P" $((px + pw / 2 + 120)) $((py + ph / 2)); sleep 0.5
    expect "moves-reach-the-page-as-movement" "movement: $(events_of fs move | tail -3 | paste -sd ';' -)" until_ 2 bash -c "[[ -n \$(grep '^/event?kind=fs&id=move&' '$WORK/requests.log' | tail -1) ]]"
    sleep 4.5
    expect "the-notice-goes-after-a-few-seconds" "notice '$(notice)'" bash -c "! '$D' $P exists exclusive-access-notice"
    k escape
    expect "escape-unlocks" "lock events: $(fs_events lock | paste -sd ';' -)" until_ 3 fs_is lock off

    section "3. Picture-in-picture (focused)"

    load_ "$B/video.html" "Video"
    until_ 10 bash -c "[[ \$(grep -c '^/event?kind=pip&id=video&v=playing' '$WORK/requests.log') -gt 1 ]]"
    "$X" click "$P" $((px + 300)) $((py + 300))
    expect "a-click-opens-pip" "request '$(pip_last request)', state '$(pip_last state)'" until_ 5 bash -c "[[ \$(grep '^/event?kind=pip&id=state&' '$WORK/requests.log' | tail -1) == *v=in ]]"
    expect "a-pip-window-floats" "windows: $("$D" "$P" cg-windows | tr '\n' ';')" until_ 3 bash -c "'$D' $P cg-windows | grep -q 'Picture-in-Picture$'"
    expect "pip-floats-above-normal-windows" "pip: $(pip_window)" bash -c "[[ \$('$D' $P cg-windows | grep 'Picture-in-Picture$' | cut -d' ' -f1) -gt 0 ]]"
    read -r _ _ _ vw vh _ <<<"$(pip_window)"
    expect "pip-keeps-the-videos-shape" "size ${vw:-?}x${vh:-?}, video 16:9" bash -c "[[ -n '$vw' ]] && (( ${vw:-0} * 9 - ${vh:-0} * 16 < ${vw:-0} / 10 + 9 && ${vh:-0} * 16 - ${vw:-0} * 9 < ${vw:-0} / 10 + 9 ))"
    expect "pip-does-not-take-focus" "focused window: $("$D" "$P" focused-window-title 2>&1)" bash -c "t=\$('$D' $P focused-window-title) && [[ -n \$t && \$t != Picture-in-Picture ]]"
    "$X" click "$P" $((px + 300)) $((py + 300))
    expect "leaving-pip-closes-the-window" "state '$(pip_last state)'; pip: $(pip_window)" until_ 5 bash -c "! '$D' $P cg-windows | grep -q 'Picture-in-Picture$'"
    expect "the-page-hears-it-left" "state '$(pip_last state)'" until_ 3 bash -c "[[ \$(grep '^/event?kind=pip&id=state&' '$WORK/requests.log' | tail -1) == *v=out ]]"

    section "4. Page fullscreen (focused, switches Spaces)"

    if [[ "${FULLSCREEN_OK:-}" != 1 ]]; then
        echo "  NOT RUN: a fullscreen window switches Spaces. Run with FULLSCREEN_OK=1 too, with the user's OK for that."
    else
        load_ "$B/fs.html?do=fullscreen" "Exclusive"
        read -r wx0 wy0 ww0 wh0 <<<"$("$D" "$P" window-frame)"
        read -r px py pw ph <<<"$(frame page-view)"
        "$X" click "$P" $((px + pw / 2)) $((py + ph / 2))
        expect "a-click-makes-the-page-fullscreen" "fullscreen events: $(fs_events fullscreen | paste -sd ';' -); request '$(fs_last request)'" until_ 5 fs_is fullscreen on
        sleep 1
        read -r sw sh <<<"$("$D" "$P" screens | head -1 | awk '{ print $3, $4 }')"
        expect "the-window-fills-the-screen" "window $("$D" "$P" window-frame), screen ${sw}x${sh}" bash -c "read -r _ _ w h <<<\"\$('$D' $P window-frame)\"; [[ \$w -ge $(( ${sw:-0} - 2 )) && \$h -ge $(( ${sh:-0} - 2 )) ]]"
        expect "the-sidebar-is-hidden" "tab-list is there" bash -c "! '$D' $P exists tab-list"
        expect "the-fullscreen-notice-says-so" "notice '$(notice)'" until_ 2 bash -c "[[ \$('$D' $P read exclusive-access-notice) == *'is now full screen'* && \$('$D' $P read exclusive-access-notice) == *'Press Esc to exit'* ]]"
        k escape; sleep 1.5
        expect "escape-leaves-fullscreen" "fullscreen events: $(fs_events fullscreen | paste -sd ';' -)" until_ 5 fs_is fullscreen off
        expect "the-window-comes-back" "window $("$D" "$P" window-frame), was $wx0 $wy0 $ww0 $wh0" until_ 5 bash -c "read -r x y w h <<<\"\$('$D' $P window-frame)\"; [[ \$w == $ww0 && \$h == $wh0 ]]"
        expect "the-sidebar-comes-back" "no tab-list" until_ 3 has tab-list
    fi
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
