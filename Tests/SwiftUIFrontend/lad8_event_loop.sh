#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-8: "Run Ladybird's event loop inside the macOS run loop".
# The builder must not edit this file or TestEventLoopStrict.mm. If a check is wrong, message the tester.
#
# It never builds the browser. It compiles only TestEventLoopStrict.mm, with the flags the build itself uses, into a
# temporary directory, and links it against the objects the builder's build produced.
#
# Usage: Tests/SwiftUIFrontend/lad8_event_loop.sh [--no-launch] [build-dir]

set -uo pipefail

LAUNCH=1
if [[ "${1:-}" == "--no-launch" ]]; then
    LAUNCH=0
    shift
fi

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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad8-tests.XXXXXX")"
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
section() { printf '\n== %s\n' "$1"; }

echo "LAD-8 acceptance suite"
echo "  build: $BUILD_DIR"

# ---------------------------------------------------------------------------------------------------------------------
section "1. The restored upstream test (builder's TestSwiftUIEventLoopImplementation)"

UPSTREAM_TEST="$BUILD_DIR/bin/TestSwiftUIEventLoopImplementation"
if [[ -x "$UPSTREAM_TEST" ]]; then
    if out="$("$UPSTREAM_TEST" 2>&1)"; then pass "upstream-test-passes"; else fail "upstream-test-passes" "$(tail -3 <<<"$out" | tr '\n' ' ')"; fi
    # The spec asks to bring back the tests upstream removed. They must match the original apart from naming.
    if git -C "$SOURCE_DIR" show 6fede798^:Tests/UI/AppKit/TestEventLoopImplementation.cpp >"$WORK/original.cpp" 2>/dev/null; then
        changed="$(diff <(sed 's/AppKit/macOS/g' "$WORK/original.cpp") "$SOURCE_DIR/Tests/UI/SwiftUI/TestEventLoopImplementation.cpp" | grep -c '^[<>]')"
        if [[ "$changed" == 0 ]]; then pass "upstream-test-restored-unweakened"; else fail "upstream-test-restored-unweakened" "$changed lines differ from upstream's original"; fi
    fi
else
    fail "upstream-test-built" "$UPSTREAM_TEST is missing; ask the builder to build TestSwiftUIEventLoopImplementation"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "2. Strict event loop tests (TestEventLoopStrict.mm)"

IMPL_OBJ="$(find "$BUILD_DIR/Tests/UI/SwiftUI" -name 'EventLoopImplementationMacOS.mm.o' | head -1)"
MAIN_OBJ="$(find "$BUILD_DIR/Tests/UI/SwiftUI" -name 'SwiftUIEventLoopTestMain.mm.o' | head -1)"
ASSERT_OBJ="$(find "$BUILD_DIR/Tests/UI/SwiftUI" -name 'AssertionHandler.cpp.o' | head -1)"
COMPILE_FLAGS="$(python3 -I - "$BUILD_DIR/compile_commands.json" <<'PY'
import json, shlex, sys
for entry in json.load(open(sys.argv[1])):
    if entry['file'].endswith('Tests/UI/SwiftUI/TestEventLoopImplementation.cpp'):
        args = shlex.split(entry['command'])[1:]
        out = []
        skip = False
        for a in args:
            if skip: skip = False; continue
            if a in ('-o', '-c'): skip = True; continue
            if a == '-Werror': continue
            out.append(a)
        print(shlex.join(out))
        break
PY
)"

if [[ -z "$IMPL_OBJ" || -z "$MAIN_OBJ" || -z "$COMPILE_FLAGS" ]]; then
    fail "strict-tests-compile" "the build has no event loop test objects; ask the builder to build TestSwiftUIEventLoopImplementation"
