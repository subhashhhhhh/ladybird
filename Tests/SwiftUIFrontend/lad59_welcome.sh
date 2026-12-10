#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-59, the welcome on first launch. The builder must not edit this file. If a check
# is wrong, message the tester.
#
# Background (accessibility only, launched with open -g, never activated): a fresh profile shows the welcome and the
# skip flag hides it; every chapter's words, buttons, dashes and Back through beats seen; choices held until Finish and
# written only then (sidebar side, page edge to edge, the Space's colour, Welcome.json); Skip writes Welcome.json and
# nothing else; a second launch shows nothing; -LadybirdShowWelcome and the replay (Help menu, command bar, not in a
# private window); Bring In on a copy of Ardia's fixture home, counted first, imported once, untouched by Back and Skip;
# Make Default never calls macOS (-LadybirdWelcomeNeverAskDefault). With FOCUS_OK=1: Return, Esc and ⌘[.
#
# Usage: Tests/SwiftUIFrontend/lad59_welcome.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad59-tests.XXXXXX")"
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

echo "LAD-59 welcome suite"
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

# Starts the app in the background with the given arguments, never with the skip flag; sets P to its pid (new pids
# only). Returns 1 if it never started.
LAUNCHES=0
launch() {
    P=""
    local before
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    STDERR_LOG="$WORK/stderr-$((++LAUNCHES)).log"
    open -n -g --stderr "$STDERR_LOG" "$APP" --args -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdWelcomeNeverAskDefault YES "$@"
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
quit_() { finish "$P"; }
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
history_db() { local f; for f in $(find "$PROFILE" -name '*.db' 2>/dev/null); do sqlite3 -readonly "$f" ".tables" 2>/dev/null | grep -q -i history && { echo "$f"; return; }; done; }
history_table() { sqlite3 -readonly "$(history_db)" ".tables" 2>/dev/null | tr -s ' ' '\n' | grep -i -m1 history; }
history_count() { local f t; f="$(history_db)"; t="$(history_table)"; [[ -n "$f" && -n "$t" ]] && sqlite3 -readonly "$f" "select count(distinct url) from \"$t\"" 2>/dev/null || echo 0; }
history_has() { local f t; f="$(history_db)"; t="$(history_table)"; [[ -n "$f" && -n "$t" ]] && [[ "$(sqlite3 -readonly "$f" "select count(*) from \"$t\" where url = '$1'" 2>/dev/null)" -gt 0 ]]; }
imported_folders() { marks 2>/dev/null | grep -E '^Imported from .*/$' | paste -sd '|' -; }
login_items() { security dump-keychain "$(security default-keychain -d user | tr -d ' "')" 2>/dev/null | grep -E '"svce"<blob>="Spinne Passwords' | sort | shasum | cut -c1-16; }
LOGIN_BEFORE="$(login_items)"
# The http handler macOS has now (read only): Make Default must never change it from a test.
http_handler() { defaults read com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers 2>/dev/null | shasum | cut -c1-16; }
HANDLER_BEFORE="$(http_handler)"

# The keys Finish may write; any this suite leaves in the domain are removed at the end (the export only restores
# what was there, and a domain that didn't exist exports nothing).
WRITTEN_KEYS=(LadybirdSidebarOnRight LadybirdPageEdgeToEdge)
pref() { defaults read "$DEFAULTS_DOMAIN" "$1" 2>/dev/null; }
forget_prefs() { local k; for k in "${WRITTEN_KEYS[@]}"; do defaults delete "$DEFAULTS_DOMAIN" "$k" >/dev/null 2>&1; done; }
SIDE_BEFORE="$(pref LadybirdSidebarOnRight)"; EDGE_BEFORE="$(pref LadybirdPageEdgeToEdge)"
# Remove what this suite wrote; cleanup then imports the domain as it was before the suite.
trap 'forget_prefs; cleanup' EXIT
forget_prefs

EMPTY_HOME="$WORK/empty-home"; mkdir -p "$EMPTY_HOME"
FIXTURE="$SOURCE_DIR/references/ardia/packages/import/fixtures/home"
[[ -d "$FIXTURE" ]] || { echo "No Ardia fixture home at $FIXTURE: clone ardia into references/ first."; exit 2; }
HOME_COPY="$WORK/import-home"
cp -R "$FIXTURE" "$HOME_COPY"
tree_sum() { (cd "$HOME_COPY" && find . -print0 | sort -z | xargs -0 stat -f '%N %z %m' && find . -type f -print0 | sort -z | xargs -0 shasum) | shasum | cut -c1-16; }
HOME_SUM="$(tree_sum)"
SECRET=(-LadybirdImportSafeStorageSecret ardia-fixture-secret)

ax_value() { "$D" "$P" nth "$1" 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" || $1 == "AXValueDescription" { print $2; exit }'; }
wv() { ax_value welcome; }
wtitle() { read_ welcome-chapter-title; }
wline() { read_ welcome-chapter-line; }
primary() { "$D" "$P" labels welcome-primary-button 2>/dev/null; }
quiet() { "$D" "$P" labels welcome-quiet-button 2>/dev/null; }
dashes() { ax_value welcome-dashes; }
back_on() { [[ "$("$D" "$P" enabled welcome-back-button 2>/dev/null)" == yes ]]; }
shown() { has welcome; }
gone_w() { until_ "${1:-5}" bash -c "! '$D' $P exists welcome"; }
# moved <from>: true once the welcome's position isn't <from> any more.
moved() { local i; for i in $(seq 1 30); do [[ "$(wv)" != "$1" ]] && return 0; sleep 0.2; done; return 1; }
go() { local v; v="$(wv)"; "$D" "$P" press "welcome-$1-button" >/dev/null 2>&1; moved "$v"; }
state() { echo "at '$(wv)' title '$(wtitle)' primary '$(primary)' quiet '$(quiet)' dashes '$(dashes)' back $(back_on && echo on || echo off)"; }
picked() { [[ "$(ax_value "$1")" == selected ]]; }
choose_w() { "$D" "$P" press "$1" >/dev/null 2>&1; until_ 3 picked "$1"; }
# Welcome.json sits beside Sessions.db, somewhere inside the profile.
wpath() { find "$PROFILE" -name Welcome.json 2>/dev/null | head -1; }
wjson() { local f; f="$(wpath)"; [[ -n "$f" ]] && cat "$f" 2>/dev/null; }
# finished: Welcome.json has its "finished" key with an ISO date (a file holding only "broughtIn" isn't finished).
finished() { python3 -I -c 'import json, re, sys; d = json.load(open(sys.argv[1])); sys.exit(0 if re.match(r"\d{4}-\d\d-\d\dT", str(d.get("finished", ""))) else 1)' "$(wpath)" 2>/dev/null; }
brought_in() { python3 -I -c 'import json, sys; print(len(json.load(open(sys.argv[1])).get("broughtIn", [])))' "$(wpath)" 2>/dev/null || echo 0; }
# The theme names in Sidebar.json, lowercased (presets are stored as their lowercased names).
themes() { sidebar_json | tr 'A-Z' 'a-z'; }
sidebar_json() { find "$PROFILE" -name Sidebar.json 2>/dev/null | head -1 | xargs cat 2>/dev/null; }
# launch_w <profile> [args...]: starts on that profile with an empty import home unless one is given; waits for the
# welcome or the window.
launch_w() {
    PROFILE="$1"; shift
    local home=(-LadybirdImportHome "$EMPTY_HOME")
    [[ " $* " == *" -LadybirdImportHome "* ]] && home=()
    launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" "${home[@]}" "$@" || return 1
    until_ 40 bash -c "'$D' $P exists welcome || '$D' $P exists address-field"
}
bar_open() { has command-bar; }
open_new() { "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 3 bar_open; }
bar_labels() { "$D" "$P" labels command-bar-row 2>/dev/null; }
# through_everything: from welcome:0 to the next chapter (LAD-73 dropped the four-beat tour, so it's one step).
through_everything() { go primary; }
at_() { [[ "$(wv)" == "$1":* ]]; }
# space_count: the Spaces saved in Sidebar.json, over all windows (0 before the file exists).
space_count() { local f; f="$(find "$PROFILE" -name Sidebar.json 2>/dev/null | head -1)"; [[ -n "$f" ]] && python3 -I -c 'import json, sys; j = json.load(open(sys.argv[1])); print(sum(len(w.get("spaces", [])) for w in j.get("windows", {}).values()))' "$f" 2>/dev/null || echo 0; }

# ---------------------------------------------------------------------------------------------------------------------
section "1. A first launch, all the way through"

launch_w "$WORK/p-first" || fail "app-starts"
expect "a-fresh-profile-shows-the-welcome" "no welcome; $(state)" until_ 20 shown
expect "it-starts-at-welcome" "$(state)" is "welcome:0" wv
expect "with-a-title-and-a-line" "$(state) line '$(wline)'" test -n "$(wtitle)" -a -n "$(wline)"
expect "begin" "$(state)" is "Begin" primary
expect "and-skip" "$(state)" is "Skip" quiet
expect "back-is-off-on-the-first-beat" "$(state)" bash -c "[[ \$('$D' $P enabled welcome-back-button 2>/dev/null) != yes ]]"
expect "nothing-written-yet" "Welcome.json: $(wjson)" test ! -e "$(wpath)"
go primary
expect "with-no-browser-to-bring-from-yours-comes-next" "$(state)" at_ yours
expect "yours-buttons" "$(state)" bash -c "[[ \$0 == Continue && \$1 == Skip ]]" "$(primary)" "$(quiet)"
expect "back-is-on" "$(state)" back_on
d1="$(dashes)"; M="${d1##* of }"
expect "the-dashes-count-steps" "dashes '$d1'" bash -c "[[ \$0 =~ ^[0-9]+\ of\ [0-9]+$ ]]" "$d1"
expect "the-left-sidebar-is-picked-at-first" "left $(ax_value welcome-sidebar-left), right $(ax_value welcome-sidebar-right)" bash -c "[[ \$0 == selected && \$1 != selected ]]" "$(ax_value welcome-sidebar-left)" "$(ax_value welcome-sidebar-right)"
choose_w welcome-sidebar-right
expect "picking-the-right-sidebar" "left $(ax_value welcome-sidebar-left), right $(ax_value welcome-sidebar-right)" bash -c "[[ \$0 != selected && \$1 == selected ]]" "$(ax_value welcome-sidebar-left)" "$(ax_value welcome-sidebar-right)"
choose_w welcome-page-edge
expect "picking-edge-to-edge" "card $(ax_value welcome-page-card), edge $(ax_value welcome-page-edge)" bash -c "[[ \$0 != selected && \$1 == selected ]]" "$(ax_value welcome-page-card)" "$(ax_value welcome-page-edge)"
COLOR=""
for c in Ocean Forest $("$D" "$P" dump 2>/dev/null | grep -o 'welcome-space-color-[A-Za-z]*' | sort -u | sed 's/welcome-space-color-//'); do
    lc="$(tr 'A-Z' 'a-z' <<<"$c")"
    has "welcome-space-color-$c" && ! grep -q "\"$lc\"" <<<"$(themes)" && { COLOR="$c"; break; }
done
LCOLOR="$(tr 'A-Z' 'a-z' <<<"$COLOR")"
expect "a-colour-the-space-doesnt-have-yet" "colours: $("$D" "$P" dump 2>/dev/null | grep -o 'welcome-space-color-[A-Za-z]*' | sort -u | paste -sd ' ' -); themes: $(themes | head -c 200)" test -n "$COLOR"
choose_w welcome-space-color-$COLOR
expect "picking-a-colour" "$COLOR: $(ax_value welcome-space-color-$COLOR)" picked welcome-space-color-$COLOR
others="$("$D" "$P" dump 2>/dev/null | grep -o 'welcome-space-color-[A-Za-z]*' | sort -u | while read -r c; do [[ "$c" != "welcome-space-color-$COLOR" && "$(ax_value "$c")" == selected ]] && echo "$c"; done | paste -sd ' ' -)"
ncolors="$("$D" "$P" dump 2>/dev/null | grep -o 'welcome-space-color-[A-Za-z]*' | sort -u | wc -l | tr -d ' ')"
expect "several-colours-to-pick-from" "colours: $ncolors" test "$ncolors" -ge 3
expect "one-colour-at-a-time" "also selected: $others" test -z "$others"
expect "choices-are-held-not-written" "side '$(pref LadybirdSidebarOnRight)', edge '$(pref LadybirdPageEdgeToEdge)', Welcome.json '$(wjson)'" bash -c "[[ -z \$0 && -z \$1 && ! -e '$(wpath)' ]]" "$(pref LadybirdSidebarOnRight)" "$(pref LadybirdPageEdgeToEdge)"
expect "the-spaces-colour-isnt-written-yet" "Sidebar.json has $LCOLOR" bash -c "! grep -q '\"$LCOLOR\"' <<<\"\$0\"" "$(themes)"
go primary
# LAD-73's chapters after Yours: Spaces, Pins (only with frequent sites), Search, Privacy, Links (unless Spinne is the
# default browser already), then Finish and Keep.
seen=""; NSPACES=1
for _ in 1 2 3 4 5 6 7 8; do
    ch="$(wv)"; ch="${ch%%:*}"
    case "$ch" in
    spaces)
        r0="$("$D" "$P" count welcome-space-row 2>/dev/null)"
        expect "spaces-lists-the-first-space" "rows ${r0:-0}" test "${r0:-0}" -ge 1
        expect "spaces-offers-sign-ins" "no welcome-space-sign-ins" has welcome-space-sign-ins
        "$D" "$P" press welcome-new-space >/dev/null 2>&1
        expect "new-space-adds-a-row" "rows $r0 then $("$D" "$P" count welcome-space-row 2>/dev/null)" until_ 3 bash -c "[[ \$('$D' $P count welcome-space-row) -eq $((r0 + 1)) ]]"
        NSPACES="$("$D" "$P" count welcome-space-row 2>/dev/null)"
        expect "spaces-are-held-not-written" "saved spaces $(space_count)" bash -c "[[ \$0 -lt $NSPACES ]]" "$(space_count)" ;;
    pins)
        echo "  (pins was shown: this profile has frequent sites)" ;;
    search)
        expect "search-offers-the-engines" "no welcome-search-engine" has welcome-search-engine
        expect "and-suggestions" "no welcome-search-suggestions" has welcome-search-suggestions ;;
    privacy)
        expect "privacy-offers-ad-blocking" "no welcome-block-ads" has welcome-block-ads
        expect "and-the-first-spaces-sign-ins" "no welcome-first-space-sign-ins" has welcome-first-space-sign-ins ;;
    links)
        expect "links-buttons" "$(state)" bash -c "[[ \$0 == 'Make Default' && \$1 == 'Not Now' ]]" "$(primary)" "$(quiet)"
        go primary
        expect "make-default-never-asks-macos-in-a-test" "stderr: $(grep -i welcome "$STDERR_LOG" | head -2)" until_ 3 grep -q "Welcome: would make Spinne the default browser" "$STDERR_LOG"
        expect "and-changes-no-handler" "LaunchServices handlers changed" is "$HANDLER_BEFORE" http_handler
        seen+="links "; continue ;;
    *) break ;;
    esac
    seen+="$ch "
    go primary
