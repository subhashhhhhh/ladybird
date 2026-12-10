#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-47 (Spaces): each window has Spaces, each with its own list of tabs, a name, an
# icon and a theme; a switcher at the bottom of the sidebar; pinned tiles shared by all of a window's Spaces. Switching,
# making, editing and deleting Spaces, moving tabs between them, new tabs and Clear acting on the active Space, and
# Spaces coming back after a relaunch from Sidebar.json, which must never name a tab or window the session store has
# dropped. The builder must not edit this file. If a check is wrong, message the tester.
#
# The background part drives the app through accessibility actions, launched with open -g and never activated. The
# profile is a fresh folder in the suite's work folder (--profile-path), removed at the end, and the app's saved window
# frames are put back. The focused part (⌃1-9, ⌘⌥ arrows, ⌃⇧N, ⌘9 and ⌃Tab within a Space, links opened from a page,
# dropping a row on a Space, the right-click menu, ⇧⌘T after a delete, dragging a tab in from another window, private
# windows) takes over the mouse and keyboard and runs only with FOCUS_OK=1, given the user's OK.
#
# Not tested: the sideways two-finger swipe (a trackpad gesture can't be posted reliably).
#
# Usage: Tests/SwiftUIFrontend/lad47_spaces.sh [build-dir]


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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad47-tests.XXXXXX")"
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

