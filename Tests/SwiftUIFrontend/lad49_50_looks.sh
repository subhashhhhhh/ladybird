#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-49 (compact mode) and LAD-50 (themes). Compact mode: View > Compact Mode (⌘S)
# and the sidebar's button turn it on for every window and keep it across launches; the page then fills the window but
# for a margin, the sidebar and the window's buttons are out of sight (and out of AX), and turning it off brings them
# back; focused, ⌘L brings the sidebar out with the keyboard in the field, and it hides again after. Themes: the ten
# presets; one to three colors; the angle only with two or more; any change makes the theme Custom; Cancel keeps the
# old theme, Done saves it (to Sidebar.json) and it survives a relaunch. The builder must not edit this file. If a check
# is wrong, message the tester.
#
# Background except section 3 (FOCUS_OK=1). The suite restores the build's defaults at the end.
#
# Not tested: hover at the window's edge, the live preview and color contrast (they need captures of a key window).
#
# Usage: Tests/SwiftUIFrontend/lad49_50_looks.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad49-50-tests.XXXXXX")"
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

echo "LAD-49 and LAD-50 acceptance suite"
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
    open -n -g "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES "${LOOK_ARGS[@]}" "$@"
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

spaces() { "$D" "$P" read-all space-button 2>/dev/null | paste -sd '|' -; }
space_count() { "$D" "$P" count space-button 2>/dev/null; }
space_of() { "$D" "$P" read-all space-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
active() { local i; i="$("$D" "$P" selected space-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" nth space-button "$i" read 2>/dev/null; }
go_space() { "$D" "$P" nth space-button "$(space_of "$1")" press >/dev/null 2>&1; until_ 5 is "$1" active; }
space_act() { "$D" "$P" nth space-button "$(space_of "$1")" act "$2" >/dev/null 2>&1; }  # space name, action
space_actions() { "$D" "$P" nth space-button "$(space_of "$1")" actions 2>/dev/null | paste -sd ';' -; }
space_line() { read_ space-state; }
editor_open() { until_ 5 has space-name-field; }
editor_closed() { until_ 5 bash -c "! '$D' $P exists space-name-field"; }
theme() { local i; i="$("$D" "$P" selected space-theme-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" nth space-theme-button "$i" read 2>/dev/null; }
pick_theme() { local i; i="$("$D" "$P" read-all space-theme-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1)"; "$D" "$P" nth space-theme-button "$i" press >/dev/null 2>&1; }
# The Sidebar.json the app keeps in the profile, and queries on it.
sidebar_file() { find "$PROFILE" -name Sidebar.json 2>/dev/null | head -1; }
# sj <python expression on j>: prints its value, from Sidebar.json read as j.
sj() {
    local f; f="$(sidebar_file)"; [[ -n "$f" ]] || return 1
    python3 -I -c 'import json, sys; j = json.load(open(sys.argv[1])); r = eval(sys.argv[2]); print(r if not isinstance(r, (list, dict)) else json.dumps(r, ensure_ascii=False, sort_keys=True))' "$f" "$1" 2>/dev/null
}
editor_open() { until_ 5 has space-name-field; }
editor_closed() { until_ 5 bash -c "! '$D' $P exists space-name-field"; }
compact_value() { "$D" "$P" nth compact-mode-button 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'; }
page_x() { set -- $(frame page-view); echo "${1:-}"; }
page_w() { set -- $(frame page-view); echo "${3:-}"; }
win() { "$D" "$P" window-frame 2>/dev/null; }
colors() { "$D" "$P" count space-theme-color 2>/dev/null; }
on_() { [[ "$("$D" "$P" enabled "$1" 2>/dev/null)" == yes ]]; }

# The build is org.spinne.Spinne.Development, so its settings are its own, never the user's (their Spinne is
# org.spinne.Spinne). Compact mode is left free here; every other suite forces it off.
LOOK_ARGS=(-LadybirdSidebarOnRight NO)

if true; then
section "1. Compact mode (accessibility)"

relaunch "$B/a.html" || fail "app-starts"
wait_for 15 tab-title "Page A" || fail "first-page-loads" "$(show)"
"$D" "$P" menu-items View 2>/dev/null >"$WORK/view.txt"
expect "view-has-compact-mode" "View: $(grep -i compact "$WORK/view.txt" | tr '\t' ' ')" bash -c "awk -F '\t' '\$1 == \"Compact Mode\" && \$2 == \"⌘S\"' '$WORK/view.txt' | grep -q ."
expect "compact-mode-starts-off" "value '$(compact_value)'" bash -c "[[ \$0 == off || \$0 == 0 ]]" "$(compact_value)"
x_wide="$(page_x)"; w_wide="$(page_w)"
read -r wx _ ww _ <<<"$(win)"
"$D" "$P" press compact-mode-button >/dev/null 2>&1
expect "the-button-turns-it-on" "value '$(compact_value)'" until_ 3 bash -c "[[ \$(\"$D\" $P nth compact-mode-button 1 attrs 2>/dev/null | awk -F '\t' '\$1 == \"AXValue\" { print \$2 }') =~ ^(on|1)$ ]] || ! '$D' $P exists compact-mode-button"
expect "the-page-fills-the-window" "page x $(page_x) w $(page_w); window x $wx w $ww; before x $x_wide w $w_wide" \
    until_ 3 bash -c "x=\$(set -- \$('$D' $P frame page-view); echo \$1); w=\$(set -- \$('$D' $P frame page-view); echo \$3); (( x - $wx >= 6 && x - $wx <= 10 && $ww - w >= 12 && $ww - w <= 20 ))"
expect "the-sidebar-is-out-of-ax" "address-field is reachable" bash -c "! '$D' $P exists address-field"
quit_
# NB: relaunch waits for address-field, which compact mode hides; wait for the page instead.
launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" "$B/b.html" || fail "app-restarts"
until_ 30 has page-view; wait_for 15 tab-title "Page B"
expect "compact-mode-survives-a-relaunch" "address-field reachable; page x $(page_x)" bash -c "! '$D' $P exists address-field"
"$D" "$P" menu View "Compact Mode" >/dev/null 2>&1
expect "the-menu-turns-it-off" "no address-field" until_ 3 has address-field
expect "the-page-moves-back" "page x $(page_x), before $x_wide" until_ 3 bash -c "[[ \$(set -- \$('$D' $P frame page-view); echo \$1) == $x_wide ]]"

else
    echo "  NOT RUN (compact mode): it changes a setting the user's own Spinne shares. Run with FOCUS_OK=1, with the user's OK."
    relaunch "$B/a.html" || fail "app-starts"
    wait_for 15 tab-title "Page A"
fi

section "2. Themes (accessibility)"

space_act Personal "Edit Space"; editor_open
expect "ten-presets" "themes: $("$D" "$P" read-all space-theme-button | paste -sd '|' -)" is "Forest|Ocean|Sunset|Rose|Slate|Sand|Lagoon|Ember|Moss|Dusk" bash -c "'$D' $P read-all space-theme-button | paste -sd '|' -"
was="$(theme)"
pick_theme Moss
expect "a-gradient-preset-can-be-picked" "theme '$(theme)'" until_ 2 is "Moss" theme
expect "a-gradient-has-colors" "colors: $(colors)" bash -c "[[ \$('$D' $P count space-theme-color) -ge 2 ]]"
pick_theme Forest
expect "a-plain-preset-has-one-color" "colors: $(colors)" until_ 2 is 1 colors
expect "one-color-has-no-angle" "angle enabled: $("$D" "$P" enabled space-theme-angle)" bash -c "! [[ \$('$D' $P enabled space-theme-angle) == yes ]]"
expect "one-color-cannot-be-removed" "remove enabled: $("$D" "$P" enabled space-theme-remove-color-button)" bash -c "! [[ \$('$D' $P enabled space-theme-remove-color-button) == yes ]]"
"$D" "$P" press space-theme-add-color-button >/dev/null 2>&1
expect "adding-a-color-makes-two" "colors: $(colors)" until_ 2 is 2 colors
expect "two-colors-have-an-angle" "angle enabled: $("$D" "$P" enabled space-theme-angle)" until_ 2 on_ space-theme-angle
expect "a-change-makes-it-custom" "selected theme '$(theme)'" bash -c "[[ \$0 != Forest ]]" "$(theme)"
"$D" "$P" press space-theme-add-color-button >/dev/null 2>&1
expect "three-colors-at-most" "colors: $(colors); add enabled: $("$D" "$P" enabled space-theme-add-color-button)" bash -c "[[ \$('$D' $P count space-theme-color) == 3 ]] && ! [[ \$('$D' $P enabled space-theme-add-color-button) == yes ]]"
"$D" "$P" press space-theme-remove-color-button >/dev/null 2>&1
expect "removing-a-color-makes-two" "colors: $(colors)" until_ 2 is 2 colors
"$D" "$P" nth space-theme-intensity 1 act AXIncrement >/dev/null 2>&1
"$D" "$P" press space-editor-cancel-button >/dev/null 2>&1; editor_closed
space_act Personal "Edit Space"; editor_open
expect "cancel-keeps-the-old-theme" "theme '$(theme)', was '$was'" is "$was" theme
pick_theme Forest; "$D" "$P" press space-theme-add-color-button >/dev/null 2>&1; sleep 0.3
"$D" "$P" press space-editor-done-button >/dev/null 2>&1; editor_closed
expect "done-saves-a-custom-theme" "theme in Sidebar.json: $(sj "[x['theme'] for w in j['windows'].values() for x in w['spaces']]")" \
    until_ 5 bash -c "[[ \$(python3 -I -c 'import json,sys; j=json.load(open(sys.argv[1])); print([x[\"theme\"] for w in j[\"windows\"].values() for x in w[\"spaces\"]][0])' \"\$(find '$PROFILE' -name Sidebar.json | head -1)\") == *'{'* ]]"
quit_
relaunch "$B/a.html" || fail "app-restarts-again"
wait_for 15 tab-title "Page A"
space_act Personal "Edit Space"; editor_open
expect "a-custom-theme-survives-a-relaunch" "colors $(colors), theme '$(theme)'; Sidebar.json themes: $(sj "[x['theme'] for w in j['windows'].values() for x in w['spaces']]" | cut -c1-200)" bash -c "[[ \$('$D' $P count space-theme-color) == 2 ]]"
"$D" "$P" press space-editor-cancel-button >/dev/null 2>&1; editor_closed

section "3. Compact mode from the keyboard (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part takes over the keyboard. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && break; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    read -r px py pw ph <<<"$(frame page-view)"
    "$X" move "$P" $((px + pw / 2)) $((py + ph / 2))
    "$X" key "$P" s cmd; sleep 1
    expect "command-s-turns-compact-mode-on" "address-field reachable" until_ 3 bash -c "! '$D' $P exists address-field"
    # LAD-55: ⌘L opens the command bar, which never brings the sidebar out.
    "$X" key "$P" l cmd
    expect "command-l-opens-the-command-bar" "focused: $("$D" "$P" focused command-bar-field 2>&1)" until_ 3 is yes "$D" "$P" focused command-bar-field
    expect "the-sidebar-stays-hidden" "address-field is reachable" bash -c "! '$D' $P exists address-field"
    "$X" key "$P" escape; sleep 0.8
    expect "escape-closes-the-bar" "command-bar still there" until_ 3 bash -c "! '$D' $P exists command-bar"
    expect "and-the-sidebar-is-still-hidden" "address-field reachable" bash -c "! '$D' $P exists address-field"
    "$X" key "$P" s cmd; sleep 1
    expect "command-s-turns-it-off" "no address-field" until_ 3 has address-field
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