done
expect "the-chapters-come-in-order" "seen: $seen" bash -c "[[ \$0 =~ ^spaces\ (pins\ )?search\ privacy\ (links\ )?$ ]]" "$seen"
expect "finish-comes-after-them" "$(state)" is "finish:0" wv
expect "finish-says-continue" "$(state)" is "Continue" primary
expect "finish-shows-the-web" "no welcome-web" has welcome-web
expect "the-dashes-say-done" "dashes '$(dashes)'" is "done" dashes
go back
expect "back-from-finish-goes-to-a-step-seen" "$(state)" bash -c "[[ \$0 == privacy:* || \$0 == links:* ]]" "$(wv)"
while [[ "$(wv)" != finish:0 ]]; do go primary || break; done
go primary
expect "keep-comes-last" "$(state)" at_ keep
expect "keep-buttons" "$(state)" bash -c "[[ \$0 == 'Start Browsing' && \$1 == 'Not Now' ]]" "$(primary)" "$(quiet)"
expect "keep-shows-the-card" "no welcome-card" has welcome-card
# The card's Save, Copy, Share and Wallpaper are never pressed here: Copy writes the clipboard and Wallpaper sets the
# real desktop picture.
expect "the-card-offers-save-copy-share-wallpaper" "missing: $(for i in welcome-card-save welcome-card-copy welcome-card-share welcome-card-wallpaper; do has $i || echo $i; done | paste -sd ' ' -)" \
    bash -c "for i in welcome-card-save welcome-card-copy welcome-card-share welcome-card-wallpaper; do '$D' $P exists \$i || exit 1; done"
