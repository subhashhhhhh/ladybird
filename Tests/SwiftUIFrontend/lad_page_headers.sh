#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for the head of Spinne's own pages (Bookmarks, History, Downloads): its buttons in a
# wide and in a narrow window. The builder must not edit this file. If a check is wrong, message the tester.
#
# Why: with a third button on the Bookmarks page (New Bookmark, 2026-12-12) a 760-wide window broke the title in the
# middle of the word and the buttons' names over two lines. The rule since 1ba43f2933: the title is one whole line; a
# button's name is one line; when the names don't fit beside the title, all of that head's buttons show their icon
# alone (32 by 32), never some of them.
#
# It never builds. Background only: frames, counts and labels through accessibility; no capture, no input taken.
#
# Usage: Tests/SwiftUIFrontend/lad_page_headers.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad-headers-tests.XXXXXX")"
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

echo "Page heads acceptance suite"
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
    local io=(); [[ -n "${SUITE_STDERR:-}" ]] && io=(--stderr "$SUITE_STDERR.$(date +%s).$RANDOM")
    open -n -g "${io[@]}" "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdSidebarOnRight NO ${SUITE_ARGS:-} "$@"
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
until_() { local i n=$(($1 * 5)); shift; for ((i = 0; i < n; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
NOT_JUDGED=0
not_judged() { NOT_JUDGED=$((NOT_JUDGED + 1)); printf '  \033[33mNOT JUDGED\033[0m %s\n       %s\n' "$1" "$2"; }
fr() { "$D" "$P" frame "$1" 2>/dev/null; }
count() { "$D" "$P" count "$1" 2>/dev/null; }
BOOKMARK_BUTTONS=(bookmarks-new-folder bookmarks-import)
# kind_of "<x y w h>": named (wider than high, 32 high), icon (32 by 32), or odd.
kind_of() { local w h; read -r _ _ w h <<<"$1"; if [[ "${h:-0}" -eq 32 && "${w:-0}" -eq 32 ]]; then echo icon; elif [[ "${h:-0}" -eq 32 && "${w:-0}" -ge 60 ]]; then echo named; else echo odd; fi; }
# head_state: the two Bookmarks buttons' kinds, e.g. "named named".
head_state() { local id out=""; for id in "${BOOKMARK_BUTTONS[@]}"; do out+="$(kind_of "$(fr "$id")") "; done; echo "${out% }"; }
frames() { local id; for id in "$@"; do printf '%s [%s] ' "$id" "$(fr "$id")"; done; }
# in_a_row <page id> <button ids...>: one row, 8 apart (give or take 1), no overlap, inside the page.
in_a_row() {
    local page="$1"; shift
    local px py pw ph x y w h last_right="" y0="" id
    read -r px py pw ph <<<"$(fr "$page")"; [[ -n "${pw:-}" ]] || return 1
    for id in "$@"; do
        read -r x y w h <<<"$(fr "$id")"; [[ -n "${h:-}" ]] || return 1
        [[ -z "$y0" ]] && y0="$y"
        [[ "$y" -eq "$y0" ]] || return 1
        (( x >= px && x + w <= px + pw )) || return 1
        if [[ -n "$last_right" ]]; then (( x - last_right >= 7 && x - last_right <= 9 )) || return 1; fi
        last_right=$((x + w))
    done
}
# title_ok <page id> <first button id>: the page's title is one line (under 44 high) and ends before the buttons.
title_check() {
    local n="$1" first="$2" tx ty tw th bx
    if [[ "$(count page-title)" != 1 ]]; then not_judged "$n-the-title-is-one-whole-line" "no single page-title element to read (count '$(count page-title)')"; return; fi
    read -r tx ty tw th <<<"$(fr page-title)"; read -r bx _ _ _ <<<"$(fr "$first")"
    expect "$n-the-title-is-one-whole-line" "page-title [$tx $ty $tw $th], the first button starts at ${bx:-?}" bash -c "(( ${th:-99} <= 44 && ${tx:-0} + ${tw:-9999} <= ${bx:-0} ))"
}
show() {
    PROFILE="$WORK/profile.$RANDOM$RANDOM"; mkdir -p "$PROFILE"
    launch -ApplePersistenceIgnoreState YES -SpinneWindowSize "$1" -LadybirdCompactMode "$2" -SpinneShow "$3" --profile-path "$PROFILE"
}

# ---------------------------------------------------------------------------------------------------------------------
section "1. The Bookmarks page's buttons, wide and narrow"

# <name> <window> <compact> <wanted kinds>
while read -r n size compact want <&3; do
    if ! show "$size" "$compact" bookmarks || ! until_ 20 has bookmarks-new-folder; then
        fail "$n-the-page-shows" "no bookmarks-new-folder; window '$("$D" "$P" window-title 2>/dev/null)'"; [[ -n "$P" ]] && finish "$P"; continue
    fi
    sleep 1
    state="$(head_state)"
    expect "$n-the-buttons-are-all-$want" "kinds '$state'; $(frames "${BOOKMARK_BUTTONS[@]}"); page [$(fr native-page-bookmarks)]" test "$state" == "$want $want"
    expect "$n-they-are-one-row-inside-the-page" "$(frames "${BOOKMARK_BUTTONS[@]}"); page [$(fr native-page-bookmarks)]" in_a_row native-page-bookmarks "${BOOKMARK_BUTTONS[@]}"
    expect "$n-each-is-there-once" "counts: $(for id in "${BOOKMARK_BUTTONS[@]}"; do printf '%s %s; ' "$id" "$(count "$id")"; done)" \
        bash -c "for id in ${BOOKMARK_BUTTONS[*]}; do [[ \$('$D' $P count \$id) == 1 ]] || exit 1; done"
    labels="$(for id in "${BOOKMARK_BUTTONS[@]}"; do "$D" "$P" labels "$id" 2>/dev/null | head -1; done | paste -sd '|' -)"
    expect "$n-each-keeps-its-name" "labels '$labels'" test "$labels" == "New Folder|Import…"
    if [[ $want == named ]]; then
        widths="$(for id in "${BOOKMARK_BUTTONS[@]}"; do fr "$id" | cut -d' ' -f3; done | paste -sd ' ' -)"
        expect "$n-the-names-have-their-full-width" "widths '$widths', with room they are 122 101" \
            bash -c "set -- $widths; (( \$1 >= 120 && \$1 <= 124 && \$2 >= 99 && \$2 <= 103 ))"
    fi
    title_check "$n" bookmarks-new-folder
    if [[ $n == narrow ]]; then
        # The New Bookmark button came and went (the user didn't want it, 2026-12-16); adding by address stays in the
        # right-click menu and as the page's accessibility action.
        expect "there-is-no-new-bookmark-button" "count $(count bookmarks-new-bookmark)" test "$(count bookmarks-new-bookmark)" == 0
        "$D" "$P" nth bookmarks-subtitle 1 act "Add Bookmark" >/dev/null 2>&1
        expect "narrow-the-pages-add-bookmark-action-opens-the-card" "no bookmark-editor; actions: $("$D" "$P" nth bookmarks-subtitle 1 actions 2>/dev/null | paste -sd '|' -)" until_ 3 has bookmark-editor
        expect "narrow-and-it-asks-for-an-address" "no bookmark-url-field" has bookmark-url-field
        "$D" "$P" press bookmark-cancel-button >/dev/null 2>&1; until_ 3 bash -c "! '$D' $P exists bookmark-editor"
        # New Folder asks nothing: it makes a folder named "New Folder" and shows it.
        folders_before="$("$D" "$P" labels bookmarks-folder 2>/dev/null | grep -c '^New Folder')"
        "$D" "$P" press bookmarks-new-folder >/dev/null 2>&1
        expect "narrow-the-folder-button-makes-a-folder" "folders: $("$D" "$P" labels bookmarks-folder 2>/dev/null | paste -sd '|' -); 'New Folder' was there $folders_before times" \
            until_ 3 bash -c "[[ \$('$D' $P labels bookmarks-folder | grep -c '^New Folder') -eq $((folders_before + 1)) ]]"
        # The title is the folder's name now, which is longer: the buttons may give up their names for it, both together.
        expect "narrow-and-the-buttons-are-of-one-kind-in-it" "kinds '$(head_state)'; title [$(fr page-title)]" bash -c "[[ '$(head_state)' == 'named named' || '$(head_state)' == 'icon icon' ]]"
        title_check "narrow-in-the-new-folder" bookmarks-new-folder
    fi
    finish "$P"
done 3<<'LEGS'
wide 1920x1080 NO named
middle 1000x700 NO named
narrow 760x600 NO named
compact-wide 1920x1080 YES named
compact-narrow 760x600 YES named
LEGS

# ---------------------------------------------------------------------------------------------------------------------
section "2. Between wide and narrow: all named or all icons, never some"

if show 1000x700 NO bookmarks && until_ 20 has bookmarks-new-folder; then
    sleep 1
    read -r wx wy _ wh <<<"$("$D" "$P" window-frame 2>/dev/null)"
    mixed=""; trail=""; last=""; switches=0; least=1000
    for width in $(seq 1000 -20 480) $(seq 480 20 1000); do
        "$D" "$P" resize "$width" "$wh" >/dev/null 2>&1; sleep 0.5
        read -r _ _ got _ <<<"$("$D" "$P" window-frame 2>/dev/null)"
        [[ "${got:-9999}" -lt "$least" ]] && least="$got"
        state="$(head_state)"
        case "$state" in
            "named named") now=named ;;
            "icon icon") now=icon ;;
            *) now=mixed; mixed+="[window ${got:-?} wide: $state; $(frames "${BOOKMARK_BUTTONS[@]}")] " ;;
        esac
        [[ -n "$last" && "$now" != "$last" ]] && { switches=$((switches + 1)); trail+="$last->$now at ${got:-?}; "; }
        last="$now"
    done
    echo "       (changes while the window went from 1000 to ${least} wide and back: ${trail:-none})"
    expect "never-some-named-and-some-icons" "$mixed" test -z "$mixed"
    if [[ $switches -eq 0 && -z "$mixed" ]]; then
        not_judged "it-changes-once-on-the-way-down-and-once-on-the-way-back" "the window goes no narrower than $least, where both names still fit"
    else
        expect "it-changes-once-on-the-way-down-and-once-on-the-way-back" "$switches changes: $trail" test "$switches" -eq 2
    fi
    expect "back-at-1000-the-names-are-back" "kinds '$(head_state)'; $(frames "${BOOKMARK_BUTTONS[@]}")" test "$(head_state)" == "named named"
    expect "and-each-is-still-there-once" "counts: $(for id in "${BOOKMARK_BUTTONS[@]}"; do printf '%s %s; ' "$id" "$(count "$id")"; done)" \
        bash -c "for id in ${BOOKMARK_BUTTONS[*]}; do [[ \$('$D' $P count \$id) == 1 ]] || exit 1; done"
    finish "$P"
