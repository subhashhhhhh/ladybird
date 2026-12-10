#!/usr/bin/env bash
#
# TESTER-OWNED regression suite for the user's report of 2026-12-10: "i changed the space name and theme. quit the
# browser and reopened it just to find the old space name and theme again". A window's Spaces were saved only with a
# window that had a tab, so a rename or a theme made in a window with no tab was gone at the next launch. The builder
# must not edit this file. If a check is wrong, message the tester.
#
# Background copies (open -g), driven through accessibility, each launch with no address so the window has no tab:
#   1. Rename the Space (Edit Space), quit, launch again: the new name is there.
#   2. Pick another colour in the theme picker, quit, launch again: the sidebar has that colour, and the name still.
#   3. The same two with a tab open at the quit and an address at the next launch: the name is kept and no second
#      Space appears (it did: a new Personal beside the renamed one).
#   4. Renamed with no tab, then launched with an address, as a link clicked in another app does.
#   5. Renamed with no tab, then File > New Window, then quit: the renamed Space is still there at the next launch.
#   6. The only window closed and its tab reopened: the renamed Space only, no new Personal beside it.
#   7. Two windows have the same Spaces: a new window starts with them, and a rename or a new Space in one shows in
#      the other, before and after a quit.
#   8. A Space deleted in one window is gone from the other and stays gone; its tab there closes and can be reopened.
#
# Usage: Tests/SwiftUIFrontend/lad_space_kept_without_tabs.sh [build-dir]

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad-space.XXXXXX")"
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

STARTED_PIDS=""
cleanup() {
    for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null; done
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    if [[ -n "${KEEP_WORK:-}" ]]; then echo "Kept $WORK"; else rm -rf "${WORK:?}"; fi
}
trap cleanup EXIT

echo "A Space's name and theme are kept without tabs: regression suite"
echo "  build: $BUILD_DIR"

# ---------------------------------------------------------------------------------------------------------------------
section "0. Setup"

D="$WORK/axdriver"; WL="$WORK/windowlist"; IMG="$WORK/imageprobe"
if ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/AXDriver.swift" -o "$D" >"$WORK/compile.log" 2>&1 ||
    ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/WindowList.swift" -o "$WL" >>"$WORK/compile.log" 2>&1 ||
    ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/ImageProbe.swift" -o "$IMG" >>"$WORK/compile.log" 2>&1; then
    fail "tools-compile" "$(grep -m3 error "$WORK/compile.log" | tr '\n' ' ')"
    exit 1
fi
"$D" $$ windows >/dev/null 2>&1
if [[ $? -eq 4 ]]; then
    fail "accessibility-permission" "the terminal running this suite needs Accessibility permission"
    exit 1
fi
pass "tools-compile"

mkdir -p "$WORK/pages"
printf '<!doctype html><title>Page A</title><p>a' >"$WORK/pages/a.html"
PAGE_URL="file://$WORK/pages/a.html"

# Starts a background copy on $PROFILE with the given arguments; sets P. The appearance is fixed so colours compare,
# and the size (one that leaves room on a 1440×900 screen too) so a new window has room to open beside the first (the build keeps its last window's frame otherwise).
launch() {
    P=""
    local before
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g "$APP" --args -LadybirdSkipWelcome YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO -SpinneAppearance dark -SpinneWindowSize 1000x600 --profile-path "$PROFILE" "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -z "$P" ]] && return 1
    STARTED_PIDS+=" $P"
    until_ 30 has space-button
}
# Quits as the Quit command does, and waits.
finish() {
    "$D" "$P" quit >/dev/null 2>&1 || kill -TERM "$P" 2>/dev/null
    for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || return 0; sleep 0.25; done
    kill -9 "$P" 2>/dev/null
    sleep 1
    return 1
}
until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.2; done; }
has() { "$D" "$P" exists "$1" 2>/dev/null; }
is() { [[ "$("${@:2}")" == "$1" ]]; }
spaces() { "$D" "$P" read-all space-button 2>/dev/null | paste -sd '|' -; }
rows() { "$D" "$P" count tab-row 2>/dev/null; }
# The sidebar's colour: "r g b percent" of the commonest colour of its lower part, from a capture of the window alone.
sidebar_colour() {
    local id
    id="$("$WL" "$P" 2>/dev/null | awk -F '\t' '$4 != "" { print $1; exit }')"
    [[ -n "$id" ]] && screencapture -x -o -l"$id" "$WORK/side.png" 2>/dev/null && IMAGEPROBE_REGION_PERCENT="2 45 10 35" "$IMG" "$WORK/side.png" common 2>/dev/null
}
# bluer <r g b ...>: blue is the strongest of the three. The first Space's own colour is green.
bluer() { [[ -n "${3:-}" && "$3" -gt "$2" && "$3" -gt "$1" ]]; }
greener() { [[ -n "${3:-}" && "$2" -gt "$3" && "$2" -gt "$1" ]]; }
rename_space() { # <new name>
    "$D" "$P" nth space-button 1 act "Edit Space" >/dev/null 2>&1
    until_ 5 has space-name-field || return 1
    "$D" "$P" type space-name-field "$1" >/dev/null 2>&1
    sleep 0.3
    "$D" "$P" press space-editor-done-button >/dev/null 2>&1
    until_ 5 bash -c "! '$D' $P exists space-name-field"
}

