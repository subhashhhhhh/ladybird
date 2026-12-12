#!/usr/bin/env bash
#
# TESTER-OWNED focused suite for the command bar (LAD-67), with a person's keys and pointer. lad67_page_matches.sh
# drives the bar through accessibility in the background; this one checks what only a copy in front can show:
#   1. Text typed key by key gets its rows.
#   2. The Escape key closes the bar and keeps the text: opened again, the text is back with its rows.
#   3. A click outside the bar does the same.
#   4. Text pasted over what was typed gets the pasted text's rows.
#   5. A pointer resting where the list comes up holds no rows back, nor does one moved over the rows when the text
#      is replaced.
#   6. Return on a typed address loads it.
#   7. The Escape key closes the find bar and the Space forms.
# The builder must not edit this file. If a check is wrong, message the tester.
#
# It takes over the keyboard and the pointer and brings a test copy to the front, so it runs only with FOCUS_OK=1,
# given the user's OK. Keys and clicks are posted only while the test copy is frontmost (InputPoster refuses otherwise).
# The clipboard is saved and restored.
#
# Usage: FOCUS_OK=1 Tests/SwiftUIFrontend/lad67_bar_in_front.sh [build-dir]

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
echo "The command bar with real keys: focused suite"
if [[ "${FOCUS_OK:-}" != 1 ]]; then
    echo "  NOT RUN: this suite takes over the keyboard and the pointer. Run it with FOCUS_OK=1, with the user's OK."
    exit 2
fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad67f.XXXXXX")"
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
    [[ -s "$WORK/clipboard.saved" ]] && "$X" clipboard-restore "$WORK/clipboard.saved"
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

# Pages titled by their path, as the user's history is.
cat >"$WORK/server.py" <<'PY'
import http.server
TITLES = {
    "/project/1f2e3d4c": "Google Flow – chiara",
    "/project/9a8b7c6d": "Google Flow - bia, chiara, kids, gaia",
    "/project/5e6f7a8b": "Flow notes for chiara",
    "/project/0c1d2e3f": "Chiara's flow chart",
    "/flow/ts": "Taylor Swift",
    "/kilo/lima": "Kilo page",
    "/end": "Something else",
}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        title = TITLES.get(self.path)
        if title is None:
            self.send_response(404); self.end_headers(); return
        body = ("<!doctype html><meta charset=utf-8><title>%s</title><p>%s" % (title, title)).encode()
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
CHIARA="Google Flow – chiara"

until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.2; done; }
has() { "$D" "$P" exists "$1" 2>/dev/null; }
title_is() { [[ "$("$D" "$P" window-title 2>/dev/null)" == "$1" ]]; }
bar_field() { "$D" "$P" nth command-bar-field 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; }
# bar_rows: one line per row, "kind|label|hint".
bar_rows() {
    local n i; n="$("$D" "$P" count command-bar-row 2>/dev/null)"; n="${n:-0}"
    paste -d '|' <(for ((i = 1; i <= n; i++)); do "$D" "$P" nth command-bar-row "$i" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; done) \
        <("$D" "$P" labels command-bar-row 2>/dev/null) \
        <(for ((i = 1; i <= n; i++)); do "$D" "$P" nth command-bar-row "$i" help 2>/dev/null; done)
}
shown() { bar_rows | paste -sd ';' - | cut -c1-700; }
# ask <text>: puts the text in the bar and waits until the rows have stopped changing (two equal reads 0.7 s apart).
ask() {
    local i a b
    for i in 1 2 3; do
        "$D" "$P" type command-bar-field "$1" >/dev/null 2>&1; sleep 0.6
        [[ "$(bar_field)" == "$1" ]] && break
    done
    a=""; for i in $(seq 1 8); do sleep 0.7; b="$(bar_rows)"; [[ -n "$b" && "$a" == "$b" ]] && break; a="$b"; done
}
# kinds: the rows' kinds in order, one letter each: p for a page (history, bookmark, address), s for a search, t for
# a tab, o for anything else.
kinds() { bar_rows | cut -d'|' -f1 | sed -e 's/^history$/p/' -e 's/^bookmark$/p/' -e 's/^address$/p/' -e 's/^search$/s/' -e 's/^tab$/t/' -e 's/^[a-z-][a-z-][a-z-]*$/o/' | tr -d '\n'; }

