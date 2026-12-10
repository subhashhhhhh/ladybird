#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-29 (the menu bar): the app's menus carry Qt's items with their usual Mac
# shortcuts, and each does what it says: zoom, reload without cache, page source, Settings, History, Clear Browsing
# Data, Downloads, and the Edit menu's items acting on the page. AppKit's own window tabs are off (the app has its own
# tabs), so no menu offers them. The builder must not edit this file. If a check is wrong, message the tester.
#
# Section 1 reads the menu bar through accessibility in the background. Section 2 uses the items, which only work in
# the key window, so it takes over the mouse and keyboard and runs only with FOCUS_OK=1, given the user's OK. It saves
# the clipboard first and puts it back after.
#
# Not tested here: Bookmarks (LAD-31), Find (LAD-33), the developer tools (LAD-45).
#
# Usage: Tests/SwiftUIFrontend/lad29_menus.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad29-tests.XXXXXX")"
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

echo "LAD-29 acceptance suite"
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


rows() { "$D" "$P" count tab-row 2>/dev/null; }
row_titles() { "$D" "$P" read-all tab-row 2>/dev/null | paste -sd '|' -; }
row_of() { "$D" "$P" read-all tab-row 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
sel() { "$D" "$P" selected tab-row 2>/dev/null; }
until_() { local i n=$(($1 * 5)); shift; for ((i = 0; i < n; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
is() { [[ "$("${@:2}")" == "$1" ]]; }
# relaunch [urls...]: starts the app on the suite's profile; waits for its window.
relaunch() {
    launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" "$@" || return 1
    until_ 30 "$D" "$P" exists address-field
}
quit_() { finish "$P"; }
crash() { kill -9 "$P"; for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || break; sleep 0.25; done; sleep 2; }
store() { find "$PROFILE" -name Sessions.db 2>/dev/null | head -1; }
# NB: The store is a WAL database; a read-only open fails once SQLite has removed the -wal and -shm files at a clean
#     close, so read a copy (with its -wal, if a running app has one).
store_text() {
    local db f
    db="$(store)"
    [[ -n "$db" ]] || return 1
    rm -rf "$WORK/store-copy"; mkdir -p "$WORK/store-copy"
    for f in "$db" "$db-wal"; do [[ -f "$f" ]] && cp "$f" "$WORK/store-copy/"; done
    sqlite3 "$WORK/store-copy/Sessions.db" .dump 2>/dev/null
}
frame_() { "$D" "$P" window-frame 2>/dev/null; }
# near "<x y w h>" "<x y w h>" [tolerance]: the two frames are within a few points.
near() {
    local a=($1) b=($2) t="${3:-3}" i
    [[ ${#a[@]} == 4 && ${#b[@]} == 4 ]] || return 1
    for i in 0 1 2 3; do (( ${a[$i]} - ${b[$i]} <= t && ${b[$i]} - ${a[$i]} <= t )) || return 1; done
}

# ---------------------------------------------------------------------------------------------------------------------
# What the page reported, decoded: events <kind> <id> [field]: one line each, the field (v, d, k or c) of each event.
events_of() {
    grep "^/event?kind=$1&id=$2&" "$WORK/requests.log" \
        | python3 -I -c 'import sys, urllib.parse as u; [print(u.parse_qs(l.strip().split("?", 1)[1], keep_blank_values=True).get(sys.argv[1], [""])[0]) for l in sys.stdin]' "${3:-v}"
}
value_of() { events_of input "$1" | tail -1; }  # the field's value at its last input event
count_events() { grep -c "^/event?kind=$1&id=$2&" "$WORK/requests.log"; }
mark() { MARK="$(wc -l <"$WORK/requests.log")"; }  # later_ reads only what came after the mark
later_() { tail -n +"$((MARK + 1))" "$WORK/requests.log"; }
later_has() { later_ | grep -q -- "$1"; }
later_last() { [[ "$(later_events "$1" "$2" "$3" | tail -1)" == "$4" ]]; }  # kind id field expected
later_any() { later_events "$1" "$2" "$3" | grep -q -- "$4"; }            # kind id field substring
no_stray() { ! later_events input i v | grep -q -E '´é|eé|ée'; }
later_events() { later_ | grep "^/event?kind=$1&id=$2&" | python3 -I -c 'import sys, urllib.parse as u; [print(u.parse_qs(l.strip().split("?", 1)[1], keep_blank_values=True).get(sys.argv[1], [""])[0]) for l in sys.stdin]' "${3:-v}"; }

# ---------------------------------------------------------------------------------------------------------------------
# item <menu> <title>: the item's line from menu-items (title, shortcut, on|off), tab-separated.
menus() { "$D" "$P" menu-items '*' 2>/dev/null >"$WORK/menus.txt"; }
item() { awk -F '\t' -v m="$1" -v t="$2" '$1 == m && $2 == t { print $3 "\t" $4; exit }' "$WORK/menus.txt"; }
shortcut_is() { [[ "$(item "$1" "$2" | cut -f1)" == "$3" ]]; }
enabled() { menus; [[ "$(item "$1" "$2" | cut -f2)" == on ]]; }
zoom() { read_ tab-state | sed -n -E 's/.*zoom ([0-9]+)%.*/\1/p'; }

section "1. The menu bar (accessibility)"

relaunch "$B/a.html" || fail "app-starts"
wait_for 15 tab-title "Page A" || fail "first-page-loads" "$(show)"
menus
for spec in "View|Reload Page Without Cache|⇧⌘R" "View|Zoom In|⌘=" "View|Zoom Out|⌘-" "View|Actual Size|⌘0" \
    "View|View Page Source|⌥⌘U" "Spinne|Settings…|⌘," "History|Show All History|⌘Y" "Window|Downloads|⌥⌘L" \
    "Edit|Undo|⌘Z" "Edit|Redo|⇧⌘Z" "Edit|Cut|⌘X" "Edit|Copy|⌘C" "Edit|Paste|⌘V" "Edit|Paste and Match Style|⌥⇧⌘V" "Edit|Select All|⌘A"; do
    IFS='|' read -r m t s <<<"$spec"
    expect "menu-has-$(echo "$t" | tr ' A-Z' '-a-z' | tr -d '…')" "$m > $t: '$(item "$m" "$t" | cut -f1)', want '$s'" shortcut_is "$m" "$t" "$s"
done
cbd="$(item History "Clear Browsing Data…" | cut -f1)"
expect "menu-has-clear-browsing-data" "History > Clear Browsing Data…: '$(printf '%s' "$cbd" | od -c | head -1)'" test "$cbd" == $'⇧⌘\b'  # ⌫
# NB: NSWindow's automatic tabbing adds these; with the app's own tabs they'd make a second, native tab bar.
for spec in "View|Show Tab Bar" "View|Show All Tabs" "Window|Merge All Windows" "Window|Move Tab to New Window" "Window|Show Next Tab" "Window|Show Previous Tab"; do
    IFS='|' read -r m t <<<"$spec"
    expect "no-appkit-window-tabs-$(echo "$m-$t" | tr ' A-Z' '-a-z')" "$m has '$t' (NSWindow.allowsAutomaticWindowTabbing is on)" test -z "$(item "$m" "$t")"
done
expect "every-menu-shortcut-is-unique" "$(cut -f1,3 "$WORK/menus.txt" | awk -F '\t' '$2 != "" && $1 != "Apple"' | sort -t$'\t' -k2 | awk -F '\t' 'seen[$2]++ { print $2 }' | paste -sd ' ' -)" \
    test -z "$(cut -f1,3 "$WORK/menus.txt" | awk -F '\t' '$2 != "" && $1 != "Apple" { if (seen[$2]++) print $2 }')"

section "2. Using the items (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
    quit_
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    "$X" clipboard-save "$WORK/clipboard.saved"
    trap '[[ -s "$WORK/clipboard.saved" ]] && "$X" clipboard-restore "$WORK/clipboard.saved"; cleanup' EXIT
    front() { "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done; return 1; }
    front || fail "app-comes-to-the-front"
    k() { "$X" key "$P" "$@"; sleep 0.5; }
    m() { "$D" "$P" menu "$1" "$2" >/dev/null 2>&1; sleep 0.5; }
    url_is() { [[ "$(read_ tab-url)" == "$1" ]]; }

    expect "view-items-work-in-the-key-window" "$(item View "Zoom In"); $(item View "Reload Page Without Cache")" enabled View "Zoom In"

    # Zoom.
    z0="$(zoom)"; k = cmd; z1="$(zoom)"; k - cmd; k - cmd; z2="$(zoom)"; k 0 cmd; z3="$(zoom)"
    expect "command-equals-zooms-in" "zoom $z0 then $z1" test "${z1:-0}" -gt "${z0:-100}"
    expect "command-minus-zooms-out" "zoom $z1 then ⌘- ⌘- $z2" test "${z2:-100}" -lt 100
    expect "command-0-is-actual-size" "zoom $z3" test "$z3" == 100
    m View "Zoom In"; z4="$(zoom)"; m View "Actual Size"; z5="$(zoom)"
    expect "the-zoom-items-work-from-the-menu" "zoom in: $z4, actual size: $z5" bash -c "[[ ${z4:-0} -gt 100 && '$z5' == 100 ]]"

    # Reload without cache.
    load_ "$B/reload-count.html" "Served 1"
    n0="$(requests /reload-count.html)"
    k r cmd,shift
    expect "reload-without-cache-asks-the-server" "requests $n0 then $(requests /reload-count.html); $(show)" \
        until_ 5 bash -c "[[ \$(grep -c -x /reload-count.html '$WORK/requests.log') -eq $((n0 + 1)) ]]"

    # Page source.
    load_ "$B/a.html" "Page A"
    r0="$(rows)"
    k u cmd,opt
    expect "page-source-opens-a-new-tab" "rows $r0 then $(rows)" until_ 5 bash -c "[[ \$('$D' $P count tab-row) -eq $((r0 + 1)) ]]"
    # Upstream shows source as about:srcdoc, titled "View Source - <url>".
    expect "the-new-tab-shows-the-source" "$(show)" until_ 5 bash -c "[[ \$('$D' $P read tab-title) == 'View Source - '*a.html ]]"

    # Settings, History, Clear Browsing Data, Downloads.
    r0="$(rows)"
    # LAD-76: ⌘, shows Spinne's Settings in a tab of the browser window (one only); ⌘W closes that tab.
    k , cmd
    expect "command-comma-opens-settings" "rows $r0 then $(rows); window '$("$D" "$P" window-title)'" until_ 5 bash -c "'$D' $P exists native-page-settings && [[ \$('$D' $P count tab-row) -eq $((r0 + 1)) ]]"
    expect "in-the-browser-window" "windows: $("$D" "$P" window-titles | paste -sd '|' -)" is 1 "$D" "$P" windows
    k , cmd; sleep 1
    expect "command-comma-again-keeps-one-settings-tab" "rows $(rows), wanted $((r0 + 1))" is "$((r0 + 1))" rows
    k w cmd; sleep 0.5
    expect "command-w-closes-the-settings-tab" "rows $(rows), wanted $r0" until_ 3 bash -c "! '$D' $P exists native-page-settings && [[ \$('$D' $P count tab-row) -eq $r0 ]]"
    k y cmd
    # LAD-76: ⌘Y shows Spinne's History in a tab.
    expect "command-y-shows-history" "rows $(rows); window '$("$D" "$P" window-title)'" until_ 5 has native-page-history
    k w cmd; sleep 0.5
    expect "command-w-closes-the-history-tab" "rows $(rows), wanted $r0" until_ 3 is "$r0" rows
    k delete cmd,shift
    expect "shift-command-delete-opens-clear-browsing-data" "$(show)" until_ 5 url_is "about:settings#clearBrowsingData"
    k l cmd,opt
    expect "option-command-l-shows-downloads" "$(show)" until_ 5 url_is "about:downloads"

    # The Edit menu acts on the page.
    load_ "$B/ime.html" "IME"
    read -r px py _ _ <<<"$(frame page-view)"
    "$X" click "$P" $((px + 220)) $((py + 35)); sleep 0.5
    "$X" type "$P" "hello"; sleep 0.5
    "$X" clipboard-set "old"
    expect "undo-is-enabled-after-typing" "$(menus; item Edit Undo)" enabled Edit Undo
    m Edit "Select All"; m Edit Copy
    expect "edit-copy-copies-from-the-page" "clipboard holds something else (not shown: it may be the user's)" until_ 3 is "hello" "$X" clipboard-get
    m Edit Cut
    expect "edit-cut-cuts-from-the-page" "value '$(value_of i)'" until_ 3 is "" value_of i
    m Edit Paste; m Edit Paste
    expect "edit-paste-pastes-into-the-page" "value '$(value_of i)'" until_ 3 is "hellohello" value_of i
    m Edit Undo
    expect "edit-undo-undoes-in-the-page" "value '$(value_of i)'" until_ 3 is "hello" value_of i
    m Edit Redo
    expect "edit-redo-redoes-in-the-page" "value '$(value_of i)'" until_ 3 is "hellohello" value_of i
    "$X" clipboard-set "plain"
    m Edit "Paste and Match Style"
    expect "paste-and-match-style-pastes" "value '$(value_of i)'" until_ 3 is "hellohelloplain" value_of i
    expect "menus-never-crash" "pid $P gone" kill -0 "$P"
    quit_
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
