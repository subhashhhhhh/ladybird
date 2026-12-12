#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for site icons outside the tab row: in the history's store and its page, and on a
# bookmark (its store, the Bookmarks page), through an edit of the bookmark's address and name and over a relaunch.
# The builder must not edit this file. If a check is wrong, message the tester.
#
# Why: the upstream merge of 2026-12-12 changed how the history and the bookmarks carry icons (a new History column,
# new arguments from the engine's icon message), and nothing but the tab's own icon was covered.
#
# It never builds. Background only: it drives the app through accessibility without activating it, reads the profile's
# files read-only, and reads pixels from captures of the app's own window only (screencapture -l), which it deletes.
# The pages' icons are plain red and plain blue 16x16 squares, so a row's icon is a square of that colour.
#
# Usage: Tests/SwiftUIFrontend/lad_favicons.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad-favicons-tests.XXXXXX")"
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

echo "Site icons acceptance suite"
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
until_() { local i n=$(($1 * 5)); shift; for ((i = 0; i < n; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
is() { [[ "$("${@:2}")" == "$1" ]]; }
load_() { submit "$1" >/dev/null 2>&1; wait_for 10 tab-title "$2" && wait_state 5 ' idle '; }
NOT_JUDGED=0
not_judged() { NOT_JUDGED=$((NOT_JUDGED + 1)); printf '  \033[33mNOT JUDGED\033[0m %s\n       %s\n' "$1" "$2"; }

I="$WORK/imageprobe"; W="$WORK/winlist"
for tool in ImageProbe:"$I" WindowList:"$W"; do
    if ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/${tool%%:*}.swift" -o "${tool#*:}" >"$WORK/build.log" 2>&1; then
        fail "${tool%%:*}-compiles" "$(grep -m3 error "$WORK/build.log" | tr '\n' ' ')"
        exit 1
    fi
done

HISTORY_DB="$PROFILE/data/History.db"
hq() { sqlite3 "file:$HISTORY_DB?mode=ro" "$1" 2>/dev/null; }
icon_of() { hq "SELECT COALESCE(favicon_hash, '') FROM History WHERE url = '$1'"; }
has_icon() { [[ -n "$(icon_of "$1")" ]]; }
# picture_of <hash>: the first bytes, in hex, of the picture the profile keeps under that hash (a PNG's are 89504E47).
# The bookmarks' file names an icon by its hash alone; the picture is in the history's Favicons table.
picture_of() { [[ -n "$1" ]] && hq "SELECT hex(substr(png_data, 1, 4)) FROM Favicons WHERE hash = '$1'"; }
# mark <url> <key>: that key of the bookmark with that address in the store on disk ("" when it has none).
mark() {
    python3 -I -c '
import json, sys
def walk(items):
    for i in items:
        if i.get("type") == "folder": yield from walk(i.get("items", i.get("children", [])))
        else: yield i
for i in walk(json.load(open(sys.argv[1])).get("items", [])):
    if i.get("url") == sys.argv[2]:
        print(i.get(sys.argv[3], ""))
        break
' "$(find "$PROFILE" -name Bookmarks.json 2>/dev/null | head -1)" "$1" "$2" 2>/dev/null
}
tab_no() { "$D" "$P" read-all tab-row 2>/dev/null | grep -n -x -F -- "$1" | head -1 | cut -d: -f1; }
show_tab() { local n; n="$(tab_no "$1")"; [[ -n "$n" ]] && "$D" "$P" nth tab-row "$n" press >/dev/null 2>&1; sleep 0.6; }
row_no() { "$D" "$P" labels "$1" 2>/dev/null | grep -n -x -F -- "$2" | head -1 | cut -d: -f1; }
# capture <name>: our window alone, to $WORK/<name>.png; sets SCALE (the capture's pixels per point). 1 when it failed.
capture() {
    local wid ww cw
    read -r _ _ ww _ <<<"$("$D" "$P" window-frame 2>/dev/null)"
    wid="$("$W" "$P" 2>/dev/null | sort -k4,4nr | head -1 | cut -d' ' -f1)"
    rm -f "$WORK/$1.png"
    [[ -n "$wid" ]] && screencapture -x -o -l"$wid" "$WORK/$1.png" 2>/dev/null
    [[ -s "$WORK/$1.png" ]] || return 1
    read -r cw _ <<<"$("$I" "$WORK/$1.png" size 2>/dev/null)"
    SCALE=$(((cw + ww / 2) / ww)); [[ $SCALE -ge 1 ]]
}
RED="255 0 0"; BLUE="0 0 255"
# square <capture> <rows' identifier> <row's label> <colour>: "w h" in points of that colour's box inside that row
# ("" when the row shows none of it).
square() {
    local n wx wy rx ry rw rh box
    n="$(row_no "$2" "$3")"; [[ -n "$n" ]] || return 1
    read -r wx wy _ _ <<<"$("$D" "$P" window-frame 2>/dev/null)"
    read -r rx ry rw rh <<<"$("$D" "$P" nth "$2" "$n" frame 2>/dev/null)"
    [[ -n "${rw:-}" ]] || return 1
    box="$(IMAGEPROBE_REGION="$(((rx - wx) * SCALE)) $(((ry - wy) * SCALE)) $((rw * SCALE)) $((rh * SCALE))" "$I" "$WORK/$1.png" bbox $4 60 2>/dev/null)"
    [[ -n "$box" ]] || return 0
    set -- $box; echo "$(($3 / SCALE)) $(($4 / SCALE))"
}
# is_icon "<w h>": a 16-point icon, give or take its smoothed edge.
is_icon() { local w h; read -r w h <<<"$1"; [[ -n "${h:-}" && $w -ge 13 && $w -le 17 && $h -ge 13 && $h -le 17 ]]; }
# row_shows <check> <page's tab> <rows' identifier> <row's label> <red|blue|none>
row_shows() {
    local name="$1" tab="$2" rows="$3" label="$4" want="$5" r b
    show_tab "$tab"
    if ! until_ 5 bash -c "'$D' $P labels $rows | grep -q -x -F -- '$label'"; then
        fail "$name" "no $rows row '$label'; rows: $("$D" "$P" labels "$rows" 2>/dev/null | paste -sd '|' -)"; return
    fi
    local try
    for try in 1 2 3 4 5 6; do
        sleep 0.5
        if ! capture "$name"; then not_judged "$name" "the window could not be captured"; return; fi
        r="$(square "$name" "$rows" "$label" "$RED")"; b="$(square "$name" "$rows" "$label" "$BLUE")"
        case $want in
            red) is_icon "$r" && [[ -z "$b" ]] && break ;;
            blue) is_icon "$b" && [[ -z "$r" ]] && break ;;
            none) [[ -z "$r" && -z "$b" ]] && break ;;
        esac
    done
    rm -f "$WORK/$name.png"
    local ok=no
    case $want in
        red) is_icon "$r" && [[ -z "$b" ]] && ok=yes ;;
        blue) is_icon "$b" && [[ -z "$r" ]] && ok=yes ;;
        none) [[ -z "$r" && -z "$b" ]] && ok=yes ;;
    esac
    if [[ $ok == yes ]]; then pass "$name"; else fail "$name" "wanted $want; red box '${r:-none}', blue box '${b:-none}' (points) in the row '$label'"; fi
}

