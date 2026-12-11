#!/usr/bin/env bash
#
# TESTER-OWNED suite for a profile made by an older build, written for the upstream merge of 2026-12-12 (673 commits),
# which adds a column to the History table (favicon_root_site, a new schema step) and changes how bookmarks carry
# their icons. The user's own profile meets such a step once, at the first launch of the new build, and it can't be
# taken back: so the step is proven here first, on a profile laid out as the build of 2026-12-11 left one.
# The builder must not edit this file. If a check is wrong, message the tester.
#
# Background copies (open -g), driven through accessibility. The profile is made by hand: data/History.db with the
# tables, indexes and SchemaVersions rows (Favicons 1, History 4) of that build and three visited pages of a local
# server, and config/Bookmarks.json (version 2) with one bookmark. Then:
#   1. The build opens it: the app starts, the history's rows are all there with their titles, counts and times, and
#      the History table is at the build's own layout.
#   2. The history is used: the command bar finds the old pages, and a new visit to one is counted.
#   3. The bookmark is still there.
#   4. A second launch is clean and nothing is lost.
#
# Usage: Tests/SwiftUIFrontend/lad_older_profile.sh [build-dir]

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad-older.XXXXXX")"
PROFILE="$WORK/profile"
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

STARTED_PIDS=""
SERVER_PID=""
cleanup() {
    for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null; done
    [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    if [[ -n "${KEEP_WORK:-}" ]]; then echo "Kept $WORK"; else rm -rf "${WORK:?}"; fi
}
trap cleanup EXIT

echo "A profile made by an older build: suite"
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

cat >"$WORK/server.py" <<'PY'
import http.server
TITLES = {"/old-one.html": "Older one", "/old-two.html": "Older two", "/old-three.html": "Older three", "/new.html": "Newer page"}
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

# The profile as the build of 2026-12-11 left one (read from a profile that build made): History at schema step 4,
# with no favicon_root_site column. Times are milliseconds; the pages were visited two days ago.
mkdir -p "$PROFILE/data" "$PROFILE/config"
T=$((($(date +%s) - 2 * 86400) * 1000))
HISTORY="$PROFILE/data/History.db"
sqlite3 "$HISTORY" <<SQL
PRAGMA journal_mode = WAL;
CREATE TABLE SchemaVersions (store TEXT PRIMARY KEY, version INTEGER NOT NULL);
CREATE TABLE Favicons (hash TEXT PRIMARY KEY, png_data BLOB NOT NULL);
CREATE TABLE History (
    url TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    visit_count INTEGER NOT NULL,
    last_visited_time INTEGER NOT NULL,
    direct_visit_count INTEGER NOT NULL DEFAULT 0,
    last_qualifying_visit_time INTEGER NOT NULL DEFAULT 0,
    last_direct_visit_time INTEGER NOT NULL DEFAULT 0,
    decayed_visit_score REAL NOT NULL DEFAULT 0,
    decayed_direct_score REAL NOT NULL DEFAULT 0,
    score_updated_at INTEGER NOT NULL DEFAULT 0,
    favicon_hash TEXT);
CREATE INDEX HistoryLastVisitedTimeIndex ON History(last_visited_time DESC);
CREATE TABLE OmniboxEngagements (
    normalized_input TEXT NOT NULL,
    destination_kind INTEGER NOT NULL,
    destination_key TEXT NOT NULL,
    destination TEXT NOT NULL,
    explicit_use_count INTEGER NOT NULL,
    default_use_count INTEGER NOT NULL,
    last_used_time INTEGER NOT NULL,
    PRIMARY KEY (normalized_input, destination_kind, destination_key));
CREATE INDEX OmniboxEngagementsByInput ON OmniboxEngagements(destination_kind, normalized_input);
INSERT INTO SchemaVersions VALUES ('Favicons', 1), ('History', 4);
INSERT INTO History VALUES ('$B/old-one.html', 'Older one', 1, $T, 0, $T, 0, 1.0, 0.0, $T, NULL);
INSERT INTO History VALUES ('$B/old-two.html', 'Older two', 5, $((T + 6000)), 3, $((T + 6000)), $((T + 6000)), 4.5, 2.5, $((T + 6000)), NULL);
INSERT INTO History VALUES ('$B/old-three.html', 'Older three', 2, $((T + 4000)), 2, $((T + 4000)), $((T + 4000)), 2.0, 2.0, $((T + 4000)), NULL);
SQL
cat >"$PROFILE/config/Bookmarks.json" <<JSON
{"version":2,"items":[{"id":"0d7c2f6e-9a41-4c57-8f0b-3b1e5a6d7c80","dateAdded":$T,"lastModified":$T,"type":"bookmark","url":"$B/old-three.html","title":"Older bookmark"}]}
JSON
# hq <sql>: a query on the profile's history, read only (the app may have it open).
hq() { sqlite3 "file:$HISTORY?mode=ro" "$1" 2>/dev/null; }
rows_now() { hq "SELECT url, title, visit_count, last_visited_time FROM History WHERE url LIKE '%/old-%' ORDER BY url"; }
ROWS_MADE="$(rows_now)"
if [[ "$(wc -l <<<"$ROWS_MADE" | tr -d ' ')" == 3 ]]; then pass "the-older-profile-is-made"; else fail "the-older-profile-is-made" "rows: $ROWS_MADE"; exit 1; fi

until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.2; done; }
has() { "$D" "$P" exists "$1" 2>/dev/null; }
title_is() { [[ "$("$D" "$P" window-title 2>/dev/null)" == "$1" ]]; }
bar_field() { "$D" "$P" nth command-bar-field 1 attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; }
# bar_rows: one line per row, "kind|label".
bar_rows() {
    local n i; n="$("$D" "$P" count command-bar-row 2>/dev/null)"; n="${n:-0}"
    paste -d '|' <(for ((i = 1; i <= n; i++)); do "$D" "$P" nth command-bar-row "$i" attrs 2>/dev/null | awk -F '\t' '$1 == "AXValue" { print $2; exit }'; done) \
        <("$D" "$P" labels command-bar-row 2>/dev/null)
}
ask() {
    local i a b
    for i in 1 2 3; do
        "$D" "$P" type command-bar-field "$1" >/dev/null 2>&1; sleep 0.6
        [[ "$(bar_field)" == "$1" ]] && break
    done
    a=""; for i in $(seq 1 8); do sleep 0.7; b="$(bar_rows)"; [[ -n "$b" && "$a" == "$b" ]] && break; a="$b"; done
}
P=""
launch() {
    P=""
    local before; before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g "$APP" --args -LadybirdSkipWelcome YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO -ApplePersistenceIgnoreState YES -SpinneWindowSize 1100x700 \
        --profile-path "$PROFILE" "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -z "$P" ]] && return 1
    STARTED_PIDS+=" $P"
}
quit_() { "$D" "$P" quit >/dev/null 2>&1; for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || return 0; sleep 0.25; done; return 1; }

