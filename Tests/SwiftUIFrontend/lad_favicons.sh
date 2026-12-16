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
RED="255 0 0"; BLUE="0 0 255"; MAGENTA="255 0 255"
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
# row_shows <check> <page's tab> <rows' identifier> <row's label> <red|blue|magenta|none>
row_shows() {
    local name="$1" tab="$2" rows="$3" label="$4" want="$5" r b g
    show_tab "$tab"
    if ! until_ 5 bash -c "'$D' $P labels $rows | grep -q -x -F -- '$label'"; then
        fail "$name" "no $rows row '$label'; rows: $("$D" "$P" labels "$rows" 2>/dev/null | paste -sd '|' -)"; return
    fi
    # A capture can fail for a moment (a card just closed over the window): it is tried again, and the check is left
    # unjudged only when no capture could be made at all.
    local try captured=no
    for try in 1 2 3 4 5 6 7 8; do
        sleep 0.5
        capture "$name" || continue
        captured=yes
        r="$(square "$name" "$rows" "$label" "$RED")"; b="$(square "$name" "$rows" "$label" "$BLUE")"; g="$(square "$name" "$rows" "$label" "$MAGENTA")"
        shows "$want" && break
    done
    rm -f "$WORK/$name.png"
    if [[ $captured == no ]]; then not_judged "$name" "the window could not be captured in eight tries"; return; fi
    if shows "$want"; then pass "$name"; else fail "$name" "wanted $want; red box '${r:-none}', blue box '${b:-none}', magenta box '${g:-none}' (points) in the row '$label'"; fi
}
# shows <red|blue|magenta|none>: do the boxes just read (r, b, g of row_shows) show that icon and no other?
shows() {
    case $1 in
        red) is_icon "$r" && [[ -z "$b$g" ]] ;;
        blue) is_icon "$b" && [[ -z "$r$g" ]] ;;
        magenta) is_icon "$g" && [[ -z "$r$b" ]] ;;
        none) [[ -z "$r$b$g" ]] ;;
    esac
}
# show_page_tab: shows the tab that holds a web page (not Spinne's Bookmarks or History).
show_page_tab() {
    local n; n="$("$D" "$P" read-all tab-row 2>/dev/null | grep -n -v -x -e Bookmarks -e History | head -1 | cut -d: -f1)"
    [[ -n "$n" ]] && "$D" "$P" nth tab-row "$n" press >/dev/null 2>&1; sleep 0.6
}
# edit_address <new address>: the shown page's bookmark, through the star's editor.
edit_address() {
    "$D" "$P" press bookmark-star >/dev/null 2>&1
    until_ 3 has bookmark-editor || return 1
    "$D" "$P" type bookmark-url-field "$1" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press bookmark-done-button >/dev/null 2>&1
    until_ 3 bash -c "! '$D' $P exists bookmark-editor"
}
# add_by_address <name> <address>: the Bookmarks page's "Add Bookmark" action (the right-click menu's item, for
# VoiceOver; 0132a658a3), whose card asks for both.
add_by_address() {
    show_tab "$BOOKMARKS_TAB"
    "$D" "$P" nth bookmarks-subtitle 1 act "Add Bookmark" >/dev/null 2>&1
    until_ 3 has bookmark-editor || return 1
    "$D" "$P" type bookmark-name-field "$1" >/dev/null 2>&1; sleep 0.2
    "$D" "$P" type bookmark-url-field "$2" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press bookmark-done-button >/dev/null 2>&1
    until_ 3 bash -c "! '$D' $P exists bookmark-editor"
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
section "3. A bookmark whose address is edited takes the icon the browser has for the new page (LAD-78)"

# The other host name: the history knows nothing of it yet. Its site has an icon of its own, /favicon.ico, a magenta square.
L="http://localhost:$PORT"
show_page_tab
if edit_address "$BLUE_PAGE"; then
    expect "the-address-is-edited" "bookmark urls: $(grep -o '"url": *"[^"]*"' "$(find "$PROFILE" -name Bookmarks.json | head -1)" | paste -sd ';' -)" until_ 3 is "$BLUE_PAGE" mark "$BLUE_PAGE" url
    expect "the-old-address-is-no-bookmark" "url '$(mark "$RED_PAGE" url)'" test -z "$(mark "$RED_PAGE" url)"
    expect "a-visited-pages-icon-is-taken-at-once" "faviconHash '$(mark "$BLUE_PAGE" faviconHash)', the page's '$BLUE_HASH' (the old page's is '$RED_HASH')" until_ 2 is "$BLUE_HASH" mark "$BLUE_PAGE" faviconHash
    row_shows "the-bookmarks-page-shows-the-new-pages-icon" "$BOOKMARKS_TAB" bookmarks-row "With favicon" blue
    # A new name alone keeps the icon.
    show_page_tab
    load_ "$BLUE_PAGE" "With blue favicon"
    "$D" "$P" press bookmark-star >/dev/null 2>&1; until_ 3 has bookmark-editor
    "$D" "$P" type bookmark-name-field "Blue mark" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press bookmark-done-button >/dev/null 2>&1
    expect "the-name-is-edited" "title '$(mark "$BLUE_PAGE" title)'" until_ 3 is "Blue mark" mark "$BLUE_PAGE" title
    expect "a-new-name-keeps-the-icon" "faviconHash '$(mark "$BLUE_PAGE" faviconHash)', was '$BLUE_HASH'" is "$BLUE_HASH" mark "$BLUE_PAGE" faviconHash
    row_shows "the-bookmarks-page-shows-it-under-the-new-name" "$BOOKMARKS_TAB" bookmarks-row "Blue mark" blue
    # To a page never seen, on a site the history knows nothing of: no icon, until the page is seen.
    show_page_tab
    edit_address "$L/favicon.html"
    expect "the-address-is-edited-to-a-page-never-seen" "url '$(mark "$L/favicon.html" url)'" until_ 3 is "$L/favicon.html" mark "$L/favicon.html" url
    sleep 0.5
    expect "a-page-never-seen-on-an-unknown-site-has-no-icon" "faviconHash '$(mark "$L/favicon.html" faviconHash)' (blue is '$BLUE_HASH')" test -z "$(mark "$L/favicon.html" faviconHash)"
    row_shows "the-bookmarks-page-shows-no-icon-for-it-yet" "$BOOKMARKS_TAB" bookmarks-row "Blue mark" none
    show_page_tab
    load_ "$L/favicon.html" "With favicon"
    expect "seeing-the-page-gives-the-bookmark-its-icon" "faviconHash '$(mark "$L/favicon.html" faviconHash)', the page's '$RED_HASH'" until_ 6 is "$RED_HASH" mark "$L/favicon.html" faviconHash
    row_shows "the-bookmarks-page-shows-that-icon" "$BOOKMARKS_TAB" bookmarks-row "Blue mark" red
else
    fail "the-star-opens-the-editor-again" "no bookmark-editor, or it stayed; star help '$("$D" "$P" help bookmark-star 2>/dev/null)'"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "4. A bookmark added by its address (LAD-78)"

show_page_tab
if add_by_address "Added red" "$RED_PAGE"; then
    expect "the-bookmark-is-added" "url '$(mark "$RED_PAGE" url)', title '$(mark "$RED_PAGE" title)'" until_ 3 is "Added red" mark "$RED_PAGE" title
    expect "a-visited-pages-icon-comes-with-it" "faviconHash '$(mark "$RED_PAGE" faviconHash)', the page's '$RED_HASH'" until_ 2 is "$RED_HASH" mark "$RED_PAGE" faviconHash
    expect "its-own-icon-is-no-stand-in" "faviconIsSiteFallback '$(mark "$RED_PAGE" faviconIsSiteFallback)'" bash -c "[[ '$(mark "$RED_PAGE" faviconIsSiteFallback)' != True ]]"
    row_shows "the-bookmarks-page-shows-its-icon" "$BOOKMARKS_TAB" bookmarks-row "Added red" red
else
    fail "add-bookmark-opens-and-closes" "the Bookmarks page's Add Bookmark gave no editor, or it stayed"
fi
# The site's own icon stands in for a page never seen. The history learns it from a page of the site without an icon.
show_page_tab
load_ "$L/no-favicon.html" "Without favicon"
expect "the-sites-icon-is-in-the-history" "favicon_hash of $L/no-favicon.html: '$(icon_of "$L/no-favicon.html")'" until_ 6 has_icon "$L/no-favicon.html"
SITE_HASH="$(icon_of "$L/no-favicon.html")"
expect "it-is-a-third-icon" "site '$SITE_HASH', red '$RED_HASH', blue '$BLUE_HASH'" test -n "$SITE_HASH" -a "$SITE_HASH" != "$RED_HASH" -a "$SITE_HASH" != "$BLUE_HASH"
if add_by_address "Added blue" "$L/favicon-blue.html"; then
    expect "a-page-never-seen-takes-its-sites-icon" "faviconHash '$(mark "$L/favicon-blue.html" faviconHash)', the site's '$SITE_HASH'" until_ 2 is "$SITE_HASH" mark "$L/favicon-blue.html" faviconHash
    expect "and-the-file-says-it-is-a-stand-in" "faviconIsSiteFallback '$(mark "$L/favicon-blue.html" faviconIsSiteFallback)'" is True mark "$L/favicon-blue.html" faviconIsSiteFallback
    row_shows "the-bookmarks-page-shows-the-sites-icon" "$BOOKMARKS_TAB" bookmarks-row "Added blue" magenta
    show_page_tab
    load_ "$L/favicon-blue.html" "With blue favicon"
    expect "seeing-the-page-puts-its-own-icon-in-the-stand-ins-place" "faviconHash '$(mark "$L/favicon-blue.html" faviconHash)', the page's '$BLUE_HASH', the site's '$SITE_HASH'" until_ 6 is "$BLUE_HASH" mark "$L/favicon-blue.html" faviconHash
    expect "and-it-is-no-stand-in-any-more" "faviconIsSiteFallback '$(mark "$L/favicon-blue.html" faviconIsSiteFallback)'" bash -c "[[ '$(mark "$L/favicon-blue.html" faviconIsSiteFallback)' != True ]]"
    row_shows "the-bookmarks-page-shows-the-pages-own-icon" "$BOOKMARKS_TAB" bookmarks-row "Added blue" blue
else
    fail "add-bookmark-opens-and-closes-again" "the Bookmarks page's Add Bookmark gave no editor, or it stayed"
fi
show_page_tab
if add_by_address "Added nowhere" "http://nowhere.invalid/page.html"; then
    expect "a-bookmark-to-an-unknown-site-is-added" "title '$(mark "http://nowhere.invalid/page.html" title)'" until_ 3 is "Added nowhere" mark "http://nowhere.invalid/page.html" title
    expect "and-has-no-icon" "faviconHash '$(mark "http://nowhere.invalid/page.html" faviconHash)'" test -z "$(mark "http://nowhere.invalid/page.html" faviconHash)"
    row_shows "the-bookmarks-page-shows-none-for-it" "$BOOKMARKS_TAB" bookmarks-row "Added nowhere" none
else
    fail "add-bookmark-opens-and-closes-a-third-time" "the Bookmarks page's Add Bookmark gave no editor, or it stayed"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "5. The history page shows the icons"

"$D" "$P" menu History "Show All History" >/dev/null 2>&1
expect "the-history-page-opens" "no native-page-history; tabs: $("$D" "$P" read-all tab-row | paste -sd '|' -)" until_ 5 has native-page-history
HISTORY_TAB="$("$D" "$P" read-all tab-row 2>/dev/null | grep -x -m1 History)"
echo "       (rows: $("$D" "$P" labels history-row 2>/dev/null | paste -sd '|' -))"
row_shows "a-history-row-shows-its-pages-icon" "$HISTORY_TAB" history-row "With favicon" red
row_shows "another-shows-its-own" "$HISTORY_TAB" history-row "With blue favicon" blue

# ---------------------------------------------------------------------------------------------------------------------
section "6. After a relaunch"

finish "$P"
expect "quit-ends-the-app" "still running" bash -c "! kill -0 $P"
expect "the-bookmarks-kept-their-icons-on-disk" "Added red '$(mark "$RED_PAGE" faviconHash)' (red '$RED_HASH'), Added blue '$(mark "$L/favicon-blue.html" faviconHash)' (blue '$BLUE_HASH'), its picture's first bytes '$(picture_of "$BLUE_HASH")'" \
    bash -c "[[ '$(mark "$RED_PAGE" faviconHash)' == '$RED_HASH' && '$(mark "$L/favicon-blue.html" faviconHash)' == '$BLUE_HASH' && '$(picture_of "$BLUE_HASH")' == 89504E47 ]]"
if launch "${ARGS[@]}" && until_ 20 has tab-row; then
    sleep 2
    "$D" "$P" menu Bookmarks "Show All Bookmarks" >/dev/null 2>&1
    expect "the-bookmarks-page-opens-again" "no native-page-bookmarks; tabs: $("$D" "$P" read-all tab-row | paste -sd '|' -)" until_ 5 has native-page-bookmarks
    row_shows "a-bookmark-shows-its-icon-after-a-relaunch" Bookmarks bookmarks-row "Added blue" blue
    row_shows "and-another-its-own" Bookmarks bookmarks-row "Added red" red
    "$D" "$P" menu History "Show All History" >/dev/null 2>&1
    expect "the-history-page-opens-again" "no native-page-history" until_ 5 has native-page-history
    row_shows "the-history-shows-its-icons-after-a-relaunch" History history-row "With favicon" red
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
