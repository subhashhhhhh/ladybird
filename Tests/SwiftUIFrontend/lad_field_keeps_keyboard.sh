#!/usr/bin/env bash
#
# TESTER-OWNED regression suite for the bug of 2026-12-10: a text field that had the keyboard when a window's first
# page arrived lost it to the page, so an address typed as the page loaded went nowhere (15 of 20 launches on
# ec46568d2c). The builder must not edit this file. If a check is wrong, message the tester.
#
# It works through accessibility on background copies (open -g, never activated), with a local server whose pages
# take 1.5 s to arrive, so "while the page loads" is a known time. Each case is tried several times, because the bug
# was a race: every try must pass.
#   1. The address field is given text while the first page loads: it keeps the keyboard and the text after the page
#      has come.
#   2. An address is entered the moment the first page's title shows: it loads.
#   3. The command bar's field, opened while the first page loads, keeps the keyboard.
#   4. With nothing typed, the page still gets the keyboard at open (the guard must not leave the keyboard nowhere).
#
# Usage: [TRIES=8] Tests/SwiftUIFrontend/lad_field_keeps_keyboard.sh [build-dir]

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad-field.XXXXXX")"
TRIES="${TRIES:-8}"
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

echo "A field keeps the keyboard through the first load: regression suite"
echo "  build: $BUILD_DIR"
echo "  tries a case: $TRIES"

# ---------------------------------------------------------------------------------------------------------------------
section "0. Setup"

D="$WORK/axdriver"
if ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/AXDriver.swift" -o "$D" >"$WORK/compile.log" 2>&1; then
    fail "tools-compile" "$(grep -m3 error "$WORK/compile.log" | tr '\n' ' ')"
    exit 1
fi
"$D" $$ windows >/dev/null 2>&1
if [[ $? -eq 4 ]]; then
    fail "accessibility-permission" "the terminal running this suite needs Accessibility permission"
    exit 1
fi
pass "tools-compile"

# /slow.html arrives after 1.5 s; /fast.html at once. Each says in its title what was typed into it.
cat >"$WORK/server.py" <<'PY'
import http.server, sys, time
PAGE = b"""<!doctype html><title>%s</title><body style="margin:0"><textarea id="t" autofocus style="width:100vw;height:100vh"></textarea>
<script>const t = document.getElementById("t"), n = document.title; t.addEventListener("input", () => { document.title = n + " typed " + t.value; });</script>"""
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name = self.path.strip("/").split(".")[0] or "index"
        if name == "slow":
            time.sleep(1.5)
        body = PAGE % name.encode()
        self.send_response(200); self.send_header("Content-Type", "text/html"); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
python3 -I "$WORK/server.py" >"$WORK/port" 2>/dev/null &
SERVER_PID=$!
for _ in $(seq 1 40); do [[ -s "$WORK/port" ]] && break; sleep 0.1; done
PORT="$(head -1 "$WORK/port")"
if [[ -z "$PORT" ]]; then fail "server-starts"; exit 1; fi
B="http://127.0.0.1:$PORT"

launch() {
    P=""
    local before
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g "$APP" --args -LadybirdSkipWelcome YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO -ApplePersistenceIgnoreState YES --temporary-profile "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -z "$P" ]] && return 1
    STARTED_PIDS+=" $P"
    return 0
}
finish() {
    "$D" "$P" quit >/dev/null 2>&1 || kill -TERM "$P" 2>/dev/null
    for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || return 0; sleep 0.25; done
    kill -9 "$P" 2>/dev/null
    sleep 1
}
until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.1; done; }
has() { "$D" "$P" exists "$1" 2>/dev/null; }
title() { "$D" "$P" window-title 2>/dev/null; }
title_is() { [[ "$(title)" == "$1" ]]; }
focused() { [[ "$("$D" "$P" focused "$1" 2>/dev/null)" == yes ]]; }
text_of() { "$D" "$P" nth "$1" 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2 }'; }
# tally <name> <passes> <first failure's detail>: one result for a case tried $TRIES times.
tally() { if [[ "$2" -eq "$TRIES" ]]; then pass "$1 ($2 of $TRIES)"; else fail "$1" "passed $2 of $TRIES tries; first failure: $3"; fi; }

