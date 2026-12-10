#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-13 (the window and its sidebar: back, forward, reload, the address field, the
# site, the window title, the loading indicator, the inset page card) and LAD-14 (vertical tabs in the sidebar). The
# builder must not edit this file. If a check is wrong, message the tester.
#
# It never builds. It serves its own pages on 127.0.0.1 (lad10_server.py) and drives the app through the accessibility
# API (AXDriver.swift), which needs Accessibility permission for the terminal. The app is launched in the background
# (open -g) and is never activated: the driver fails if the app comes to the front. Launches use a temporary profile.
# It only ever signals processes it started itself, and it only sends events to those by pid.
#
# Not here, as they need the keyboard or the mouse, so the app in front (lad12_input.sh, run only with the user's OK):
# the menu shortcuts acting (⌘T, ⌘W, ⌘1–9, ⌃Tab, Clear Tabs), hovering for a row's close button, dragging to reorder.
# Menus act on the key window, which a background app doesn't have.
#
# Usage: Tests/SwiftUIFrontend/lad13_14_sidebar.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad13-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
# Only the test build's reports (by its bundle identifier; a report hides the path under the home folder): the user's
# own Spinne (/Applications) may crash while a suite runs.
crash_reports() { local f; for f in ~/Library/Logs/DiagnosticReports/Spinne-*; do [[ -f "$f" ]] && grep -q -m1 -F '"CFBundleIdentifier":"org.spinne.Spinne.Development"' "$f" 2>/dev/null && basename "$f"; done | sort; }
CRASH_REPORTS_BEFORE="$(crash_reports)"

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
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "LAD-13 and LAD-14 acceptance suite"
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

# ---------------------------------------------------------------------------------------------------------------------
section "1. The sidebar and the page card (LAD-13)"

if ! launch -ApplePersistenceIgnoreState YES --temporary-profile "$B/a.html" || ! wait_for 20 tab-title "Page A"; then
    fail "launches-with-a-page" "the app didn't start, or never showed Page A"
    exit 1
fi
pass "launches-with-a-page"
"$D" "$P" resize 1000 640 >/dev/null 2>&1
sleep 1

read -r wx wy ww wh <<<"$("$D" "$P" window-frame 2>/dev/null)"
read -r px py pw ph <<<"$(frame page-view)"
read -r ax ay aw ah <<<"$(frame address-field)"
buttons="$("$D" "$P" window-buttons 2>/dev/null)"
read -r cx cy _ _ <<<"$(echo "$buttons" | sed -n 1p)"
read -r zx _ zw _ <<<"$(echo "$buttons" | sed -n 3p)"
echo "       window $wx,$wy ${ww}x$wh; page $px,$py ${pw}x$ph; field $ax,$ay ${aw}x$ah; close button at $cx,$cy"
expect "page-is-right-of-the-sidebar" "page x $px, address field right edge $((ax + aw))" test "$px" -ge $((ax + aw))
expect "window-buttons-sit-over-the-sidebar" "zoom button right edge $((zx + zw)), page x $px" test $((zx + zw)) -le "$px"
expect "window-extends-under-the-title-bar" "page top $((py - wy)) pt below the window's top; no title bar or toolbar above it" \
    test $((py - wy)) -le 16
expect "page-is-an-inset-card" "gaps: top $((py - wy)) right $((wx + ww - px - pw)) bottom $((wy + wh - py - ph))" \
    bash -c "[[ $((py - wy)) -ge 2 && $((wx + ww - px - pw)) -ge 2 && $((wy + wh - py - ph)) -ge 2 && $((wx + ww - px - pw)) -le 24 && $((wy + wh - py - ph)) -le 24 ]]"
back_y="$(y_of tab-back)" fwd_y="$(y_of tab-forward)" reload_y="$(y_of tab-reload)"
# LAD-66: one top row: the window buttons, then the sidebar toggle, back, forward and reload on the same line.
expect "navigation-buttons-share-the-window-buttons-row" "back $back_y, window buttons $cy" bash -c "(( ${back_y:-0} - ${cy:-9999} <= 12 && ${cy:-9999} - ${back_y:-0} <= 12 ))"
expect "navigation-buttons-are-above-the-address-field" "back $back_y forward $fwd_y reload $reload_y, field $ay" \
    bash -c "[[ ${back_y:-9999} -lt $ay && ${fwd_y:-9999} -lt $ay && ${reload_y:-9999} -lt $ay ]]"
