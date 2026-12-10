#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-10 ("expose the engine to Swift"): the window's tab loads pages, goes back and
# forward, reloads, stops, and shows what the engine tells it. The builder must not edit this file. If a check is wrong,
# message the tester.
#
# It never builds. It serves its own pages on 127.0.0.1 (lad10_server.py) and drives the app through the accessibility
# API (AXDriver.swift), which needs Accessibility permission for the terminal. The app is launched in the background
# (open -g) and is never activated: the driver fails if the app comes to the front. Launches use a temporary profile.
# It only ever signals processes it started itself, and it only sends events to those by pid.
#
# Usage: Tests/SwiftUIFrontend/lad10_tab.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad10-tests.XXXXXX")"
# Crash reports the app leaves while this suite runs (a crash on quit shows nowhere else).
# Only the test build's reports (by its bundle identifier; a report hides the path under the home folder): the user's
# own Spinne (/Applications) may crash while a suite runs.
crash_reports() { local f; for f in ~/Library/Logs/DiagnosticReports/Spinne-*; do [[ -f "$f" ]] && grep -q -m1 -F '"CFBundleIdentifier":"org.spinne.Spinne.Development"' "$f" 2>/dev/null && basename "$f"; done | sort; }
CRASH_REPORTS_BEFORE="$(crash_reports)"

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
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "LAD-10 acceptance suite"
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
# full_url_on_focus <url>: focusing the field puts the full URL in it for editing; then focus moves to the page (AppKit fields refuse AXFocused=false).
full_url_on_focus() {
    "$D" "$P" focus address-field >/dev/null 2>&1
    sleep 0.4
    local v
    v="$(read_ address-field)"
    "$D" "$P" focus page-view >/dev/null 2>&1
    sleep 0.3
    [[ "$v" == "$1" ]]
}
press() { "$D" "$P" press "$1"; }
show() { echo "url='$(read_ tab-url)' title='$(read_ tab-title)' field='$(read_ address-field)' state='$(read_ tab-state)'"; }
# load_and_wait <url> <title>: submits the URL and waits up to 10 s for the title, then for the tab to be idle.
load_and_wait() { submit "$1" && wait_for 10 tab-title "$2" && wait_state 5 ' idle '; }

# ---------------------------------------------------------------------------------------------------------------------
section "1. Launch: the URL the app is started with opens in a window"

# AppKit must not take the URL for a file to open, or SwiftUI shows no window (the bug fixed in 21a51a7b3c).
windows_ok=0
loaded_ok=0
for i in 1 2 3; do
    if launch --temporary-profile "$B/a.html"; then
        for _ in $(seq 1 60); do has tab-state && break; sleep 0.25; done
        [[ "$("$D" "$P" windows 2>/dev/null)" -ge 1 ]] && windows_ok=$((windows_ok + 1))
        wait_for 15 tab-url "$B/a.html" && [[ "$(read_ tab-title)" == "Page A" ]] && loaded_ok=$((loaded_ok + 1))
        [[ $i -lt 3 ]] && finish "$P"
    fi
done
expect "launch-with-url-shows-a-window-every-time" "$windows_ok of 3 launches showed a window" test "$windows_ok" -eq 3
expect "launch-url-loads-every-time" "$loaded_ok of 3 launches showed $B/a.html titled 'Page A'" test "$loaded_ok" -eq 3
expect "launch-url-reached-the-server" "requests for /a.html: $(requests /a.html)" test "$(requests /a.html)" -ge 3
expect "address-field-shows-the-launch-site" "$(show)" wait_for 3 address-field "$SITE"
expect "nothing-to-go-back-or-forward-to-at-launch" "back $("$D" "$P" enabled tab-back) forward $("$D" "$P" enabled tab-forward)" \
    bash -c "[[ \"\$('$D' $P enabled tab-back)\" == no && \"\$('$D' $P enabled tab-forward)\" == no ]]"
expect "idle-after-launch-load" "$(read_ tab-state)" wait_state 5 ' idle '

# ---------------------------------------------------------------------------------------------------------------------
section "2. The address field"

