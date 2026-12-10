#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-43 (translation, with Qt's TranslationServiceMac): a page in another language
# gets the Translate button in the address row, an English page doesn't, and editing the field hides it. The
# builder must not edit this file. If a check is wrong, message the tester.
#
# It works through accessibility in the background, except the screenshot overlay (FOCUS_OK=1): its captures go to
# ~/Downloads, and it deletes the ones it makes. It never picks a download (that opens System Settings) or a
# translation (that may download).
#
# It also checks LAD-43's screenshots: the View item, the overlay, Close, Escape, a visible capture, a dragged area.
#
# Not tested: the Translate menu (it blocks the app while open), a translation itself, Show Original (they need languages the
# user installs).
#
# Usage: Tests/SwiftUIFrontend/lad43_translate.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad43-tests.XXXXXX")"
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

echo "LAD-43 acceptance suite"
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
tbutton() { has translate-button; }
no_tbutton() { ! has translate-button; }
menu_up() { "$D" "$P" cg-windows 2>/dev/null | grep -q '^101 '; }

section "1. When the button shows"

relaunch "$B/en.html" || fail "app-starts"
wait_for 15 tab-title "English page" || fail "first-page-loads" "$(show)"
sleep 2
expect "an-english-page-has-no-translate-button" "translate-button is there: '$("$D" "$P" help translate-button)'" no_tbutton
load_ "$B/fr.html" "Page en français"
expect "a-french-page-gets-the-button" "no translate-button" until_ 10 tbutton
expect "the-button-is-labelled" "attrs: $("$D" "$P" nth translate-button 1 attrs | grep -E '^AX(Role|Description|AttributedDescription)' | cut -c1-50 | tr '\t\n' '= ')" \
    bash -c "'$D' $P nth translate-button 1 attrs | grep -E '^AX(Description|AttributedDescription)'$'\t''Translate'"
expect "it-offers-to-translate" "help '$("$D" "$P" help translate-button)'" is "Translate this page" "$D" "$P" help translate-button
expect "it-sits-before-the-star" "translate x $(set -- $(frame translate-button); echo ${1:-?}), star x $(set -- $(frame bookmark-star); echo ${1:-?})" \
    bash -c "[[ \$(set -- \$('$D' $P frame translate-button); echo \$1) -lt \$(set -- \$('$D' $P frame bookmark-star); echo \$1) ]]"
"$D" "$P" type address-field "$SITE/fr" >/dev/null 2>&1; sleep 0.5
expect "editing-the-field-hides-it" "translate-button still there" until_ 2 no_tbutton
leave_field
expect "it-comes-back-after" "no translate-button" until_ 3 tbutton
load_ "$B/en.html" "English page"
expect "leaving-for-an-english-page-hides-it" "translate-button still there" until_ 5 no_tbutton

# The menu is left to a focused run: while an NSMenu tracks, the app answers neither AX nor quit.

section "2. Screenshots"

"$D" "$P" menu-items View 2>/dev/null >"$WORK/view.txt"
expect "view-has-take-screenshot-after-page-source" "View: $(cut -f1 "$WORK/view.txt" | paste -sd ';' -)" \
    bash -c "cut -f1 '$WORK/view.txt' | sed -n '/^View Page Source\$/,\$p' | grep -q -x 'Take Screenshot…'"
