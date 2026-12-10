#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-31 (bookmarks, with Qt's BookmarkStore): a new profile starts with Qt's three
# Ladybird bookmarks; the address field's star and ⌘D open the editor with the page's name and address; Done saves to
# Bookmarks.json and the star says so; Cancel saves nothing; editing renames and Remove deletes; the Bookmarks menu
# lists them and opens them; the address field suggests them; they survive a relaunch; about:bookmarks loads; quitting
# works with the editor open. The builder must not edit this file. If a check is wrong, message the tester.
#
# Sections 1-3 and 5 work through accessibility in the background. Section 4 takes over the mouse and keyboard and
# runs only with FOCUS_OK=1, given the user's OK.
#
# Not tested: folders and moving (they need about:bookmarks' page content, which AX can't read), import and export,
# and bookmarks-button's pop-up menu.
#
# Usage: Tests/SwiftUIFrontend/lad31_bookmarks.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad31-tests.XXXXXX")"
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

echo "LAD-31 acceptance suite"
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
bjson() { find "$PROFILE" -name Bookmarks.json 2>/dev/null | head -1; }
# The bookmarks, one "title|url" line each (folders as "title/"), from the store on disk.
marks() {
    local f; f="$(bjson)"; [[ -n "$f" ]] || return 1
    python3 -I -c '
import json, sys
def walk(items, depth):
    for i in items:
        if i.get("type") == "folder": print("  " * depth + i.get("title", "") + "/"); walk(i.get("items", i.get("children", [])), depth + 1)
        else: print("  " * depth + i.get("title", "") + "|" + i.get("url", ""))
walk(json.load(open(sys.argv[1])).get("items", []), 0)' "$f"
}
marked() { marks | grep -q -x -F -- "$1"; }
not_marked() { ! marks | grep -q -F -- "$1"; }
star_help() { "$D" "$P" help bookmark-star 2>/dev/null; }
star_value() { "$D" "$P" nth bookmark-star 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'; }
editor() { read_ bookmark-editor; }
editor_up() { has bookmark-editor; }
editor_gone() { ! has bookmark-editor; }
menus() { "$D" "$P" menu-items '*' 2>/dev/null >"$WORK/menus.txt"; }
in_menu() { menus; awk -F '\t' -v t="$1" '$1 == "Bookmarks" && $2 == t { f = 1 } END { exit !f }' "$WORK/menus.txt"; }
sugg_has() { "$D" "$P" labels address-suggestion 2>/dev/null | grep -q -x -F -- "$1"; }
url_is() { [[ "$(read_ tab-url)" == "$1" ]]; }

section "1. A new profile"

relaunch "$B/w/zebra.html" || fail "app-starts"
wait_for 15 tab-title "Zebra page" || fail "first-page-loads" "$(show)"
sleep 1
expect "the-store-starts-with-qts-bookmarks" "bookmarks: $(marks | paste -sd ';' -)" bash -c "[[ \"\$0\" == *'Ladybird|https://ladybird.org/'* && \"\$0\" == *'Ladybird GitHub|'* && \"\$0\" == *'Ladybird Discord|'* ]]" "$(marks)"
menus
expect "menu-has-bookmark-this-page" "$(awk -F '\t' '$1 == "Bookmarks"' "$WORK/menus.txt" | head -3 | tr '\t\n' ' ;')" \
    bash -c "awk -F '\t' '\$1 == \"Bookmarks\" && \$2 == \"Bookmark This Page…\" && \$3 == \"⌘D\"' '$WORK/menus.txt' | grep -q ."
expect "menu-has-show-all-bookmarks" "$(awk -F '\t' '$1 == "Bookmarks" && $2 ~ /Show All/' "$WORK/menus.txt" | tr '\t' ' ')" \
    bash -c "awk -F '\t' '\$1 == \"Bookmarks\" && \$2 == \"Show All Bookmarks\" && \$3 == \"⌥⌘B\"' '$WORK/menus.txt' | grep -q ."
expect "menu-lists-the-bookmarks" "Bookmarks menu: $(awk -F '\t' '$1 == "Bookmarks" { print $2 }' "$WORK/menus.txt" | paste -sd ';' -)" in_menu "Ladybird GitHub"
expect "the-star-is-in-the-field" "no bookmark-star" has bookmark-star
expect "the-star-offers-to-bookmark" "help '$(star_help)', value '$(star_value)'" bash -c "[[ \$0 == 'Bookmark This Page' ]]" "$(star_help)"
# LAD-66: the foot's bookmarks button became the Space menu's Bookmarks submenu, with an AX action for VoiceOver.
expect "the-space-menu-offers-bookmarks" "actions: $("$D" "$P" nth space-button "$("$D" "$P" selected space-button 2>/dev/null | awk '{print $1}')" actions 2>/dev/null | paste -sd ';' -)" bash -c "'$D' $P nth space-button \$('$D' $P selected space-button | awk '{print \$1}') actions | grep -q 'Show All Bookmarks'"

section "2. Adding, cancelling, editing, removing"

"$D" "$P" press bookmark-star >/dev/null 2>&1
expect "the-star-opens-the-editor" "no bookmark-editor" until_ 3 editor_up
expect "it-says-add-bookmark" "heading '$(editor)'" is "Add Bookmark" editor
expect "the-name-is-the-pages-title" "name '$(read_ bookmark-name-field)'" is "Zebra page" read_ bookmark-name-field
expect "the-address-is-the-pages" "url '$(read_ bookmark-url-field)'" is "$B/w/zebra.html" read_ bookmark-url-field
expect "the-folder-is-the-top-level" "folder '$(read_ bookmark-folder-picker)'" is "Bookmarks" read_ bookmark-folder-picker
expect "no-remove-while-adding" "bookmark-remove-button is there" bash -c "! '$D' $P exists bookmark-remove-button"
"$D" "$P" type bookmark-name-field "My Zebra" >/dev/null 2>&1; sleep 0.3
"$D" "$P" press bookmark-done-button >/dev/null 2>&1
expect "done-closes-the-editor" "bookmark-editor still up" until_ 3 editor_gone
expect "done-saves-the-bookmark" "bookmarks: $(marks | paste -sd ';' -)" until_ 3 marked "My Zebra|$B/w/zebra.html"
expect "the-star-says-bookmarked" "help '$(star_help)', value '$(star_value)'" until_ 3 bash -c "[[ \$('$D' $P help bookmark-star) == 'Edit Bookmark' ]]"
expect "the-star-value-is-bookmarked" "value '$(star_value)'" is "bookmarked" star_value
expect "the-menu-lists-the-new-bookmark" "Bookmarks menu: $(awk -F '\t' '$1 == "Bookmarks" { print $2 }' "$WORK/menus.txt" | paste -sd ';' -)" in_menu "My Zebra"

load_ "$B/w/apple.html" "Apple page"
expect "another-page-is-not-bookmarked" "help '$(star_help)'" until_ 3 is "Bookmark This Page" star_help
"$D" "$P" press bookmark-star >/dev/null 2>&1; until_ 3 editor_up
"$D" "$P" type bookmark-name-field "Nope" >/dev/null 2>&1
"$D" "$P" press bookmark-cancel-button >/dev/null 2>&1
expect "cancel-closes-the-editor" "bookmark-editor still up" until_ 3 editor_gone
sleep 0.5
expect "cancel-saves-nothing" "bookmarks: $(marks | paste -sd ';' -)" not_marked "apple.html"

load_ "$B/w/zebra.html" "Zebra page"
until_ 3 is "Edit Bookmark" star_help
"$D" "$P" press bookmark-star >/dev/null 2>&1; until_ 3 editor_up
expect "editing-says-edit-bookmark" "heading '$(editor)'" is "Edit Bookmark" editor
expect "editing-shows-the-saved-name" "name '$(read_ bookmark-name-field)'" is "My Zebra" read_ bookmark-name-field
"$D" "$P" type bookmark-name-field "Zebra renamed" >/dev/null 2>&1
"$D" "$P" press bookmark-done-button >/dev/null 2>&1
expect "editing-renames" "bookmarks: $(marks | paste -sd ';' -)" until_ 3 bash -c "grep -q -x -F 'Zebra renamed|$B/w/zebra.html' <<<\"\$0\"" "$(marks)"
expect "renaming-does-not-duplicate" "zebra bookmarks: $(marks | grep -c zebra.html)" test "$(marks | grep -c zebra.html)" -eq 1

"$D" "$P" press bookmark-star >/dev/null 2>&1; until_ 3 editor_up
expect "the-remove-button-is-there-while-editing" "no bookmark-remove-button" has bookmark-remove-button
"$D" "$P" press bookmark-remove-button >/dev/null 2>&1
expect "remove-deletes-the-bookmark" "bookmarks: $(marks | paste -sd ';' -)" until_ 3 not_marked "zebra.html"
expect "the-star-is-unmarked-after-remove" "help '$(star_help)'" until_ 3 is "Bookmark This Page" star_help
expect "remove-closes-the-editor" "bookmark-editor still up" until_ 3 editor_gone

section "3. Using bookmarks"

load_ "$B/w/zebra.html" "Zebra page"
"$D" "$P" press bookmark-star >/dev/null 2>&1; until_ 3 editor_up
"$D" "$P" press bookmark-done-button >/dev/null 2>&1; until_ 3 editor_gone
until_ 3 marked "Zebra page|$B/w/zebra.html"
load_ "$B/w/apple.html" "Apple page"
"$D" "$P" menu Bookmarks "Zebra page" >/dev/null 2>&1
expect "a-menu-bookmark-opens-its-page" "$(show)" wait_for 10 tab-title "Zebra page"
"$D" "$P" type address-field "ladybird gi" >/dev/null 2>&1
expect "the-field-suggests-a-bookmark" "rows: $("$D" "$P" labels address-suggestion | paste -sd '|' -)" until_ 5 sugg_has "Ladybird GitHub"
leave_field
load_ "about:bookmarks" "" >/dev/null 2>&1; sleep 1.5
expect "about-bookmarks-loads" "$(show)" bash -c "[[ \$('$D' $P read tab-url) == about:bookmarks && \$('$D' $P read tab-state) == *idle* ]]"
expect "about-bookmarks-is-handled" "unhandled: $("$D" "$P" help hub-unhandled-messages)" bash -c "! '$D' $P help hub-unhandled-messages | grep -q -E 'web_ui_|bookmark'"

section "4. Keys and the menu (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    front() { "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done; return 1; }
    front || fail "app-comes-to-the-front"
    k() { "$X" key "$P" "$@"; sleep 0.5; }
    load_ "$B/w/giraffe.html" "Giraffe page"
    menus
    expect "the-menu-item-offers-to-bookmark" "$(awk -F '\t' '$1 == "Bookmarks"' "$WORK/menus.txt" | head -1 | tr '\t' ' ')" in_menu "Bookmark This Page…"
    k d cmd
    expect "command-d-opens-the-editor" "no bookmark-editor" until_ 3 editor_up
    expect "the-name-field-takes-the-keyboard" "focused: $("$D" "$P" focused bookmark-name-field)" until_ 2 is yes "$D" "$P" focused bookmark-name-field
    k a cmd; "$X" type "$P" "Typed name"; sleep 0.3
    k return
    expect "return-saves" "bookmarks: $(marks | paste -sd ';' -)" until_ 3 marked "Typed name|$B/w/giraffe.html"
    expect "return-closes-the-editor" "bookmark-editor still up" until_ 3 editor_gone
    menus
    expect "the-menu-item-says-edit" "$(awk -F '\t' '$1 == "Bookmarks"' "$WORK/menus.txt" | head -1 | tr '\t' ' ')" in_menu "Edit Bookmark…"
    "$D" "$P" menu Bookmarks "Edit Bookmark…" >/dev/null 2>&1
    expect "the-menu-item-opens-the-editor" "no bookmark-editor" until_ 3 editor_up
    expect "it-edits-the-bookmark" "heading '$(editor)'" is "Edit Bookmark" editor
    k escape
    expect "escape-closes-the-editor" "bookmark-editor still up" until_ 3 editor_gone
    expect "escape-saves-nothing" "bookmarks: $(marks | paste -sd ';' -)" marked "Typed name|$B/w/giraffe.html"
    k d cmd; until_ 3 editor_up
    read -r wx wy ww wh <<<"$("$D" "$P" window-frame)"
    "$X" click "$P" $((wx + 30)) $((wy + wh - 30)); sleep 0.5
    expect "a-click-outside-closes-the-editor" "bookmark-editor still up" until_ 3 editor_gone
    k b cmd,opt
    # LAD-76: ⌥⌘B shows Spinne's Bookmarks in a tab of the browser window, which lists the bookmarks.
    expect "option-command-b-shows-all-bookmarks" "window '$("$D" "$P" window-title)'; windows: $("$D" "$P" window-titles | paste -sd '|' -)" until_ 5 has native-page-bookmarks
    expect "the-page-lists-them" "rows: $("$D" "$P" labels bookmarks-row 2>/dev/null | paste -sd '|' -)" until_ 3 bash -c "'$D' $P labels bookmarks-row | grep -q -x 'Ladybird GitHub'"
    expect "it-says-how-many" "subtitle '$("$D" "$P" read bookmarks-subtitle 2>/dev/null)'" bash -c "[[ \$('$D' $P read bookmarks-subtitle) =~ [0-9]+\ bookmarks? ]]"
    k w cmd; sleep 0.5
fi

section "5. Relaunch, and quitting with the editor open"

quit_
relaunch "$B/w/zebra.html" || fail "app-restarts"
wait_for 15 tab-title "Zebra page"
expect "a-bookmark-survives-a-relaunch" "help '$(star_help)'; bookmarks: $(marks | paste -sd ';' -)" until_ 5 is "Edit Bookmark" star_help
"$D" "$P" press bookmark-star >/dev/null 2>&1; until_ 3 editor_up
pid="$P"
"$D" "$P" quit >/dev/null 2>&1
expect "quitting-works-with-the-editor-open" "pid $pid still running 10 s after quit" bash -c "for _ in \$(seq 1 40); do kill -0 $pid 2>/dev/null || exit 0; sleep 0.25; done; exit 1"
kill -0 "$pid" 2>/dev/null && finish "$pid"

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
