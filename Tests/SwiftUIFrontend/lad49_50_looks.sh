#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-49 (compact mode) and LAD-50 (themes). Compact mode: View > Compact Mode (⌘S)
# and the sidebar's button turn it on for every window and keep it across launches; the page then fills the window but
# for a margin, the sidebar and the window's buttons are out of sight (and out of AX), and turning it off brings them
# back; focused, ⌘L brings the sidebar out with the keyboard in the field, and it hides again after. Themes: the picker's
# parts; one to three colours and the buttons that add, remove and rematch them; nine presets a page; a change leaves
# the preset. The builder must not edit this file. If a check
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

section "2. The theme picker (accessibility)"

# The picker of 2026-12 (a web to pick a colour on, up to three matching colours, nine presets a page, strength,
# texture) replaced Edit Space's theme editor. -SpinneShow theme opens it at launch.
quit_
rm -rf "$PROFILE"; mkdir -p "$PROFILE"
relaunch -SpinneShow theme "$B/a.html" || fail "app-starts-with-the-picker"
wait_for 15 tab-title "Page A"
on3() { echo "$("$D" "$P" enabled theme-add-color 2>/dev/null) $("$D" "$P" enabled theme-remove-color 2>/dev/null) $("$D" "$P" enabled theme-cycle-harmony 2>/dev/null)"; }
preset() { "$D" "$P" selected theme-preset 2>/dev/null; }
tp() { "$D" "$P" press "$1" >/dev/null 2>&1; sleep 0.4; }
expect "the-picker-opens" "no theme-picker" until_ 10 has theme-picker
expect "it-has-its-parts" "missing: $(for i in theme-canvas theme-strength theme-texture theme-add-color theme-remove-color theme-cycle-harmony theme-appearance-auto theme-appearance-light theme-appearance-dark; do has $i || printf '%s ' $i; done)" \
    bash -c "for i in theme-canvas theme-strength theme-texture theme-add-color theme-remove-color theme-cycle-harmony theme-appearance-auto theme-appearance-light theme-appearance-dark; do '$D' $P exists \$i || exit 1; done"
