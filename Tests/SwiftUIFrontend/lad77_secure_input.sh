#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-77: while a page's password field has the keyboard in the front window, the
# system's secure event input is on (other apps' key taps see nothing), and it is off again the moment the field, the
# page, the window or the app lets go. The builder must not edit this file. If a check is wrong, message the tester.
#
# The one that matters most: it never stays on. Secure input left on stops the user's own key tools everywhere until
# the app quits, so every leave is checked, and the last check is that the session names nobody.
#
# How it is read: the session names the process that holds secure input (ioreg, kCGSSessionSecureInputPID). Nothing
# typed here is a real password; the pages are the suite's own.
#
# It is behind a switch (dc08630d60): only a copy launched with -SpinneSecurePasswordInput YES does any of it; without
# the argument a password field is typed into as before, and secure input never comes on, in front or not.
#
# Section 1 runs in the background (the copy is never in front, so secure input must never come on), with the
# argument and without.
# Sections 2 and 3 bring a test copy to the front and take the keyboard and the pointer: they need FOCUS_OK=1, given
# the user's OK. Keys and clicks are posted only while the test copy is frontmost (InputPoster refuses otherwise).
# Not checked: an input method (say Pinyin) giving way to a plain layout in the field; that would mean changing the
# user's input sources.
#
# Usage: [FOCUS_OK=1] Tests/SwiftUIFrontend/lad77_secure_input.sh [build-dir]

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
echo "LAD-77 secure input for a page's password field"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad77.XXXXXX")"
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
expect() { local name="$1" detail="$2"; shift 2; if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name" "$detail"; fi; }
section() { printf '\n== %s\n' "$1"; }

# secure_pid: the process the session says holds secure input ("" when nobody does).
secure_pid() { ioreg -l -w 0 2>/dev/null | sed -n 's/.*"kCGSSessionSecureInputPID"=\([0-9][0-9]*\).*/\1/p' | head -1; }

STARTED_PIDS=""
SERVER_PID=""
X=""
cleanup() {
    for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null; done
    # Never leave a copy of ours holding secure input.
    sleep 0.5
    local held; held="$(secure_pid)"
    if [[ -n "$held" && " $STARTED_PIDS " == *" $held "* ]]; then kill -9 "$held" 2>/dev/null; echo "  (a test copy still held secure input at the end and was killed: pid $held)"; fi
    [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    if [[ -n "${KEEP_WORK:-}" ]]; then echo "Kept $WORK"; else rm -rf "${WORK:?}"; fi
}
trap cleanup EXIT

echo "  build: $BUILD_DIR"

# ---------------------------------------------------------------------------------------------------------------------
section "0. Setup"

D="$WORK/axdriver"
X="$WORK/inputposter"
if ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/AXDriver.swift" -o "$D" >"$WORK/compile.log" 2>&1 ||
    ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/InputPoster.swift" -o "$X" >>"$WORK/compile.log" 2>&1; then
    fail "tools-compile" "$(grep -m3 error "$WORK/compile.log" | tr '\n' ' ')"
    exit 1
fi
"$D" $$ windows >/dev/null 2>&1
if [[ $? -eq 4 ]]; then
    fail "accessibility-permission" "the terminal running this suite needs Accessibility permission"
    exit 1
fi
pass "tools-compile"

# The page: fields at fixed places (CSS pixels from the page's corner), and a title that says which has the keyboard and
# how many characters it holds: "pw <field> <length>". ?auto gives the password field the keyboard by script at load.
cat >"$WORK/server.py" <<'PY'
import http.server
PW = """<!doctype html><meta charset=utf-8><title>pw none 0</title>
<style>body{margin:0} input,button,iframe{position:fixed;left:40px;width:300px;height:40px;font-size:18px;box-sizing:border-box} iframe{border:0}</style>
<input id=text style="top:40px" aria-label=Text>
<input id=pass type=password style="top:120px" aria-label=Password>
<button id=flip style="top:200px">flip</button>
<iframe id=fr src="/frame.html" style="top:280px"></iframe>
<script>
const say = () => { const a = document.activeElement; document.title = "pw " + (a && a.id ? a.id : "none") + " " + (a && a.value !== undefined ? a.value.length : 0); };
addEventListener("focusin", say); addEventListener("focusout", () => setTimeout(say, 0)); addEventListener("input", say);
const pass = document.getElementById("pass");
document.getElementById("flip").addEventListener("mousedown", e => { e.preventDefault(); pass.type = pass.type == "password" ? "text" : "password"; });
if (location.search == "?auto") pass.focus();
</script>"""
FRAME = """<!doctype html><meta charset=utf-8><style>body{margin:0} input{position:fixed;left:0;top:0;width:300px;height:40px;font-size:18px;box-sizing:border-box}</style>
<input id=fpass type=password aria-label="Frame password">
<script>const f = document.getElementById("fpass"); const say = () => { top.document.title = "pw frame " + f.value.length; };
f.addEventListener("focus", say); f.addEventListener("input", say);</script>"""
PLAIN = "<!doctype html><meta charset=utf-8><title>plain</title><p>No field here."
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0]
        body = {"/pw.html": PW, "/frame.html": FRAME, "/plain.html": PLAIN}.get(path)
        if body is None:
            self.send_response(404); self.end_headers(); return
        body = body.encode()
        self.send_response(200); self.send_header("Content-Type", "text/html; charset=utf-8"); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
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

until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.1; done; }
has() { "$D" "$P" exists "$1" 2>/dev/null; }
title() { "$D" "$P" window-title 2>/dev/null; }
title_is() { [[ "$(title)" == "$1" ]]; }
title_like() { [[ "$(title)" == $1 ]]; }
ours() { [[ "$(secure_pid)" == "$P" ]]; }
nobodys() { [[ -z "$(secure_pid)" ]]; }
# The app's own word on it (-LadybirdLogWindows YES): its last "secure input N" line.
said() { grep -o 'secure input [01]' "$WORK/app.$P.log" 2>/dev/null | tail -1; }
state() { echo "the session names '$(secure_pid)' (the copy is $P), title '$(title)', the app last said '$(said)', frontmost $("$X" frontmost 2>/dev/null)"; }
# on <check> / off <check>: secure input is the copy's within 2 s / nobody's within 1 s.
on() { expect "$1" "$(sleep 2; state)" until_ 2 ours; }
off() { expect "$1" "$(sleep 1; state)" until_ 1 nobodys; }

