#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for the hovered link's address (AX id "link-status") and for a page's request to read
# the clipboard (the "paste-request" card). The builder must not edit this file. If a check is wrong, message the tester.
#
# The paste card is only ever refused here (Deny, Escape, a second request): Paste would hand the user's clipboard to a
# page, so it is never pressed, and nothing read from the clipboard is ever shown or logged.
# Section 1 runs in the background. Section 2 moves the real pointer: it needs FOCUS_OK=1 and the user's OK.
#
# Usage: Tests/SwiftUIFrontend/lad62_link_status_paste.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad62-tests.XXXXXX")"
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

echo "LAD-62 acceptance suite"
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
until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.2; done; }
title_is() { [[ "$(read_ tab-title)" == "$1" ]]; }
go() { "$D" "$P" press new-tab-button >/dev/null 2>&1; sleep 0.4; "$D" "$P" submit command-bar-field "$1" >/dev/null 2>&1; }

section "1. A page asks to read the clipboard"

launch -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" "$B/paste.html" || { fail "app-starts"; exit 1; }
until_ 30 has address-field
# The engine asks only on a user's gesture, so the page asks when its button is pressed.
# The page's accessibility tree may not be built yet right after loading, so press again until the page sees it.
ask_() {
    local i; until_ 10 title_is "Paste asking"
    for i in 1 2 3 4 5; do
        "$D" "$P" tree-press page-view AXButton "Ask to paste" >/dev/null 2>&1
        until_ 2 bash -c "'$D' $P read tab-title | grep -q -v '^Paste asking$'" && return 0
    done
    echo "       (the page never saw the press: $(show))"
}
ask_
expect "the-card-shows" "$(show)" until_ 10 has paste-request
expect "it-has-a-title" "title '$(read_ paste-request-title)'" test -n "$(read_ paste-request-title)"
expect "it-offers-paste" "no paste-request-allow" has paste-request-allow
expect "and-deny" "no paste-request-deny" has paste-request-deny
expect "the-page-waits" "$(show)" title_is "Paste waiting"
"$D" "$P" press paste-request-deny >/dev/null 2>&1
expect "deny-closes-the-card" "card still there" until_ 3 bash -c "! '$D' $P exists paste-request"
expect "deny-refuses-the-page" "$(show)" until_ 5 title_is "Paste 1:NotAllowedError"
go "$B/paste.html?twice"; ask_
until_ 10 has paste-request
# As upstream's engine does, two requests from one page join one card, and one answer settles both.
expect "two-requests-share-the-card" "$(show)" bash -c "sleep 1; [[ \$('$D' $P read tab-title) == 'Paste waiting' ]]"
expect "one-card-at-a-time" "cards $("$D" "$P" count paste-request)" test "$("$D" "$P" count paste-request 2>/dev/null)" == 1
"$D" "$P" press paste-request-deny >/dev/null 2>&1
expect "and-the-second-is-refused-too" "$(show)" until_ 5 title_is "Paste 1:NotAllowedError 2:NotAllowedError"
go "$B/paste.html"; ask_
until_ 10 has paste-request
go "$B/a.html"
expect "leaving-the-page-removes-the-card" "card still there; $(show)" until_ 5 bash -c "! '$D' $P exists paste-request"
expect "no-link-status-without-a-hover" "link-status shown: '$(read_ link-status)'" bash -c "! '$D' $P exists link-status"
expect "it-never-crashes" "pid $P gone" kill -0 "$P"

section "2. The hovered link's address (focused)"

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this part moves the pointer and presses keys. Run with FOCUS_OK=1, with the user's OK."
else
    X="$WORK/inputposter"
    xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >/dev/null 2>&1 || fail "inputposter-compiles"
    front() { "$X" activate "$P" >/dev/null 2>&1; for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done; return 1; }
    front || fail "app-comes-to-the-front"
    k() { "$X" key "$P" "$@"; sleep 0.25; }
    go "$B/links.html"; until_ 10 title_is "Links"
    read -r px py pw ph <<<"$("$D" "$P" frame page-view 2>/dev/null)"
    # The big "Target" link sits near the page's top left.
    "$X" move "$P" $((px + 120)) $((py + 90)); sleep 0.3; "$X" move "$P" $((px + 130)) $((py + 95))
    expect "hovering-a-link-shows-its-address" "link-status '$(read_ link-status)'" until_ 3 bash -c "'$D' $P read link-status | grep -q 'hover-target.html'"
    read -r lx ly lw lh <<<"$("$D" "$P" frame link-status 2>/dev/null)"
    expect "it-sits-at-the-bottom-left" "card $lx $ly $lw $lh, page $px $py $pw $ph" test "${lx:-0}" -lt "$((px + pw / 4))" -a "$((${ly:-0} + ${lh:-0}))" -gt "$((py + ph * 3 / 4))"
    "$X" move "$P" $((px + 120)) $((py + 215)); sleep 0.3; "$X" move "$P" $((px + 125)) $((py + 218))
    read -r lx ly lw lh <<<"$("$D" "$P" frame link-status 2>/dev/null)"
    expect "a-long-address-stays-within-60-percent" "card width ${lw:-?}, page $pw; '$(read_ link-status | head -c 80)'" test "${lw:-0}" -gt 0 -a "${lw:-0}" -le "$((pw * 61 / 100))"
    "$X" move "$P" $((px + pw - 40)) $((py + ph - 40)); sleep 0.3; "$X" move "$P" $((px + pw - 45)) $((py + ph - 45))
    expect "leaving-the-link-clears-it" "link-status '$(read_ link-status)'" until_ 3 bash -c "! '$D' $P exists link-status"
    # Escape refuses a paste request.
    go "$B/paste.html"; ask_; until_ 10 has paste-request
    front; "$X" click "$P" $((px + pw / 2)) $((py + ph / 2)); sleep 0.3
    k escape
    expect "escape-refuses-a-paste-request" "$(show)" until_ 5 title_is "Paste 1:NotAllowedError"
    expect "and-closes-the-card" "card still there" until_ 3 bash -c "! '$D' $P exists paste-request"
fi
expect "never-crashes" "pid $P gone" kill -0 "$P"
finish "$P"

sleep 3
new_crashes="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' ')"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_crashes" test -z "$new_crashes"
printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then printf 'Failed:\n'; printf '  %s\n' "${FAILED_NAMES[@]}"; exit 1; fi