else
    eval "flags=($COMPILE_FLAGS)"
    if (cd "$BUILD_DIR" && /usr/bin/c++ "${flags[@]}" -fobjc-arc -c "$SOURCE_DIR/Tests/SwiftUIFrontend/TestEventLoopStrict.mm" -o "$WORK/strict.o") >"$WORK/compile.log" 2>&1 &&
        (cd "$BUILD_DIR" && /usr/bin/c++ -arch arm64 -mmacosx-version-min=14.4 "$WORK/strict.o" "$IMPL_OBJ" "$MAIN_OBJ" "$ASSERT_OBJ" \
            -Wl,-rpath,"$BUILD_DIR/lib" -Wl,-rpath,"$BUILD_DIR/vcpkg_installed/arm64-osx-dynamic/lib" \
            lib/liblagom-test.dylib lib/liblagom-threading.0.1.0.dylib lib/liblagom-core.0.1.0.dylib lib/liblagom-ak.0.1.0.dylib \
            -framework Cocoa -framework CoreFoundation -o "$WORK/TestEventLoopStrict") >>"$WORK/compile.log" 2>&1; then
        pass "strict-tests-compile"
        # A deadlock must fail the suite, not hang it.
        "$WORK/TestEventLoopStrict" >"$WORK/strict.log" 2>&1 &
        test_pid=$!
        ( sleep 180; kill -ABRT "$test_pid" 2>/dev/null ) &
        watchdog_pid=$!
        wait "$test_pid"
        status=$?
        kill "$watchdog_pid" 2>/dev/null
        [[ $status -eq 134 ]] && fail "strict-tests-finish-within-180s" "killed after 180 s: a deadlock or hang in '$(grep -o "Running test '[^']*'" "$WORK/strict.log" | tail -1)'"
        # LibTest prints "Running test 'name'." then "Completed test: 'name'" or FAIL lines.
        current=""
        declare -A failed_cases=()
        while IFS= read -r line; do
            if [[ "$line" =~ Running\ test\ \'([^\']+)\' ]]; then current="${BASH_REMATCH[1]}"; fi
            if [[ "$line" == *FAIL* && -n "$current" ]]; then failed_cases["$current"]+="${line#*FAIL: } "; fi
        done <"$WORK/strict.log"
        for name in $(grep -o "Running test '[^']*'" "$WORK/strict.log" | sed "s/Running test '//; s/'//"); do
            if [[ -n "${failed_cases[$name]:-}" ]]; then fail "loop:$name" "${failed_cases[$name]}"; else pass "loop:$name"; fi
        done
        if [[ $status -ne 0 && ${#failed_cases[@]} -eq 0 ]]; then
            fail "strict-tests-exit-status" "exited $status: $(tail -5 "$WORK/strict.log" | tr '\n' ' ')"
        fi
        expected="$(grep -c '^TEST_CASE(' "$SOURCE_DIR/Tests/SwiftUIFrontend/TestEventLoopStrict.mm")"
        ran="$(grep -c "Running test '" "$WORK/strict.log")"
        if [[ "$ran" == "$expected" ]]; then pass "all-$expected-strict-tests-ran"; else fail "all-$expected-strict-tests-ran" "only $ran ran (crash?): $(tail -3 "$WORK/strict.log" | tr '\n' ' ')"; fi
    else
        fail "strict-tests-compile" "$(grep -m3 'error' "$WORK/compile.log" | tr '\n' ' ')"
    fi
fi

# ---------------------------------------------------------------------------------------------------------------------
section "3. The engine heartbeat in the running app"

APP="$BUILD_DIR/bin/Spinne.app"
# pid -> tick count, read from the accessibility tree with AXDriver (which also finds windows on another Space).
xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/AXDriver.swift" -o "$WORK/axdriver" >/dev/null 2>&1
read_heartbeat() {
    [[ -x "$WORK/axdriver" ]] || return 0
    "$WORK/axdriver" "$1" read engine-heartbeat 2>/dev/null | grep -oE 'Engine event loop: [0-9]+ ticks' | grep -oE '[0-9]+'
}

if [[ $LAUNCH == 1 ]]; then
    if pgrep -f "bin/Spinne.app/Contents/MacOS/Spinne" >/dev/null; then
        fail "heartbeat-app-launch" "the app is already running; quit it and rerun"
    else
        # The engine status panel, with the heartbeat, only shows with this argument.
        # -n and a profile of its own: never the user's Spinne or its default profile.
        open -n -g "$APP" --args -LadybirdSkipWelcome YES -LadybirdShowEngineStatus YES -LadybirdCompactMode NO -LadybirdSidebarOnRight NO --profile-path "$WORK/heartbeat-profile"
        pid=""
        for _ in $(seq 1 45); do pid="$(pgrep -f "bin/Spinne.app/Contents/MacOS/Spinne" | head -1)"; [[ -n "$pid" ]] && break; sleep 1; done
        if [[ -z "$pid" ]]; then
            fail "heartbeat-app-launch" "the app never started"
        else
            sleep 3
            first="$(read_heartbeat "$pid")"
            if [[ -n "$first" ]]; then
                pass "heartbeat-readable"
                sleep 5
                second="$(read_heartbeat "$pid")"
                delta=$((second - first))
                if (( delta >= 4 && delta <= 6 )); then pass "heartbeat-ticks-once-a-second"; else fail "heartbeat-ticks-once-a-second" "went from $first to $second in 5 s"; fi
            else
                # Without Accessibility permission, capture the app's own window (and nothing else) twice, 5 s apart,
                # for a person or the tester to read. `screencapture -l` takes only that window's pixels.
                xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/WindowProbe.swift" -o "$WORK/window-probe" >/dev/null 2>&1
                wid="$("$WORK/window-probe" "$pid" | awk 'NR==1{print $3}')"
                shots="${LAD8_ARTIFACTS:-${TMPDIR:-/tmp}}"
                if [[ -n "$wid" ]] && screencapture -x -o -l"$wid" "$shots/lad8-heartbeat-1.png" && sleep 5 &&
                    screencapture -x -o -l"$wid" "$shots/lad8-heartbeat-2.png"; then
                    echo "  MANUAL heartbeat-ticks-once-a-second: read 'Engine event loop: N ticks' in"
                    echo "         $shots/lad8-heartbeat-1.png and $shots/lad8-heartbeat-2.png; N must rise by 4-6"
                else
                    fail "heartbeat-readable" "no Accessibility permission, and the app's window could not be captured"
                fi
            fi
            "$WORK/axdriver" "$pid" quit >/dev/null 2>&1  # by pid: the user's own Spinne shares the bundle id
            for _ in $(seq 1 15); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
            if kill -0 "$pid" 2>/dev/null; then fail "heartbeat-app-quits" "still running after Quit"; kill "$pid"; else pass "heartbeat-app-quits"; fi
        fi
    fi
else
    echo "  (skipped: --no-launch)"
fi

# ---------------------------------------------------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
