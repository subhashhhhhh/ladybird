#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-32 (downloads, history and the about: pages the UI answers): a download lands
# whole in ~/Downloads without leaving the page; the Spaces row gains a downloads button that tells its progress and
# opens about:downloads; a private window's downloads are its own; about:history, about:downloads and about:version are
# answered (no web_ui_* or download_* message goes unhandled). The builder must not edit this file. If a check is wrong,
# message the tester.
#
# It works through accessibility in the background. Downloads go to the real ~/Downloads, under names unique to this
# run (lad32-<pid>-*), which the suite deletes.
#
# Not tested: the pages' content (AX doesn't read page text), the save panel and the "saved to" alert, pause, resume,
# cancel, Open and Show in Finder (they need real clicks).
#
# Usage: Tests/SwiftUIFrontend/lad32_downloads.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad32-tests.XXXXXX")"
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

echo "LAD-32 acceptance suite"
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
DL="$HOME/Downloads"
TAG="lad32-$$"
trap 'rm -f "$DL/$TAG"-* 2>/dev/null; cleanup' EXIT
file_ok() { [[ -f "$DL/$1" && "$(stat -f %z "$DL/$1" 2>/dev/null)" == 200000 ]]; }
button() { has downloads-button; }
bvalue() { "$D" "$P" read downloads-button 2>/dev/null; }
bhelp() { "$D" "$P" help downloads-button 2>/dev/null; }
url_is() { [[ "$(read_ tab-url)" == "$1" ]]; }
P_() { AXDRIVER_WINDOW='(Private)' "$D" "$P" "$@" 2>/dev/null; }

section "1. A download"

relaunch "$B/a.html" || fail "app-starts"
wait_for 15 tab-title "Page A" || fail "first-page-loads" "$(show)"
# LAD-66: the downloads button is always at the left of the Space switcher, even before a download.
expect "the-downloads-button-is-always-there" "no downloads-button" has downloads-button
unhandled_help="$("$D" "$P" help hub-unhandled-messages 2>/dev/null)"
expect "web-ui-and-download-messages-are-handled" "unhandled: '$unhandled_help'" bash -c "! grep -q -E 'web_ui_|download_' <<<'$unhandled_help'"
submit "$B/dl/$TAG-one.bin" >/dev/null 2>&1
expect "the-file-lands-whole-in-downloads" "in ~/Downloads: $(ls "$DL" | grep "$TAG" | paste -sd ' ' -); size $(stat -f %z "$DL/$TAG-one.bin" 2>/dev/null)" until_ 15 file_ok "$TAG-one.bin"
expect "the-file-is-byte-for-byte" "cmp differs" bash -c "python3 -I -c 'import sys; sys.stdout.buffer.write(bytes(i % 251 for i in range(200000)))' | cmp -s - '$DL/$TAG-one.bin'"
expect "a-download-does-not-leave-the-page" "$(show)" bash -c "[[ \$('$D' $P read tab-title) == 'Page A' ]]"
expect "the-downloads-button-appears" "no downloads-button" until_ 5 button
expect "the-button-is-labelled" "label: $("$D" "$P" nth downloads-button 1 attrs 2>/dev/null | grep -E '^AX(Title|Description|AttributedDescription)' | cut -c1-60 | tr '\t\n' '= ')" \
    bash -c "'$D' $P nth downloads-button 1 attrs | grep -E '^AX(Title|Description|AttributedDescription)'$'\t''Downloads'"