submit "$B/b.html"
expect "typed-url-loads" "$(show)" wait_for 10 tab-title "Page B"
expect "typed-url-shows-in-the-card" "$(show)" wait_for 3 tab-url "$B/b.html"
expect "address-field-shows-the-loaded-site" "$(show)" wait_for 3 address-field "$SITE"
expect "focused-address-field-shows-the-full-url" "field on focus: $(show)" full_url_on_focus "$B/b.html"
expect "address-field-shows-the-site-again-after-focus" "$(show)" wait_for 3 address-field "$SITE"

submit "127.0.0.1:$PORT/c.html"
expect "host-and-port-without-scheme-loads-over-http" "$(show)" wait_for 10 tab-url "$B/c.html"

submit "localhost:$PORT/a.html"
expect "localhost-and-port-loads-over-http" "$(show)" wait_for 10 tab-url "http://localhost:$PORT/a.html"
expect "address-field-shows-the-site-not-what-was-typed" "$(show)" wait_for 3 address-field "$LSITE"

submit "   $B/b.html   "
expect "surrounding-spaces-are-ignored" "$(show)" wait_for 10 tab-url "$B/b.html"

wait_state 5 ' idle ' >/dev/null
before_requests="$(wc -l <"$WORK/requests.log")"
submit "hello world"
sleep 2
# A fresh profile searches with Google (the fork's default since 2026-12-09), so words go there and not to the local
# server. The search is a real request to Google: with no network this check fails. Google may answer a network
# that has searched a lot with its captcha page (/sorry/…continue=<the search>): the search was still made.
expect "text-that-is-not-a-url-requests-nothing" "requests went from $before_requests to $(wc -l <"$WORK/requests.log")" \
    test "$(wc -l <"$WORK/requests.log")" -eq "$before_requests"
expect "text-that-is-not-a-url-is-searched-for" "url $(read_ tab-url), wanted https://www.google.com/search?q=hello%20world..." \
    bash -c "[[ \"$(read_ tab-url)\" == 'https://www.google.com/search?q=hello%20world'* || \"$(read_ tab-url)\" == 'https://www.google.com/search?q=hello+world'* || \"$(read_ tab-url)\" == 'https://www.google.com/sorry/index?continue=https://www.google.com/search%3Fq%3Dhello'* ]]"
expect "app-alive-after-text-that-is-not-a-url" "the app ended" kill -0 "$P"

# The field follows the page's URL after every load, not only most of the time.
mismatches=""
for i in 1 2 3 4 5; do
    for u in "$B/a.html" "$L/c.html#part-$i"; do
        site="$SITE"; [[ "$u" == "$L"* ]] && site="$LSITE"
        submit "$u"
        wait_for 10 tab-url "$u" >/dev/null
        wait_for 3 address-field "$site" >/dev/null || mismatches+="[$u: field '$(read_ address-field)'] "
    done
done
expect "address-field-follows-every-load" "$mismatches" test -z "$mismatches"

# What the user is typing is not replaced when the page changes its URL under them.
submit "$B/push-state.html"
wait_for 10 tab-title "Push state" >/dev/null
"$D" "$P" type address-field "half typed"
sleep 1.5
expect "control-page-changed-its-url-meanwhile" "$(show)" wait_for 3 tab-url "$B/pushed-by-script"
expect "typing-is-not-replaced-by-a-url-change" "$(show)" test "$(read_ address-field)" == "half typed"
load_and_wait "$B/a.html" "Page A" >/dev/null

# ---------------------------------------------------------------------------------------------------------------------
section "3. Back and forward"

finish "$P"
launch --temporary-profile "$B/a.html"
for _ in $(seq 1 60); do has tab-state && break; sleep 0.25; done
wait_for 15 tab-title "Page A" >/dev/null
wait_state 5 ' idle ' >/dev/null
expect "back-disabled-on-the-first-page" "$(read_ tab-state)" test "$("$D" "$P" enabled tab-back)" == no
press tab-back 2>/dev/null
sleep 1
expect "pressing-disabled-back-does-nothing" "$(show)" test "$(read_ tab-url)" == "$B/a.html"