P=""
before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
open -n -g "$APP" --args -LadybirdSkipWelcome YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO -ApplePersistenceIgnoreState YES -SpinneWindowSize 1100x700 \
    --temporary-profile "$B/project/1f2e3d4c"
for _ in $(seq 1 80); do
    for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
    [[ -n "$P" ]] && break
    sleep 0.25
done
if [[ -z "$P" ]]; then fail "the-app-starts"; exit 1; fi
STARTED_PIDS+=" $P"

# One tab visits each page in turn and ends on another, so the pages are history and not open tabs.
visited=0
until_ 30 title_is "$CHIARA" && visited=1
for path in /project/9a8b7c6d /project/5e6f7a8b /project/0c1d2e3f /flow/ts /kilo/lima /end; do
    sleep 1.2
    # The list shows at most two pages of one site, so the page to be found by its address is on another host name.
    base="$B"; [[ "$path" == /flow/ts ]] && base="http://localhost:$PORT"
    "$D" "$P" submit address-field "$base$path" >/dev/null 2>&1
    case "$path" in
    /project/9a8b7c6d) want="Google Flow - bia, chiara, kids, gaia" ;;
    /project/5e6f7a8b) want="Flow notes for chiara" ;;
    /project/0c1d2e3f) want="Chiara's flow chart" ;;
    /flow/ts) want="Taylor Swift" ;;
    /kilo/lima) want="Kilo page" ;;
    *) want="Something else" ;;
    esac
    until_ 15 title_is "$want" && visited=$((visited + 1))
done
if [[ $visited -eq 7 ]]; then pass "seven-pages-visited-in-one-tab"; else fail "seven-pages-visited-in-one-tab" "only $visited loaded; window title '$("$D" "$P" window-title 2>/dev/null)'"; fi
sleep 1.5
"$D" "$P" press new-tab-button >/dev/null 2>&1
if until_ 5 has command-bar-field; then pass "the-command-bar-opens"; else fail "the-command-bar-opens"; exit 1; fi

# ---------------------------------------------------------------------------------------------------------------------