go primary
expect "start-browsing-ends-it" "$(state)" gone_w 5
space_at_least() { [[ "$(space_count)" -ge "$1" ]]; }
expect "the-new-space-is-made" "saved spaces $(space_count), want $NSPACES" until_ 5 space_at_least "$NSPACES"
expect "and-the-bar-opens" "no command-bar" until_ 5 bar_open
expect "welcome-json-is-written" "Welcome.json: $(wjson)" finished
expect "the-sidebar-side-is-written" "LadybirdSidebarOnRight '$(pref LadybirdSidebarOnRight)'" is 1 pref LadybirdSidebarOnRight
expect "edge-to-edge-is-written" "LadybirdPageEdgeToEdge '$(pref LadybirdPageEdgeToEdge)'" is 1 pref LadybirdPageEdgeToEdge
expect "the-spaces-colour-is-written" "want '$LCOLOR'; themes: $(themes | grep -o -E '"[a-z]*(theme|colou?r)[a-z]*" *: *"[^"]*"' | paste -sd ' ' - | head -c 300); files: $(find "$PROFILE" -name Sidebar.json | wc -l | tr -d ' ')" until_ 5 bash -c "find '$PROFILE' -name Sidebar.json | xargs grep -q -i '\"$LCOLOR\"'"
read -r wx _ ww _ <<<"$(frame_)"; read -r ax _ _ _ <<<"$(frame address-field)"
expect "the-sidebar-is-on-the-right-now" "address field x $ax, window x $wx w $ww" test "${ax:-0}" -gt "$((wx + ww / 2))"
expect "it-never-crashes" "pid $P gone" kill -0 "$P"
quit_
launch_w "$WORK/p-first"
expect "a-second-launch-shows-nothing" "welcome there: $(state)" bash -c "sleep 4; ! '$D' $P exists welcome"
quit_
launch_w "$WORK/p-first" -LadybirdShowWelcome YES
expect "show-welcome-shows-it-anyway" "$(state)" until_ 20 shown
go quiet
expect "skip-ends-it" "$(state)" gone_w 5
quit_
forget_prefs

# ---------------------------------------------------------------------------------------------------------------------
section "2. Skip"

launch_w "$WORK/p-skip-first"
until_ 20 shown
go quiet
expect "skip-on-the-first-screen-ends-it" "$(state)" gone_w 5
expect "and-writes-welcome-json" "Welcome.json: $(wjson)" finished
quit_
launch_w "$WORK/p-skip-late"
until_ 20 shown
through_everything
choose_w welcome-sidebar-right; choose_w welcome-page-edge
SKIPCOLOR=""; for c in Forest Ocean; do lc="$(tr 'A-Z' 'a-z' <<<"$c")"; has "welcome-space-color-$c" && ! grep -q "\"$lc\"" <<<"$(themes)" && { SKIPCOLOR="$lc"; choose_w "welcome-space-color-$c"; break; }; done
go quiet
expect "skip-from-yours-ends-it" "$(state)" gone_w 5
expect "skip-writes-welcome-json" "Welcome.json: $(wjson)" finished
expect "and-applies-no-choice" "side '$(pref LadybirdSidebarOnRight)', edge '$(pref LadybirdPageEdgeToEdge)'" bash -c "[[ -z \$0 && -z \$1 ]]" "$(pref LadybirdSidebarOnRight)" "$(pref LadybirdPageEdgeToEdge)"
expect "not-even-the-colour" "picked '$SKIPCOLOR'; Sidebar.json: $(sidebar_json | head -c 300)" bash -c "[[ -n \$1 ]] && ! grep -q \"\\\"\$1\\\"\" <<<\"\$0\"" "$(themes)" "$SKIPCOLOR"
read -r wx _ ww _ <<<"$(frame_)"; read -r ax _ _ _ <<<"$(frame address-field)"
expect "the-sidebar-stays-left" "address field x $ax, window x $wx w $ww" test "${ax:-99999}" -lt "$((wx + ww / 2))"
quit_
launch_w "$WORK/p-skip-flag" -LadybirdSkipWelcome YES
expect "the-skip-flag-shows-nothing" "welcome there" bash -c "sleep 4; ! '$D' $P exists welcome"
expect "and-writes-nothing" "Welcome.json: $(wjson)" test ! -e "$(wpath)"
quit_
forget_prefs

# ---------------------------------------------------------------------------------------------------------------------
section "3. Bringing things over (a copy of Ardia's fixture home)"

launch_w "$WORK/p-bring" -LadybirdImportHome "$HOME_COPY" "${SECRET[@]}"
until_ 20 shown
through_everything
expect "with-a-browser-found-bring-comes-after-the-welcome" "$(state)" bash -c "[[ \$0 == bring:* ]]" "$(wv)"
expect "bring-in-and-start-fresh" "$(state)" bash -c "[[ \$0 == 'Bring In' && \$1 == 'Start Fresh' ]]" "$(primary)" "$(quiet)"
ns="$("$D" "$P" count welcome-import-source-row 2>/dev/null)"
if [[ "${ns:-0}" -gt 1 ]]; then
    sel="$(for i in $(seq 1 "$ns"); do [[ "$("$D" "$P" nth welcome-import-source-row "$i" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" || $1 == "AXValueDescription" { print $2 }')" == selected ]] && echo "$i"; done | wc -l | tr -d ' ')"
    expect "one-source-is-selected" "$ns sources, $sel selected" test "$sel" -eq 1
