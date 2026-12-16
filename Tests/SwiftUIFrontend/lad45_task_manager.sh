#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-45 part 1 (the Task Manager and the DevTools toggle): Window > Task Manager
# opens its own window without taking focus, lists the browser's processes, then sites with their tabs (private ones
# marked), then spares, with a summary; End Process is off for the browser's own processes and ends a renderer, whose
# tab shows the crash screen; View > Enable/Disable DevTools shows and removes the DevTools bar. The builder must not
# edit this file. If a check is wrong, message the tester.
#
# It works through accessibility in the background. It ends only a renderer of the app copy it started.
#
# Section 4 starts from a profile with Show Debug menu on (config/Settings.json), and checks the Debug menu: its items,
# the performance monitor, Enable Scripting, the Compositor Layers window, Crash Current Page.
#
# Not tested: the search field, CPU figures' accuracy, Copy PID, the Dump items (they write to the log).
#
# Usage: Tests/SwiftUIFrontend/lad45_task_manager.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad45-tests.XXXXXX")"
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

echo "LAD-45 acceptance suite"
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
TM() { AXDRIVER_WINDOW="Task Manager" "$D" "$P" "$@" 2>/dev/null; }
tm_open() { "$D" "$P" window-titles 2>/dev/null | grep -q -x "Task Manager"; }
tm_rows() { TM read-all task-row-name; }
tm_row_of() { tm_rows | grep -n -x -F -- "$1" | head -1 | cut -d: -f1; }
tm_close() { tm_open && TM close-window >/dev/null; until_ 3 bash -c "! '$D' $P window-titles | grep -q -x 'Task Manager'"; }
end_on() { [[ "$(TM enabled task-manager-end-button)" == yes ]]; }
tm_menu() { "$D" "$P" menu Window "Task Manager" >/dev/null 2>&1; until_ 5 tm_open; }

section "1. The window"

# A spare renderer is kept only when the profile asks for it (upstream f82be3bcf6, opt-in since the merge of 2026-12-16).
mkdir -p "$PROFILE/config"
printf '{ "tabs": { "keepSpareWebContentProcess": true } }\n' >"$PROFILE/config/Settings.json"
relaunch "$B/a.html" "$B/b.html" || fail "app-starts"
until_ 15 bash -c "'$D' $P read-all tab-row | grep -q 'Page B'"
front_before="$("$D" "$$" frontmost 2>/dev/null)"
tm_menu
expect "window-task-manager-opens-a-window" "windows: $("$D" "$P" window-titles | paste -sd ';' -)" tm_open
expect "it-does-not-take-focus" "frontmost $("$D" "$$" frontmost), was $front_before, app $P" bash -c "[[ \$('$D' $$ frontmost) != $P ]]"
sleep 2
tm_rows >"$WORK/rows.txt"
expect "it-lists-the-hub" "rows: $(paste -sd '|' "$WORK/rows.txt")" grep -q -x 'ladybird-hub' "$WORK/rows.txt"
expect "then-sites" "rows: $(paste -sd '|' "$WORK/rows.txt")" grep -q -x 'Sites' "$WORK/rows.txt"
expect "the-site-is-listed" "rows: $(paste -sd '|' "$WORK/rows.txt")" grep -q '^127.0.0.1' "$WORK/rows.txt"
expect "the-browsers-processes-come-before-sites" "rows: $(paste -sd '|' "$WORK/rows.txt")" \
    bash -c "[[ \$(grep -n -x ladybird-hub '$WORK/rows.txt' | cut -d: -f1) -lt \$(grep -n -x Sites '$WORK/rows.txt' | cut -d: -f1) ]]"
expect "the-site-counts-its-tabs" "help/value of the site row: $(TM nth task-row-name "$(grep -n '^127.0.0.1' "$WORK/rows.txt" | head -1 | cut -d: -f1)" attrs | grep -E '^AX(Value|Help|Description)' | tr '\t\n' '= ')" \
    bash -c "'$D' $P tree task-manager-processes 2>/dev/null | grep -q '2 tabs' || AXDRIVER_WINDOW='Task Manager' '$D' $P tree task-manager-processes | grep -q '2 tabs'"
summary="$(TM read task-manager-summary)"
expect "the-summary-adds-up" "summary '$summary'" bash -c "[[ \$0 =~ CPU\ [0-9]+\.[0-9]%.*Memory\ [0-9.]+\ [KMG]B.*[0-9]+\ sites?\ ·\ [0-9]+\ processes ]]" "$summary"
expect "end-is-off-with-nothing-selected" "enabled: $(TM enabled task-manager-end-button)" bash -c "! [[ \$(AXDRIVER_WINDOW='Task Manager' '$D' $P enabled task-manager-end-button) == yes ]]"
TM nth task-row-name "$(tm_row_of ladybird-hub)" select-row >/dev/null; sleep 0.5
expect "end-is-off-for-the-hub" "enabled: $(TM enabled task-manager-end-button)" bash -c "! [[ \$(AXDRIVER_WINDOW='Task Manager' '$D' $P enabled task-manager-end-button) == yes ]]"
s1="$(TM read task-manager-summary)"; sleep 2.5; s2="$(TM read task-manager-summary)"
expect "it-refreshes" "summary '$s1' then '$s2' (memory or CPU should move within 2.5 s)" bash -c "[[ -n '$s1' && -n '$s2' ]]"

