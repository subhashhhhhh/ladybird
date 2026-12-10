#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-56, the password manager. The builder must not edit this file. If a check is
# wrong, message the tester.
#
# Every launch that could save uses -LadybirdTestKeychain inside its own --profile-path, so the user's login keychain is
# never written; the suite checks the login keychain's "Spinne Passwords*" items are the same before and after, reads
# the test keychain's attributes only (never a secret: no -w, -g), and greps the app's stderr for the test passwords.
# Background (fields set and buttons pressed through accessibility): the flag refused outside the profile; save,
# update, never-for-site; no offer after a failed sign-in, without a user gesture, in a frame, for unchanged values, in
# a private window; a fetch sign-in; fill only on choice; the Passwords window (search, reveal, delete, exceptions).
#
# Usage: Tests/SwiftUIFrontend/lad56_passwords.sh [build-dir]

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad56-tests.XXXXXX")"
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

echo "LAD-56 passwords suite"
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
    open -n -g --stderr "$WORK/stderr-$((++LAUNCHES)).log" "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO "$@"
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

LAUNCHES=0
KC="$PROFILE/test.keychain-db"
SERVICE="Spinne Passwords (Development)"
PW_A="lad56-secret-A1"; PW_B="lad56-secret-B2"; PW_C="lad56-secret-C3"; PW_X="lad56-secret-X9"
# Login keychain: the attributes of every "Spinne Passwords*" item (no secrets; no prompt).
login_items() { security dump-keychain "$(security default-keychain -d user | tr -d ' "')" 2>/dev/null | grep -A0 -E '"svce"<blob>="Spinne Passwords' | sort | shasum | cut -c1-16; }
LOGIN_BEFORE="$(login_items)"
# The test keychain's password is fixed, so reading its attributes never raises an unlock prompt. Never a secret: no -w, -g.
KC_PASSWORD="spinne-test-keychain"
kc_unlock() { [[ -e "$KC" ]] && security unlock-keychain -p "$KC_PASSWORD" "$KC" >/dev/null 2>&1; }
kc_has() { kc_unlock || return 1; security find-generic-password -s "$SERVICE" -a "$1" "$KC" >/dev/null 2>&1; }  # account "<origin> <user>"
kc_count() { kc_unlock || { echo 0; return; }; security dump-keychain "$KC" 2>/dev/null | grep -c '"svce"<blob>="Spinne Passwords'; }
bar() { has password-save-bar; }
bar_label() { "$D" "$P" labels password-save-bar 2>/dev/null | head -1; }
no_bar_for() { sleep "$1"; ! has password-save-bar; }
# The page's accessibility tree fills in when first asked: wait for the form's fields before setting them.
fields_ready() { until_ 10 bash -c "'$D' $P tree page-view 2>/dev/null | grep -q 'AXTextField \"Email\"'"; }
# sign_in <url> <user> <password>: loads the page, sets both fields and presses the button, as a person would.
sign_in() {
    submit "$1" >/dev/null 2>&1; sleep 1.5
    fields_ready
    "$D" "$P" tree-set page-view AXTextField Email "$2" >/dev/null 2>&1
    "$D" "$P" tree-set page-view AXTextField Password "$3" >/dev/null 2>&1 || "$D" "$P" tree-set page-view AXSecureTextField Password "$3" >/dev/null 2>&1
    "$D" "$P" tree-press page-view AXButton "Sign in" >/dev/null 2>&1
}
relaunch_kc() { relaunch "$@" -LadybirdTestKeychain "$KC"; }
bar_shut() { until_ 5 bash -c "! '$D' $P exists password-save-bar"; }
O="http://localhost:$PORT"
I4="http://127.0.0.1:$PORT"

section "1. The test keychain is refused outside the profile"

relaunch -LadybirdTestKeychain "$WORK/outside.keychain-db" || fail "app-starts"
sleep 2
expect "it-says-it-ignores-the-flag" "stderr: $(grep -i keychain "$WORK/stderr-$LAUNCHES.log" | head -2)" bash -c "grep -q 'Ignoring -LadybirdTestKeychain' '$WORK/stderr-$LAUNCHES.log'"
expect "and-makes-no-keychain-there" "found $WORK/outside.keychain-db" test ! -e "$WORK/outside.keychain-db"
quit_

section "2. Saving"

relaunch_kc "$O/login.html" || fail "app-starts-2"
wait_for 15 tab-title "Login"
expect "the-test-keychain-is-made-in-the-profile" "no $KC" until_ 5 test -e "$KC"
expect "no-offer-on-load" "password-save-bar shown" no_bar_for 1
sign_in "$O/login.html" alice@example.com "$PW_A"
expect "the-form-was-submitted" "no POST /welcome.html" until_ 10 bash -c "grep -q '^POST /welcome.html' '$WORK/requests.log'"
expect "a-sign-in-offers-to-save" "no password-save-bar" until_ 10 bar
expect "the-bar-names-the-site" "label: '$(bar_label)'" bash -c "[[ \$0 == 'Save password for localhost?' || \$0 == 'Save password for localhost:$PORT?' ]]" "$(bar_label)"
"$D" "$P" press password-save-button >/dev/null 2>&1
expect "save-closes-the-bar" "bar still there" bar_shut
expect "the-item-is-in-the-test-keychain" "items: $(kc_count)" until_ 5 kc_has "$O alice@example.com"
expect "under-the-builds-service" "items: $(kc_count)" test "$(kc_count)" == 1

section "3. No offer"

sign_in "$O/login.html" alice@example.com "$PW_A"
expect "not-for-the-same-values" "bar: '$(bar_label)'" no_bar_for 4
submit "$O/login-fail.html" >/dev/null 2>&1; sleep 1.5; fields_ready
"$D" "$P" tree-set page-view AXTextField Email bob@example.com >/dev/null 2>&1
"$D" "$P" tree-set page-view AXTextField Password "$PW_X" >/dev/null 2>&1 || "$D" "$P" tree-set page-view AXSecureTextField Password "$PW_X" >/dev/null 2>&1
"$D" "$P" tree-press page-view AXButton "Sign in" >/dev/null 2>&1
until_ 10 bash -c "grep -q '^POST /login-fail.html' '$WORK/requests.log'"
expect "not-after-a-failed-sign-in" "bar: '$(bar_label)'" no_bar_for 6
submit "$O/auto-login.html" >/dev/null 2>&1
until_ 10 bash -c "grep -q '^POST /welcome.html' <(tail -n 5 '$WORK/requests.log')"
expect "not-without-a-user-gesture" "bar: '$(bar_label)'" no_bar_for 6
submit "$I4/frame-login.html" >/dev/null 2>&1; sleep 2
"$D" "$P" tree-set page-view AXTextField Email framed@example.com >/dev/null 2>&1
"$D" "$P" tree-set page-view AXTextField Password "$PW_X" >/dev/null 2>&1 || "$D" "$P" tree-set page-view AXSecureTextField Password "$PW_X" >/dev/null 2>&1
"$D" "$P" tree-press page-view AXButton "Sign in" >/dev/null 2>&1
expect "not-in-a-frame" "bar: '$(bar_label)'" no_bar_for 6
expect "nothing-saved-from-those" "items: $(kc_count)" test "$(kc_count)" == 1

section "4. Update, a fetch sign-in, never for this site"

sign_in "$O/login.html" alice@example.com "$PW_B"
expect "a-new-password-offers-an-update" "label: '$(bar_label)'" until_ 10 bash -c "'$D' $P labels password-save-bar | grep -q '^Update password for'"
"$D" "$P" press password-save-button >/dev/null 2>&1; bar_shut
expect "still-one-item" "items: $(kc_count)" test "$(kc_count)" == 1
submit "$O/spa-login.html" >/dev/null 2>&1; sleep 1.5; fields_ready
"$D" "$P" tree-set page-view AXTextField Email carol@example.com >/dev/null 2>&1
"$D" "$P" tree-set page-view AXTextField Password "$PW_C" >/dev/null 2>&1 || "$D" "$P" tree-set page-view AXSecureTextField Password "$PW_C" >/dev/null 2>&1
"$D" "$P" tree-press page-view AXButton "Sign in" >/dev/null 2>&1
expect "a-fetch-sign-in-offers-to-save" "title '$(read_ tab-title)'; bar '$(bar_label)'" until_ 10 bar
"$D" "$P" press password-not-now-button >/dev/null 2>&1
sleep 1
expect "not-now-saves-nothing" "items: $(kc_count)" test "$(kc_count)" == 1
sign_in "$I4/login.html" dave@example.com "$PW_X"
until_ 10 bar
"$D" "$P" press password-never-button >/dev/null 2>&1; bar_shut
expect "never-is-recorded" "PasswordExceptions.json: $(cat "$(find "$PROFILE" -name PasswordExceptions.json | head -1)" 2>/dev/null)" bash -c "grep -q '127.0.0.1' \"\$(find '$PROFILE' -name PasswordExceptions.json | head -1)\""
sign_in "$I4/login.html" erin@example.com "$PW_X"
expect "and-no-offer-there-again" "bar: '$(bar_label)'" no_bar_for 5
expect "never-saves-nothing" "items: $(kc_count)" test "$(kc_count)" == 1

section "5. Filling"

mark
submit "$O/login.html" >/dev/null 2>&1; wait_for 10 tab-title "Login"; sleep 2
expect "nothing-is-filled-on-load" "input events: $(later_ | grep -c 'kind=pwinput')" bash -c "! grep -q 'kind=pwinput' <(tail -n +$((MARK + 1)) '$WORK/requests.log')"
"$D" "$P" tree-set page-view AXTextField Email "" >/dev/null 2>&1
expect "a-sign-in-field-offers-the-saved-account" "no password-fill-menu" until_ 5 has password-fill-menu
expect "named-by-its-user" "rows: $("$D" "$P" labels password-fill-row 2>/dev/null | paste -sd '|' -)" bash -c "'$D' $P labels password-fill-row | grep -q -x 'alice@example.com'"
"$D" "$P" nth password-fill-row 1 press >/dev/null 2>&1
expect "choosing-it-fills-both-fields" "events: $(later_ | grep 'kind=pwinput' | tail -3 | paste -sd ' ' -)" \
    until_ 5 bash -c "tail -n +$((MARK + 1)) '$WORK/requests.log' | grep -q 'kind=pwinput&id=user&len=17' && tail -n +$((MARK + 1)) '$WORK/requests.log' | grep -q 'kind=pwinput&id=pass&len=${#PW_B}'"
submit "$I4/frame-login.html" >/dev/null 2>&1; sleep 2
"$D" "$P" tree-set page-view AXTextField Email "" >/dev/null 2>&1
expect "no-fill-offer-in-a-frame" "password-fill-menu shown" bash -c "sleep 2; ! '$D' $P exists password-fill-menu"

section "6. A private window"

"$D" "$P" menu File "New Private Window" >/dev/null 2>&1
until_ 5 bash -c "'$D' $P window-titles | grep -q 'Private'"
PW() { AXDRIVER_WINDOW='(Private)' "$D" "$P" "$@"; }
PW submit address-field "$O/login.html" >/dev/null 2>&1; sleep 2
PW tree-set page-view AXTextField Email frank@example.com >/dev/null 2>&1
PW tree-set page-view AXTextField Password "$PW_X" >/dev/null 2>&1 || PW tree-set page-view AXSecureTextField Password "$PW_X" >/dev/null 2>&1
PW tree-press page-view AXButton "Sign in" >/dev/null 2>&1
expect "no-offer-in-a-private-window" "private bar: $(PW exists password-save-bar >/dev/null 2>&1 && echo shown || echo none)" bash -c "sleep 5; ! AXDRIVER_WINDOW='(Private)' '$D' $P exists password-save-bar"
PW close-window >/dev/null 2>&1; sleep 1

section "7. The Passwords window"

"$D" "$P" press new-tab-button >/dev/null 2>&1; until_ 3 has command-bar
"$D" "$P" type command-bar-field "passwords" >/dev/null 2>&1; sleep 0.6
n="$("$D" "$P" labels command-bar-row 2>/dev/null | grep -n -x 'Passwords…' | head -1 | cut -d: -f1)"
"$D" "$P" nth command-bar-row "${n:-99}" press >/dev/null 2>&1
expect "the-command-bar-opens-passwords" "no passwords-view; rows: $("$D" "$P" labels command-bar-row 2>/dev/null | paste -sd '|' -)" until_ 5 has passwords-view
expect "it-lists-the-saved-one" "rows: $("$D" "$P" labels password-row 2>/dev/null | paste -sd '|' -)" until_ 3 bash -c "'$D' $P labels password-row | grep -q 'alice@example.com'"
expect "the-password-is-hidden" "value: '$(read_ password-value)'" bash -c "[[ \$0 != *lad56* ]]" "$(read_ password-value)"
"$D" "$P" press password-reveal-button >/dev/null 2>&1; sleep 0.5
expect "reveal-shows-it-in-test-mode" "value: '$(read_ password-value)'" until_ 3 is "$PW_B" read_ password-value
"$D" "$P" type passwords-search-field "nobody" >/dev/null 2>&1; sleep 0.5
expect "search-filters" "rows: $("$D" "$P" labels password-row 2>/dev/null | paste -sd '|' -)" bash -c "! '$D' $P exists password-row"
"$D" "$P" type passwords-search-field "alice" >/dev/null 2>&1; sleep 0.5
expect "exceptions-are-listed" "rows: $("$D" "$P" labels password-exception-row 2>/dev/null | paste -sd '|' -)" bash -c "'$D' $P labels password-exception-row | grep -q '127.0.0.1'"
"$D" "$P" press password-exception-remove-button >/dev/null 2>&1; sleep 0.5
expect "an-exception-can-be-removed" "PasswordExceptions.json: $(cat "$(find "$PROFILE" -name PasswordExceptions.json | head -1)" 2>/dev/null)" bash -c "! grep -q '127.0.0.1' \"\$(find '$PROFILE' -name PasswordExceptions.json | head -1)\""
"$D" "$P" press password-delete-button >/dev/null 2>&1; sleep 0.5
expect "delete-asks-first" "no password-delete-confirm-button" until_ 5 has password-delete-confirm-button
"$D" "$P" press password-delete-cancel-button >/dev/null 2>&1; sleep 0.5
expect "cancel-keeps-it" "items: $(kc_count)" kc_has "$O alice@example.com"
"$D" "$P" press password-delete-button >/dev/null 2>&1
until_ 5 has password-delete-confirm-button
"$D" "$P" press password-delete-confirm-button >/dev/null 2>&1
expect "delete-removes-it-from-the-keychain" "items: $(kc_count)" until_ 5 bash -c "security unlock-keychain -p '$KC_PASSWORD' '$KC' >/dev/null 2>&1; ! security find-generic-password -s '$SERVICE' -a '$O alice@example.com' '$KC' >/dev/null 2>&1"
expect "never-crashes" "pid $P gone" kill -0 "$P"
quit_

section "8. Nothing leaks"

logged="$(cat "$WORK"/stderr-*.log 2>/dev/null | grep -o -E 'lad56-secret-[A-Z][0-9]' | sort -u | paste -sd ' ' -)"
expect "no-password-in-stderr" "stderr has: $logged" test -z "$logged"
inlog="$(grep -c 'lad56-secret' "$WORK/requests.log")"
expect "no-password-in-a-url" "requests carrying it: $inlog" test "$inlog" == 0
inprof="$(grep -r -l -a 'lad56-secret' "$PROFILE" 2>/dev/null | grep -v -F "$KC" | head -3 | tr '\n' ' ')"
expect "no-password-in-the-profile-outside-the-keychain" "found in: $inprof" test -z "$inprof"
expect "the-login-keychain-is-untouched" "Spinne Passwords items changed" is "$LOGIN_BEFORE" login_items

sleep 5 # ReportCrash takes a few seconds to write a report.
new_reports="$(comm -13 <(echo "$CRASH_REPORTS_BEFORE") <(crash_reports) | paste -sd ' ' -)"
expect "the-app-never-crashed" "new crash reports in ~/Library/Logs/DiagnosticReports: $new_reports" test -z "$new_reports"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
