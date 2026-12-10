#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-22, importing sign-ins (cookies) from other browsers. The builder must not edit
# this file. If a check is wrong, message the tester.
#
# Every launch passes -LadybirdImportHome with a private copy of Ardia's fixture home, so neither the user's browsers
# nor the Keychain are ever read; Chromium's key comes from -LadybirdImportSafeStorageSecret. Background: the switch is
# off at open and nothing is imported while it is; Firefox's cookies come in without partitioned, expired, container
# and private ones; Chrome's need the key, and without it the import says so; the result counts sites; cookies go into
# the jar of the Space shown (a separate Space's own); no cookie value is ever logged.
#
# Usage: Tests/SwiftUIFrontend/lad22_import_cookies.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad22-tests.XXXXXX")"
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

echo "LAD-22 cookie import suite"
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
    open -n -g --stderr "$WORK/stderr.log" "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO "$@"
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
FIXTURE="$SOURCE_DIR/references/ardia/packages/import/fixtures/home"
[[ -d "$FIXTURE" ]] || { echo "No Ardia fixture home at $FIXTURE: clone ardia into references/ first."; exit 2; }
HOME_COPY="$WORK/import-home"
cp -R "$FIXTURE" "$HOME_COPY"
tree_sum() { (cd "$HOME_COPY" && find . -print0 | sort -z | xargs -0 stat -f '%N %z %m' && find . -type f -print0 | sort -z | xargs -0 shasum) | shasum | cut -c1-16; }
HOME_SUM="$(tree_sum)"
APP_TMP="$(getconf DARWIN_USER_TEMP_DIR)"
import_copies() { ls -d "$APP_TMP"/spinne-import-* "${TMPDIR:-/tmp}"/spinne-import-* 2>/dev/null | sort -u | wc -l | tr -d ' '; }
COPIES_BEFORE="$(import_copies)"
# Every launch: the fixture home.
relaunch() {
    launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" -LadybirdImportHome "$HOME_COPY" "$@" || return 1
    until_ 30 "$D" "$P" exists address-field
}
bar_open() { has command-bar; }
bar_shut() { until_ 5 bash -c "! '$D' $P exists command-bar"; }
open_new() { "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 3 bar_open; }
bar_rows() { "$D" "$P" labels command-bar-row 2>/dev/null; }
choose_row() { local n; n="$(bar_rows | grep -n -x -F -- "$1" | head -1 | cut -d: -f1)"; [[ -n "$n" ]] && "$D" "$P" nth command-bar-row "$n" press >/dev/null 2>&1; }
open_card() { open_new; "$D" "$P" type command-bar-field "import" >/dev/null 2>&1; sleep 0.6; choose_row "Import from Another Browser…"; until_ 5 has import-view; }
sources() { "$D" "$P" labels import-source-row 2>/dev/null | paste -sd '|' -; }
selected_source() { local i n; n="$("$D" "$P" count import-source-row 2>/dev/null)"; for ((i = 1; i <= ${n:-0}; i++)); do [[ "$("$D" "$P" nth import-source-row "$i" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }')" == selected ]] && "$D" "$P" labels import-source-row | sed -n "${i}p"; done; }
pick() { local n; n="$("$D" "$P" labels import-source-row 2>/dev/null | grep -n -x -F -- "$1" | head -1 | cut -d: -f1)"; [[ -n "$n" ]] && "$D" "$P" nth import-source-row "$n" press >/dev/null 2>&1; until_ 3 is "$1" selected_source; }
toggle_value() { "$D" "$P" nth "$1" 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'; }
set_toggle() { local v; v="$(toggle_value "$1")"; [[ ( "$2" == on && "$v" =~ ^(1|on)$ ) || ( "$2" == off && "$v" =~ ^(0|off)$ ) ]] || "$D" "$P" press "$1" >/dev/null 2>&1; sleep 0.2; }
result() { read_ import-result; }
# do_import <source> <bookmarks on|off> <history on|off>: imports and waits for the result.
do_import() {
    local before; before="$(result)"
    pick "$1"; set_toggle import-bookmarks-toggle "$2"; set_toggle import-history-toggle "$3"
    "$D" "$P" press import-button >/dev/null 2>&1
    until_ 60 bash -c "r=\$('$D' $P read import-result 2>/dev/null); [[ -n \$r && \$r != '$before' && \$r != *ing…* ]]"
}
# History in the profile's own store: the number of distinct pages, and whether a URL is there.
history_db() { local f; for f in $(find "$PROFILE" -name '*.db' 2>/dev/null); do sqlite3 -readonly "$f" ".tables" 2>/dev/null | grep -q -i history && { echo "$f"; return; }; done; }
history_table() { sqlite3 -readonly "$(history_db)" ".tables" 2>/dev/null | tr -s ' ' '\n' | grep -i -m1 history; }
history_count() { local f t; f="$(history_db)"; t="$(history_table)"; [[ -n "$f" && -n "$t" ]] && sqlite3 -readonly "$f" "select count(distinct url) from \"$t\"" 2>/dev/null || echo 0; }
history_has() { local f t; f="$(history_db)"; t="$(history_table)"; [[ -n "$f" && -n "$t" ]] && [[ "$(sqlite3 -readonly "$f" "select count(*) from \"$t\" where url = '$1'" 2>/dev/null)" -gt 0 ]]; }
imported_folders() { marks 2>/dev/null | grep -E '^Imported from .*/$' | paste -sd '|' -; }

spaces() { "$D" "$P" labels space-button 2>/dev/null | paste -sd '|' -; }  # labels: a separate Space's value is "separate"
space_count() { "$D" "$P" count space-button 2>/dev/null; }
space_of() { "$D" "$P" labels space-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
active() { local i; i="$("$D" "$P" selected space-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" labels space-button 2>/dev/null | sed -n "${i}p"; }
go_space() { "$D" "$P" nth space-button "$(space_of "$1")" press >/dev/null 2>&1; until_ 5 is "$1" active; }
space_act() { "$D" "$P" nth space-button "$(space_of "$1")" act "$2" >/dev/null 2>&1; }  # space name, action
space_actions() { "$D" "$P" nth space-button "$(space_of "$1")" actions 2>/dev/null | paste -sd ';' -; }
space_line() { read_ space-state; }
editor_open() { until_ 5 has space-name-field; }
# LAD-63: New Space shows a create form for a draft Space; Create names it. A separate Space is then set in the editor.
create_space() {
    "$D" "$P" press new-space-button >/dev/null 2>&1; until_ 5 has create-space-form
    "$D" "$P" type create-space-name-field "$1" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press create-space-create-button >/dev/null 2>&1; until_ 5 bash -c "! '$D' $P exists create-space-form"
    if [[ "${2:-}" == separate ]]; then
        space_act "$1" "Edit Space"; until_ 5 has space-name-field
        "$D" "$P" press space-keeps-sites-apart-toggle >/dev/null 2>&1; sleep 0.3
        "$D" "$P" press space-editor-done-button >/dev/null 2>&1; until_ 5 bash -c "! '$D' $P exists space-name-field"
    fi
}
editor_closed() { until_ 5 bash -c "! '$D' $P exists space-name-field"; }
theme() { local i; i="$("$D" "$P" selected space-theme-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" nth space-theme-button "$i" read 2>/dev/null; }
pick_theme() { local i; i="$("$D" "$P" read-all space-theme-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1)"; "$D" "$P" nth space-theme-button "$i" press >/dev/null 2>&1; }
SECRET=(-LadybirdImportSafeStorageSecret ardia-fixture-secret)
set_cookies_toggle() { set_toggle import-cookies-toggle "$1"; }
# do_cookies <source> <cookies on|off>: imports with bookmarks and history off.
do_cookies() {
    local before; before="$(result)"
    pick "$1"; set_toggle import-bookmarks-toggle off; set_toggle import-history-toggle off; set_toggle import-cookies-toggle "$2"
    "$D" "$P" press import-button >/dev/null 2>&1
    until_ 60 bash -c "r=\$('$D' $P read import-result 2>/dev/null); [[ -n \$r && \$r != '$before' && \$r != *ing…* ]]"
}
# jar <db>: "domain|name" of every stored cookie (after a quit, which flushes them).
# NB: A WAL database: a read-only open fails once SQLite has removed its -wal and -shm at a clean close (see lad26), so
#     read a copy.
jar() {
    local t c="$WORK/jar-copy"; [[ -f "$1" ]] || return 0
    rm -rf "$c"; mkdir -p "$c"; cp "$1" "$c/db"; [[ -f "$1-wal" ]] && cp "$1-wal" "$c/db-wal"
    for t in $(sqlite3 "$c/db" ".tables" 2>/dev/null | tr -s ' ' '\n' | grep -E 'Cookies$'); do sqlite3 "$c/db" "select domain || '|' || name from \"$t\"" 2>/dev/null; done | sort -u
}
shared_db="$PROFILE/data/Ladybird.db"
container_dbs() { find "$PROFILE/data/Containers" -name Ladybird.db 2>/dev/null; }
FIREFOX_VALUES_ONLY="ff=1|ms=2|none=n|lbd=l|old=3|part=p|container=c"

section "1. The switch"

relaunch "$B/a.html" || fail "app-starts"
wait_for 15 tab-title "Page A"
open_card
expect "the-card-has-the-switch" "no import-cookies-toggle" has import-cookies-toggle
expect "it-is-off-at-open" "value '$(toggle_value import-cookies-toggle)'" bash -c "[[ \$0 =~ ^(0|off)$ ]]" "$(toggle_value import-cookies-toggle)"
expect "no-note-while-off" "import-cookies-note shown" bash -c "! '$D' $P exists import-cookies-note"
set_cookies_toggle on
expect "the-note-shows-while-on" "no import-cookies-note" until_ 3 has import-cookies-note
note="$(read_ import-cookies-note)"
expect "it-says-most-sites" "note: '$note'" bash -c "grep -q -i 'most sites' <<<\"\$0\"" "$note"
set_cookies_toggle off
expect "and-goes-when-off" "import-cookies-note still there" until_ 3 bash -c "! '$D' $P exists import-cookies-note"
# Off: history only, and no cookie comes in.
do_cookies "Firefox" off
pick Firefox; set_toggle import-history-toggle on; "$D" "$P" press import-button >/dev/null 2>&1; sleep 5

section "2. Chrome without its key"

do_cookies "Chrome — Personal" on
r="$(result)"
expect "without-the-key-chrome-says-so" "result: '$r'" bash -c "[[ \$0 == *'key for its cookies'* ]]" "$r"
"$D" "$P" press import-close-button >/dev/null 2>&1
quit_
off_jar="$(jar "$shared_db" | grep -E 'example\|' | paste -sd ' ' -)"
expect "nothing-came-in-with-the-switch-off-or-no-key" "jar: $off_jar" test -z "$off_jar"

section "3. Firefox and Chrome into the shared sign-ins"

relaunch "${SECRET[@]}" || fail "app-restarts"
open_card
do_cookies "Firefox" on
r="$(result)"
expect "firefox-counts-4-sites" "result: '$r'" bash -c "[[ \$0 == *'sign-ins for 4 sites'* ]]" "$r"
do_cookies "Chrome — Personal" on
r="$(result)"
expect "chrome-counts-5-sites" "result: '$r'" bash -c "[[ \$0 == *'sign-ins for 5 sites'* ]]" "$r"
expect "the-result-names-no-cookie" "result: '$r'" bash -c "! grep -q -E 'sid|pref|esc' <<<\"\$0\"" "$r"
do_cookies "Brave" on
r="$(result)"
expect "brave-has-none" "result: '$r'" bash -c "[[ \$0 != *'sign-ins for '[1-9]* ]]" "$r"
"$D" "$P" press import-close-button >/dev/null 2>&1
quit_
j="$(jar "$shared_db")"
for c in ".mozilla.example|ff" "ms.example|ms" "insecure.example|none" "laxdefault.example|lbd"; do
    expect "firefox-$(cut -d'|' -f2 <<<"$c")-is-in-the-jar" "jar: $(grep example <<<"$j" | paste -sd ' ' -)" bash -c "grep -q -F -- \"\$1\" <<<\"\$0\" || grep -q -F -- \"\${1#.}\" <<<\"\$0\"" "$j" "$c"
done
for c in "old" "part" "port" "container" "private" "v6"; do
    expect "firefox-$c-is-left-out" "jar: $(grep example <<<"$j" | paste -sd ' ' -)" bash -c "! grep -q -E \"\\|\$1\$\" <<<\"\$0\"" "$j" "$c"
done
for c in sid pref both esc; do
    expect "chrome-$c-is-in-the-jar" "jar: $(grep example <<<"$j" | paste -sd ' ' -)" bash -c "grep -q -E \"\\|\$1\$\" <<<\"\$0\"" "$j" "$c"
done
expect "chrome-chips-is-left-out" "jar: $(grep example <<<"$j" | paste -sd ' ' -)" bash -c "! grep -q 'embed.example|chips' <<<\"\$0\"" "$j"
# The jar saves session cookies too, marked not persistent (the engine keeps them across a relaunch, as for session
# restore); the imported one must be marked so.
tmp_flag="$(c="$WORK/jar-copy"; rm -rf "$c"; mkdir -p "$c"; cp "$shared_db" "$c/db"; for t in $(sqlite3 "$c/db" .tables | tr -s ' ' '\n' | grep -E 'Cookies$'); do sqlite3 "$c/db" "select persistent from \"$t\" where name = 'tmp' and domain like '%session.example'"; done | head -1)"
expect "the-session-cookie-stays-a-session-cookie" "tmp's persistent flag: '$tmp_flag'" test "$tmp_flag" == 0
pref_flag="$(c="$WORK/jar-copy"; for t in $(sqlite3 "$c/db" .tables | tr -s ' ' '\n' | grep -E 'Cookies$'); do sqlite3 "$c/db" "select persistent from \"$t\" where name = 'pref'"; done | head -1)"
expect "a-lasting-cookie-stays-lasting" "pref's persistent flag: '$pref_flag'" test "$pref_flag" == 1

section "4. Into a separate Space's own jar"

relaunch "${SECRET[@]}" || fail "app-restarts-2"
create_space Work separate
until_ 5 is "Personal|Work" spaces
go_space Work
open_card
set_cookies_toggle on
note="$(read_ import-cookies-note)"
expect "the-note-names-the-space" "note: '$note'" bash -c "grep -q 'Work' <<<\"\$0\"" "$note"
do_cookies "Safari" on
r="$(result)"
expect "safari-counts-3-sites" "result: '$r'" bash -c "[[ \$0 == *'sign-ins for 3 sites'* ]]" "$r"
"$D" "$P" press import-close-button >/dev/null 2>&1
quit_
cj="$(for f in $(container_dbs); do jar "$f"; done)"
expect "safari-cookies-are-in-works-jar" "Work's jar: $(grep example <<<"$cj" | paste -sd ' ' -)" bash -c "grep -q 'apple.example|dc' <<<\"\$0\" && grep -q 'host.example|hc' <<<\"\$0\"" "$cj"
expect "not-in-the-shared-jar" "shared: $(jar "$shared_db" | grep -E 'apple|host\.example' | paste -sd ' ' -)" bash -c "! grep -q -E 'apple\.example|host\.example' <<<\"\$0\"" "$(jar "$shared_db")"

section "5. Session cookies survive a relaunch; a private window's never do"

# Spinne always restores the session, so session cookies are kept, as in Chrome's "Continue where you left off": an
# imported one ("tmp") and one a site sets. A private window's jar is never written.
relaunch "$L/sess.html?kept" || fail "app-restarts-3"
until_ 10 bash -c "grep -q '^/event?kind=sess&v=kept&' '$WORK/requests.log'"
"$D" "$P" menu File "New Private Window" >/dev/null 2>&1
expect "a-private-window-opens" "windows: $("$D" "$P" window-titles 2>/dev/null | paste -sd ';' -)" until_ 5 bash -c "'$D' $P window-titles | grep -q 'Private'"
AXDRIVER_WINDOW='(Private)' "$D" "$P" submit address-field "$L/store.html?priv" >/dev/null 2>&1
expect "the-private-page-sets-its-cookie" "no stored event" until_ 10 bash -c "grep -q '^/event?kind=stored&v=priv' '$WORK/requests.log'"
quit_
j="$(jar "$shared_db")"
expect "a-sites-session-cookie-is-kept" "jar: $(grep -E 'localhost|127' <<<"$j" | paste -sd ' ' -)" bash -c "grep -q -E '^localhost\|s$' <<<\"\$0\"" "$j"
expect "the-imported-session-cookie-is-kept" "jar: $(grep example <<<"$j" | paste -sd ' ' -)" bash -c "grep -q 'session.example|tmp' <<<\"\$0\"" "$j"
expect "the-private-cookie-is-not-written" "jar: $(grep -E 'localhost' <<<"$j" | paste -sd ' ' -)" bash -c "! grep -q -E '^localhost\|k$' <<<\"\$0\"" "$j"
relaunch "$L/sess.html?check" || fail "app-restarts-4"
until_ 10 bash -c "grep -q '^/event?kind=sess&v=check&' '$WORK/requests.log'"
seen="$(grep '^/event?kind=sess&v=check&' "$WORK/requests.log" | tail -1 | sed -E 's/.*&c=//' | python3 -I -c 'import sys, urllib.parse as u; print(u.unquote(sys.stdin.read().strip()))')"
expect "the-page-sees-its-session-cookie-after-relaunch" "document.cookie: '$seen'" bash -c "[[ \$0 == *'s=kept'* ]]" "$seen"
expect "and-not-the-private-one" "document.cookie: '$seen'" bash -c "[[ \$0 != *'k=priv'* ]]" "$seen"
quit_

section "6. Nothing logged, nothing left"

logged="$(grep -o -E "$FIREFOX_VALUES_ONLY" "$WORK/stderr.log" 2>/dev/null | sort -u | paste -sd ' ' -)"
expect "no-cookie-value-is-logged" "stderr has: $logged" test -z "$logged"
expect "the-fixture-home-is-only-read" "checksum $HOME_SUM then $(tree_sum)" is "$HOME_SUM" tree_sum
expect "no-copies-are-left" "spinne-import-* folders: $COPIES_BEFORE then $(import_copies)" is "$COPIES_BEFORE" import_copies
leaked="$(find "$PROFILE" \( -name 'Login Data*' -o -name '*.binarycookies' -o -name 'Cookies' -o -name 'cookies.sqlite' \) 2>/dev/null | head -3 | tr '\n' ' ')"
expect "no-other-browsers-files-in-the-profile" "found: $leaked" test -z "$leaked"

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
