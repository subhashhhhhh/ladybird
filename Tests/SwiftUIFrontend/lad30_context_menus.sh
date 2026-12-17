#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-30 (the page's right-click menus, as Qt's ContextMenus.cpp): the right menu for
# a plain page, selected text, a link (web, email, phone), an image, a linked image and a field, a misspelled word's
# guesses, and each item doing what it says. A private tab offers no "Open Link in New Window". The builder must not
# edit this file. If a check is wrong, message the tester.
#
# All of it right-clicks, so it takes over the mouse and keyboard and runs only with FOCUS_OK=1, given the user's OK.
# Menu items are picked by typing their names, then Return. It saves the clipboard first and puts it back after.
#
# Not tested: the media menu's Loop, Show Controls, Picture in Picture and Full Screen items (LAD-39's suite covers
# those features), the dictionary popover itself (another process's window), and Inspect Element (LAD-45). Downloading is LAD-32's suite.
#
# Usage: Tests/SwiftUIFrontend/lad30_context_menus.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad30-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
# Only the test build's reports (by its bundle identifier; a report hides the path under the home folder): the user's
# own Spinne (/Applications) may crash while a suite runs.
crash_reports() { local f; for f in ~/Library/Logs/DiagnosticReports/Spinne-*; do [[ -f "$f" ]] && grep -q -m1 -F '"CFBundleIdentifier":"org.spinne.Spinne.Development"' "$f" 2>/dev/null && basename "$f"; done | sort; }
CRASH_REPORTS_BEFORE="$(crash_reports)"
PROFILE="$WORK/profile"
export LAD_MEDIA_DIR="$WORK/media"; mkdir -p "$LAD_MEDIA_DIR"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc=size=320x180:rate=30 -t 5 -c:v libvpx-vp9 -b:v 200k "$LAD_MEDIA_DIR/v.webm" 2>/dev/null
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