# ---------------------------------------------------------------------------------------------------------------------
section "1. The build opens it"

if ! launch; then fail "the-app-starts-on-the-older-profile"; exit 1; fi
if until_ 30 has new-tab-button; then pass "the-app-starts-on-the-older-profile"; else fail "the-app-starts-on-the-older-profile" "no window with a New Tab button after 30 s; alive: $(kill -0 "$P" 2>/dev/null && echo yes || echo no)"; fi
sleep 2
expect "the-app-is-still-up" "pid $P ended" kill -0 "$P"
expect "every-row-is-kept-as-it-was" "made: $(tr '\n' ';' <<<"$ROWS_MADE") now: $(rows_now | tr '\n' ';')" test "$(rows_now)" == "$ROWS_MADE"
version_now="$(hq "SELECT version FROM SchemaVersions WHERE store = 'History'")"
expect "the-history-is-at-a-step-not-below-the-old" "History schema step '$version_now', was 4" test "${version_now:-0}" -ge 4
# The build's own layout: what a fresh profile of this build gets is what the old one must have been brought to.
FRESH="$WORK/fresh.txt"
columns() { sqlite3 "file:$1?mode=ro" "PRAGMA table_info(History)" 2>/dev/null | cut -d'|' -f2,3 | sort | paste -sd ',' -; }
quit_ || fail "the-app-quits" "still running after quit"
OLD_COLUMNS="$(columns "$HISTORY")"
OLD_VERSION="$(hq "SELECT version FROM SchemaVersions WHERE store = 'History'")"
KEEP_PROFILE="$PROFILE"; PROFILE="$WORK/fresh-profile"; mkdir -p "$PROFILE"
if launch && until_ 30 has new-tab-button; then
    sleep 2; quit_
    FRESH_COLUMNS="$(columns "$PROFILE/data/History.db")"
    FRESH_VERSION="$(sqlite3 "file:$PROFILE/data/History.db?mode=ro" "SELECT version FROM SchemaVersions WHERE store = 'History'" 2>/dev/null)"
    expect "the-older-history-has-a-fresh-profiles-columns" "older: $OLD_COLUMNS | fresh: $FRESH_COLUMNS" test -n "$FRESH_COLUMNS" -a "$OLD_COLUMNS" == "$FRESH_COLUMNS"
    expect "and-its-schema-step" "older: $OLD_VERSION, fresh: $FRESH_VERSION" test -n "$FRESH_VERSION" -a "$OLD_VERSION" == "$FRESH_VERSION"
    echo "       (History schema step $FRESH_VERSION; columns: $FRESH_COLUMNS)"
else
    fail "a-fresh-profile-starts-for-comparison"
fi
PROFILE="$KEEP_PROFILE"

# ---------------------------------------------------------------------------------------------------------------------
section "2. The history is used"