read -r bx _ _ _ <<<"$(frame tab-back)"
expect "navigation-buttons-are-in-the-sidebar" "back x $bx, page x $px" test "${bx:-9999}" -lt "$px"

# ---------------------------------------------------------------------------------------------------------------------
section "2. The window title follows the page (LAD-13)"

expect "window-title-is-the-page-title" "title '$(title)'" test "$(title)" == "Page A"
load_ "$B/b.html" "Page B"
expect "window-title-follows-a-load" "title '$(title)'" wait_cmd 3 "Page B" title
load_ "$B/js-title.html" "Before"
expect "window-title-follows-a-script-change" "title '$(title)'" wait_cmd 5 "After script" title
load_ "$B/untitled.html" ""
sleep 1
t="$(title)"
expect "untitled-page-titles-the-window-with-its-site" "title '$t'" bash -c "[[ '$t' == *127.0.0.1* ]]"
"$D" "$P" press tab-back >/dev/null 2>&1
expect "window-title-follows-back" "title '$(title)'" wait_cmd 5 "After script" title

# ---------------------------------------------------------------------------------------------------------------------
section "3. The loading indicator (LAD-13)"

expect "no-loading-indicator-when-loaded" "loading-indicator: '$(read_ loading-indicator)'" bash -c "! '$D' $P exists loading-indicator"
submit "$B/slow-3000.html" >/dev/null 2>&1
expect "loading-indicator-shows-while-loading" "no loading-indicator within 1.5 s of starting a 3 s load" appears 15 loading-indicator
expect "loading-indicator-says-loading" "label '$(read_ loading-indicator)'" test "$(read_ loading-indicator)" == "Loading"
expect "shown-tab-row-shows-loading-too" "no tab-loading-indicator in the selected row ($("$D" "$P" selected tab-row))" row "$("$D" "$P" selected tab-row)" exists tab-loading-indicator
expect "loading-indicator-goes-when-loaded" "still there 6 s later" gone 6 loading-indicator
expect "tab-row-loading-goes-when-loaded" "a row still loading" bash -c "! '$D' $P exists tab-loading-indicator"
submit "$B/slow-3000.html" >/dev/null 2>&1
appears 15 loading-indicator
"$D" "$P" press tab-reload >/dev/null 2>&1 # Reload turns into Stop while loading.
expect "loading-indicator-goes-on-stop" "still there 1.5 s after Stop" gone 1.5 loading-indicator

# ---------------------------------------------------------------------------------------------------------------------
section "4. What the address field takes (LAD-13)"

submit "127.0.0.1:$PORT/c.html" >/dev/null 2>&1
expect "address-without-scheme-loads" "state: $(show)" wait_for 10 tab-title "Page C"
submit "localhost:$PORT/b.html" >/dev/null 2>&1
expect "localhost-without-scheme-loads" "state: $(show)" wait_for 10 tab-title "Page B"
expect "field-shows-localhost-site" "field '$(read_ address-field)'" wait_for 3 address-field "$LSITE"
before="$(read_ tab-url)"
n_before="$(wc -l <"$WORK/requests.log")"
"$D" "$P" submit address-field "two words" >/dev/null 2>&1
sleep 2
# A fresh profile searches Google (the user's choice, 2026-12-09), so words go there; nothing goes to the local server.
expect "words-are-searched-with-google" "url '$(read_ tab-url)'" bash -c "[[ \$0 == https://www.google.com/search\?*q=two* || \$0 == https://www.google.com/sorry/*search%3Fq%3Dtwo* ]]" "$(read_ tab-url)"
expect "words-request-nothing-locally" "requests: $(tail -n +$((n_before + 1)) "$WORK/requests.log" | paste -sd ' ' -)" \
    test "$(wc -l <"$WORK/requests.log")" -eq "$n_before"
leave_field
expect "leaving-the-field-shows-the-page-again" "field '$(read_ address-field)'" wait_for 5 address-field "google.com"
expect "app-survives-words" "the app quit" kill -0 "$P"