# start <url> [more launch arguments]: a background copy with the page; sets P.
SWITCH=(-SpinneSecurePasswordInput YES)
start() {
    local url="$1"; shift
    P=""
    local before; before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g --stderr "$WORK/app.launch.log" "$APP" --args -LadybirdSkipWelcome YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO -ApplePersistenceIgnoreState YES \
        -SpinneWindowSize 1100x700 -LadybirdLogWindows YES "$@" --temporary-profile "$url"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -n "$P" ]] || return 1
    STARTED_PIDS+=" $P"
    ln -f "$WORK/app.launch.log" "$WORK/app.$P.log" 2>/dev/null
}
quit_() { "$D" "$P" quit >/dev/null 2>&1 || kill -TERM "$P" 2>/dev/null; until_ 10 bash -c "! kill -0 $P"; }

BEFORE_ALL="$(secure_pid)"
if [[ -n "$BEFORE_ALL" ]]; then
    echo "  NOT RUN: another app holds secure input right now (pid $BEFORE_ALL: $(ps -o comm= -p "$BEFORE_ALL" 2>/dev/null)); nothing here could be read."
    exit 3
fi
pass "nobody-holds-secure-input-before"

# ---------------------------------------------------------------------------------------------------------------------
section "1. A copy that is not in front never takes it"