# ---------------------------------------------------------------------------------------------------------------------
section "1. The history keeps a page's icon"

RED_PAGE="$B/favicon.html"; BLUE_PAGE="$B/favicon-blue.html"; PLAIN_PAGE="$B/no-favicon.html"
ARGS=(-ApplePersistenceIgnoreState YES -SpinneWindowSize 1200x800 --profile-path "$PROFILE")
if ! launch "${ARGS[@]}" "$RED_PAGE" || ! wait_for 20 tab-title "With favicon"; then
    fail "app-launches" "the app never showed the page: title '$(read_ tab-title)'"
    exit 1
fi
pass "app-launches"
expect "the-tab-shows-the-pages-icon" "no tab-favicon" until_ 5 has tab-favicon
expect "the-history-has-the-pages-icon" "favicon_hash of $RED_PAGE: '$(icon_of "$RED_PAGE")'" until_ 5 has_icon "$RED_PAGE"
RED_HASH="$(icon_of "$RED_PAGE")"
load_ "$BLUE_PAGE" "With blue favicon"
expect "another-pages-icon-is-kept-too" "favicon_hash of $BLUE_PAGE: '$(icon_of "$BLUE_PAGE")'" until_ 5 has_icon "$BLUE_PAGE"
BLUE_HASH="$(icon_of "$BLUE_PAGE")"
expect "the-two-icons-are-two" "red '$RED_HASH', blue '$BLUE_HASH'" test -n "$BLUE_HASH" -a "$BLUE_HASH" != "$RED_HASH"
load_ "$PLAIN_PAGE" "Without favicon"
sleep 1.5
expect "a-page-without-an-icon-has-none" "favicon_hash of $PLAIN_PAGE: '$(icon_of "$PLAIN_PAGE")' (red '$RED_HASH', blue '$BLUE_HASH'); rows: $(hq "SELECT url, favicon_hash FROM History" | paste -sd ';' -)" \
    bash -c "[[ -z '$(icon_of "$PLAIN_PAGE")' && \$(sqlite3 'file:$HISTORY_DB?mode=ro' \"SELECT COUNT(*) FROM History WHERE url = '$PLAIN_PAGE'\") == 1 ]]"