front() {
    "$X" activate "$P" >/dev/null 2>&1
    for _ in $(seq 1 40); do [[ "$("$X" frontmost)" == "$P" ]] && return 0; "$X" activate "$P" >/dev/null 2>&1; sleep 0.25; done
    return 1
}
k() { "$X" key "$P" "$@" 2>/dev/null; sleep 0.15; }
expect() { local name="$1" detail="$2"; shift 2; if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name" "$detail"; fi; }
bar_gone() { [[ "$("$D" "$P" count command-bar 2>/dev/null)" == 0 ]]; }
rows_n() { "$D" "$P" count tab-row 2>/dev/null; }
# settle: waits until the rows have stopped changing (two equal reads 0.7 s apart).
settle() { local a="" b i; for i in $(seq 1 8); do sleep 0.7; b="$(bar_rows)"; [[ -n "$b" && "$a" == "$b" ]] && break; a="$b"; done; }
# retype <text>: selects what the field holds and types over it, key by key.
retype() { k a cmd; "$X" type "$P" "$1" 2>/dev/null; settle; }
"$X" clipboard-save "$WORK/clipboard.saved"

if ! front; then fail "the-test-copy-comes-to-the-front" "frontmost pid $("$X" frontmost), the copy is $P"; exit 1; fi
pass "the-test-copy-comes-to-the-front"

# ---------------------------------------------------------------------------------------------------------------------
section "1. Text typed key by key"

"$X" type "$P" "chiara flow" 2>/dev/null; settle
expect "typed-text-is-in-the-field" "field '$(bar_field)'" test "$(bar_field)" == "chiara flow"
expect "typed-words-find-the-page" "rows: $(shown)" bash -c "grep -q '|$CHIARA|' <<<\"\$0\"" "$(bar_rows)"

# ---------------------------------------------------------------------------------------------------------------------
section "2. The Escape key closes the bar and keeps the text"

tabs_before="$(rows_n)"
lost=""
for round in 1 2 3 4; do
    k escape
    until_ 3 bar_gone || lost+="[round $round: the bar stayed open after Escape] "
    k t cmd
    until_ 3 has command-bar-field || lost+="[round $round: ⌘T opened no bar] "
    sleep 2
    [[ "$(bar_field)" == "chiara flow" ]] || lost+="[round $round: field '$(bar_field)'] "
    grep -q "|$CHIARA|" <<<"$(bar_rows)" || lost+="[round $round: rows $(shown | cut -c1-200)] "
done
expect "escape-then-command-t-brings-the-text-and-its-rows" "$lost" test -z "$lost"
expect "no-tab-was-opened-on-the-way" "tab rows $tabs_before then $(rows_n)" test "$(rows_n)" == "$tabs_before"

# ---------------------------------------------------------------------------------------------------------------------
section "3. A click outside the bar"

read -r wx wy ww wh <<<"$("$D" "$P" window-frame 2>/dev/null)"
read -r bx by bw bh <<<"$("$D" "$P" frame command-bar 2>/dev/null)"
# A point of the page below the bar and its rows, well inside the window.
cx=$((wx + ww - 120)); cy=$((wy + wh - 60))
"$X" click "$P" "$cx" "$cy" 2>/dev/null
expect "a-click-outside-closes-the-bar" "command bars: $("$D" "$P" count command-bar 2>/dev/null); clicked $cx,$cy; bar at $bx $by $bw $bh; window $wx $wy $ww $wh" until_ 3 bar_gone
expect "the-click-opened-nothing" "tab rows $tabs_before then $(rows_n); window '$("$D" "$P" window-title 2>/dev/null)'" bash -c "[[ \$('$D' $P count tab-row) == $tabs_before && \"\$('$D' $P window-title)\" == 'Something else' ]]"
k t cmd; until_ 3 has command-bar-field; sleep 2
expect "after-the-click-the-text-is-back" "field '$(bar_field)'" test "$(bar_field)" == "chiara flow"
expect "with-its-rows" "rows: $(shown)" bash -c "grep -q '|$CHIARA|' <<<\"\$0\"" "$(bar_rows)"

# ---------------------------------------------------------------------------------------------------------------------
section "4. Text pasted over what was typed"

"$X" clipboard-set "taylor"
k a cmd; k v cmd; settle
expect "pasted-text-replaces-the-typed" "field '$(bar_field)'" test "$(bar_field)" == "taylor"
expect "pasted-text-gets-its-rows" "rows: $(shown)" bash -c "grep -q '|Taylor Swift|' <<<\"\$0\" && ! grep -q -i 'chiara' <<<\"\$0\"" "$(bar_rows)"

# ---------------------------------------------------------------------------------------------------------------------
section "5. A pointer resting where the list comes up"

read -r rx ry rw rh <<<"$("$D" "$P" nth command-bar-row 2 frame 2>/dev/null)"
if [[ -n "${rx:-}" ]]; then
    k escape; until_ 3 bar_gone
    "$X" move "$P" $((rx + rw / 2)) $((ry + rh / 2)) 2>/dev/null; sleep 0.6
    k t cmd; until_ 3 has command-bar-field; sleep 1.5
    held=""
    for text in kilo taylor kilo taylor; do
        retype "$text"
        other=Taylor; want="Kilo page"; [[ $text == taylor ]] && { other=Kilo; want="Taylor Swift"; }
        rows_now="$(bar_rows)"
        { grep -q "|$want|" <<<"$rows_now" && ! grep -q "|$other" <<<"$rows_now"; } || held+="['$text': $(paste -sd ';' - <<<"$rows_now" | cut -c1-220)] "
    done
    expect "a-resting-pointer-holds-no-rows" "$held" test -z "$held"
    # The pointer moved over a row while the list is up, and left there: a replaced text still gets its own rows.
    # (Until 2026-12-12 a hover between the edit and the omnibox's answer began a hold of the old rows under the new
    # text, and the list stayed on the old text until the pointer left: lad67's stale list, 9 of 12, when the user's
    # pointer lay over the test copy's list.)
    read -r rx ry rw rh <<<"$("$D" "$P" nth command-bar-row 2 frame 2>/dev/null)"
    mx=$((rx + rw / 2)); my=$((ry + rh / 2))
    held=""; done_texts=""
    for text in kilo taylor kilo taylor kilo taylor; do
        "$X" move "$P" $((mx - 24)) "$my" 2>/dev/null; sleep 0.15
        "$X" move "$P" $((mx + 6)) $((my + 2)) 2>/dev/null; sleep 0.15
        "$X" move "$P" "$mx" "$my" 2>/dev/null; sleep 0.3
        # Through accessibility for the first four, as lad67 does; by the keys for the last two.
        if [[ $(grep -c . <<<"${done_texts:-}") -lt 4 ]]; then "$D" "$P" type command-bar-field "$text" >/dev/null 2>&1; settle; else retype "$text"; fi
        done_texts+="$text"$'\n'
        other=Taylor; want="Kilo page"; [[ $text == taylor ]] && { other=Kilo; want="Taylor Swift"; }
        rows_now="$(bar_rows)"
        { grep -q "|$want|" <<<"$rows_now" && ! grep -q "|$other" <<<"$rows_now"; } || held+="['$text': field '$(bar_field)', rows $(paste -sd ';' - <<<"$rows_now" | cut -c1-220)] "
    done
    expect "a-pointer-moved-over-the-rows-holds-no-old-texts-rows" "$held" test -z "$held"
    "$X" move "$P" "$cx" "$cy" 2>/dev/null
else
    fail "a-resting-pointer-holds-no-rows" "no second row to rest the pointer on: $(shown)"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "6. Return on a typed address"

retype "$B/kilo/lima"
k return
expect "return-loads-the-typed-address" "window '$("$D" "$P" window-title 2>/dev/null)'" until_ 10 title_is "Kilo page"
expect "and-closes-the-bar" "command bars: $("$D" "$P" count command-bar 2>/dev/null)" until_ 3 bar_gone
# The text was used: the next opening starts empty.
k t cmd; until_ 3 has command-bar-field; sleep 1
expect "a-used-text-is-not-kept" "field '$(bar_field)'" test -z "$(bar_field)"
k escape; until_ 3 bar_gone

# ---------------------------------------------------------------------------------------------------------------------
section "7. The Escape key on the find bar and the Space forms"

k f cmd
if until_ 3 has find-bar; then
    pass "command-f-opens-the-find-bar"
    "$X" type "$P" "Kilo" 2>/dev/null; sleep 0.5
    k escape
    expect "escape-closes-the-find-bar" "find bars: $("$D" "$P" count find-bar 2>/dev/null)" until_ 3 bash -c "[[ \$('$D' $P count find-bar) == 0 ]]"
else
    fail "command-f-opens-the-find-bar" "no find-bar 3 s after ⌘F; window '$("$D" "$P" window-title 2>/dev/null)'"
fi
"$D" "$P" nth space-button 1 act "Edit Space" >/dev/null 2>&1
if until_ 3 has space-editor; then
    front; sleep 0.3; k escape
    expect "escape-closes-the-space-editor" "space editors: $("$D" "$P" count space-editor 2>/dev/null)" until_ 3 bash -c "[[ \$('$D' $P count space-editor) == 0 ]]"
else
    fail "the-space-editor-opens" "no space-editor after Edit Space"
fi
"$D" "$P" press new-space-button >/dev/null 2>&1
if until_ 3 has create-space-name-field; then
    front; sleep 0.3; k escape
    expect "escape-closes-the-new-space-form" "name fields: $("$D" "$P" count create-space-name-field 2>/dev/null)" until_ 3 bash -c "[[ \$('$D' $P count create-space-name-field) == 0 ]]"
    expect "and-makes-no-space" "spaces: $("$D" "$P" count space-button 2>/dev/null)" test "$("$D" "$P" count space-button 2>/dev/null)" == 1
else
    fail "the-new-space-form-opens" "no create-space-name-field after the New Space button"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "Summary"

"$D" "$P" quit >/dev/null 2>&1
for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || break; sleep 0.25; done
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' ')"
expect "nothing-crashed" "new crash reports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then printf 'Failed:\n'; printf '  %s\n' "${FAILED_NAMES[@]}"; exit 1; fi
