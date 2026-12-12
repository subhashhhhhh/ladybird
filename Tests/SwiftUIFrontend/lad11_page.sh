#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-11 ("show the page in an NSView with CALayerHost"): the page shows in the card,
# upright and unstretched, in rounded corners, at the size of the card in device pixels; it follows resizes; it knows
# its screen and window; it is hidden when its window can't be seen, and repaints when it can again.
#
# It never builds. It serves its own pages on 127.0.0.1 (lad10_server.py), drives the app through the accessibility API
# (AXDriver.swift) without activating it, and reads pixels from captures of the app's own window only (screencapture -l,
# ImageProbe.swift), which it deletes. The page reports what it sees (size, scale, screen, visibility, animation frames)
# back to the server. Launches use a temporary profile and don't save window state.
#
# Not run here, and listed as NOT RUN: fullscreen (it switches Spaces, so it needs the user's OK), and a display of
# another scale than the ones attached.
#
# Usage: Tests/SwiftUIFrontend/lad11_page.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad11-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
# Only the test build's reports (by its bundle identifier; a report hides the path under the home folder): the user's
# own Spinne (/Applications) may crash while a suite runs.
crash_reports() { local f; for f in ~/Library/Logs/DiagnosticReports/Spinne-*; do [[ -f "$f" ]] && grep -q -m1 -F '"CFBundleIdentifier":"org.spinne.Spinne.Development"' "$f" 2>/dev/null && basename "$f"; done | sort; }
CRASH_REPORTS_BEFORE="$(crash_reports)"
HERE="$SOURCE_DIR/Tests/SwiftUIFrontend"