else
    fail "the-page-shows-for-the-resize" "no bookmarks-new-folder"; [[ -n "$P" ]] && finish "$P"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "3. History and Downloads"

while read -r n size page id <&3; do
    if ! show "$size" NO "$page" || ! until_ 20 has "native-page-$page"; then
        fail "$n-the-page-shows" "no native-page-$page"; [[ -n "$P" ]] && finish "$P"; continue
    fi
    sleep 1
    if [[ "$(count "$id")" == 0 ]]; then
        not_judged "$n-its-button-is-one-line-inside-the-page" "the page shows no $id (an empty list has none)"
    else
        k="$(kind_of "$(fr "$id")")"
        expect "$n-its-button-is-one-line-inside-the-page" "$id is '$k' [$(fr "$id")], count $(count "$id"); page [$(fr "native-page-$page")]" \
            bash -c "[[ '$k' != odd && '$(count "$id")' == 1 ]]"
        expect "$n-and-inside-the-page" "$id [$(fr "$id")]; page [$(fr "native-page-$page")]" in_a_row "native-page-$page" "$id"
        echo "       ($n: $id is $k, [$(fr "$id")], label '$("$D" "$P" labels "$id" 2>/dev/null | head -1)')"
        title_check "$n" "$id"
    fi
    finish "$P"