expect "no-screenshot-overlay-at-first" "screenshot-selection is there" bash -c "! '$D' $P exists screenshot-selection"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN (focused screenshots): opening the overlay needs the app in front. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    SHOTS_BEFORE="$(ls "$HOME/Downloads" | grep '^screenshot-.*\.png$' | sort)"
    new_shots() { comm -13 <(echo "$SHOTS_BEFORE") <(ls "$HOME/Downloads" | grep '^screenshot-.*\.png$' | sort); }
    trap 'for f in $(new_shots); do rm -f "$HOME/Downloads/$f"; done; cleanup' EXIT
    "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && break; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    overlay() { has screenshot-selection; }
    no_overlay() { ! has screenshot-selection; }
    "$D" "$P" menu View "Take Screenshot…" >/dev/null 2>&1
    expect "take-screenshot-shows-the-overlay" "no screenshot-selection" until_ 3 overlay
    expect "it-says-what-to-do" "instructions '$(read_ screenshot-instructions)'" is "Drag to select the part of the page to save." read_ screenshot-instructions
    "$D" "$P" press screenshot-close-button >/dev/null 2>&1
    expect "close-ends-it" "overlay still up" until_ 3 no_overlay
    sleep 1
    expect "close-saves-nothing" "new: $(new_shots | paste -sd ' ' -)" test -z "$(new_shots)"
    "$D" "$P" menu View "Take Screenshot…" >/dev/null 2>&1; until_ 3 overlay
    "$X" key "$P" escape; sleep 0.5
    expect "escape-ends-it" "overlay still up" until_ 3 no_overlay
    "$D" "$P" menu View "Take Screenshot…" >/dev/null 2>&1; until_ 3 overlay
    "$D" "$P" press screenshot-visible-button >/dev/null 2>&1
    expect "capture-visible-saves-a-png" "new: $(new_shots | paste -sd ' ' -)" until_ 10 bash -c "[[ -n \$(comm -13 <(echo \"$SHOTS_BEFORE\") <(ls '$HOME/Downloads' | grep '^screenshot-.*\\.png\$' | sort)) ]]"
    shot="$(new_shots | head -1)"
    read -r _ _ pw ph <<<"$(frame page-view)"
    expect "the-visible-capture-is-the-page-size" "$(sips -g pixelWidth -g pixelHeight "$HOME/Downloads/$shot" 2>/dev/null | tail -2 | tr -s ' ' | paste -sd ' ' -), page ${pw}x${ph} pt" \
        bash -c "w=\$(sips -g pixelWidth '$HOME/Downloads/$shot' | awk '/pixelWidth/ {print \$2}'); [[ \$w == $pw || \$w == $((pw * 2)) ]]"
    expect "the-overlay-ends-after-saving" "overlay still up" until_ 3 no_overlay
    n_shots="$(new_shots | wc -l)"
    "$D" "$P" menu View "Take Screenshot…" >/dev/null 2>&1; until_ 3 overlay
    read -r px py _ _ <<<"$(frame page-view)"
    # The window must be key first, or AppKit spends the press bringing it forward (first mouse).
    "$X" activate "$P" >/dev/null 2>&1; sleep 0.5
    # Below the overlay's buttons, which take the top 64 pt.
    "$X" drag "$P" $((px + 50)) $((py + 120)) $((px + 250)) $((py + 220)) 20
    expect "a-drag-saves-that-area" "new: $(new_shots | paste -sd ' ' -)" until_ 10 bash -c "[[ \$(comm -13 <(echo \"$SHOTS_BEFORE\") <(ls '$HOME/Downloads' | grep '^screenshot-.*\\.png\$' | sort) | wc -l) -gt $n_shots ]]"
    shot2="$(new_shots | tail -1)"
    expect "the-area-is-the-dragged-size" "$(sips -g pixelWidth -g pixelHeight "$HOME/Downloads/$shot2" 2>/dev/null | tail -2 | tr -s ' ' | paste -sd ' ' -), dragged 200x100 pt" \
        bash -c "w=\$(sips -g pixelWidth '$HOME/Downloads/$shot2' | awk '/pixelWidth/ {print \$2}'); [[ \$w -ge 196 && \$w -le 204 || \$w -ge 392 && \$w -le 408 ]]"
    "$D" "$P" menu View "Take Screenshot…" >/dev/null 2>&1; until_ 3 overlay
    load_ "$B/en.html" "English page"
    expect "navigating-ends-the-overlay" "overlay still up" until_ 3 no_overlay
fi

expect "never-crashes" "pid $P gone" kill -0 "$P"
pid="$P"; quit_
kill -0 "$pid" 2>/dev/null && { fail "it-quits-after-the-menu" "still running"; kill -TERM "$pid"; } || pass "it-quits-after-the-menu"

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
