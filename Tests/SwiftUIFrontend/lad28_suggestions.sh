#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-28 (address bar suggestions and autocomplete): visits in tabs that aren't
# private go into the profile's history, with their titles; typing in the address field shows matching pages from it
# under the field, and a row goes where it says; inline completion fills in a visited address, selected, and ⌫ takes it
# back for good; ↓ and ↑ move through the rows, and Return goes to the chosen one; Escape closes the rows first and then
# goes back to the page's address; a private window records nothing. The builder must not edit this file. If a check is
# wrong, message the tester.
#
# Sections 1-2 work through accessibility in the background. Section 3 types into the app, so it takes over the mouse
# and keyboard and runs only with FOCUS_OK=1, given the user's OK.
#
# Not tested: bookmarks (LAD-31), and the search engine's own suggestions (they need a network search engine).
#
# Usage: Tests/SwiftUIFrontend/lad28_suggestions.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad28-tests.XXXXXX")"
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

echo "LAD-28 acceptance suite"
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
history_db() { find "$PROFILE" -name History.db 2>/dev/null | head -1; }
# history <sql>: runs a query on a copy of the history store (with its -wal, if a running app has one).
history() {
    local db f
    db="$(history_db)"
    [[ -n "$db" ]] || return 1
    rm -rf "$WORK/history-copy"; mkdir -p "$WORK/history-copy"
    for f in "$db" "$db-wal"; do [[ -f "$f" ]] && cp "$f" "$WORK/history-copy/"; done
    sqlite3 "$WORK/history-copy/History.db" "$1" 2>/dev/null
}
history_has() { history "SELECT url || '|' || title FROM History" | grep -q -x -F -- "$1"; }
sugg() { "$D" "$P" labels address-suggestion 2>/dev/null | paste -sd '|' -; }
sugg_has() { "$D" "$P" labels address-suggestion 2>/dev/null | grep -q -x -F -- "$1"; }
sugg_of() { "$D" "$P" labels address-suggestion 2>/dev/null | grep -n -x -F -- "$1" | head -1 | cut -d: -f1; }
sugg_help() { "$D" "$P" nth address-suggestion "$1" help 2>/dev/null; }
sugg_sel() { "$D" "$P" selected address-suggestion 2>/dev/null; }
typed() { "$D" "$P" type address-field "$1" >/dev/null 2>&1; }
rows_up() { appears 50 address-suggestions; }
rows_gone() { gone "${1:-3}" address-suggestions; }
url_is() { [[ "$(read_ tab-url)" == "$1" ]]; }
requested() { grep -q -x -F -- "$1" "$WORK/requests.log"; }

section "1. History"

relaunch "$B/w/zebra.html" || fail "app-starts"
expect "first-page-loads" "$(show)" wait_for 15 tab-title "Zebra page"
for name in Zebu Apple Giraffe; do load_ "$B/w/$(echo "$name" | tr A-Z a-z).html" "$name page" || fail "loads-$name" "$(show)"; done
load_ "$B/w/late-owl.html" "Owl late" || fail "loads-late-owl" "$(show)"
load_ "$B/w/zebra.html" "Zebra page"
sleep 1
expect "history-store-exists" "no History.db under $PROFILE: $(find "$PROFILE" -maxdepth 3 | head -20 | tr '\n' ' ')" test -n "$(history_db)"
expect "history-records-a-visit-with-its-title" "history: $(history "SELECT url || '|' || title FROM History" | paste -sd ' ' -)" \
    history_has "$B/w/zebu.html|Zebu page"
expect "history-takes-a-later-title" "history: $(history "SELECT url || '|' || title FROM History WHERE url LIKE '%late%'")" \
    history_has "$B/w/late-owl.html|Owl late"
z_count="$(history "SELECT visit_count FROM History WHERE url = '$B/w/zebra.html'")"
expect "history-counts-visits" "zebra.html visit_count '${z_count}'" test "${z_count:-0}" -ge 2

section "2. Suggestions (accessibility)"