done 3<<'LEGS'
history-wide 1920x1080 history history-clear
history-narrow 760x600 history history-clear
downloads-wide 1920x1080 downloads downloads-page-clear
downloads-narrow 760x600 downloads downloads-page-clear
LEGS

# ---------------------------------------------------------------------------------------------------------------------
section "4. A bookmark's address keeps clear of its folder"

# In a narrow window a long address ran into the Folder column ("discord.c…nvfjVJ4Svh" touching "Bookmarks", seen
# 2026-12-12). Since aa3b240342 the address ends at least 14 points before the Folder column, whose head says where it
# starts (bookmarks-column-folder). Read from a capture of our own window: in every row, those 14 points hold the
# row's ground and nothing else.
if ioreg -n Root -d1 -a 2>/dev/null | grep -A1 CGSSessionScreenIsLocked | grep -q '<true/>'; then
    not_judged "an-address-ends-before-the-folder-column" "the Mac's screen is locked, and a window can't be captured then"
elif show 760x600 NO bookmarks && until_ 20 has bookmarks-row; then
    sleep 1.5
    I="$WORK/imageprobe"; W="$WORK/winlist"
    if [[ "$(count bookmarks-column-folder)" != 1 ]]; then
        not_judged "an-address-ends-before-the-folder-column" "this build has no bookmarks-column-folder to say where the column starts (count '$(count bookmarks-column-folder)')"
    elif ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/ImageProbe.swift" -o "$I" >"$WORK/build.log" 2>&1 || ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/WindowList.swift" -o "$W" >>"$WORK/build.log" 2>&1; then
        fail "the-capture-tools-compile" "$(grep -m3 error "$WORK/build.log" | tr '\n' ' ')"
    else
        read -r wx wy ww _ <<<"$("$D" "$P" window-frame 2>/dev/null)"
        read -r fx _ _ _ <<<"$(fr bookmarks-column-folder)"
        wid="$("$W" "$P" 2>/dev/null | sort -k4,4nr | head -1 | cut -d' ' -f1)"
        captured=no
        for _ in 1 2 3 4 5 6; do [[ -n "$wid" ]] && screencapture -x -o -l"$wid" "$WORK/rows.png" 2>/dev/null && [[ -s "$WORK/rows.png" ]] && { captured=yes; break; }; sleep 0.5; done
        if [[ $captured == no ]]; then
            not_judged "an-address-ends-before-the-folder-column" "the window could not be captured in six tries"
        else
            read -r cw _ <<<"$("$I" "$WORK/rows.png" size 2>/dev/null)"; scale=$(((cw + ww / 2) / ww))
            rows="$(count bookmarks-row)"; crowded=""; read_rows=0
            for ((i = 1; i <= rows; i++)); do
                read -r _ ry _ rh <<<"$("$D" "$P" nth bookmarks-row "$i" frame 2>/dev/null)"; [[ -n "${rh:-}" ]] || continue
                # The row's middle, clear of the lines between rows.
                band="$(IMAGEPROBE_REGION="$(((fx - 14 - wx) * scale)) $(((ry + 8 - wy) * scale)) $((14 * scale)) $(((rh - 16) * scale))" "$I" "$WORK/rows.png" common 2>/dev/null)"
                read_rows=$((read_rows + 1))
                [[ "$(cut -d' ' -f4 <<<"$band")" -ge 97 ]] || crowded+="[row $i '$("$D" "$P" labels bookmarks-row 2>/dev/null | sed -n "${i}p")': the 14 points before the column are $band (r g b, percent of one colour)] "
            done
            rm -f "$WORK/rows.png"
            expect "the-rows-were-read" "rows $rows, read $read_rows; folder column starts at ${fx:-?}" test "$read_rows" -ge 3
            expect "an-address-ends-before-the-folder-column" "$crowded" test -z "$crowded"
        fi
    fi
    finish "$P"
else
    fail "the-bookmarks-page-shows-its-rows" "no bookmarks-row"; [[ -n "$P" ]] && finish "$P"
fi

sleep 2
NEW_CRASHES="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports: $NEW_CRASHES" test -z "$NEW_CRASHES"

printf '\n%d passed, %d failed' "$PASSED" "$FAILED"
[[ $NOT_JUDGED -gt 0 ]] && printf ', %d not judged' "$NOT_JUDGED"
printf '\n'
[[ $FAILED -eq 0 ]]