finish "$P"

# ---------------------------------------------------------------------------------------------------------------------
section "5. Tabs: one per launch URL, in order, loading in the background (LAD-14)"

: >"$WORK/requests.log"
if ! launch -ApplePersistenceIgnoreState YES --temporary-profile "$B/named-ticker.html?one" "$B/named-ticker.html?two" "$B/c.html" \
    || ! wait_for 20 tab-title "Ticker one"; then
    fail "launches-with-three-pages" "never showed the first page"
    exit 1
fi
pass "launches-with-three-pages"
sleep 2
# A fresh profile opens the Welcome page first, in its own tab behind the others (as Qt does). Every temporary profile
# is fresh. Then the rows below count from after it: W is the number of Welcome rows, 0 or 1.
W=0
WP=""
if [[ "$(row 1 read)" == "Welcome" ]]; then W=1; WP="Welcome|"; fi
r() { echo $(($1 + W)); }
echo "       Welcome rows: $W"
expect "one-row-per-launch-url" "rows: $(rows) ($(row_titles))" test "$(rows)" == $((3 + W))
expect "rows-are-in-launch-order-with-titles" "rows: $(row_titles)" test "$(row_titles)" == "${WP}Ticker one|Ticker two|Page C"
expect "first-launch-url-is-shown" "url '$(read_ tab-url)'" test "$(read_ tab-url)" == "$B/named-ticker.html?one"
expect "background-tabs-load" "requests for c.html: $(requests /c.html), ticks of two: $(ticks_of two)" \
    bash -c "[[ $(requests /c.html) -ge 1 && $(ticks_of two) -ge 1 ]]"
expect "background-tabs-keep-the-app-in-the-background" "frontmost pid $(frontmost_pid), app $P" test "$(frontmost_pid)" != "$P"
sel="$("$D" "$P" selected tab-row 2>/dev/null)"
expect "shown-row-is-selected-for-accessibility" "AXSelected rows: '$sel'" test "$sel" == "$(r 1)"
expect "welcome-is-at-most-one-row-and-first" "rows: $(row_titles)" bash -c "[[ '$(row_titles | sed "s/^Welcome|//")' != *Welcome* ]]"

# ---------------------------------------------------------------------------------------------------------------------
section "6. Switching tabs by clicking a row (LAD-14)"

row "$(r 3)" press >/dev/null
expect "pressing-a-row-shows-its-tab" "url '$(read_ tab-url)'" wait_for 3 tab-url "$B/c.html"
expect "switching-updates-the-window-title" "title '$(title)'" wait_cmd 3 "Page C" title
expect "switching-updates-the-address-field" "field '$(read_ address-field)'" wait_for 3 address-field "$SITE"
sel="$("$D" "$P" selected tab-row 2>/dev/null)"
expect "selection-follows-the-shown-tab" "AXSelected rows: '$sel'" test "$sel" == "$(r 3)"
expect "hidden-tabs-keep-running" "ticks of one in 3 s while tab 3 shows: $(ticks_in one 3)" test "$(ticks_in one 3)" -ge 1
expect "fresh-tab-has-no-back" "back enabled: $("$D" "$P" enabled tab-back)" test "$("$D" "$P" enabled tab-back)" == no
load_ "$B/a.html" "Page A"
expect "row-title-follows-its-page" "rows: $(row_titles)" wait_cmd 3 "${WP}Ticker one|Ticker two|Page A" row_titles
row "$(r 2)" press >/dev/null
wait_for 3 tab-url "$B/named-ticker.html?two"
expect "history-is-per-tab" "back enabled in tab 2: $("$D" "$P" enabled tab-back)" test "$("$D" "$P" enabled tab-back)" == no
row "$(r 3)" press >/dev/null
wait_for 3 tab-url "$B/a.html"
expect "history-survives-switching" "back enabled in tab 3: $("$D" "$P" enabled tab-back)" test "$("$D" "$P" enabled tab-back)" == yes
"$D" "$P" press tab-back >/dev/null 2>&1
expect "back-in-a-switched-to-tab" "url '$(read_ tab-url)'" wait_for 5 tab-url "$B/c.html"
expect "other-tabs-untouched-by-back" "rows: $(row_titles)" wait_cmd 3 "${WP}Ticker one|Ticker two|Page C" row_titles

