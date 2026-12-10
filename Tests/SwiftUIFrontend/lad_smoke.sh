#!/usr/bin/env bash
#
# TESTER-OWNED smoke suite on real sites, for a build that is about to be installed. The builder must not edit this
# file. If a check is wrong, message the tester.
#
# It needs no Accessibility permission, so it runs where the other suites can't: the app is launched in the background
# (open -g, never activated) on a fresh profile with eight real sites as tabs; the window server gives the window's
# title, the profile's session store says which tabs there are, and nothing is pressed. It checks that the first site
# loads, every tab is recorded, the app quits when told to and leaves no crash report, a second launch on the same
# profile brings the tabs and the shown tab back, and no launch comes to the front.
#
# It is not a substitute for the suites that drive the app: it presses nothing.
#
# Usage: Tests/SwiftUIFrontend/lad_smoke.sh [build-dir]

set -uo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(cd "${1:-$SOURCE_DIR/Build/release}" && pwd)"
APP="$BUILD_DIR/bin/Spinne.app"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad-smoke.XXXXXX")"
# Crash reports the app or its helpers leave while this suite runs.
crash_reports() { ls ~/Library/Logs/DiagnosticReports/ 2>/dev/null | grep -E '^(Spinne|ladybird)-' | sort; }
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
cleanup() {
    for p in $STARTED_PIDS; do kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null; done
    [[ -s "$WORK/defaults.plist" ]] && defaults import "$DEFAULTS_DOMAIN" "$WORK/defaults.plist"
    if [[ -n "${KEEP_WORK:-}" ]]; then echo "Kept $WORK"; else rm -rf "${WORK:?}"; fi
}
trap cleanup EXIT

echo "Smoke suite on real sites"
echo "  build: $BUILD_DIR"

# ---------------------------------------------------------------------------------------------------------------------
section "0. Setup"

WL="$WORK/windowlist"
if ! xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/WindowList.swift" -o "$WL" >"$WORK/compile.log" 2>&1; then
    fail "tools-compile" "$(grep -m3 error "$WORK/compile.log" | tr '\n' ' ')"
    exit 1
fi
pass "tools-compile"
if ! [[ -d "$APP" ]]; then
    fail "app-is-built" "no $APP"
    exit 1
fi
pass "app-is-built"

# The sites, in tab order: "<host as the session store has it>|<url>|<a word of the page's title>".
SITES=(
    "google.com|https://www.google.com/|Google"
    "youtube.com|https://www.youtube.com/|YouTube"
    "github.com|https://github.com/LadybirdBrowser/ladybird|GitHub"
    "wikipedia.org|https://en.wikipedia.org/wiki/Spider|Wikipedia"
    "reddit.com|https://www.reddit.com/|Reddit"
    "x.com|https://x.com/|X"
    "amazon.com|https://www.amazon.com/|Amazon"
    "ycombinator.com|https://news.ycombinator.com/|Hacker News"
)
URLS=(); for s in "${SITES[@]}"; do IFS='|' read -r _ url _ <<<"$s"; URLS+=("$url"); done