for leg in switched-on switched-off; do
    args=(); [[ $leg == switched-on ]] && args=("${SWITCH[@]}")
    if ! start "$B/pw.html?auto" "${args[@]}" || ! until_ 30 title_like "pw *"; then fail "$leg-the-app-shows-the-page" "title '$(title)'"; exit 1; fi
    expect "$leg-the-password-field-has-the-keyboard-by-script" "title '$(title)'" until_ 5 title_is "pw pass 0"
    taken=""
    for _ in $(seq 1 15); do [[ -n "$(secure_pid)" ]] && taken="$(secure_pid)"; sleep 0.2; done
    expect "$leg-a-background-copy-takes-no-secure-input" "the session named $taken (the copy is $P) while the copy was not in front; frontmost $("$X" frontmost 2>/dev/null)" test -z "$taken"
    expect "$leg-the-app-says-nothing-of-secure-input" "it said '$(said)'" bash -c "[[ '$(said)' != 'secure input 1' ]]"
    quit_
    expect "$leg-the-copy-quits" "still running" bash -c "! kill -0 $P"
    off "$leg-and-nobody-holds-it-after-the-quit"
done

if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo
    echo "  NOT RUN: sections 2 and 3 take over the keyboard and the pointer. Run with FOCUS_OK=1, with the user's OK."
    printf '\n%d passed, %d failed (in-front part not run)\n' "$PASSED" "$FAILED"
    [[ $FAILED -eq 0 ]]; exit $?
fi

# ---------------------------------------------------------------------------------------------------------------------
section "2. In front: on in a password field, off at every leave"

front() {
    "$X" activate "$P" >/dev/null 2>&1
    for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    return 1
}
k() { "$X" key "$P" "$@" 2>/dev/null; sleep 0.15; }
# at <left> <top>: clicks the middle of the 300x40 field whose corner is there in the page.
at() { local px py; read -r px py _ _ <<<"$("$D" "$P" frame page-view 2>/dev/null)"; "$X" click "$P" $((px + $1 + 150)) $((py + $2 + 20)) 2>/dev/null; sleep 0.3; }
in_text() { at 40 40; }
in_pass() { at 40 120; }
flip() { at 40 200; }
in_frame() { at 40 280; }
# The app in front before us, to hand the front back to in the "another app" case.
OTHER="$("$X" frontmost 2>/dev/null)"

# Without the switch, as the installed app is: a password field in front takes nothing, and typing arrives.
if start "$B/pw.html" && until_ 30 title_is "pw none 0" && front; then
    in_pass
    expect "without-the-switch-a-click-gives-the-password-field-the-keyboard" "title '$(title)'" until_ 3 title_is "pw pass 0"
    taken=""
    for _ in $(seq 1 10); do [[ -n "$(secure_pid)" ]] && taken="$(secure_pid)"; sleep 0.2; done
    expect "without-the-switch-a-password-field-takes-no-secure-input" "the session named $taken (the copy is $P)" test -z "$taken"
    "$X" type "$P" "abc" 2>/dev/null
    expect "without-the-switch-typing-arrives" "title '$(title)'" until_ 3 title_is "pw pass 3"
    quit_
else
    fail "without-the-switch-the-copy-comes-to-the-front" "title '$(title)', frontmost $("$X" frontmost)"; [[ -n "$P" ]] && quit_
fi

if ! start "$B/pw.html" "${SWITCH[@]}" || ! until_ 30 title_is "pw none 0"; then fail "the-app-shows-the-page-again" "title '$(title)'"; exit 1; fi
if ! front; then fail "the-test-copy-comes-to-the-front" "frontmost pid $("$X" frontmost), the copy is $P"; exit 1; fi
pass "the-test-copy-comes-to-the-front"
off "in-front-with-no-field-nobody-holds-it"

in_text
expect "a-click-gives-the-text-field-the-keyboard" "title '$(title)'" until_ 3 title_is "pw text 0"
off "a-text-field-takes-no-secure-input"
in_pass
expect "a-click-gives-the-password-field-the-keyboard" "title '$(title)'" until_ 3 title_is "pw pass 0"
on "a-password-field-takes-secure-input"
"$X" type "$P" "abc" 2>/dev/null
expect "typing-still-arrives-in-it" "title '$(title)'" until_ 3 title_is "pw pass 3"
on "and-it-stays-on-while-typing"
in_text
off "a-click-into-a-text-field-ends-it"
"$X" type "$P" "de" 2>/dev/null
expect "typing-arrives-in-the-text-field-after" "title '$(title)'" until_ 3 title_is "pw text 2"