expect "nine-presets-a-page" "presets: $("$D" "$P" count theme-preset)" is 9 "$D" "$P" count theme-preset
expect "one-colour-at-first" "add remove cycle: $(on3)" is "yes no no" on3
tp theme-add-color
expect "a-second-colour-can-be-removed-and-matched-another-way" "add remove cycle: $(on3)" until_ 2 is "yes yes yes" on3
tp theme-add-color
expect "three-colours-at-most" "add remove cycle: $(on3)" until_ 2 is "no yes yes" on3
tp theme-cycle-harmony; tp theme-cycle-harmony; tp theme-cycle-harmony; tp theme-cycle-harmony
expect "matching-another-way-keeps-three" "add remove cycle: $(on3)" is "no yes yes" on3
tp theme-remove-color
expect "removing-one-makes-two" "add remove cycle: $(on3)" until_ 2 is "yes yes yes" on3
tp theme-remove-color
expect "removing-another-makes-one" "add remove cycle: $(on3)" until_ 2 is "yes no no" on3
"$D" "$P" nth theme-preset 8 press >/dev/null 2>&1
expect "a-preset-can-be-picked" "selected preset: '$(preset)'" until_ 2 is 8 preset
expect "a-preset-is-one-colour" "add remove cycle: $(on3)" is "yes no no" on3
"$D" "$P" nth theme-canvas 1 act AXIncrement >/dev/null 2>&1
expect "a-change-on-the-web-leaves-the-preset" "selected preset: '$(preset)'" until_ 2 is "" preset
"$D" "$P" nth theme-preset 3 press >/dev/null 2>&1; until_ 2 is 3 preset
tp theme-add-color
expect "a-second-colour-leaves-the-preset" "selected preset: '$(preset)'" until_ 2 is "" preset
# What is kept: the Space takes the picker's theme as it changes (a5837496ab), so it is in Sidebar.json while the
# picker is still open, after a quit with the picker open, and at the next launch.
# A theme other than the first is kept in Sidebar.json as a string of JSON. theme_py <python expression on t>: exits 0
# if it is true of the first Space's theme (t is a dict, or None when the theme is a plain name).
theme_py() {
    python3 -I -c 'import json, sys
j = json.load(open(sys.argv[1])); t = [x["theme"] for w in j["windows"].values() for x in w["spaces"]][0]
t = json.loads(t) if isinstance(t, str) and t.startswith("{") else (t if isinstance(t, dict) else None)
sys.exit(0 if eval(sys.argv[2]) else 1)' "$(sidebar_file)" "$1" 2>/dev/null
}
theme_json() {
    python3 -I -c 'import json, sys
j = json.load(open(sys.argv[1])); t = [x["theme"] for w in j["windows"].values() for x in w["spaces"]][0]
t = json.loads(t) if isinstance(t, str) and t.startswith("{") else t
print(json.dumps(t, sort_keys=True))' "$(sidebar_file)" 2>/dev/null
}
theme_is_custom_with() { theme_py "t and t.get('name') == 'Custom' and len(t.get('colors', [])) == $1 and bool(t.get('dot'))"; }
expect "a-custom-theme-is-saved-while-the-picker-is-open" "theme in Sidebar.json: $(theme_json | cut -c1-300)" until_ 6 theme_is_custom_with 2
strength() { "$D" "$P" nth theme-strength 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValueDescription" { print $2 }' | tr -d '%'; }
s0="$(strength)"
expect "strength-says-where-it-stands" "value '$s0', wanted a number of percent" bash -c "[[ '$s0' =~ ^[0-9]+$ ]]"
# To VoiceOver it is a slider from 0 to 100 whose number is the percent it says.
sattr() { "$D" "$P" nth theme-strength 1 attrs 2>/dev/null | awk -F '\t' -v a="$1" '$1 == a { print $2 }'; }
expect "strength-is-a-slider" "role '$(sattr AXRole)', range '$(sattr AXMinValue)' to '$(sattr AXMaxValue)'" \
    bash -c "[[ '$(sattr AXRole)' == AXSlider && '$(sattr AXMinValue)' == 0 && '$(sattr AXMaxValue)' == 100 ]]"
expect "its-number-is-the-percent-it-says" "AXValue '$(sattr AXValue)', says '$(sattr AXValueDescription)'" \
    bash -c "[[ '$(sattr AXValue)' =~ ^[0-9]+$ && '$(sattr AXValue)%' == '$(sattr AXValueDescription)' ]]"
# SwiftUI lists the label as AXAttributedDescription: the text, then its font attributes in braces.
sname="$(sattr AXAttributedDescription)"; sname="${sname%%\{*}"
expect "strength-has-a-name" "label '$sname'" test "$sname" == "Color Strength"
# A step is one percent: five of them, so the saved strength is clear of where it began. The file's intensity runs
# from 0.3 (0%) to 1 (100%).
for _ in 1 2 3 4 5; do "$D" "$P" nth theme-strength 1 act AXDecrement >/dev/null 2>&1; sleep 0.2; done; sleep 0.4
s1="$(strength)"
expect "its-number-follows-a-step-down" "AXValue '$(sattr AXValue)', says '$s1%'" test "$(sattr AXValue)" == "$s1"
expect "strength-can-be-turned-down" "from $s0% to $s1%" bash -c "[[ '$s1' =~ ^[0-9]+$ && ${s1:-100} -lt ${s0:-0} ]]"
expect "the-strength-is-saved" "theme in Sidebar.json: $(theme_json | cut -c1-300)" until_ 6 theme_py "t and 0.3 < t.get('intensity', 1) < 0.99"
"$D" "$P" nth theme-strength 1 act AXIncrement >/dev/null 2>&1; sleep 0.5
s2="$(strength)"
expect "strength-can-be-turned-up-again" "from $s1% to $s2%" bash -c "[[ '$s2' =~ ^[0-9]+$ && ${s2:-0} -gt ${s1:-100} ]]"
expect "and-that-is-saved-too" "strength $s2%; theme in Sidebar.json: $(theme_json | cut -c1-300)" until_ 6 theme_py "t and abs(t.get('intensity', 0) - (0.3 + 0.7 * ${s2:-0} / 100)) < 0.004"
expect "the-app-lives-through-the-picker" "the app ended" kill -0 "$P"
# Quit with the picker still open, then the next launch.
kept="$(theme_json)"
quit_
after="$(theme_json)"
expect "a-quit-with-the-picker-open-keeps-the-theme" "what differs (before, after): $(python3 -I -c 'import json, sys
a, b = json.loads(sys.argv[1] or "null"), json.loads(sys.argv[2] or "null")
print({k: (a.get(k), b.get(k)) for k in set(a) | set(b) if a.get(k) != b.get(k)} if isinstance(a, dict) and isinstance(b, dict) else (a, b))' "$kept" "$after" 2>&1 | cut -c1-400)" bash -c "[[ -n \$0 && \$0 == \"\$1\" ]]" "$kept" "$after"
relaunch -SpinneShow theme "$B/a.html" || fail "app-restarts-with-the-picker"
wait_for 15 tab-title "Page A"
until_ 10 has theme-picker
expect "the-theme-comes-back-with-its-two-colours" "add remove cycle: $(on3); theme in Sidebar.json: $(theme_json | cut -c1-200)" until_ 3 is "yes yes yes" on3
expect "and-its-strength" "strength $(strength)%, was $s2%" is "$s2" strength
# A preset is kept as its colour: a custom theme of one colour.
"$D" "$P" nth theme-preset 8 press >/dev/null 2>&1; until_ 2 is 8 preset
expect "a-preset-is-saved-as-one-colour" "theme in Sidebar.json: $(theme_json | cut -c1-200)" until_ 6 theme_is_custom_with 1
quit_
relaunch "$B/a.html" || fail "app-restarts-again"
wait_for 15 tab-title "Page A"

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
