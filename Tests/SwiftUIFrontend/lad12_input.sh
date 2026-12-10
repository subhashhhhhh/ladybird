#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-12 ("send mouse, scroll and keyboard input to the page"). The builder must not
# edit this file. If a check is wrong, message the tester.
#
# THIS SUITE TAKES OVER THE REAL MOUSE AND KEYBOARD: it brings the app to the front (which may switch Spaces), moves the
# pointer, clicks and types. Run it only with the user's OK, and only while they are away from the computer:
#
#     LAD12_FOCUS_OK=1 Tests/SwiftUIFrontend/lad12_input.sh [build-dir]
#
# Without LAD12_FOCUS_OK=1 it runs nothing and says so. Every event is refused unless the app is frontmost
# (InputPoster.swift), so if the user switches to another app, nothing is typed or clicked there. The user's clipboard
# is saved first and put back at the end, and so are the app's saved window frames.
#
# It serves its pages on 127.0.0.1 (lad10_server.py); /input.html reports every input event it gets to the server.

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

echo "LAD-12 acceptance suite"
echo "  build: $BUILD_DIR"
if [[ "${LAD12_FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this suite takes over the mouse and keyboard. Run it with LAD12_FOCUS_OK=1, with the user's OK."
    exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad12-tests.XXXXXX")"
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

D="$WORK/axdriver"
X="$WORK/inputposter"
P=""
SERVER_PID=""
cleanup() {
    [[ -n "$P" ]] && { "$D" "$P" quit >/dev/null 2>&1; sleep 2; kill -0 "$P" 2>/dev/null && kill -TERM "$P"; }
    [[ -s "$WORK/clipboard.saved" ]] && "$X" clipboard-restore "$WORK/clipboard.saved"
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null
    rm -rf "$WORK"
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
"$X" clipboard-save "$WORK/clipboard.saved"
defaults export "$DEFAULTS_DOMAIN" "$WORK/defaults.plist" 2>/dev/null

python3 -I "$HERE/lad10_server.py" "$WORK/port" "$WORK/requests.log" >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 20); do [[ -s "$WORK/port" ]] && break; sleep 0.25; done
PORT="$(cat "$WORK/port")"
B="http://127.0.0.1:$PORT"

before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
# SUITE_STDERR=prefix saves the app's stderr; SUITE_ARGS adds flags (e.g. -LadybirdLogWindows YES).
IO=(); [[ -n "${SUITE_STDERR:-}" ]] && IO=(--stderr "$SUITE_STDERR.$(date +%s).$RANDOM")
open -n -g "${IO[@]}" "$APP" --args ${SUITE_ARGS:-} -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO -ApplePersistenceIgnoreState YES --temporary-profile "$B/input.html?t"
for _ in $(seq 1 80); do
    for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
    [[ -n "$P" ]] && break
    sleep 0.25
done
[[ -z "$P" ]] && { fail "app-launches" "never started"; exit 1; }
for _ in $(seq 1 60); do "$D" "$P" exists page-view 2>/dev/null && break; sleep 0.25; done
"$D" "$P" resize 1000 640 >/dev/null
sleep 2
read -r PX PY _ _ <<<"$("$D" "$P" frame page-view)"
"$X" activate "$P" 2>/dev/null
for _ in $(seq 1 50); do [[ "$("$X" frontmost)" == "$P" ]] && break; sleep 0.2; done
[[ "$("$X" frontmost)" != "$P" ]] && { fail "app-comes-to-the-front" "frontmost is $("$X" frontmost)"; exit 1; }
pass "app-comes-to-the-front"

# The page's events since the log was last cleared, in the order the page sent them: "kind key=value ...".
events() {
    grep '^/event?' "$WORK/requests.log" | python3 -I -c '
import sys, urllib.parse
rows = [dict(urllib.parse.parse_qsl(l.strip().split("?", 1)[1], keep_blank_values=True)) for l in sys.stdin]
rows.sort(key=lambda r: int(r["seq"]))
for r in rows:
    if r["kind"] in ("state", "selection"): continue
    print(r["kind"], " ".join(f"{k}={v}".replace(chr(10), chr(92) + "n") for k, v in r.items() if k not in ("seq", "kind", "src")))'
}
last_value() { events | grep '^input ' | tail -1 | sed -E 's/.* value=(.*) inputType=.*/\1/'; }
last_state() { grep 'kind=state' "$WORK/requests.log" | tail -1; }
clear_log() { sleep 0.3; : >"$WORK/requests.log"; }
at() { echo $((PX + $1)) $((PY + $2)); } # page CSS px (scale 1) -> screen points
click() { "$X" click "$P" $(at "$1" "$2") "${3:-0}" "${4:-1}"; }

# ---------------------------------------------------------------------------------------------------------------------
section "1. Typing"

click 70 50
"$X" key "$P" a cmd
"$X" key "$P" delete
clear_log
"$X" type "$P" "Hello, World! 123"
sleep 0.8
expect "typed-text-arrives-exactly" "value: '$(last_value)'" test "$(last_value)" == "Hello, World! 123"
expect "keys-have-codes" "$(events | grep '^keydown key=W ' | head -1)" bash -c "grep -q '^keydown key=W code=KeyW mods=S ' <<<\"\$0\"" "$(events)"
downs="$(events | grep -c '^keydown ')"; ups="$(events | grep -c '^keyup ')"
expect "every-key-comes-up" "$downs keydowns, $ups keyups" test "$downs" -eq "$ups"

clear_log
"$X" key "$P" delete; "$X" key "$P" delete
sleep 0.5
expect "backspace-deletes" "value: '$(last_value)'" test "$(last_value)" == "Hello, World! 1"
"$X" key "$P" left; "$X" key "$P" left; "$X" type "$P" "X"
sleep 0.5
expect "arrows-move-the-caret" "value: '$(last_value)'" test "$(last_value)" == "Hello, World!X 1"
"$X" key "$P" a ctrl; "$X" type "$P" "Q"
sleep 0.5
expect "control-a-goes-to-the-start" "value: '$(last_value)'" test "$(last_value)" == "QHello, World!X 1"
"$X" key "$P" a cmd; "$X" type "$P" "z"
sleep 0.5
expect "command-a-selects-all" "value: '$(last_value)'" test "$(last_value)" == "z"
"$X" key "$P" return; "$X" type "$P" "y"
sleep 0.5
expect "return-types-a-newline" "value: '$(last_value)'" test "$(last_value)" == 'z\ny'

clear_log
"$X" key "$P" tab
sleep 0.8
expect "tab-moves-focus" "$(last_state)" bash -c "grep -q 'active=second' <<<\"\$0\"" "$(last_state)"
"$X" key "$P" tab shift
sleep 0.8
expect "shift-tab-moves-focus-back" "$(last_state)" bash -c "grep -q 'active=text' <<<\"\$0\"" "$(last_state)"
expect "tab-types-nothing" "$(events | grep '^input ')" bash -c "! grep -q '^input ' <<<\"\$0\"" "$(events)"

# ---------------------------------------------------------------------------------------------------------------------
section "2. Shortcuts and the clipboard"

clear_log
"$X" key "$P" a cmd
"$X" key "$P" c cmd
sleep 0.8
expect "command-c-copies-from-the-page" "clipboard: '$("$X" clipboard-get)'" test "$("$X" clipboard-get)" == $'z\ny'
expect "command-shortcuts-reach-the-page" "$(events | grep -E '^key(down|up) key=(a|c) ')" bash -c "grep -q '^keydown key=c code=KeyC mods=M' <<<\"\$0\"" "$(events)"
# AppKit sends no keyUp for a key pressed with Command held; the page must still hear it come up (the Qt frontend does).
expect "command-keys-come-up" "$(events | grep -E '^key(down|up) key=(a|c|Meta) ' | tr '\n' ';')" \
    bash -c "grep -q '^keyup key=a ' <<<\"\$0\" && grep -q '^keyup key=c ' <<<\"\$0\"" "$(events)"

"$X" clipboard-set "from the Mac"
"$X" key "$P" a cmd
"$X" key "$P" v cmd
sleep 0.6
expect "command-v-pastes-into-the-page" "value: '$(last_value)'" test "$(last_value)" == "from the Mac"
"$X" key "$P" a cmd
"$X" key "$P" x cmd
sleep 0.6
expect "command-x-cuts" "clipboard holds something else (not shown: it may be the user's), events: $(events | grep '^input' | tail -1)" \
    bash -c "[[ \"\$0\" == 'from the Mac' ]] && grep -q 'inputType=deleteByCut' <<<\"\$1\"" "$("$X" clipboard-get)" "$(events)"
"$X" key "$P" z cmd
sleep 0.6
expect "command-z-undoes" "value: '$(last_value)'" test "$(last_value)" == "from the Mac"

clear_log
"$X" key "$P" s cmd
sleep 0.6
expect "page-gets-command-s" "$(events | tr '\n' ';')" bash -c "grep -q '^keydown key=s code=KeyS mods=M' <<<\"\$0\"" "$(events)"
# ⌘R belongs to the browser: it reloads, and the page doesn't get it.
clear_log
"$X" key "$P" r cmd
sleep 1.5
expect "command-r-does-not-reach-the-page" "$(events | grep 'key=r')" bash -c "! grep -q '^keydown key=r ' <<<\"\$0\"" "$(events)"
expect "command-r-reloads" "requests for the page: $(grep -c '^/input.html' "$WORK/requests.log")" \
    test "$(grep -c '^/input.html' "$WORK/requests.log")" -ge 1
sleep 1

# The address field has the keyboard: shortcuts go to it, not the page.
read -r ax ay aw ah <<<"$("$D" "$P" frame address-field)"
"$X" click "$P" $((ax + aw / 2)) $((ay + ah / 2))
sleep 0.4
clear_log
"$X" key "$P" a cmd
"$X" key "$P" c cmd
sleep 0.6
expect "command-c-in-the-address-field-copies-the-url" "clipboard: '$("$X" clipboard-get)'" bash -c "[[ \"\$0\" == '$B/input.html'* ]]" "$("$X" clipboard-get)"
expect "page-gets-no-keys-while-the-field-has-focus" "$(events | grep '^key' | tr '\n' ';')" bash -c "! grep -q '^key' <<<\"\$0\"" "$(events)"
expect "page-loses-focus-to-the-field" "$(last_state)" bash -c "grep -q 'focus=false' <<<\"\$0\"" "$(last_state)"
"$X" key "$P" escape

# ⌘⌫ in a page's text field deletes to the line's start. ⇧⌘⌫ is the browser's (Clear Browsing Data…): from a text field
# too it opens that, edits nothing, and the page hears no Backspace. (It did nothing at all while a page had the
# keyboard until 2026-12-11: AppKit binds it to the same edit as ⌘⌫ and the page swallowed it.)
click 70 50
"$X" key "$P" a cmd; "$X" type "$P" "one two"
sleep 0.5
"$X" key "$P" delete cmd
sleep 0.6
expect "command-delete-deletes-to-the-line-start" "value: '$(last_value)'" test "$(last_value)" == ""
"$X" type "$P" "kept"
sleep 0.5
clear_log
tabs0="$("$D" "$P" count tab-row 2>/dev/null)"
"$X" key "$P" delete cmd,shift
clear_ok=0
for _ in $(seq 1 25); do [[ "$("$D" "$P" read tab-url 2>/dev/null)" == "about:settings#clearBrowsingData" ]] && { clear_ok=1; break; }; sleep 0.2; done
expect "shift-command-delete-in-a-text-field-opens-clear-browsing-data" "tab rows $tabs0 then $("$D" "$P" count tab-row 2>/dev/null); url '$("$D" "$P" read tab-url 2>/dev/null)'" test "$clear_ok" -eq 1
expect "and-the-page-hears-no-backspace-and-loses-no-text" "$(events | grep -E '^(keydown key=Backspace|input )' | tr '\n' ';')" bash -c "! grep -q -E '^(keydown key=Backspace|input )' <<<\"\$0\"" "$(events)"
if [[ $clear_ok -eq 1 ]]; then
    "$X" key "$P" w cmd
    sleep 0.8
    expect "command-w-closes-it-and-shows-the-page-again" "tab rows $("$D" "$P" count tab-row 2>/dev/null), wanted $tabs0; url '$("$D" "$P" read tab-url 2>/dev/null)'" bash -c "[[ \$('$D' $P count tab-row) == $tabs0 && \$('$D' $P read tab-url) == '$B/input.html'* ]]"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "3. The mouse"

clear_log
click 100 150
sleep 0.6
expect "click-lands-where-it-was-made" "$(events | grep '^mousedown' | head -1)" bash -c "grep -q '^mousedown button=0 buttons=1 detail=1 x=100 y=150 ' <<<\"\$0\"" "$(events)"
expect "click-makes-a-click" "$(events | grep -c '^click ')" test "$(events | grep -c '^click button=0 ')" -eq 1
expect "page-gets-focus-on-click" "$(last_state)" bash -c "sleep 0.6; grep -q 'focus=true' \"$WORK/requests.log\""

clear_log
click 40 190 0 2
sleep 0.6
expect "double-click" "$(events | grep -E '^(dblclick|mousedown)' | tr '\n' ';')" bash -c "grep -q '^dblclick button=0 buttons=0 detail=2 x=40 y=190' <<<\"\$0\"" "$(events)"
expect "double-click-selects-a-word" "$(grep 'kind=selection' "$WORK/requests.log" | tail -1)" bash -c "grep -q 'text=alpha' \"$WORK/requests.log\""

clear_log
click 200 300 1
sleep 0.6
echo "       on screen after the right-click: $("$D" "$P" cg-windows 2>/dev/null | tr '\n' ';'); frontmost $("$X" frontmost 2>/dev/null)"
expect "right-click" "$(events | grep -E '^(mousedown|contextmenu)' | tr '\n' ';')" \
    bash -c "grep -q '^mousedown button=2 buttons=2 ' <<<\"\$0\" && grep -q '^contextmenu button=2 ' <<<\"\$0\"" "$(events)"
# Since LAD-30 a right-click opens the page's menu; close it before going on.
"$D" "$P" cg-windows 2>/dev/null | grep -q '^101 ' && { "$X" key "$P" escape; sleep 0.4; }

clear_log
"$X" move "$P" $(at 300 300)
sleep 0.2
"$X" move "$P" $(at 310 280)
sleep 0.5
expect "pointer-moves-reach-the-page" "$(events | grep '^mousemove' | tail -1)" bash -c "grep -q '^mousemove x=310 y=280 buttons=0' <<<\"\$0\"" "$(events)"
clear_log
"$X" drag "$P" $(at 22 190) $(at 150 190) 20
sleep 0.6
expect "drag-moves-carry-the-button" "$(events | grep '^mousemove' | tail -1)" bash -c "grep -q '^mousemove x=150 y=190 buttons=1' <<<\"\$0\"" "$(events)"
expect "drag-selects-text" "$(grep 'kind=selection' "$WORK/requests.log" | tail -1)" \
    bash -c "grep 'kind=selection' \"$WORK/requests.log\" | tail -1 | grep -q 'text=alpha'"
clear_log
"$X" move "$P" $(at 100 300)
"$X" move "$P" $((PX - 100)) $((PY + 300))
sleep 0.6
expect "leaving-the-page-is-told" "$(events | tr '\n' ';')" bash -c "grep -q '^docleave' <<<\"\$0\"" "$(events)"

# ---------------------------------------------------------------------------------------------------------------------
section "4. Scrolling"

sy() { last_state | sed -E 's/.*sy=([0-9.]+).*/\1/'; }
sx() { last_state | sed -E 's/.*sx=([0-9.]+).*/\1/'; }
click 600 400
clear_log
"$X" wheel "$P" $(at 600 400) -1 0 1
sleep 0.8
expect "wheel-line-scrolls-40px-down" "$(events | grep '^wheel' | tr '\n' ';') scrollY $(sy)" \
    bash -c "grep -q '^wheel dx=0 dy=40 mode=0' <<<\"\$0\" && [[ \$1 == 40 ]]" "$(events)" "$(sy)"
"$X" wheel "$P" $(at 600 400) 1 0 1
sleep 0.8
expect "wheel-scrolls-back-up" "scrollY $(sy)" test "$(sy)" == 0
"$X" wheel "$P" $(at 600 400) 0 -2 1
sleep 0.8
expect "wheel-scrolls-sideways" "scrollX $(sx)" test "$(sx)" == 80
"$X" wheel "$P" $(at 600 400) 0 2 1
sleep 0.5
clear_log
"$X" swipe "$P" $(at 600 400) -300 0
sleep 1.2
expect "touchpad-scroll-is-exact" "scrollY $(sy) after a 300px swipe" test "$(sy)" == 300
clear_log
"$X" swipe "$P" $(at 600 400) -300 1
sleep 1.5
s="$(sy)"
expect "touchpad-momentum-keeps-scrolling" "scrollY $s after a second 300px swipe with momentum (more than 700 expected)" bash -c "(( \${0%.*} > 700 ))" "$s"

# ---------------------------------------------------------------------------------------------------------------------
section "5. Escape stops a load"

"$D" "$P" submit address-field "$B/slow-5000.html" >/dev/null
sleep 0.3
click 600 400
"$X" key "$P" escape
sleep 0.8
expect "escape-stops-loading" "$("$D" "$P" read tab-state)" bash -c "[[ \$('$D' $P read tab-state) == *' idle '* ]]"
sleep 5
expect "stopped-page-never-arrives" "title: $("$D" "$P" read tab-title)" test "$("$D" "$P" read tab-title)" == Input

# ---------------------------------------------------------------------------------------------------------------------
section "6. Tabs from the keyboard and the mouse (LAD-14)"

rows() { "$D" "$P" count tab-row 2>/dev/null; }
row_titles() { "$D" "$P" read-all tab-row 2>/dev/null | paste -sd '|' -; }
sel() { "$D" "$P" selected tab-row 2>/dev/null; }
title_() { "$D" "$P" read tab-title 2>/dev/null; }
wait_title() { local i; for ((i = 0; i < $1 * 5; i++)); do [[ "$(title_)" == "$2" ]] && return 0; sleep 0.2; done; return 1; }
wait_rows() { local i; for ((i = 0; i < 15; i++)); do [[ "$(rows)" == "$1" ]] && return 0; sleep 0.2; done; return 1; }
row_center() { local x y w h; read -r x y w h <<<"$("$D" "$P" nth tab-row "$1" frame)"; [[ $h -gt 40 ]] && h=28; echo $((x + w / 2)) $((y + h / 2)); }  # a row is about 28 pt; see the AX frame check
row_of() { "$D" "$P" read-all tab-row | grep -n -x -- "$1" | head -1 | cut -d: -f1; } # title -> 1-based row
go() { "$X" key "$P" l cmd; sleep 0.4; "$X" type "$P" "$1"; "$X" key "$P" return; }

click 600 400
n0="$(rows)"
input_row="$(row_of Input)"
echo "       rows at the start: $(row_titles)"
"$X" key "$P" t cmd
sleep 0.5
# LAD-55: ⌘T opens the command bar, its field empty and with the keyboard.
# The field's AXValue only: "read" falls back to the AX label, which is the placeholder.
is() { [[ "$("${@:2}")" == "$1" ]]; } # is <expected> <command...>
until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.2; done; }
bar_value_() { "$D" "$P" nth command-bar-field 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; }
expect "command-t-opens-the-command-bar" "focused: $("$D" "$P" focused command-bar-field 2>&1)" until_ 3 is yes "$D" "$P" focused command-bar-field
expect "command-t-starts-an-empty-field" "field '$(bar_value_)'" test "$(bar_value_)" == ""
expect "command-t-adds-no-row-before-typing" "rows: $(row_titles)" test "$(rows)" == "$n0"
"$X" type "$P" "$B/a.html"
"$X" key "$P" return
expect "command-t-then-typing-opens-a-tab" "title '$(title_)'" wait_title 10 "Page A"
expect "command-t-tab-goes-after-the-shown-one" "rows: $(row_titles), selected $(sel)" \
    bash -c "[[ '$(rows)' == $((n0 + 1)) && '$(sel)' == $((input_row + 1)) && '$(row_of 'Page A')' == $((input_row + 1)) ]]"

"$X" key "$P" l cmd
sleep 0.5
expect "command-l-shows-the-full-url" "bar field '$(bar_value_)'" until_ 3 is "$B/a.html" bar_value_
"$X" type "$P" "$B/b.html" # Replaces the URL only if ⌘L selected it all.
"$X" key "$P" return
expect "command-l-selects-the-url-to-type-over" "title '$(title_)' url '$("$D" "$P" read tab-url)'" wait_title 10 "Page B"
"$X" key "$P" [ cmd
expect "command-[-goes-back" "title '$(title_)'" wait_title 5 "Page A"
"$X" key "$P" ] cmd
expect "command-]-goes-forward" "title '$(title_)'" wait_title 5 "Page B"
go "$B/slow-5000.html"
sleep 0.8
"$X" key "$P" . cmd
sleep 0.8
expect "command-period-stops-loading" "$("$D" "$P" read tab-state)" bash -c "[[ \$('$D' $P read tab-state) == *' idle '* ]]"
expect "stopped-tab-keeps-its-page" "title '$(title_)'" wait_title 6 "Page B"

go "$B/c.html"
wait_title 10 "Page C"
last="$(rows)"
"$X" key "$P" 1 cmd
sleep 0.5
expect "command-1-shows-the-first-tab" "selected $(sel)" test "$(sel)" == 1
"$X" key "$P" 9 cmd
sleep 0.5
expect "command-9-shows-the-last-tab" "selected $(sel) of $last" test "$(sel)" == "$last"
"$X" key "$P" tab ctrl
sleep 0.5
expect "control-tab-wraps-to-the-first" "selected $(sel)" test "$(sel)" == 1
"$X" key "$P" tab ctrl,shift
sleep 0.5
expect "control-shift-tab-wraps-to-the-last" "selected $(sel)" test "$(sel)" == "$last"
"$X" key "$P" 2 cmd
sleep 0.5
expect "command-2-shows-the-second-tab" "selected $(sel)" test "$(sel)" == 2

ri="$(row_of Input)"; rc="$(row_center "$ri")"
row_map="$(for i in $(seq 1 "$(rows)"); do echo "$i:$("$D" "$P" nth tab-row "$i" frame 2>/dev/null | awk '{print $2}')"; done | paste -sd ' ' -)"
"$X" click "$P" $rc
sleep 0.6
expect "clicking-a-row-shows-its-tab" "title '$(title_)', selected $(sel); rows $(row_titles); Input is row $ri, clicked at $rc; row y: $row_map" wait_title 3 "Input"

# Hovering a row that isn't shown brings its close button; clicking that closes only that tab.
target="$(row_of 'Page C')"
read -r hx hy <<<"$(row_center "$target")"
"$X" move "$P" $((hx - 20)) "$hy" # Come in from the side, as a hand would.
sleep 0.3
"$X" move "$P" "$hx" "$hy"
sleep 0.8
expect "hover-shows-the-close-button" "row $target: $("$D" "$P" nth tab-row "$target" actions | tr '\n' ' ')" \
    "$D" "$P" nth tab-row "$target" exists tab-close-button
read -r bx by bw bh <<<"$("$D" "$P" nth tab-row "$target" frame tab-close-button 2>/dev/null)"
n1="$(rows)"
[[ -n "${bx:-}" ]] && "$X" click "$P" $((bx + bw / 2)) $((by + bh / 2))
expect "close-button-closes-that-tab" "rows: $(row_titles)" wait_rows $((n1 - 1))
expect "close-button-keeps-the-shown-tab" "title '$(title_)'" test "$(title_)" == "Input"
"$X" move "$P" $(at 600 400)
sleep 0.4
# The shown tab's row keeps its close button (the app's design: hovered or selected). No other row has one once the
# pointer is over the page.
others=""; for i in $(seq 1 "$(rows)"); do "$D" "$P" nth tab-row "$i" exists tab-close-button 2>/dev/null && ! "$D" "$P" selected tab-row 2>/dev/null | grep -q -x "$i" && others+="$i "; done
expect "close-button-stays-only-on-the-shown-tab-when-the-mouse-leaves" "rows $(rows); unselected rows with a close button: $others; selected: $("$D" "$P" selected tab-row 2>/dev/null | tr '\n' ' ')" test -z "$others"

# ⌘-clicking a link opens it in a new tab behind, without leaving the page or the app. The scrolling checks left the
# page scrolled: back to the top first, so the link is where the page put it.
"$X" wheel "$P" $(at 600 400) 200 0 3
sleep 1
expect "page-is-back-at-the-top" "$(last_state)" test "$(sy)" == 0
n2="$(rows)"
"$X" click "$P" $(at 410 125) 0 1 cmd
sleep 1.5
expect "command-click-opens-a-tab" "rows: $(row_titles)" wait_rows $((n2 + 1))
expect "command-click-tab-opens-behind" "title '$(title_)', selected $(sel)" test "$(title_)" == "Input"
expect "command-click-tab-loads" "rows: $(row_titles)" bash -c "[[ '$(row_titles)' == *Input*Input* ]]"
expect "command-click-keeps-the-app-in-front" "frontmost $("$X" frontmost)" test "$("$X" frontmost)" == "$P"

# Dragging a row to the top of the list moves the tab there.
n3="$(rows)"
from="$n3"
moved="$("$D" "$P" nth tab-row "$from" read)"
read -r fx fy <<<"$(row_center "$from")"
read -r tx ty _ _ <<<"$("$D" "$P" nth tab-row 1 frame)"
"$X" drag "$P" "$fx" "$fy" $((tx + 40)) $((ty + 3)) 30 # Dropped on the top edge of the first row.
sleep 1
expect "dragging-a-row-moves-the-tab" "rows: $(row_titles) (moved '$moved')" test "$(row_of "$moved")" == 1
expect "dragging-keeps-every-tab" "rows: $(row_titles)" test "$(rows)" == "$n3"

# ⌘W closes the shown tab; Clear Tabs closes the rest; ⌘W in a window without tabs closes the window.
"$X" click "$P" $(row_center "$(row_of Input)")
sleep 0.5
click 600 400
inputs="$("$D" "$P" read-all tab-row | grep -c -x Input)" # The ⌘-clicked link is a second Input tab.
"$X" key "$P" w cmd
expect "command-w-closes-the-shown-tab" "rows: $(row_titles)" wait_rows $((n3 - 1))
expect "command-w-keeps-the-window" "windows: $("$D" "$P" windows)" test "$("$D" "$P" windows)" == 1
expect "command-w-removes-the-tab-it-closed" "rows: $(row_titles), Input tabs before: $inputs" \
    test "$("$D" "$P" read-all tab-row | grep -c -x Input)" == $((inputs - 1))
"$D" "$P" menu Tabs "Clear Tabs" >/dev/null 2>&1
expect "clear-tabs-menu-closes-every-tab" "rows: $(row_titles)" wait_rows 0

# ---------------------------------------------------------------------------------------------------------------------
section "7. Closing"

"$X" key "$P" w cmd
sleep 1.5
expect "command-w-closes-a-window-without-tabs" "windows: $("$D" "$P" windows)" test "$("$D" "$P" windows)" == 0

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