expect "no-rows-while-not-editing" "rows: $(sugg)" bash -c "! '$D' $P exists address-suggestions"
typed "$SITE/w/ze"
expect "typing-shows-rows" "field '$(read_ address-field)'" rows_up
expect "rows-suggest-visited-matches" "rows: $(sugg)" bash -c "'$D' $P labels address-suggestion | grep -q -x 'Zebra page' && '$D' $P labels address-suggestion | grep -q -x 'Zebu page'"
expect "rows-leave-out-what-does-not-match" "rows: $(sugg)" bash -c "! '$D' $P labels address-suggestion | grep -q -E -x 'Apple page|Giraffe page|Owl late'"
zr="$(sugg_of "Zebra page")"
expect "a-row-says-its-address" "Zebra row ${zr:-?} help '$(sugg_help "${zr:-1}")'" bash -c "[[ \"\$('$D' $P nth address-suggestion ${zr:-1} help)\" == *w/zebra.html* ]]"
load_ "$B/w/apple.html" "Apple page"
typed "$SITE/w/zeb"; rows_up
zr="$(sugg_of "Zebu page")"
"$D" "$P" nth address-suggestion "${zr:-1}" press >/dev/null 2>&1
expect "pressing-a-row-goes-there" "row ${zr:-?}; $(show)" wait_for 10 tab-title "Zebu page"
expect "choosing-closes-the-rows" "rows: $(sugg)" rows_gone
expect "the-field-shows-the-site-after" "$(show)" wait_for 3 address-field "$SITE"
typed "Owl"
expect "a-title-word-finds-the-page" "rows: $(rows_up; sugg)" until_ 5 sugg_has "Owl late"
typed "qzxvkj"
sleep 1
expect "nothing-visited-matches-nonsense" "rows: $(sugg)" bash -c "! '$D' $P labels address-suggestion | grep -q -E 'page|late'"
typed "$SITE/w/ze"; rows_up
typed ""
expect "an-empty-field-has-no-rows" "rows: $(sugg)" rows_gone
typed "$SITE/w/ze"; rows_up
leave_field
expect "leaving-the-field-closes-the-rows" "rows: $(sugg)" rows_gone
submit "$SITE/w/zebra.html?x=1" >/dev/null 2>&1
expect "an-exact-address-goes-there" "$(show)" until_ 10 url_is "$B/w/zebra.html?x=1"
submit "ladybird swiftui" >/dev/null 2>&1
# A fresh profile searches Google (the user's choice, 2026-12-09).
# Google may answer with its captcha page (/sorry/…continue=<the search>); the search was still made.
google_search() { [[ "$(read_ tab-url)" == https://www.google.com/search\?*q=ladybird* || "$(read_ tab-url)" == https://www.google.com/sorry/*search%3Fq%3Dladybird* ]]; }
expect "words-search-google" "$(show)" until_ 10 google_search
expect "visiting-settings-records-no-history" "$(history "SELECT url FROM History WHERE url LIKE 'about:%'" | paste -sd ' ' -)" \
    test -z "$(history "SELECT url FROM History WHERE url LIKE 'about:%'")"
quit_
relaunch "$B/a.html" || fail "app-restarts"
wait_for 15 tab-title "Page A"
typed "$SITE/w/ze"; rows_up
expect "history-survives-a-relaunch" "rows: $(sugg)" until_ 5 sugg_has "Zebra page"
leave_field

section "3. Keys, mouse and private windows (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
    quit_
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    front() { "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done; return 1; }
    front || fail "app-comes-to-the-front"
    k() { "$X" key "$P" "$@"; sleep 0.25; }
    t() { "$X" type "$P" "$1"; sleep 0.8; }
    field() { read_ address-field; }
    in_field() { [[ "$("$D" "$P" focused address-field 2>/dev/null)" == yes ]]; }
    # LAD-55: ⌘L opens the command bar now, so the sidebar's field gets the keyboard directly (as a click in it would),
    # its text all selected; then the text is typed as a person would. lad55 checks ⌘L itself.
    # edit: clicks into the sidebar field as a user would (an AX focus alone may not reach SwiftUI's focus state),
    # selects all and types with real keys.
    edit() {
        local fx fy fw fh; read -r fx fy fw fh <<<"$(frame address-field)"
        "$X" click "$P" $((fx + fw / 2)) $((fy + fh / 2)); sleep 0.3
        k a cmd; t "$1"
    }

    "$D" "$P" focus address-field >/dev/null 2>&1
    expect "the-sidebar-field-takes-the-keyboard" "focused: $("$D" "$P" focused address-field)" until_ 2 in_field
    k escape; k escape

    # Inline completion. As upstream's omnibox does, text that is already an address (an IP, or any host with a port)
    # goes where it says and is never completed; completion fills in while the text isn't yet one. So the visited page
    # is on "localhost:PORT", typed twice, and the typed text is "localh".
    LH="localhost:$PORT"
    # Inline completion needs a strong intent: two typed visits to the site (AutocompleteRanker's has_strong_intent).
    submit "http://$LH/a.html" >/dev/null 2>&1; wait_for 10 tab-title "Page A"
    submit "http://$LH/w/giraffe.html" >/dev/null 2>&1; wait_for 10 tab-title "Giraffe page"
    sel_() { "$D" "$P" selection address-field 2>/dev/null; }
    completed() { local v; v="$(field)"; [[ "$v" == localh?* && "$v" == "localh$(sel_)" && -n "$(sel_)" ]]; }
    edit "localh"
    expect "inline-completion-fills-in-a-visited-address" "field '$(field)', selected '$(sel_)'; rows $(sugg)" until_ 2 completed
    expect "the-completion-is-the-visited-host" "field '$(field)'" bash -c "[[ \$0 == localhost:$PORT* ]]" "$(field)"
    k return
    expect "return-goes-to-the-completed-address" "$(show)" until_ 10 bash -c "[[ \$('$D' $P read tab-url) == http://$LH/* ]]"

    edit "localh"; until_ 2 completed
    k delete
    v1="$(field)"; sleep 1; v2="$(field)"
    expect "backspace-takes-the-completion-back" "field '$v1'" test "$v1" == "localh"
    expect "it-does-not-complete-again" "field a second later '$v2'" test "$v2" == "localh"
    k escape; k escape

    edit "localh"; until_ 2 completed; full="$(field)"
    k right
    expect "right-arrow-takes-the-completion" "field '$(field)', selected '$(sel_)' (completed '$full')" bash -c "[[ \$0 == '$full' && -z \$1 ]]" "$(field)" "$(sel_)"
    k escape; k escape

    # Rows by keyboard.
    edit "$SITE/w/ze"; rows_up
    n_rows="$("$D" "$P" count address-suggestion)"
    k down; s1="$(sugg_sel)"
    k down; s2="$(sugg_sel)"
    k up; s3="$(sugg_sel)"
    k down; s4="$(sugg_sel)"
    expect "down-selects-a-row" "rows $n_rows: $(sugg); selected after ↓: '$s1'" test -n "$s1"
    expect "down-again-selects-the-next" "selected after ↓ '$s1', after ↓↓ '$s2'" test "${s2:-0}" == "$(( ${s1:-0} + 1 ))"
    expect "up-goes-back" "selected after ↓↓↑ '$s3', was '$s1'" test "$s3" == "$s1"
    want="$(sugg_help "${s4:-1}")"
    k return
    expect "return-goes-to-the-selected-row" "row ${s4:-?} says '$want'; $(show)" \
        bash -c "sleep 2; u=\$('$D' $P read tab-url); [[ -n '$want' && \"\$u\" == *'${want##*/}' ]]"

    # Escape.
    edit "$SITE/w/ze"; rows_up
    k delete # no completion, so the text is just what was typed
    k escape
    expect "escape-closes-the-rows-first" "rows: $(sugg)" rows_gone 2
    expect "the-text-stays" "field '$(field)'" test "$(field)" == "$SITE/w/z"
    expect "the-field-keeps-focus" "focused: $("$D" "$P" focused address-field)" in_field
    k escape
    expect "a-second-escape-goes-back-to-the-site" "field '$(field)'; $(show)" until_ 2 is "$(read_ tab-url | sed -E 's#^https?://##; s#/.*##')" field

    # The mouse.
    edit "$SITE/w/zeb"; rows_up
    zr="$(sugg_of "Zebra page")"
    read -r rx ry rw rh <<<"$("$D" "$P" nth address-suggestion "${zr:-1}" frame 2>/dev/null)"
    "$X" click "$P" $((rx + rw / 2)) $((ry + rh / 2))
    expect "clicking-a-row-goes-there" "row ${zr:-?} at ${rx:-?},${ry:-?}; $(show)" wait_for 10 tab-title "Zebra page"
    read -r px py pw ph <<<"$(frame page-view)"
    edit "$SITE/w/ze"; rows_up
    "$X" click "$P" $((px + pw / 2)) $((py + ph / 2)); sleep 0.5
    expect "clicking-the-page-closes-the-rows" "rows: $(sugg)" rows_gone

    # Typing fast, and an accent.
    k l cmd; "$X" type "$P" "$SITE/w/fast-and-unvisited-name.html"; k return
    expect "fast-typing-loses-nothing" "$(show)" wait_for 10 tab-title "Fast-and-unvisited-name page"
    # ⌘L opens the command bar with the address selected, so the accent lands in its field.
    bar_field_() { "$D" "$P" nth command-bar-field 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; }
    k l cmd; sleep 0.5; t "caf"; k e opt; k e
    expect "an-accent-types-in-the-field" "bar field '$(bar_field_)'" until_ 2 is "café" bar_field_
    k escape; k escape
    k escape; k escape

    # A private window records nothing.
    k n cmd,shift
    until_ 5 bash -c "'$D' $P window-titles | grep -q '(Private)'"
    sleep 0.5
    "$X" type "$P" "$B/w/secret.html"; k return
    until_ 10 bash -c "'$D' $P window-titles | grep -q 'Secret page'"
    sleep 1
    expect "a-private-window-records-no-history" "$(history "SELECT url FROM History WHERE url LIKE '%secret%'")" \
        test -z "$(history "SELECT url FROM History WHERE url LIKE '%secret%'")"
    k w cmd
    expect "typing-never-crashes" "pid $P gone" kill -0 "$P"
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
