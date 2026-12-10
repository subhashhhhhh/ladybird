#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-20, importing bookmarks and history from other browsers. The builder must not
# edit this file. If a check is wrong, message the tester.
#
# Every launch passes -LadybirdImportHome with a private copy of Ardia's fixture home (references/ardia, Apache-2.0,
# read at test time, never committed), so nothing reads the user's own browsers. Background: the card from the command
# bar, the sources found and their counts, bookmarks into "Imported from <source>", history searchable, a second
# import adds no history and a second folder, the fixture is only read, no copies are left, nothing from Login Data or
# cookies lands in the profile.
#
# Usage: Tests/SwiftUIFrontend/lad20_import.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad20-tests.XXXXXX")"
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

echo "LAD-20 import suite"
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

section "1. The card"

relaunch "$B/a.html" || fail "app-starts"
wait_for 15 tab-title "Page A"
open_card
expect "the-command-bar-opens-the-card" "no import-view; bar rows: $(bar_rows | paste -sd '|' -)" has import-view
expect "it-is-in-the-file-menu" "File: $("$D" "$P" menu-items File 2>/dev/null | cut -f1 | paste -sd ';' -)" bash -c "'$D' $P menu-items File | cut -f1 | grep -q -x 'Import from Another Browser…'"
src="$(sources)"
for s in "Chrome — Personal" "Chrome — Work" "Brave" "Firefox" "Safari"; do
    expect "it-finds-$(tr ' —' '--' <<<"$s" | tr -s '-' | tr 'A-Z' 'a-z')" "sources: $src" bash -c "tr '|' '\n' <<<\"\$0\" | grep -q -F -- \"\$1\"" "$src" "$s"
done
expect "it-finds-arc" "sources: $src" bash -c "grep -q 'Arc' <<<\"\$0\"" "$src"
expect "the-first-is-selected" "selected '$(selected_source)', first '$(cut -d'|' -f1 <<<"$src")'" is "$(cut -d'|' -f1 <<<"$src")" selected_source
expect "it-has-the-toggles-and-button" "missing one of import-bookmarks-toggle import-history-toggle import-button" bash -c "'$D' $P exists import-bookmarks-toggle && '$D' $P exists import-history-toggle && '$D' $P exists import-button"

section "2. Importing Chrome — Personal"

h0="$(history_count)"
do_import "Chrome — Personal" on on
r="$(result)"
# Pages kept: Chrome's 2,504 rows hold one the history doesn't keep, and Firefox's 5 visits are 4 pages.
expect "the-result-counts-them" "result: '$r'" bash -c "[[ \$0 == *'5 bookmarks'* && \$0 == *'2,503 pages'* && \$0 == *'Chrome — Personal'* ]]" "$r"
expect "bookmarks-go-into-one-folder-at-the-end" "folders: $(imported_folders); top level: $(marks | grep -v '^ ' | paste -sd '|' -)" \
    bash -c "[[ \$0 == 'Imported from Chrome — Personal/' ]]" "$(marks | grep -v '^ ' | tail -1)"
m="$(marks)"
expect "with-the-browsers-own-folders" "bookmarks: $(head -20 <<<"$m" | paste -sd ';' -)" bash -c "grep -q -E '^  Bookmarks [bB]ar/' <<<\"\$0\" && grep -q -E '^  Other [bB]ookmarks/' <<<\"\$0\"" "$m"
expect "nested-folders-kept" "bookmarks: $(paste -sd ';' <<<"$m")" bash -c "grep -q -E '^ +Docs/' <<<\"\$0\" && grep -q -F 'SQLite — Docs|https://sqlite.example/docs.html' <<<\"\$0\"" "$m"
expect "unicode-and-query-kept" "bookmarks: $(paste -sd ';' <<<"$m")" bash -c "grep -q -F 'Café ☕|https://cafe.example/menu?a=1&b=2' <<<\"\$0\"" "$m"
h1="$(history_count)"
expect "history-lands-in-the-store" "pages $h0 then $h1 (db: $(history_db))" test "$((h1 - h0))" -ge 2500
expect "the-newest-page-is-there" "no https://newest.example/ in history" history_has "https://newest.example/"
"$D" "$P" press import-close-button >/dev/null 2>&1
expect "close-closes-the-card" "import-view still there" until_ 3 bash -c "! '$D' $P exists import-view"
open_new; "$D" "$P" type command-bar-field "newest.example" >/dev/null 2>&1; sleep 1
expect "the-command-bar-finds-imported-history" "rows: $(bar_rows | paste -sd '|' -)" until_ 3 bash -c "'$D' $P labels command-bar-row | grep -q -x Newest"
"$D" "$P" focus address-field >/dev/null 2>&1; leave_field; bar_shut