in_pass; on "on-again-in-the-password-field"
k l cmd
off "command-l-ends-it"
k escape; sleep 0.5
echo "       (after Escape from the address field: $(state))"
in_pass; on "on-again-after-the-address-field"
k t cmd
expect "command-t-opens-the-command-bar" "no command-bar-field" until_ 3 has command-bar-field
off "the-command-bar-ends-it"
k escape; sleep 0.5
echo "       (after Escape from the command bar: $(state))"

in_pass; on "on-again-after-the-command-bar"
flip
expect "the-field-is-still-the-one-with-the-keyboard" "title '$(title)'" title_like "pw pass *"
off "a-field-turned-to-text-by-the-page-ends-it"
flip
on "turned-back-to-a-password-field-it-is-on-again"

in_frame
# The first click may give the frame itself the keyboard before its field: noted, then clicked again.
if until_ 2 title_like "pw fr *"; then echo "       (the first click gave the frame, not its field, the keyboard: title '$(title)')"; in_frame; fi
expect "a-frames-password-field-takes-the-keyboard" "title '$(title)'" until_ 3 title_like "pw frame *"
on "a-password-field-in-a-frame-takes-secure-input"
in_text
off "leaving-the-frames-field-ends-it"

in_pass; on "on-before-another-app-comes-forward"
if true; then
    # Finder, which is always there and harmless to bring forward (InputPoster's activate can't raise another app).
    osascript -e 'tell application "Finder" to activate' >/dev/null 2>&1
    until_ 5 bash -c "[[ \$('$X' frontmost) != $P ]]"
    off "another-app-in-front-ends-it"
    front
    echo "       (back in front: $(state))"
    in_pass; on "on-again-when-the-copy-is-back-and-the-field-clicked"
else
    echo "  NOT JUDGED another-app-in-front-ends-it: no other app was in front before the suite"
fi

"$D" "$P" submit address-field "$B/plain.html" >/dev/null 2>&1
expect "another-page-loads" "title '$(title)'" until_ 10 title_is "plain"
off "leaving-the-page-ends-it"
"$D" "$P" press tab-back >/dev/null 2>&1
until_ 10 title_like "pw *"; sleep 0.5
echo "       (back on the page: $(state))"
# Whatever the page gave the keyboard to on coming back, the two must agree.
if [[ "$(title)" == "pw pass "* ]]; then on "back-on-the-page-with-the-field-focused-it-is-on"; else off "back-on-the-page-without-the-field-it-is-off"; fi

in_pass; on "on-before-the-tab-closes"
k w cmd; sleep 0.5
off "closing-the-tab-ends-it"

# ---------------------------------------------------------------------------------------------------------------------
section "3. In front: the app going away with the field focused"

"$D" "$P" submit address-field "$B/pw.html" >/dev/null 2>&1 || { k t cmd; "$X" type "$P" "$B/pw.html" 2>/dev/null; k return; }
if until_ 10 title_is "pw none 0"; then
    front; in_pass; on "on-before-the-quit"
    quit_
    expect "the-copy-quits-with-the-field-focused" "still running" bash -c "! kill -0 $P"
    off "quitting-ends-it"
else
    fail "the-page-loads-for-the-quit" "title '$(title)'"; quit_
fi

if start "$B/pw.html" "${SWITCH[@]}" && until_ 30 title_is "pw none 0" && front; then
    in_pass; on "on-before-the-copy-is-killed"
    kill -9 "$P" 2>/dev/null
    until_ 5 bash -c "! kill -0 $P"
    off "a-killed-copy-holds-nothing"
else
    fail "the-app-starts-for-the-kill" "title '$(title)'"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "Summary"

sleep 1
expect "nobody-holds-secure-input-at-the-end" "the session names '$(secure_pid)': $(ps -o comm= -p "$(secure_pid)" 2>/dev/null)" nobodys
new_crashes="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports | grep -v '^$') | tr '\n' ' ')"
echo "       (crash reports since the start, the killed copy's own aside: ${new_crashes:-none})"
printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then printf 'Failed:\n'; printf '  %s\n' "${FAILED_NAMES[@]}"; exit 1; fi