# A background tab loading shows in its row, not in the address field of the tab that's shown.
row "$(r 1)" press >/dev/null
wait_for 3 tab-url "$B/named-ticker.html?one"
row "$(r 3)" press >/dev/null
wait_for 3 tab-url "$B/c.html"
submit "$B/slow-3000.html" >/dev/null 2>&1
appears 15 loading-indicator
row "$(r 1)" press >/dev/null
wait_for 3 tab-url "$B/named-ticker.html?one"
expect "background-load-shows-in-its-row" "row $(r 3) has no tab-loading-indicator" row "$(r 3)" exists tab-loading-indicator
expect "background-load-not-in-the-address-field" "loading-indicator on the shown, loaded tab" bash -c "! '$D' $P exists loading-indicator"
expect "background-load-finishes" "rows: $(row_titles)" wait_cmd 8 "${WP}Ticker one|Ticker two|Slow 3000" row_titles
expect "background-load-leaves-the-shown-tab" "url '$(read_ tab-url)'" test "$(read_ tab-url)" == "$B/named-ticker.html?one"

# ---------------------------------------------------------------------------------------------------------------------
section "7. New tab from the sidebar (LAD-14)"

# The Space header is gone (the user's request): the new tab row sits between the field and the list.
y_new="$(y_of new-tab-button)" y_row="$(row "$(r 1)" frame | cut -d' ' -f2)"
expect "new-tab-sits-between-the-field-and-the-list" "field $ay…, new tab $y_new, first row $y_row" \
    bash -c "[[ ${y_new:-0} -gt ${ay:-0} && $y_new -lt ${y_row:-0} ]]"
expect "no-space-header" "space-title is there" bash -c "! '$D' $P exists space-title && ! '$D' $P exists space-menu-button"
# With no pins the pinned area is only a thin place to drop a tab on (10 pt since the redesign), with nothing drawn.
expect "no-pin-hint-without-pins" "pinned-tiles $("$D" "$P" frame pinned-tiles 2>/dev/null)" bash -c "h=\$('$D' $P frame pinned-tiles 2>/dev/null | cut -d' ' -f4); [[ -z \$h || \$h -le 12 ]]"
"$D" "$P" press new-tab-button >/dev/null 2>&1
sleep 0.4
# LAD-55: the new tab button opens the command bar, its field empty and with the keyboard.
expect "new-tab-opens-the-command-bar" "focused: $("$D" "$P" focused command-bar-field 2>&1)" test "$("$D" "$P" focused command-bar-field 2>/dev/null)" == yes
# AXValue only: "read" falls back to the placeholder when the field is empty.
bar_value_() { "$D" "$P" nth command-bar-field 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; }
expect "new-tab-field-starts-empty" "field '$(bar_value_)'" test "$(bar_value_)" == ""
leave_field
expect "abandoned-new-tab-adds-no-row" "rows: $(rows)" test "$(rows)" == $((3 + W))
expect "abandoned-new-tab-keeps-the-shown-tab" "url '$(read_ tab-url)' field '$(read_ address-field)'" \
    bash -c "[[ '$(read_ tab-url)' == '$B/named-ticker.html?one' && '$(read_ address-field)' == '$SITE' ]]"
"$D" "$P" press new-tab-button >/dev/null 2>&1
sleep 0.4
submit "$B/b.html" >/dev/null 2>&1
expect "new-tab-opens-what-was-typed" "url '$(read_ tab-url)'" wait_for 10 tab-title "Page B"
expect "new-tab-goes-after-the-shown-tab" "rows: $(row_titles)" wait_cmd 3 "${WP}Ticker one|Page B|Ticker two|Slow 3000" row_titles
expect "new-tab-is-selected" "AXSelected rows: '$("$D" "$P" selected tab-row)'" test "$("$D" "$P" selected tab-row)" == "$(r 2)"
expect "tab-it-replaced-is-still-there" "ticks of one in 2 s: $(ticks_in one 2)" test "$(ticks_in one 2)" -ge 1

# ---------------------------------------------------------------------------------------------------------------------
section "8. Closing tabs (LAD-14)"