section "3. Importing again"

open_card
do_import "Chrome — Personal" off on
r="$(result)"
expect "a-second-history-import-adds-nothing" "pages $h1 then $(history_count); result '$r'" is "$h1" history_count
expect "and-says-so" "result: '$r'" bash -c "[[ \$0 == *'nothing to import'* ]]" "$r"
do_import "Chrome — Personal" on off
expect "a-second-bookmark-import-makes-a-second-folder" "folders: $(imported_folders)" is "Imported from Chrome — Personal/|Imported from Chrome — Personal/" imported_folders

section "4. The other sources"

do_import "Firefox" on on
r="$(result)"
expect "firefox-counts" "result: '$r'" bash -c "[[ \$0 == *'4 bookmarks'* && \$0 == *'4 pages'* ]]" "$r"
do_import "Safari" on on
r="$(result)"
expect "safari-counts" "result: '$r'" bash -c "[[ \$0 == *'3 bookmarks'* && \$0 == *'3 pages'* ]]" "$r"
expect "no-full-disk-access-prompt-with-readable-files" "import-full-disk-access-button shown" bash -c "! '$D' $P exists import-full-disk-access-button"
do_import "Brave" on on
r="$(result)"
expect "brave-counts" "result: '$r'" bash -c "[[ \$0 == *'1 bookmark'* ]]" "$r"
expect "every-import-has-its-folder" "folders: $(imported_folders)" bash -c "f='$(imported_folders)'; [[ \$f == *Firefox* && \$f == *Safari* && \$f == *Brave* ]]"
"$D" "$P" press import-close-button >/dev/null 2>&1

section "5. Only bookmarks and history, and nothing left behind"

expect "the-fixture-home-is-only-read" "checksum $HOME_SUM then $(tree_sum)" is "$HOME_SUM" tree_sum
expect "no-copies-are-left" "spinne-import-* folders: $COPIES_BEFORE then $(import_copies)" is "$COPIES_BEFORE" import_copies
# Spinne's own history store is data/History.db; Safari's would be a second one.
leaked="$( (find "$PROFILE" -name History.db ! -path "$PROFILE/data/History.db"; find "$PROFILE" \( -name 'Login Data*' -o -name '*.binarycookies' -o -name 'Cookies' -o -name 'places.sqlite' -o -name 'Bookmarks.plist' \) ) 2>/dev/null | head -3 | tr '\n' ' ')"
expect "no-other-browsers-files-in-the-profile" "found: $leaked" test -z "$leaked"
ck="$(find "$PROFILE" -type f -print0 2>/dev/null | xargs -0 grep -l -a -E 'cafe\.example|newest\.example' 2>/dev/null | grep -v -i -E 'bookmark|histor|\.db' | head -3 | tr '\n' ' ')"
expect "fixture-hosts-only-in-bookmarks-and-history" "also in: $ck" test -z "$ck"
expect "imports-json-records-it" "no Imports.json in the profile" bash -c "find '$PROFILE' -name Imports.json | grep -q ."
expect "never-crashes" "pid $P gone" kill -0 "$P"

section "6. Relaunch"

quit_
relaunch || fail "app-restarts"
imported_n() { imported_folders | tr '|' '\n' | grep -c .; }
expect "imported-bookmarks-survive" "folders: $(imported_folders)" bash -c "[[ \$0 -ge 5 ]]" "$(imported_n)"
expect "imported-history-survives" "no https://newest.example/" history_has "https://newest.example/"
expect "never-crashes-after-relaunch" "pid $P gone" kill -0 "$P"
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
