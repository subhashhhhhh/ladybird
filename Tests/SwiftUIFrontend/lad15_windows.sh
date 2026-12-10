#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-15 (several windows): ⌘N, ⇧⌘W, moving a tab to a new window (menu, right-click
# and dragging between windows), a window closing when its last tab moves out, --new-window on a second launch,
# window.open popups placed as asked, target=_blank, and the "Leave this page?" alert for ⌘W, ⇧⌘W, the close button and
# ⌘Q. The builder must not edit this file. If a check is wrong, message the tester.
#
# THIS SUITE TAKES OVER THE REAL MOUSE AND KEYBOARD: it brings the app to the front (which may switch Spaces), moves the
# pointer, clicks and types. Run it only with the user's OK, and only while they are away from the computer:
#
#     FOCUS_OK=1 Tests/SwiftUIFrontend/lad15_windows.sh [build-dir]
#
# Without FOCUS_OK=1 it runs nothing and says so. Every event is refused unless the app is frontmost (InputPoster.swift).
# The app's saved window frames are put back at the end. The profile is a fresh folder in the suite's work folder
# (--profile-path), so that a second launch finds the first; it is removed at the end.

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
if [[ -f "$BUILD_DIR/CMakeCache.txt" ]]; then
    cmake_source="$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$BUILD_DIR/CMakeCache.txt")"
    cmake_build="$(sed -n 's/^CMAKE_CACHEFILE_DIR:INTERNAL=//p' "$BUILD_DIR/CMakeCache.txt")"
    [[ -n "$cmake_source" && "$cmake_source" -ef "$SOURCE_DIR" ]] && SOURCE_DIR="$cmake_source"
    [[ -n "$cmake_build" && "$cmake_build" -ef "$BUILD_DIR" ]] && BUILD_DIR="$cmake_build"
fi
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
HERE="$SOURCE_DIR/Tests/SwiftUIFrontend"
DEFAULTS_DOMAIN="org.spinne.Spinne.Development"

echo "LAD-15 acceptance suite"
echo "  build: $BUILD_DIR"
if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this suite takes over the mouse and keyboard. Run it with FOCUS_OK=1, with the user's OK."
    exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad15-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
# Only the test build's reports (by its bundle identifier; a report hides the path under the home folder): the user's
# own Spinne (/Applications) may crash while a suite runs.
crash_reports() { local f; for f in ~/Library/Logs/DiagnosticReports/Spinne-*; do [[ -f "$f" ]] && grep -q -m1 -F '"CFBundleIdentifier":"org.spinne.Spinne.Development"' "$f" 2>/dev/null && basename "$f"; done | sort; }
CRASH_REPORTS_BEFORE="$(crash_reports)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad12-tests.XXXXXX")"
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
KNOWN=0
# known <name> <detail> <command...>: a gap the builder has recorded; reported, not counted as a failure, and flagged
# once it starts passing.
known() {
    local name="$1" detail="$2"; shift 2
    if "$@" >/dev/null 2>&1; then pass "$name (was a known gap: now fixed)"; else KNOWN=$((KNOWN + 1)); printf '  \033[33mKNOWN\033[0m %s\n       %s\n' "$name" "$detail"; fi
}

D="$WORK/axdriver"
X="$WORK/inputposter"
PROFILE="$WORK/profile"
STARTED_PIDS=""
SERVER_PID=""
cleanup() {
    for p in $STARTED_PIDS; do
        kill -0 "$p" 2>/dev/null || continue
        "$D" "$p" quit >/dev/null 2>&1
        sleep 2
        # A page asking to stay would hold the quit: leave it.
        "$D" "$p" press leave-page-button >/dev/null 2>&1 || "$D" "$p" press-titled Leave >/dev/null 2>&1
        sleep 2
        kill -0 "$p" 2>/dev/null && kill -TERM "$p"
    done
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null
    rm -rf "${WORK:?}"
}
trap cleanup EXIT