# VoiceOver reaches what the row's right-click menu offers as actions on the row (performing it is in
# lad15_windows.sh's focused run, as it opens a window).
acts_all="$(row "$(r 2)" actions | paste -sd ';' -)"
expect "row-offers-move-to-new-window" "row actions: $acts_all" bash -c "[[ '$acts_all' == *'Move to New Window'* ]]"
expect "row-offers-close-tab" "row actions: $acts_all" bash -c "[[ '$acts_all' == *'Close Tab'* ]]"

# The close button only shows on hover. Without a mouse (VoiceOver, Switch Control, this suite), a row must still
# offer closing: a Close Tab action on the row, or the button in the accessibility tree.
acts="$(row "$(r 3)" actions | paste -sd ';' -)"
if row "$(r 3)" exists tab-close-button >/dev/null; then
    pass "a-background-tab-can-be-closed-without-hovering"
    row "$(r 3)" press tab-close-button >/dev/null
elif [[ "$acts" == *"Close"* ]]; then
    pass "a-background-tab-can-be-closed-without-hovering"
    "$D" "$P" nth tab-row "$(r 3)" act "Close Tab" >/dev/null 2>&1
else
    fail "a-background-tab-can-be-closed-without-hovering" "row $(r 3) has no tab-close-button and its actions are: $acts"
fi
if [[ "$(rows)" != $((4 + W)) ]]; then
    expect "closing-a-background-tab-removes-its-row" "rows: $(row_titles)" wait_cmd 3 "${WP}Ticker one|Page B|Slow 3000" row_titles
    sleep 1
    expect "closed-tab-stops-running" "ticks of two in 3 s after closing: $(ticks_in two 3)" test "$(ticks_in two 3)" -eq 0
    expect "closing-a-background-tab-keeps-the-shown-tab" "url '$(read_ tab-url)'" test "$(read_ tab-url)" == "$B/b.html"
fi

"$D" "$P" nth space-button "$("$D" "$P" selected space-button 2>/dev/null | awk '{print $1}')" act "Clear" >/dev/null 2>&1
expect "clear-closes-every-tab" "rows: $(rows)" wait_cmd 3 0 rows
sleep 1
expect "cleared-tabs-stop-running" "ticks of one in 3 s after Clear: $(ticks_in one 3)" test "$(ticks_in one 3)" -eq 0
expect "clear-keeps-the-window" "windows: $("$D" "$P" windows)" test "$("$D" "$P" windows)" -ge 1
expect "empty-window-shows-a-hint" "no no-tab-hint" has no-tab-hint
expect "empty-window-has-an-empty-field" "field '$(read_ address-field)'" test "$(read_ address-field)" == ""
expect "empty-window-has-no-back" "back enabled: $("$D" "$P" enabled tab-back)" test "$("$D" "$P" enabled tab-back)" == no
t="$(title)"
expect "empty-window-title-is-not-a-closed-page" "title '$t'" bash -c "[[ '$t' != 'Page B' && '$t' != Ticker* ]]"
expect "app-survives-clear" "the app quit" kill -0 "$P"
submit "$B/a.html" >/dev/null 2>&1
expect "typing-in-an-empty-window-opens-a-tab" "rows: $(rows), state: $(show)" wait_for 10 tab-title "Page A"
expect "empty-window-tab-is-one-row" "rows: $(row_titles)" test "$(row_titles)" == "Page A"
expect "hint-goes-with-a-tab" "no-tab-hint still there" bash -c "! '$D' $P exists no-tab-hint"

# ---------------------------------------------------------------------------------------------------------------------
section "9. Menus and their shortcuts (LAD-14; listed only: acting on them needs the app in front)"

