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
APP="$BUILD_DIR/bin/Ladybird SwiftUI.app"
APP_EXE_PATTERN="Ladybird SwiftUI.app/Contents/MacOS/ladybird-swiftui"
HERE="$SOURCE_DIR/Tests/SwiftUIFrontend"
DEFAULTS_DOMAIN="org.ladybird.Ladybird.Development.SwiftUI"

echo "LAD-15 acceptance suite"
echo "  build: $BUILD_DIR"
if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this suite takes over the mouse and keyboard. Run it with FOCUS_OK=1, with the user's OK."
    exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad15-tests.XXXXXX")"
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
    open -n -g "$APP" --args -LadybirdShowEngineStatus YES -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || new="$p"; done
        [[ -n "$new" ]] && break
        sleep 0.25
    done
    echo "$new"
}

# Helpers. In=<text> before a call limits it to windows whose title contains that text: In="Ticker m" rows.
ax() { AXDRIVER_WINDOW="${In:-}" "$D" "$P" "$@" 2>/dev/null; }
wins() { "$D" "$P" windows 2>/dev/null; }
titles() { "$D" "$P" window-titles 2>/dev/null | paste -sd '|' -; }
rows() { ax count tab-row; }
row_titles() { ax read-all tab-row | paste -sd '|' -; }
row_of() { ax read-all tab-row | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
row_center() { local x y w h; read -r x y w h <<<"$(ax nth tab-row "$1" frame)"; echo $((x + w / 2)) $((y + h / 2)); }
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

P="$(start "$B/named-ticker.html?m")"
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
expect "new-window-has-one-tab" "rows in '$new_title': $(In="$new_title" row_titles)" is 1 env In="$new_title" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P count tab-row"
expect "new-window-is-in-front" "frontmost window: $("$D" "$P" window-titles | head -1)" is "$new_title" bash -c "'$D' $P window-titles | head -1"
expect "first-window-keeps-its-tabs" "rows: $(In="Ticker m" row_titles)" is "$first_rows" env In="Ticker m" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P read-all tab-row | paste -sd '|' -"
"$X" key "$P" w cmd,shift
expect "command-shift-w-closes-the-front-window" "windows: $(titles)" until_ 5 is 1 wins
expect "command-shift-w-leaves-the-other-window" "windows: $(titles)" has_window "Ticker m"

# ---------------------------------------------------------------------------------------------------------------------
section "2. Moving a tab to a new window"

front
"$X" click "$P" $(page_point 50 50)
t_before="$(requests '/named-ticker.html?m')"
n_before="$(rows)"
"$D" "$P" menu Tabs "Move Tab to New Window" >/dev/null 2>&1
expect "move-tab-to-new-window-opens-a-window" "windows: $(titles)" until_ 5 is 2 wins
sleep 1
expect "moved-tab-is-alone-in-its-window" "rows: $(In="Ticker m" row_titles)" is "Ticker m" env In="Ticker m" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P read-all tab-row | paste -sd '|' -"
other="$("$D" "$P" window-titles | grep -v -x "Ticker m" | head -1)"
expect "moved-tab-leaves-its-old-window" "rows in '$other': $(In="$other" row_titles)" \
    bash -c "[[ \"\$(AXDRIVER_WINDOW='$other' '$D' $P read-all tab-row | grep -c -x 'Ticker m')\" == 0 && \"\$(AXDRIVER_WINDOW='$other' '$D' $P count tab-row)\" == $((n_before - 1)) ]]"
expect "moved-page-is-not-reloaded" "requests for the page: before $t_before, now $(requests '/named-ticker.html?m')" is "$t_before" requests '/named-ticker.html?m'
a="$(ticks_of m)"; sleep 2
expect "moved-page-keeps-running" "ticks in 2 s: $(($(ticks_of m) - a))" test $(($(ticks_of m) - a)) -ge 3

# Right-click the other window's only tab and move it: that window closes, as its last tab moved out.
if [[ -n "$other" && "$(In="$other" rows)" == 1 ]]; then
    In="$other" ax raise >/dev/null
    "$X" click "$P" $(In="$other" row_center 1) 1
    sleep 0.6
    expect "row-context-menu-moves-a-tab" "no context-menu item 'Move to New Window'" "$D" "$P" context-press "Move to New Window"
    sleep 1.5
    expect "window-closes-when-its-last-tab-moves-out" "windows: $(titles)" until_ 5 is 2 wins
    expect "tab-moved-by-context-menu-is-in-a-window" "windows: $(titles)" has_window "$other"
else
    fail "row-context-menu-moves-a-tab" "expected the old window to have one tab left; windows: $(titles)"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "3. Dragging tabs between windows"

second="$("$D" "$P" window-titles | grep -v -x "Ticker m" | head -1)"
In="Ticker m" ax move 0 40 >/dev/null; In="Ticker m" ax resize 900 640 >/dev/null
In="$second" ax move 960 40 >/dev/null; In="$second" ax resize 900 640 >/dev/null
sleep 0.8
"$X" click "$P" $(In="Ticker m" page_point 50 50)
go_new_tab "$B/b.html"
until_ 10 is "Page B" "$D" "$P" read tab-title
sleep 0.5
read -r tx ty tw th <<<"$(In="$second" ax frame tab-list)"
"$X" drag "$P" $(In="Ticker m" row_center "$(In="Ticker m" row_of 'Page B')") $((tx + tw / 2)) $((ty + 40)) 40
sleep 1.5
expect "dragged-tab-joins-the-other-window" "rows there: $(In="$second" row_titles)" \
    bash -c "AXDRIVER_WINDOW='$second' '$D' $P read-all tab-row | grep -q -x 'Page B'"
expect "dragged-tab-leaves-its-window" "rows: $(In="Ticker m" row_titles)" is "Ticker m" env In="Ticker m" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P read-all tab-row | paste -sd '|' -"
t_before="$(requests '/named-ticker.html?m')"
"$X" drag "$P" $(In="Ticker m" row_center 1) $((tx + tw / 2)) $((ty + 40)) 40
sleep 1.5
expect "dragging-out-the-last-tab-closes-its-window" "windows: $(titles)" until_ 5 is 1 wins
expect "every-tab-ends-in-the-remaining-window" "rows: $(row_titles)" \
    bash -c "r=\$('$D' $P read-all tab-row); grep -q -x 'Ticker m' <<<\"\$r\" && grep -q -x 'Page B' <<<\"\$r\""
expect "dragged-page-is-not-reloaded" "requests: before $t_before, now $(requests '/named-ticker.html?m')" is "$t_before" requests '/named-ticker.html?m'

# ---------------------------------------------------------------------------------------------------------------------
section "4. --new-window on a second launch"

P2="$(start --new-window "$B/c.html")"
[[ -n "$P2" ]] && STARTED_PIDS+=" $P2"
expect "new-window-flag-opens-a-window-in-the-running-app" "windows: $(titles)" until_ 15 has_window "Page C"
expect "second-launch-exits" "pid $P2 still running" until_ 15 bash -c "! kill -0 $P2"
expect "new-window-flag-window-has-one-tab" "rows: $(In="Page C" row_titles)" is "Page C" env In="Page C" bash -c "AXDRIVER_WINDOW=\"\$In\" '$D' $P read-all tab-row | paste -sd '|' -"
"$X" key "$P" w cmd,shift
until_ 5 is 1 wins

# ---------------------------------------------------------------------------------------------------------------------
section "5. Popups and target=_blank"

front
"$X" click "$P" $(page_point 50 50)
go_new_tab "$B/popup-opener.html"
until_ 10 is "Opener" "$D" "$P" read tab-title
: >"$WORK/requests.log"
sleep 0.3
"$X" click "$P" $(page_point 50 20)
expect "window-open-is-allowed-on-a-click" "$(grep 'kind=popup' "$WORK/requests.log")" until_ 5 grep -q 'kind=popup&ok=true' "$WORK/requests.log"
expect "popup-gets-its-own-window" "windows: $(titles)" until_ 10 is 2 wins
until_ 10 grep -q '^/report?why=load' "$WORK/requests.log"
rep="$(grep '^/report?why=load' "$WORK/requests.log" | tail -1)"
v() { sed -E "s/.*[?&]$1=([^&]*).*/\1/" <<<"$rep"; }
echo "       popup reported: $rep"
expect "popup-has-the-size-asked" "inner size $(v iw)x$(v ih), asked 420x320" \
    bash -c "[[ \$(( $(v iw) - 420 )) -ge -2 && \$(( $(v iw) - 420 )) -le 2 && \$(( $(v ih) - 320 )) -ge -2 && \$(( $(v ih) - 320 )) -le 2 ]]"
expect "popup-is-where-asked" "screenX,Y $(v sx),$(v sy), asked 200,150" \
    bash -c "[[ \$(( $(v sx) - 200 )) -ge -40 && \$(( $(v sx) - 200 )) -le 40 && \$(( $(v sy) - 150 )) -ge -60 && \$(( $(v sy) - 150 )) -le 60 ]]"
read -r px py _ _ <<<"$(In=Paint ax window-frame)"
expect "popup-window-is-where-asked" "window at $px,$py" bash -c "[[ \$(( ${px:-9999} - 200 )) -ge -40 && \$(( ${px:-9999} - 200 )) -le 40 ]]"
"$X" key "$P" w cmd,shift
expect "popup-closes-with-command-shift-w" "windows: $(titles)" until_ 5 is 1 wins
n="$(rows)"
"$X" click "$P" $(page_point 10 70)
expect "target-blank-opens-a-tab-in-the-same-window" "windows: $(titles), rows: $(row_titles)" \
    bash -c "sleep 2; [[ \$('$D' $P windows) == 1 && \$('$D' $P count tab-row) == $((n + 1)) ]]"
expect "target-blank-tab-is-shown" "title '$("$D" "$P" read tab-title)'" until_ 5 is "Page B" "$D" "$P" read tab-title

# ---------------------------------------------------------------------------------------------------------------------
section "6. Leave this page?"

go_new_tab "$B/beforeunload.html"
until_ 10 is "Leave?" "$D" "$P" read tab-title
"$X" click "$P" $(page_point 50 50) # Pages may only ask once the user has done something in them.
sleep 0.5
: >"$WORK/requests.log"
n="$(rows)"
"$X" key "$P" w cmd
expect "command-w-asks-the-page" "no alert" until_ 5 alert_up
stay
sleep 1
expect "stay-keeps-the-tab" "rows: $(row_titles)" is "$n" rows
expect "stay-keeps-the-page" "$(grep pagehide "$WORK/requests.log")" bash -c "! grep -q pagehide '$WORK/requests.log'"
"$X" key "$P" w cmd,shift
expect "command-shift-w-asks-the-page" "no alert" until_ 5 alert_up
stay
sleep 1
expect "stay-keeps-the-window" "windows: $(titles)" is 1 wins
"$D" "$P" close-window >/dev/null 2>&1
expect "close-button-asks-the-page" "no alert" until_ 5 alert_up
stay
sleep 1
expect "stay-after-the-close-button-keeps-the-window" "windows: $(titles)" is 1 wins
"$X" key "$P" q cmd
expect "command-q-asks-the-page" "no alert" until_ 5 alert_up
stay
sleep 1.5
expect "stay-keeps-the-app-running" "the app quit" kill -0 "$P"
"$X" key "$P" q cmd
until_ 5 alert_up
leave
expect "leave-quits-the-app" "still running 10 s after Leave" until_ 10 bash -c "! kill -0 $P"
expect "leave-unloads-the-page" "$(grep -c pagehide "$WORK/requests.log") pagehide reports" grep -q pagehide "$WORK/requests.log"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
