#!/usr/bin/env bash
#
# TESTER-OWNED regression suite for the user's report of 2026-12-10: "search suggestions is just not that good in our
# browser". Typing "chiara flow" listed eight Google searches and none of the pages from their history titled
# "Google Flow – chiara"; "flow" gave pages and searches taking turns under five headings; a bookmark matched by its
# address showed nothing of that address. The builder must not edit this file. If a check is wrong, message the tester.
#
# Background copies (open -g), driven through accessibility. One tab visits pages on a local server whose titles and
# paths are shaped like the user's, ends on another page, and then the command bar is asked:
#   1. Words in any order find a page: "chiara flow" and "flow chiara" both list "Google Flow – chiara".
#   2. One word: the pages come together, before the suggested searches, with no headings between.
#   3. A page found by a word of its address shows that address, without "http://".
#   4. The list follows the text: after one query is replaced by another, no row of the first is left.
#   5. The same when the bar is opened again: no text's rows are dropped, an emptied field drops them, and a text typed
#      again gets its rows.
#
# Usage: Tests/SwiftUIFrontend/lad67_page_matches.sh [build-dir]

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad67.XXXXXX")"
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

echo "The command bar finds pages by their words: regression suite"
echo "  build: $BUILD_DIR"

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
# The bar's and the field's own log lines are kept: a list left on the old text (seen once in 48 tries on 2026-12-12)
# is explained by them ("text changed: N, set by the app M, query Q").
open -n -g --stderr "$WORK/app.log" "$APP" --args -LadybirdSkipWelcome YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO -ApplePersistenceIgnoreState YES -SpinneWindowSize 1200x800 \
    -LadybirdLogCommandBar YES -LadybirdLogAddressField YES --temporary-profile "$B/project/1f2e3d4c"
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
section "1. Words in any order find a page"

for q in "chiara flow" "flow chiara" "CHIARA google"; do
    ask "$q"
    n="${q// /-}"
    if bar_rows | grep -q -F "|$CHIARA|"; then pass "$n-lists-the-page"; else fail "$n-lists-the-page" "rows for '$q': $(shown)"; fi
    if bar_rows | grep -q -F "|Google Flow - bia, chiara, kids, gaia|"; then pass "$n-lists-the-other-page-with-both-words"; else fail "$n-lists-the-other-page-with-both-words" "rows for '$q': $(shown)"; fi
    if bar_rows | grep -q -E '\|(Taylor Swift|Kilo page|Something else)\|'; then fail "$n-lists-no-page-without-the-words" "rows for '$q': $(shown)"; else pass "$n-lists-no-page-without-the-words"; fi
done
# Four pages of the one site have both words: all four are listed (it was two a site, which hid the rest).
ask "chiara flow"
site_pages="$(bar_rows | grep -c -F "127.0.0.1:$PORT/project/")"
if [[ "$site_pages" -eq 4 ]]; then pass "several-words-list-four-pages-of-one-site"; else fail "several-words-list-four-pages-of-one-site" "$site_pages rows of 127.0.0.1:$PORT/project/; rows: $(shown)"; fi
# A word no page has, with one they have: nothing from the history.
ask "chiara zebra"
if bar_rows | grep -q -F "chiara, kids" || bar_rows | grep -q -F "|$CHIARA|"; then fail "every-word-must-be-there" "rows for 'chiara zebra': $(shown)"; else pass "every-word-must-be-there"; fi

# ---------------------------------------------------------------------------------------------------------------------
section "2. One word: the pages together, then the searches, no headings"

ask "flow"
k="$(kinds)"
pages="$(bar_rows | grep -c -E '^(history|bookmark|address)\|')"
# One word: at most two pages of a site, so the other site's page is not pushed out.
site_pages="$(bar_rows | grep -c -F "127.0.0.1:$PORT/project/")"
if [[ "$site_pages" -eq 2 ]] && bar_rows | grep -q -F '|Taylor Swift|'; then pass "flow-lists-two-pages-of-the-site-and-the-other-sites"; else fail "flow-lists-two-pages-of-the-site-and-the-other-sites" "$site_pages rows of 127.0.0.1:$PORT/project/; rows: $(shown)"; fi
# After the rows at the top, pages come in one run before the first suggested search that follows a page; a page may
# follow the searches only as the pages left over (more than four).
if [[ "$k" =~ ^[sto]*p+s*p*$ ]] && { [[ ! "$k" =~ sp+$ ]] || [[ "$pages" -gt 4 ]]; }; then pass "pages-and-searches-do-not-take-turns"; else fail "pages-and-searches-do-not-take-turns" "kinds in order (p page, s search, t tab, o other): $k; rows: $(shown)"; fi
sections="$("$D" "$P" count command-bar-section 2>/dev/null)"
if [[ "${sections:-0}" -eq 0 ]]; then pass "typed-text-has-no-headings"; else fail "typed-text-has-no-headings" "$sections headings: $("$D" "$P" labels command-bar-section 2>/dev/null | paste -sd ';' -)"; fi

