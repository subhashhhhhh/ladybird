#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-6 ("build the Qt-free UI files in place") and LAD-9 ("start the Hub and connect
# to it"). The builder must not edit this file. If a check is wrong, message the tester.
#
# It never builds. It reads Build/<preset> and launches the app in the background (open -g), so it never takes focus or
# switches Spaces. It only ever signals processes it started itself.
#
# Usage: Tests/SwiftUIFrontend/lad9_hub.sh [build-dir]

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
APP_ID="org.spinne.Spinne.Development"
APP_EXE_PATTERN="bin/Spinne.app/Contents/MacOS/Spinne"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad9-tests.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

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

# Every descendant of a pid, breadth first.
descendants() {
    local queue=("$1") out=() pid child
    while [[ ${#queue[@]} -gt 0 ]]; do
        pid="${queue[0]}"
        queue=("${queue[@]:1}")
        for child in $(pgrep -P "$pid"); do
            out+=("$child")
            queue+=("$child")
        done
    done
    echo "${out[@]:-}"
}
exe_of() { ps -o comm= -p "$1" 2>/dev/null; }
alive() { kill -0 "$1" 2>/dev/null; }
wait_gone() { # timeout-seconds pid... -> prints those still alive
    local timeout="$1"; shift
    local deadline=$(($(date +%s) + timeout)) left
    while :; do
        left=""
        for p in "$@"; do alive "$p" && left+="$p "; done
        [[ -z "$left" || $(date +%s) -ge $deadline ]] && break
        sleep 0.5
    done
    echo "$left"
}
# Starts the app in the background; sets APP_PID and HUB_PID. Extra arguments go to the app.
start_app() {
    APP_PID=""
    HUB_PID=""
    STDERR_LOG="$WORK/stderr-$RANDOM.log"
    : >"$STDERR_LOG"
    # Never the user's default profile (they browse with their own Spinne): a profile of the suite's own, unless the
    # caller names one.
    local profile=(--profile-path "$WORK/profile")
    [[ " $* " == *" --profile-path "* || " $* " == *" --temporary-profile "* ]] && profile=()
    open -n -g --stderr "$STDERR_LOG" "$APP" --args -LadybirdSkipWelcome YES "${profile[@]}" "$@"
    local before="$KNOWN_APP_PIDS"
    for _ in $(seq 1 90); do
        for p in $(pgrep -f "$APP_EXE_PATTERN"); do
            [[ " $before " == *" $p "* ]] || APP_PID="$p"
        done
        [[ -n "$APP_PID" ]] && break
        sleep 0.5
    done
    [[ -z "$APP_PID" ]] && return 1
    KNOWN_APP_PIDS+=" $APP_PID"
    for _ in $(seq 1 40); do
        for p in $(pgrep -P "$APP_PID"); do
            [[ "$(basename "$(exe_of "$p")")" == "ladybird-hub" ]] && HUB_PID="$p"
        done
        [[ -n "$HUB_PID" ]] && break
        sleep 0.5
    done
    return 0
}
# The profile a Hub's helpers were given, from their --cache-path (the helpers get it; the Hub keeps the rest).
profile_cache_of_hub() {
    local p a
    for p in $(descendants "$1"); do
        a="$(ps -ww -o args= -p "$p" 2>/dev/null)"
        if [[ "$a" =~ --cache-path[=\ ]([^ ]+(\ [^-][^ ]*)*) ]]; then echo "${BASH_REMATCH[1]}"; return; fi
    done
}
# The profile's routing identifier, from the helpers' --mach-server-name (a hash of the profile's root).
routing_id_of_hub() {
    local p a
    for p in $(descendants "$1"); do
        a="$(ps -ww -o args= -p "$p" 2>/dev/null)"
        if [[ "$a" =~ --mach-server-name[=\ ]([^ ]+)\.helper\. ]]; then echo "${BASH_REMATCH[1]}"; return; fi
    done
}
QT_APP="$BUILD_DIR/bin/Ladybird.app"
QT_EXE_PATTERN="/Ladybird.app/Contents/MacOS/ladybird( |$)"
hub_child_of() {
    local p
    for p in $(pgrep -P "$1"); do [[ "$(basename "$(exe_of "$p")")" == "ladybird-hub" ]] && echo "$p" && return; done
}
# Quits this suite's app by its pid, never by bundle id: the user's own Spinne shares the id.
xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/AXDriver.swift" -o "$WORK/axd" >/dev/null 2>&1
quit_app() { "$WORK/axd" "$APP_PID" quit >/dev/null 2>&1; }
crash_reports_since() {
    find "$HOME/Library/Logs/DiagnosticReports" -newermt "@$1" \( -iname 'ladybird*' \) 2>/dev/null | tr '\n' ' '
}
KNOWN_APP_PIDS=""

echo "LAD-6 / LAD-9 acceptance suite"
echo "  build: $BUILD_DIR"

# ---------------------------------------------------------------------------------------------------------------------
section "1. LAD-6: Qt-free UI/Qt files compiled in place, without Qt"

cd "$SOURCE_DIR"
# Our changes are what HEAD has that upstream doesn't: against upstream as last merged in, not a fixed commit, so
# that upstream's own changes brought in by a sync don't count as ours.
UPSTREAM_REF="$(git rev-parse -q --verify upstream/master || git rev-parse -q --verify origin/master || echo master)"
BASE="$(git merge-base HEAD "$UPSTREAM_REF")"
SHARED_LIB="$BUILD_DIR/lib/libladybird_swiftui_shared.a"
expect "shared-library-built" "$SHARED_LIB is missing" test -f "$SHARED_LIB"
shared_files="$(python3 -I - "$BUILD_DIR/compile_commands.json" <<'PY'
import json, sys
for e in json.load(open(sys.argv[1])):
    if 'ladybird_swiftui_shared.dir' in e.get('output', '') or 'ladybird_swiftui_shared.dir' in e['command']:
        print(e['file'])
PY
)"
count="$(grep -c . <<<"$shared_files")"
expect "shared-library-has-sources" "no compile commands for ladybird_swiftui_shared" test "$count" -gt 0
outside="$(grep -v "^$SOURCE_DIR/UI/Qt/" <<<"$shared_files" | tr '\n' ' ')"
expect "shared-sources-come-from-UI-Qt" "sources from elsewhere: $outside" test -z "$outside"
# Built in place: nothing under UI/Qt may have moved or changed.
expect "UI-Qt-untouched" "$(git diff --name-status "$BASE" -- UI/Qt | tr '\n' ' ')" test -z "$(git diff --name-status "$BASE" -- UI/Qt)"
# Without Qt: no Qt include path, framework path or define reaches these compiles.
qt_flags="$(python3 -I - "$BUILD_DIR/compile_commands.json" <<'PY'
import json, re, shlex, sys
bad = set()
for e in json.load(open(sys.argv[1])):
    if 'ladybird_swiftui_shared.dir' not in e['command']:
        continue
    for arg in shlex.split(e['command']):
        if re.search(r'(?i)qt6|/qt/|qtcore|qtgui|qtwidgets|-DQT_', arg) and not arg.endswith(('.cpp', '.mm', '.o')) and '/UI/Qt/' not in arg:
            bad.add(arg)
print(' '.join(sorted(bad)))
PY
)"
expect "shared-compiles-without-qt" "Qt flags in the shared library's compiles: $qt_flags" test -z "$qt_flags"
# Every compiled file is really free of Qt: no Qt header and no Q-class in it.
qt_in_sources=""
while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    grep -qE '#include <Q|Q_OBJECT|\bQ(String|Object|Widget|Application)\b' "$f" && qt_in_sources+="$(basename "$f") "
done <<<"$shared_files"
expect "shared-sources-are-qt-free" "these use Qt: $qt_in_sources" test -z "$qt_in_sources"
# The SwiftUI app must not link Qt through the shared library.
libs="$(otool -L "$APP/Contents/MacOS/Spinne" 2>/dev/null)"
expect "app-still-does-not-link-qt" "$(grep -o 'Qt6[A-Za-z]*' <<<"$libs" | sort -u | tr '\n' ' ')" bash -c "! grep -q Qt6 <<<\"\$0\"" "$libs"

# ---------------------------------------------------------------------------------------------------------------------
section "2. LAD-9: the app starts the Hub, and the Hub starts its helpers"

# The Qt Ladybird may be running: the SwiftUI app has its own profile (decided 2026-12-08), so section 5 runs both.
if pgrep -f "$APP_EXE_PATTERN" >/dev/null; then
    fail "precondition-app-not-running" "Spinne is already running; quit it and rerun"
    printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
    exit 1
fi

STARTED="$(date +%s)"
# AppKit's own arguments must not reach the Hub.
if ! start_app -NSDocumentRevisionsDebugMode YES -ApplePersistenceIgnoreState YES; then
    fail "app-launches" "the app never started"
else
    pass "app-launches"
    expect "hub-started-by-the-app" "no ladybird-hub child of app pid $APP_PID within 20 s" test -n "$HUB_PID"
fi

if [[ -n "${HUB_PID:-}" ]]; then
    hub_exe="$(exe_of "$HUB_PID")"
    expect "hub-runs-from-the-swiftui-bundle" "hub executable: $hub_exe" bash -c "[[ \"\$0\" == \"\$1\"/* ]]" "$hub_exe" "$APP"
    hub_args="$(ps -ww -o args= -p "$HUB_PID")"
    expect "hub-gets-ui-pid" "args: $hub_args" bash -c "grep -q -- '--ui-pid=$APP_PID\b' <<<\"\$0\"" "$hub_args"
    expect "hub-gets-ui-mach-server" "args: $hub_args" bash -c "grep -qE -- '--ui-mach-server=[^ ]+' <<<\"\$0\"" "$hub_args"
    expect "hub-gets-hex-ui-info" "args: $hub_args" bash -c "grep -qE -- '--ui-info=[0-9a-fA-F]{8,}( |$)' <<<\"\$0\"" "$hub_args"
    app_args="$(ps -ww -o args= -p "$APP_PID")"
    # Control: the app itself did get the AppKit arguments, so the next check means something.
    expect "control-app-received-appkit-arguments" "app args: $app_args" bash -c "grep -q -- '-NSDocumentRevisionsDebugMode' <<<\"\$0\"" "$app_args"
    expect "appkit-arguments-not-passed-to-hub" "args: $hub_args" bash -c "! grep -qE -- ' -(NS|Apple)[A-Za-z]+' <<<\"\$0\"" "$hub_args"

    # Done when the Hub starts its helper processes (it does so after ui_did_start).
    helpers=""
    for _ in $(seq 1 30); do
        helpers=""
        for p in $(descendants "$HUB_PID"); do helpers+="$(basename "$(exe_of "$p")") "; done
        [[ "$helpers" == *ladybird-net* && "$helpers" == *ladybird-gpu* ]] && break
        sleep 0.5
    done
    for needed in ladybird-net ladybird-gpu ladybird-reaper; do
        expect "hub-started-$needed" "the Hub's children after 15 s: $helpers" bash -c "[[ \"\$0\" == *$needed* ]]" "$helpers"
    done
    wrong_bundle=""
    for p in $(descendants "$HUB_PID"); do
        e="$(exe_of "$p")"
        [[ -z "$e" || "$e" == "$APP"/* ]] || wrong_bundle+="$e "  # empty: it ended before it could be read
    done
    expect "helpers-run-from-the-swiftui-bundle" "helpers from elsewhere: $wrong_bundle" test -z "$wrong_bundle"
    # Own profile (decided 2026-12-08): never the Qt Ladybird's default profile "developer".
    own_cache="$(profile_cache_of_hub "$HUB_PID")"
    expect "helpers-were-given-a-profile" "no --cache-path in the helpers' arguments" test -n "$own_cache"
    expect "profile-is-not-qts-developer-profile" "cache path: $own_cache" \
        bash -c "[[ -n \"\$0\" && \"\$0\" != */Profiles/developer && \"\$0\" != */Caches/Ladybird ]]" "$own_cache"

    sleep 2
    expect "app-and-hub-stay-up" "app alive: $(alive "$APP_PID" && echo yes || echo no), hub alive: $(alive "$HUB_PID" && echo yes || echo no)" \
        bash -c "kill -0 $APP_PID && kill -0 $HUB_PID"

    # The log: unhandled messages are logged once each, and nothing failed.
    unhandled="$(grep -o "No handler yet for the Hub's message [a-z_]*" "$STDERR_LOG" | awk '{print $NF}')"
    dupes="$(sort <<<"$unhandled" | uniq -d | tr '\n' ' ')"
    expect "each-unhandled-message-logged-once" "logged more than once: $dupes" test -z "${dupes// /}"
    echo "       unhandled so far: $(sort -u <<<"$unhandled" | tr '\n' ' ')"
    errors="$(grep -iE 'unable to|VERIFICATION FAILED|ASSERTION|panic|abort' "$STDERR_LOG" | head -3 | tr '\n' ' ')"
    expect "no-errors-on-stderr" "$errors" test -z "$errors"

    # Quit ends the app, the Hub and every helper.
    tree="$HUB_PID $(descendants "$HUB_PID")"
    quit_app
    left="$(wait_gone 15 "$APP_PID" $tree)"
    expect "quit-ends-app-hub-and-helpers" "still running after 15 s: $(for p in $left; do echo -n "$(basename "$(exe_of "$p")")($p) "; done)" test -z "$left"
    for p in $left; do kill -9 "$p" 2>/dev/null; done
fi

# ---------------------------------------------------------------------------------------------------------------------
section "3. LAD-9: when one side dies, the other follows"

# The Hub dies: its helpers end; the UI stays to say the engine stopped and offer Relaunch or Quit (LAD-30b).
if start_app && [[ -n "$HUB_PID" ]]; then
    sleep 3
    tree="$(descendants "$HUB_PID")"
    kill -9 "$HUB_PID"
    # Since LAD-30b the app stays to say the engine stopped ("hub-lost-alert", checked in lad30b), so only the
    # helpers must end; the app is ended here.
    left="$(wait_gone 15 $tree)"
    expect "hub-killed-helpers-end" "still running 15 s after the Hub died: $(for p in $left; do echo -n "$(basename "$(exe_of "$p")")($p) "; done)" test -z "$left"
    expect "hub-killed-the-app-stays-to-say-so" "the app (pid $APP_PID) ended with the Hub" kill -0 "$APP_PID"
    for p in $left "$APP_PID"; do kill -9 "$p" 2>/dev/null; done
else
    fail "hub-killed-setup" "could not start the app with a Hub"
fi

# The app dies: the reaper ends the Hub and every helper.
if start_app && [[ -n "$HUB_PID" ]]; then
    sleep 3
    tree="$HUB_PID $(descendants "$HUB_PID")"
    kill -9 "$APP_PID"
    left="$(wait_gone 15 $tree)"
    expect "app-killed-hub-and-helpers-end" "still running 15 s after the app died: $(for p in $left; do echo -n "$(basename "$(exe_of "$p")")($p) "; done)" test -z "$left"
    for p in $left; do kill -9 "$p" 2>/dev/null; done
else
    fail "app-killed-setup" "could not start the app with a Hub"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "4. LAD-9: a second copy of the app does not disturb the first"

if start_app && [[ -n "$HUB_PID" ]]; then
    FIRST_APP="$APP_PID"
    FIRST_HUB="$HUB_PID"
    sleep 3
    first_tree="$FIRST_HUB $(descendants "$FIRST_HUB")"
    front_before="$(lsappinfo info -only pid "$(lsappinfo front)" 2>/dev/null | grep -oE '[0-9]+')"
    if start_app; then
        SECOND_APP="$APP_PID"
        SECOND_HUB="$HUB_PID"
        # Its Hub hands the launch to the running browser and ends; the second app then ends too, as Qt's does,
        # rather than staying in the Dock with nothing to show.
        left="$(wait_gone 15 "$SECOND_APP" $SECOND_HUB)"
        expect "second-copy-hands-over-and-exits" "still running 15 s later: $left" test -z "$left"
        expect "second-copy-did-not-crash" "$(grep -m2 -iE 'VERIFY|ASSERT|crash|abort' "$STDERR_LOG" | tr '\n' ' ')" \
            bash -c "! grep -qiE 'VERIFY|ASSERT|abort' '$STDERR_LOG'"
        sleep 2
        front_after="$(lsappinfo info -only pid "$(lsappinfo front)" 2>/dev/null | grep -oE '[0-9]+')"
        # A launch in the background (open -g) stays there: the running app opens its window without coming forward.
        expect "handover-from-a-background-launch-stays-in-the-background" "frontmost pid was $front_before, now $front_after (first app $FIRST_APP)" \
            test "$front_after" != "$FIRST_APP"
        expect "first-app-unaffected" "the first app ended" alive "$FIRST_APP"
        expect "first-hub-unaffected" "the first app's Hub ended" alive "$FIRST_HUB"
        kill -TERM "$SECOND_APP" 2>/dev/null
        wait_gone 10 "$SECOND_APP" >/dev/null
    else
        fail "second-copy-launches" "the second app never started"
    fi
    kill -TERM "$FIRST_APP" 2>/dev/null
    left="$(wait_gone 15 "$FIRST_APP" $first_tree)"
    for p in $left; do kill -9 "$p" 2>/dev/null; done
else
    fail "second-copy-setup" "could not start the first app with a Hub"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "5. Own profile: the Qt Ladybird and the SwiftUI app run side by side"

# Each order matters: a Hub that finds its profile in use hands its launch to the running browser and ends.
# A Qt Ladybird that was already running is only looked at, never signalled.
check_side_by_side() { # label qt-app-pid swiftui-app-pid
    local label="$1" qt_app="$2" sw_app="$3" qt_hub sw_hub qt_cache sw_cache qt_route sw_route
    sleep 6
    qt_hub="$(hub_child_of "$qt_app")"
    sw_hub="$(hub_child_of "$sw_app")"
    expect "$label-qt-app-and-hub-stay-up" "qt app alive: $(alive "$qt_app" && echo yes || echo no), qt hub: ${qt_hub:-none}" \
        bash -c "kill -0 $qt_app && [[ -n '$qt_hub' ]] && kill -0 '${qt_hub:-0}'"
    expect "$label-swiftui-app-and-hub-stay-up" "swiftui app alive: $(alive "$sw_app" && echo yes || echo no), swiftui hub: ${sw_hub:-none}" \
        bash -c "kill -0 $sw_app && [[ -n '$sw_hub' ]] && kill -0 '${sw_hub:-0}'"
    qt_cache="$(profile_cache_of_hub "${qt_hub:-0}")"
    sw_cache="$(profile_cache_of_hub "${sw_hub:-0}")"
    expect "$label-different-profile-directories" "qt: ${qt_cache:-?}  swiftui: ${sw_cache:-?}" \
        bash -c "[[ -n \"\$0\" && -n \"\$1\" && \"\$0\" != \"\$1\" ]]" "$qt_cache" "$sw_cache"
    qt_route="$(routing_id_of_hub "${qt_hub:-0}")"
    sw_route="$(routing_id_of_hub "${sw_hub:-0}")"
    expect "$label-different-profile-routing" "qt: ${qt_route:-?}  swiftui: ${sw_route:-?}" \
        bash -c "[[ -n \"\$0\" && -n \"\$1\" && \"\$0\" != \"\$1\" ]]" "$qt_route" "$sw_route"
    # Neither Hub's helpers may be serving the other app (one net process each, from its own bundle).
    local wrong=""
    for p in $(descendants "${sw_hub:-0}"); do [[ "$(exe_of "$p")" == "$APP"/* ]] || wrong+="$(exe_of "$p") "; done
    expect "$label-swiftui-helpers-from-own-bundle" "$wrong" test -z "$wrong"
}
start_qt() {
    QT_PID=""
    local before
    before="$(pgrep -f "$QT_EXE_PATTERN" | tr '\n' ' ')"
    open -n -g "$QT_APP" --args about:blank
    for _ in $(seq 1 90); do
        for p in $(pgrep -f "$QT_EXE_PATTERN"); do [[ " $before " == *" $p "* ]] || QT_PID="$p"; done
        [[ -n "$QT_PID" ]] && break
        sleep 0.5
    done
    [[ -n "$QT_PID" ]]
}
stop_tree() { # app-pid: TERM the app, then KILL whatever of its tree is left (only for processes this suite started)
    local tree
    tree="$1 $(descendants "$1")"
    kill -TERM "$1" 2>/dev/null
    local left
    left="$(wait_gone 15 $tree)"
    for p in $left; do kill -9 "$p" 2>/dev/null; done
}

if grep -q '^LADYBIRD_ENABLE_QT:BOOL=OFF' "$BUILD_DIR/CMakeCache.txt" 2>/dev/null; then
    # LAD-19: no Qt browser in this build, so there is nothing to run beside.
    echo "  NOT RUN: this build has no Qt browser (LADYBIRD_ENABLE_QT is off)"
    if [[ -e "$QT_APP/Contents/MacOS/ladybird" ]]; then fail "no-qt-browser-is-left-in-the-build" "$QT_APP/Contents/MacOS/ladybird is still there"; else pass "no-qt-browser-is-left-in-the-build"; fi
elif [[ ! -d "$QT_APP" ]]; then
    fail "side-by-side-setup" "no Qt build at $QT_APP"
elif existing_qt="$(pgrep -f "$QT_EXE_PATTERN" | head -1)" && [[ -n "$existing_qt" ]]; then
    echo "       a Qt Ladybird is already running (pid $existing_qt); using it, without signalling it"
    if start_app && [[ -n "$HUB_PID" ]]; then
        check_side_by_side "qt-running-first" "$existing_qt" "$APP_PID"
        stop_tree "$APP_PID"
    else
        fail "qt-running-first-swiftui-starts" "the SwiftUI app or its Hub never started next to the running Qt Ladybird"
    fi
else
    # Qt first, then SwiftUI.
    if start_qt; then
        if start_app && [[ -n "$HUB_PID" ]]; then
            check_side_by_side "qt-first" "$QT_PID" "$APP_PID"
            stop_tree "$APP_PID"
        else
            fail "qt-first-swiftui-starts" "the SwiftUI app or its Hub never started next to the Qt Ladybird"
        fi
        stop_tree "$QT_PID"
    else
        fail "qt-first-setup" "the Qt Ladybird never started"
    fi
    # SwiftUI first, then Qt.
    if start_app && [[ -n "$HUB_PID" ]]; then
        sw_first="$APP_PID"
        if start_qt; then
            check_side_by_side "swiftui-first" "$QT_PID" "$sw_first"
            stop_tree "$QT_PID"
        else
            fail "swiftui-first-qt-starts" "the Qt Ladybird never started next to the SwiftUI app"
        fi
        stop_tree "$sw_first"
    else
        fail "swiftui-first-setup" "could not start the SwiftUI app with a Hub"
    fi
fi

crashes="$(crash_reports_since "$STARTED")"
expect "no-crash-reports" "new crash reports: $crashes" test -z "$crashes"

# ---------------------------------------------------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