echo "LAD-47 acceptance suite"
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
    # SUITE_STDERR=prefix saves each launch's stderr to prefix.<time>.<random>; SUITE_ARGS adds flags (e.g. -LadybirdLogWindows YES).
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
tiles() { "$D" "$P" count pinned-tile 2>/dev/null; }
tile_titles() { "$D" "$P" read-all pinned-tile 2>/dev/null | paste -sd '|' -; }
tile_of() { "$D" "$P" read-all pinned-tile 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
row_act() { "$D" "$P" nth tab-row "$(row_of "$1")" act "$2" >/dev/null 2>&1; }  # row title, action
row_actions() { "$D" "$P" nth tab-row "$(row_of "$1")" actions 2>/dev/null | paste -sd ';' -; }
show_row() { "$D" "$P" nth tab-row "$(row_of "$1")" press >/dev/null 2>&1; }
# Spaces.
spaces() { "$D" "$P" labels space-button 2>/dev/null | paste -sd '|' -; }  # labels: a separate Space's value is "separate"
space_count() { "$D" "$P" count space-button 2>/dev/null; }
space_of() { "$D" "$P" labels space-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
active() { local i; i="$("$D" "$P" selected space-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" labels space-button 2>/dev/null | sed -n "${i}p"; }
go_space() { "$D" "$P" nth space-button "$(space_of "$1")" press >/dev/null 2>&1; until_ 5 is "$1" active; }
space_act() { "$D" "$P" nth space-button "$(space_of "$1")" act "$2" >/dev/null 2>&1; }  # space name, action
space_actions() { "$D" "$P" nth space-button "$(space_of "$1")" actions 2>/dev/null | paste -sd ';' -; }
space_line() { read_ space-state; }
editor_open() { until_ 5 has space-name-field; }
editor_closed() { until_ 5 bash -c "! '$D' $P exists space-name-field"; }
# LAD-63: New Space shows a create form over the sidebar (not the editor), for a draft Space already switched to.
form_open() { until_ 5 has create-space-form; }
form_closed() { until_ 5 bash -c "! '$D' $P exists create-space-form"; }
ax_attr() { "$D" "$P" nth "$1" 1 attrs 2>/dev/null | awk -F '\t' -v a="$2" '$1 == a { print $2; exit }'; }
create_space() { "$D" "$P" press new-space-button >/dev/null 2>&1; form_open; "$D" "$P" type create-space-name-field "$1" >/dev/null 2>&1; sleep 0.3; "$D" "$P" press create-space-create-button >/dev/null 2>&1; form_closed; }
# After a Space is made the command bar may or may not open; make sure it's open for the next typed address.
bar_for_typing() { until_ 3 is yes "$D" "$P" focused command-bar-field || { "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 3 is yes "$D" "$P" focused command-bar-field; }; }
theme() { local i; i="$("$D" "$P" selected space-theme-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" nth space-theme-button "$i" read 2>/dev/null; }
pick_theme() { local i; i="$("$D" "$P" read-all space-theme-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1)"; "$D" "$P" nth space-theme-button "$i" press >/dev/null 2>&1; }
# The Sidebar.json the app keeps in the profile, and queries on it.
sidebar_file() { find "$PROFILE" -name Sidebar.json 2>/dev/null | head -1; }
# sj <python expression on j>: prints its value, from Sidebar.json read as j.
sj() {
    local f; f="$(sidebar_file)"; [[ -n "$f" ]] || return 1
    python3 -I -c 'import json, sys; j = json.load(open(sys.argv[1])); r = eval(sys.argv[2]); print(r if not isinstance(r, (list, dict)) else json.dumps(r, ensure_ascii=False, sort_keys=True))' "$f" "$1" 2>/dev/null
}
# Ids the session store still knows: tabs (open and on the closed stack) and windows.
store_ids() { # tabs|windows
    local db f
    db="$(store)"; [[ -n "$db" ]] || return 1
    rm -rf "$WORK/ids-copy"; mkdir -p "$WORK/ids-copy"
    for f in "$db" "$db-wal"; do [[ -f "$f" ]] && cp "$f" "$WORK/ids-copy/"; done
    if [[ "$1" == tabs ]]; then sqlite3 "$WORK/ids-copy/Sessions.db" "SELECT id FROM SessionTabs;"; else sqlite3 "$WORK/ids-copy/Sessions.db" "SELECT id FROM Sessions;"; fi
}
# Tab ids Sidebar.json keeps a Space for: each window's tabSpaces and lastShown, and the closed tabs'. Window ids: its
# windows and closed windows.
TAB_IDS_PY="[str(k) for w in j.get('windows', {}).values() for k in list(w.get('tabSpaces', {}).keys()) + [str(v) for v in w.get('lastShown', {}).values()]] + [str(t.get('tabID')) for t in j.get('closedTabs', [])]"
WINDOW_IDS_PY="[str(k) for k in list(j.get('windows', {}).keys()) + list(j.get('closedWindows', {}) if isinstance(j.get('closedWindows', {}), dict) else [w.get('id') for w in j.get('closedWindows', [])])]"
tab_entries() { sj "len([k for w in j.get('windows', {}).values() for k in w.get('tabSpaces', {})]) + len(j.get('closedTabs', []))"; }
# Ids in Sidebar.json that the session store doesn't have (open or on its closed stack: both are rows in its tables).
stale() { # tabs|windows
    local known
    known="$(store_ids "$1" | sort -u)"
    comm -23 <(sj "'\n'.join(sorted(set($([[ "$1" == tabs ]] && echo "$TAB_IDS_PY" || echo "$WINDOW_IDS_PY")))))" | grep . | sort -u) <(echo "$known")
}

# ---------------------------------------------------------------------------------------------------------------------
section "1. One Space to start with"

if ! relaunch "$B/named-ticker.html?one" "$B/named-ticker.html?two" "$B/c.html" \
    || ! until_ 20 bash -c "'$D' $P read-all tab-row | grep -q -x 'Page C'"; then
    fail "launches" "rows: $(row_titles)"
    exit 1
fi
pass "launches"
until_ 15 bash -c "! '$D' $P read-all tab-row | grep -q -x 'about:blank'"
expect "switcher-is-there" "no space-switcher" has space-switcher
expect "one-space-called-personal" "spaces: $(spaces)" is "Personal" spaces
expect "personal-is-active" "active: '$(active)'" is "Personal" active
expect "new-space-button-is-there" "no new-space-button" has new-space-button
read -r _ ly _ lh <<<"$("$D" "$P" frame tab-list)"
read -r _ sy _ _ <<<"$("$D" "$P" frame space-switcher)"
expect "switcher-is-below-the-list" "list y $ly, switcher y $sy" bash -c "[[ ${ly:-0} -lt ${sy:-0} ]]"
expect "the-only-space-cannot-be-deleted" "actions: $(space_actions Personal)" bash -c "a=\$('$D' $P nth space-button 1 actions); grep -q 'Edit Space' <<<\"\$a\" && ! grep -q 'Delete Space' <<<\"\$a\""
n0="$(rows)"
expect "panel-counts-the-space" "space-state: '$(space_line)'" until_ 5 is "space 1 of 1: Personal · $n0 tabs" space_line
expect "no-move-to-actions-with-one-space" "actions: $(row_actions 'Page C')" bash -c "! '$D' $P nth tab-row 1 actions | grep 'Move to ' | grep -v -q 'Move to New Window'"

# ---------------------------------------------------------------------------------------------------------------------
section "2. A new Space"

show_row "Page C"
until_ 5 is "$B/c.html" read_ tab-url
"$D" "$P" press new-space-button >/dev/null 2>&1
# While the form is up it holds VoiceOver's attention, so the draft is read from Sidebar.json.
saved_spaces() { sj "'|'.join(x['name'] for w in j['windows'].values() for x in w['spaces'])"; }
saved_theme() { sj "[str(x['theme']) for w in j['windows'].values() for x in w['spaces'] if x['name'] == '$1'][0].lower()"; }
expect "new-space-is-added" "saved spaces: $(saved_spaces)" until_ 5 is "Personal|Space 2" saved_spaces
expect "new-space-opens-the-create-form" "no create-space-form" form_open
expect "and-not-the-editor" "space-name-field is there" bash -c "! '$D' $P exists space-name-field"
expect "the-form-has-its-parts" "missing: $(for i in create-space-icon-button create-space-name-field create-space-sign-ins create-space-theme-button create-space-create-button create-space-cancel-button; do has $i || echo $i; done | paste -sd ' ' -)" \
    bash -c "for i in create-space-icon-button create-space-name-field create-space-sign-ins create-space-theme-button create-space-create-button create-space-cancel-button; do '$D' $P exists \$i || exit 1; done"
expect "the-name-starts-empty" "name '$(ax_attr create-space-name-field AXValue)'" is "" ax_attr create-space-name-field AXValue
expect "create-waits-for-a-name" "enabled '$(ax_attr create-space-create-button AXEnabled)'" bash -c "[[ \$0 == 0 || \$0 == false ]]" "$(ax_attr create-space-create-button AXEnabled)"
expect "new-space-takes-the-next-theme" "theme: '$(saved_theme 'Space 2')'" bash -c "[[ \$0 == *ocean* ]]" "$(saved_theme 'Space 2')"
"$D" "$P" type create-space-name-field "Personal" >/dev/null 2>&1; sleep 0.3
expect "a-taken-name-keeps-create-off" "enabled '$(ax_attr create-space-create-button AXEnabled)'" bash -c "[[ \$0 == 0 || \$0 == false ]]" "$(ax_attr create-space-create-button AXEnabled)"
"$D" "$P" press create-space-cancel-button >/dev/null 2>&1
expect "cancel-closes-the-form" "form still open" form_closed
expect "cancel-removes-the-draft" "spaces: $(spaces)" until_ 5 is "Personal" spaces
create_space "Space 2"
expect "create-makes-the-space" "spaces: $(spaces)" until_ 5 is "Personal|Space 2" spaces
expect "new-space-becomes-active" "active: '$(active)'" until_ 5 is "Space 2" active
expect "new-space-has-no-tabs" "rows: $(row_titles)" until_ 5 is 0 rows
expect "panel-follows" "space-state: '$(space_line)'" until_ 5 is "space 2 of 2: Space 2 · 0 tabs" space_line
# LAD-55: composing a new tab opens the command bar (a submit to the sidebar's field still opens the new tab).
expect "an-empty-space-composes-a-new-tab" "command bar field focused: $("$D" "$P" focused command-bar-field 2>&1)" until_ 5 is yes "$D" "$P" focused command-bar-field
submit "$B/a.html" >/dev/null 2>&1
expect "typing-in-an-empty-space-makes-its-first-tab" "rows: $(row_titles)" until_ 10 is "Page A" row_titles
expect "both-spaces-can-be-deleted-now" "actions: $(space_actions Personal)" bash -c "'$D' $P nth space-button 1 actions | grep -q 'Delete Space'"

# ---------------------------------------------------------------------------------------------------------------------
section "3. Switching"

go_space Personal
expect "switching-shows-the-space-tabs" "rows: $(row_titles)" until_ 5 bash -c "[[ \$('$D' $P count tab-row) == $n0 ]] && ! '$D' $P read-all tab-row | grep -q -x 'Page A'"
expect "switching-shows-the-tab-shown-last-there" "url '$(read_ tab-url)'" until_ 5 is "$B/c.html" read_ tab-url
expect "switching-selects-that-row" "selected row '$(sel)', rows $(row_titles)" until_ 5 is "$(row_of 'Page C')" sel
expect "panel-counts-the-active-space-only" "space-state: '$(space_line)'" until_ 5 is "space 1 of 2: Personal · $n0 tabs" space_line
go_space "Space 2"
expect "switching-back-shows-its-last-tab" "url '$(read_ tab-url)'" until_ 5 is "$B/a.html" read_ tab-url
expect "window-title-follows-the-space" "title '$(title)'" until_ 5 is "Page A" title
a="$(ticks_of one)"; sleep 3 # NB: The engine throttles timers in hidden pages to about one a second.
expect "other-space-pages-keep-running" "ticks of Ticker one in 3 s: $(($(ticks_of one) - a))" test $(($(ticks_of one) - a)) -ge 1
expect "switching-reloads-nothing" "requests: one $(requests '/named-ticker.html?one'), c $(requests /c.html), a $(requests /a.html)" \
    bash -c "[[ $(requests '/named-ticker.html?one') == 1 && $(requests /c.html) == 1 && $(requests /a.html) == 1 ]]"

# ---------------------------------------------------------------------------------------------------------------------
section "4. Tiles are shared by the Spaces"

go_space Personal
row_act "Ticker one" "Pin Tab"
until_ 5 is "Ticker one" tile_titles
go_space "Space 2"
expect "tiles-stay-in-another-space" "tiles: $(tile_titles)" is "Ticker one" tile_titles
"$D" "$P" nth pinned-tile 1 press >/dev/null 2>&1
expect "a-tile-shows-from-any-space" "url '$(read_ tab-url)', active '$(active)'" \
    until_ 5 bash -c "[[ \$('$D' $P read tab-url) == '$B/named-ticker.html?one' ]]"
expect "showing-a-tile-keeps-the-space" "active '$(active)'" is "Space 2" active
expect "a-tile-is-in-no-space-list" "rows: $(row_titles)" is "Page A" row_titles
show_row "Page A"
until_ 5 is "$B/a.html" read_ tab-url

# ---------------------------------------------------------------------------------------------------------------------
section "5. Moving a tab to another Space"

go_space Personal
show_row "Ticker two"
until_ 5 is "$B/named-ticker.html?two" read_ tab-url
expect "rows-offer-move-to-the-other-space" "actions: $(row_actions 'Ticker two')" bash -c "'$D' $P nth tab-row \$('$D' $P read-all tab-row | grep -n -x 'Ticker two' | cut -d: -f1) actions | grep -q -E '(^|Name:)Move to Space 2( [|]|$)'"
expect "rows-offer-no-move-to-their-own-space" "actions: $(row_actions 'Ticker two')" bash -c "! '$D' $P nth tab-row 1 actions | grep -q -E '(^|Name:)Move to Personal( [|]|$)'"
r_before="$(rows)"; two_loads="$(requests '/named-ticker.html?two')"
row_act "Ticker two" "Move to Space 2"
expect "moved-tab-leaves-the-list" "rows: $(row_titles)" until_ 5 bash -c "[[ \$('$D' $P count tab-row) == $((r_before - 1)) ]] && ! '$D' $P read-all tab-row | grep -q -x 'Ticker two'"
expect "moving-does-not-switch-space" "active '$(active)'" is "Personal" active
expect "moving-the-shown-tab-shows-another-of-the-space" "url '$(read_ tab-url)', selected row '$(sel)'" \
    until_ 5 bash -c "u=\$('$D' $P read tab-url); [[ -n \$('$D' $P selected tab-row) && \$u != '$B/named-ticker.html?two' ]]"
go_space "Space 2"
expect "moved-tab-is-in-the-other-space" "rows: $(row_titles)" until_ 5 bash -c "'$D' $P read-all tab-row | grep -q -x 'Ticker two'"
expect "moving-reloads-nothing" "loads of ?two: before $two_loads, now $(requests '/named-ticker.html?two')" is "$two_loads" requests '/named-ticker.html?two'
expect "panel-counts-the-moved-tab" "space-state: '$(space_line)'" until_ 5 is "space 2 of 2: Space 2 · 2 tabs" space_line

# ---------------------------------------------------------------------------------------------------------------------
section "6. Editing a Space"

space_act "Space 2" "Edit Space"
expect "edit-space-opens-the-editor" "no editor" editor_open
expect "editor-shows-the-name" "name field: '$(read_ space-name-field)'" is "Space 2" read_ space-name-field
expect "editor-shows-the-theme" "theme: '$(theme)'" is "Ocean" theme
expect "editor-has-the-preset-themes" "themes: $("$D" "$P" read-all space-theme-button | paste -sd '|' -)" \
    is "Forest|Ocean|Sunset|Rose|Slate|Sand|Lagoon|Ember|Moss|Dusk" bash -c "'$D' $P read-all space-theme-button | paste -sd '|' -"
expect "editor-offers-the-theme-picker" "no space-theme-picker-button" has space-theme-picker-button
"$D" "$P" type space-name-field "" >/dev/null 2>&1
expect "an-empty-name-cannot-be-saved" "done enabled: $("$D" "$P" enabled space-editor-done-button)" until_ 3 is no "$D" "$P" enabled space-editor-done-button
"$D" "$P" type space-name-field "  personal " >/dev/null 2>&1
expect "another-space-name-cannot-be-saved" "done enabled: $("$D" "$P" enabled space-editor-done-button)" until_ 3 is no "$D" "$P" enabled space-editor-done-button
"$D" "$P" type space-name-field "Work" >/dev/null 2>&1
expect "a-new-name-can-be-saved" "done enabled: $("$D" "$P" enabled space-editor-done-button)" until_ 3 is yes "$D" "$P" enabled space-editor-done-button
# LAD-63: the icon is chosen from a picker, not typed.
"$D" "$P" press space-icon-field >/dev/null 2>&1
expect "the-icon-button-opens-the-picker" "no icon-picker" until_ 3 has icon-picker
icon_pick="$("$D" "$P" read-all icon-picker-cell 2>/dev/null | head -1)"
"$D" "$P" nth icon-picker-cell 1 press >/dev/null 2>&1; sleep 0.4
expect "picking-an-icon-closes-the-picker" "icon-picker still there" until_ 3 bash -c "! '$D' $P exists icon-picker"
pick_theme Sunset
expect "picking-a-theme-selects-it" "theme: '$(theme)'" until_ 3 is "Sunset" theme
"$D" "$P" press space-editor-done-button >/dev/null 2>&1
expect "done-closes-the-editor" "editor still open" editor_closed
expect "done-renames-the-space" "spaces: $(spaces)" until_ 5 is "Personal|Work" spaces
expect "sidebar-file-keeps-name-icon-theme" "spaces in Sidebar.json: $(sj "[x for w in j['windows'].values() for x in w['spaces']]")" \
    until_ 5 is True sj "[(bool(x.get('icon')), x['theme'].lower() if isinstance(x['theme'], str) else str(x['theme']).lower().find('sunset') >= 0 and 'sunset') for w in j['windows'].values() for x in w['spaces'] if x['name'] == 'Work'] == [(True, 'sunset')]"
echo "       the icon picked: '$icon_pick'"
go_space Personal
expect "rows-offer-move-to-the-new-name" "actions: $(row_actions 'Page C')" bash -c "'$D' $P nth tab-row 1 actions | grep -q -E '(^|Name:)Move to Work( [|]|$)'"
go_space Work
space_act Work "Edit Space"
editor_open
"$D" "$P" type space-name-field "Nope" >/dev/null 2>&1
pick_theme Slate
"$D" "$P" press space-editor-cancel-button >/dev/null 2>&1
editor_closed
expect "cancel-keeps-the-name" "spaces: $(spaces)" until_ 3 is "Personal|Work" spaces
expect "cancel-saves-no-theme" "Work's saved theme: $(saved_theme Work)" bash -c "[[ \$0 == *sunset* ]]" "$(saved_theme Work)"
space_act Work "Edit Space"; editor_open
expect "cancel-keeps-the-theme" "theme: '$(theme)'" is "Sunset" theme
"$D" "$P" press space-editor-cancel-button >/dev/null 2>&1; editor_closed

# ---------------------------------------------------------------------------------------------------------------------
section "7. New tabs and Clear act on the active Space"

"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3
submit "$B/b.html" >/dev/null 2>&1
expect "a-new-tab-goes-in-the-active-space" "rows: $(row_titles)" until_ 10 bash -c "'$D' $P read-all tab-row | grep -q -x 'Page B'"
go_space Personal
expect "a-new-tab-is-not-in-another-space" "rows: $(row_titles)" bash -c "! '$D' $P read-all tab-row | grep -q -x 'Page B'"
p_rows="$(row_titles)"
go_space Work
"$D" "$P" nth space-button "$("$D" "$P" selected space-button 2>/dev/null | awk '{print $1}')" act "Clear" >/dev/null 2>&1
expect "clear-closes-the-active-space-tabs" "rows: $(row_titles)" until_ 5 is 0 rows
expect "clear-keeps-the-tiles" "tiles: $(tile_titles)" is "Ticker one" tile_titles
expect "clear-keeps-the-space" "spaces: $(spaces)" is "Personal|Work" spaces
go_space Personal
expect "clear-leaves-other-spaces-alone" "rows: $(row_titles), before: $p_rows" until_ 5 is "$p_rows" row_titles

# ---------------------------------------------------------------------------------------------------------------------
section "8. Deleting a Space"

go_space Personal
# A tab that stays in Personal to the end.
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3
submit "$B/named-ticker.html?three" >/dev/null 2>&1
until_ 10 bash -c "'$D' $P read-all tab-row | grep -q -x 'Ticker three'"
row_act "Page C" "Move to Work"
until_ 5 bash -c "! '$D' $P read-all tab-row | grep -q -x 'Page C'"
space_act Work "Delete Space"
expect "deleting-a-space-with-tabs-asks-first" "no delete-space-confirm-button" until_ 5 has delete-space-confirm-button
"$D" "$P" press delete-space-cancel-button >/dev/null 2>&1
expect "cancel-keeps-the-space" "spaces: $(spaces)" until_ 5 bash -c "[[ \$('$D' $P read-all space-button | paste -sd '|' -) == 'Personal|Work' ]] && ! '$D' $P exists delete-space-confirm-button"
c_loads="$(requests /c.html)"
go_space Work
space_act Work "Delete Space"
until_ 5 has delete-space-confirm-button
"$D" "$P" press delete-space-confirm-button >/dev/null 2>&1
expect "confirm-deletes-the-space" "spaces: $(spaces)" until_ 5 is "Personal" spaces
expect "deleting-the-active-space-shows-another" "active '$(active)', rows $(row_titles)" until_ 5 bash -c "[[ \$('$D' $P read-all space-button | head -1) == Personal && \$('$D' $P selected space-button) == 1 ]]"
expect "its-tabs-are-closed" "rows: $(row_titles)" bash -c "! '$D' $P read-all tab-row | grep -q -x 'Page C'"
expect "tiles-survive-a-delete" "tiles: $(tile_titles)" is "Ticker one" tile_titles
expect "the-last-space-is-not-deletable-again" "actions: $(space_actions Personal)" bash -c "! '$D' $P nth space-button 1 actions | grep -q 'Delete Space'"
expect "move-to-actions-go-with-the-space" "actions: $(row_actions "$("$D" "$P" read-all tab-row | head -1)")" bash -c "! '$D' $P nth tab-row 1 actions | grep 'Move to ' | grep -v -q 'Move to New Window'"
"$D" "$P" press new-space-button >/dev/null 2>&1; form_open
expect "new-space-takes-the-first-free-name" "saved spaces: $(saved_spaces)" until_ 5 is "Personal|Space 2" saved_spaces
"$D" "$P" type create-space-name-field "Space 2" >/dev/null 2>&1; sleep 0.3; "$D" "$P" press create-space-create-button >/dev/null 2>&1; form_closed
until_ 5 is "Personal|Space 2" spaces
space_act "Space 2" "Delete Space"
sleep 1
expect "deleting-an-empty-space-does-not-ask" "spaces: $(spaces), confirm shown: $(has delete-space-confirm-button && echo yes || echo no)" \
    bash -c "[[ \$('$D' $P read-all space-button | paste -sd '|' -) == Personal ]] && ! '$D' $P exists delete-space-confirm-button"

# ---------------------------------------------------------------------------------------------------------------------
section "9. Spaces come back after a relaunch"

# Three Spaces: Personal (2 tabs, the second shown), Reading (2 tabs, the first shown, active), and Empty.
go_space Personal
create_space "Reading"
space_act Reading "Edit Space"; editor_open; pick_theme Rose
"$D" "$P" press space-editor-done-button >/dev/null 2>&1; editor_closed
until_ 5 is "Personal|Reading" spaces
bar_for_typing
submit "$B/a.html" >/dev/null 2>&1; until_ 10 is "Page A" row_titles
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3
submit "$B/b.html" >/dev/null 2>&1; until_ 10 is "Page A|Page B" row_titles
create_space "Empty"
until_ 5 is "Personal|Reading|Empty" spaces
go_space Personal
p_rows="$(row_titles)"
show_row "$("$D" "$P" read-all tab-row | tail -1)"; p_url="$(read_ tab-url)"
go_space Reading
show_row "Page A"; until_ 5 is "$B/a.html" read_ tab-url
sleep 2
expect "sidebar-file-has-the-window" "windows in Sidebar.json: $(sj "list(j.get('windows', {}).keys())")" is 1 sj "len(j.get('windows', {}))"
quit_
relaunch
expect "spaces-come-back-in-order" "spaces: $(spaces)" until_ 20 is "Personal|Reading|Empty" spaces
expect "the-active-space-comes-back" "active '$(active)'" until_ 5 is Reading active
expect "each-space-gets-its-tabs-back" "rows: $(row_titles)" until_ 10 is "Page A|Page B" row_titles
expect "the-shown-tab-comes-back" "url '$(read_ tab-url)'" until_ 10 is "$B/a.html" read_ tab-url
expect "tiles-come-back-shared" "tiles: $(tile_titles)" until_ 10 is "Ticker one" tile_titles
go_space Personal
expect "the-other-space-gets-its-tabs-back" "rows: $(row_titles), before: $p_rows" until_ 10 is "$p_rows" row_titles
expect "the-other-space-shows-its-last-tab" "url '$(read_ tab-url)', expected $p_url" until_ 10 is "$p_url" read_ tab-url
space_act Reading "Edit Space"; editor_open
expect "the-theme-comes-back" "theme: '$(theme)'" is Rose theme
"$D" "$P" press space-editor-cancel-button >/dev/null 2>&1; editor_closed
go_space Empty
expect "an-empty-space-comes-back-empty" "rows: $(row_titles)" until_ 5 is 0 rows

# ---------------------------------------------------------------------------------------------------------------------
section "10. Sidebar.json names only what the store keeps"

go_space Personal
# Thirty tabs opened and closed: more than the closed stack keeps (25).
for i in $(seq 1 30); do
    "$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.2
    submit "$B/a.html?$i" >/dev/null 2>&1
    until_ 10 bash -c "'$D' $P read tab-url | grep -q 'a.html?$i\$'"
    "$D" "$P" nth tab-row "$(sel)" act "Close Tab" >/dev/null 2>&1
    until_ 5 bash -c "! '$D' $P read tab-url | grep -q 'a.html?$i\$'"
done
sleep 2
n_ts="$(tab_entries)"
expect "closed-tabs-leave-sidebar-file" "tabSpaces and closedTabs entries: $n_ts; not in the store: $(stale tabs | paste -sd ' ' -)" test -z "$(stale tabs)"
expect "sidebar-file-stays-small" "tabSpaces and closedTabs entries: $n_ts (open tabs: at most 6, closed stack: at most 25)" test "${n_ts:-999}" -le 31
quit_
relaunch
until_ 20 is "Personal|Reading|Empty" spaces
sleep 2
expect "no-stale-tabs-after-a-relaunch" "not in the store: $(stale tabs | paste -sd ' ' -)" test -z "$(stale tabs)"
expect "no-stale-windows-after-a-relaunch" "not in the store: $(stale windows | paste -sd ' ' -)" test -z "$(stale windows)"
quit_
# An older profile: Sidebar.json without Spaces. Everything goes in Personal.
f="$(sidebar_file)"
python3 -I -c 'import json, sys; j = json.load(open(sys.argv[1])); [j.pop(k, None) for k in ("windows", "tabSpaces", "closedTabs", "closedWindows", "closedWindowOrder", "lastSpaces")]; json.dump(j, open(sys.argv[1], "w"))' "$f"
relaunch
expect "an-older-profile-gets-one-personal-space" "spaces: $(spaces)" until_ 20 is "Personal" spaces
expect "an-older-profile-keeps-all-tabs" "rows: $(row_titles)" until_ 10 bash -c "r=\$('$D' $P read-all tab-row); grep -q -x 'Page A' <<<\"\$r\" && grep -q -x 'Page B' <<<\"\$r\" && grep -q -x 'Ticker three' <<<\"\$r\""
expect "an-older-profile-keeps-tiles" "tiles: $(tile_titles)" is "Ticker one" tile_titles
quit_

# ---------------------------------------------------------------------------------------------------------------------
section "11. Keyboard, menus, dropping, links, ⇧⌘T, other windows, private windows (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part takes over the mouse and keyboard. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    front() { "$X" activate "$P" 2>/dev/null; until_ 10 is "$P" "$X" frontmost; }
    ax() { AXDRIVER_WINDOW="${In:-}" AXDRIVER_WINDOW_AT="${At:-}" "$D" "$P" "$@" 2>/dev/null; }
    center() { local x y w h; read -r x y w h <<<"$(ax nth "$1" "$2" frame)"; [[ "$1" == tab-row && $h -gt 40 ]] && h=28; echo $((x + w / 2)) $((y + h / 2)); }
    page_point() { local x y w h; read -r x y w h <<<"$(ax frame page-view)"; echo $((x + w * $1 / 100)) $((y + h * $2 / 100)); }
    page_click() { "$X" click "$P" $(page_point 50 50); }
    new_tab() { "$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.3; submit "$1" >/dev/null 2>&1; }

    rm -rf "$PROFILE"
    relaunch "$B/a.html"
    front || fail "app-comes-to-the-front" "frontmost is $("$X" frontmost)"
    until_ 10 bash -c "'$D' $P read-all tab-row | grep -q -x 'Page A'"
    new_tab "$B/b.html"; until_ 10 is "Page B" read_ tab-title
    row_act "Page A" "Pin Tab"; until_ 5 is "Page A" tile_titles
    # The Tabs menu has the Space items.
    "$D" "$P" menu-items Tabs >"$WORK/tabs-menu.txt"
    expect "tabs-menu-has-space-items" "$(grep -i space "$WORK/tabs-menu.txt" | tr '\t' ' ' | paste -sd ';' -)" \
        bash -c "m='$WORK/tabs-menu.txt'; grep -q $'^Next Space\t⌥⌘' \"\$m\" && grep -q $'^Previous Space\t⌥⌘' \"\$m\" && grep -q $'^New Space\t⌃⇧' \"\$m\" && grep -q '^Edit Space' \"\$m\" && grep -q '^Delete Space' \"\$m\""
    # ⌃⇧N makes a Space and opens the editor.
    page_click
    "$X" key "$P" n ctrl,shift
    expect "control-shift-n-makes-a-space" "saved spaces: $(saved_spaces)" until_ 5 is "Personal|Space 2" saved_spaces
    expect "control-shift-n-opens-the-create-form" "no create-space-form" form_open
    expect "the-form-focuses-the-name-field" "name field focused: $("$D" "$P" focused create-space-name-field)" until_ 3 is yes "$D" "$P" focused create-space-name-field
    sleep 0.3 # A person takes far longer than this to start typing.
    "$X" type "$P" "Work"
    expect "typing-goes-in-the-name-field" "name field: '$(ax_attr create-space-name-field AXValue)'" until_ 3 bash -c "[[ \$('$D' $P nth create-space-name-field 1 attrs | awk -F '\t' '\$1 == \"AXValue\" { print \$2; exit }') == Work ]]"
    "$X" key "$P" return
    expect "return-saves-the-space" "spaces: $(spaces), form open: $(has create-space-form && echo yes || echo no)" until_ 5 bash -c "[[ \$('$D' $P read-all space-button | paste -sd '|' -) == 'Personal|Work' ]] && ! '$D' $P exists space-name-field"
    until_ 5 is yes "$D" "$P" focused command-bar-field
    "$X" type "$P" "$B/c.html"; "$X" key "$P" return
    until_ 10 is "Page C" row_titles
    new_tab "$B/named-ticker.html?w"; until_ 10 is "Ticker w" read_ tab-title
    # ⌃1-9, from the page, and ⌘⌥ arrows.
    page_click
    "$X" key "$P" 1 ctrl
    expect "control-1-from-the-page-shows-space-1" "active '$(active)'" until_ 3 is Personal active
    "$X" key "$P" 2 ctrl
    expect "control-2-shows-space-2" "active '$(active)'" until_ 3 is Work active
    "$X" key "$P" 3 ctrl; sleep 0.5
    expect "control-3-with-two-spaces-does-nothing" "active '$(active)'" is Work active
    page_click
    "$X" key "$P" left cmd,opt
    expect "command-option-left-from-the-page-shows-the-previous-space" "active '$(active)'" until_ 3 is Personal active
    "$X" key "$P" right cmd,opt
    expect "command-option-right-shows-the-next-space" "active '$(active)'" until_ 3 is Work active
    # ⌘1-9 and ⌃Tab: the tiles, then this Space's tabs only.
    page_click
    "$X" key "$P" 9 cmd
    expect "command-9-shows-this-space-last-tab" "url '$(read_ tab-url)', active '$(active)'" until_ 3 is "$B/named-ticker.html?w" read_ tab-url
    "$X" key "$P" tab ctrl
    expect "control-tab-from-the-last-tab-goes-to-the-first-tile" "url '$(read_ tab-url)'" until_ 3 is "$B/a.html" read_ tab-url
    "$X" key "$P" tab ctrl
    expect "control-tab-from-the-tiles-goes-to-this-space-first-tab" "url '$(read_ tab-url)', active '$(active)'" until_ 3 is "$B/c.html" read_ tab-url
    "$X" key "$P" 2 cmd
    expect "command-2-counts-in-this-space" "url '$(read_ tab-url)'" until_ 3 is "$B/c.html" read_ tab-url
    expect "keys-never-leave-the-space" "active '$(active)'" is Work active
    # A link opened from a page goes in that page's Space.
    show_row "Page C"; submit "$B/popup-opener.html" >/dev/null 2>&1; sleep 2
    n_work="$(rows)"
    "$X" click "$P" $(page_point 5 63) # The target=_blank link: 40 px text from 60% down.
    expect "a-link-opened-from-a-page-goes-in-its-space" "rows: $(row_titles)" until_ 5 is "$((n_work + 1))" rows
    expect "the-link-tab-is-shown-in-that-space" "title '$(read_ tab-title)', active '$(active)'" until_ 5 bash -c "[[ \$('$D' $P read tab-title) == 'Page B' && \$('$D' $P selected space-button) == 2 ]]"
    # Dropping a row on a Space's button moves the tab there.
    "$X" drag "$P" $(center tab-row "$(row_of 'Ticker w')") $(center space-button 1) 40
    expect "dropping-a-row-on-a-space-moves-it" "rows: $(row_titles)" until_ 5 bash -c "! '$D' $P read-all tab-row | grep -q -x 'Ticker w'"
    expect "dropping-does-not-switch-space" "active '$(active)'" is Work active
    go_space Personal
    expect "the-dropped-tab-is-in-that-space" "rows: $(row_titles)" until_ 5 bash -c "'$D' $P read-all tab-row | grep -q -x 'Ticker w'"
    # The right-click menu on a Space's button, its first item picked with the keyboard (Edit Space).
    "$X" click "$P" $(center space-button 2) 1
    sleep 0.8
    "$D" "$P" cg-windows >"$WORK/cg.txt"
    expect "right-click-on-a-space-opens-its-menu" "on screen: $(tr '\n' ';' <"$WORK/cg.txt")" grep -q '^101 ' "$WORK/cg.txt"
    "$X" key "$P" down; "$X" key "$P" return
    expect "space-menu-first-item-edits" "no editor" editor_open
    "$X" key "$P" escape
    expect "escape-cancels-the-editor" "editor still open" editor_closed
    # ⇧⌘T: a closed tab goes back to its Space; a deleted Space's tabs come back into the active one.
    go_space Work
    "$D" "$P" nth tab-row "$(row_of 'Page B')" act "Close Tab" >/dev/null 2>&1
    until_ 5 bash -c "! '$D' $P read-all tab-row | grep -q -x 'Page B'"
    go_space Personal; page_click
    "$X" key "$P" t cmd,shift
    expect "reopened-tab-goes-back-to-its-space" "active '$(active)', rows $(row_titles)" until_ 5 bash -c "[[ \$('$D' $P selected space-button) == 2 ]] && '$D' $P read-all tab-row | grep -q -x 'Page B'"
    space_act Work "Delete Space"
    until_ 5 has delete-space-confirm-button
    "$D" "$P" press delete-space-confirm-button >/dev/null 2>&1
    until_ 5 is Personal spaces
    page_click
    "$X" key "$P" t cmd,shift
    expect "a-deleted-space-tab-reopens-in-the-active-space" "rows: $(row_titles), spaces: $(spaces)" \
        until_ 5 bash -c "r=\$('$D' $P read-all tab-row); grep -q -x 'Page B' <<<\"\$r\" || grep -q -x 'Opener' <<<\"\$r\" || grep -q -x 'Page C' <<<\"\$r\""
    expect "a-reopened-tab-does-not-bring-its-space-back" "spaces: $(spaces)" is Personal spaces
    # A tab dragged in from another window goes in that window's active Space.
    "$X" key "$P" n ctrl,shift; form_open; "$D" "$P" type create-space-name-field "Second" >/dev/null 2>&1; sleep 0.3; "$X" key "$P" return; form_closed
    bar_for_typing
    "$X" type "$P" "$B/c.html"; "$X" key "$P" return; until_ 10 is "Page C" row_titles
    Lp="450 400"; Rp="1410 400"
    ax move 0 40 >/dev/null; ax resize 900 640 >/dev/null; sleep 0.5
    "$X" key "$P" n cmd; sleep 1
    "$X" type "$P" "$B/named-ticker.html?x"; "$X" key "$P" return
    until_ 10 bash -c "'$D' $P window-titles | grep -q -x 'Ticker x'"
    In="Ticker x" ax move 960 40 >/dev/null; In="Ticker x" ax resize 900 640 >/dev/null; sleep 0.5
    expect "a-new-window-starts-with-one-personal-space" "spaces there: $(At="$Rp" ax read-all space-button | paste -sd '|' -)" \
        is Personal bash -c "AXDRIVER_WINDOW_AT='$Rp' '$D' $P read-all space-button | paste -sd '|' -"
    read -r tx ty tw th <<<"$(At="$Lp" ax frame tab-list)"
    xl=$(At="$Rp" ax read-all tab-row | grep -n -x 'Ticker x' | cut -d: -f1)
    drag_from="$(At="$Rp" center tab-row "$xl")"; drag_to="$((tx + tw / 2)) $((ty + 40))"
    frames="L $(At="$Lp" ax window-frame | tr '\n' ' ')/ R $(At="$Rp" ax window-frame | tr '\n' ' ')/ L list $tx $ty $tw $th / from $drag_from to $drag_to"
    "$X" drag "$P" $drag_from $drag_to 40
    sleep 1.5
    expect "a-tab-dragged-in-goes-in-the-active-space" "$frames; left rows: $(At="$Lp" ax read-all tab-row | paste -sd '|' -), active '$(At="$Lp" ax nth space-button "$(At="$Lp" ax selected space-button)" read)'" \
        bash -c "AXDRIVER_WINDOW_AT='$Lp' '$D' $P read-all tab-row | grep -q -x 'Ticker x' && [[ \$(AXDRIVER_WINDOW_AT='$Lp' '$D' $P selected space-button) == 2 ]]"
    # A private window: one Space, no switcher, Space items disabled, nothing stored.
    "$X" key "$P" n cmd,shift
    until_ 5 bash -c "'$D' $P window-titles | grep -q '(Private)'"
    sleep 0.5
    "$X" type "$P" "$B/named-ticker.html?privatespace"; "$X" key "$P" return
    until_ 10 bash -c "'$D' $P window-titles | grep -q 'Ticker privatespace'"
    expect "private-window-has-no-switcher" "space-switcher in the private window" bash -c "! AXDRIVER_WINDOW='(Private)' '$D' $P exists space-switcher"
    sleep 1; "$D" "$P" menu-items Tabs >"$WORK/tabs-menu.txt"
    expect "private-window-disables-space-items" "$(grep -i space "$WORK/tabs-menu.txt" | tr '\t' ' ' | paste -sd ';' -)" \
        bash -c "! grep -i 'space' '$WORK/tabs-menu.txt' | grep -q 'on\$'"
    "$X" key "$P" n ctrl,shift; sleep 1
    expect "control-shift-n-does-nothing-in-a-private-window" "form open: $(has create-space-form && echo yes || echo no)" bash -c "! '$D' $P exists create-space-form && ! '$D' $P exists space-name-field"
    sleep 3
    expect "private-window-never-reaches-sidebar-file" "privatespace found in: $(grep -rl privatespace "$PROFILE" 2>/dev/null | tr '\n' ' ')" \
        bash -c "! grep -rq privatespace '$PROFILE' 2>/dev/null"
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