# ---------------------------------------------------------------------------------------------------------------------
section "3. A page found by its address shows the address"

row="$(bar_rows | grep -F '|Taylor Swift|' | head -1)"
if [[ -n "$row" ]]; then pass "flow-finds-the-page-by-its-address"; else fail "flow-finds-the-page-by-its-address" "rows for 'flow': $(shown)"; fi
if [[ "$row" == *"localhost:$PORT/flow/ts"* ]]; then pass "its-row-shows-the-address"; else fail "its-row-shows-the-address" "the row: $row"; fi
if [[ "$row" == *"http://"* ]]; then fail "without-the-scheme" "the row: $row"; else pass "without-the-scheme"; fi

# ---------------------------------------------------------------------------------------------------------------------
section "4. The list follows the text"

# One value change after another, as a paste over typed text is. Twelve times, since it failed about one time in three.
stale=0; first_stale=""
for i in $(seq 1 12); do
    "$D" "$P" type command-bar-field "kilo" >/dev/null 2>&1
    until_ 4 bash -c "'$D' $P labels command-bar-row | grep -qx 'Kilo page'"
    sleep 2.5
    "$D" "$P" type command-bar-field "taylor" >/dev/null 2>&1
    ok=no
    for _ in $(seq 1 15); do
        sleep 0.2
        r="$("$D" "$P" labels command-bar-row 2>/dev/null)"
        if grep -qx 'Taylor Swift' <<<"$r" && ! grep -qi 'kilo' <<<"$r"; then ok=yes; break; fi
    done
    if [[ $ok == no ]]; then
        stale=$((stale + 1)); first_stale="${first_stale:-try $i: field '$(bar_field)', rows 3 s later: $(shown)}"
        # The app's log up to here, kept outside the work folder (the lines of the last seconds are the failing try's).
        kept_log="${TMPDIR:-/tmp}/lad67-stale-$(date +%Y%m%d-%H%M%S)-try$i.log"
        tail -n 400 "$WORK/app.log" >"$kept_log" 2>/dev/null && echo "       the app's log of the stale try is kept: $kept_log"
    fi
done
if [[ $stale -eq 0 ]]; then pass "the-rows-are-the-new-texts-every-time (12 of 12)"; else fail "the-rows-are-the-new-texts-every-time" "the old text's rows stayed in $stale of 12 tries; $first_stale"; fi

# ---------------------------------------------------------------------------------------------------------------------
section "5. The list follows the text when the bar is opened again"

# The bug of 2026-12-10: the bar dropped any change to the text it had last put in the field itself (an emptied field
# at its first opening, a restored draft at the next), so the rows stayed one text behind: the last text of every
# second opening here, and the rows of "zebra" under a field emptied again.
# close_bar: the bar's accessibility escape, which runs what the Escape key runs (it saves the text as the draft).
close_bar() { "$D" "$P" nth command-bar 1 act Cancel >/dev/null 2>&1; until_ 5 bash -c "! '$D' $P exists command-bar"; }
if "$D" "$P" nth command-bar 1 actions 2>/dev/null | grep -q -i cancel; then pass "the-bar-offers-escape-to-accessibility"; else fail "the-bar-offers-escape-to-accessibility" "actions of command-bar: $("$D" "$P" nth command-bar 1 actions 2>/dev/null | paste -sd ',' -)"; fi
typed_row() { bar_rows | grep -q -F "search|$1|"; }
"$D" "$P" type command-bar-field "" >/dev/null 2>&1; sleep 0.5; close_bar; sleep 1
lost=0; first_lost=""
for opening in 1 2 3 4; do
    "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 5 has command-bar-field
    sleep 0.8
    for t in ze zeb zebra "zebra qu"; do
        "$D" "$P" type command-bar-field "$t" >/dev/null 2>&1
        if ! until_ 3 typed_row "$t"; then lost=$((lost + 1)); first_lost="${first_lost:-opening $opening, '$t': field '$(bar_field)', rows: $(shown)}"; fi
    done
    "$D" "$P" type command-bar-field "" >/dev/null 2>&1; sleep 0.5; close_bar; sleep 1
done
if [[ $lost -eq 0 ]]; then pass "every-text-of-four-openings-gets-its-rows (16 of 16)"; else fail "every-text-of-four-openings-gets-its-rows" "$lost of 16 texts kept the rows of the text before; first: $first_lost"; fi