raw_value() { "$D" "$P" nth downloads-button 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'; }
expect "a-finished-download-leaves-no-value" "AXValue '$(raw_value)' (VoiceOver would read it after the label)" test -z "$(raw_value)"
expect "the-button-tells-it-finished" "value '$(bvalue)', help '$(bhelp)'" until_ 5 bash -c "[[ \$('$D' $P read downloads-button) != *%* ]]"

section "2. Progress"

submit "$B/dl-slow/$TAG-slow.bin" >/dev/null 2>&1
expect "the-button-tells-the-progress" "value '$(bvalue)', help '$(bhelp)'" until_ 4 bash -c "[[ \$('$D' $P read downloads-button) == *%* ]]"
echo "       while downloading: value '$(bvalue)', help '$(bhelp)'"
expect "the-slow-file-lands-whole" "size $(stat -f %z "$DL/$TAG-slow.bin" 2>/dev/null)" until_ 15 file_ok "$TAG-slow.bin"
expect "the-button-stops-showing-progress" "value '$(bvalue)'" until_ 5 bash -c "[[ \$('$D' $P read downloads-button) != *%* ]]"
expect "downloads-are-not-history" "$(find "$PROFILE" -name History.db -exec sqlite3 {} "SELECT url FROM History WHERE url LIKE '%/dl%'" \; 2>/dev/null)" \
    test -z "$(find "$PROFILE" -name History.db -exec sqlite3 {} "SELECT url FROM History WHERE url LIKE '%/dl%'" \; 2>/dev/null)"

section "3. The button and the about: pages"

# LAD-70: the button opens a panel listing the downloads; "Show All" there opens about:downloads. A popover only shows
# while the app is active, so the panel is checked with FOCUS_OK=1.
if [[ "${FOCUS_OK:-}" == 1 ]]; then
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    "$X" activate "$P" >/dev/null 2>&1; sleep 0.8
    "$D" "$P" press downloads-button >/dev/null 2>&1
    expect "the-button-opens-the-panel" "no downloads-panel" until_ 3 has downloads-panel
    expect "the-panel-lists-the-downloads" "rows: $("$D" "$P" count download-row 2>/dev/null)" bash -c "[[ \$('$D' $P count download-row) -ge 1 ]]"
    expect "a-finished-download-can-be-shown" "no download-show-button" has download-show-button
    "$D" "$P" press downloads-show-all >/dev/null 2>&1
    expect "show-all-opens-about-downloads" "$(show)" until_ 5 url_is "about:downloads"
    "$X" key "$P" escape >/dev/null 2>&1
else
    echo "  NOT RUN (the downloads panel): a popover needs the app in front. Run with FOCUS_OK=1, with the user's OK."
fi
for page in history version downloads; do
    load_ "about:$page" "" >/dev/null 2>&1; sleep 1.5
    expect "about-$page-loads" "$(show)" bash -c "[[ \$('$D' $P read tab-url) == about:$page && \$('$D' $P read tab-state) == *idle* ]]"
    expect "about-$page-has-a-title" "$(show)" test -n "$(read_ tab-title)"
done
unhandled_help="$("$D" "$P" help hub-unhandled-messages 2>/dev/null)"
expect "the-about-pages-leave-nothing-unhandled" "unhandled: '$unhandled_help'" bash -c "! grep -q -E 'web_ui_|download_' <<<'$unhandled_help'"

section "4. A file the page makes itself"

# The crash of 2026-12-11 04:38: a page's own file comes from a data: or blob: address, which has no host, and the
# app ended as it listed the download. The file must land, the app must live, and the list must have the row.
made_ok() { [[ -f "$DL/$1" && "$(cat "$DL/$1" 2>/dev/null)" == "made by the page" ]]; }
for kind in data blob; do
    rows0="$("$D" "$P" count download-row 2>/dev/null)"
    submit "$B/made-$kind/$TAG-$kind.txt" >/dev/null 2>&1
    expect "a-$kind-page-asks-for-its-download" "$(show)" wait_for 10 tab-title "Made $kind asked"
    expect "a-$kind-file-lands" "in ~/Downloads: $(ls "$DL" | grep "$TAG" | paste -sd ' ' -)" until_ 10 made_ok "$TAG-$kind.txt"
    sleep 1.5
    if kill -0 "$P" 2>/dev/null; then
        pass "the-app-lives-through-a-$kind-download"
        # Spinne's Downloads page lists it (the button's panel shows only while the app is in front).
        load_ "about:downloads" "" >/dev/null 2>&1; sleep 1.5
        listed() { local all; all="$({ "$D" "$P" labels download-row; "$D" "$P" read-all download-row; } 2>/dev/null)"; grep -q -F "$TAG-$kind.txt" <<<"$all"; }
        expect "the-$kind-download-is-listed" "rows: $({ "$D" "$P" labels download-row; "$D" "$P" read-all download-row; } 2>/dev/null | paste -sd ';' - | cut -c1-300)" until_ 4 listed
        # The row's second line says where the file came from: the page's host for a blob: address, nothing for data:.
        idx="$("$D" "$P" labels download-row 2>/dev/null | grep -n -m1 -F "$TAG-$kind.txt" | cut -d: -f1)"
        line="$("$D" "$P" nth download-row "${idx:-1}" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" || $1 == "AXValueDescription" { print $2 }' | paste -sd ' ' -)"
        if [[ $kind == blob ]]; then
            expect "the-blob-row-says-the-pages-host" "row $idx second line: '$line'" bash -c "[[ \"\$0\" == *'from 127.0.0.1'* ]]" "$line"
        else
            expect "the-data-row-names-no-host" "row $idx second line: '$line'" bash -c "[[ -n \"\$0\" && \"\$0\" != *'from '* ]]" "$line"
        fi
    else
        fail "the-app-lives-through-a-$kind-download" "pid $P ended after the download"
        sleep 4
        relaunch "$B/a.html" || fail "app-starts-again-after-the-$kind-download"
        wait_for 15 tab-title "Page A"
    fi
done

section "5. A private window"

"$D" "$P" menu File "New Private Window" >/dev/null 2>&1
if until_ 5 bash -c "'$D' $P window-titles | grep -q '(Private)'"; then
    P_ submit address-field "$B/dl/$TAG-private.bin" >/dev/null
    expect "a-private-download-lands" "size $(stat -f %z "$DL/$TAG-private.bin" 2>/dev/null)" until_ 15 file_ok "$TAG-private.bin"
    expect "the-private-window-gets-its-button" "no downloads-button" until_ 5 bash -c "AXDRIVER_WINDOW='(Private)' '$D' $P exists downloads-button"
else
    fail "a-private-window-opens" "windows: $("$D" "$P" window-titles | paste -sd ';' -)"
fi
expect "downloads-never-crash" "pid $P gone" kill -0 "$P"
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