front_pid() { lsappinfo info "$(lsappinfo front 2>/dev/null)" 2>/dev/null | sed -n 's/.*pid = \([0-9][0-9]*\).*/\1/p' | head -1; }
CAME_FORWARD=""
# Starts the app in the background with the given arguments; sets P to its pid (new pids only).
launch() {
    P=""
    local before
    before="$(pgrep -f "$APP_EXE_PATTERN" | tr '\n' ' ')"
    FRONT_BEFORE="$(front_pid)"
    open -n -g --stderr "$WORK/stderr.$(date +%s).$RANDOM.log" "$APP" --args -LadybirdSkipWelcome YES -ApplePersistenceIgnoreState YES --profile-path "$PROFILE" "$@"
    for _ in $(seq 1 80); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || P="$p"; done
        [[ -n "$P" ]] && break
        sleep 0.25
    done
    [[ -z "$P" ]] && return 1
    STARTED_PIDS+=" $P"
    return 0
}
# Tells the app to end, as the system does at logout (the Quit command needs Accessibility), and waits. Returns 1 if
# it was still running 10 s later, and kills it.
quit_() {
    [[ "$(front_pid)" == "$P" && " $STARTED_PIDS " != *" $FRONT_BEFORE "* ]] && CAME_FORWARD+=" $1(pid $P)"
    kill -TERM "$P" 2>/dev/null
    for _ in $(seq 1 40); do kill -0 "$P" 2>/dev/null || return 0; sleep 0.25; done
    kill -9 "$P" 2>/dev/null
    sleep 1
    return 1
}
until_() { local deadline=$(($(date +%s) + $1)); shift; while :; do "$@" >/dev/null 2>&1 && return 0; [[ $(date +%s) -ge $deadline ]] && return 1; sleep 0.3; done; }
titles() { "$WL" "$P" 2>/dev/null | cut -f4 | grep . | paste -sd '|' -; }
titled() { "$WL" "$P" 2>/dev/null | cut -f4 | grep -q -- "$1"; }
# The session store, read from a copy (it is a WAL database that a running app holds open).
store_dump() {
    local db f
    db="$(find "$PROFILE" -name Sessions.db 2>/dev/null | head -1)"
    [[ -n "$db" ]] || return 1
    rm -rf "$WORK/store-copy"; mkdir -p "$WORK/store-copy"
    for f in "$db" "$db-wal"; do [[ -f "$f" ]] && cp "$f" "$WORK/store-copy/"; done
    sqlite3 "$WORK/store-copy/Sessions.db" .dump 2>/dev/null
}
# missing_hosts: the sites the session store has no tab for.
missing_hosts() {
    local dump host s
    dump="$(store_dump)"
    for s in "${SITES[@]}"; do host="${s%%|*}"; grep -q -- "$host" <<<"$dump" || printf '%s ' "$host"; done
}
all_recorded() { [[ -z "$(missing_hosts)" ]] && [[ -n "$(store_dump)" ]]; }
# Helper processes of the app that are still alive after it has gone.
orphans() { pgrep -f "bin/Spinne.app/Contents/MacOS/ladybird-.*$PROFILE" | paste -sd ' ' -; }

# ---------------------------------------------------------------------------------------------------------------------
section "1. Eight real sites as tabs"

if ! launch "${URLS[@]}"; then
    fail "launches"
    exit 1
fi
pass "launches"
expect "the-first-site-loads" "window titles after 60 s: $(titles) (no network?)" until_ 60 titled Google
expect "every-tab-is-recorded" "the session store has no tab for: $(missing_hosts)" until_ 60 all_recorded
sleep 10 # Let the other tabs load: a crash in a page would come now.
expect "still-running-after-the-loads" "the app has ended" kill -0 "$P"
expect "the-window-is-still-there" "window titles: $(titles)" titled Google
if quit_ first-launch; then pass "quits-when-told-to"; else fail "quits-when-told-to" "still running 10 s after SIGTERM"; fi
sleep 2
expect "leaves-no-helper-behind" "still running: $(orphans)" bash -c "[[ -z '$(orphans)' ]]"

# ---------------------------------------------------------------------------------------------------------------------
section "2. The next launch on the same profile"

if launch; then
    pass "launches-again"
    expect "the-shown-tab-comes-back" "window titles after 60 s: $(titles)" until_ 60 titled Google
    expect "every-tab-comes-back" "the session store has no tab for: $(missing_hosts)" until_ 20 all_recorded
    sleep 5
    expect "still-running-after-the-restore" "the app has ended" kill -0 "$P"
    if quit_ second-launch; then pass "quits-again"; else fail "quits-again" "still running 10 s after SIGTERM"; fi
else
    fail "launches-again"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "Summary"

expect "no-background-launch-came-to-the-front" "frontmost when told to quit:$CAME_FORWARD (opened with open -g; a click on a test window by the user does this too)" test -z "$CAME_FORWARD"
sleep 5 # ReportCrash takes a few seconds to write a report.
new_crashes="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | tr '\n' ' ')"
expect "nothing-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_crashes" test -z "$new_crashes"
echo
echo "$PASSED passed, $FAILED failed"
if [[ $FAILED -gt 0 ]]; then
    echo "Failed:"
    for n in "${FAILED_NAMES[@]}"; do echo "  $n"; done
    exit 1
fi