# both <label> <launch arguments...>: the rename and the colour, each followed by a quit and a launch with the same
# arguments.
both() {
    local label="$1" c; shift
    PROFILE="$WORK/profile-$label"; mkdir -p "$PROFILE"
    if ! launch "$@"; then fail "$label-launches"; return; fi
    expect "$label-starts-with-one-space" "spaces: $(spaces)" is "Personal" spaces
    c="$(sidebar_colour)"
    expect "$label-starts-green" "sidebar $c (r g b percent)" greener $c
    if rename_space "Work things"; then pass "$label-the-space-can-be-renamed"; else fail "$label-the-space-can-be-renamed" "the Edit Space form did not open or close"; fi
    expect "$label-the-new-name-shows" "spaces: $(spaces)" until_ 3 is "Work things" spaces
    sleep 1.5
    finish || fail "$label-quits" "still running 10 s after Quit"

    if ! launch "$@"; then fail "$label-launches-again"; return; fi
    expect "$label-the-name-is-kept" "spaces after the relaunch: $(spaces), wanted 'Work things'" until_ 5 is "Work things" spaces
    finish || fail "$label-quits-again" "still running 10 s after Quit"

    # The colour: the picker's eighth preset is a blue.
    if ! launch -SpinneShow theme "$@"; then fail "$label-launches-with-the-picker"; return; fi
    if until_ 10 has theme-picker; then
        "$D" "$P" nth theme-preset 8 press >/dev/null 2>&1
        expect "$label-a-preset-can-be-picked" "selected preset: '$("$D" "$P" selected theme-preset)'" until_ 3 is 8 "$D" "$P" selected theme-preset
    else
        fail "$label-the-picker-opens" "no theme-picker"
    fi
    sleep 1.5
    finish || fail "$label-quits-with-the-picker" "still running 10 s after Quit"

    if ! launch "$@"; then fail "$label-launches-a-third-time"; return; fi
    sleep 1.5
    c="$(sidebar_colour)"
    expect "$label-the-colour-is-kept" "sidebar after the relaunch $c (r g b percent), wanted a blue" bluer $c
    expect "$label-and-the-name-still" "spaces: $(spaces), wanted 'Work things'" is "Work things" spaces
    expect "$label-with-one-space-only" "space buttons: $("$D" "$P" count space-button)" is 1 "$D" "$P" count space-button
    finish || fail "$label-quits-a-third-time" "still running 10 s after Quit"
}

# ---------------------------------------------------------------------------------------------------------------------
section "1. With no tab open (the user's case)"

both no-tab

# ---------------------------------------------------------------------------------------------------------------------
section "2. With a tab open"

both with-a-tab "$PAGE_URL"

# ---------------------------------------------------------------------------------------------------------------------
section "3. Renamed with no tab, then opened with an address (a link clicked in another app)"

PROFILE="$WORK/profile-link"; mkdir -p "$PROFILE"
if launch; then
    rename_space "Work things" || fail "link-the-space-can-be-renamed" "the Edit Space form did not open or close"
    sleep 1.5
    finish || fail "link-quits" "still running 10 s after Quit"
    if launch "$PAGE_URL"; then
        expect "link-the-page-opens" "tab rows: $("$D" "$P" read-all tab-row | paste -sd '|' -)" until_ 15 bash -c "'$D' $P read-all tab-row | grep -qx 'Page A'"
        expect "link-the-name-is-kept-and-no-space-is-added" "spaces: $(spaces), wanted 'Work things'" is "Work things" spaces
        finish || fail "link-quits-again" "still running 10 s after Quit"
        if launch; then
            expect "link-and-at-the-launch-after" "spaces: $(spaces), wanted 'Work things'" is "Work things" spaces
            finish || fail "link-quits-a-third-time" "still running 10 s after Quit"
        else
            fail "link-launches-a-third-time"
        fi
    else
        fail "link-launches-with-the-address"
    fi