load_and_wait "$B/b.html" "Page B" >/dev/null
load_and_wait "$B/c.html" "Page C" >/dev/null
expect "back-enabled-after-a-load" "$(read_ tab-state)" test "$("$D" "$P" enabled tab-back)" == yes
expect "forward-disabled-at-the-newest-page" "$(read_ tab-state)" test "$("$D" "$P" enabled tab-forward)" == no

press tab-back
expect "back-goes-to-the-previous-page" "$(show)" wait_for 10 tab-title "Page B"
expect "back-updates-the-url" "$(show)" wait_for 3 tab-url "$B/b.html"
expect "back-updates-the-address-field" "$(show)" wait_for 3 address-field "$SITE"
expect "back-focused-field-shows-the-full-url" "$(show)" full_url_on_focus "$B/b.html"
expect "forward-enabled-after-back" "$(read_ tab-state)" wait_state 3 'forward yes'

press tab-back
expect "back-twice-reaches-the-first-page" "$(show)" wait_for 10 tab-title "Page A"
expect "back-disabled-again-on-the-first-page" "$(read_ tab-state)" wait_state 3 'back no'

press tab-forward
expect "forward-goes-to-the-next-page" "$(show)" wait_for 10 tab-title "Page B"
expect "forward-updates-the-url" "$(show)" wait_for 3 tab-url "$B/b.html"

load_and_wait "$B/unicode.html" "Ünïcødé 😀 & <tags> ✓" >/dev/null
expect "a-new-load-clears-forward" "$(read_ tab-state)" wait_state 3 'back yes · forward no'
press tab-back
expect "back-after-a-new-load-skips-the-dropped-pages" "$(show)" wait_for 10 tab-title "Page B"

# ---------------------------------------------------------------------------------------------------------------------
section "4. Loading, stopping and reloading"

load_and_wait "$B/a.html" "Page A" >/dev/null
expect "reload-button-is-labelled-reload-when-idle" "label: '$(read_ tab-reload)'" \
    bash -c "grep -qiE 'reload|refresh' <<<\"\$0\"" "$(read_ tab-reload)"
expect "back-button-is-labelled" "label: '$(read_ tab-back)'" bash -c "grep -qi 'back' <<<\"\$0\"" "$(read_ tab-back)"
expect "forward-button-is-labelled" "label: '$(read_ tab-forward)'" bash -c "grep -qi 'forward' <<<\"\$0\"" "$(read_ tab-forward)"

submit "$L/slow-4000.html"
expect "loading-shows-while-the-server-is-slow" "$(read_ tab-state)" wait_state 2 ' loading '
expect "reload-button-is-labelled-stop-while-loading" "label: '$(read_ tab-reload)'" \
    bash -c "grep -qi 'stop' <<<\"\$0\"" "$(read_ tab-reload)"
press tab-reload
expect "stop-ends-loading" "$(read_ tab-state)" wait_state 2 ' idle '
sleep 4.5
expect "stopped-load-does-not-arrive-later" "$(show)" test "$(read_ tab-title)" == "Page A"
expect "stopped-load-leaves-the-url" "$(show)" test "$(read_ tab-url)" == "$B/a.html"
expect "address-field-shows-the-page-after-stop" "the tab shows $B/a.html; $(show)" wait_for 3 address-field "$SITE"

submit "$B/slow-1500.html"
expect "slow-load-starts-loading" "$(read_ tab-state)" wait_state 2 ' loading '
expect "slow-load-finishes" "$(show)" wait_for 10 tab-title "Slow 1500"
expect "idle-after-slow-load" "$(read_ tab-state)" wait_state 3 ' idle '

load_and_wait "$B/reload-count.html" "Served 1" >/dev/null || true
first="$(read_ tab-title)"
n="${first#Served }"
served_before="$(requests /reload-count.html)"
press tab-reload
expect "reload-fetches-the-page-again" "title '$(read_ tab-title)' after '$first'" wait_for 10 tab-title "Served $((n + 1))"
expect "reload-reaches-the-server-once" "requests went from $served_before to $(requests /reload-count.html)" \
    test "$(requests /reload-count.html)" -eq $((served_before + 1))