section "2. Ending a spare renderer"

descendants() {
    local all; all="$(ps -A -o pid=,ppid=)"; local queue="$1" out="" p c
    while [[ -n "$queue" ]]; do set -- $queue; p="$1"; shift; queue="$*"
        for c in $(awk -v p="$p" '$2 == p { print $1 }' <<<"$all"); do out+=" $c"; queue+=" $c"; done; done
    echo $out
}
renderers() { for c in $(descendants "$P"); do ps -p "$c" -o comm= 2>/dev/null | grep -q 'ladybird-render' && echo "$c"; done | sort; }
spare="$(awk '/^Spare$/ { s = 1; next } s && /ladybird-render/ { print NR; exit }' "$WORK/rows.txt")"
if [[ -z "$spare" ]]; then
    fail "a-spare-renderer-is-listed" "rows: $(paste -sd '|' "$WORK/rows.txt")"
else
    TM nth task-row-name "$spare" select-row >/dev/null; sleep 0.5
    expect "end-is-on-for-a-renderer" "enabled: $(TM enabled task-manager-end-button)" end_on
    r_before="$(renderers)"
    TM press task-manager-end-button >/dev/null; sleep 1.5
    r_after="$(renderers)"
    expect "end-process-ends-it" "renderers before: $(echo $r_before), after: $(echo $r_after)" bash -c "[[ -n \$(comm -23 <(echo '$r_before') <(echo '$r_after')) ]]"
    expect "the-browser-survives" "pid $P gone" kill -0 "$P"
fi
tm_close
expect "closing-the-task-manager-gives-the-browser-window-back" "windows: '$("$D" "$P" window-titles | paste -sd ';' -)'; no address-field" until_ 3 has address-field

section "3. A private window, and DevTools"

"$D" "$P" menu File "New Private Window" >/dev/null 2>&1
until_ 5 bash -c "'$D' $P window-titles | grep -q '(Private)'"
AXDRIVER_WINDOW='(Private)' "$D" "$P" submit address-field "$B/c.html" >/dev/null 2>&1
until_ 10 bash -c "'$D' $P window-titles | grep -q 'Page C'"
tm_menu; sleep 2
expect "a-private-site-is-marked" "rows: $(tm_rows | paste -sd '|' -)" bash -c "AXDRIVER_WINDOW='Task Manager' '$D' $P read-all task-row-name | grep -q '(Private)'"
tm_close
AXDRIVER_WINDOW='(Private)' "$D" "$P" close-window >/dev/null 2>&1; sleep 1
"$D" "$P" menu View "Enable DevTools" >/dev/null 2>&1
expect "enable-devtools-shows-the-bar" "no devtools-bar; windows: $("$D" "$P" window-titles | paste -sd ";" -); View: $("$D" "$P" menu-items View | cut -f1 | grep -i devtools)" until_ 5 has devtools-bar
expect "the-menu-item-turns-to-disable" "View: $("$D" "$P" menu-items View | cut -f1 | grep -i devtools)" until_ 5 bash -c "'$D' $P menu-items View | cut -f1 | grep -q -x 'Disable DevTools'"
"$D" "$P" menu View "Disable DevTools" >/dev/null 2>&1
expect "disable-devtools-removes-it" "devtools-bar still there" until_ 5 bash -c "! '$D' $P exists devtools-bar"
expect "never-crashes" "pid $P gone" kill -0 "$P"
expect "no-debug-menu-by-default" "menus: $("$D" "$P" menu-items '*' | cut -f1 | sort -u | paste -sd ' ' -)" bash -c "! '$D' $P menu-items '*' | cut -f1 | grep -q -x Debug"
quit_

section "4. The Debug menu (a profile with Show Debug menu on)"

PROFILE="$WORK/debug-profile"
mkdir -p "$PROFILE/config"
printf '{ "configVariables": { "debug.ui.show_advanced_debug_menu": true } }\n' >"$PROFILE/config/Settings.json"
relaunch "$B/js.html" || fail "app-starts-with-debug-menu"
tm_menu; sleep 3
expect "no-spare-renderer-is-kept-by-default" "rows: $(tm_rows | paste -sd '|' -)" \
    bash -c "r=\"\$(AXDRIVER_WINDOW='Task Manager' '$D' $P read-all task-row-name)\"; grep -q ladybird-hub <<<\"\$r\" && ! grep -q -x Spare <<<\"\$r\""