# ---------------------------------------------------------------------------------------------------------------------
section "1. Text given to the address field while the first page loads"

kept=0; text_kept=0; why=""; why2=""
for i in $(seq 1 "$TRIES"); do
    launch "$B/slow.html" || { why="${why:-try $i: no launch}"; continue; }
    until_ 20 has address-field
    "$D" "$P" type address-field "typed while loading" >/dev/null 2>&1
    was="$(title)"
    until_ 10 title_is slow
    sleep 1
    if focused address-field; then kept=$((kept + 1)); else why="${why:-try $i: window title when typed '$was'; after the page came, address-field focused: $("$D" "$P" focused address-field), page-view focused: $("$D" "$P" focused page-view 2>/dev/null)}"; fi
    if [[ "$(text_of address-field)" == "typed while loading" ]]; then text_kept=$((text_kept + 1)); else why2="${why2:-try $i: the field holds '$(text_of address-field)'}"; fi
    finish
done
tally "the-field-keeps-the-keyboard-when-the-page-comes" "$kept" "$why"
tally "the-field-keeps-what-was-typed" "$text_kept" "$why2"

# ---------------------------------------------------------------------------------------------------------------------
section "2. An address entered the moment the first page shows"

loaded=0; why=""
for i in $(seq 1 "$TRIES"); do
    launch "$B/fast.html" || { why="${why:-try $i: no launch}"; continue; }
    until_ 20 title_is fast
    "$D" "$P" submit address-field "$B/second.html" >/dev/null 2>&1
    if until_ 5 title_is second; then loaded=$((loaded + 1)); else why="${why:-try $i: window title '$(title)', the field holds '$(text_of address-field)', address-field focused: $("$D" "$P" focused address-field), page-view focused: $("$D" "$P" focused page-view 2>/dev/null)}"; fi
    finish
done
tally "an-address-entered-as-the-page-shows-loads" "$loaded" "$why"

# ---------------------------------------------------------------------------------------------------------------------
section "3. The command bar opened while the first page loads"

kept=0; why=""
for i in $(seq 1 "$TRIES"); do
    launch "$B/slow.html" || { why="${why:-try $i: no launch}"; continue; }
    until_ 20 has new-tab-button
    "$D" "$P" press new-tab-button >/dev/null 2>&1
    until_ 3 has command-bar-field
    "$D" "$P" type command-bar-field "typed while loading" >/dev/null 2>&1
    until_ 10 bash -c "'$D' $P read-all tab-row | grep -qx slow"
    sleep 1
    if has command-bar-field && focused command-bar-field && [[ "$(text_of command-bar-field)" == "typed while loading" ]]; then kept=$((kept + 1))
    else why="${why:-try $i: command bar $(has command-bar-field && echo open || echo closed), its field focused: $("$D" "$P" focused command-bar-field 2>/dev/null), holds '$(text_of command-bar-field)', page-view focused: $("$D" "$P" focused page-view 2>/dev/null)}"; fi
    finish
done
tally "the-command-bar-keeps-the-keyboard-when-the-page-comes" "$kept" "$why"

# ---------------------------------------------------------------------------------------------------------------------
section "4. With nothing typed, the page has the keyboard at open"

got=0; why=""
for i in $(seq 1 "$TRIES"); do
    launch "$B/fast.html" || { why="${why:-try $i: no launch}"; continue; }
    until_ 20 title_is fast
    if until_ 3 focused page-view; then got=$((got + 1)); else why="${why:-try $i: page-view focused: $("$D" "$P" focused page-view 2>/dev/null), address-field focused: $("$D" "$P" focused address-field)}"; fi
    finish
done
tally "the-page-has-the-keyboard-at-open" "$got" "$why"

# ---------------------------------------------------------------------------------------------------------------------
section "Summary"

sleep 3
new_crashes="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' ')"
if [[ -z "$new_crashes" ]]; then pass "nothing-crashed"; else fail "nothing-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_crashes"; fi
echo
echo "$PASSED passed, $FAILED failed"
if [[ $FAILED -gt 0 ]]; then
    echo "Failed:"
    for n in "${FAILED_NAMES[@]}"; do echo "  $n"; done
    exit 1
fi