expect "reload-keeps-history" "$(read_ tab-state)" wait_state 3 'back yes · forward no'

# ---------------------------------------------------------------------------------------------------------------------
section "5. What the page changes"

load_and_wait "$B/unicode.html" "Ünïcødé 😀 & <tags> ✓" >/dev/null
expect "unicode-title-exact" "title: '$(read_ tab-title)'" test "$(read_ tab-title)" == "Ünïcødé 😀 & <tags> ✓"

submit "$B/untitled.html"
wait_for 10 tab-url "$B/untitled.html" >/dev/null
wait_state 5 ' idle ' >/dev/null
expect "page-without-title-does-not-keep-the-old-title" "title: '$(read_ tab-title)'" \
    bash -c "[[ \"\$0\" != *Ünïcødé* ]]" "$(read_ tab-title)"

load_and_wait "$B/js-title.html" "Before" >/dev/null
expect "script-title-change-shows" "$(show)" wait_for 5 tab-title "After script"

pushes_before="$(requests /pushed-by-script)"
load_and_wait "$B/push-state.html" "Push state" >/dev/null
expect "pushstate-url-shows" "$(show)" wait_for 5 tab-url "$B/pushed-by-script"
expect "pushstate-loads-nothing" "requests for /pushed-by-script: $(requests /pushed-by-script)" test "$(requests /pushed-by-script)" -eq "$pushes_before"
expect "pushstate-shows-in-the-focused-address-field" "$(show)" full_url_on_focus "$B/pushed-by-script"
expect "pushstate-allows-back" "$(read_ tab-state)" wait_state 3 'back yes'

fragments_before="$(requests /fragment.html)"
load_and_wait "$B/fragment.html" "Fragment" >/dev/null
expect "fragment-change-shows" "$(show)" wait_for 5 tab-url "$B/fragment.html#moved"
expect "fragment-change-loads-nothing" "requests: $(requests /fragment.html)" test "$(requests /fragment.html)" -eq $((fragments_before + 1))

submit "$B/redirect"
expect "redirect-shows-where-it-ended" "$(show)" wait_for 10 tab-url "$B/b.html"
expect "redirect-shows-the-final-title" "$(show)" wait_for 3 tab-title "Page B"

submit "$B/missing.html"
expect "not-found-page-shows" "$(show)" wait_for 10 tab-title "Not found"

submit "http://127.0.0.1:1/refused"
expect "unreachable-server-ends-loading" "$(show)" wait_for 15 tab-url "http://127.0.0.1:1/refused"
expect "unreachable-server-goes-idle" "$(read_ tab-state)" wait_state 10 ' idle '
expect "unreachable-server-does-not-keep-the-old-title" "title: '$(read_ tab-title)'" \
    bash -c "[[ \"\$0\" != 'Not found' && -n \"\$0\" ]]" "$(read_ tab-title)"

# The last of several quick loads wins.
submit "$B/slow-1500.html"
submit "$B/c.html"
sleep 3
expect "last-of-quick-loads-wins" "$(show)" test "$(read_ tab-title)" == "Page C"

# ---------------------------------------------------------------------------------------------------------------------
section "6. Favicons"

load_and_wait "$B/favicon.html" "With favicon" >/dev/null
expect "favicon-shows" "no tab-favicon element; $(show)" bash -c "for i in \$(seq 1 25); do '$D' $P exists tab-favicon && exit 0; sleep 0.2; done; exit 1"
load_and_wait "$B/no-favicon.html" "Without favicon" >/dev/null
sleep 1
expect "favicon-goes-away-on-a-page-without-one" "tab-favicon still shown on $(read_ tab-url)" bash -c "! '$D' $P exists tab-favicon"
press tab-back
wait_for 10 tab-title "With favicon" >/dev/null
expect "favicon-comes-back-with-back" "no tab-favicon element; $(show)" bash -c "for i in \$(seq 1 25); do '$D' $P exists tab-favicon && exit 0; sleep 0.2; done; exit 1"

# ---------------------------------------------------------------------------------------------------------------------
section "7. Quiet when nothing happens"