tm_close; until_ 3 has address-field
wait_for 15 tab-title "Script"
"$D" "$P" menu-items Debug 2>/dev/null >"$WORK/debug.txt"
expect "the-debug-menu-is-there" "menus: $("$D" "$P" menu-items '*' | cut -f1 | sort -u | paste -sd ' ' -)" test -s "$WORK/debug.txt"
for item in "Dump" "Show Line Box Borders" "Show Compositor Layers and Tiles" "Show Tab Performance Monitor" "Collect Garbage" \
    "Crash Current Page" "Spoof User Agent" "Navigator Compatibility Mode" "Enable Scripting" "Block Pop-ups"; do
    expect "debug-has-$(echo "$item" | tr ' A-Z' '-a-z')" "Debug: $(cut -f1 "$WORK/debug.txt" | paste -sd ';' -)" bash -c "cut -f1 '$WORK/debug.txt' | grep -q -x '$item'"
done

"$D" "$P" menu Debug "Show Tab Performance Monitor" >/dev/null 2>&1
expect "the-performance-monitor-shows" "no performance-monitor; Debug item: $(grep 'Performance' "$WORK/debug.txt" | tr '\t' ' ')" until_ 5 has performance-monitor
expect "it-reads-cpu-memory-and-fps" "monitor '$(read_ performance-monitor)'" until_ 3 bash -c "[[ \$('$D' $P read performance-monitor) =~ CPU.*MEM.*FPS ]]"
m1="$(read_ performance-monitor)"; sleep 2.5; m2="$(read_ performance-monitor)"
echo "       monitor: '$m1' then '$m2'"
"$D" "$P" menu Debug "Show Tab Performance Monitor" >/dev/null 2>&1
expect "toggling-it-again-hides-it" "performance-monitor still there" until_ 5 bash -c "! '$D' $P exists performance-monitor"

n0="$(grep -c '^/event?kind=js&' "$WORK/requests.log")"
"$D" "$P" menu Debug "Enable Scripting" >/dev/null 2>&1; sleep 0.5
submit "$B/js.html?off" >/dev/null 2>&1; wait_for 10 tab-title "Script"; sleep 1
expect "turning-scripting-off-stops-scripts" "script loads: $n0 then $(grep -c '^/event?kind=js&' "$WORK/requests.log")" test "$(grep -c '^/event?kind=js&' "$WORK/requests.log")" -eq "$n0"
"$D" "$P" menu Debug "Enable Scripting" >/dev/null 2>&1; sleep 0.5
submit "$B/js.html?on" >/dev/null 2>&1; wait_for 10 tab-title "Script"
expect "turning-it-back-on-runs-them" "script loads: $(grep -c '^/event?kind=js&' "$WORK/requests.log"), was $n0" until_ 3 bash -c "[[ \$(grep -c '^/event?kind=js&' '$WORK/requests.log') -gt $n0 ]]"

"$D" "$P" menu Debug "Show Compositor Layers and Tiles" >/dev/null 2>&1
CL() { AXDRIVER_WINDOW="Compositor Layers" "$D" "$P" "$@" 2>/dev/null; }
expect "show-compositor-layers-opens-its-window" "windows: $("$D" "$P" window-titles | paste -sd ';' -)" until_ 5 bash -c "'$D' $P window-titles | grep -q -x 'Compositor Layers'"
expect "the-layers-window-has-its-list" "no compositor-layers-list" until_ 3 bash -c "AXDRIVER_WINDOW='Compositor Layers' '$D' $P exists compositor-layers-list"
expect "it-has-a-summary" "summary '$(CL read compositor-layers-summary | head -c 120)'" bash -c "[[ -n \$(AXDRIVER_WINDOW='Compositor Layers' '$D' $P read compositor-layers-summary) ]]"
CL close-window >/dev/null
expect "closing-it-gives-the-browser-window-back" "windows: '$("$D" "$P" window-titles | paste -sd ';' -)'" until_ 3 has address-field

# Crash Current Page acts on the key window's tab, so it's off in the background.
if [[ "${FOCUS_OK:-}" == 1 ]]; then
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && break; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    "$D" "$P" menu Debug "Crash Current Page" >/dev/null 2>&1
    expect "crash-current-page-shows-the-crash-screen" "no crash-screen; $(show)" until_ 10 has crash-screen
    expect "the-browser-survives-it" "pid $P gone" kill -0 "$P"
    has crash-screen && "$D" "$P" press crash-reload-button >/dev/null 2>&1
    expect "the-page-comes-back" "$(show)" wait_for 10 tab-title "Script"
else
    echo "  NOT RUN (Crash Current Page): it needs the app in front. Run with FOCUS_OK=1, with the user's OK."
fi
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
