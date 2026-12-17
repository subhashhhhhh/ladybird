#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-34 (page dialogs and dropdowns): alert, confirm and prompt as a card over the
# page of the tab that asked, beforeunload in the same card, <select> dropdowns, date and time pickers, the file picker
# and the color picker. Every dialog gets an answer: by its buttons, its keys, or the default when its tab, window or the
# app goes away, or the browser navigates the page. A card never leaves the page's area, never shows markup, and never
# brings the app to the front. The builder must not edit this file. If a check is wrong, message the tester.
#
# The background part drives JS dialogs that pages open by themselves (/dialog.html?auto), through accessibility
# actions, launched with open -g and never activated. The focused part (keys, beforeunload, selects, dates, files,
# colors: all need a click in the page) takes over the mouse and keyboard and runs only with FOCUS_OK=1, given the
# user's OK. The file and color hooks (-LadybirdFilePickerAnswer, -LadybirdColorPickerAnswer) are checked as well as
# the real panels.
#
# Usage: Tests/SwiftUIFrontend/lad34_dialogs.sh [build-dir]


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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad34-tests.XXXXXX")"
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

echo "LAD-34 acceptance suite"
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
# NB: Rows can read as "" for a moment after a launch, so look again for a few seconds.
row_of() {
    local i r
    for i in $(seq 1 15); do
        r="$("$D" "$P" read-all tab-row 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1)"
        [[ -n "$r" ]] && { echo "$r"; return 0; }
        sleep 0.2
    done
    return 1
}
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
row_act() { "$D" "$P" nth tab-row "$(row_of "$1")" act "$2" >/dev/null 2>&1; }  # row title, action
show_row() { "$D" "$P" nth tab-row "$(row_of "$1")" press >/dev/null 2>&1; }
row_help() { "$D" "$P" nth tab-row "$(row_of "$1")" help 2>/dev/null; }
new_tab() { "$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3; submit "$1" >/dev/null 2>&1; }
# dialog_url <query>: /dialog.html with that query.
dialog_url() { echo "$B/dialog.html?$1"; }
dlg() { has page-dialog; }
dlg_gone() { until_ "${1:-5}" bash -c "! '$D' $P exists page-dialog"; }
dlg_state() { read_ page-dialog-state; }
# answer <name> <i> [field]: what the page reported for that dialog (v, or ms), decoded; nothing if it hasn't.
answer() {
    grep "^/event?kind=answer&name=$1&i=$2&" "$WORK/requests.log" | tail -1 \
        | python3 -I -c 'import sys, urllib.parse as u; l = sys.stdin.read().strip(); print(u.parse_qs(l.split("?", 1)[1], keep_blank_values=True).get(sys.argv[1], [""])[0] if l else "")' "${3:-v}"
}
answered() { [[ -n "$(grep "^/event?kind=answer&name=$1&i=$2&" "$WORK/requests.log")" ]]; }
# events <kind> <element id>: the values the page reported, one a line.
events_of() {
    grep "^/event?kind=$1&id=$2&" "$WORK/requests.log" \
        | python3 -I -c 'import sys, urllib.parse as u; [print(u.parse_qs(l.strip().split("?", 1)[1], keep_blank_values=True).get("v", [""])[0]) for l in sys.stdin]'
}
count_events() { grep -c "^/event?kind=$1&id=$2&" "$WORK/requests.log"; }
# inside <identifier> [window filter]: its frame lies within page-view's.
inside() {
    local a b
    a=($(AXDRIVER_WINDOW="${2:-}" "$D" "$P" frame "$1" 2>/dev/null)); b=($(AXDRIVER_WINDOW="${2:-}" "$D" "$P" frame page-view 2>/dev/null))
    [[ ${#a[@]} == 4 && ${#b[@]} == 4 ]] || return 1
    (( a[0] >= b[0] && a[1] >= b[1] && a[0] + a[2] <= b[0] + b[2] && a[1] + a[3] <= b[1] + b[3] ))
}
frames() { echo "$1 $(frame "$1"), page-view $(frame page-view)"; }
not_front() { [[ "$(frontmost_pid)" != "$P" ]]; }
press_() { "$D" "$P" press "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------------------------------------------------
section "1. alert"

if ! relaunch "$(dialog_url 'kind=alert&msg=Hello+there&name=al&auto=300')"; then
    fail "launches"
    exit 1
fi
pass "launches"
expect "alert-shows-a-card" "no page-dialog; state '$(dlg_state)'" until_ 15 dlg
expect "the-app-stays-in-the-background" "frontmost pid $(frontmost_pid)" not_front
expect "title-names-the-origin" "title '$(read_ page-dialog-title)'" bash -c "[[ \$('$D' $P read page-dialog-title) == *127.0.0.1:$PORT*says* ]]"
expect "message-is-shown" "message '$(read_ page-dialog-message)'" is "Hello there" read_ page-dialog-message
expect "alert-has-ok" "no page-dialog-ok-button" has page-dialog-ok-button
expect "alert-has-no-cancel" "page-dialog-cancel-button shown" bash -c "! '$D' $P exists page-dialog-cancel-button"
expect "alert-has-no-field" "page-dialog-field shown" bash -c "! '$D' $P exists page-dialog-field"
expect "first-dialog-offers-no-block" "page-dialog-block-checkbox shown" bash -c "! '$D' $P exists page-dialog-block-checkbox"
expect "card-is-inside-the-page" "$(frames page-dialog)" inside page-dialog
expect "panel-says-alert-pending" "page-dialog-state '$(dlg_state)'" is "alert pending" dlg_state
expect "page-waits-for-the-answer" "answers: $(grep -c 'kind=answer' "$WORK/requests.log")" bash -c "! grep -q 'kind=answer&name=al&' '$WORK/requests.log'"
# The rest of the window keeps working. NB: Tabs of one origin share a WebContent process, whose event loop a dialog
#     pauses (as in Qt and other browsers), so the other tab is at another origin: localhost.
new_tab "$L/b.html"
expect "sidebar-works-while-a-dialog-is-up" "rows: $(row_titles)" until_ 10 bash -c "'$D' $P read-all tab-row | grep -q -x 'Page B'"
expect "another-tab-shows-no-card" "page-dialog shown over Page B" until_ 5 bash -c "[[ \$('$D' $P read tab-url) == '$L/b.html' ]] && ! '$D' $P exists page-dialog"
expect "panel-says-none-for-another-tab" "page-dialog-state '$(dlg_state)'" until_ 5 is none dlg_state
show_row "Dialog al"
expect "the-card-comes-back-with-its-tab" "no page-dialog" until_ 5 dlg
press_ page-dialog-ok-button
expect "ok-closes-the-card" "page-dialog still up" dlg_gone
expect "alert-answers-when-closed" "answer '$(answer al 1)'" until_ 5 is closed answer al 1
expect "panel-says-none-after" "page-dialog-state '$(dlg_state)'" until_ 5 is none dlg_state

# ---------------------------------------------------------------------------------------------------------------------
section "2. confirm"

submit "$(dialog_url 'kind=confirm&msg=Sure%3F&name=c1&auto=300')" >/dev/null 2>&1
expect "confirm-shows-a-card" "no page-dialog" until_ 10 dlg
expect "confirm-has-ok-and-cancel" "ok $(has page-dialog-ok-button && echo yes), cancel $(has page-dialog-cancel-button && echo yes)" \
    bash -c "'$D' $P exists page-dialog-ok-button && '$D' $P exists page-dialog-cancel-button"
expect "panel-says-confirm-pending" "page-dialog-state '$(dlg_state)'" is "confirm pending" dlg_state
press_ page-dialog-ok-button
expect "confirm-ok-answers-true" "answer '$(answer c1 1)'" until_ 5 is true answer c1 1
submit "$(dialog_url 'kind=confirm&msg=Sure%3F&name=c2&auto=300')" >/dev/null 2>&1
until_ 10 dlg
press_ page-dialog-cancel-button
expect "confirm-cancel-answers-false" "answer '$(answer c2 1)'" until_ 5 is false answer c2 1

# ---------------------------------------------------------------------------------------------------------------------
section "3. prompt"

submit "$(dialog_url 'kind=prompt&msg=Name%3F&def=abc&name=p1&auto=300')" >/dev/null 2>&1
expect "prompt-shows-a-field" "no page-dialog-field" until_ 10 has page-dialog-field
expect "the-field-holds-the-default" "field '$(read_ page-dialog-field)'" is abc read_ page-dialog-field
expect "the-field-has-focus" "focused: $("$D" "$P" focused page-dialog-field)" until_ 3 is yes "$D" "$P" focused page-dialog-field
expect "panel-says-prompt-pending" "page-dialog-state '$(dlg_state)'" is "prompt pending" dlg_state
"$D" "$P" type page-dialog-field "hello world" >/dev/null 2>&1
press_ page-dialog-ok-button
expect "prompt-ok-answers-the-text" "answer '$(answer p1 1)'" until_ 5 is "str:hello world" answer p1 1
submit "$(dialog_url 'kind=prompt&msg=Name%3F&def=abc&name=p2&auto=300')" >/dev/null 2>&1
until_ 10 has page-dialog-field
press_ page-dialog-ok-button
expect "prompt-ok-untouched-answers-the-default" "answer '$(answer p2 1)'" until_ 5 is "str:abc" answer p2 1
submit "$(dialog_url 'kind=prompt&msg=Name%3F&def=abc&name=p3&auto=300')" >/dev/null 2>&1
until_ 10 has page-dialog-field
press_ page-dialog-cancel-button
expect "prompt-cancel-answers-null" "answer '$(answer p3 1)'" until_ 5 is null answer p3 1
submit "$(dialog_url 'kind=prompt&msg=Name%3F&def=abc&name=p4&auto=300')" >/dev/null 2>&1
until_ 10 has page-dialog-field
"$D" "$P" type page-dialog-field "" >/dev/null 2>&1
press_ page-dialog-ok-button
expect "prompt-ok-empty-answers-an-empty-string" "answer '$(answer p4 1)'" until_ 5 is "str:" answer p4 1

# ---------------------------------------------------------------------------------------------------------------------
section "4. What a card shows"

submit "$(dialog_url 'kind=alert&name=mk&auto=300&msg=%3Cb%3Ebold%3C%2Fb%3E+%26amp%3B+%3Cimg+src%3Dx%3E')" >/dev/null 2>&1
until_ 10 dlg
expect "markup-shows-as-text" "message '$(read_ page-dialog-message)'" is "<b>bold</b> &amp; <img src=x>" read_ page-dialog-message
press_ page-dialog-ok-button; dlg_gone
long="$(python3 -I -c 'print("+".join(["word"] * 3000))')"
submit "$(dialog_url "kind=confirm&name=lg&auto=300&msg=$long")" >/dev/null 2>&1
until_ 10 dlg
expect "a-long-message-stays-inside-the-page" "$(frames page-dialog)" inside page-dialog
expect "its-buttons-stay-inside-the-page" "$(frames page-dialog-ok-button)" bash -c "$(declare -f inside); D='$D' P='$P'; inside page-dialog-ok-button && inside page-dialog-cancel-button"
press_ page-dialog-ok-button
expect "a-long-message-can-be-answered" "answer '$(answer lg 1)'" until_ 5 is true answer lg 1
submit "data:text/html,<title>Opaque</title><script>setTimeout(()=>alert('opaque'),300)</script>" >/dev/null 2>&1
until_ 10 dlg
expect "an-opaque-origin-says-this-page" "title '$(read_ page-dialog-title)'" is "This page says" read_ page-dialog-title
press_ page-dialog-ok-button; dlg_gone

# ---------------------------------------------------------------------------------------------------------------------
section "5. A dialog from a hidden tab waits"

new_tab "$(dialog_url 'kind=alert&name=h&auto=2500')"
until_ 10 bash -c "'$D' $P read-all tab-row | grep -q -x 'Dialog h'"
show_row "Page B"; until_ 5 is "$L/b.html" read_ tab-url
sleep 4
expect "a-hidden-tab-dialog-does-not-show" "page-dialog over Page B" bash -c "! '$D' $P exists page-dialog"
expect "its-row-says-a-dialog-waits" "row help '$(row_help 'Dialog h')'" bash -c "[[ \$('$D' $P nth tab-row \$('$D' $P read-all tab-row | grep -n -x 'Dialog h' | cut -d: -f1) help | tr A-Z a-z) == *'dialog waiting'* ]]"
expect "the-app-stays-in-the-background-for-a-hidden-dialog" "frontmost pid $(frontmost_pid)" not_front
show_row "Dialog h"
expect "showing-the-tab-shows-its-dialog" "no page-dialog" until_ 5 dlg
expect "the-row-stops-saying-so" "row help '$(row_help 'Dialog h')'" until_ 5 bash -c "[[ \$('$D' $P nth tab-row \$('$D' $P read-all tab-row | grep -n -x 'Dialog h' | cut -d: -f1) help | tr A-Z a-z) != *'dialog waiting'* ]]"
press_ page-dialog-ok-button
expect "the-waiting-dialog-answers" "answer '$(answer h 1)'" until_ 5 is closed answer h 1

# ---------------------------------------------------------------------------------------------------------------------
section "6. Two tabs, two dialogs"

new_tab "$(dialog_url 'kind=confirm&name=x1&auto=300')"; until_ 10 dlg
new_tab "$L/dialog.html?kind=confirm&name=x2&auto=300" # Another origin: see section 1.
expect "a-second-tab-gets-its-own-dialog" "no page-dialog in x2" until_ 10 bash -c "[[ \$('$D' $P read tab-title) == 'Dialog x2' ]] && '$D' $P exists page-dialog"
show_row "Dialog x1"; until_ 5 dlg
press_ page-dialog-ok-button
expect "answering-one-answers-only-it" "x1 '$(answer x1 1)', x2 '$(answer x2 1)'" until_ 5 bash -c "grep -q 'name=x1&i=1&v=true' '$WORK/requests.log' && ! grep -q 'kind=answer&name=x2&' '$WORK/requests.log'"
show_row "Dialog x2"
expect "the-other-dialog-is-still-up" "no page-dialog in x2" until_ 5 dlg
press_ page-dialog-cancel-button
expect "the-other-dialog-answers-its-own" "answer '$(answer x2 1)'" until_ 5 is false answer x2 1

# ---------------------------------------------------------------------------------------------------------------------
section "7. Blocking a page's dialogs"

submit "$(dialog_url 'kind=confirm&name=bl&n=3&auto=300')" >/dev/null 2>&1
until_ 10 dlg
expect "no-block-on-the-first-dialog" "page-dialog-block-checkbox shown" bash -c "! '$D' $P exists page-dialog-block-checkbox"
press_ page-dialog-ok-button
until_ 5 answered bl 1
expect "the-second-dialog-offers-a-block" "no page-dialog-block-checkbox" until_ 5 has page-dialog-block-checkbox
press_ page-dialog-block-checkbox; sleep 0.3
press_ page-dialog-ok-button
expect "the-dialog-with-the-block-still-answers" "answer '$(answer bl 2)'" until_ 5 is true answer bl 2
expect "a-blocked-dialog-answers-at-once" "answer '$(answer bl 3)', up for $(answer bl 3 ms) ms" until_ 5 bash -c "grep -q 'name=bl&i=3&v=false&ms=' '$WORK/requests.log'"
expect "a-blocked-dialog-is-quick" "up for $(answer bl 3 ms) ms" test "$(answer bl 3 ms)" -lt 300 2>/dev/null
expect "a-blocked-dialog-shows-nothing" "page-dialog up" bash -c "! '$D' $P exists page-dialog"
submit "$(dialog_url 'kind=alert&name=bl2&auto=300')" >/dev/null 2>&1
expect "a-navigation-lifts-the-block" "no page-dialog after a navigation" until_ 10 dlg
press_ page-dialog-ok-button; dlg_gone

# ---------------------------------------------------------------------------------------------------------------------
section "8. The browser navigating answers the dialog"

submit "$(dialog_url 'kind=alert&name=nav1&auto=300')" >/dev/null 2>&1
until_ 10 dlg
submit "$B/c.html" >/dev/null 2>&1
expect "typing-an-address-navigates" "url '$(read_ tab-url)'" until_ 10 is "$B/c.html" read_ tab-url
expect "typing-an-address-answers-the-alert" "answer '$(answer nav1 1)'" until_ 5 is closed answer nav1 1
expect "the-card-goes-with-the-page" "page-dialog up" dlg_gone
submit "$(dialog_url 'kind=confirm&name=nav2&auto=300')" >/dev/null 2>&1
until_ 10 dlg
press_ tab-back
expect "back-navigates" "url '$(read_ tab-url)'" until_ 10 is "$B/c.html" read_ tab-url
expect "back-answers-confirm-false" "answer '$(answer nav2 1)'" until_ 5 is false answer nav2 1
press_ tab-forward
until_ 10 bash -c "'$D' $P read tab-url | grep -q 'name=nav2'"
expect "forward-loads-the-page-again" "url '$(read_ tab-url)'" until_ 10 dlg
press_ page-dialog-ok-button; dlg_gone
submit "$(dialog_url 'kind=prompt&def=d&name=nav3&auto=300')" >/dev/null 2>&1
until_ 10 dlg
n_loads="$(grep -c 'name=nav3' "$WORK/requests.log")"
press_ tab-reload
expect "reload-answers-prompt-null" "answer '$(answer nav3 1)'" until_ 5 is null answer nav3 1
expect "reload-reloads" "loads with nav3: before $n_loads, now $(grep -c 'name=nav3' "$WORK/requests.log")" until_ 10 bash -c "[[ \$(grep -c '^/dialog.html?.*name=nav3' '$WORK/requests.log') -ge 2 ]]"
until_ 10 dlg; press_ page-dialog-ok-button; dlg_gone

# ---------------------------------------------------------------------------------------------------------------------
section "9. A dialog moves with its tab, and closes with it"

new_tab "$(dialog_url 'kind=alert&name=mv&auto=300')"
until_ 10 dlg
row_act "Dialog mv" "Move to New Window"
expect "the-card-moves-with-its-tab" "windows: $("$D" "$P" window-titles | paste -sd '|' -)" until_ 10 bash -c "AXDRIVER_WINDOW='Dialog mv' '$D' $P exists page-dialog"
expect "a-moved-dialog-is-still-waiting" "answer '$(answer mv 1)'" bash -c "! grep -q 'kind=answer&name=mv&' '$WORK/requests.log'"
AXDRIVER_WINDOW='Dialog mv' "$D" "$P" press page-dialog-ok-button >/dev/null 2>&1
expect "a-moved-dialog-answers" "answer '$(answer mv 1)'" until_ 5 is closed answer mv 1
AXDRIVER_WINDOW='Dialog mv' "$D" "$P" close-window >/dev/null 2>&1
until_ 5 is 1 "$D" "$P" windows
new_tab "$(dialog_url 'kind=alert&name=cl&auto=300')"
until_ 10 dlg
n_rows="$(rows)"
row_act "Dialog cl" "Close Tab"
expect "a-tab-with-a-dialog-closes" "rows: $(row_titles)" until_ 5 is "$((n_rows - 1))" rows
expect "the-app-lives-on" "pid $P gone" kill -0 "$P"
new_tab "$(dialog_url 'kind=confirm&name=q&auto=300')"
until_ 10 dlg
"$D" "$P" quit >/dev/null 2>&1
expect "the-app-quits-with-a-dialog-up" "pid $P still running 10 s after quitting" until_ 10 bash -c "! kill -0 $P 2>/dev/null"
quit_

# ---------------------------------------------------------------------------------------------------------------------
section "10. Keys, beforeunload, selects, dates, files, colors (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    front() { "$X" activate "$P" 2>/dev/null; until_ 10 is "$P" "$X" frontmost; }
    # css <x> <y>: a point in the page, in CSS pixels (the screens here have a scale of 1), as screen points.
    css() { local x y w h; read -r x y w h <<<"$(frame page-view)"; echo $((x + $1)) $((y + $2)); }
    # With TRACE_ROWS=1: the rows after each step, to find the one after which rows go stale.
    trace_rows() {
        [[ -n "${TRACE_ROWS:-}" ]] || return 0
        echo "       [rows after $1] count $("$D" "$P" count tab-row 2>/dev/null): $("$D" "$P" read-all tab-row 2>/dev/null | paste -sd '|' -)"
        local n
        n="$("$D" "$P" read-all tab-row 2>/dev/null | grep -n -x '' | head -1 | cut -d: -f1)"
        if [[ -n "$n" && -z "${TRACED_DEAD:-}" ]]; then
            TRACED_DEAD=1
            echo "       [empty row $n] attrs: $("$D" "$P" nth tab-row "$n" attrs 2>&1 | tr '\t\n' '=;' | head -c 1200)"
            echo "       [empty row $n] frame $("$D" "$P" nth tab-row "$n" frame 2>&1); window $("$D" "$P" window-frame); windows $("$D" "$P" windows); frontmost $("$X" frontmost)"
        fi
        return 0
    }
    page_h() { local x y w h; read -r x y w h <<<"$(frame page-view)"; echo "$h"; }
    click_css() { "$X" click "$P" $(css "$1" "$2"); }
    dropdown() { has select-dropdown; }
    dropdown_gone() { until_ 5 bash -c "! '$D' $P exists select-dropdown"; }
    picker_gone() { until_ 5 bash -c "! '$D' $P exists date-picker"; }
    cg_count() { "$D" "$P" cg-windows 2>/dev/null | grep -c .; }

    # NB: A fresh profile: the sections above leave tabs whose dialogs, restored, would pause 127.0.0.1's process.
    rm -rf "$PROFILE"
    relaunch "$B/a.html"
    trace_rows "step 1"
    front || fail "app-comes-to-the-front" "frontmost is $("$X" frontmost)"
    # Keys in JS dialogs.
    submit "$(dialog_url 'kind=confirm&name=k1')" >/dev/null 2>&1; until_ 10 is "Dialog k1" read_ tab-title
    trace_rows "step 2"
    click_css 300 300
    trace_rows "step 3"
    expect "a-click-in-the-page-can-ask" "no page-dialog" until_ 5 dlg
    trace_rows "step 4"
    "$X" key "$P" return
    trace_rows "step 5"
    expect "return-is-ok" "answer '$(answer k1 1)'" until_ 5 is true answer k1 1
    trace_rows "step 6"
    click_css 300 300; until_ 5 dlg
    trace_rows "step 7"
    "$X" key "$P" escape
    trace_rows "step 8"
    expect "escape-is-cancel" "answers: $(grep 'name=k1' "$WORK/requests.log" | tail -1)" until_ 5 bash -c "grep 'name=k1&' '$WORK/requests.log' | tail -1 | grep -q 'v=false'"
    trace_rows "step 9"
    submit "$(dialog_url 'kind=alert&name=k2')" >/dev/null 2>&1; until_ 10 is "Dialog k2" read_ tab-title
    trace_rows "step 10"
    click_css 300 300; until_ 5 dlg
    trace_rows "step 11"
    "$X" key "$P" escape
    trace_rows "step 12"
    expect "escape-closes-an-alert" "answer '$(answer k2 1)'" until_ 5 is closed answer k2 1
    trace_rows "step 13"
    submit "$(dialog_url 'kind=prompt&def=default&name=k3')" >/dev/null 2>&1; until_ 10 is "Dialog k3" read_ tab-title
    trace_rows "step 14"
    click_css 300 300; until_ 5 has page-dialog-field
    trace_rows "step 15"
    sleep 0.3
    "$X" type "$P" "typed"; "$X" key "$P" return
    expect "typing-replaces-the-selected-default" "answer '$(answer k3 1)'" until_ 5 is "str:typed" answer k3 1
    trace_rows "step 16"
    # beforeunload in the card.
    submit "$B/beforeunload.html" >/dev/null 2>&1; until_ 10 is "Leave?" read_ tab-title
    trace_rows "step 17"
    click_css 300 300; sleep 0.3
    trace_rows "step 18"
    n_rows="$(rows)"
    "$X" key "$P" w cmd
    trace_rows "step 19"
    expect "beforeunload-asks-in-the-card" "no leave-page-button" until_ 5 has leave-page-button
    trace_rows "step 20"
    expect "the-leave-card-is-inside-the-page" "$(frames leave-page-button)" bash -c "$(declare -f inside); D='$D' P='$P'; inside leave-page-button && inside stay-on-page-button"
    trace_rows "step 21"
    expect "panel-says-beforeunload-pending" "page-dialog-state '$(dlg_state)'" is "beforeunload pending" dlg_state
    trace_rows "step 22"
    press_ stay-on-page-button
    trace_rows "step 23"
    expect "stay-keeps-the-tab" "rows: $(row_titles)" until_ 3 bash -c "[[ \$('$D' $P count tab-row) == $n_rows ]] && ! '$D' $P exists leave-page-button"
    trace_rows "step 24"
    "$X" key "$P" w cmd; until_ 5 has leave-page-button
    trace_rows "step 25"
    press_ leave-page-button
    trace_rows "step 26"
    expect "leave-closes-the-tab" "rows: $(row_titles)" until_ 5 is "$((n_rows - 1))" rows
    trace_rows "step 27"
    # <select>. (The dialogs above ran in the first tab, which Leave closed: open a tab to switch to.)
    new_tab "$B/a.html"; until_ 10 is "Page A" read_ tab-title
    trace_rows "step 28"
    new_tab "$B/select.html"; until_ 10 is "Select" read_ tab-title
    trace_rows "step 29"
    click_css 120 35
    trace_rows "step 30"
    expect "a-select-opens-a-dropdown" "no select-dropdown" until_ 5 dropdown
    trace_rows "step 31"
    expect "the-dropdown-lists-the-options" "options: $("$D" "$P" read-all select-option | paste -sd '|' -)" is "Apple|Banana|Cherry|Daikon" bash -c "'$D' $P read-all select-option | paste -sd '|' -"
    trace_rows "step 32"
    expect "the-dropdown-shows-the-groups" "groups: $("$D" "$P" read-all select-group | paste -sd '|' -)" is "Fruit|Veg" bash -c "'$D' $P read-all select-group | paste -sd '|' -"
    trace_rows "step 33"
    expect "the-current-option-is-selected" "selected: '$("$D" "$P" selected select-option)'" is 1 "$D" "$P" selected select-option
    trace_rows "step 34"
    expect "a-disabled-option-is-disabled" "Banana enabled: $("$D" "$P" nth select-option 2 enabled)" is no "$D" "$P" nth select-option 2 enabled
    trace_rows "step 35"
    expect "the-dropdown-is-inside-the-page" "$(frames select-dropdown)" inside select-dropdown
    trace_rows "step 36"
    read -r _ _ dw _ <<<"$(frame select-dropdown)"
    expect "the-dropdown-is-at-least-as-wide-as-the-select" "width ${dw:-?}, select 200" test "${dw:-0}" -ge 198
    trace_rows "step 37"
    "$D" "$P" nth select-option 3 press >/dev/null 2>&1
    expect "pressing-an-option-picks-it" "changes: $(events_of change top | paste -sd ' ' -)" until_ 5 is cherry bash -c "$(declare -f events_of); WORK='$WORK'; events_of change top | tail -1"
    trace_rows "step 38"
    expect "picking-closes-the-dropdown" "dropdown still up" dropdown_gone
    trace_rows "step 39"
    click_css 120 35; until_ 5 dropdown
    trace_rows "step 40"
    expect "the-new-value-is-selected" "selected: '$("$D" "$P" selected select-option)'" is 3 "$D" "$P" selected select-option
    trace_rows "step 41"
    "$X" key "$P" down; "$X" key "$P" return
    trace_rows "step 42"
    expect "down-and-return-pick-the-next" "changes: $(events_of change top | paste -sd ' ' -)" until_ 5 is daikon bash -c "$(declare -f events_of); WORK='$WORK'; events_of change top | tail -1"
    trace_rows "step 43"
    n_ch="$(count_events change top)"
    click_css 120 35; until_ 5 dropdown
    trace_rows "step 44"
    "$X" key "$P" up; "$X" key "$P" escape
    trace_rows "step 45"
    expect "escape-closes-without-a-change" "changes: $(count_events change top), were $n_ch" bash -c "sleep 1; [[ \$(grep -c '^/event?kind=change&id=top&' '$WORK/requests.log') == $n_ch ]] && ! '$D' $P exists select-dropdown"
    trace_rows "step 46"
    click_css 120 35; until_ 5 dropdown
    trace_rows "step 47"
    click_css 600 400
    trace_rows "step 48"
    expect "a-click-outside-closes-without-a-change" "changes: $(count_events change top), were $n_ch" bash -c "sleep 1; [[ \$(grep -c '^/event?kind=change&id=top&' '$WORK/requests.log') == $n_ch ]] && ! '$D' $P exists select-dropdown"
    trace_rows "step 49"
    click_css 120 95; until_ 5 dropdown
    trace_rows "step 50"
    expect "a-huge-select-dropdown-stays-inside-the-page" "$(frames select-dropdown)" inside select-dropdown
    trace_rows "step 51"
    "$X" key "$P" escape; dropdown_gone
    trace_rows "step 52"
    click_css 120 $(( $(page_h) - 19 )); until_ 5 dropdown
    trace_rows "step 53"
    expect "a-dropdown-at-the-bottom-stays-inside-the-page" "$(frames select-dropdown)" inside select-dropdown
    trace_rows "step 54"
    "$X" key "$P" escape; dropdown_gone
    trace_rows "step 55"
    # The page takes its select away while the dropdown is open (upstream's did_close_select_dropdown, merged
    # 2026-12-12): the dropdown goes with nothing chosen, and the next select still opens.
    load_ "$B/select.html?remove" "Select remove"; sleep 0.5
    n_ch="$(count_events change top)"
    click_css 120 35
    if until_ 5 dropdown; then
        expect "a-removed-selects-dropdown-goes" "dropdown still up 6 s after the press (the page removes its select after 1.5 s); log: $(read_ dropdown-log)" until_ 6 bash -c "! '$D' $P exists select-dropdown"
        expect "and-nothing-was-chosen" "changes: $(count_events change top), were $n_ch" test "$(count_events change top)" == "$n_ch"
        expect "the-app-lives-through-it" "pid $P ended" kill -0 "$P"
        click_css 120 95
        expect "another-select-still-opens-after-that" "no select-dropdown; log: $(read_ dropdown-log)" until_ 5 dropdown
        "$X" key "$P" escape; dropdown_gone
    else
        fail "the-select-opens-before-its-removal" "no select-dropdown; title '$(read_ tab-title)'"
    fi
    # The page adds an option while the dropdown is open: the list shows it in place, and it can be picked.
    load_ "$B/select.html?grow" "Select grow"; sleep 0.5
    click_css 120 35
    if until_ 5 dropdown; then
        expect "an-option-added-while-open-shows-in-the-dropdown" "options: $("$D" "$P" read-all select-option | paste -sd '|' -); log: $(read_ dropdown-log)" until_ 6 bash -c "'$D' $P read-all select-option | grep -q -x Eggplant"
        expect "the-dropdown-stayed-open-for-it" "no select-dropdown; log: $(read_ dropdown-log)" dropdown
        egg="$("$D" "$P" read-all select-option | grep -n -x Eggplant | cut -d: -f1)"
        "$D" "$P" nth select-option "${egg:-5}" press >/dev/null 2>&1
        expect "the-added-option-can-be-picked" "changes: $(events_of change top | paste -sd ' ' -)" until_ 5 is eggplant bash -c "$(declare -f events_of); WORK='$WORK'; events_of change top | tail -1"
        expect "picking-it-closes-the-dropdown" "dropdown still up" dropdown_gone
    else
        fail "the-select-opens-before-it-grows" "no select-dropdown; title '$(read_ tab-title)'"
    fi
    # A text field with a <datalist>: Spinne has no list for its suggestions and declines them (8bb3b75288), so typing
    # must go on as in any field, with no select menu in its way, and a real select must still open afterwards.
    load_ "$B/datalist.html" "datalist []"; sleep 0.5
    click_css 120 35
    "$X" type "$P" "ap" 2>/dev/null
    expect "typing-goes-into-a-field-with-suggestions" "title '$(read_ tab-title)'" until_ 4 is "datalist [ap]" read_ tab-title
    sleep 1
    expect "its-suggestions-open-no-select-menu" "a select-dropdown is up: $("$D" "$P" read-all select-option | paste -sd '|' -)" dropdown_gone
    "$X" type "$P" "ri" 2>/dev/null
    expect "and-typing-goes-on-after-them" "title '$(read_ tab-title)'" until_ 4 is "datalist [apri]" read_ tab-title
    load_ "$B/select.html" "Select"; sleep 0.5
    click_css 120 35
    expect "a-select-still-opens-after-a-field-with-suggestions" "no select-dropdown; log: $(read_ dropdown-log)" until_ 5 dropdown
    "$D" "$P" nth select-option 1 press >/dev/null 2>&1; until_ 3 dropdown_gone
    load_ "$B/select.html" "Select"; sleep 0.5
    if ! "$D" "$P" read-all tab-row | grep -q -x 'Page A'; then
        echo "       rows read: '$(row_titles)'; pointer at $("$X" cursor-position 2>/dev/null)"
        echo "       tab-row 2 attributes: $("$D" "$P" nth tab-row 2 attrs | tr '\t\n' '=;' | head -c 1500)"
        echo "       tab-row 2 actions: $("$D" "$P" nth tab-row 2 actions | tr '\n' ';')"
    fi
    expect "unselected-rows-keep-their-names" "rows: $(row_titles)" until_ 5 bash -c "'$D' $P read-all tab-row | grep -q -x 'Page A'"
    trace_rows "step 56"
    a_row="$(( $(rows) - 1 ))" # Page A, opened just before Select. NB: By place, in case its name reads empty.
    click_css 120 35; until_ 5 dropdown
    echo "       before switching: $(read_ dropdown-log); url $(read_ tab-url); rows $(row_titles); Page A at row $a_row"
    "$X" key "$P" "$a_row" cmd; sleep 0.5 # ⌘<n>, as a person would: rows can read dead to AX here (see unselected-rows-keep-their-names).
    echo "       after switching: $(read_ dropdown-log); url $(read_ tab-url)"
    expect "switching-tabs-closes-the-dropdown" "dropdown still up" dropdown_gone
    "$X" key "$P" "$(( a_row + 1 ))" cmd; sleep 0.5
    expect "the-dropdown-does-not-come-back" "dropdown up again" bash -c "! '$D' $P exists select-dropdown"
    # Whatever the checks above left, no dropdown is up from here on.
    "$X" key "$P" escape; sleep 0.3; dropdown && { click_css 600 400; sleep 0.3; }
    # Dates and times.
    submit "$B/date.html" >/dev/null 2>&1; until_ 10 is "Dates" read_ tab-title
    click_css 207 35 # NB: The picker icon at the field's right end opens it; a click on the text edits a part.
    expect "a-date-input-opens-a-picker" "no date-picker; picker-requests: $(read_ picker-requests)" until_ 5 has date-picker
    expect "the-picker-is-inside-the-page" "$(frames date-picker)" inside date-picker
    expect "the-picker-holds-the-value" "field '$(read_ date-picker-field)'" is 2026-12-08 read_ date-picker-field
    "$D" "$P" type date-picker-field 2026-12-25 >/dev/null 2>&1; press_ date-picker-ok-button
    expect "ok-sets-the-date" "changes: $(events_of change d | paste -sd ' ' -)" until_ 5 is 2026-12-25 bash -c "$(declare -f events_of); WORK='$WORK'; events_of change d | tail -1"
    expect "ok-closes-the-picker" "picker still up" picker_gone
    click_css 207 35; until_ 5 has date-picker
    "$D" "$P" type date-picker-field 2027-01-05 >/dev/null 2>&1; press_ date-picker-ok-button; sleep 0.5
    expect "a-date-past-max-is-refused" "picker closed; changes: $(events_of change d | paste -sd ' ' -)" bash -c "'$D' $P exists date-picker && [[ \$(grep -c '^/event?kind=change&id=d&' '$WORK/requests.log') == 1 ]]"
    "$D" "$P" type date-picker-field "not a date" >/dev/null 2>&1; press_ date-picker-ok-button; sleep 0.5
    expect "a-bad-date-is-refused" "picker closed" has date-picker
    press_ date-picker-cancel-button
    expect "cancel-keeps-the-date" "changes: $(events_of change d | paste -sd ' ' -)" bash -c "sleep 0.5; ! '$D' $P exists date-picker && [[ \$(grep -c '^/event?kind=change&id=d&' '$WORK/requests.log') == 1 ]]"
    click_css 207 35; until_ 5 has date-picker
    press_ date-picker-clear-button
    expect "clear-empties-the-date" "changes: $(events_of change d | paste -sd ' ' -)" until_ 5 is "" bash -c "$(declare -f events_of); WORK='$WORK'; [[ \$(events_of change d | wc -l) -ge 2 ]] && events_of change d | tail -1"
    click_css 207 85; until_ 5 has date-picker
    expect "a-time-picker-holds-the-time" "field '$(read_ date-picker-field)'" is 13:45 read_ date-picker-field
    "$D" "$P" focus date-picker-field >/dev/null 2>&1; "$D" "$P" type date-picker-field 09:30 >/dev/null 2>&1; "$X" key "$P" return
    expect "return-sets-the-time" "changes: $(events_of change t | paste -sd ' ' -)" until_ 5 is 09:30 bash -c "$(declare -f events_of); WORK='$WORK'; events_of change t | tail -1"
    click_css 207 135; until_ 5 has date-picker
    expect "a-datetime-picker-holds-both" "field '$(read_ date-picker-field)'" is 2026-12-08T13:45 read_ date-picker-field
    "$X" key "$P" escape
    expect "escape-closes-without-a-change" "changes: $(count_events change dt)" bash -c "sleep 0.5; ! '$D' $P exists date-picker && [[ \$(grep -c '^/event?kind=change&id=dt&' '$WORK/requests.log') == 0 ]]"
    click_css 207 185; until_ 5 has date-picker
    expect "a-month-picker-holds-the-month" "field '$(read_ date-picker-field)'" is 2026-12 read_ date-picker-field
    "$X" key "$P" escape; picker_gone
    click_css 207 235; until_ 5 has date-picker
    expect "a-week-picker-holds-the-week" "field '$(read_ date-picker-field)'" is 2026-W50 read_ date-picker-field
    "$X" key "$P" escape; picker_gone
    # The real file panel: it opens over the window, and Escape cancels it.
    submit "$B/file.html" >/dev/null 2>&1; until_ 10 is "Files" read_ tab-title
    w_before="$(cg_count)"
    click_css 170 40
    expect "a-file-input-opens-a-panel" "windows on screen: $(cg_count), were $w_before; picker-requests: $(read_ picker-requests)" until_ 5 bash -c "[[ \$('$D' $P cg-windows | grep -c .) -gt $w_before ]]"
    sleep 1.5 # The panel takes the keyboard a moment after it shows; a key sent at once goes to the window.
    "$X" key "$P" escape
    expect "escape-cancels-the-panel" "windows on screen: $(cg_count), were $w_before" until_ 5 is "$w_before" cg_count
    expect "a-cancelled-panel-picks-nothing" "changes: $(events_of change f | paste -sd ' ' -)" bash -c "sleep 0.5; [[ \$(grep -c '^/event?kind=change&id=f&' '$WORK/requests.log') == 0 ]]"
    # The real color panel opens.
    submit "$B/color.html" >/dev/null 2>&1; until_ 10 is "Color" read_ tab-title
    w_before="$(cg_count)"
    click_css 70 40
    expect "a-color-input-opens-the-color-panel" "on screen: $("$D" "$P" cg-windows | tr '\n' ';')" until_ 5 bash -c "[[ \$('$D' $P cg-windows | grep -c .) -gt $w_before ]]"
    quit_
    # The test hooks answer without a panel.
    printf 'png' >"$WORK/picked.png"
    relaunch -LadybirdFilePickerAnswer "$WORK/picked.png" "$B/file.html"
    front; until_ 10 is "Files" read_ tab-title
    click_css 170 40
    expect "the-file-hook-picks-the-file" "changes: $(events_of change f | paste -sd ' ' -)" until_ 5 is picked.png bash -c "$(declare -f events_of); WORK='$WORK'; events_of change f | tail -1"
    quit_
    relaunch -LadybirdFilePickerAnswer cancel "$B/file.html"
    front; until_ 10 is "Files" read_ tab-title
    click_css 170 100
    expect "the-file-hook-can-cancel" "changes: $(count_events change fm), cancels: $(count_events cancel fm)" bash -c "sleep 1.5; [[ \$(grep -c '^/event?kind=change&id=fm&' '$WORK/requests.log') == 0 ]]"
    quit_
    relaunch -LadybirdColorPickerAnswer '#ff0000' "$B/color.html"
    front; until_ 10 is "Color" read_ tab-title
    click_css 70 40
    expect "the-color-hook-sets-the-color" "inputs: $(events_of input c | paste -sd ' ' -), changes: $(events_of change c | paste -sd ' ' -)" until_ 5 is "#ff0000" bash -c "$(declare -f events_of); WORK='$WORK'; events_of change c | tail -1"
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