load_and_wait "$B/a.html" "Page A" >/dev/null
sleep 1
changes() { read_ tab-state | grep -oE '[0-9]+ changes' | grep -oE '[0-9]+'; }
c1="$(changes)"
sleep 4
c2="$(changes)"
expect "no-changes-while-idle" "change count went from $c1 to $c2 in 4 s on an idle page" test "$c1" == "$c2"
finish "$P"

# ---------------------------------------------------------------------------------------------------------------------
section "8. Closing the window ends its page"

# -ApplePersistenceIgnoreState keeps this launch from saving a "no windows" state for the next ones.
if launch -ApplePersistenceIgnoreState YES --temporary-profile "$B/ticker.html"; then
    for _ in $(seq 1 60); do has tab-state && break; sleep 0.25; done
    wait_for 15 tab-title "Ticker" >/dev/null
    t1="$(grep -c '^/tick' "$WORK/requests.log")"
    sleep 3
    t2="$(grep -c '^/tick' "$WORK/requests.log")"
    expect "control-page-ticks-while-open" "ticks in 3 s: $((t2 - t1))" test $((t2 - t1)) -ge 1
    "$D" "$P" close-window
    expect "window-closes" "windows: $("$D" "$P" windows)" bash -c "sleep 1; [[ \$('$D' $P windows) == 0 ]]"
    sleep 3
    t3="$(grep -c '^/tick' "$WORK/requests.log")"
    sleep 4
    t4="$(grep -c '^/tick' "$WORK/requests.log")"
    expect "closed-window-page-stops-running" "the page still ran $((t4 - t3)) ticks in 4 s, 3 s after its window closed" test $((t4 - t3)) -eq 0
    expect "app-and-hub-stay-up-without-windows" "app alive: $(kill -0 "$P" 2>/dev/null && echo yes || echo no)" kill -0 "$P"
    "$D" "$P" reopen
    expect "reopen-gives-a-new-window" "windows: $("$D" "$P" windows)" bash -c "sleep 2; [[ \$('$D' $P windows) -ge 1 ]]"
    # A window opened this way has no tab (the user's wish of 2026-12-10); a page opened in it works.
    expect "the-new-window-is-empty" "tab rows: $("$D" "$P" count tab-row 2>/dev/null); command bar: $("$D" "$P" exists command-bar-field 2>/dev/null && echo open || echo shut)" \
        bash -c "[[ \$('$D' $P count tab-row) == 0 ]] && ! '$D' $P exists command-bar-field"
    "$D" "$P" press new-tab-button >/dev/null 2>&1
    for i in $(seq 1 15); do "$D" "$P" exists command-bar-field 2>/dev/null && break; sleep 0.2; done
    "$D" "$P" submit command-bar-field "$B/c.html" >/dev/null 2>&1
    for i in $(seq 1 50); do [[ "$(read_ tab-url)" == "$B/c.html" ]] && "$D" "$P" exists tab-state 2>/dev/null && break; sleep 0.2; done
    expect "a-tab-opened-in-the-new-window-works" "$(show)" bash -c "[[ \"\$('$D' $P read tab-url)\" == '$B/c.html' ]] && '$D' $P exists tab-state"
    finish "$P"
else
    fail "close-window-setup" "the app never started"
fi