"$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 5 has command-bar-field
sleep 0.8
"$D" "$P" type command-bar-field "zebra" >/dev/null 2>&1
until_ 3 typed_row zebra
"$D" "$P" type command-bar-field "" >/dev/null 2>&1
sleep 1.5
if bar_rows | grep -q -i 'zebra'; then fail "an-emptied-field-drops-the-texts-rows" "field '$(bar_field)', rows: $(shown)"; else pass "an-emptied-field-drops-the-texts-rows"; fi
# A draft: text left in the bar comes back when it is opened again; typing on from a shorter text to the same text
# gets that text's rows.
"$D" "$P" type command-bar-field "taylor" >/dev/null 2>&1; until_ 3 typed_row taylor
close_bar; sleep 1
"$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 5 has command-bar-field
sleep 0.8
draft="$(bar_field)"
# The draft's rows are there with it, before anything more is typed (they were not: the field's focus cancelled the
# query the bar had just made for the draft).
if [[ "$draft" == taylor ]]; then pass "the-bar-comes-back-with-its-text"; else fail "the-bar-comes-back-with-its-text" "the field holds '$draft', wanted 'taylor'"; fi
missing=0; first_missing=""
for again in 1 2 3 4 5 6; do
    if ! { until_ 3 typed_row taylor && bar_rows | grep -q -F '|Taylor Swift|'; }; then missing=$((missing + 1)); first_missing="${first_missing:-opening $again: field '$(bar_field)', rows 3 s after the bar opened: $(shown)}"; fi
    [[ $again -eq 6 ]] && break
    close_bar; sleep 1
    "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 5 has command-bar-field
    sleep 0.8
done
if [[ $missing -eq 0 ]]; then pass "and-with-that-texts-rows (6 of 6 openings)"; else fail "and-with-that-texts-rows" "no rows for the text in $missing of 6 openings; $first_missing"; fi
"$D" "$P" type command-bar-field "tay" >/dev/null 2>&1; until_ 3 typed_row tay
"$D" "$P" type command-bar-field "taylor" >/dev/null 2>&1
if until_ 3 typed_row taylor; then pass "the-same-text-typed-again-gets-its-rows"; else fail "the-same-text-typed-again-gets-its-rows" "the bar reopened holding '$draft'; field now '$(bar_field)', rows: $(shown)"; fi

# The same with a text that an open tab matches ("Something else" is the tab): the builder's case, where the bar came
# back with the tab rows alone, no search row and no page.
"$D" "$P" type command-bar-field "something" >/dev/null 2>&1
until_ 3 typed_row something
sleep 1
with_tab="$(bar_rows | grep -c '^tab|Something else|')"
again_history="$(bar_rows | grep -c '^history|Something else|')"
rows_something="$(shown)"
missing=0; first_missing=""
for again in 1 2 3 4; do
    close_bar; sleep 1
    "$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 5 has command-bar-field
    sleep 2
    if ! typed_row something; then missing=$((missing + 1)); first_missing="${first_missing:-opening $again: field '$(bar_field)', rows 2 s after the bar opened: $(shown)}"; fi
done
if [[ "$with_tab" -ge 1 ]]; then pass "a-text-an-open-tab-matches-lists-the-tab"; else fail "a-text-an-open-tab-matches-lists-the-tab" "rows for 'something': $(shown)"; fi
# The open page is in the history too: it is listed once, as the tab.
if [[ "$again_history" -eq 0 ]]; then pass "an-open-page-is-listed-once"; else fail "an-open-page-is-listed-once" "rows for 'something': $rows_something"; fi
if [[ $missing -eq 0 ]]; then pass "the-bar-comes-back-with-that-texts-rows-too (4 of 4 openings)"; else fail "the-bar-comes-back-with-that-texts-rows-too" "the search row was missing in $missing of 4 openings; $first_missing"; fi
"$D" "$P" type command-bar-field "" >/dev/null 2>&1; sleep 0.5
# With its tab closed the page is history again, and is listed as that.
close_bar; sleep 0.5
"$D" "$P" press tab-close-button >/dev/null 2>&1
until_ 5 bash -c "[[ \$('$D' $P count tab-row) == 0 ]]"
"$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 5 has command-bar-field
sleep 0.8
ask "something"
if bar_rows | grep -q '^history|Something else|' && ! bar_rows | grep -q '^tab|Something else|'; then pass "a-closed-tabs-page-is-listed-from-the-history"; else fail "a-closed-tabs-page-is-listed-from-the-history" "tab rows left: $("$D" "$P" count tab-row 2>/dev/null); rows for 'something': $(shown)"; fi
"$D" "$P" type command-bar-field "" >/dev/null 2>&1; sleep 0.5

"$D" "$P" quit >/dev/null 2>&1
for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || break; sleep 0.25; done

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