for tool in AXDriver:"$D" InputPoster:"$X"; do
    if ! xcrun swiftc -O "$HERE/${tool%%:*}.swift" -o "${tool#*:}" >"$WORK/build.log" 2>&1; then
        fail "${tool%%:*}-compiles" "$(grep -m3 error "$WORK/build.log" | tr '\n' ' ')"
        exit 1
    fi
done
if [[ "$("$X" layout)" != com.apple.keylayout.US && "$("$X" layout)" != com.apple.keylayout.ABC ]]; then
    fail "keyboard-layout" "the typing checks need the US or ABC layout; it is $("$X" layout)"
    exit 1
fi
defaults export "$DEFAULTS_DOMAIN" "$WORK/defaults.plist" 2>/dev/null

python3 -I "$HERE/lad10_server.py" "$WORK/port" "$WORK/requests.log" >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 20); do [[ -s "$WORK/port" ]] && break; sleep 0.25; done
PORT="$(cat "$WORK/port")"
B="http://127.0.0.1:$PORT"

# start <arguments...>: launches a new copy of the app in the background; prints its pid, or nothing.
start() {
    local before p new=""
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    # SUITE_STDERR=prefix saves each launch's stderr to prefix.<time>.<random>; SUITE_ARGS adds flags (e.g. -LadybirdLogWindows YES).
    local io=(); [[ -n "${SUITE_STDERR:-}" ]] && io=(--stderr "$SUITE_STDERR.$(date +%s).$RANDOM")
    open -n -g "${io[@]}" "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" ${SUITE_ARGS:-} "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || new="$p"; done
        [[ -n "$new" ]] && break
        sleep 0.25
    done
    echo "$new"
}

