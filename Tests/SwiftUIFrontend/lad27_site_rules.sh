#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-27, site rules ("Always open <site> in <Space>"). The builder must not edit
# this file. If a check is wrong, message the tester.
#
# Background: rules from a tab row's menu and from the Space editor (Cancel keeps the old ones, Done saves); Sidebar.json
# siteRules; an address typed into a new tab goes to the rule's Space, in its container; a typed address in the shown
# tab, and a page's own links, stay where they are; renaming carries rules, deleting drops them; the delete prompt
# for a separate Space names its data; rules survive a relaunch. With FOCUS_OK=1 (the user's OK): a link from another
# app is routed (it brings the app forward) and the link menu's "Open Link in Space".
#
# Usage: Tests/SwiftUIFrontend/lad27_site_rules.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad27-tests.XXXXXX")"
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

echo "LAD-27 site rules suite"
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

spaces() { "$D" "$P" labels space-button 2>/dev/null | paste -sd '|' -; }  # labels: a separate Space's value is "separate"
space_count() { "$D" "$P" count space-button 2>/dev/null; }
space_of() { "$D" "$P" labels space-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1; }
active() { local i; i="$("$D" "$P" selected space-button 2>/dev/null | awk "{print \$1}")";  # with two windows, the front one's comes first
    [[ -n "$i" ]] && "$D" "$P" labels space-button 2>/dev/null | sed -n "${i}p"; }
