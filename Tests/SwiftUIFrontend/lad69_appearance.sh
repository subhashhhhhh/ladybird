#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for Spinne's own appearance (LAD-69, LAD-65): Light, Dark, or the Mac's. The builder must
# not edit this file. If a check is wrong, message the tester.
#
# Sections 1 to 4 need no Accessibility permission: the app is launched in the background (open -g, never activated), a
# page says in its title what it was told (prefers-color-scheme, and how often it changed), the window server gives that
# title, and colours are read from captures of the app's own windows only (screencapture -l), which are deleted.
#   1. -SpinneAppearance at launch, under each of the Mac's appearances (given to this copy alone by launch arguments:
#      the Mac's own setting is read, never changed): pages are told the right scheme once, the sidebar and the empty
#      page follow, and the argument is not written to the settings.
#   2. Spinne's own pages follow: Settings, Bookmarks, History and Downloads, each in a tab of the browser window
#      (LAD-76), are on the palette's paper, Light or Dark; with no tab the page's place is the window's colour.
#   3. The switch while running (-SpinneSwitch, the same code as the buttons): pages hear of each change once and at
#      once, an open Settings page and the sidebar follow each one, going back to the Mac's appearance leaves nothing
#      behind, and the choice is kept for the next launch.
#   4. Real sites (github.com, youtube.com, google.com and a page of its results) are dark in Dark and light in Light,
#      and github.com follows a switch while it is open. REAL_SITES=0 skips this section.
#   6. What servers are told: navigations carry Sec-CH-Prefers-Color-Scheme with the scheme the page will be shown in,
#      a navigation after a switch carries the new one, and requests from within a page don't carry it.
# Section 5 presses the real buttons (the theme picker's and Settings > Appearance), so it needs Accessibility.
#
# Usage: [SECTIONS="4 6"] Tests/SwiftUIFrontend/lad69_appearance.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad69-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
# Only the test build's reports (by its bundle identifier; a report hides the path under the home folder): the user's
# own Spinne (/Applications) may crash while a suite runs.
crash_reports() { local f; for f in ~/Library/Logs/DiagnosticReports/Spinne-*; do [[ -f "$f" ]] && grep -q -m1 -F '"CFBundleIdentifier":"org.spinne.Spinne.Development"' "$f" 2>/dev/null && basename "$f"; done | sort; }
CRASH_REPORTS_BEFORE="$(crash_reports)"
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
# SECTIONS="4 6" runs only those sections, for working on one; the verdict on a build is a run of them all.
want() { [[ -z "${SECTIONS:-}" || " $SECTIONS " == *" $1 "* ]] && return 0; echo "  NOT RUN: SECTIONS=$SECTIONS"; return 1; }

STARTED_PIDS=""
cleanup() {
    for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null; done
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    if [[ -n "${KEEP_WORK:-}" ]]; then echo "Kept $WORK"; else rm -rf "${WORK:?}"; fi
}
trap cleanup EXIT

echo "LAD-69 appearance suite"
echo "  build: $BUILD_DIR"

# ---------------------------------------------------------------------------------------------------------------------
section "0. Setup"

# A locked screen shows no window to capture ("could not create image from window"), so nothing here could be judged:
# the suite does not run then (seen 2026-12-12, when the user had left and 73 checks failed for it).
if ioreg -n Root -d1 -a 2>/dev/null | grep -A1 CGSSessionScreenIsLocked | grep -q '<true/>'; then
    echo "NOT RUN: the Mac's screen is locked, and windows can't be captured while it is. Nothing was launched."
    exit 3
fi

T="$SOURCE_DIR/Tests/SwiftUIFrontend"
WL="$WORK/windowlist"
IMG="$WORK/imageprobe"
D="$WORK/axdriver"
for tool in "WindowList:$WL" "ImageProbe:$IMG" "AXDriver:$D"; do
    if ! xcrun swiftc -O "$T/${tool%%:*}.swift" -o "${tool#*:}" >"$WORK/compile.log" 2>&1; then
        fail "tools-compile" "${tool%%:*}: $(grep -m3 error "$WORK/compile.log" | tr '\n' ' ')"
        exit 1
    fi
done
pass "tools-compile"
AX_OK=1
"$D" "$$" windows >/dev/null 2>&1
[[ $? -eq 4 ]] && AX_OK=0

# The page: says in its title what it is told and how often that changed, and paints with the system's colours.
PAGE="$WORK/scheme.html"
cat >"$PAGE" <<'EOF'
<!doctype html>
<html><head><meta charset="utf-8"><title>scheme ?</title><meta name="color-scheme" content="light dark"></head>
<body><p id="t"></p>
<script>
let n = 0;
const q = matchMedia('(prefers-color-scheme: dark)');
function show() { const s = q.matches ? 'dark' : 'light'; document.title = 'scheme ' + s + ' changes ' + n; document.getElementById('t').textContent = document.title; }
q.addEventListener('change', () => { n++; show(); });
show();
</script></body></html>
EOF
PAGE_URL="file://$PAGE"

# The settings as they were before this suite: what "not written" is judged against.
saved_choice() { defaults read "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null || echo unset; }
defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null
pass "settings-start-without-a-choice"

SYSTEM=Light; [[ "$(defaults read -g AppleInterfaceStyle 2>/dev/null)" == Dark ]] && SYSTEM=Dark
echo "  the Mac's appearance: $SYSTEM"
lower() { tr '[:upper:]' '[:lower:]' <<<"$1"; }
# mac <Light|Dark>: launch arguments that give this copy alone a Light or a Dark Mac, whatever the Mac is set to.
# NB: -AppleInterfaceStyle Light does not make a copy light on a Dark Mac; asking for Aqua does.
mac() { if [[ "$1" == Light ]]; then echo "-NSRequiresAquaSystemAppearance YES"; else echo "-AppleInterfaceStyle Dark -NSRequiresAquaSystemAppearance NO"; fi; }

# Starts the app in the background with the given arguments; sets P to its pid (new pids only, so another copy that is
# already running is never mistaken for ours). Returns 1 if it never started.
launch() {
    P=""
    local before
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    FRONT_BEFORE="$(front_pid)"
    open -n -g --stderr "$WORK/stderr.$(date +%s).$RANDOM.log" "$APP" --args ${WELCOME_ARGS:--LadybirdSkipWelcome YES} -LadybirdCompactMode NO -LadybirdSidebarOnRight NO \
        -ApplePersistenceIgnoreState YES ${SUITE_ARGS:-} "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -z "$P" ]] && return 1
    STARTED_PIDS+=" $P"
    return 0
}
# The pid of the frontmost app, from LaunchServices (no Accessibility needed).
front_pid() { lsappinfo info "$(lsappinfo front 2>/dev/null)" 2>/dev/null | sed -n 's/.*pid = \([0-9][0-9]*\).*/\1/p' | head -1; }
# Launches that ended with our copy in front of the user's own app. A copy that follows one of ours which was already
# in front (say the user clicked its window) is not counted: it took nothing from the user.
CAME_FORWARD=""
# Ends one app this suite started, and waits for it. Returns 1 if it had to be killed.
finish() {
    local pid="$1"
    if [[ "$(front_pid)" == "$pid" && " $STARTED_PIDS " != *" $FRONT_BEFORE "* ]]; then
        CAME_FORWARD+=" ${n:-launch}(pid $pid)"
    fi
    "$D" "$pid" quit >/dev/null 2>&1 || kill -TERM "$pid" 2>/dev/null
    for _ in $(seq 1 40); do kill -0 "$pid" 2>/dev/null || return 0; sleep 0.25; done
    kill -9 "$pid" 2>/dev/null
    sleep 1
    return 1
}
fresh() { PROFILE="$WORK/profile.$RANDOM$RANDOM"; mkdir -p "$PROFILE"; }
until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.2; done; }
is() { [[ "$("${@:2}")" == "$1" ]]; }
gt() { [[ -n "$1" && -n "$2" && "$1" -gt "$2" ]]; }
lt() { [[ -n "$1" && -n "$2" && "$1" -lt "$2" ]]; }