fi
expect "four-counts" "count rows: $("$D" "$P" labels welcome-import-count 2>/dev/null | paste -sd ';' -)" bash -c "[[ \$('$D' $P labels welcome-import-count | paste -sd ';' -) == 'Bookmarks;History;Passwords;Sign-ins' ]]"
counts() { local i; for i in 1 2 3 4; do "$D" "$P" nth welcome-import-count "$i" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" || $1 == "AXValueDescription" { print $2; exit }'; done | paste -sd ' ' -; }
expect "they-finish-counting" "counts '$(counts)'" until_ 20 bash -c "v=\$(for i in 1 2 3 4; do '$D' $P nth welcome-import-count \$i attrs | awk -F '\t' '\$1 == \"AXValue\" || \$1 == \"AXValueDescription\" { print \$2; exit }'; done | paste -sd ' ' -); [[ -n \$v && \$v != *counting* ]]"
expect "each-is-a-number-or-none" "counts '$(counts)'" bash -c "for c in \$0; do [[ \$c =~ ^([0-9]+|none)$ ]] || exit 1; done" "$(counts)"
expect "some-bookmarks-to-bring" "counts '$(counts)'" bash -c "[[ \${0%% *} =~ ^[1-9] ]]" "$(counts)"
expect "counting-imports-nothing" "history $(history_count), folders '$(imported_folders)'" bash -c "[[ \$0 == 0 && -z \$1 ]]" "$(history_count)" "$(imported_folders)"
expect "counting-touches-no-keychain" "login keychain changed" is "$LOGIN_BEFORE" login_items
go primary
expect "bring-in-moves-on" "$(state)" bash -c "[[ \$0 == yours:* ]]" "$(wv)"
expect "the-import-lands-behind-it" "history $(history_count), folders '$(imported_folders)'" until_ 60 bash -c "[[ -n \$(find '$PROFILE' -name Bookmarks.json -exec grep -l 'Imported from' {} \;) ]]"
sleep 3
h1="$(history_count)"; f1="$(imported_folders)"
expect "bring-in-is-recorded-at-once" "Welcome.json: $(wjson)" test "$(brought_in)" -ge 1
expect "but-not-as-finished" "Welcome.json: $(wjson)" bash -c "! python3 -I -c 'import json, sys; sys.exit(0 if \"finished\" in json.load(open(sys.argv[1])) else 1)' '$(wpath)'"
expect "the-record-holds-only-paths" "Welcome.json: $(wjson)" bash -c "! grep -q -i -E 'https?:|bookmark|password|cookie' '$(wpath)'"
go back
expect "back-to-bring" "$(state)" bash -c "[[ \$0 == bring:* ]]" "$(wv)"
expect "now-it-says-continue" "$(state)" is "Continue" primary
go primary; sleep 3
expect "continue-there-imports-nothing-again" "history $h1 then $(history_count), folders '$f1' then '$(imported_folders)'" bash -c "[[ \$0 == '$h1' && \$1 == '$f1' ]]" "$(history_count)" "$(imported_folders)"
go quiet
expect "skip-after-bring-in-ends-it" "$(state)" gone_w 5
sleep 2
expect "and-keeps-the-import" "history $h1 then $(history_count), folders '$f1' then '$(imported_folders)'" bash -c "[[ \$0 == '$h1' && \$1 == '$f1' ]]" "$(history_count)" "$(imported_folders)"
expect "skip-there-writes-welcome-json-too" "Welcome.json: $(wjson)" finished
expect "keeping-what-was-brought-in" "Welcome.json: $(wjson)" test "$(brought_in)" -ge 1
quit_
# A replay never brings the same source in again: its counts, with Continue.
launch_w "$WORK/p-bring" -LadybirdImportHome "$HOME_COPY" "${SECRET[@]}" -LadybirdShowWelcome YES
until_ 20 shown; through_everything
expect "a-replay-reaches-bring" "$(state)" bash -c "[[ \$0 == bring:* ]]" "$(wv)"
expect "the-source-brought-in-says-continue" "$(state)" is "Continue" primary
go primary; sleep 4
expect "and-a-replay-imports-nothing-again" "history $h1 then $(history_count), folders '$f1' then '$(imported_folders)'" bash -c "[[ \$0 == '$h1' && \$1 == '$f1' ]]" "$(history_count)" "$(imported_folders)"
go quiet; gone_w 5
quit_
launch_w "$WORK/p-bring-only" -LadybirdImportHome "$HOME_COPY" "${SECRET[@]}"
until_ 20 shown; through_everything
until_ 20 bash -c "! '$D' $P nth welcome-import-count 1 attrs | grep -q counting"
go primary
until_ 10 test "$(brought_in)" -ge 1
quit_
launch_w "$WORK/p-bring-only" -LadybirdImportHome "$HOME_COPY" "${SECRET[@]}"
expect "a-record-of-bring-in-alone-isnt-finished" "Welcome.json: $(wjson); $(state)" until_ 20 shown
go quiet; gone_w 5; quit_
# Start Fresh brings nothing, and Finish says what came when something did.
launch_w "$WORK/p-fresh" -LadybirdImportHome "$HOME_COPY" "${SECRET[@]}"
until_ 20 shown; through_everything
go quiet
expect "start-fresh-moves-on" "$(state)" bash -c "[[ \$0 == yours:* ]]" "$(wv)"
sleep 3
expect "and-brings-nothing" "history $(history_count), folders '$(imported_folders)'" bash -c "[[ \$0 == 0 && -z \$1 ]]" "$(history_count)" "$(imported_folders)"
go quiet; gone_w 5; quit_
launch_w "$WORK/p-bring-finish" -LadybirdImportHome "$HOME_COPY" "${SECRET[@]}"
until_ 20 shown; through_everything
until_ 20 bash -c "! '$D' $P nth welcome-import-count 1 attrs | grep -q counting"
go primary
while [[ "$(wv)" != finish:0 ]]; do go primary || break; done
expect "finish-says-what-came" "line '$(wline)'" until_ 30 bash -c "[[ \$('$D' $P read welcome-chapter-line) =~ [0-9] ]]"
go primary; gone_w 5
quit_
expect "the-fixture-home-is-only-read" "checksum $HOME_SUM then $(tree_sum)" is "$HOME_SUM" tree_sum
expect "the-login-keychain-is-untouched" "login keychain items changed" is "$LOGIN_BEFORE" login_items
forget_prefs

# ---------------------------------------------------------------------------------------------------------------------
section "4. Replay"

launch_w "$WORK/p-first" -LadybirdSkipWelcome YES
expect "the-help-menu-has-welcome" "Help: $("$D" "$P" menu-items Help 2>/dev/null | cut -f1 | paste -sd ';' -)" bash -c "'$D' $P menu-items Help | cut -f1 | grep -q -x 'Welcome to Spinne'"
expect "beside-what-was-there" "Help: $("$D" "$P" menu-items Help 2>/dev/null | cut -f1 | paste -sd ';' -)" bash -c "[[ \$('$D' $P menu-items Help | cut -f1 | grep -v -x 'Welcome to Spinne' | grep -c .) -ge 1 ]]"
open_new
"$D" "$P" type command-bar-field "welcome" >/dev/null 2>&1; sleep 0.8
n="$(bar_labels | grep -n -x 'Welcome to Spinne' | head -1 | cut -d: -f1)"
expect "the-command-bar-offers-it" "rows: $(bar_labels | paste -sd ';' -)" test -n "$n"
[[ -n "$n" ]] && "$D" "$P" nth command-bar-row "$n" press >/dev/null 2>&1
expect "it-replays-even-with-the-skip-flag" "$(state)" until_ 10 shown
expect "from-the-start" "$(state)" is "welcome:0" wv
go primary
go quiet
expect "skip-ends-a-replay-at-once" "$(state)" gone_w 5
expect "the-replay-changes-no-choice" "side '$(pref LadybirdSidebarOnRight)', edge '$(pref LadybirdPageEdgeToEdge)'" bash -c "[[ -z \$0 && -z \$1 ]]" "$(pref LadybirdSidebarOnRight)" "$(pref LadybirdPageEdgeToEdge)"
quit_
launch_w "$WORK/p-private" -LadybirdSkipWelcome YES --new-window --private "$B/a.html"
until_ 15 bash -c "'$D' $P window-title | grep -q '(Private)'"
expect "no-welcome-over-a-private-window" "welcome there" bash -c "sleep 2; ! '$D' $P exists welcome"
open_new
"$D" "$P" type command-bar-field "welcome" >/dev/null 2>&1; sleep 0.8
expect "not-offered-in-a-private-window" "rows: $(bar_labels | paste -sd ';' -)" bash -c "! '$D' $P labels command-bar-row | grep -q -x 'Welcome to Spinne'"
quit_

if [[ "${FOCUS_OK:-}" == 1 ]]; then
    section "5. Keys (focused)"
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    k() { "$X" key "$P" "$@"; sleep 0.4; }
    launch_w "$WORK/p-keys"
    until_ 20 shown
    "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && break; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    k return
    expect "return-presses-the-primary" "$(state)" until_ 3 at_ yours
    k return
    expect "again" "$(state)" until_ 3 at_ spaces
    k escape
    expect "escape-goes-back" "$(state)" until_ 3 at_ yours
    k return
    k "[" cmd
    expect "command-bracket-goes-back" "$(state)" until_ 3 at_ yours
    k escape
    expect "back-to-welcome" "$(state)" until_ 3 is "welcome:0" wv
    k escape
    expect "escape-on-the-first-beat-stays" "$(state)" bash -c "sleep 0.5; [[ \$('$D' $P nth welcome 1 attrs | awk -F '\t' '\$1 == \"AXValue\" || \$1 == \"AXValueDescription\" { print \$2; exit }') == welcome:0 ]]"
    go quiet; gone_w 5
    quit_
    forget_prefs
fi

# ---------------------------------------------------------------------------------------------------------------------
section "6. Nothing left behind"

expect "no-http-handler-changed" "LaunchServices handlers changed" is "$HANDLER_BEFORE" http_handler
expect "no-secret-in-stderr" "the fixture's Safe Storage secret is in $(grep -l ardia-fixture-secret "$WORK"/stderr-*.log 2>/dev/null | head -2 | paste -sd ' ' -)" bash -c "! grep -q -E 'ardia-fixture-secret' '$WORK'/stderr-*.log"
sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