expect "the-first-page-kept-its-own" "favicon_hash of $RED_PAGE: '$(icon_of "$RED_PAGE")', was '$RED_HASH'" is "$RED_HASH" icon_of "$RED_PAGE"

# ---------------------------------------------------------------------------------------------------------------------
section "2. A bookmark carries its page's icon"

load_ "$RED_PAGE" "With favicon"
until_ 5 has tab-favicon
"$D" "$P" press bookmark-star >/dev/null 2>&1
if ! until_ 3 has bookmark-editor; then fail "the-star-opens-the-editor" "no bookmark-editor"; exit 1; fi
"$D" "$P" press bookmark-done-button >/dev/null 2>&1
expect "the-bookmark-is-saved" "url of the bookmark: '$(mark "$RED_PAGE" url)'" until_ 3 is "$RED_PAGE" mark "$RED_PAGE" url
expect "the-bookmark-has-the-pages-icon" "faviconHash '$(mark "$RED_PAGE" faviconHash)', the page's '$RED_HASH'" until_ 3 is "$RED_HASH" mark "$RED_PAGE" faviconHash
expect "the-profile-holds-the-icons-picture" "first bytes of the picture of '$RED_HASH': '$(picture_of "$RED_HASH")', a PNG's are 89504E47" is 89504E47 picture_of "$RED_HASH"
"$D" "$P" menu Bookmarks "Show All Bookmarks" >/dev/null 2>&1
expect "the-bookmarks-page-opens" "no native-page-bookmarks; tabs: $("$D" "$P" read-all tab-row | paste -sd '|' -)" until_ 5 has native-page-bookmarks
BOOKMARKS_TAB="$("$D" "$P" read-all tab-row 2>/dev/null | grep -i -m1 bookmark)"
echo "       (the page's tab is '$BOOKMARKS_TAB')"
row_shows "the-bookmarks-page-shows-the-icon" "$BOOKMARKS_TAB" bookmarks-row "With favicon" red

# ---------------------------------------------------------------------------------------------------------------------
section "3. A bookmark whose address is edited"