# Closing the tab with the window must not close it when the window only goes out of sight: hidden or minimized.
ticks_in() { local a b; a="$(grep -c '^/tick?' "$WORK/requests.log")"; sleep "$1"; b="$(grep -c '^/tick?' "$WORK/requests.log")"; echo $((b - a)); }
if launch -ApplePersistenceIgnoreState YES --temporary-profile "$B/c.html"; then
    for _ in $(seq 1 60); do has tab-state && break; sleep 0.25; done
    wait_for 15 tab-title "Page C" >/dev/null
    load_and_wait "$B/ticker.html" "Ticker" >/dev/null
    view_before="$(read_ tab-state | grep -oE 'view [0-9]+')"

    "$D" "$P" hide
    sleep 2
    expect "hidden-app-page-keeps-running" "ticks in 4 s while hidden: $(ticks_in 4)" test "$(ticks_in 4)" -ge 1
    "$D" "$P" unhide
    sleep 2
    expect "unhidden-window-keeps-its-tab" "before: $view_before; now: $(read_ tab-state)" \
        bash -c "[[ \"\$0\" == '$view_before'* && \"\$1\" == '$B/ticker.html' ]]" "$(read_ tab-state)" "$(read_ tab-url)"
    expect "unhidden-window-keeps-history" "$(read_ tab-state)" wait_state 3 'back yes'

    launch_loads_before="$(requests /c.html)"
    "$D" "$P" minimize
    sleep 2
    expect "minimized-window-page-keeps-running" "ticks in 4 s while minimized: $(ticks_in 4)" test "$(ticks_in 4)" -ge 1
    # NB: Restoring a minimized window through AX brings the app to the front, which this suite must not do. Restoring
    #     is checked by hand, with the user's OK.
    echo "  NOT RUN restoring-a-minimized-window: restoring it through AX activates the app; needs the user's OK"
    expect "minimized-window-keeps-its-tab" "requests for the launch URL went from $launch_loads_before to $(requests /c.html)" \
        test "$(requests /c.html)" -eq "$launch_loads_before"
    finish "$P"
else
    fail "hide-and-minimize-setup" "the app never started"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "9. After the last window closed and the app quit, the next launch still shows a window"

if launch --temporary-profile "$B/a.html"; then
    for _ in $(seq 1 60); do has tab-state && break; sleep 0.25; done
    "$D" "$P" close-window
    sleep 1
    finish "$P"
    if launch --temporary-profile "$B/b.html"; then
        for _ in $(seq 1 60); do has tab-state && break; sleep 0.25; done
        expect "launch-with-url-after-closing-every-window-shows-a-window" "windows: $("$D" "$P" windows)" \
            test "$("$D" "$P" windows)" -ge 1
        expect "launch-with-url-after-closing-every-window-loads-it" "$(show)" wait_for 10 tab-url "$B/b.html"
        # Leave no trace: give the app a window again and quit it normally, so macOS saves a state with one window.
        if [[ "$("$D" "$P" windows)" == 0 ]]; then
            "$D" "$P" reopen
            sleep 2
        fi
        finish "$P"
    else
        fail "relaunch-setup" "the app never started"
    fi
else
    fail "restoration-setup" "the app never started"
fi

# The same when the app ended without quitting (a crash, a forced quit, a kill) while it had no window: macOS then
# restores "no windows", but a launch that asks for a URL must still show it.
if launch --temporary-profile "$B/a.html"; then
    for _ in $(seq 1 60); do has tab-state && break; sleep 0.25; done
    "$D" "$P" close-window
    sleep 1
    kill -TERM "$P"
    for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || break; sleep 0.25; done
    if launch --temporary-profile "$B/c.html"; then
        for _ in $(seq 1 60); do has tab-state && break; sleep 0.25; done
        expect "launch-with-url-after-ending-without-windows-shows-a-window" "windows: $("$D" "$P" windows)" \
            test "$("$D" "$P" windows)" -ge 1
        expect "launch-with-url-after-ending-without-windows-loads-it" "$(show)" wait_for 10 tab-url "$B/c.html"
        # Leave no trace: give the app a window again and quit it normally, so macOS saves a state with one window.
        if [[ "$("$D" "$P" windows)" == 0 ]]; then
            "$D" "$P" reopen
            sleep 2
        fi
        finish "$P"
    else
        fail "relaunch-after-kill-setup" "the app never started"
    fi
else
    fail "kill-without-windows-setup" "the app never started"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "10. No trace"

if launch --temporary-profile; then
    for _ in $(seq 1 60); do has tab-state && break; sleep 0.25; done
    expect "plain-launch-still-shows-a-window" "windows: $("$D" "$P" windows)" test "$("$D" "$P" windows)" -ge 1
    finish "$P"
fi
left=""
for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && left+="$p "; done
expect "every-app-this-suite-started-has-ended" "still running: $left" test -z "$left"

# ---------------------------------------------------------------------------------------------------------------------
sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