echo "LAD-30 acceptance suite"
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
section "1. Right-click menus (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this suite takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    "$X" clipboard-save "$WORK/clipboard.saved"
    trap '[[ -s "$WORK/clipboard.saved" ]] && "$X" clipboard-restore "$WORK/clipboard.saved"; cleanup' EXIT
    relaunch "$B/context.html" || fail "app-starts"
    wait_for 15 tab-title "Context" || fail "first-page-loads" "$(show)"
    front() { "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done; return 1; }
    front || fail "app-comes-to-the-front"
    k() { "$X" key "$P" "$@"; sleep 0.4; }
    read -r px py _ _ <<<"$(frame page-view)"
    menu_up() { "$D" "$P" cg-windows 2>/dev/null | grep -q '^101 '; }
    # menu_at <css x> <css y>: right-clicks there and waits for the menu.
    menu_at() { "$X" click "$P" $((px + $1)) $((py + $2)) 1; until_ 2 menu_up; sleep 0.3; }
    # The last menu's items, "|"-separated, "(off)" glued to its item.
    items() { read_ context-menu-log | sed -E 's/^context-menu: *//; s/ *\(off\)/(off)/g; s/ *\| */|/g'; }
    items_are() { local i; for i in 1 2 3 4 5 6 7 8 9 10; do [[ "$(items)" == "$1" ]] && return 0; sleep 0.2; done; return 1; }  # the log can lag the menu
    items_start() { [[ "$(items)" == "$1"* ]]; }
    pick() { "$X" type "$P" "$1"; sleep 0.3; k return; sleep 0.5; }
    close_menu() { menu_up && k escape; }
    clip() { "$X" clipboard-get; }

    expect "no-menu-logged-before-one" "log '$(read_ context-menu-log)'" test -z "$(items)"

    # A plain page, without history.
    menu_at 500 400
    expect "right-click-opens-a-menu" "on screen: $("$D" "$P" cg-windows | tr '\n' ';')" menu_up
    expect "plain-page-menu" "items '$(items)'" items_are "Back(off)|Forward(off)|Reload|-|View Page Source|-|Take Screenshot…"
    n0="$(requests /context.html)"
    pick "Reload"
    expect "reload-reloads" "requests $n0 then $(requests /context.html)" until_ 5 bash -c "[[ \$(grep -c -x /context.html '$WORK/requests.log') -gt $n0 ]]"
    wait_for 10 tab-title "Context"
    r0="$(rows)"
    menu_at 500 400; pick "View Page Source"
    expect "view-page-source-opens-a-tab" "rows $r0 then $(rows)" until_ 5 bash -c "[[ \$('$D' $P count tab-row) -eq $((r0 + 1)) ]]"
    # New tabs go to the top of the sidebar (as in Arc), so ⌘1 is the source tab: close it to return to Context.
    k w cmd; sleep 0.5; wait_for 5 tab-title "Context"

    # A word: Look Up first, with no separator after it (as in Qt). ⌃⌘D looks up the word under the pointer.
    menu_at 130 30
    # As in Safari, a right-click selects the word under it, so the menu is the selection's: Look Up first.
    expect "a-word-menu-starts-with-look-up" "items '$(items)'" items_are "Look Up|-|Copy|-|Search Google for “words”"
    pick "Look Up"; sleep 1
    expect "look-up-does-not-crash" "pid $P gone" kill -0 "$P"
    k escape; front
    "$X" move "$P" $((px + 130)) $((py + 30)); k d cmd,ctrl; sleep 1
    expect "control-command-d-does-not-crash" "pid $P gone" kill -0 "$P"
    k escape; front
    # Close any Look Up panel left over, with a click on an empty part of the page.
    "$X" click "$P" $((px + 500)) $((py + 400)); sleep 0.5; k escape; front

    # Links.
    menu_at 30 70
    expect "link-menu" "items '$(items)'" items_are "Open Link in New Tab|Open Link in New Window|Open Link in Private Window|-|Copy Link|Download Linked File|Save Link As…"
    pick "Copy Link"
    expect "copy-link-copies-the-address" "clipboard holds something else (not shown: it may be the user's)" until_ 2 is "$B/b.html" clip
    r0="$(rows)"
    menu_at 30 70; pick "Open Link in New Tab"
    expect "open-link-in-new-tab-adds-a-tab" "rows $r0 then $(rows): $(row_titles)" until_ 5 bash -c "[[ \$('$D' $P count tab-row) -eq $((r0 + 1)) ]]"
    expect "it-opens-in-the-background" "$(show)" until_ 5 is "Context" read_ tab-title
    expect "the-new-tab-loads-the-link" "rows: $(row_titles)" until_ 10 bash -c "'$D' $P read-all tab-row | grep -q -x 'Page B'"
    w0="$("$D" "$P" windows)"
    menu_at 30 70; pick "Open Link in New Window"
    expect "open-link-in-new-window-opens-a-window" "windows $w0 then $("$D" "$P" windows)" until_ 5 bash -c "[[ \$('$D' $P windows) -eq $((w0 + 1)) ]]"
    until_ 5 bash -c "'$D' $P window-titles | grep -q 'Page B'" && AXDRIVER_WINDOW="Page B" "$D" "$P" close-window >/dev/null 2>&1
    sleep 0.5; front
    menu_at 30 110
    expect "email-link-menu-copies-the-address" "items '$(items)'" bash -c "[[ \$0 == *'Copy Email Address'* && \$0 != *'Copy Link'* ]]" "$(items)"
    pick "Copy Email Address"
    expect "copy-email-address-leaves-out-mailto" "clipboard holds something else (not shown: it may be the user's)" until_ 2 is "someone@example.com" clip
    menu_at 30 150
    expect "phone-link-menu-copies-the-number" "items '$(items)'" bash -c "[[ \$0 == *'Copy Phone Number'* ]]" "$(items)"
    pick "Copy Phone Number"
    expect "copy-phone-number-leaves-out-tel" "clipboard holds something else (not shown: it may be the user's)" until_ 2 is "+15550100" clip

    # Images.
    menu_at 40 200
    expect "image-menu" "items '$(items)'" items_are "Open Image in New Tab|Open Image|-|Copy Image|Copy Image Address|Save Image As…"
    pick "Copy Image Address"
    expect "copy-image-address" "clipboard holds something else (not shown: it may be the user's)" until_ 2 is "$B/red.png" clip
    menu_at 40 200; pick "Copy Image"
    expect "copy-image-puts-an-image-on-the-clipboard" "types: $("$X" clipboard-types)" bash -c "'$X' clipboard-types | grep -q -E 'png|tiff'"
    menu_at 120 200
    expect "a-linked-image-has-link-items-first" "items '$(items)'" items_start "Open Link in New Tab|"
    expect "and-image-items-after" "items '$(items)'" bash -c "[[ \$0 == *'Copy Image Address|Save Image As…' ]]" "$(items)"
    close_menu

    # A field, and spelling.
    "$X" clipboard-set "pasted"
    menu_at 250 255
    expect "field-menu-has-the-edit-items" "items '$(items)'" bash -c "[[ \$0 == *'Cut|Copy|Paste|Paste and Match Style|Select All'* ]]" "$(items)"
    pick "Select All"; sleep 0.3
    menu_at 250 255; pick "Paste"
    expect "paste-pastes-into-the-field" "value '$(value_of i)'" until_ 3 is "pasted" value_of i
    k a cmd; "$X" type "$P" "teh word"; sleep 2
    menu_at 30 255
    expect "a-misspelled-word-puts-guesses-first" "items '$(items)'" bash -c "[[ \$0 == the\|* || \$0 == *\|the\|* ]] && [[ \$0 == *'Ignore Spelling'* && \$0 == *'Learn Spelling'* ]]" "$(items)"
    "$X" key "$P" down; k return; sleep 0.5 # the first item, a guess
    expect "choosing-a-guess-replaces-the-word" "value '$(value_of i)'" until_ 3 bash -c "[[ \$0 != teh* ]]" "$(value_of i)"

    # Selected text.
    load_ "$B/context.html?sel" "Context"
    sleep 0.5
    menu_at 40 30
    expect "selected-text-menu-starts-with-look-up-then-copy" "items '$(items)'" items_start "Look Up|-|Copy"
    pick "Copy"
    expect "copy-copies-the-selection" "clipboard holds something else (not shown: it may be the user's)" until_ 2 is "selectable" clip

    # After a menu closes (Escape), the page doesn't think the right button is still down: a drag selects, a click follows.
    menu_at 500 400; k escape; sleep 0.3
    "$X" drag "$P" $((px + 22)) $((py + 30)) $((px + 140)) $((py + 30)) 20; sleep 0.5
    expect "a-drag-selects-after-a-menu" "selection '$(events_of selection doc | tail -1)'" until_ 2 bash -c "[[ \$0 == *selectable* ]]" "$(events_of selection doc | tail -1)"
    menu_at 500 400; k escape; sleep 0.3
    "$X" click "$P" $((px + 30)) $((py + 70))
    expect "a-click-follows-a-link-after-a-menu" "$(show)" wait_for 10 tab-title "Page B"
    load_ "$B/context.html" "Context"

    # Back, with history.
    load_ "$B/a.html" "Page A"
    read -r px py _ _ <<<"$(frame page-view)"
    menu_at 500 400
    expect "back-is-on-with-history" "items '$(items)'" items_start "Back|"
    pick "Back"
    expect "back-goes-back" "$(show)" wait_for 10 tab-title "Context"

    # A video (muted, looping, playing, without controls).
    load_ "$B/video.html" "Video"
    until_ 10 bash -c "grep -q '^/event?kind=pip&id=video&v=playing' '$WORK/requests.log'"
    read -r px py _ _ <<<"$(frame page-view)"
    menu_at 160 90
    expect "video-menu-has-the-media-items" "items '$(items)'" bash -c "[[ \$0 == Pause\|Unmute\|Show\ Controls\|Loop* && \$0 == *'Picture in Picture'* && \$0 == *'Full Screen'* ]]" "$(items)"
    expect "video-menu-ends-with-the-address-items" "items '$(items)'" bash -c "[[ \$0 == *'|-|Open Video in New Tab|Open Video|Copy Video Address' ]]" "$(items)"
    pick "Copy Video Address"
    expect "copy-video-address" "clipboard holds something else (not shown: it may be the user's)" until_ 2 is "$B/media/v.webm" clip
    menu_at 160 90; pick "Pause"
    expect "pause-pauses" "video events: $(events_of pip video | tail -3 | paste -sd ';' -)" until_ 3 bash -c "[[ \$(grep '^/event?kind=pip&id=video&' '$WORK/requests.log' | tail -1) == *v=paused ]]"
    menu_at 160 90
    expect "a-paused-video-offers-play" "items '$(items)'" items_start "Play|"
    pick "Play"
    menu_at 160 90; pick "Unmute"
    expect "unmute-unmutes" "video events: $(events_of pip video | tail -3 | paste -sd ';' -)" until_ 3 bash -c "grep '^/event?kind=pip&id=video&' '$WORK/requests.log' | grep -q 'v=unmuted'"
    menu_at 160 90; pick "Mute"
    # The Speed row comes after Loop: ↓ five times highlights it, → steps 0.25.
    menu_at 160 90
    for _ in 1 2 3 4 5; do "$X" key "$P" down; sleep 0.15; done
    "$X" key "$P" right; sleep 0.2; "$X" key "$P" right; sleep 0.4
    expect "the-speed-row-changes-the-rate" "video events: $(events_of pip video | tail -3 | paste -sd ';' -)" until_ 3 bash -c "grep '^/event?kind=pip&id=video&' '$WORK/requests.log' | grep -q 'v=rate+1.5'"
    close_menu
    menu_at 160 90
    expect "the-speed-row-shows-the-rate" "items '$(items)'" bash -c "[[ \$0 == *'1.50×'* ]]" "$(items)"
    close_menu

    # A private window.
    k n cmd,shift
    until_ 5 bash -c "'$D' $P window-titles | grep -q '(Private)'"
    # A new window has no tab (since 2026-12-11): ⌘T opens its command bar for the address.
    sleep 0.5; k t cmd; sleep 0.4; "$X" type "$P" "$B/context.html"; k return
    until_ 10 bash -c "'$D' $P window-titles | grep -q 'Context'"; sleep 0.5
    read -r px py _ _ <<<"$(AXDRIVER_WINDOW='(Private)' "$D" "$P" frame page-view)"
    menu_at 30 70
    expect "a-private-tab-has-no-new-window-item" "items '$(AXDRIVER_WINDOW='(Private)' "$D" "$P" read context-menu-log)'" \
        bash -c "l=\$(AXDRIVER_WINDOW='(Private)' '$D' $P read context-menu-log); [[ \$l == *'Open Link in New Tab'* && \$l != *'Open Link in New Window'* ]]"
    close_menu
    expect "menus-never-crash" "pid $P gone" kill -0 "$P"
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
