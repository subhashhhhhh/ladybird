#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-37 (input methods and spell checking): typing in page fields through macOS's
# input context. Dead keys compose (⌥E E is é, with ´ marked first), press-and-hold picks an accent, Escape cancels a
# composition, composition events reach the page, Emacs and word keys still move the caret, and a misspelled word gets
# the red underline. Typing never crashes the app. The builder must not edit this file. If a check is wrong, message the
# tester.
#
# All of it types into the app, so it takes over the mouse and keyboard and runs only with FOCUS_OK=1, given the user's
# OK. It reads pixels only from captures of the app's own window (screencapture -l), which it deletes.
#
# Not tested: Japanese and other input sources (enabling one changes the user's settings), and the emoji picker (a
# system panel). The layout must be US (InputPoster's `layout` says which).
#
# Usage: Tests/SwiftUIFrontend/lad37_ime.sh [build-dir]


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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad37-tests.XXXXXX")"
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

echo "LAD-37 acceptance suite"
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

section "1. Typing through the input context (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this suite takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    I="$WORK/imageprobe"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/ImageProbe.swift" -o "$I" >/dev/null 2>&1 || fail "imageprobe-compiles"
    Wp="$WORK/windowprobe"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/WindowProbe.swift" -o "$Wp" >/dev/null 2>&1 || fail "windowprobe-compiles"
    front() { "$X" activate "$P" 2>/dev/null; until_ 10 is "$P" "$X" frontmost; }
    css() { local x y w h; read -r x y w h <<<"$(frame page-view)"; echo $((x + $1)) $((y + $2)); }
    click_css() { "$X" click "$P" $(css "$1" "$2"); }
    # clear_field <x> <y>: clicks in the field and empties it.
    clear_field() { click_css "$1" "$2"; sleep 0.2; "$X" key "$P" a cmd; "$X" key "$P" delete; sleep 0.3; }
    expect "layout-is-us" "layout: $("$X" layout)" bash -c "[[ \$('$X' layout) == *.US ]]"

    rm -rf "$PROFILE"
    relaunch "$B/ime.html"
    front || fail "app-comes-to-the-front" "frontmost is $("$X" frontmost)"
    until_ 10 is "IME" read_ tab-title
    # Plain typing, first: what lad12 checks, here as a baseline for the rest.
    click_css 220 35; sleep 0.3
    "$X" type "$P" "Hello world"
    expect "plain-typing-arrives" "value '$(value_of i)'" until_ 5 is "Hello world" value_of i
    expect "plain-typing-composes-nothing" "compositionstart events: $(count_events compositionstart i)" is 0 count_events compositionstart i
    # Dead keys.
    clear_field 220 35; mark
    "$X" key "$P" e opt; sleep 0.4
    expect "a-dead-key-starts-a-composition" "events since: $(later_ | sed 's/^\/event?//' | tr '\n' ';')" until_ 3 later_has '^/event?kind=compositionstart&id=i&'
    expect "a-dead-key-shows-its-accent-marked" "composition data: $(later_events compositionupdate i d | paste -sd ' ' -)" until_ 3 later_any compositionupdate i d "´"
    "$X" key "$P" e; sleep 0.4
    expect "option-e-e-gives-e-acute" "value '$(value_of i)'" until_ 3 is "é" value_of i
    expect "the-composition-ends-with-it" "compositionend data: $(later_events compositionend i d | paste -sd ' ' -)" until_ 3 later_last compositionend i d "é"
    expect "no-stray-accent-or-letter" "values seen: $(later_events input i v | paste -sd '|' -)" no_stray
    "$X" key "$P" u opt; sleep 0.3; "$X" key "$P" u; sleep 0.3
    "$X" key "$P" n opt; sleep 0.3; "$X" key "$P" n; sleep 0.3
    expect "option-u-u-and-option-n-n-compose" "value '$(value_of i)'" until_ 3 is "éüñ" value_of i
    "$X" key "$P" e opt; sleep 0.3; "$X" key "$P" t; sleep 0.3
    expect "a-dead-key-before-a-letter-it-cannot-take-gives-both" "value '$(value_of i)'" until_ 3 is "éüñ´t" value_of i
    # Escape cancels a composition, and doesn't stop the page.
    clear_field 220 35; mark
    "$X" key "$P" e opt; sleep 0.3; "$X" key "$P" escape; sleep 0.4
    "$X" type "$P" "x"
    expect "escape-cancels-a-composition" "value '$(value_of i)'; key-log: $(read_ key-log)" until_ 3 is "x" value_of i
    # Press and hold.
    clear_field 220 35
    "$X" hold "$P" a 1800; sleep 0.5
    "$X" key "$P" 2; sleep 0.5
    expect "press-and-hold-picks-an-accent" "value '$(value_of i)'" until_ 3 is "á" value_of i # The popup for a: 1 à, 2 á, 3 â, ...
    # Caret keys, as before.
    clear_field 220 35
    "$X" type "$P" "one two"
    "$X" key "$P" a ctrl; "$X" type "$P" "X"
    expect "control-a-goes-to-the-start" "value '$(value_of i)'" until_ 3 is "Xone two" value_of i
    # NB: On the tester's Mac, Tinycast's emoji tool takes ⌃E (and the next key) system-wide before any app sees it, so
    #     ⌘→ goes to the end here.
    "$X" key "$P" right cmd; "$X" type "$P" "Y"
    expect "command-right-goes-to-the-end" "value '$(value_of i)'; key-log: $(read_ key-log)" until_ 3 is "Xone twoY" value_of i
    "$X" key "$P" left opt; "$X" type "$P" "Z"
    expect "option-left-moves-by-word" "value '$(value_of i)'" until_ 3 is "Xone ZtwoY" value_of i
    "$X" key "$P" delete cmd
    expect "command-delete-deletes-to-the-start" "value '$(value_of i)'" until_ 3 is "twoY" value_of i
    # Lots of typing never crashes (LAD-37's first build crashed in the spell checker's suggestions).
    click_css 220 140; sleep 0.3
    "$X" type "$P" "The quick brown fox jumps over the lazy dog and keeps running far away. "
    expect "a-long-sentence-arrives" "textarea '$(value_of ta)'" until_ 5 is "The quick brown fox jumps over the lazy dog and keeps running far away. " value_of ta
    expect "typing-does-not-crash" "pid $P gone" kill -0 "$P"
    # Spelling: "teh" gets the red underline; nothing is underlined before.
    clear_field 220 140
    # NB: The app has other windows (some blank); capture the one the size of the browser window.
    read -r _ _ ww wh <<<"$("$D" "$P" window-frame)"
    wid="$("$Wp" "$P" | awk -v w="$ww" -v h="$wh" '$1 == w && $2 == h {print $3; exit}')"
    region() { local wx wy px py pw ph; read -r wx wy _ _ <<<"$("$D" "$P" window-frame)"; read -r px py pw ph <<<"$(frame page-view)"; echo "$((px - wx + 20)) $((py - wy + 80)) 400 120"; }
    # The capture is in pixels (2x on a Retina screen) and region() is in points, so scale it by the capture's width over
    # the window's.
    reds() {
        screencapture -x -o -l"$wid" "$WORK/s.png" 2>/dev/null
        local iw ww k; iw="$(sips -g pixelWidth "$WORK/s.png" 2>/dev/null | awk '/pixelWidth/ { print $2 }')"
        read -r _ _ ww _ <<<"$("$D" "$P" window-frame)"; k=$(( (${iw:-0} + ${ww:-1} / 2) / ${ww:-1} )); [[ $k -lt 1 ]] && k=1
        local x y w h; read -r x y w h <<<"$(region)"
        IMAGEPROBE_REGION="$((x * k)) $((y * k)) $((w * k)) $((h * k))" "$I" "$WORK/s.png" count 230 30 30 70 2>/dev/null; rm -f "$WORK/s.png"
    }
    underlined() { [[ "$(reds)" -gt 10 ]]; }
    "$X" type "$P" "the cat "; sleep 2
    r0="$(reds)"
    expect "a-correct-word-has-no-underline" "red pixels: ${r0:-?}" test "${r0:-1}" -le 2
    "$X" type "$P" "teh "
    sleep 1
    expect "a-misspelled-word-gets-the-red-underline" "red pixels: $(reds); spell-state: $(read_ spell-state)" until_ 5 underlined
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