go_space() { "$D" "$P" nth space-button "$(space_of "$1")" press >/dev/null 2>&1; until_ 5 is "$1" active; }
space_act() { "$D" "$P" nth space-button "$(space_of "$1")" act "$2" >/dev/null 2>&1; }  # space name, action
space_actions() { "$D" "$P" nth space-button "$(space_of "$1")" actions 2>/dev/null | paste -sd ';' -; }
space_line() { read_ space-state; }
editor_open() { until_ 5 has space-name-field; }
# LAD-63: New Space shows a create form for a draft Space; Create names it. A separate Space is then set in the editor.
create_space() {
    "$D" "$P" press new-space-button >/dev/null 2>&1; until_ 5 has create-space-form
    "$D" "$P" type create-space-name-field "$1" >/dev/null 2>&1; sleep 0.3
    "$D" "$P" press create-space-create-button >/dev/null 2>&1; until_ 5 bash -c "! '$D' $P exists create-space-form"
    if [[ "${2:-}" == separate ]]; then
        space_act "$1" "Edit Space"; until_ 5 has space-name-field
        "$D" "$P" press space-keeps-sites-apart-toggle >/dev/null 2>&1; sleep 0.3
        "$D" "$P" press space-editor-done-button >/dev/null 2>&1; until_ 5 bash -c "! '$D' $P exists space-name-field"
    fi
}
editor_closed() { until_ 5 bash -c "! '$D' $P exists space-name-field"; }
theme() { local i; i="$("$D" "$P" selected space-theme-button 2>/dev/null)"; [[ -n "$i" ]] && "$D" "$P" nth space-theme-button "$i" read 2>/dev/null; }
pick_theme() { local i; i="$("$D" "$P" read-all space-theme-button 2>/dev/null | grep -n -x -- "$1" | head -1 | cut -d: -f1)"; "$D" "$P" nth space-theme-button "$i" press >/dev/null 2>&1; }
# The Sidebar.json the app keeps in the profile, and queries on it.
sidebar_file() { find "$PROFILE" -name Sidebar.json 2>/dev/null | head -1; }
# sj <python expression on j>: prints its value, from Sidebar.json read as j.
sj() {
    local f; f="$(sidebar_file)"; [[ -n "$f" ]] || return 1
    python3 -I -c 'import json, sys; j = json.load(open(sys.argv[1])); r = eval(sys.argv[2]); print(r if not isinstance(r, (list, dict)) else json.dumps(r, ensure_ascii=False, sort_keys=True))' "$f" "$1" 2>/dev/null
}
L="http://$LSITE"
bar_open() { has command-bar; }
bar_shut() { until_ 5 bash -c "! '$D' $P exists command-bar"; }
open_new() { "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 3 bar_open; }
# typed <url>: an address typed into a new tab, through the command bar.
typed() { open_new; "$D" "$P" submit command-bar-field "$1" >/dev/null 2>&1; bar_shut; }
row_actions() { local n; n="$("$D" "$P" read-all tab-row 2>/dev/null | grep -n -x -F -- "$1" | head -1 | cut -d: -f1)"; [[ -n "$n" ]] && "$D" "$P" nth tab-row "$n" actions 2>/dev/null | paste -sd ';' -; }
row_act() { local n; n="$("$D" "$P" read-all tab-row 2>/dev/null | grep -n -x -F -- "$1" | head -1 | cut -d: -f1)"; [[ -n "$n" ]] && "$D" "$P" nth tab-row "$n" act "$2" >/dev/null 2>&1; }
in_space() { go_space "$1" >/dev/null 2>&1; "$D" "$P" read-all tab-row 2>/dev/null | grep -q -x -F -- "$2"; }  # space, row title
rules() { sj 'sorted((r.get("site"), r.get("spaceName"), bool(r.get("container"))) for r in j.get("siteRules", []))'; }
rule_sites() { sj '" ".join(sorted(r.get("site", "") for r in j.get("siteRules", [])))'; }
editor_rules() { "$D" "$P" labels space-site-rule 2>/dev/null | paste -sd '|' -; }  # each rule is labelled just its site
cget() { grep "^/event?kind=cget&who=$1&" "$WORK/requests.log" | tail -1; }
cookie_of() { cget "$1" | sed -E 's/.*[?&]cookie=([^&]*).*/\1/'; }

section "1. Spaces"

relaunch "$B/new-tab-opener.html" || fail "app-starts"
wait_for 15 tab-title "New tab opener"
create_space Work separate
create_space Reading
expect "three-spaces" "spaces: $(spaces)" until_ 5 is "Personal|Work|Reading" spaces
# Work's own cookie, set in a tab of Work.
go_space Work
typed "$L/c/set.html?work"
until_ 10 bash -c "grep -q '^/event?kind=cset&v=work' '$WORK/requests.log'"
go_space Personal
typed "$L/c/set.html?personal"
until_ 10 bash -c "grep -q '^/event?kind=cset&v=personal' '$WORK/requests.log'"
wait_for 10 tab-title "Set personal"

section "2. A rule from a tab's menu"

# A tab's menu offers a rule for its own Space: "Always Open <host> in <the tab's Space>".
acts="$(row_actions "Set personal")"
expect "a-personal-tab-offers-personal" "actions: $acts" bash -c "grep -q 'Always Open localhost in Personal' <<<\"\$0\"" "$acts"
expect "and-no-other-space" "actions: $acts" bash -c "! grep -q -E 'Always Open localhost in (Work|Reading)' <<<\"\$0\"" "$acts"
go_space Work
wait_for 10 tab-title "Set work"
acts="$(row_actions "Set work")"
expect "a-work-tab-offers-work" "actions: $acts" bash -c "grep -q 'Always Open localhost in Work' <<<\"\$0\"" "$acts"
row_act "Set work" "Always Open localhost in Work"
expect "the-rule-is-saved" "siteRules: $(rules)" until_ 5 bash -c "grep -q localhost <<<\"\$0\"" "$(sleep 1; rules)"
expect "a-separate-space-is-named-by-its-container" "siteRules: $(rules)" bash -c "grep -q '\"localhost\", \"Work\", true' <<<\"\$0\"" "$(rules)"
acts="$(row_actions "Set work")"
expect "then-it-offers-stop" "actions: $acts" bash -c "grep -q 'Stop Always Opening localhost in Work' <<<\"\$0\"" "$acts"
go_space Personal
acts="$(row_actions "Set personal")"
expect "a-personal-tab-still-offers-personal" "actions: $acts" bash -c "grep -q 'Always Open localhost in Personal' <<<\"\$0\"" "$acts"
expect "the-tab-itself-stays" "Personal rows: $(row_titles)" bash -c "'$D' $P read-all tab-row | grep -q -x 'Set personal'"

section "3. Routing a typed address"

typed "$L/c/get.html?routed"
expect "a-new-tab-goes-to-the-rules-space" "active '$(active)'" until_ 10 is Work active
expect "and-opens-there" "Work rows: $(row_titles)" until_ 10 bash -c "'$D' $P read-all tab-row | grep -q -x 'Got routed'"
until_ 10 bash -c "grep -q '^/event?kind=cget&who=routed&' '$WORK/requests.log'"
expect "in-works-container" "routed tab saw cookie '$(cookie_of routed)'; $(cget routed)" is work cookie_of routed
go_space Personal
expect "personal-did-not-get-it" "Personal rows: $(row_titles)" bash -c "! '$D' $P read-all tab-row | grep -q -x 'Got routed'"
# The shown tab's own field: a typed address there is the tab's, so no routing.
pr="$(rows)"
row_act "Set personal" "Close Tab" 2>/dev/null; true
"$D" "$P" nth tab-row 1 press >/dev/null 2>&1; sleep 0.5
submit "$L/c/get.html?inplace" >/dev/null 2>&1
until_ 10 bash -c "grep -q '^/event?kind=cget&who=inplace&' '$WORK/requests.log'"
expect "a-typed-address-in-the-shown-tab-stays" "active '$(active)'; cookie '$(cookie_of inplace)'" bash -c "[[ \$0 == Personal && \$1 == personal ]]" "$(active)" "$(cookie_of inplace)"
# 127.0.0.1 has no rule: a new tab stays in Personal.
typed "$B/a.html"
expect "an-address-with-no-rule-stays" "active '$(active)', rows: $(row_titles)" until_ 10 bash -c "[[ \$('$D' $P read-all tab-row | grep -c -x 'Page A') -ge 1 ]]"
expect "in-personal" "active '$(active)'" is Personal active

section "4. A page's own links"

go_space Reading
typed "$B/b.html"; wait_for 10 tab-title "Page B"
row_act "Page B" "Always Open 127.0.0.1 in Reading"
expect "a-rule-for-an-ordinary-space" "siteRules: $(rules)" until_ 5 bash -c "grep -q 127.0.0.1 '$(sidebar_file)'"
go_space Personal
typed "$B/new-tab-opener.html"
expect "typed-127-goes-to-reading" "active '$(active)'" until_ 10 is Reading active
wait_for 10 tab-title "New tab opener"
# The opener now lives in Reading (the rule above sent it there); its link to Kilo leaves for Kilo's own Space.
nk="$("$D" "$P" read-all tab-row | grep -c -x 'Kilo page')"
"$D" "$P" nth tab-row "$("$D" "$P" read-all tab-row | grep -n -x 'New tab opener' | head -1 | cut -d: -f1)" press >/dev/null 2>&1
wait_for 10 tab-title "New tab opener"
"$D" "$P" tree-press page-view AXLink "Open Kilo" >/dev/null 2>&1
expect "a-pages-link-opens-in-its-own-space" "active '$(active)', rows: $(row_titles)" until_ 10 bash -c "[[ \$('$D' $P read-all tab-row | grep -c -x 'Kilo page') -gt $nk ]]"
# Kilo is on the same host (127.0.0.1), whose rule is Reading, so it stays in Reading.
expect "a-link-to-a-ruled-site-stays-in-its-space" "active '$(active)'" is Reading active

section "5. The Space editor"

space_act Work "Edit Space"; editor_open
expect "the-editor-lists-the-rule" "rules: $(editor_rules)" until_ 3 is localhost editor_rules
"$D" "$P" type space-site-rule-field "example.test" >/dev/null 2>&1
"$D" "$P" press space-site-rule-add-button >/dev/null 2>&1; sleep 0.3
expect "add-lists-it" "rules: $(editor_rules)" until_ 3 bash -c "'$D' $P labels space-site-rule | grep -q example.test"
"$D" "$P" press space-editor-cancel-button >/dev/null 2>&1; editor_closed
expect "cancel-keeps-the-old-rules" "sites: $(rule_sites)" until_ 3 is "127.0.0.1 localhost" rule_sites
space_act Work "Edit Space"; editor_open
"$D" "$P" type space-site-rule-field "example.test" >/dev/null 2>&1
"$D" "$P" press space-site-rule-add-button >/dev/null 2>&1; sleep 0.3
"$D" "$P" press space-editor-done-button >/dev/null 2>&1; editor_closed
expect "done-saves-them" "sites: $(rule_sites)" until_ 3 is "127.0.0.1 example.test localhost" rule_sites
space_act Work "Edit Space"; editor_open
n="$("$D" "$P" labels space-site-rule | grep -n -x 'example.test' | head -1 | cut -d: -f1)"
expect "each-rule-has-its-own-remove-button" "rules $("$D" "$P" count space-site-rule 2>&1), remove buttons $("$D" "$P" count space-site-rule-remove-button 2>&1)" \
    bash -c "[[ \$('$D' $P count space-site-rule) -ge 1 && \$('$D' $P count space-site-rule) == \$('$D' $P count space-site-rule-remove-button) ]]"
expect "labelled-remove-site" "labels: $("$D" "$P" labels space-site-rule-remove-button 2>/dev/null | paste -sd '|' -)" bash -c "'$D' $P labels space-site-rule-remove-button | grep -q -x 'Remove example.test'"
"$D" "$P" nth space-site-rule-remove-button "${n:-99}" press >/dev/null 2>&1; sleep 0.3
"$D" "$P" press space-editor-done-button >/dev/null 2>&1; editor_closed
expect "remove-then-done-drops-it" "sites: $(rule_sites)" until_ 3 is "127.0.0.1 localhost" rule_sites

section "6. Renaming and deleting"

space_act Work "Edit Space"; editor_open
"$D" "$P" type space-name-field "Office" >/dev/null 2>&1
"$D" "$P" press space-editor-done-button >/dev/null 2>&1; editor_closed
until_ 5 is "Personal|Office|Reading" spaces
typed "$L/w/lima.html"
expect "renaming-carries-the-rule" "active '$(active)'" until_ 10 is Office active
go_space Personal
expect "the-row-menu-names-the-new-name" "actions: $(go_space Office; row_actions 'Set work')" bash -c "grep -q 'Stop Always Opening localhost in Office' <<<\"\$0\"" "$(go_space Office; row_actions 'Set work')"
go_space Personal
space_act Reading "Delete Space"
until_ 5 has delete-space-confirm-button
"$D" "$P" press delete-space-confirm-button >/dev/null 2>&1
until_ 5 is "Personal|Office" spaces
expect "deleting-a-space-drops-its-rules" "sites: $(rule_sites)" until_ 3 is "localhost" rule_sites
typed "$B/b.html"
expect "and-no-longer-routes" "active '$(active)'" bash -c "sleep 2; [[ \$('$D' $P labels space-button | sed -n \"\$('$D' $P selected space-button)p\") == Personal ]]"
space_act Office "Delete Space"
expect "deleting-a-separate-space-asks" "no delete-space-confirm-button" until_ 5 has delete-space-confirm-button
say="$("$D" "$P" dump 2>/dev/null | grep -i -E 'cookie|site data' | head -2 | tr '\n' ' ')"
expect "and-names-its-cookies-and-site-data" "prompt: $say" bash -c "grep -q -i cookie <<<\"\$0\" && grep -q -i 'site data' <<<\"\$0\"" "$say"
"$D" "$P" press delete-space-cancel-button >/dev/null 2>&1
until_ 5 bash -c "! '$D' $P exists delete-space-confirm-button"

section "7. Relaunch"

quit_
relaunch || fail "app-restarts"
until_ 10 is "Personal|Office" spaces
expect "rules-survive-a-relaunch" "sites: $(rule_sites)" is localhost rule_sites
go_space Personal
typed "$L/c/get.html?relaunched"
expect "and-still-route" "active '$(active)'" until_ 10 is Office active
until_ 10 bash -c "grep -q '^/event?kind=cget&who=relaunched&' '$WORK/requests.log'"
expect "into-the-same-container" "cookie '$(cookie_of relaunched)'" is work cookie_of relaunched

if [[ "${FOCUS_OK:-}" == 1 ]]; then
    section "8. Links from outside, and the link menu (focused)"
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    go_space Personal
    # Only this build gets it: one Development instance runs, and -a names the build's bundle.
    [[ "$(pgrep -f "$APP_EXE_PATTERN" | wc -l | tr -d ' ')" == 1 ]] || fail "only-one-test-instance"
    open -a "$APP" "$L/c/get.html?outside"
    expect "a-link-from-another-app-goes-to-the-rules-space" "active '$(active)'; windows: $("$D" "$P" window-titles 2>/dev/null | paste -sd '|' -); focused: $("$D" "$P" focused-window-title 2>&1); space buttons: $("$D" "$P" labels space-button 2>&1 | paste -sd '|' -), selected '$("$D" "$P" selected space-button 2>&1)', rows: $(row_titles)" until_ 10 is Office active
    until_ 10 bash -c "grep -q '^/event?kind=cget&who=outside&' '$WORK/requests.log'"
    expect "in-its-container" "cookie '$(cookie_of outside)'" is work cookie_of outside
    go_space Personal
    typed "$B/new-tab-opener.html"; wait_for 10 tab-title "New tab opener"
    "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && break; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    "$D" "$P" tree-menu page-view AXLink "Open Kilo" >/dev/null 2>&1
    expect "the-link-menu-has-open-link-in-space" "menu: $("$D" "$P" dump 2>/dev/null | grep -o 'Open Link in [A-Za-z ]*' | sort -u | paste -sd ';' -)" until_ 3 bash -c "'$D' $P dump | grep -q 'Open Link in Space'"
    "$X" key "$P" escape
fi

expect "never-crashes" "pid $P gone" kill -0 "$P"
quit_

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