else
    fail "link-launches"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "4. Renamed with no tab, then a New Window, then quit"

# The new window is the one that comes back. The user's Space must not be gone with the window that had no tab.
PROFILE="$WORK/profile-new-window"; mkdir -p "$PROFILE"
if launch; then
    rename_space "Work things" || fail "new-window-the-space-can-be-renamed" "the Edit Space form did not open or close"
    "$D" "$P" menu File "New Window" >/dev/null 2>&1
    expect "new-window-opens" "titled windows: $("$WL" "$P" | awk -F '\t' '$4 != ""' | wc -l | tr -d ' ')" until_ 5 bash -c "[[ \$('$WL' $P | awk -F '\t' '\$4 != \"\"' | wc -l) -ge 2 ]]"
    sleep 1.5
    finish || fail "new-window-quits" "still running 10 s after Quit"
    if launch; then
        expect "new-window-the-renamed-space-is-still-there" "spaces after the relaunch: $(spaces), wanted 'Work things' among them; Sidebar.json names: $(grep -o '"name" *: *"[^"]*"' "$(find "$PROFILE" -name Sidebar.json | head -1)" | sort -u | paste -sd ' ' -)" bash -c "'$D' $P read-all space-button | grep -qx 'Work things'"
        finish || fail "new-window-quits-again" "still running 10 s after Quit"
    else
        fail "new-window-launches-again"
    fi
else
    fail "new-window-launches"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "5. The only window closed, then Reopen Closed Tab"

# The window that comes back is made for the tab: it has the Spaces the closed one had, and no new Personal beside.
PROFILE="$WORK/profile-reopen"; mkdir -p "$PROFILE"
if launch "$PAGE_URL"; then
    until_ 15 bash -c "'$D' $P read-all tab-row | grep -qx 'Page A'"
    rename_space "Work things" || fail "reopen-the-space-can-be-renamed" "the Edit Space form did not open or close"
    sleep 1
    "$D" "$P" close-window >/dev/null 2>&1
    expect "reopen-the-window-closes" "titled windows: $("$WL" "$P" | awk -F '\t' '$4 != ""' | wc -l | tr -d ' ')" until_ 5 bash -c "[[ \$('$WL' $P | awk -F '\t' '\$4 != \"\"' | wc -l) -eq 0 ]]"
    "$D" "$P" menu File "Reopen Closed Tab" >/dev/null 2>&1
    expect "reopen-brings-the-tab-back" "tab rows: $("$D" "$P" read-all tab-row 2>/dev/null | paste -sd '|' -)" until_ 10 bash -c "'$D' $P read-all tab-row | grep -qx 'Page A'"
    expect "reopen-with-the-renamed-space-only" "spaces: $(spaces), wanted 'Work things'" is "Work things" spaces
    finish || fail "reopen-quits" "still running 10 s after Quit"
else
    fail "reopen-launches"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "6. Two windows have the same Spaces"

# Accessibility lists only an app's main window while its windows are on a desktop that isn't showing (the user may be
# in a full-screen app), so this reads the window in front, and the one behind once the one in front is closed. The
# window list and Sidebar.json say the rest.
front() { "$D" "$P" window-titles 2>/dev/null | head -1; }
front_spaces() { AXDRIVER_WINDOW="$(front)" "$D" "$P" read-all space-button 2>/dev/null | paste -sd '|' -; }
front_rows() { AXDRIVER_WINDOW="$(front)" "$D" "$P" read-all tab-row 2>/dev/null | paste -sd '|' -; }
win_frame() { "$WL" "$P" | awk -F '\t' -v t="$1" '$4 == t { print $2; exit }'; }
titled() { "$WL" "$P" | awk -F '\t' '$4 != "" { print $4 }' | sort | paste -sd '|' -; }
# file_spaces: the names of the Spaces of each window in Sidebar.json, as "id: a|b; id: a|b".
file_spaces() { python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
print("; ".join("%s: %s" % (k, "|".join(s.get("name", "?") for s in v.get("spaces", []))) for k, v in sorted(d.get("windows", {}).items())))' "$(find "$PROFILE" -name Sidebar.json | head -1)" 2>/dev/null; }
printf '<!doctype html><title>Page B</title><p>b' >"$WORK/pages/b.html"
PROFILE="$WORK/profile-two"; mkdir -p "$PROFILE"
if launch "$PAGE_URL"; then
    until_ 15 is "Page A" front
    rename_space "Work things" || fail "two-the-space-can-be-renamed" "the Edit Space form did not open or close"
    "$D" "$P" menu File "New Window" >/dev/null 2>&1
    until_ 5 bash -c "[[ \"\$('$D' $P window-titles | head -1)\" != 'Page A' ]]"
    AXDRIVER_WINDOW="$(front)" "$D" "$P" submit address-field "file://$WORK/pages/b.html" >/dev/null 2>&1
    if until_ 15 is "Page B" front; then
        pass "two-the-new-window-loads-a-page"
        expect "two-the-new-window-has-the-first-ones-spaces" "the new window's spaces: $(front_spaces), wanted 'Work things'" is "Work things" front_spaces
        fa="$(win_frame "Page A")"; fb="$(win_frame "Page B")"
        expect "two-the-first-window-is-still-there" "titled windows: $(titled)" test -n "$fa"
        read -r ax ay aw ah <<<"$fa"; read -r bx by bw bh <<<"$fb"
        expect "two-the-new-window-is-the-first-ones-size" "frames (x y w h): first '$fa', new '$fb'" test "$aw $ah" = "$bw $bh"
        expect "two-the-new-window-is-offset-from-the-first" "frames (x y w h): first '$fa', new '$fb'" test -n "$fb" -a "$ax $ay" != "$bx $by"

        # A change in the new window reaches the first one, with no launch between.
        rename_space "Renamed in two"
        "$D" "$P" press new-space-button >/dev/null 2>&1; until_ 5 has create-space-name-field
        "$D" "$P" type create-space-name-field "Second" >/dev/null 2>&1; sleep 0.3
        "$D" "$P" press create-space-create-button >/dev/null 2>&1; sleep 1
        "$D" "$P" nth space-button 1 press >/dev/null 2>&1
        until_ 5 is "Page B" front
        expect "two-the-new-window-has-both-spaces" "spaces: $(front_spaces)" is "Renamed in two|Second" front_spaces
        sleep 1.5
        fs_ok() { [[ "$(file_spaces)" == *": Renamed in two|Second; "*": Renamed in two|Second" ]]; }
        expect "two-the-file-has-both-spaces-for-both-windows" "Sidebar.json windows: $(file_spaces)" until_ 3 fs_ok
        finish || fail "two-quits" "still running 10 s after Quit"

        if launch; then
            until_ 15 is "Page A|Page B" titled
            sleep 1
            expect "two-both-windows-come-back" "titled windows: $(titled)" is "Page A|Page B" titled
            first="$(front)"
            expect "two-the-one-in-front-has-both-spaces" "'$first' has spaces: $(front_spaces)" is "Renamed in two|Second" front_spaces
            expect "two-and-its-own-tab-only" "'$first' has rows: $(front_rows)" is "$first" front_rows
            # Close it: the other is then the main window and can be read.
            AXDRIVER_WINDOW="$first" "$D" "$P" close-window >/dev/null 2>&1
            until_ 5 bash -c "[[ \"\$('$D' $P window-titles | head -1)\" != '$first' ]]"
            other="$(front)"
            expect "two-the-other-window-is-the-other-page" "in front after closing '$first': '$other'" bash -c "[[ '$first|$other' == 'Page A|Page B' || '$first|$other' == 'Page B|Page A' ]]"
            expect "two-the-other-has-both-spaces" "'$other' has spaces: $(front_spaces)" is "Renamed in two|Second" front_spaces
            expect "two-and-its-own-tab-only-too" "'$other' has rows: $(front_rows)" is "$other" front_rows
            finish || fail "two-quits-again" "still running 10 s after Quit"
        else
            fail "two-launches-again"
        fi
    else
        fail "two-the-new-window-loads-a-page" "window in front: '$(front)'; titled windows: $(titled)"
        finish
    fi
else
    fail "two-launches"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "7. A Space deleted in one window is gone from the other"

# two_with_second <label>: window 1 has Page A in the first Space and Page B in "Second"; then a New Window, which is
# in front, with Page C in "Second". Returns 1 if that could not be set up.
printf '<!doctype html><title>Page C</title><p>c' >"$WORK/pages/c.html"
two_with_second() {
    PROFILE="$WORK/profile-$1"; mkdir -p "$PROFILE"
    launch "$PAGE_URL" || return 1
    until_ 15 is "Page A" front || return 1
    "$D" "$P" press new-space-button >/dev/null 2>&1; until_ 5 has create-space-name-field || return 1
    "$D" "$P" type create-space-name-field "Second" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press create-space-create-button >/dev/null 2>&1; sleep 1
    "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 3 has command-bar-field || return 1
    "$D" "$P" submit command-bar-field "file://$WORK/pages/b.html" >/dev/null 2>&1
    until_ 15 is "Page B" front || return 1
    sleep 1
    "$D" "$P" menu File "New Window" >/dev/null 2>&1
    until_ 5 bash -c "[[ \"\$('$D' $P window-titles | head -1)\" != 'Page B' ]]" || return 1
    sleep 1
    # A new window has no tab: give it one, which goes to the Space it shows ("Second", as the first window did).
    AXDRIVER_WINDOW="$(front)" "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 3 has command-bar-field || return 1
    "$D" "$P" submit command-bar-field "file://$WORK/pages/c.html" >/dev/null 2>&1
    until_ 15 is "Page C" front || return 1
    sleep 1
    [[ "$(front_spaces)" == "Personal|Second" ]]
}
# Each window has a tab in "Second", so the question is about two tabs, and the new window is left with no tab.
delete_second() { # in the window in front; answers the question if there is one. Prints what was asked.
    AXDRIVER_WINDOW="$(front)" "$D" "$P" nth space-button 2 act "Delete Space" >/dev/null 2>&1
    if until_ 4 has delete-space-confirm-button; then
        echo "asked: $("$D" "$P" dump 2>/dev/null | awk -F '\t' '$2 == "AXStaticText" && $3 ~ /close/ { print $3; exit }')"
        "$D" "$P" press delete-space-confirm-button >/dev/null 2>&1
    else
        echo "not asked"
    fi
}
no_second_in_file() { ! grep -q '"name" *: *"Second"' "$(find "$PROFILE" -name Sidebar.json | head -1)"; }

if two_with_second delete-a; then
    pass "delete-two-windows-with-a-second-space"
    asked="$(delete_second)"
    expect "delete-asks-and-counts-the-tabs-of-both-windows" "the delete was $asked; wanted a question about 2 tabs" bash -c "[[ '$asked' == 'asked: '*'2 tabs close'* ]]"
    expect "delete-takes-it-from-the-window-in-front" "spaces: $(front_spaces)" until_ 5 is "Personal" front_spaces
    # A later save from either window must not bring it back.
    AXDRIVER_WINDOW="$(front)" rename_space "Kept"
    sleep 2
    expect "delete-and-from-the-file-after-a-later-save" "Sidebar.json windows: $(file_spaces)" no_second_in_file
    expect "delete-still-gone-in-front" "spaces: $(front_spaces)" is "Kept" front_spaces
    expect "delete-closed-its-tab-in-the-other-window" "titled windows: $(titled)" bash -c "! '$WL' $P | cut -f4 | grep -qx 'Page B'"
    expect "delete-closed-its-tab-in-this-window" "titled windows: $(titled)" bash -c "! '$WL' $P | cut -f4 | grep -qx 'Page C'"
    finish || fail "delete-quits" "still running 10 s after Quit"
    if launch; then
        sleep 2
        # The new window had no tab left, so only the first comes back.
        expect "delete-the-window-with-a-tab-comes-back" "titled windows: $(titled)" is "Page A" titled
        expect "delete-gone-after-a-launch" "the window in front ('$(front)') has spaces: $(front_spaces); file: $(file_spaces)" is "Kept" front_spaces
        expect "delete-left-the-first-windows-other-tab" "rows: $(front_rows)" is "Page A" front_rows
        finish || fail "delete-quits-again" "still running 10 s after Quit"
    else
        fail "delete-launches-again"
    fi
else
    fail "delete-two-windows-with-a-second-space" "window in front '$(front)', its spaces: $(front_spaces), titled windows: $(titled)"
    finish
fi

if two_with_second delete-b; then
    delete_second >/dev/null
    until_ 5 is "Personal" front_spaces
    "$D" "$P" menu File "Reopen Closed Tab" >/dev/null 2>&1
    expect "delete-reopen-closed-tab-brings-the-tab-back" "titled windows: $(titled); the window in front has rows: $(front_rows), spaces: $(front_spaces)" until_ 10 bash -c "'$WL' $P | cut -f4 | grep -qx 'Page B'"
    finish || fail "delete-quits-a-third-time" "still running 10 s after Quit"
else
    fail "delete-two-windows-again" "window in front '$(front)', its spaces: $(front_spaces)"
    finish
fi

# ---------------------------------------------------------------------------------------------------------------------
section "Summary"

sleep 3
new_crashes="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' ')"
expect "nothing-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_crashes" test -z "$new_crashes"
echo
echo "$PASSED passed, $FAILED failed"
if [[ $FAILED -gt 0 ]]; then
    echo "Failed:"
    for n in "${FAILED_NAMES[@]}"; do echo "  $n"; done
    exit 1
fi