if launch && until_ 30 has new-tab-button; then
    pass "the-app-starts-again"
    "$D" "$P" press new-tab-button >/dev/null 2>&1
    if until_ 5 has command-bar-field; then
        sleep 0.8
        ask "older two"
        expect "the-command-bar-finds-an-old-page" "rows for 'older two': $(bar_rows | paste -sd ';' - | cut -c1-400)" bash -c "grep -q '^history|Older two' <<<\"\$0\"" "$(bar_rows)"
        ask "older"
        # One word lists at most two pages of a site; the bookmark's row is one of them.
        found="$(bar_rows | grep -c -E '^(history|bookmark)\|Older ')"
        expect "and-another-of-them" "page rows for 'older': $found, wanted 2; rows: $(bar_rows | paste -sd ';' - | cut -c1-400)" test "$found" -ge 2
        count0="$(hq "SELECT visit_count FROM History WHERE url = '$B/old-one.html'")"
        "$D" "$P" submit command-bar-field "$B/old-one.html" >/dev/null 2>&1
        expect "an-old-page-loads" "window '$("$D" "$P" window-title 2>/dev/null)'" until_ 15 title_is "Older one"
        expect "a-new-visit-is-counted" "visit_count $count0 then $(hq "SELECT visit_count FROM History WHERE url = '$B/old-one.html'")" until_ 6 bash -c "[[ \$(sqlite3 'file:$HISTORY?mode=ro' \"SELECT visit_count FROM History WHERE url = '$B/old-one.html'\") -eq $((count0 + 1)) ]]"
        "$D" "$P" submit address-field "$B/new.html" >/dev/null 2>&1
        until_ 15 title_is "Newer page"
        expect "a-new-page-is-recorded" "rows for new.html: $(hq "SELECT url, title FROM History WHERE url = '$B/new.html'")" until_ 6 bash -c "[[ \$(sqlite3 'file:$HISTORY?mode=ro' \"SELECT title FROM History WHERE url = '$B/new.html'\") == 'Newer page' ]]"
    else
        fail "the-command-bar-opens"
    fi

    # -----------------------------------------------------------------------------------------------------------------
    section "3. The bookmark is still there"

    bm() { python3 -I -c '
import json, sys
def walk(items):
    for i in items:
        yield i
        yield from walk(i.get("children", []) or i.get("items", []) or [])
j = json.load(open(sys.argv[1]))
print(";".join("%s|%s" % (i.get("title"), i.get("url")) for i in walk(j.get("items", [])) if i.get("type") == "bookmark"))' "$PROFILE/config/Bookmarks.json" 2>&1; }
    expect "the-bookmark-is-in-the-file" "bookmarks: $(bm | cut -c1-300)" bash -c "grep -q -F 'Older bookmark|$B/old-three.html' <<<\"\$0\"" "$(bm)"
    "$D" "$P" press new-tab-button >/dev/null 2>&1
    if until_ 5 has command-bar-field; then
        sleep 0.8
        ask "older bookmark"
        expect "the-command-bar-finds-the-bookmark" "rows for 'older bookmark': $(bar_rows | paste -sd ';' - | cut -c1-400)" bash -c "grep -q -E '^(bookmark|history)\\|Older (bookmark|three)' <<<\"\$0\"" "$(bar_rows)"
    fi
    quit_ || fail "the-app-quits-again" "still running after quit"
else
    fail "the-app-starts-again"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "4. A second launch"

# The pages' rows, and their counts apart: a tab that comes back with the session is not a visit.
kept_rows() { hq "SELECT url, title FROM History ORDER BY url"; }
old_counts() { hq "SELECT url, visit_count FROM History WHERE url LIKE '%/old-%' ORDER BY url"; }
ROWS_BEFORE="$(kept_rows)"
COUNTS_BEFORE="$(old_counts)"
NEW_COUNT_BEFORE="$(hq "SELECT visit_count FROM History WHERE url = '$B/new.html'")"
if launch && until_ 30 has new-tab-button; then
    sleep 2
    expect "the-app-is-up-on-the-second-launch" "pid $P ended" kill -0 "$P"
    expect "nothing-is-lost-over-a-launch" "before: $(tr '\n' ';' <<<"$ROWS_BEFORE") now: $(kept_rows | tr '\n' ';')" test "$(kept_rows)" == "$ROWS_BEFORE"
    expect "the-old-pages-counts-stand" "before: $(tr '\n' ';' <<<"$COUNTS_BEFORE") now: $(old_counts | tr '\n' ';')" test "$(old_counts)" == "$COUNTS_BEFORE"
    expect "the-page-shown-at-the-quit-is-not-visited-again" "new.html: visit_count $NEW_COUNT_BEFORE before the launch, $(hq "SELECT visit_count FROM History WHERE url = '$B/new.html'") after" test "$(hq "SELECT visit_count FROM History WHERE url = '$B/new.html'")" == "$NEW_COUNT_BEFORE"
    expect "four-pages-are-in-the-history" "rows: $(hq "SELECT COUNT(*) FROM History")" test "$(hq "SELECT COUNT(*) FROM History WHERE url LIKE '$B/%'")" -eq 4
    quit_
else
    fail "the-app-starts-a-third-time"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "Summary"

sleep 4 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' ')"
expect "nothing-crashed" "new crash reports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then printf 'Failed:\n'; printf '  %s\n' "${FAILED_NAMES[@]}"; exit 1; fi