PASSED=0
FAILED=0
FAILED_NAMES=()
NOT_RUN=()
pass() { PASSED=$((PASSED + 1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() {
    FAILED=$((FAILED + 1))
    FAILED_NAMES+=("$1")
    printf '  \033[31mFAIL\033[0m %s\n' "$1"
    [[ -n "${2:-}" ]] && printf '       %s\n' "$2"
}
not_run() { NOT_RUN+=("$1"); printf '  \033[33mNOT RUN\033[0m %s: %s\n' "$1" "$2"; }
expect() { local name="$1" detail="$2"; shift 2; if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name" "$detail"; fi; }
section() { printf '\n== %s\n' "$1"; }

STARTED_PIDS=""
SERVER_PID=""
DEFAULTS_DOMAIN="org.spinne.Spinne.Development"
cleanup() {
    # Leave no trace: the window size this suite set is saved in the app's defaults.
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null; done
    [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "LAD-11 acceptance suite"
defaults export "$DEFAULTS_DOMAIN" "$WORK/defaults.plist" 2>/dev/null
echo "  build: $BUILD_DIR"

# ---------------------------------------------------------------------------------------------------------------------
section "0. Setup"

# A locked screen shows no window to capture ("could not create image from window"), so nothing here could be judged:
# the suite does not run then (seen 2026-12-12, when the user had left and 73 checks failed for it).
if ioreg -n Root -d1 -a 2>/dev/null | grep -A1 CGSSessionScreenIsLocked | grep -q '<true/>'; then
    echo "NOT RUN: the Mac's screen is locked, and windows can't be captured while it is. Nothing was launched."
    exit 3
fi

D="$WORK/axdriver"
I="$WORK/imageprobe"
W="$WORK/windowprobe"
for tool in AXDriver:"$D" ImageProbe:"$I" WindowProbe:"$W"; do
    if ! xcrun swiftc -O "$HERE/${tool%%:*}.swift" -o "${tool#*:}" >"$WORK/build.log" 2>&1; then
        fail "${tool%%:*}-compiles" "$(grep -m3 error "$WORK/build.log" | tr '\n' ' ')"
        exit 1
    fi
done
cat >"$WORK/screens.swift" <<'EOF'
import AppKit
// "x y width height visible-width visible-height scale" for each screen, in points, with y from the top.
let top = NSScreen.screens.first?.frame.maxY ?? 0
for s in NSScreen.screens {
    print(Int(s.frame.minX), Int(top - s.frame.maxY), Int(s.frame.width), Int(s.frame.height),
          Int(s.visibleFrame.width), Int(s.visibleFrame.height), s.backingScaleFactor)
}
EOF
xcrun swiftc -O "$WORK/screens.swift" -o "$WORK/screens" >/dev/null 2>&1
"$D" "$$" windows >/dev/null 2>&1
if [[ $? -eq 4 ]]; then
    fail "accessibility-permission" "the terminal running this suite needs Accessibility permission"
    exit 1
fi
pass "tools-ready"

python3 -I "$HERE/lad10_server.py" "$WORK/port" "$WORK/requests.log" >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 20); do [[ -s "$WORK/port" ]] && break; sleep 0.25; done
PORT="$(cat "$WORK/port" 2>/dev/null)"
[[ -z "$PORT" ]] && { fail "server-starts" "$(head -3 "$WORK/server.log")"; exit 1; }
B="http://127.0.0.1:$PORT"
pass "server-starts"
: >"$WORK/requests.log"

launch() {
    P=""
    local before
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO -ApplePersistenceIgnoreState YES --temporary-profile "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -z "$P" ]] && return 1
    STARTED_PIDS+=" $P"
    for _ in $(seq 1 60); do "$D" "$P" exists tab-state 2>/dev/null && break; sleep 0.25; done
    return 0
}
finish() {
    local pid="$1"
    "$D" "$pid" quit >/dev/null 2>&1 || kill -TERM "$pid" 2>/dev/null
    for _ in $(seq 1 40); do kill -0 "$pid" 2>/dev/null || return 0; sleep 0.25; done
    kill -TERM "$pid" 2>/dev/null
    sleep 2
    kill -9 "$pid" 2>/dev/null
}
read_() { "$D" "$P" read "$1" 2>/dev/null; }
# The page-frame line, without thousands separators ("1,052" -> "1052").
pf() { read_ page-frame | tr -d ',.'; }

# The page's last report of a kind ("load", "resize" or "visibility"), as "key=value" lines.
last_report() { grep "^/report?why=$1" "$WORK/requests.log" | tail -1 | cut -d'?' -f2 | tr '&' '\n'; }
field() { grep "^$2=" <<<"$1" | cut -d= -f2; }
# The page's animation-frame counter, as it last told it.
raf() { grep '^/raf?' "$WORK/requests.log" | tail -1 | cut -d'?' -f2 | cut -d'&' -f1; }
# The window position the page last saw, as "x,y".
page_position() { grep '^/raf?' "$WORK/requests.log" | tail -1 | sed -E 's/.*sx=(-?[0-9]+)&sy=(-?[0-9]+).*/\1,\2/'; }
# hidden_frames <since-line> <seconds>: waits, then prints "<reports> <frames>": how many of the page's reports since that
# line of the log were sent while it was hidden, and how many animation frames it ran between the first and last of them.
hidden_frames() {
    sleep "$2"
    tail -n +"$1" "$WORK/requests.log" | grep '^/raf?' | grep 'vis=hidden' | cut -d'?' -f2 | cut -d'&' -f1 |
        awk 'NR==1{first=$1} {last=$1; n++} END{print n+0, (n ? last-first : 0)}'
}
log_lines() { wc -l <"$WORK/requests.log" | tr -d ' '; }
raf_in() { local a b; a="$(raf)"; sleep "$1"; b="$(raf)"; echo $(((${b:-0}) - (${a:-0}))); }

# The CoreGraphics id of our app's window of the given size in points (the AX window frame's size).
window_id() {
    local w="$1" h="$2"
    "$W" "$P" | awk -v w="$w" -v h="$h" '$1==w && $2==h {print $3; exit}'
}
# capture <name>: captures our window only, to $WORK/<name>.png. Uses the window's current size from AX, or the size given.
capture() {
    local w="${2:-}" h="${3:-}" wx wy px py pw ph
    if [[ -z "$w" ]]; then read -r _ _ w h <<<"$("$D" "$P" window-frame 2>/dev/null)"; fi
    local wid
    wid="$(window_id "$w" "$h")"
    [[ -n "$wid" ]] && screencapture -x -o -l"$wid" "$WORK/$1.png" 2>/dev/null
    # Pixel checks look only inside the page view, in the capture's pixels: when the app is in front, the window's
    # buttons are red, yellow and green too.
    read -r wx wy _ _ <<<"$("$D" "$P" window-frame 2>/dev/null)"
    read -r px py pw ph <<<"$("$D" "$P" frame page-view 2>/dev/null)"
    if [[ -n "${px:-}" && -n "${wx:-}" ]]; then
        echo "$(((px - wx) * SCALE)) $(((py - wy) * SCALE)) $((pw * SCALE)) $((ph * SCALE))" >"$WORK/$1.region"
    else
        : >"$WORK/$1.region"
    fi
}
GREEN="0 255 0"; RED="255 0 0"; YELLOW="255 255 0"; MAGENTA="255 0 255"; BLUE="0 0 255"
bbox() { IMAGEPROBE_REGION="$(cat "$WORK/$1.region" 2>/dev/null)" "$I" "$WORK/$1.png" bbox $2 80 2>/dev/null; }
count() { IMAGEPROBE_REGION="$(cat "$WORK/$1.region" 2>/dev/null)" "$I" "$WORK/$1.png" count $2 80 2>/dev/null; }

# check_page <name> <label>: in the capture, the page fills a card with its four markers in their own corners at their
# own size (40 CSS px), clipped to rounded corners. Sets CARD to the page's "x y w h" in pixels.
check_page() {
    local name="$1" label="$2" g r y m b m_px=$((40 * SCALE))
    CARD="$(bbox "$name" "$GREEN")"
    expect "$label-page-shows" "no page in the capture" test -n "$CARD"
    [[ -z "$CARD" ]] && return
    local cx cy cw ch
    read -r cx cy cw ch <<<"$CARD"
    r="$(bbox "$name" "$RED")"; y="$(bbox "$name" "$YELLOW")"; m="$(bbox "$name" "$MAGENTA")"; b="$(bbox "$name" "$BLUE")"
    expect "$label-upright-and-unstretched" "card [$CARD] red [$r] yellow [$y] magenta [$m] blue [$b], each must be ${m_px}px in its own corner" \
        test "$r" == "$cx $cy $m_px $m_px" -a "$y" == "$((cx + cw - m_px)) $cy $m_px $m_px" \
        -a "$m" == "$cx $((cy + ch - m_px)) $m_px $m_px" -a "$b" == "$((cx + cw - m_px)) $((cy + ch - m_px)) $m_px $m_px"
    # Rounded corners: the card's own corner pixel is not the page's, and each corner marker lost a little to the clip.
    local corner red_count
    corner="$("$I" "$WORK/$name.png" pixel "$cx" "$cy")"
    red_count="$(count "$name" "$RED")"
    local cr cg cb
    read -r cr cg cb <<<"$corner"
    expect "$label-corners-rounded" "corner pixel ($cx,$cy) is '$corner'; red marker has $red_count of $((m_px * m_px)) pixels" \
        test "$red_count" -lt $((m_px * m_px)) -a "$red_count" -gt $((m_px * m_px * 9 / 10)) -a \( "$cr" -lt 175 -o "$cg" -gt 80 -o "$cb" -gt 80 \)
}

# ---------------------------------------------------------------------------------------------------------------------
section "1. The first page after a background launch"

read -r SCREEN_X SCREEN_Y SCREEN_W SCREEN_H SCREEN_VW SCREEN_VH SCALE_F <<<"$("$WORK/screens" | head -1)"
SCALE="${SCALE_F%.*}"
scales="$("$WORK/screens" | awk '{print $7}' | sort -u | tr '\n' ' ')"
echo "       screens: $("$WORK/screens" | tr '\n' ';') scales: $scales"

if ! launch; then
    fail "app-launches" "the app never started"
    exit 1
fi
pass "app-launches"
# A known size: the window opens at whatever size it was last given.
"$D" "$P" resize 900 560 >/dev/null 2>&1
sleep 0.5
"$D" "$P" submit address-field "$B/paint.html" >/dev/null 2>&1
for _ in $(seq 1 60); do [[ -n "$(last_report load)" ]] && break; sleep 0.25; done
sleep 1
expect "never-came-to-the-front" "frontmost is our app" bash -c "[[ \$(osascript -e 'tell application \"System Events\" to get unix id of first process whose frontmost is true' 2>/dev/null) != $P ]]"
capture first
check_page first "first-paint"
LOAD="$(last_report load)"
dpr="$(field "$LOAD" dpr)"
iw="$(field "$LOAD" iw)"; ih="$(field "$LOAD" ih)"
read -r _ _ cw ch <<<"${CARD:-0 0 0 0}"
expect "page-scale-is-the-screens" "devicePixelRatio $dpr, screen scale $SCALE_F" bash -c "[[ \$(echo '$dpr == $SCALE_F' | bc) == 1 ]]"
expect "page-layout-size-is-the-card-in-css-px" "innerWidth×innerHeight $iw×$ih × $dpr vs card ${cw}×${ch} px" \
    bash -c "[[ \$(echo '$iw * $dpr' | bc | cut -d. -f1) == $cw && \$(echo '$ih * $dpr' | bc | cut -d. -f1) == $ch ]]"
viewport="$(pf | grep -oE 'viewport [0-9]+×[0-9]+' | grep -oE '[0-9]+×[0-9]+')"
expect "viewport-is-the-card-in-device-pixels" "page-frame says viewport $viewport, card is ${cw}×${ch}" test "$viewport" == "${cw}×${ch}"
expect "frame-line-shows-the-shown-frame" "page-frame: '$(pf)', card ${cw}×${ch}" bash -c "[[ \"\$0\" == 'frame shown · viewport ${cw}×${ch}' ]]" "$(pf)"
expect "page-view-is-an-accessibility-element" "no element with identifier page-view" "$D" "$P" exists page-view

if [[ "$scales" == "1 " ]]; then
    not_run "viewport-on-a-2x-display" "no 2x display is attached; the checks above hold for scale 1 only"
elif [[ "$scales" == "2 " ]]; then
    not_run "viewport-on-a-1x-display" "no 1x display is attached"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "2. The page knows its screen and window"

read -r wx wy ww wh <<<"$("$D" "$P" window-frame)"
expect "screen-size-reaches-the-page" "screen.width×height $(field "$LOAD" sw)×$(field "$LOAD" sh), the screen is ${SCREEN_W}×${SCREEN_H}" \
    test "$(field "$LOAD" sw)x$(field "$LOAD" sh)" == "${SCREEN_W}x${SCREEN_H}"
expect "available-screen-size-reaches-the-page" "screen.availWidth×availHeight $(field "$LOAD" aw)×$(field "$LOAD" ah), visible frame ${SCREEN_VW}×${SCREEN_VH}" \
    test "$(field "$LOAD" aw)x$(field "$LOAD" ah)" == "${SCREEN_VW}x${SCREEN_VH}"
expect "window-position-reaches-the-page" "screenX,screenY $(field "$LOAD" sx),$(field "$LOAD" sy), window at $wx,$wy" \
    test "$(field "$LOAD" sx),$(field "$LOAD" sy)" == "$wx,$wy"
"$D" "$P" move 300 200 >/dev/null 2>&1
sleep 1.5
read -r mx my _ _ <<<"$("$D" "$P" window-frame)"
expect "window-move-reaches-the-page" "the page sees $(page_position), the window moved to $mx,$my" test "$(page_position)" == "$mx,$my"
expect "window-size-reaches-the-page" "outerWidth×outerHeight $(field "$LOAD" ow)×$(field "$LOAD" oh), window ${ww}×${wh}" \
    test "$(field "$LOAD" ow)x$(field "$LOAD" oh)" == "${ww}x${wh}"

# ---------------------------------------------------------------------------------------------------------------------
section "3. Resizing"

# Drags, as a user's drag of the window's corner: one step every 16 ms.
slowest=0
for leg in "60 800 500 1200 760" "60 1200 760 800 500" "60 800 500 1100 700" "40 1100 700 700 450" "40 700 450 1000 640"; do
    s="$("$D" "$P" resize-drag $leg 2>/dev/null)" || s=99999
    [[ $s -gt $slowest ]] && slowest=$s
done
expect "resizing-never-blocks-for-long" "the slowest resize step took ${slowest} ms (limit 100)" test "$slowest" -le 100
expect "app-responsive-after-resizing" "heartbeat: $(read_ engine-heartbeat)" bash -c "a=\$('$D' $P read engine-heartbeat); sleep 2.2; b=\$('$D' $P read engine-heartbeat); [[ \$a != \$b ]]"
sleep 1
# The last drag asks for 1000×640. A screen with less room below the window (the built-in 1440×900 one) gives less
# height: the checks go by the size the window got, which must be near what was asked.
read -r _ _ rw rh <<<"$("$D" "$P" window-frame 2>/dev/null)"
expect "after-resizing-the-window-is-about-the-size-asked" "window ${rw:-?}×${rh:-?}, asked 1000×640; screen $("$D" "$P" screens 2>/dev/null | head -1)" \
    test "${rw:-0}" -eq 1000 -a "${rh:-0}" -le 640 -a "${rh:-0}" -ge 560
capture resized "$rw" "$rh"
check_page resized "after-resizing"
read -r _ _ cw ch <<<"${CARD:-0 0 0 0}"
expect "after-resizing-card-follows-the-window" "card ${cw}×${ch} px in a ${rw}×${rh} window" test "$cw" -gt 600 -a "$ch" -gt "$(((rh - 140) * SCALE))"
RESIZE="$(last_report resize)"
expect "after-resizing-page-layout-follows" "innerWidth×innerHeight $(field "$RESIZE" iw)×$(field "$RESIZE" ih), card ${cw}×${ch} px" \
    bash -c "[[ \$(echo '$(field "$RESIZE" iw) * $SCALE_F' | bc | cut -d. -f1) == $cw && \$(echo '$(field "$RESIZE" ih) * $SCALE_F' | bc | cut -d. -f1) == $ch ]]"
expect "after-resizing-viewport-follows" "page-frame: '$(pf)', card ${cw}×${ch}" \
    bash -c "[[ \"\$0\" == *'viewport ${cw}×${ch}' ]]" "$(pf)"
expect "after-resizing-frame-line-follows" "page-frame: '$(pf)', card ${cw}×${ch}" \
    bash -c "[[ \"\$0\" == 'frame shown · viewport ${cw}×${ch}' ]]" "$(pf)"
expect "after-resizing-window-size-reaches-the-page" "outerWidth×outerHeight $(field "$RESIZE" ow)×$(field "$RESIZE" oh)" \
    test "$(field "$RESIZE" ow)x$(field "$RESIZE" oh)" == "${rw}x${rh}"

# While a drag is going on, the page is never stretched.
read -r _ _ w0 h0 <<<"$("$D" "$P" window-frame)"
wid_drag="$(window_id "$w0" "$h0")"
"$D" "$P" resize-drag 150 800 500 1300 800 >/dev/null 2>&1 &
drag=$!
for k in 1 2 3 4 5; do sleep 0.4; screencapture -x -o -l"$wid_drag" "$WORK/drag$k.png" 2>/dev/null; done
wait "$drag"
stretched=""
lagging=""
m_px=$((40 * SCALE))
step=$(((500 / 150 + 1) * SCALE + 1))
for k in 1 2 3 4 5; do
    for c in "$RED" "$BLUE"; do
        read -r _ _ mw mh <<<"$(bbox "drag$k" "$c")"
        if [[ -z "${mw:-}" || $mw -gt $m_px || $mh -gt $m_px ]]; then
            stretched+="[capture $k, marker $c: ${mw:-none}×${mh:-none}] "
        elif [[ $mw -lt $((m_px - step)) || $mh -lt $((m_px - step)) ]]; then
            lagging+="[capture $k, marker $c: ${mw}×${mh}, cut by more than one ${step}px drag step] "
        fi
    done
done
expect "never-stretched-while-resizing" "$stretched" test -z "$stretched"
# NB: Not a failure: like the Qt frontend, a page that misses a frame during a drag is not waited for again until the
#     drag pauses, so it may trail the window by a few steps.
[[ -n "$lagging" ]] && echo "       info: the page trailed the window during the drag: $lagging"

"$D" "$P" resize 320 240 >/dev/null 2>&1
sleep 1
expect "tiny-window-keeps-the-app-up" "the app ended" kill -0 "$P"
"$D" "$P" resize 900 560 >/dev/null 2>&1
sleep 1.5
capture back 900 560
check_page back "after-a-tiny-window"

# ---------------------------------------------------------------------------------------------------------------------
section "4. Visibility"

# The window is behind other windows, or on another Space: it counts as visible, and keeps painting.
expect "background-window-is-visible-to-the-page" "visibilityState at load: $(field "$LOAD" vis)" test "$(field "$LOAD" vis)" == visible
n="$(raf_in 2)"
expect "background-window-keeps-animating" "$n animation frames in 2 s" test "$n" -ge 20

mark="$(($(log_lines) + 1))"
"$D" "$P" hide
for _ in $(seq 1 30); do [[ "$(field "$(last_report visibility)" vis)" == hidden ]] && break; sleep 0.2; done
sleep 0.5
expect "hidden-app-hides-the-page" "last visibility report: $(field "$(last_report visibility)" vis)" test "$(field "$(last_report visibility)" vis)" == hidden
read -r reports n <<<"$(hidden_frames "$mark" 3)"
expect "hidden-app-stops-animating" "$n animation frames between $reports reports sent while hidden" test "$reports" -ge 2 -a "$n" -le 1
"$D" "$P" unhide
sleep 1.5
expect "unhidden-app-shows-the-page" "last visibility report: $(field "$(last_report visibility)" vis)" test "$(field "$(last_report visibility)" vis)" == visible
n="$(raf_in 2)"
expect "unhidden-app-animates-again" "$n animation frames in 2 s" test "$n" -ge 20
capture unhidden
check_page unhidden "after-unhide"

# Minimize last.
mark="$(($(log_lines) + 1))"
"$D" "$P" minimize
# NB: Count frames only once the page is hidden: the minimize animation takes a moment.
for _ in $(seq 1 30); do [[ "$(field "$(last_report visibility)" vis)" == hidden ]] && break; sleep 0.2; done
sleep 0.5
expect "minimized-window-hides-the-page" "last visibility report: $(field "$(last_report visibility)" vis)" test "$(field "$(last_report visibility)" vis)" == hidden
read -r reports n <<<"$(hidden_frames "$mark" 3)"
expect "minimized-window-stops-animating" "$n animation frames between $reports reports sent while minimized" test "$reports" -ge 2 -a "$n" -le 1
# NB: Restoring a minimized window through AX brings the app to the front, which this suite must not do.
not_run "restoring-a-minimized-window" "restoring it through AX activates the app; needs the user's OK"
not_run "fullscreen" "entering fullscreen switches Spaces; run only with the user's OK"
finish "$P"

left=""
for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && left+="$p "; done
expect "every-app-this-suite-started-has-ended" "still running: $left" test -z "$left"

# ---------------------------------------------------------------------------------------------------------------------
sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed, %d not run\n' "$PASSED" "$FAILED" "${#NOT_RUN[@]}"
[[ ${#NOT_RUN[@]} -gt 0 ]] && printf 'Not run: %s\n' "${NOT_RUN[*]}"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