show_tab "With favicon"
"$D" "$P" press bookmark-star >/dev/null 2>&1
if until_ 3 has bookmark-editor; then
    "$D" "$P" type bookmark-url-field "$BLUE_PAGE" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press bookmark-done-button >/dev/null 2>&1
    expect "the-address-is-edited" "bookmark urls: $(grep -o '"url": *"[^"]*"' "$(find "$PROFILE" -name Bookmarks.json | head -1)" | paste -sd ';' -)" \
        until_ 3 is "$BLUE_PAGE" mark "$BLUE_PAGE" url
    expect "the-old-address-is-no-bookmark" "url '$(mark "$RED_PAGE" url)'" test -z "$(mark "$RED_PAGE" url)"
    expect "the-old-pages-icon-is-dropped" "faviconHash '$(mark "$BLUE_PAGE" faviconHash)' (red is '$RED_HASH')" test -z "$(mark "$BLUE_PAGE" faviconHash)"
    row_shows "the-bookmarks-page-shows-no-icon-for-it-yet" "$BOOKMARKS_TAB" bookmarks-row "With favicon" none
    show_tab "With favicon"
    load_ "$BLUE_PAGE" "With blue favicon"
    expect "seeing-the-new-page-gives-the-bookmark-its-icon" "faviconHash '$(mark "$BLUE_PAGE" faviconHash)', the page's '$BLUE_HASH'" until_ 6 is "$BLUE_HASH" mark "$BLUE_PAGE" faviconHash
    row_shows "the-bookmarks-page-shows-the-new-icon" "$BOOKMARKS_TAB" bookmarks-row "With favicon" blue
    # A new name alone keeps the icon.
    show_tab "With blue favicon"
    "$D" "$P" press bookmark-star >/dev/null 2>&1; until_ 3 has bookmark-editor
    "$D" "$P" type bookmark-name-field "Blue mark" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press bookmark-done-button >/dev/null 2>&1
    expect "the-name-is-edited" "title '$(mark "$BLUE_PAGE" title)'" until_ 3 is "Blue mark" mark "$BLUE_PAGE" title
    expect "a-new-name-keeps-the-icon" "faviconHash '$(mark "$BLUE_PAGE" faviconHash)', was '$BLUE_HASH'" is "$BLUE_HASH" mark "$BLUE_PAGE" faviconHash
    row_shows "the-bookmarks-page-shows-it-under-the-new-name" "$BOOKMARKS_TAB" bookmarks-row "Blue mark" blue
else
    fail "the-star-opens-the-editor-again" "no bookmark-editor; star help '$("$D" "$P" help bookmark-star 2>/dev/null)'"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "4. The history page shows the icons"

"$D" "$P" menu History "Show All History" >/dev/null 2>&1
expect "the-history-page-opens" "no native-page-history; tabs: $("$D" "$P" read-all tab-row | paste -sd '|' -)" until_ 5 has native-page-history
HISTORY_TAB="$("$D" "$P" read-all tab-row 2>/dev/null | grep -i -m1 history)"
echo "       (the page's tab is '$HISTORY_TAB'; rows: $("$D" "$P" labels history-row 2>/dev/null | paste -sd '|' -))"
row_shows "a-history-row-shows-its-pages-icon" "$HISTORY_TAB" history-row "With favicon" red
row_shows "another-shows-its-own" "$HISTORY_TAB" history-row "With blue favicon" blue
if capture plain; then
    echo "       (the row of the page without an icon: red '$(square plain history-row "Without favicon" "$RED")', blue '$(square plain history-row "Without favicon" "$BLUE")'; not judged: a site's last icon may stand in)"
    rm -f "$WORK/plain.png"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "5. After a relaunch"

finish "$P"
expect "quit-ends-the-app" "still running" bash -c "! kill -0 $P"
expect "the-bookmark-kept-its-icon-on-disk" "faviconHash '$(mark "$BLUE_PAGE" faviconHash)', its picture's first bytes '$(picture_of "$BLUE_HASH")'" bash -c "[[ '$(mark "$BLUE_PAGE" faviconHash)' == '$BLUE_HASH' && '$(picture_of "$BLUE_HASH")' == 89504E47 ]]"
if launch "${ARGS[@]}" && until_ 20 has tab-row; then
    sleep 2
    "$D" "$P" menu Bookmarks "Show All Bookmarks" >/dev/null 2>&1
    expect "the-bookmarks-page-opens-again" "no native-page-bookmarks; tabs: $("$D" "$P" read-all tab-row | paste -sd '|' -)" until_ 5 has native-page-bookmarks
    row_shows "the-bookmark-shows-its-icon-after-a-relaunch" "$("$D" "$P" read-all tab-row 2>/dev/null | grep -i -m1 bookmark)" bookmarks-row "Blue mark" blue
    "$D" "$P" menu History "Show All History" >/dev/null 2>&1
    expect "the-history-page-opens-again" "no native-page-history" until_ 5 has native-page-history
    row_shows "the-history-shows-its-icons-after-a-relaunch" "$("$D" "$P" read-all tab-row 2>/dev/null | grep -i -m1 history)" history-row "With favicon" red
    expect "the-icons-are-still-in-the-store" "red '$(icon_of "$RED_PAGE")' was '$RED_HASH'; blue '$(icon_of "$BLUE_PAGE")' was '$BLUE_HASH'" \
        bash -c "[[ '$(icon_of "$RED_PAGE")' == '$RED_HASH' && '$(icon_of "$BLUE_PAGE")' == '$BLUE_HASH' ]]"
    finish "$P"
else
    fail "the-app-relaunches" "no window with a tab"
fi
NEW_CRASHES="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports: $NEW_CRASHES" test -z "$NEW_CRASHES"

printf '\n%d passed, %d failed' "$PASSED" "$FAILED"
[[ $NOT_JUDGED -gt 0 ]] && printf ', %d not judged' "$NOT_JUDGED"
printf '\n'
[[ $FAILED -eq 0 ]]
