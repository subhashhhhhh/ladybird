#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-52 (tab actions, Tabs on the Right) and LAD-53 (split view). Tab rows offer
# Duplicate Tab, Copy Link and Close Other Tabs (which spares pinned tiles and tabs in folders); View > Tabs on the
# Right moves the sidebar to the window's right and back, and is kept across launches. Split view: Open in Split View
# shows two (then three, at most) panes, each with its page; the split's rows are marked "split view"; removing a tab
# or closing the split gives one page back. The builder must not edit this file. If a check is wrong, message the
# tester.
#
# Background through accessibility, but for Copy Link (FOCUS_OK=1), which saves the clipboard and puts it back.
#
# Not tested: the sidebar's context menu (an open menu blocks AX; lad29 territory), dragging a split, clicks in panes.
#
# Usage: Tests/SwiftUIFrontend/lad52_53_sidebar.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad52-53-tests.XXXXXX")"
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

echo "LAD-52 and LAD-53 acceptance suite"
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

# Rows by their labels (a split's rows have the value "split view", which read would give instead).
row_titles() { "$D" "$P" labels tab-row 2>/dev/null | paste -sd '|' -; }
row_of() { "$D" "$P" labels tab-row 2>/dev/null | grep -n -x -F -- "$1" | head -1 | cut -d: -f1; }
rowact() { "$D" "$P" nth tab-row "$(row_of "$1")" act "$2" >/dev/null 2>&1; }
row_actions() { "$D" "$P" nth tab-row "$(row_of "$1")" actions 2>/dev/null | grep -o 'Name:[^|]*' | sed 's/^Name://; s/ *$//' | paste -sd ';' -; }
row_value() { "$D" "$P" nth tab-row "$(row_of "$1")" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'; }
title_count() { "$D" "$P" labels tab-row 2>/dev/null | grep -c -x -F -- "$1"; }
row_shown() { "$D" "$P" labels tab-row 2>/dev/null | grep -q -x -F -- "$1"; }
row_hidden() { ! row_shown "$1"; }
both_shown() { row_shown "$1" && row_shown "$2"; }
both_true() { eval "$1" && eval "$2"; }
not_split() { [[ "$(row_value "$1")" != "split view" ]]; }
panes() { "$D" "$P" count split-pane 2>/dev/null || echo 0; }
pane_titles() { "$D" "$P" read-all split-pane 2>/dev/null | paste -sd '|' -; }
X="$WORK/inputposter"
xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
trap '[[ -s "$WORK/clipboard.saved" ]] && "$X" clipboard-restore "$WORK/clipboard.saved"; cleanup' EXIT

LOOK_ARGS=(-LadybirdCompactMode NO)

section "1. Tab actions"

relaunch "$B/a.html" "$B/b.html" "$B/c.html" || fail "app-starts"
until_ 15 row_shown "Page C"
acts="$(row_actions 'Page B')"
for a in "Duplicate Tab" "Copy Link" "Close Other Tabs" "Open in Split View"; do
    expect "rows-offer-$(echo "$a" | tr ' A-Z' '-a-z')" "Page B actions: $acts" bash -c "tr ';' '\\n' <<<\"\$0\" | grep -q -x '$a'" "$acts"
done
n0="$(rows)"
rowact "Page B" "Duplicate Tab"
expect "duplicate-adds-a-tab" "rows: $(row_titles)" until_ 5 is 2 title_count "Page B"
expect "the-copy-is-next-to-it" "rows: $(row_titles)" bash -c "'$D' $P labels tab-row | grep -n -x 'Page B' | cut -d: -f1 | paste -sd ' ' - | awk '{ exit !(\$2 == \$1 + 1) }'"
expect "one-more-row" "rows: $(row_titles), was $n0" is $((n0 + 1)) rows
# Copy Link writes the user's clipboard, so only with FOCUS_OK=1 (the user away); the clipboard is put back after.
if [[ "${FOCUS_OK:-}" == 1 ]]; then
    "$X" clipboard-save "$WORK/clipboard.saved"
    "$X" clipboard-set "nothing yet" >/dev/null 2>&1
    rowact "Page C" "Copy Link"
    expect "copy-link-copies-the-address" "clipboard holds something else (not shown: it may be the user's)" until_ 2 is "$B/c.html" "$X" clipboard-get
    "$X" clipboard-restore "$WORK/clipboard.saved" && : >"$WORK/clipboard.saved"
else
    echo "  NOT RUN (Copy Link): it writes the clipboard. Run with FOCUS_OK=1, with the user's OK."
fi
# Close Other Tabs spares tiles and tabs in folders.
rowact "Page A" "Pin Tab"; until_ 3 bash -c "'$D' $P read-all pinned-tile | grep -q -x 'Page A'"
rowact "Page C" "New Folder with Tab"; until_ 3 is yes "$D" "$P" focused folder-name-field
"$D" "$P" submit folder-name-field "Keep" >/dev/null 2>&1; sleep 0.5
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3; submit "$B/w/delta.html" >/dev/null 2>&1; until_ 10 row_shown "Delta page"
rowact "Delta page" "Close Other Tabs"
both_hidden() { row_hidden "Page B" && row_hidden "Welcome"; }
expect "close-other-tabs-closes-the-others" "rows: $(row_titles)" until_ 5 both_hidden
expect "it-keeps-the-tab" "rows: $(row_titles)" row_shown "Delta page"
expect "it-keeps-tabs-in-folders" "rows: $(row_titles)" row_shown "Page C"
expect "it-keeps-pinned-tiles" "tiles: $("$D" "$P" read-all pinned-tile | paste -sd '|' -)" bash -c "'$D' $P read-all pinned-tile | grep -q -x 'Page A'"

# The build's settings are its own (org.spinne.Spinne.Development), so Tabs on the Right is tested in the background.
if true; then
section "2. Tabs on the Right"

"$D" "$P" menu-items View 2>/dev/null >"$WORK/view.txt"
expect "view-has-tabs-on-the-right" "View: $(cut -f1 "$WORK/view.txt" | paste -sd ';' -)" bash -c "cut -f1 '$WORK/view.txt' | grep -q -x 'Tabs on the Right'"
read -r lx _ _ _ <<<"$(frame tab-list)"; read -r px _ _ _ <<<"$(frame page-view)"
expect "tabs-start-on-the-left" "list x $lx, page x $px" test "${lx:-0}" -lt "${px:-0}"
"$D" "$P" menu View "Tabs on the Right" >/dev/null 2>&1
sidebar_right() { local l p; read -r l _ _ _ <<<"$(frame tab-list)"; read -r p _ _ _ <<<"$(frame page-view)"; [[ -n "$l" && -n "$p" ]] && ((l > p)); }
expect "the-sidebar-moves-right" "list $(frame tab-list), page $(frame page-view)" until_ 3 sidebar_right
quit_
relaunch || fail "app-restarts"
until_ 15 row_shown "Delta page"
expect "tabs-on-the-right-survives-a-relaunch" "list $(frame tab-list), page $(frame page-view)" until_ 5 sidebar_right
"$D" "$P" menu View "Tabs on the Right" >/dev/null 2>&1
expect "it-goes-back-left" "list $(frame tab-list), page $(frame page-view)" until_ 3 bash -c "! (read -r l _ _ _ <<<\"\$('$D' $P frame tab-list)\"; read -r p _ _ _ <<<\"\$('$D' $P frame page-view)\"; ((l > p)))"

else
    echo "  NOT RUN (Tabs on the Right): it changes a setting the user's own Spinne shares. Run with FOCUS_OK=1, with the user's OK."
fi

section "3. Split view"

"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3; submit "$B/w/echo.html" >/dev/null 2>&1; until_ 10 row_shown "Echo page"
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3; submit "$B/w/fox.html" >/dev/null 2>&1; until_ 10 row_shown "Fox page"
expect "no-split-at-first" "panes: $(panes)" is 0 panes
rowact "Echo page" "Open in Split View"
expect "open-in-split-view-shows-two-panes" "panes: $(panes) '$(pane_titles)'" until_ 5 is 2 panes
expect "the-panes-are-the-two-tabs" "panes: '$(pane_titles)'" bash -c "[[ \$('$D' $P read-all split-pane | sort | paste -sd '|' -) == 'Echo page|Fox page' ]]"
expect "each-pane-has-a-page" "page views: $("$D" "$P" count page-view)" bash -c "[[ \$('$D' $P count page-view) -ge 2 ]]"
expect "split-rows-are-marked" "values: Echo '$(row_value 'Echo page')', Fox '$(row_value 'Fox page')'" bash -c "[[ \$0 == 'split view' && \$1 == 'split view' ]]" "$(row_value 'Echo page')" "$(row_value 'Fox page')"
expect "a-split-row-offers-remove-and-close" "actions: $(row_actions 'Echo page')" bash -c "[[ \$0 == *'Remove from Split View'* && \$0 == *'Close Split View'* ]]" "$(row_actions 'Echo page')"
expect "other-rows-are-not-split" "Delta value '$(row_value 'Delta page')'" bash -c "[[ \$0 != 'split view' ]]" "$(row_value 'Delta page')"
rowact "Delta page" "Open in Split View"
expect "a-third-pane" "panes: $(panes) '$(pane_titles)'" until_ 5 is 3 panes
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3; submit "$B/w/golf.html" >/dev/null 2>&1; until_ 10 row_shown "Golf page"
"$D" "$P" nth tab-row "$(row_of 'Echo page')" press >/dev/null 2>&1; sleep 0.5
rowact "Golf page" "Open in Split View"; sleep 1
expect "three-panes-at-most" "panes: $(panes) '$(pane_titles)'; Golf actions: $(row_actions 'Golf page')" bash -c "[[ \$('$D' $P count split-pane) -le 3 ]]"
"$D" "$P" nth tab-row "$(row_of 'Echo page')" press >/dev/null 2>&1; sleep 0.5
rowact "Delta page" "Remove from Split View"
# The removed tab is then the one shown (alone); the split's panes show again with one of its tabs selected.
expect "the-removed-tab-is-shown-alone" "panes: $(panes); selected row $(sel), Delta row $(row_of 'Delta page')" until_ 3 is 0 panes
"$D" "$P" nth tab-row "$(row_of 'Echo page')" press >/dev/null 2>&1
expect "removing-a-tab-leaves-two" "panes: $(panes) '$(pane_titles)'" until_ 5 is 2 panes
expect "the-removed-tab-is-a-plain-row" "Delta value '$(row_value 'Delta page')'" until_ 3 not_split "Delta page"
"$D" "$P" nth tab-row "$(row_of 'Echo page')" press >/dev/null 2>&1; sleep 0.5
rowact "Fox page" "Remove from Split View"
"$D" "$P" nth tab-row "$(row_of 'Echo page')" press >/dev/null 2>&1
expect "a-split-of-one-ends" "panes: $(panes) '$(pane_titles)'; Echo value '$(row_value 'Echo page')'" until_ 5 both_true "is 0 panes" "not_split 'Echo page'"
rowact "Echo page" "Open in Split View"; until_ 5 is 2 panes
rowact "Echo page" "Close Split View"
expect "close-split-view-ends-it" "panes: $(panes)" until_ 5 is 0 panes
expect "its-tabs-stay-open" "rows: $(row_titles)" both_shown "Echo page" "Fox page"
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