# Helpers. In=<text> before a call limits it to windows whose title contains that text (In="Ticker m" rows), and
# At="<x> <y>" to the window at that point on screen. Titles follow the shown tab, so At is the steadier of the two.
ax() { AXDRIVER_WINDOW="${In:-}" AXDRIVER_WINDOW_AT="${At:-}" "$D" "$P" "$@" 2>/dev/null; }
wins() { "$D" "$P" windows 2>/dev/null; }
titles() { "$D" "$P" window-titles 2>/dev/null | paste -sd '|' -; }
rows() { ax count tab-row; }
row_titles() { ax read-all tab-row | paste -sd '|' -; }
row_of() { ax read-all tab-row | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
row_center() { local x y w h; read -r x y w h <<<"$(ax nth tab-row "$1" frame)"; [[ $h -gt 40 ]] && h=28; echo $((x + w / 2)) $((y + h / 2)); }  # a row is about 28 pt (its AX frame can be taller)
page_point() { local x y w h; read -r x y w h <<<"$(ax frame page-view)"; echo $((x + w * $1 / 100)) $((y + h * $2 / 100)); }
# until_ <seconds> <command...>: true once the command succeeds.
until_() { local i n=$(($1 * 5)); shift; for ((i = 0; i < n; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
is() { [[ "$("${@:2}")" == "$1" ]]; } # is <expected> <command...>
has_window() { [[ "|$(titles)|" == *"|$1|"* ]]; }
go_new_tab() { "$X" key "$P" t cmd; sleep 0.5; "$X" type "$P" "$1"; "$X" key "$P" return; }
requests() { grep -c -- "^$1\$" "$WORK/requests.log"; }
ticks_of() { grep -c "^/tick-$1?" "$WORK/requests.log"; }
alert_up() { "$D" "$P" exists leave-page-button 2>/dev/null || "$D" "$P" exists stay-on-page-button 2>/dev/null; }
stay() { "$D" "$P" press stay-on-page-button >/dev/null 2>&1 || "$D" "$P" press-titled Stay >/dev/null 2>&1; }
leave() { "$D" "$P" press leave-page-button >/dev/null 2>&1 || "$D" "$P" press-titled Leave >/dev/null 2>&1; }
front() { "$X" activate "$P" 2>/dev/null; until_ 10 is "$P" "$X" frontmost; }

# ---------------------------------------------------------------------------------------------------------------------
section "1. ⌘N and ⇧⌘W"

# Two tabs, so that moving Ticker m out leaves its window open (a fresh profile no longer gets a Welcome tab).
P="$(start "$B/named-ticker.html?m" "$B/a.html")"
[[ -z "$P" ]] && { fail "app-launches" "never started"; exit 1; }
STARTED_PIDS+=" $P"
until_ 30 is "Ticker m" "$D" "$P" read tab-title || { fail "app-launches" "never showed Ticker m"; exit 1; }
"$D" "$P" resize 900 640 >/dev/null
front || { fail "app-comes-to-the-front" "frontmost is $("$X" frontmost)"; exit 1; }
pass "app-launches"
echo "       windows: $(titles); rows: $(row_titles)"
first_rows="$(row_titles)"

"$X" key "$P" n cmd
expect "command-n-opens-a-window" "windows: $(titles)" until_ 5 is 2 wins
sleep 0.5
new_title="$("$D" "$P" window-titles | grep -v -x "Ticker m" | head -1)"
# A new window opens with no tab (the user's wish, 2026-12-10), and with no command bar over it.
expect "new-window-has-no-tab" "rows in '$new_title': $(In="$new_title" row_titles)" is 0 env In="$new_title" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P count tab-row"
expect "new-window-shows-no-command-bar" "command bars in '$new_title': $(AXDRIVER_WINDOW="$new_title" "$D" "$P" count command-bar 2>&1)" is 0 env In="$new_title" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P count command-bar"
# ⌘T in the empty window opens the command bar with the keyboard in its field.
"$X" key "$P" t cmd
expect "command-t-in-the-empty-window-opens-the-command-bar" "focused: $(AXDRIVER_WINDOW="$new_title" "$D" "$P" focused command-bar-field 2>&1)" until_ 3 is yes env In="$new_title" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P focused command-bar-field"
"$X" key "$P" escape
expect "escape-closes-it-and-leaves-the-window-empty" "command bars: $(AXDRIVER_WINDOW="$new_title" "$D" "$P" count command-bar 2>&1), rows: $(In="$new_title" row_titles)" until_ 3 bash -c "[[ \$(AXDRIVER_WINDOW='$new_title' '$D' $P count command-bar) == 0 && \$(AXDRIVER_WINDOW='$new_title' '$D' $P count tab-row) == 0 ]]"
# The new tab page's own address stays out of the field: ⌘L there leaves it empty, and what's typed replaces it.
"$X" key "$P" escape
"$X" key "$P" l cmd
sleep 0.4
# AXValue only: "read" falls back to the placeholder ("Search or enter address") when the field is empty.
bar_value_in() { AXDRIVER_WINDOW="$new_title" "$D" "$P" nth command-bar-field 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; }
expect "command-l-on-the-new-tab-page-leaves-the-field-empty" "field: '$(bar_value_in)'" is "" bar_value_in
"$X" type "$P" "$B/c.html"
"$X" key "$P" return
expect "typing-after-command-n-and-command-l-loads-it" "windows: $(titles)" until_ 10 has_window "Page C"
new_title="$("$D" "$P" window-titles | grep -v -x "Ticker m" | head -1)"
expect "new-window-is-in-front" "frontmost window: $("$D" "$P" window-titles | head -1)" is "$new_title" bash -c "'$D' $P window-titles | head -1"
expect "first-window-keeps-its-tabs" "rows: $(In="Ticker m" row_titles)" is "$first_rows" env In="Ticker m" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P read-all tab-row | paste -sd '|' -"
"$X" key "$P" w cmd,shift
expect "command-shift-w-closes-the-front-window" "windows: $(titles)" until_ 5 is 1 wins
expect "command-shift-w-leaves-the-other-window" "windows: $(titles)" has_window "Ticker m"

# ---------------------------------------------------------------------------------------------------------------------
section "2. Moving a tab to a new window"

L="450 400"  # A point in the window on the left,
R="1410 400" # and in the window on the right.
ax move 0 40 >/dev/null; ax resize 900 640 >/dev/null
sleep 0.5
front
"$X" click "$P" $(At="$L" page_point 50 50)
t_before="$(requests '/named-ticker.html?m')"
"$D" "$P" menu Tabs "Move Tab to New Window" >/dev/null 2>&1
expect "move-tab-to-new-window-opens-a-window" "windows: $(titles)" until_ 5 is 2 wins
sleep 1
In="Ticker m" ax move 960 40 >/dev/null; In="Ticker m" ax resize 900 640 >/dev/null
sleep 0.8
expect "moved-tab-is-alone-in-its-window" "rows: $(At="$R" row_titles)" is "Ticker m" env At="$R" bash -c "AXDRIVER_WINDOW_AT=\"\$At\" '$D' $P read-all tab-row | paste -sd '|' -"
expect "moved-tab-leaves-its-old-window" "rows there: $(At="$L" row_titles)" is "Page A" env At="$L" bash -c "AXDRIVER_WINDOW_AT=\"\$At\" '$D' $P read-all tab-row | paste -sd '|' -"
expect "moved-page-is-not-reloaded" "requests for the page: before $t_before, now $(requests '/named-ticker.html?m')" is "$t_before" requests '/named-ticker.html?m'
a="$(ticks_of m)"; sleep 2
expect "moved-page-keeps-running" "ticks in 2 s: $(($(ticks_of m) - a))" test $(($(ticks_of m) - a)) -ge 3

# VoiceOver reaches the row menu's actions: as actions on the row (as Close Tab is), or through AXShowMenu.
At="$R" ax nth tab-row 1 parents >"$WORK/row-parents.txt"
row_actions="$(At="$R" ax nth tab-row 1 actions | tr '\n' ';')"
voiceover_ok=no
if [[ "$row_actions" == *"Move to New Window"* ]]; then
    voiceover_ok=yes
elif grep -q AXShowMenu "$WORK/row-parents.txt"; then
    At="$R" ax nth tab-row 1 act AXShowMenu >/dev/null
    sleep 0.8
    "$D" "$P" app-children 2>&1 | grep -q "AXMenuItem.Move to New Window" && voiceover_ok=yes
    "$X" key "$P" escape
    sleep 0.4
fi
expect "row-menu-actions-reach-voiceover" "row actions: $row_actions; tab-row 1 and above (role, id, actions): $(tr '\n' ';' <"$WORK/row-parents.txt")" test "$voiceover_ok" == yes

# Right-click the left window's only tab, and pick Move to New Window with the keyboard by typing its name, as a person
# can: the window it was in closes, as its last tab moved out, and a new window has the tab.
old_id="$(At="$L" ax window-ids | head -1)"
"$X" click "$P" $(At="$L" row_center 1) 1
sleep 0.8
"$D" "$P" cg-windows >"$WORK/cg.txt" 2>&1
echo "       on screen after the right-click (layer x y w h name): $(tr '\n' ';' <"$WORK/cg.txt")"
expect "right-click-opens-the-row-menu" "no menu-layer window of the app on screen: $(tr '\n' ';' <"$WORK/cg.txt")" grep -q '^101 ' "$WORK/cg.txt"
# Press the item by its title: typing its first letters can stop on "Mute Tab", which comes first.
menu_seen="$("$D" "$P" app-children 2>&1 | tr '\n' ';' | head -c 400)"
pressed="$("$D" "$P" press-open-menu-item "Move to New Window" 2>&1 && echo pressed)"
[[ "$pressed" == *pressed* ]] || { "$X" type "$P" "Move to New"; sleep 0.3; "$X" key "$P" return; }
echo "       row menu as AX sees it: $menu_seen; press: ${pressed:-none}"
sleep 1.5
expect "right-click-menu-moves-the-tab" "windows: $(titles), ids: $("$D" "$P" window-ids | tr '\n' ' '), the old one was $old_id" \
    bash -c "[[ \$('$D' $P windows) == 2 ]] && ! '$D' $P window-ids | grep -q -x '$old_id' && '$D' $P window-titles | grep -q -x 'Page A'"
if has_window "Page A"; then
    In="Page A" ax move 0 40 >/dev/null; In="Page A" ax resize 900 640 >/dev/null
fi
sleep 0.8

# ---------------------------------------------------------------------------------------------------------------------
section "3. Dragging tabs between windows"

"$X" click "$P" $(At="$R" page_point 50 50)
go_new_tab "$B/b.html"
until_ 10 is "Page B" "$D" "$P" read tab-title
sleep 0.5
echo "       left: $(At="$L" row_titles); right: $(At="$R" row_titles)"
read -r tx ty tw th <<<"$(At="$L" ax frame tab-list)"
n_w="$(wins)"
"$X" drag "$P" $(At="$R" row_center "$(At="$R" row_of 'Page B')") $((tx + tw / 2)) $((ty + 40)) 40
sleep 1.5
expect "dragged-tab-joins-the-other-window" "rows there: $(At="$L" row_titles)" \
    bash -c "AXDRIVER_WINDOW_AT='$L' '$D' $P read-all tab-row | grep -q -x 'Page B'"
expect "dragged-tab-leaves-its-window" "rows: $(At="$R" row_titles)" is "Ticker m" env At="$R" bash -c "AXDRIVER_WINDOW_AT=\"\$At\" '$D' $P read-all tab-row | paste -sd '|' -"
t_before="$(requests '/named-ticker.html?m')"
"$X" drag "$P" $(At="$R" row_center 1) $((tx + tw / 2)) $((ty + 40)) 40
sleep 1.5
expect "dragging-out-the-last-tab-closes-its-window" "windows: $(titles), were $n_w" until_ 5 is $((n_w - 1)) wins
expect "every-tab-ends-in-the-remaining-window" "rows: $(At="$L" row_titles)" \
    bash -c "r=\$(AXDRIVER_WINDOW_AT='$L' '$D' $P read-all tab-row); grep -q -x 'Ticker m' <<<\"\$r\" && grep -q -x 'Page B' <<<\"\$r\""
expect "dragged-page-is-not-reloaded" "requests: before $t_before, now $(requests '/named-ticker.html?m')" is "$t_before" requests '/named-ticker.html?m'

# ---------------------------------------------------------------------------------------------------------------------
section "4. --new-window on a second launch"

n_w="$(wins)"
P2="$(start --new-window "$B/c.html")"
[[ -n "$P2" ]] && STARTED_PIDS+=" $P2"
expect "new-window-flag-opens-a-window-in-the-running-app" "windows: $(titles)" until_ 15 has_window "Page C"
expect "new-window-flag-adds-one-window" "windows: $(titles), were $n_w" is $((n_w + 1)) wins
expect "new-window-flag-window-has-one-tab" "rows: $(In="Page C" row_titles)" is "Page C" env In="Page C" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P read-all tab-row | paste -sd '|' -"
# The second copy hands the URL over and ends, as the Qt one does; it must not stay behind with a Dock icon.
expect "second-launch-exits" "pid $P2 still running 15 s later: $(ps -o etime=,command= -p "$P2" 2>/dev/null | cut -c1-120)" until_ 15 bash -c "! kill -0 $P2"
front
"$X" click "$P" $(In="Page C" page_point 50 50)
"$X" key "$P" w cmd,shift
until_ 5 is "$n_w" wins

# The same with --private: a private window that loads the URL (the builder once saw about:blank instead).
P3="$(start --new-window --private "$B/a.html")"
[[ -n "$P3" ]] && STARTED_PIDS+=" $P3"
expect "private-flag-opens-a-private-window-with-the-url" "windows: $(titles)" until_ 15 has_window "Page A (Private)"
expect "private-flag-second-launch-exits" "pid $P3 still running" until_ 15 bash -c "! kill -0 $P3"
if has_window "Page A (Private)"; then
    front
    "$X" click "$P" $(In="Page A (Private)" page_point 50 50)
    "$X" key "$P" w cmd,shift
    until_ 5 is "$n_w" wins
fi

# ---------------------------------------------------------------------------------------------------------------------
section "5. Popups and target=_blank"

front
"$X" click "$P" $(At="$L" page_point 50 50)
go_new_tab "$B/popup-opener.html"
until_ 10 is "Opener" "$D" "$P" read tab-title
: >"$WORK/requests.log"
sleep 0.3
n_w="$(wins)"
"$X" click "$P" $(At="$L" page_point 50 20)
expect "window-open-is-allowed-on-a-click" "$(grep 'kind=popup' "$WORK/requests.log")" until_ 5 grep -q 'kind=popup&ok=true' "$WORK/requests.log"
expect "popup-gets-its-own-window" "windows: $(titles), were $n_w" until_ 10 is $((n_w + 1)) wins
until_ 10 grep -q '^/report?why=load' "$WORK/requests.log"
sleep 2 # The page view's size arrives after the window lays out; a resize report follows.
first="$(grep '^/report?why=load' "$WORK/requests.log" | head -1)"
rep="$(grep '^/report?' "$WORK/requests.log" | tail -1)"
v() { sed -E "s/.*[?&]$1=([^&]*).*/\1/" <<<"${2:-$rep}"; }
echo "       popup's first report: $first"
echo "       popup's last report:  $rep"
# A popup is a small window for one page: the page gets the size asked (browsers floor it at about 100x100).
expect "popup-has-the-size-asked" "inner size $(v iw)x$(v ih), asked 420x320" \
    bash -c "[[ \$(( $(v iw) - 420 )) -ge -2 && \$(( $(v iw) - 420 )) -le 2 && \$(( $(v ih) - 320 )) -ge -2 && \$(( $(v ih) - 320 )) -le 2 ]]"
expect "popup-first-script-sees-its-size" "the load report saw $(v iw "$first")x$(v ih "$first"), asked 420x320" \
    bash -c "[[ \$(( $(v iw "$first") - 420 )) -ge -2 && \$(( $(v iw "$first") - 420 )) -le 2 && \$(( $(v ih "$first") - 320 )) -ge -2 && \$(( $(v ih "$first") - 320 )) -le 2 ]]"
expect "popup-is-where-asked" "screenX,Y $(v sx),$(v sy), asked 200,150" \
    bash -c "[[ \$(( $(v sx) - 200 )) -ge -40 && \$(( $(v sx) - 200 )) -le 40 && \$(( $(v sy) - 150 )) -ge -60 && \$(( $(v sy) - 150 )) -le 60 ]]"
read -r px py _ _ <<<"$(In=Paint ax window-frame)"
expect "popup-window-is-where-asked" "window at $px,$py" bash -c "[[ \$(( ${px:-9999} - 200 )) -ge -40 && \$(( ${px:-9999} - 200 )) -le 40 && \$(( ${py:-9999} - 150 )) -ge -40 && \$(( ${py:-9999} - 150 )) -le 40 ]]"
expect "popup-has-no-sidebar" "address field or tab list in the popup" bash -c "! AXDRIVER_WINDOW=Paint '$D' $P exists address-field && ! AXDRIVER_WINDOW=Paint '$D' $P exists tab-list"
expect "popup-shows-its-site" "popup-site: '$(In=Paint ax read popup-site)'" bash -c "[[ \"\$(AXDRIVER_WINDOW=Paint '$D' $P read popup-site)\" == *127.0.0.1:$PORT* ]]"
"$X" key "$P" w cmd,shift
expect "popup-closes-with-command-shift-w" "windows: $(titles), were $n_w" until_ 5 is "$n_w" wins
n="$(At="$L" rows)"
"$X" click "$P" $(At="$L" page_point 5 63) # The link: 40 px text from 60% down.
sleep 2
expect "target-blank-opens-a-tab-in-the-same-window" "windows: $(titles), rows: $(At="$L" row_titles)" \
    bash -c "[[ \$('$D' $P windows) == $n_w && \$(AXDRIVER_WINDOW_AT='$L' '$D' $P count tab-row) == $((n + 1)) ]]"
expect "target-blank-tab-is-shown" "title '$(At="$L" ax read tab-title)'" until_ 5 is "Page B" env At="$L" bash -c "AXDRIVER_WINDOW_AT=\"\$At\" '$D' $P read tab-title"

# ---------------------------------------------------------------------------------------------------------------------
section "5b. Private windows (LAD-16)"

# peek <point> <who>: loads /peek.html?<who> in the window at that point; prints "cookie|localStorage" as it saw them.
peek() {
    "$X" click "$P" $(At="$1" page_point 50 50)
    "$X" key "$P" l cmd; sleep 0.4; "$X" type "$P" "$B/peek.html?$2"; "$X" key "$P" return
    until_ 10 grep -q "kind=peek&who=$2&" "$WORK/requests.log"
    grep "kind=peek&who=$2&" "$WORK/requests.log" | tail -1 | python3 -I -c '
import sys, urllib.parse
q = dict(urllib.parse.parse_qsl(sys.stdin.read().strip().split("?", 1)[1], keep_blank_values=True))
print(q.get("c", "") + "|" + q.get("ls", ""))'
}
store() {
    "$X" click "$P" $(At="$1" page_point 50 50)
    "$X" key "$P" l cmd; sleep 0.4; "$X" type "$P" "$B/store.html?$2"; "$X" key "$P" return
    until_ 10 grep -q "kind=stored&v=$2&" "$WORK/requests.log"
}
PV="1410 400"
front
"$X" click "$P" $(At="$L" page_point 50 50)
n_w="$(wins)"
"$X" key "$P" n cmd,shift
expect "command-shift-n-opens-a-window" "windows: $(titles), were $n_w" until_ 5 is $((n_w + 1)) wins
sleep 1
ptitle="$("$D" "$P" window-titles | grep -m1 '(Private)')"
expect "private-window-title-says-private" "windows: $(titles)" test -n "$ptitle"
In="$ptitle" ax move 960 40 >/dev/null; In="$ptitle" ax resize 900 640 >/dev/null
sleep 0.8
expect "private-window-has-the-badge" "no private-window-badge in the window at $PV" env At="$PV" bash -c "AXDRIVER_WINDOW_AT=\"\$At\" '$D' $P exists private-window-badge"
expect "normal-window-has-no-badge" "private-window-badge in the normal window" bash -c "! AXDRIVER_WINDOW_AT='$L' '$D' $P exists private-window-badge"

: >"$WORK/requests.log"
store "$L" normal
store "$PV" secret
got="$(peek "$PV" private-own)"
expect "private-window-reads-its-own-storage" "private sees: $got" test "$got" == "k=secret|secret"
got="$(peek "$PV" private-own2)"
expect "private-window-does-not-see-normal-storage" "private sees: $got" bash -c "[[ '$got' != *normal* ]]"
got="$(peek "$L" normal-after)"
expect "normal-window-does-not-see-private-storage" "normal sees: $got" test "$got" == "k=normal|normal"
title_now="$(At="$PV" ax window-title)"
expect "private-title-follows-the-page" "title '$title_now'" bash -c "[[ '$title_now' == 'Peeked private-own2 (Private)' ]]"

# What a private page opens is private.
"$X" click "$P" $(At="$PV" page_point 50 50)
"$X" key "$P" l cmd; sleep 0.4; "$X" type "$P" "$B/popup-opener.html"; "$X" key "$P" return
until_ 10 is "Opener (Private)" env At="$PV" bash -c "AXDRIVER_WINDOW_AT=\"\$At\" '$D' $P window-title"
n_w="$(wins)"
"$X" click "$P" $(At="$PV" page_point 50 20)
until_ 10 is $((n_w + 1)) wins
expect "private-page-popup-is-private" "windows: $(titles)" bash -c "'$D' $P window-titles | grep -q '^Paint (Private)\$'"
"$X" key "$P" w cmd,shift
until_ 5 is "$n_w" wins

# Its data goes when the last private window closes: a new private window starts empty.
"$X" click "$P" $(At="$PV" page_point 50 50)
"$X" key "$P" w cmd,shift
until_ 5 bash -c "! '$D' $P window-titles | grep -q '(Private)'"
expect "closing-the-private-window-closes-it" "windows: $(titles)" bash -c "! '$D' $P window-titles | grep -q '(Private)'"
front
"$X" click "$P" $(At="$L" page_point 50 50)
"$X" key "$P" n cmd,shift
until_ 5 bash -c "'$D' $P window-titles | grep -q '(Private)'"
sleep 1
ptitle="$("$D" "$P" window-titles | grep -m1 '(Private)')"
In="$ptitle" ax move 960 40 >/dev/null; In="$ptitle" ax resize 900 640 >/dev/null
sleep 0.8
got="$(peek "$PV" fresh-private)"
expect "new-private-session-starts-empty" "a new private window sees: $got" test "$got" == "|"
got="$(peek "$L" normal-last)"
expect "normal-storage-survives-private-sessions" "normal sees: $got" test "$got" == "k=normal|normal"
"$X" click "$P" $(At="$PV" page_point 50 50)
"$X" key "$P" w cmd,shift
until_ 5 bash -c "! '$D' $P window-titles | grep -q '(Private)'"

# ---------------------------------------------------------------------------------------------------------------------
section "6. Leave this page?"

go_new_tab "$B/beforeunload.html"
until_ 10 is "Leave?" env At="$L" bash -c "AXDRIVER_WINDOW_AT=\"\$At\" '$D' $P read tab-title"
"$X" click "$P" $(At="$L" page_point 50 50) # Pages may only ask once the user has done something in them.
sleep 0.5
: >"$WORK/requests.log"
n="$(At="$L" rows)"
n_w="$(wins)"
"$X" key "$P" w cmd
expect "command-w-asks-the-page" "no alert" until_ 5 alert_up
stay
sleep 1
expect "stay-keeps-the-tab" "rows: $(At="$L" row_titles)" is "$n" env At="$L" bash -c "AXDRIVER_WINDOW_AT=\"\$At\" '$D' $P count tab-row"
expect "stay-keeps-the-page" "$(grep pagehide "$WORK/requests.log")" bash -c "! grep -q pagehide '$WORK/requests.log'"
"$X" key "$P" w cmd,shift
expect "command-shift-w-asks-the-page" "no alert" until_ 5 alert_up
stay
sleep 1
expect "stay-keeps-the-window" "windows: $(titles), were $n_w" is "$n_w" wins
At="$L" ax close-window >/dev/null
expect "close-button-asks-the-page" "no alert" until_ 5 alert_up
stay
sleep 1
expect "stay-after-the-close-button-keeps-the-window" "windows: $(titles), were $n_w" is "$n_w" wins
"$X" key "$P" q cmd
expect "command-q-asks-the-page" "no alert" until_ 5 alert_up
stay
sleep 1.5
expect "stay-keeps-the-app-running" "the app quit" kill -0 "$P"
"$X" key "$P" q cmd
until_ 5 alert_up
leave
expect "leave-quits-the-app" "still running 10 s after Leave" until_ 10 bash -c "! kill -0 $P"
# The page is unloaded, as closing it would: its pagehide handler runs (and its beacon goes out). Known gap: the engine's
# close of a page the UI closes doesn't run pagehide (the UI sends what Qt's does).
known "leave-unloads-the-page" "$(grep -c pagehide "$WORK/requests.log") pagehide reports" grep -q pagehide "$WORK/requests.log"

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed, %d known gaps\n' "$PASSED" "$FAILED" "$KNOWN"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