"$D" "$P" menu-items "*" >"$WORK/menus.txt" 2>&1
# item <title> <shortcut>: some menu has that item with that shortcut (letters in any case).
item() { awk -F'\t' -v t="$1" -v k="$2" '$2 == t && tolower($3) == tolower(k) { found = 1 } END { exit !found }' "$WORK/menus.txt"; }
expect "menu-new-tab-cmd-t" "$(grep -i 'new tab' "$WORK/menus.txt")" item "New Tab" "⌘t"
expect "menu-open-location-cmd-l" "$(grep -i 'location' "$WORK/menus.txt")" item "Open Location…" "⌘l"
expect "menu-close-tab-cmd-w" "$(grep -i 'close' "$WORK/menus.txt")" item "Close Tab" "⌘w"
expect "menu-reload-cmd-r" "$(grep -i 'reload' "$WORK/menus.txt")" item "Reload Page" "⌘r"
expect "menu-stop-cmd-period" "$(grep -i 'stop' "$WORK/menus.txt")" item "Stop Loading" "⌘."
expect "menu-back-cmd-[" "$(grep -i 'back' "$WORK/menus.txt")" item "Back" "⌘["
expect "menu-forward-cmd-]" "$(grep -i 'forward' "$WORK/menus.txt")" item "Forward" "⌘]"
expect "menu-next-tab-ctrl-tab" "$(grep -i 'next' "$WORK/menus.txt")" item "Show Next Tab" "⌃Tab"
expect "menu-previous-tab-ctrl-shift-tab" "$(grep -i 'previous' "$WORK/menus.txt")" item "Show Previous Tab" "⌃⇧Tab"
missing=""
for n in 1 2 3 4 5 6 7 8; do item "Show Tab $n" "⌘$n" || missing+=" $n"; done
expect "menu-show-tab-1-to-8" "missing:$missing" test -z "$missing"
expect "menu-show-last-tab-cmd-9" "$(grep -i 'last' "$WORK/menus.txt")" item "Show Last Tab" "⌘9"
expect "menu-clear-tabs" "$(grep -i 'clear' "$WORK/menus.txt")" awk -F'\t' '$2 == "Clear Tabs" { found = 1 } END { exit !found }' "$WORK/menus.txt"
# NB: In a UTF-8 locale, sort and uniq ignore ⌥ and ⇧, and would take ⌘H and ⌥⌘H for the same. The Apple menu is the
#     system's.
dups="$(awk -F'\t' '$1 != "Apple" && $3 != "" { print $3 }' "$WORK/menus.txt" | LC_ALL=C tr 'A-Z' 'a-z' | LC_ALL=C sort | LC_ALL=C uniq -d | paste -sd ' ' -)"
expect "no-shortcut-is-used-twice" "used twice: $dups; $(for d in $dups; do LC_ALL=C awk -F'\t' -v k="$d" '$1 != "Apple" && tolower($3) == k { printf "%s › %s (%s); ", $1, $2, $3 }' "$WORK/menus.txt"; done)" test -z "$dups"

finish "$P"

# ---------------------------------------------------------------------------------------------------------------------
# ---------------------------------------------------------------------------------------------------------------------
section "10. The engine status panel is for debugging only"

# Every suite launches with -LadybirdShowEngineStatus YES to read it. Without that, a user doesn't see it.
before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
open -n -g "$APP" --args -LadybirdSkipWelcome YES -LadybirdCompactMode NO -ApplePersistenceIgnoreState YES --temporary-profile "$B/a.html"
P=""
for _ in $(seq 1 80); do
    for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
    [[ -n "$P" ]] && break
    sleep 0.25
done
if [[ -z "$P" ]]; then
    fail "launches-without-the-panel" "never started"
else
    STARTED_PIDS+=" $P"
    for _ in $(seq 1 80); do [[ "$("$D" "$P" read-all tab-row 2>/dev/null | tail -1)" == "Page A" ]] && break; sleep 0.25; done
    expect "launches-without-the-panel" "rows: $("$D" "$P" read-all tab-row 2>/dev/null | paste -sd '|' -)" \
        test "$("$D" "$P" read-all tab-row 2>/dev/null | tail -1)" == "Page A"
    expect "status-panel-hidden-by-default" "found: $(for i in engine-heartbeat hub-status tab-url tab-state page-frame; do has $i && printf '%s ' $i; done)" \
        bash -c "! '$D' $P exists engine-heartbeat && ! '$D' $P exists hub-status && ! '$D' $P exists tab-url && ! '$D' $P exists tab-state && ! '$D' $P exists page-frame"
    expect "window-title-without-the-panel" "title '$(title)'" test "$(title)" == "Page A"
    finish "$P"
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
