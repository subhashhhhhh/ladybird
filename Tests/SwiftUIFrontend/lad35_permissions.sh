#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-35 (permission prompts and site settings): a page asking for location,
# notifications, the camera or the microphone gets a prompt that names the site and what it wants; Never allow answers
# no, the page hears so, and site settings remember it (also after a relaunch); Reset asks again; prompts queue one at a
# time and belong to their tab; navigating away removes one; another site isn't affected. The builder must not edit
# this file. If a check is wrong, message the tester.
#
# It works through accessibility in the background, and never allows anything: Allow would make macOS show its own
# dialog (taking focus) and change the user's privacy settings for the app.
#
# Section 5 clicks in the page (notifications need the user's activation), so it runs only with FOCUS_OK=1.
#
# Not tested: Allow and Allow this time, the device picker, notifications shown and clicked.
#
# Usage: Tests/SwiftUIFrontend/lad35_permissions.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad35-tests.XXXXXX")"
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

echo "LAD-35 acceptance suite"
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
prompt_up() { has permission-prompt; }
prompt_gone() { ! has permission-prompt; }
ptitle() { read_ permission-prompt-title; }
answer() { events_of perm "$1" | tail -1; }
answered() { [[ "$(answer "$1")" == "$2" ]]; }
label() { "$D" "$P" nth "$1" 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXTitle" || $1 == "AXDescription" || $1 == "AXAttributedDescription" { sub(/\{.*/, "", $2); print $2; exit }'; }
settings_open() { "$D" "$P" press site-settings-button >/dev/null 2>&1; until_ 3 has site-settings; }
settings_close() { has site-settings && "$D" "$P" press site-settings-button >/dev/null 2>&1; sleep 0.5; }
perm_value() { read_ "site-permission-$1"; }

section "1. Location"

relaunch "$B/a.html" || fail "app-starts"
wait_for 15 tab-title "Page A" || fail "first-page-loads" "$(show)"
expect "no-prompt-without-a-request" "permission-prompt is there" prompt_gone
settings_open
expect "site-settings-opens" "no site-settings" has site-settings
expect "site-settings-names-the-site" "site '$(read_ site-settings-site)'" is "$SITE" read_ site-settings-site
expect "an-untouched-site-says-so" "empty '$(read_ site-settings-empty)'" bash -c "[[ \$0 == \"This site hasn't asked for any permissions.\" || \$0 == 'No permissions are set for this site.' ]]" "$(read_ site-settings-empty)"
expect "no-reset-with-nothing-decided" "site-settings-reset is there" bash -c "! '$D' $P exists site-settings-reset"
settings_close

load_ "$B/perm.html?kind=geo" "Permissions"
expect "a-location-request-prompts" "no permission-prompt" until_ 5 prompt_up
expect "the-prompt-names-site-and-wish" "title '$(ptitle)'" is "$SITE wants to know your location" ptitle
expect "the-prompt-is-labelled" "label '$(label permission-prompt)'" is "Permission request" label permission-prompt
expect "allow-says-while-visiting" "label '$(label permission-allow)'" is "Allow while visiting the site" label permission-allow
expect "allow-once-is-offered" "label '$(label permission-allow-once)'" is "Allow this time" label permission-allow-once
expect "block-says-never-allow" "label '$(label permission-block)'" is "Never allow" label permission-block
expect "the-page-waits-for-an-answer" "answer '$(answer geo)'" test -z "$(answer geo)"
"$D" "$P" press permission-block >/dev/null 2>&1
expect "never-allow-closes-the-prompt" "prompt still up" until_ 3 prompt_gone
expect "the-page-hears-denied" "answer '$(answer geo)'" until_ 3 answered geo "error 1"
settings_open
expect "site-settings-show-block" "location '$(perm_value location)'" is "Block" perm_value location
expect "reset-is-offered" "no site-settings-reset" has site-settings-reset
settings_close
n0="$(events_of perm geo | wc -l)"
"$D" "$P" press tab-reload >/dev/null 2>&1 || submit "$B/perm.html?kind=geo" >/dev/null 2>&1
sleep 2
expect "a-blocked-site-is-not-asked-again" "prompt up: $(prompt_up && echo yes || echo no)" prompt_gone
expect "and-hears-denied-at-once" "answers: $(events_of perm geo | paste -sd ';' -)" until_ 3 bash -c "[[ \$(grep -c '^/event?kind=perm&id=geo&v=error+1' '$WORK/requests.log') -gt $n0 ]]"

section "2. Another site, a relaunch, and Reset"

load_ "$L/perm.html?kind=geo" "Permissions"
expect "another-site-is-asked" "no permission-prompt" until_ 5 prompt_up
expect "its-prompt-names-it" "title '$(ptitle)'" is "$LSITE wants to know your location" ptitle
load_ "$B/a.html" "Page A"
expect "navigating-away-removes-the-prompt" "prompt still up: '$(ptitle)'" until_ 3 prompt_gone
quit_
relaunch "$B/perm.html?kind=geo" || fail "app-restarts"
wait_for 15 tab-title "Permissions"
sleep 2
expect "never-allow-survives-a-relaunch" "prompt up: '$(ptitle)'; answer '$(answer geo)'" bash -c "! '$D' $P exists permission-prompt"
settings_open
"$D" "$P" press site-settings-reset >/dev/null 2>&1; sleep 0.5
# Reset with no request this session leaves no decision and no row, as in Qt; the popover then says so.
expect "reset-removes-the-decision" "location row '$(perm_value location)'; site-settings open: $(has site-settings && echo yes || echo no)" until_ 3 bash -c "! '$D' $P exists site-permission-location"
expect "and-says-nothing-is-set" "empty '$(read_ site-settings-empty)'" until_ 3 bash -c "[[ -n \$('$D' $P read site-settings-empty) ]]"
settings_close
submit "$B/perm.html?kind=geo" >/dev/null 2>&1
expect "after-reset-the-site-is-asked-again" "no permission-prompt" until_ 5 prompt_up
"$D" "$P" press permission-block >/dev/null 2>&1; until_ 3 prompt_gone

section "3. Notifications, camera, microphone, and a queue"

load_ "$B/perm.html?kind=notify,camera,mic" "Permissions"  # notify, without a click, is refused with no prompt
expect "notifications-without-a-click-get-no-prompt" "answer '$(answer notify)'" until_ 3 answered notify "default"
expect "a-camera-request-prompts" "title '$(ptitle)'" until_ 5 is "$SITE wants to use your camera" ptitle
expect "prompts-come-one-at-a-time" "$("$D" "$P" count permission-prompt) prompts" is 1 "$D" "$P" count permission-prompt
"$D" "$P" press permission-block >/dev/null 2>&1
expect "the-camera-hears-not-allowed" "answer '$(answer camera)'" until_ 3 answered camera "NotAllowedError"
expect "then-the-microphone" "title '$(ptitle)'" until_ 5 is "$SITE wants to use your microphone" ptitle
"$D" "$P" press permission-block >/dev/null 2>&1
expect "the-microphone-hears-not-allowed" "answer '$(answer mic)'" until_ 3 answered mic "NotAllowedError"
expect "no-prompt-left" "title '$(ptitle)'" until_ 3 prompt_gone
settings_open
expect "site-settings-list-every-decision" "camera '$(perm_value camera)', microphone '$(perm_value microphone)'" \
    bash -c "[[ \$('$D' $P read site-permission-camera) == Block && \$('$D' $P read site-permission-microphone) == Block ]]"
"$D" "$P" press site-settings-reset >/dev/null 2>&1; sleep 0.5
settings_close

section "4. Prompts belong to their tab, and about: pages"

load_ "$B/perm.html?kind=geo" "Permissions"
until_ 5 prompt_up
new_tab_n="$(rows)"
"$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.5
submit "$B/a.html" >/dev/null 2>&1; wait_for 10 tab-title "Page A"
expect "a-new-tab-does-not-show-the-prompt" "rows $new_tab_n then $(rows); new-tab-button enabled: $("$D" "$P" enabled new-tab-button); prompt '$(ptitle)'" bash -c "[[ \$('$D' $P count tab-row) -gt $new_tab_n ]] && ! '$D' $P exists permission-prompt"
"$D" "$P" nth tab-row "$(row_of Permissions)" press >/dev/null 2>&1
expect "its-own-tab-shows-it-again" "prompt '$(ptitle)'; $(show)" until_ 3 prompt_up
"$D" "$P" press permission-block >/dev/null 2>&1; until_ 3 prompt_gone
load_ "about:version" "" >/dev/null 2>&1; sleep 1
settings_open
expect "an-about-page-has-no-site" "empty '$(read_ site-settings-empty)'" bash -c "[[ \$('$D' $P read site-settings-empty) == *\"isn't from a website\"* ]]"
settings_close

section "5. Notifications, asked from a click (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part clicks in the page. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && break; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    load_ "$B/perm.html?onclick=notify" "Permissions"
    read -r px py _ _ <<<"$(frame page-view)"
    "$X" click "$P" $((px + 300)) $((py + 300))
    expect "a-click-lets-a-page-ask-for-notifications" "no permission-prompt; answer '$(answer notify)'" until_ 5 prompt_up
    expect "its-title-says-notifications" "title '$(ptitle)'" is "$SITE wants to send you notifications" ptitle
    expect "notifications-allow-says-allow" "label '$(label permission-allow)'" is "Allow" label permission-allow
    expect "notifications-have-no-allow-once" "permission-allow-once is there" bash -c "! '$D' $P exists permission-allow-once"
    "$X" key "$P" escape; sleep 0.5
    expect "escape-dismisses-the-prompt" "prompt still up" until_ 3 prompt_gone
    settings_open
    expect "escape-decides-nothing" "notifications '$(perm_value notifications)'" bash -c "[[ \$('$D' $P read site-permission-notifications) != Block && \$('$D' $P read site-permission-notifications) != Allow ]]"
    settings_close
    "$X" click "$P" $((px + 300)) $((py + 300))
    until_ 5 prompt_up
    "$D" "$P" press permission-block >/dev/null 2>&1
    expect "notifications-hear-denied" "answer '$(answer notify)'" until_ 3 answered notify "denied"
    settings_open
    expect "site-settings-show-notifications-blocked" "notifications '$(perm_value notifications)'" is "Block" perm_value notifications
    "$D" "$P" press site-settings-reset >/dev/null 2>&1; settings_close
fi
expect "permissions-never-crash" "pid $P gone" kill -0 "$P"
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