# Windows, from the window server. A window on another Space still counts.
wins() { "$WL" "$P" 2>/dev/null; }
titles() { wins | cut -f4 | paste -sd '|' -; }
# win_id <title>: the id of the window with exactly that title; win_like <prefix>: with a title starting so.
win_id() { wins | awk -F '\t' -v t="$1" '$4 == t { print $1; exit }'; }
win_like() { wins | awk -F '\t' -v t="$1" 'index($4, t) == 1 { print $1; exit }'; }
# The page's title, which is its window's: "scheme dark changes 0".
page_title() { wins | awk -F '\t' 'index($4, "scheme ") == 1 { print $4; exit }'; }
scheme() { page_title | awk '{ print $2 }'; }
changes() { page_title | awk '{ print $4 }'; }
# shot <window id> <name>: captures that window alone into $WORK/<name>.png.
# A capture that fails says why in $WORK/shot.err, which why_no_shot prints for a failure's detail.
shot() {
    : >"$WORK/shot.err"
    [[ -n "$1" ]] || { echo "no such window" >"$WORK/shot.err"; return 1; }
    screencapture -x -o -l"$1" "$WORK/$2.png" 2>"$WORK/shot.err" && [[ -s "$WORK/$2.png" ]] && return 0
    echo "window $1: on screen $(wins | awk -F '\t' -v i="$1" '$1 == i { print $3 }'), frontmost app pid $(front_pid)" >>"$WORK/shot.err"
    return 1
}
why_no_shot() { [[ -s "$WORK/shot.err" ]] && echo "; capture failed: $(tr '\n' ' ' <"$WORK/shot.err")"; }
# luma <name> ["x y w h" in hundredths of the image]: the median luminance there, 0 to 255.
luma() { IMAGEPROBE_REGION_PERCENT="${2:-}" "$IMG" "$WORK/$1.png" luma 2>/dev/null; }
# common <name> [region]: "r g b percent" of the commonest colour there.
common() { IMAGEPROBE_REGION_PERCENT="${2:-}" "$IMG" "$WORK/$1.png" common 2>/dev/null; }
# Regions of the browser window, sidebar on the left: the page's middle, and the sidebar clear of its rows and foot.
PAGE_REGION="50 20 40 60"
SIDE_REGION="2 45 10 35"
# near_one_of "<r g b ...>" <tolerance> <hex>...: is the colour within the tolerance, per channel, of one of them?
near_one_of() {
    local c=($1) tol="$2" h r g b; shift 2
    [[ ${#c[@]} -ge 3 ]] || return 1
    for h in "$@"; do
        r=$((16#${h:0:2})); g=$((16#${h:2:2})); b=$((16#${h:4:2}))
        (( c[0] - r <= tol && r - c[0] <= tol && c[1] - g <= tol && g - c[1] <= tol && c[2] - b <= tol && b - c[2] <= tol )) && return 0
    done
    return 1
}
# The palette's grounds (UI/SwiftUI/App/SpinneStyle.swift: paper, paper2, surface), Light and Dark, in the tone of the
# window's Space (since ba27e9009d, 2026-12-12: the palette keeps its lightness and takes the Space colour's hue).
# A fresh profile's first Space is Forest. Lilac, the palette's own, stays for the welcome and a private window.
LIGHT_GROUNDS=(DCF1E9 EBF7F3 FFFFFF)
DARK_GROUNDS=(001E15 02251B 013024)
LILAC_LIGHT_GROUNDS=(EEE8FA F5F2FC FFFFFF)
LILAC_DARK_GROUNDS=(171330 1D1839 272147)
SLATE_LIGHT_GROUNDS=(E8ECF0 F2F4F6 FFFFFF)
SLATE_DARK_GROUNDS=(131920 191E26 222832)
grounds() { if [[ "$1" == dark ]]; then echo "${DARK_GROUNDS[@]}"; else echo "${LIGHT_GROUNDS[@]}"; fi; }
# Captures are in the display's colours, a little off the palette's: this far per channel is still the same colour.
TOL=14
# tenth_lighter "<r g b ...>" "<r g b ...>": is the first colour the second mixed with a tenth of white, within 8?
tenth_lighter() {
    local a=($1) b=($2) i want
    [[ ${#a[@]} -ge 3 && ${#b[@]} -ge 3 ]] || return 1
    for i in 0 1 2; do
        want=$((b[i] + (255 - b[i]) / 10))
        (( a[i] - want <= 8 && want - a[i] <= 8 )) || return 1
    done
}
# ground_luma <name> [region]: the luminance of the commonest colour there. A site's page is judged by this, its ground,
# not by the median: a light page of search results can be half pictures.
ground_luma() { local c; c=($(common "$1" "${2:-}")); [[ ${#c[@]} -ge 3 ]] && echo $(((c[0] * 2126 + c[1] * 7152 + c[2] * 722) / 10000)); }
# is_mode <dark|light> <luminance>: a dark surface is under 75, a light one over 190.
is_mode() { if [[ "$1" == dark ]]; then lt "$2" 75; else gt "$2" 190; fi; }

if ! [[ -d "$APP" ]]; then
    fail "app-is-built" "no $APP"
    exit 1
fi
pass "app-is-built"

# Settings, Bookmarks, History and Downloads show in a tab of the browser window (LAD-76), which takes the page's title.
# -SpinneShow opens one at launch; the tab it opens is the one shown.
# check_page <label> <dark|light> <window title>: the page's place in the browser window is on the palette's grounds
# for that mode, with nothing of the other mode's left.
check_page() {
    local label="$1" mode="$2" title="$3" c l
    if ! shot "$(win_id "$title")" "$label"; then
        fail "$label-is-shown" "window titles: $(titles)"
        return
    fi
    c="$(common "$label" "$PAGE_REGION")"; l="$(luma "$label" "$PAGE_REGION")"
    expect "$label-is-on-$mode-paper" "commonest colour $c (r g b percent), wanted one of $(grounds "$mode") within $TOL" near_one_of "$c" "$TOL" $(grounds "$mode")
    expect "$label-is-$mode-overall" "median luminance $l (dark < 75, light > 190)" is_mode "$mode" "$l"
}

# ---------------------------------------------------------------------------------------------------------------------
section "1. The choice at launch, under each of the Mac's appearances"

if want 1; then
SIDE_light=""; SIDE_dark=""
for system in Light Dark; do
    for choice in auto light dark; do
        want="$choice"; [[ "$choice" == auto ]] && want="$(lower "$system")"
        n="$(lower "$system")-mac-$choice"
        fresh
        if ! launch $(mac "$system") -SpinneAppearance "$choice" --profile-path "$PROFILE" "$PAGE_URL"; then
            fail "$n-launches"
            continue
        fi
        expect "$n-page-is-told-$want" "window titles: $(titles)" until_ 30 is "$want" scheme
        sleep 2 # Time for a wrong first answer to be put right, which the page would count.
        expect "$n-page-is-told-once" "title: '$(page_title)'" is "scheme $want changes 0" page_title
        if shot "$(win_like 'scheme ')" "one-$n"; then
            pl="$(luma "one-$n" "$PAGE_REGION")"; sl="$(luma "one-$n" "$SIDE_REGION")"
            expect "$n-page-is-painted-$want" "page luminance $pl (dark < 75, light > 190)" is_mode "$want" "$pl"
            # The sidebar is the Space's colour: full in Light, deepened in Dark. One Space colour for all six launches.
            if [[ "$want" == dark ]]; then SIDE_dark+=" $sl"; else SIDE_light+=" $sl"; fi
        else
            fail "$n-window-can-be-captured" "windows: $(wins | tr '\t\n' ' ;')"
        fi
        expect "$n-argument-is-not-saved" "SpinneAppearance in $DEFAULTS_DOMAIN is now '$(saved_choice)'" is unset saved_choice
        finish "$P" || fail "$n-quits" "still running 10 s after it was told to quit"
        defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null
    done
done
# Every Dark sidebar is darker than every Light one, and the three of a kind are one colour.
max_of() { printf '%s\n' $1 | sort -n | tail -1; }
min_of() { printf '%s\n' $1 | sort -n | head -1; }
expect "the-sidebar-is-deeper-in-dark" "sidebar luminance in Dark:$SIDE_dark, in Light:$SIDE_light" \
    bash -c "[[ -n '$SIDE_dark' && -n '$SIDE_light' && $(max_of "$SIDE_dark") -lt $(($(min_of "$SIDE_light") - 12)) ]]"
expect "the-sidebar-is-the-same-however-dark-was-reached" "sidebar luminance in Dark:$SIDE_dark" \
    bash -c "[[ $(($(max_of "$SIDE_dark") - $(min_of "$SIDE_dark"))) -le 3 ]]"
expect "the-sidebar-is-the-same-however-light-was-reached" "sidebar luminance in Light:$SIDE_light" \
    bash -c "[[ $(($(max_of "$SIDE_light") - $(min_of "$SIDE_light"))) -le 3 ]]"

fi # section

# ---------------------------------------------------------------------------------------------------------------------
section "2. Spinne's own pages follow the choice at launch"

if want 2; then
# The widest screen's width in points, from the window server.
SCREEN_WIDTH="$(system_profiler SPDisplaysDataType -json 2>/dev/null | python3 -I -c '
import json, re, sys
w = 0
for g in json.load(sys.stdin).get("SPDisplaysDataType", []):
    for d in g.get("spdisplays_ndrvs", []):
        m = re.match(r"(\d+) x (\d+)", d.get("_spdisplays_resolution", ""))
        if m: w = max(w, int(m.group(1)))
print(w)' 2>/dev/null)"
# show_page <label> <dark|light> <-SpinneShow name> <window title> <launch arguments...>
show_page() {
    local label="$1" mode="$2" show="$3" title="$4"; shift 4
    n="$label"
    fresh
    if launch "$@" -SpinneShow "$show" --profile-path "$PROFILE"; then
        if until_ 30 bash -c "[[ -n \"\$('$WL' $P | awk -F '\t' -v t='$title' '\$4 == t')\" ]]"; then
            sleep 1.5
            check_page "$label" "$mode" "$title"
            if [[ " $* " == *" -SpinneWindowSize 1920x1080 "* && "${SCREEN_WIDTH:-0}" -lt 1920 ]]; then
                # The user's 1920-wide display is not connected: the window is as wide as this screen, which is not
                # the size this leg is for. The page is still judged at that size, above.
                echo "  NOT JUDGED $label-window-is-1920-wide: the screen is $SCREEN_WIDTH wide"
            elif [[ " $* " == *" -SpinneWindowSize 1920x1080 "* ]]; then
                expect "$label-window-is-1920-wide" "window frames: $(wins | cut -f2,4 | tr '\t\n' ' ;')" bash -c "'$WL' $P | awk -F '\t' -v t='$title' '\$4 == t { split(\$2, f, \" \"); exit !(f[3] >= 1900) }'"
            fi
        else
            fail "$label-is-shown" "window titles after 30 s: $(titles)"
        fi
        finish "$P" || fail "$label-quits" "still running 10 s after it was told to quit"
    else
        fail "$label-launches"
    fi
}
for choice in light dark; do
    # The Mac's appearance is set against the choice, so a page that follows the Mac and not Spinne is caught.
    against=Dark; [[ "$choice" == dark ]] && against=Light
    for page in "settings:appearance|Settings" "bookmarks|Bookmarks" "history|History" "downloads|Downloads"; do
        show_page "launch-$choice-${page%%[:|]*}" "$choice" "${page%%|*}" "${page##*|}" $(mac "$against") -SpinneAppearance "$choice"
    done
    # The browser window with no tab, as Zen's: the page's place is the window's colour, a tenth lighter than the
    # sidebar, with nothing on it.
    n="launch-$choice-empty"
    fresh
    if launch $(mac "$against") -SpinneAppearance "$choice" --profile-path "$PROFILE"; then
        until_ 30 bash -c "[[ -n \"\$('$WL' $P | awk -F '\t' '\$4 == \"Spinne\"')\" ]]"
        sleep 1.5
        if shot "$(win_id Spinne)" "launch-$choice-browser"; then
            c="$(common "launch-$choice-browser" "$PAGE_REGION")"; sc="$(common "launch-$choice-browser" "$SIDE_REGION")"
            expect "launch-$choice-empty-page-is-the-windows-colour-a-tenth-lighter" "page $c, sidebar $sc (r g b percent); wanted the sidebar's colour mixed with a tenth of white, within 8" \
                tenth_lighter "$c" "$sc"
            expect "launch-$choice-empty-page-has-nothing-on-it" "the commonest colour covers ${c##* }% of the page's middle, wanted 97% or more" bash -c "[[ ${c##* } -ge 97 ]]"
        else
            fail "launch-$choice-browser-window-can-be-captured" "window titles: $(titles)"
        fi
        finish "$P" || fail "launch-$choice-empty-quits" "still running 10 s after it was told to quit"
    else
        fail "launch-$choice-empty-launches"
    fi
done
# At the size of the screen, as a browser is mostly used (-SpinneWindowSize, from b4f6ee2dff), with the sidebar shown
# and in compact mode: the pages are on the same paper there.
for choice in light dark; do
    against=Dark; [[ "$choice" == dark ]] && against=Light
    for page in "settings:appearance|Settings" "history|History"; do
        show_page "screen-size-$choice-${page%%[:|]*}" "$choice" "${page%%|*}" "${page##*|}" $(mac "$against") -SpinneAppearance "$choice" -SpinneWindowSize 1920x1080
        show_page "screen-size-compact-$choice-${page%%[:|]*}" "$choice" "${page%%|*}" "${page##*|}" $(mac "$against") -SpinneAppearance "$choice" -SpinneWindowSize 1920x1080 -LadybirdCompactMode YES
    done
done
for system in Light Dark; do
    mode="$(lower "$system")"
    show_page "auto-on-a-$mode-mac-settings" "$mode" settings:appearance Settings $(mac "$system") -SpinneAppearance auto
done

fi # section

# ---------------------------------------------------------------------------------------------------------------------
section "3. The switch while running"

if want 3; then
# -SpinneSwitch "dark,light,auto" applies each choice in turn, 4 s apart, starting 6 s after the first window shows,
# through the same code as the theme picker's buttons and Settings' segments.
# The Mac is Light for this copy, so going back to the Mac's appearance is a change the page hears.
n="switch-page"
fresh
if launch $(mac Light) -SpinneSwitch dark,light,dark,auto --profile-path "$PROFILE" "$PAGE_URL"; then
    expect "switch-starts-light" "title: '$(page_title)'; windows: $(titles)" until_ 30 is "scheme light changes 0" page_title
    step=0
    for want in dark light dark light; do
        step=$((step + 1))
        choice="$want"; [[ $step -eq 4 ]] && choice=auto
        n="switch-$step-to-$choice"
        expect "$n-page-hears-it" "title: '$(page_title)', wanted 'scheme $want changes $step'" until_ 12 is "scheme $want changes $step" page_title
        t0=$(date +%s)
        sleep 1
        expect "$n-page-hears-it-once" "title: '$(page_title)'" is "scheme $want changes $step" page_title
        if shot "$(win_like 'scheme ')" "$n-browser"; then
            pl="$(luma "$n-browser" "$PAGE_REGION")"; sl="$(luma "$n-browser" "$SIDE_REGION")"
            expect "$n-page-is-painted-$want" "page luminance $pl (dark < 75, light > 190)" is_mode "$want" "$pl"
            # The sidebar is as it is at a launch in that mode (section 1).
            if [[ "$want" == dark ]]; then side_want="$(min_of "$SIDE_dark")"; else side_want="$(min_of "$SIDE_light")"; fi
            expect "$n-sidebar-is-as-at-a-$want-launch" "sidebar luminance $sl, at a $want launch $side_want" bash -c "[[ -n '$sl' && -n '$side_want' && $((sl - side_want)) -le 3 && $((side_want - sl)) -le 3 ]]"
        else
            fail "$n-browser-window-can-be-captured" "window titles: $(titles)"
        fi
        if [[ "$choice" == auto ]]; then
            expect "$n-choice-is-kept" "SpinneAppearance is '$(saved_choice)'" bash -c "c=\$(defaults read '$DEFAULTS_DOMAIN' SpinneAppearance 2>/dev/null || echo unset); [[ \$c == auto || \$c == unset ]]"
        else
            expect "$n-choice-is-kept" "SpinneAppearance is '$(saved_choice)'" is "$choice" saved_choice
        fi
        # The checks of one step must end before the next switch, or they would have judged a later state.
        [[ $(($(date +%s) - t0)) -le 3 ]] || echo "  note: step $step's checks took $(($(date +%s) - t0)) s"
    done
    sleep 2
    expect "switch-ends-quietly" "title: '$(page_title)'" is "scheme light changes 4" page_title
    finish "$P" || fail "switch-quits" "still running 10 s after it was told to quit"
else
    fail "switch-launches"
fi
defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null

# The same switches with Spinne's Settings shown: its page repaints at each one, with no reload and no new tab. Each
# switch flips the mode, so each wait ends only when the new one has come.
n="switch-settings"
fresh
if launch $(mac Light) -SpinneShow settings:appearance -SpinneSwitch dark,light,dark,auto --profile-path "$PROFILE"; then
    settings_luma() { shot "$(win_id Settings)" "switch-settings" && luma "switch-settings" "$PAGE_REGION"; }
    settings_is() { is_mode "$1" "$(settings_luma)"; }
    settings_on() { shot "$(win_id Settings)" "switch-settings" && near_one_of "$(common "switch-settings" "$PAGE_REGION")" "$TOL" $(grounds "$1"); }
    expect "settings-starts-light" "page luminance $(settings_luma); windows: $(titles)" until_ 30 settings_is light
    step=0
    for want in dark light dark light; do
        step=$((step + 1))
        choice="$want"; [[ $step -eq 4 ]] && choice=auto
        n="switch-$step-to-$choice-settings"
        expect "$n-repaints" "page luminance $(settings_luma), wanted $want (dark < 75, light > 190)" until_ 12 settings_is "$want"
        expect "$n-is-on-$want-paper" "commonest colour $(common "switch-settings" "$PAGE_REGION"), wanted one of $(grounds "$want") within $TOL" until_ 2 settings_on "$want"
    done
    finish "$P" || fail "switch-settings-quits" "still running 10 s after it was told to quit"
else
    fail "switch-settings-launches"
fi
defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null

# A choice made while running is there at the next launch, with no argument, on the same profile.
defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null
fresh
if launch $(mac Light) -SpinneSwitch dark --profile-path "$PROFILE" "$PAGE_URL"; then
    expect "kept-choice-is-made" "title: '$(page_title)'" until_ 40 is "scheme dark changes 1" page_title
    expect "kept-choice-is-saved" "SpinneAppearance is '$(saved_choice)'" until_ 3 is dark saved_choice
    finish "$P" || fail "kept-choice-quits" "still running 10 s after it was told to quit"
    if launch $(mac Light) --profile-path "$PROFILE" "$PAGE_URL"; then
        expect "kept-choice-is-there-at-the-next-launch" "title: '$(page_title)'; SpinneAppearance '$(saved_choice)'" until_ 30 is "scheme dark changes 0" page_title
        finish "$P" || fail "kept-choice-relaunch-quits" "still running 10 s after it was told to quit"
    else
        fail "kept-choice-relaunches"
    fi
else
    fail "kept-choice-launches"
fi
defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null

fi # section

# ---------------------------------------------------------------------------------------------------------------------
section "4. Real sites"

if want 4; then
if [[ "${REAL_SITES:-1}" == 0 ]]; then
    echo "  NOT RUN: REAL_SITES=0"
else
    # Sites that take their colours from prefers-color-scheme for a visitor who isn't signed in.
    for site in "github|https://github.com/LadybirdBrowser/ladybird|GitHub" "youtube|https://www.youtube.com/|YouTube" \
        "google|https://www.google.com/|Google" "google-results|https://www.google.com/search?q=spider+web|Google Search"; do
        IFS='|' read -r name url title <<<"$site"
        for choice in light dark; do
            fresh
            against=Dark; [[ "$choice" == dark ]] && against=Light
            if ! launch $(mac "$against") -SpinneAppearance "$choice" --profile-path "$PROFILE" "$url"; then
                fail "$name-$choice-launches"
                continue
            fi
            if until_ 45 bash -c "'$WL' $P | cut -f4 | grep -q '$title'"; then
                pass "$name-$choice-loads"
                sleep 4
                site_luma() { shot "$(wins | awk -F '\t' -v t="$title" 'index($4, t) { print $1; exit }')" "site-$name-$choice" && ground_luma "site-$name-$choice" "$PAGE_REGION"; }
                site_is() { is_mode "$1" "$(site_luma)"; }
                # Google answers too many searches from one network with a captcha page, which has no title (the
                # window then shows the address). That says nothing about Spinne: the check is not judged.
                if [[ "$name" == google* ]] && ! titles | grep -q "$title" && titles | grep -q 'https://www.google.com/'; then
                    echo "  NOT JUDGED $name-is-$choice-in-$choice: Google served its captcha page (too many searches from this network today)"
                    finish "$P" || fail "$name-$choice-quits" "still running 10 s after it was told to quit"
                    continue
                fi
                expect "$name-is-$choice-in-$choice" "the page's ground has luminance $(site_luma) (dark < 75, light > 190)$(why_no_shot)" until_ 15 site_is "$choice"
            elif [[ "$name" == google* ]] && titles | grep -q 'https://www.google.com/'; then
                # The captcha page has no title, so the window shows the address and the wanted title never comes.
                echo "  NOT JUDGED $name-$choice-loads and $name-is-$choice-in-$choice: Google served its captcha page (too many searches from this network today)"
            else
                fail "$name-$choice-loads" "window titles after 45 s: $(titles) (no network?)"
            fi
            finish "$P" || fail "$name-$choice-quits" "still running 10 s after it was told to quit"
        done
    done

    # A site that styles itself by the media query follows a switch while it is open, with no reload. The first three
    # switches change nothing, so the page has 18 s to load before Dark comes.
    fresh
    if launch $(mac Light) -SpinneAppearance light -SpinneSwitch light,light,light,dark --profile-path "$PROFILE" "https://github.com/LadybirdBrowser/ladybird"; then
        t0=$(date +%s)
        gh_luma() { shot "$(wins | awk -F '\t' 'index($4, "GitHub") { print $1; exit }')" "site-github-live" && ground_luma "site-github-live" "$PAGE_REGION"; }
        gh_is() { is_mode "$1" "$(gh_luma)"; }
        if until_ 14 bash -c "'$WL' $P | cut -f4 | grep -q GitHub"; then
            sleep 2
            l0="$(gh_luma)"
            expect "github-is-light-before-the-switch" "page luminance $l0, $(($(date +%s) - t0)) s after launch" is_mode light "$l0"
            while [[ $(($(date +%s) - t0)) -lt 21 ]]; do sleep 0.5; done
            expect "github-follows-the-switch-to-dark" "page luminance $(gh_luma) (dark < 75), $(($(date +%s) - t0)) s after launch" until_ 8 gh_is dark
        else
            fail "github-loads-for-the-switch" "window titles after 14 s: $(titles) (no network?)"
        fi
        finish "$P" || fail "github-switch-quits" "still running 10 s after it was told to quit"
    else
        fail "github-switch-launches"
    fi
    defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null
fi

fi # section

# ---------------------------------------------------------------------------------------------------------------------
section "5. The buttons themselves"

if want 5; then
if [[ $AX_OK -eq 0 ]]; then
    fail "accessibility-permission" "the terminal running this suite needs Accessibility permission (System Settings > Privacy & Security): the theme picker's buttons and Settings' segments were not pressed"
else
    ax() { "$D" "$P" "$@" 2>/dev/null; }
    has() { "$D" "$P" exists "$1" 2>/dev/null; }
    sel() { [[ -n "$("$D" "$P" selected "$1" 2>/dev/null)" ]]; }
    chosen() { for i in auto light dark; do sel "$1-$i" && echo "$i"; done | paste -sd ' ' -; }
    n="buttons-picker"
    fresh
    if launch $(mac Light) -SpinneShow theme --profile-path "$PROFILE" "$PAGE_URL"; then
        expect "buttons-start-light" "title: '$(page_title)'" until_ 30 is "scheme light changes 0" page_title
        expect "the-picker-has-its-three-buttons" "missing: $(for i in auto light dark; do has theme-appearance-$i || echo $i; done | paste -sd ' ' -)" \
            until_ 10 bash -c "for i in auto light dark; do '$D' $P exists theme-appearance-\$i || exit 1; done"
        expect "the-picker-starts-on-the-macs" "selected: $(chosen theme-appearance)" is auto chosen theme-appearance
        ax press theme-appearance-dark >/dev/null
        expect "the-pickers-dark-reaches-the-page" "title: '$(page_title)'" until_ 3 is "scheme dark changes 1" page_title
        expect "the-pickers-dark-is-selected" "selected: $(chosen theme-appearance)" until_ 2 is dark chosen theme-appearance
        expect "the-pickers-dark-is-saved" "SpinneAppearance is '$(saved_choice)'" until_ 2 is dark saved_choice
        ax press theme-appearance-light >/dev/null
        expect "the-pickers-light-reaches-the-page" "title: '$(page_title)'" until_ 3 is "scheme light changes 2" page_title
        ax press theme-appearance-dark >/dev/null; until_ 3 is "scheme dark changes 3" page_title
        ax press theme-appearance-auto >/dev/null
        expect "the-pickers-auto-reaches-the-page" "title: '$(page_title)'" until_ 3 is "scheme light changes 4" page_title
        ax press theme-appearance-auto >/dev/null; sleep 1
        expect "pressing-the-chosen-one-changes-nothing" "title: '$(page_title)'" is "scheme light changes 4" page_title
        finish "$P" || fail "buttons-picker-quits" "still running 10 s after Quit"
    else
        fail "buttons-picker-launches"
    fi
    defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null
    n="buttons-settings"
    # Each segment has its own identifier (settings-appearance-auto, -light, -dark) inside a group named
    # settings-appearance. Up to 925e49f839 the three shared the group's identifier and are told apart by their order.
    own_ids() { "$D" "$P" exists settings-appearance-auto 2>/dev/null; }
    seg_titles() {
        if own_ids; then for i in auto light dark; do "$D" "$P" read settings-appearance-$i 2>/dev/null; done | paste -sd '|' -
        else "$D" "$P" read-all settings-appearance 2>/dev/null | paste -sd '|' -; fi
    }
    seg_chosen() {
        local c
        if own_ids; then c="$(for i in auto light dark; do [[ -n "$("$D" "$P" selected settings-appearance-$i 2>/dev/null)" ]] && echo $i; done | paste -sd ' ' -)"
        else case "$("$D" "$P" selected settings-appearance 2>/dev/null)" in 1) c=auto ;; 2) c=light ;; 3) c=dark ;; *) c="" ;; esac; fi
        echo "${c:-none}"
    }
    seg_press() {
        local names=(auto light dark)
        if own_ids; then "$D" "$P" press "settings-appearance-${names[$1 - 1]}" >/dev/null 2>&1
        else "$D" "$P" nth settings-appearance "$1" press >/dev/null 2>&1; fi
    }
    fresh
    if launch $(mac Light) -SpinneShow settings:appearance --profile-path "$PROFILE"; then
        expect "settings-has-its-three-segments" "segments: '$(seg_titles)', wanted 'With my Mac|Light|Dark'" until_ 30 is "With my Mac|Light|Dark" seg_titles
        expect "settings-starts-on-the-macs" "selected: $(seg_chosen)" is auto seg_chosen
        seg_press 3
        expect "settings-dark-is-selected" "selected: $(seg_chosen)" until_ 2 is dark seg_chosen
        expect "settings-dark-is-saved" "SpinneAppearance is '$(saved_choice)'" until_ 2 is dark saved_choice
        sleep 1
        check_page "settings-dark-pressed" dark Settings
        seg_press 2
        expect "settings-light-is-selected" "selected: $(seg_chosen)" until_ 2 is light seg_chosen
        expect "settings-light-is-saved" "SpinneAppearance is '$(saved_choice)'" until_ 2 is light saved_choice
        sleep 1
        check_page "settings-light-pressed" light Settings
        seg_press 3; sleep 1
        seg_press 1
        expect "settings-with-my-mac-is-selected" "selected: $(seg_chosen)" until_ 2 is auto seg_chosen
        sleep 1
        check_page "settings-with-my-mac-pressed" light Settings
        finish "$P" || fail "buttons-settings-quits" "still running 10 s after Quit"
    else
        fail "buttons-settings-launches"
    fi
    defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null
fi

fi # section

# ---------------------------------------------------------------------------------------------------------------------
section "6. What servers are told"

if want 6; then
# A server that puts the hint it was sent in the page's title, and logs "<path> <hint> <has Sec-CH-UA>" for each request.
# The page loads itself again every 2 s (so a navigation follows every switch), and asks for a stylesheet and a fetch.
cat >"$WORK/hint_server.py" <<'PY'
import http.server
import sys


class Handler(http.server.BaseHTTPRequestHandler):
    loads = 0

    def do_GET(self):
        hint = self.headers.get("Sec-CH-Prefers-Color-Scheme", "none")
        hints = "yes" if self.headers.get("Sec-CH-UA") else "no"
        with open(sys.argv[2], "a") as log:
            log.write(f"{self.path.split('?')[0]}\t{hint}\t{hints}\n")
        if self.path.startswith("/page"):
            Handler.loads += 1
            n = Handler.loads
            body = (
                f"<!doctype html><title>hint {hint} load {n}</title><meta http-equiv=refresh content=2>"
                f"<link rel=stylesheet href=/sub.css?{n}><script>fetch('/sub-fetch?{n}')</script><p>hint {hint}</p>"
            ).encode()
            kind = "text/html"
        else:
            body = b"/* nothing */"
            kind = "text/css"
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(sys.argv[1], "w") as port:
    port.write(str(server.server_address[1]))
server.serve_forever()
PY
python3 -I "$WORK/hint_server.py" "$WORK/hint-port" "$WORK/hint.log" >"$WORK/hint-server.log" 2>&1 &
HINT_SERVER=$!
STARTED_PIDS+=" $HINT_SERVER"
for _ in $(seq 1 20); do [[ -s "$WORK/hint-port" ]] && break; sleep 0.25; done
HINT_URL="http://127.0.0.1:$(cat "$WORK/hint-port" 2>/dev/null)/page"
hint_title() { wins | awk -F '\t' 'index($4, "hint ") == 1 { print $4; exit }'; }
hint() { hint_title | awk '{ print $2 }'; }
# hints_of <page|other>: the hints the server was sent with the page's navigations, or with every other request.
hints_of() {
    if [[ "$1" == page ]]; then awk -F '\t' '$1 == "/page" { print $2 }' "$WORK/hint.log"; else awk -F '\t' '$1 != "/page" { print $2 }' "$WORK/hint.log"; fi
}
tally() { sort | uniq -c | awk '{ printf "%s%s x%s", (NR > 1 ? ", " : ""), $2, $1 }'; }
# all_are <want> <page|other>: at least two such requests were made, and every one carried that hint.
all_are() { local n bad; n="$(hints_of "$2" | wc -l | tr -d ' ')"; bad="$(hints_of "$2" | grep -c -v -x -- "$1")"; [[ $n -ge 2 && $bad -eq 0 ]]; }
if [[ ! -s "$WORK/hint-port" ]]; then
    fail "hint-server-starts" "$(head -3 "$WORK/hint-server.log")"
else
    for choice in light dark; do
        fresh
        against=Dark; [[ "$choice" == dark ]] && against=Light
        : >"$WORK/hint.log"
        if launch $(mac "$against") -SpinneAppearance "$choice" --profile-path "$PROFILE" "$HINT_URL"; then
            expect "a-$choice-navigation-says-$choice" "title: '$(hint_title)'; windows: $(titles)" until_ 30 is "$choice" hint
            sleep 5 # A few more loads.
            expect "every-$choice-navigation-says-$choice" "hints sent with the page's navigations: $(hints_of page | tally)" all_are "$choice" page
            expect "requests-from-a-$choice-page-do-not-say" "hints sent with the page's own requests: $(hints_of other | tally)" all_are none other
            finish "$P" || fail "hint-$choice-quits" "still running 10 s after it was told to quit"
        else
            fail "hint-$choice-launches"
        fi
    done
    # The next navigation after a switch says the new scheme, and after the switch back, the old one again.
    fresh
    : >"$WORK/hint.log"
    if launch $(mac Light) -SpinneSwitch dark,auto --profile-path "$PROFILE" "$HINT_URL"; then
        expect "navigations-start-light" "title: '$(hint_title)'" until_ 30 is light hint
        expect "a-navigation-after-the-switch-says-dark" "title: '$(hint_title)'" until_ 12 is dark hint
        expect "a-navigation-after-the-switch-back-says-light" "title: '$(hint_title)'" until_ 9 is light hint
        finish "$P" || fail "hint-switch-quits" "still running 10 s after it was told to quit"
    else
        fail "hint-switch-launches"
    fi
    defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null
fi
kill "$HINT_SERVER" 2>/dev/null

fi # section

# ---------------------------------------------------------------------------------------------------------------------
section "7. An interface theme left in the profile's settings"

# The user's report of 2026-12-10: "youtube and google are opening on light mode even though my mac is on dark mode".
# Their profile's Settings.json said appearance.interfaceTheme "light", written by an earlier build; the engine takes
# that for websites set to follow the browser, over Spinne's own choice. A fresh profile says "system", so nothing
# above meets it.
if want 7; then
stale_profile() { # <light|dark>: a new profile whose settings say that interface theme.
    fresh
    mkdir -p "$PROFILE/config"
    printf '{"appearance":{"interfaceTheme":"%s","websiteColorScheme":"system"}}\n' "$1" >"$PROFILE/config/Settings.json"
}
for stale in light dark; do
    want_="dark"; [[ "$stale" == dark ]] && want_="light"
    system="Dark"; [[ "$stale" == dark ]] && system="Light"
    for choice in "$want_" auto; do
        n="settings-say-$stale-spinne-$choice-on-a-$(lower "$system")-mac"
        stale_profile "$stale"
        if launch $(mac "$system") -SpinneAppearance "$choice" --profile-path "$PROFILE" "$PAGE_URL"; then
            until_ 30 bash -c "'$WL' $P | cut -f4 | grep -q '^scheme [dl]'"
            sleep 2 # Time for a wrong first answer to be put right, which the page would count.
            expect "$n-page-is-told-$want_" "title: '$(page_title)', wanted 'scheme $want_ changes 0'" is "scheme $want_ changes 0" page_title
            expect "$n-settings-say-system-again" "interfaceTheme in the profile's Settings.json: $(grep -o '"interfaceTheme" *: *"[^"]*"' "$PROFILE/config/Settings.json")" until_ 5 grep -q '"interfaceTheme" *: *"system"' "$PROFILE/config/Settings.json"
            finish "$P" || fail "$n-quits" "still running 10 s after it was told to quit"
        else
            fail "$n-launches"
        fi
    done
done
# And a switch while running still reaches the page on such a profile.
stale_profile light
if launch $(mac Light) -SpinneSwitch dark,auto --profile-path "$PROFILE" "$PAGE_URL"; then
    until_ 40 is "scheme dark changes 1" page_title
    expect "settings-say-light-a-switch-to-dark-reaches-the-page" "title: '$(page_title)', wanted 'scheme dark changes 1'" is "scheme dark changes 1" page_title
    until_ 12 is "scheme light changes 2" page_title
    expect "settings-say-light-a-switch-back-reaches-the-page" "title: '$(page_title)', wanted 'scheme light changes 2'" is "scheme light changes 2" page_title
    finish "$P" || fail "settings-say-light-switch-quits" "still running 10 s after it was told to quit"
else
    fail "settings-say-light-switch-launches"
fi
defaults delete "$DEFAULTS_DOMAIN" SpinneAppearance 2>/dev/null

fi # section

# ---------------------------------------------------------------------------------------------------------------------
section "8. Spinne's own pages take the tone of the window's Space"

if want 8; then
if [[ $AX_OK -eq 0 ]]; then
    fail "accessibility-permission-for-the-tone" "the terminal running this suite needs Accessibility permission: the theme picker was not opened"
else
    has() { "$D" "$P" exists "$1" 2>/dev/null; }
    # tone <name> [title]: the commonest colour ("r g b percent") of the page's place in the window with that title.
    tone() { shot "$(win_like "${2:-Settings}")" "$1" && common "$1" "$PAGE_REGION"; }
    # A colour's leaning, by its channels. Captured grounds: Forest E7F6F1 and 00211A, Slate F0F2F5 and 171C22, lilac
    # F3F3FF and 1D1839. Light grounds of two Spaces are within the tolerance of each other, so the leaning tells them apart.
    green() { local c=($1); [[ ${#c[@]} -ge 3 ]] && (( c[1] - c[0] >= 8 && c[1] > c[2] )); }
    lilac() { local c=($1); [[ ${#c[@]} -ge 3 ]] && (( c[2] - c[1] >= 8 && c[2] > c[0] )); }
    grey() { local c=($1) hi lo i; [[ ${#c[@]} -ge 3 ]] || return 1; hi=${c[0]}; lo=${c[0]}; for i in 1 2; do (( c[i] > hi )) && hi=${c[i]}; (( c[i] < lo )) && lo=${c[i]}; done; (( hi - lo <= 12 && c[1] - c[0] < 8 )); }
    settings_shows() { until_ 30 bash -c "[[ -n \"\$('$WL' $P | awk -F '\t' 'index(\$4, \"Settings\") == 1')\" ]]"; }
    for mode in dark light; do
        system=Dark; forest=("${DARK_GROUNDS[@]}"); slate=("${SLATE_DARK_GROUNDS[@]}")
        [[ $mode == light ]] && { system=Light; forest=("${LIGHT_GROUNDS[@]}"); slate=("${SLATE_LIGHT_GROUNDS[@]}"); }
        n="tone-$mode"
        fresh
        if launch $(mac $system) -SpinneAppearance "$mode" -SpinneShow settings --profile-path "$PROFILE" && settings_shows; then
            sleep 1.5
            c="$(tone "$n-forest")"
            expect "$n-a-forest-spaces-page-is-on-forests-ground" "commonest colour $c, wanted one of ${forest[*]} within $TOL" near_one_of "$c" "$TOL" "${forest[@]}"
            expect "$n-and-it-leans-green" "commonest colour $c (green over red by 8 or more, and over blue)" green "$c"
            # The picker, opened as the sidebar's menu does, and its eighth colour (a blue) picked in it. A window with
            # the picker over it can't be captured, so the page is read at the next launch: it left Forest's green.
            # (That the open page turns while the picker is up is not checked here.)
            forest_c="$c"
            "$D" "$P" nth sidebar-top-row 1 act "Edit Theme" >/dev/null 2>&1
            if until_ 5 has theme-picker; then
                "$D" "$P" nth theme-preset 8 press >/dev/null 2>&1
            else
                fail "$n-the-picker-opens" "no theme-picker after the sidebar's Edit Theme action"
            fi
            sleep 1.5
            finish "$P" || fail "$n-quits" "still running 10 s after Quit"
            if launch $(mac $system) -SpinneAppearance "$mode" -SpinneShow settings --profile-path "$PROFILE" && settings_shows; then
                sleep 1.5
                c="$(tone "$n-picked")"
                expect "$n-a-colour-picked-in-the-picker-reaches-the-page" "commonest colour $c with the picker's eighth colour; it was $forest_c in Forest" \
                    bash -c "$(declare -f green near_one_of); [[ -n '$c' ]] && ! green '$c' && ! near_one_of '$c' 6 \$(printf '%02X%02X%02X' $(cut -d' ' -f1-3 <<<"$forest_c"))"
                finish "$P" || fail "$n-quits-with-the-picked-colour" "still running 10 s after Quit"
            else
                fail "$n-launches-with-the-picked-colour" "window titles: $(titles)"
                [[ -n "$P" ]] && finish "$P"
            fi
            # The Space made Slate in the profile's own file (the picker's colours have no names): at the next launch the
            # page is on Slate's ground, near grey.
            sidebar_json="$(find "$PROFILE" -name Sidebar.json 2>/dev/null | head -1)"
            seeded="$(python3 -I -c '
import json, sys
j = json.load(open(sys.argv[1])); n = 0
for w in j["windows"].values():
    for x in w["spaces"]: x["theme"] = "slate"; n += 1
json.dump(j, open(sys.argv[1], "w")); print(n)' "$sidebar_json" 2>/dev/null)"
            if [[ "${seeded:-0}" -ge 1 ]] && launch $(mac $system) -SpinneAppearance "$mode" -SpinneShow settings --profile-path "$PROFILE" && settings_shows; then
                sleep 1.5
                c="$(tone "$n-slate")"
                expect "$n-a-slate-spaces-page-is-on-slates-ground" "commonest colour $c, wanted one of ${slate[*]} within $TOL" near_one_of "$c" "$TOL" "${slate[@]}"
                expect "$n-and-it-is-grey-not-green" "commonest colour $c (channels within 12 of each other)" grey "$c"
                finish "$P" || fail "$n-quits-again" "still running 10 s after Quit"
            else
                fail "$n-launches-again-as-slate" "spaces seeded in '$sidebar_json': '${seeded:-none}'; window titles: $(titles)"
                [[ -n "$P" ]] && finish "$P"
            fi
        else
            fail "$n-settings-is-shown" "window titles after 30 s: $(titles)"
            [[ -n "$P" ]] && finish "$P"
        fi
        # A private window's page and the welcome keep the palette's own lilac, whatever the Space under them.
        lilacs=("${LILAC_DARK_GROUNDS[@]}"); [[ $mode == light ]] && lilacs=("${LILAC_LIGHT_GROUNDS[@]}")
        n="tone-$mode-private"
        fresh
        if launch $(mac $system) -SpinneAppearance "$mode" -SpinneShow settings:appearance --new-window --private --profile-path "$PROFILE" && settings_shows; then
            sleep 1.5
            c="$(tone "$n")"
            expect "$n-window-is-private" "window titles: $(titles)" bash -c "[[ '$(titles)' == *Private* ]]"
            expect "$n-windows-page-stays-lilac" "commonest colour $c, wanted one of ${lilacs[*]} within $TOL, blue over green by 8 or more" \
                bash -c "$(declare -f lilac near_one_of); lilac '$c' && near_one_of '$c' $TOL ${lilacs[*]}"
        else
            fail "$n-settings-is-shown" "window titles after 30 s: $(titles)"
        fi
        [[ -n "$P" ]] && finish "$P"
        n="tone-$mode-welcome"
        fresh
        # Every other launch here skips the welcome; this one asks for it.
        if WELCOME_ARGS="-LadybirdShowWelcome YES -LadybirdWelcomeNeverAskDefault YES" launch $(mac $system) -SpinneAppearance "$mode" --profile-path "$PROFILE" && until_ 30 has welcome; then
            sleep 2
            big="$(wins | awk -F '\t' '{ split($2, f, " "); if (f[3] * f[4] > a) { a = f[3] * f[4]; id = $1 } } END { print id }')"
            c=""; shot "$big" "$n" && c="$(common "$n" "30 8 40 12")"
            echo "       (window titles: $(titles); the welcome's ground reads $c)"
            # The welcome is light in Dark too (Welcome.swift gives it the light scheme): the light lilac both times.
            expect "$n-stays-lilac" "commonest colour $c near the window's top, wanted one of ${LILAC_LIGHT_GROUNDS[*]} within $TOL, blue over green by 8 or more" \
                bash -c "$(declare -f lilac near_one_of); lilac '$c' && near_one_of '$c' $TOL ${LILAC_LIGHT_GROUNDS[*]}"
        else
            fail "$n-is-shown" "no welcome after 30 s; window titles: $(titles)"
        fi
        [[ -n "$P" ]] && finish "$P"
    done
fi
fi # section

# ---------------------------------------------------------------------------------------------------------------------
section "Summary"

expect "no-background-launch-came-to-the-front" "frontmost when their checks ended:$CAME_FORWARD (opened with open -g; a click on a test window by the user does this too)" test -z "$CAME_FORWARD"
sleep 5 # ReportCrash takes a few seconds to write a report.
new_crashes="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' ')"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_crashes" test -z "$new_crashes"
echo
echo "$PASSED passed, $FAILED failed"
if [[ $FAILED -gt 0 ]]; then
    echo "Failed:"
    for n in "${FAILED_NAMES[@]}"; do echo "  $n"; done
    exit 1
fi
