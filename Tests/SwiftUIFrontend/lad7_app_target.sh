#!/usr/bin/env bash
#
# TESTER-OWNED acceptance suite for LAD-7: "Add a UI/SwiftUI app target next to Qt".
# The builder must not edit this file, BridgeProbe.swift or WindowProbe.swift. If a check is wrong, message the tester.
#
# It never builds the browser. It checks what the builder's build left in Build/<preset>, so run it after a build.
#
# Usage: Tests/SwiftUIFrontend/lad7_app_target.sh [--no-launch] [build-dir]
#   --no-launch   skip the checks that open the apps
#   build-dir     defaults to Build/release
#
# Exit status: 0 when every check passes, 1 otherwise.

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
QT_APP="$BUILD_DIR/bin/Ladybird.app"
APP="$BUILD_DIR/bin/Spinne.app"
EXE_NAME="Spinne"
QT_BUNDLE_ID_EXPECTED="org.ladybird.Ladybird.Development"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lad7-tests.XXXXXX")"

# The helpers from Meta/CMake/ladybird_helper_processes.cmake, by their OUTPUT_NAME.
HELPERS=(ladybird-audio ladybird-camera ladybird-gpu ladybird-hub ladybird-image ladybird-media ladybird-net
    ladybird-probe ladybird-video ladybird-render ladybird-webrtc ladybird-reaper)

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
expect() { # name, detail-on-failure, command...
    local name="$1" detail="$2"
    shift 2
    if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name" "$detail"; fi
}
section() { printf '\n== %s\n' "$1"; }
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null; }

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

echo "LAD-7 acceptance suite"
echo "  source: $SOURCE_DIR"
echo "  build:  $BUILD_DIR"

# ---------------------------------------------------------------------------------------------------------------------
section "1. The bundle exists, under its own name"

if [[ ! -d "$APP" ]]; then
    fail "bundle-exists" "$APP is missing; nothing else can be checked"
    printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
    exit 1
fi
pass "bundle-exists"
expect "bundle-is-not-Ladybird.app" "the SwiftUI bundle must not reuse the Qt bundle's path" \
    test "$(basename "$APP")" != "Ladybird.app"
expect "qt-bundle-still-exists" "$QT_APP is missing" test -d "$QT_APP"
# LAD-19: with LADYBIRD_ENABLE_QT off the Qt browser is not built. bin/Ladybird.app stays as the engine's folder (the
# helpers, the resources), with no executable, Info.plist or signature of its own; the checks that compare with the Qt
# browser are then not run, and its absence is checked instead.
QT_BUILT=yes
grep -q '^LADYBIRD_ENABLE_QT:BOOL=OFF' "$BUILD_DIR/CMakeCache.txt" 2>/dev/null && QT_BUILT=no
qt_expect() { if [[ $QT_BUILT == yes ]]; then expect "$@"; else echo "  NOT RUN (no Qt browser in this build): $1"; fi; }
if [[ $QT_BUILT == no ]]; then
    expect "the-qt-browser-is-not-built" "left in $QT_APP/Contents: $(cd "$QT_APP/Contents" 2>/dev/null && ls -d MacOS/ladybird Info.plist _CodeSignature Frameworks 2>/dev/null | tr '\n' ' ')" \
        bash -c "cd '$QT_APP/Contents' && [[ -z \"\$(ls -d MacOS/ladybird Info.plist _CodeSignature Frameworks 2>/dev/null)\" ]]"
    expect "the-build-has-no-qt-steps" "build.ninja: $(grep -c 'UI/Qt/CMakeFiles/ladybird' "$BUILD_DIR/build.ninja") lines for the Qt browser, $(grep -c 'Qt6' "$BUILD_DIR/build.ninja") mentions of Qt6" \
        bash -c "! grep -q 'UI/Qt/CMakeFiles/ladybird\|Qt6' '$BUILD_DIR/build.ninja'"
    expect "vcpkg-does-not-ask-for-qt-on-macos-by-default" "vcpkg.json's default dependencies name qtbase for osx" \
        python3 -I -c "import json, sys; j = json.load(open('$SOURCE_DIR/vcpkg.json')); sys.exit(any(not isinstance(d, str) and d.get('name') == 'qtbase' and 'osx' in d.get('platform', 'osx') for d in j.get('dependencies', [])))"
fi
expect "contents-is-a-real-directory" "Contents must not be a symlink" test ! -L "$APP/Contents"
expect "macos-is-a-real-directory" "Contents/MacOS must not be a symlink" test ! -L "$APP/Contents/MacOS"
expect "executable-is-regular-file" "$APP/Contents/MacOS/$EXE_NAME is missing or a symlink" \
    bash -c "test -f '$APP/Contents/MacOS/$EXE_NAME' && test ! -L '$APP/Contents/MacOS/$EXE_NAME' && test -x '$APP/Contents/MacOS/$EXE_NAME'"
expect "executable-is-arm64-mach-o" "$(file -b "$APP/Contents/MacOS/$EXE_NAME" 2>&1)" \
    bash -c "file -b '$APP/Contents/MacOS/$EXE_NAME' | grep -q 'Mach-O 64-bit executable arm64'"

# ---------------------------------------------------------------------------------------------------------------------
section "2. Info.plist"

INFO="$APP/Contents/Info.plist"
expect "info-plist-exists" "$INFO is missing" test -f "$INFO"
expect "info-plist-is-valid" "$(plutil -lint "$INFO" 2>&1)" plutil -lint "$INFO"
expect "info-plist-fully-substituted" "Info.plist still holds an unexpanded \${...} or @...@ variable" \
    bash -c "! grep -Eq '\\\$\\{|@[A-Z_]+@' '$INFO'"
expect "info-plist-executable-matches" "CFBundleExecutable is '$(plist "$INFO" CFBundleExecutable)'" \
    test "$(plist "$INFO" CFBundleExecutable)" = "$EXE_NAME"
SWIFTUI_ID="$(plist "$INFO" CFBundleIdentifier)"
QT_ID="$(plist "$QT_APP/Contents/Info.plist" CFBundleIdentifier)"
expect "bundle-id-set" "CFBundleIdentifier is empty" test -n "$SWIFTUI_ID"
qt_expect "bundle-id-differs-from-qt" "both bundles use '$QT_ID'; they would share preferences and LaunchServices entries" \
    test "$SWIFTUI_ID" != "$QT_ID"
# The browser's name is Spinne (the user's choice, 2026-12-09): its bundle, its names, and every string macOS shows.
# The build is a separate app to macOS (its own settings, grants and passkeys); only the user's installed copy, made
# by install-spinne.sh, is org.spinne.Spinne.
expect "bundle-id-is-spinne-development" "CFBundleIdentifier is '$(plist "$INFO" CFBundleIdentifier)'" test "$(plist "$INFO" CFBundleIdentifier)" = "org.spinne.Spinne.Development"
expect "build-passkeys-are-its-own" "LadybirdPasskeyKeychainService is '$(plist "$INFO" LadybirdPasskeyKeychainService)'" test "$(plist "$INFO" LadybirdPasskeyKeychainService)" = "Spinne Passkeys (Development)"
expect "bundle-name-is-spinne" "CFBundleName is '$(plist "$INFO" CFBundleName)'" test "$(plist "$INFO" CFBundleName)" = "Spinne"
expect "display-name-is-spinne" "CFBundleDisplayName is '$(plist "$INFO" CFBundleDisplayName)'" test "$(plist "$INFO" CFBundleDisplayName)" = "Spinne"
expect "executable-is-spinne" "CFBundleExecutable is '$(plist "$INFO" CFBundleExecutable)'" test "$(plist "$INFO" CFBundleExecutable)" = "Spinne"
usage="$(plutil -convert json -o - "$INFO" 2>/dev/null | python3 -I -c 'import json, sys; j = json.load(sys.stdin); [print(k + ": " + v) for k, v in j.items() if k.endswith("UsageDescription")]')"
expect "usage-strings-say-spinne" "usage strings: $(tr '\n' ';' <<<"$usage")" bash -c "[[ -n \$0 ]] && ! grep -q Ladybird <<<\"\$0\" && grep -q Spinne <<<\"\$0\"" "$usage"
qt_expect "bundle-name-differs-from-qt" "CFBundleName is '$(plist "$INFO" CFBundleName)'" \
    test "$(plist "$INFO" CFBundleName)" != "$(plist "$QT_APP/Contents/Info.plist" CFBundleName)"
expect "package-type-is-APPL" "CFBundlePackageType is '$(plist "$INFO" CFBundlePackageType)'" \
    test "$(plist "$INFO" CFBundlePackageType)" = "APPL"
expect "minimum-system-version-set" "LSMinimumSystemVersion is '$(plist "$INFO" LSMinimumSystemVersion)'" \
    bash -c "[[ '$(plist "$INFO" LSMinimumSystemVersion)' =~ ^[0-9]+(\.[0-9]+)*$ ]]"
qt_expect "version-matches-qt" "CFBundleShortVersionString '$(plist "$INFO" CFBundleShortVersionString)' != Qt's" \
    test "$(plist "$INFO" CFBundleShortVersionString)" = "$(plist "$QT_APP/Contents/Info.plist" CFBundleShortVersionString)"
ICON="$(plist "$INFO" CFBundleIconFile)"
expect "icon-file-present" "CFBundleIconFile '$ICON' is not in Contents/Resources" \
    test -f "$APP/Contents/Resources/$ICON"

# ---------------------------------------------------------------------------------------------------------------------
section "3. Helper processes are copied into the bundle (spec: copied and code-signed)"

for helper in "${HELPERS[@]}"; do
    path="$APP/Contents/MacOS/$helper"
    qt_path="$QT_APP/Contents/MacOS/$helper"
    if [[ -L "$path" ]]; then
        fail "helper-copied-$helper" "is a symlink to $(readlink "$path"); the spec asks for a copy"
        continue
    fi
    if [[ ! -f "$path" ]]; then
        fail "helper-copied-$helper" "missing"
        continue
    fi
    pass "helper-copied-$helper"
    expect "helper-executable-$helper" "no execute bit" test -x "$path"
    # Same build as the Qt bundle's helper: a stale copy would carry an old LC_UUID.
    uuid="$(dwarfdump --uuid "$path" 2>/dev/null | awk '{print $2}')"
    qt_uuid="$(dwarfdump --uuid "$qt_path" 2>/dev/null | awk '{print $2}')"
    expect "helper-up-to-date-$helper" "UUID $uuid != freshly built $qt_uuid (stale copy)" \
        test -n "$uuid" -a "$uuid" = "$qt_uuid"
done

# ---------------------------------------------------------------------------------------------------------------------
section "4. Code signing (spec: the same way as create_ladybird_bundle)"

for helper in "${HELPERS[@]}"; do
    path="$APP/Contents/MacOS/$helper"
    qt_path="$QT_APP/Contents/MacOS/$helper"
    [[ -e "$path" ]] || continue
    expect "helper-signature-valid-$helper" "$(codesign --verify --strict "$path" 2>&1 | tail -1)" \
        codesign --verify --strict "$path"
    expect "helper-hardened-runtime-$helper" "flags: $(codesign -dv "$path" 2>&1 | grep -o 'flags=[^ ]*')" \
        bash -c "codesign -dv '$path' 2>&1 | grep -q 'flags=.*runtime'"
    ents="$(codesign -d --entitlements - --xml "$path" 2>/dev/null | plutil -convert json -o - - 2>/dev/null)"
    qt_ents="$(codesign -d --entitlements - --xml "$qt_path" 2>/dev/null | plutil -convert json -o - - 2>/dev/null)"
    expect "helper-entitlements-match-qt-$helper" "got '$ents', Qt's copy has '$qt_ents'" \
        test -n "$qt_ents" -a "$ents" = "$qt_ents"
done

# create_ladybird_bundle signs the whole bundle with LADYBIRD_ENTITLEMENTS_FILE. The Qt bundle passes a plain verify
# (its Contents/lib link keeps --deep --strict from passing), so that is the bar for the SwiftUI bundle too.
if [[ $QT_BUILT == no ]]; then
    expect "bundle-signature-valid" "$(codesign --verify "$APP" 2>&1 | head -2 | tr '\n' ' ')" codesign --verify "$APP"
elif codesign --verify "$QT_APP" >/dev/null 2>&1; then
    pass "control-qt-bundle-verifies"
    expect "bundle-signature-valid" "$(codesign --verify "$APP" 2>&1 | head -2 | tr '\n' ' ')" codesign --verify "$APP"
else
    fail "control-qt-bundle-verifies" "$(codesign --verify "$QT_APP" 2>&1 | head -2 | tr '\n' ' ') -- rerun after a full build"
fi
expect "bundle-info-plist-bound" "Info.plist is not bound to the signature: the bundle was never signed as a bundle" \
    bash -c "codesign -dv '$APP' 2>&1 | grep -q 'Info.plist entries='"
main_ents="$(codesign -d --entitlements - --xml "$APP/Contents/MacOS/$EXE_NAME" 2>/dev/null | plutil -convert json -o - - 2>/dev/null)"
qt_main_ents="$(codesign -d --entitlements - --xml "$QT_APP/Contents/MacOS/ladybird" 2>/dev/null | plutil -convert json -o - - 2>/dev/null)"
qt_expect "main-entitlements-match-qt" "got '${main_ents:-none}', Qt's ladybird has '$qt_main_ents'" \
    test -n "$qt_main_ents" -a "$main_ents" = "$qt_main_ents"
expect "main-has-entitlements" "the app's executable carries none" test -n "$main_ents"

# Contents/MacOS holds code only. Build leftovers there break signing and shipping.
stray="$(find "$APP/Contents/MacOS" -mindepth 1 -maxdepth 1 ! -name "$EXE_NAME" $(printf -- "! -name %s " "${HELPERS[@]}") \
    -exec basename {} \; | tr '\n' ' ')"
expect "no-stray-files-in-macos-dir" "unexpected entries: $stray" test -z "$stray"

# Every symlink in the bundle stays inside it, except Contents/lib, which the Qt bundle has too.
outside=""
while IFS= read -r -d '' link; do
    [[ "$link" == "$APP/Contents/lib" ]] && continue
    target="$(cd "$(dirname "$link")" && realpath "$(readlink "$link")" 2>/dev/null || readlink "$link")"
    [[ "$target" == "$APP"/* ]] || outside+="${link#"$APP/"} -> $target; "
done < <(find "$APP" -type l -print0)
expect "no-symlinks-out-of-bundle" "$outside" test -z "$outside"

# ---------------------------------------------------------------------------------------------------------------------
section "5. Linking"

libs="$(otool -L "$APP/Contents/MacOS/$EXE_NAME" 2>/dev/null)"
expect "does-not-link-qt" "the SwiftUI app links Qt: $(grep -o 'libQt6[A-Za-z]*' <<<"$libs" | sort -u | tr '\n' ' ')" \
    bash -c "! grep -q 'Qt6' <<<'$libs'"
expect "does-not-link-sparkle" "the SwiftUI app links Sparkle" bash -c "! grep -q 'Sparkle' <<<'$libs'"
expect "links-swiftui" "SwiftUI.framework is not linked" bash -c "grep -q 'SwiftUI.framework' <<<'$libs'"
missing=""
for lib in $(grep -o '@rpath/[^ ]*' <<<"$libs"); do
    name="${lib#@rpath/}"
    found=0
    for dir in "$APP/Contents/lib" "$APP/Contents/Frameworks" $(otool -l "$APP/Contents/MacOS/$EXE_NAME" | awk '/LC_RPATH/{getline; getline; print $2}' | sed "s|@executable_path|$APP/Contents/MacOS|"); do
        [[ -e "$dir/$name" ]] && { found=1; break; }
    done
    [[ $found == 1 ]] || missing+="$name "
done
expect "all-rpath-libraries-resolve" "not found through any LC_RPATH: $missing" test -z "$missing"

# ---------------------------------------------------------------------------------------------------------------------
section "6. Bridge API (BridgeProbe, run from a copy of the bundle)"

COPY="$WORK/Copy SwiftUI.app"
if ditto "$APP" "$COPY" 2>/dev/null; then
    PROBE="$COPY/Contents/MacOS/bridge-probe"
    SDK_TARGET="arm64-apple-macosx$(plist "$INFO" LSMinimumSystemVersion)"
    # Link exactly what the app links: taken from CMake's own link command for ladybird_swiftui, so a new dependency of
    # the bridge does not break this probe.
    APP_LINK_ARGS="$(ninja -C "$BUILD_DIR" -t commands ladybird_swiftui 2>/dev/null | grep -E -- '-emit-executable -o "?bin/Spinne\.app' | python3 -I -c "
import sys, shlex
cmd = sys.stdin.read().split('&&')[1]
t = shlex.split(cmd); out = []; i = 0
while i < len(t):
    x = t[i]
    if x in ('-framework', '-Xlinker'):
        out += [x, t[i + 1]]; i += 2; continue
    if x.endswith('.a') or x.endswith('.dylib'):
        out.append(x if x.startswith('/') else '$BUILD_DIR/' + x)
    elif x.startswith('-l') and len(x) > 2:
        out.append(x)
    i += 1
print(shlex.join(out))")"
    eval "app_link_args=($APP_LINK_ARGS)"
    if [[ ${#app_link_args[@]} -gt 0 ]] && xcrun swiftc -target "$SDK_TARGET" -O -I "$SOURCE_DIR/UI/SwiftUI/Bridge" \
        "$SOURCE_DIR/Tests/SwiftUIFrontend/BridgeProbe.swift" "${app_link_args[@]}" \
        -o "$PROBE" >"$WORK/probe-build.log" 2>&1; then
        pass "probe-compiles-against-bridge"
        printf '#!/bin/sh\n' >"$COPY/Contents/MacOS/ladybird-probe-noexec"
        chmod 644 "$COPY/Contents/MacOS/ladybird-probe-noexec"
        mkdir -p "$COPY/Contents/MacOS/ladybird-probe-dir"
        while IFS= read -r line; do
            case "$line" in
                PASS\ *) pass "bridge:${line#PASS }" ;;
                FAIL\ *) rest="${line#FAIL }"; fail "bridge:${rest%%:*}" "${rest#*: }" ;;
            esac
        done < <("$PROBE" "$COPY" "${HELPERS[@]}" 2>&1)
    else
        fail "probe-compiles-against-bridge" "$(tail -5 "$WORK/probe-build.log" | tr '\n' ' ')"
    fi
else
    fail "bundle-copies-with-ditto" "could not copy the bundle"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "7. The Qt frontend is unchanged"

cd "$SOURCE_DIR"
# Our changes are what HEAD has that upstream doesn't: against upstream as last merged in, not a fixed commit, so
# that upstream's own changes brought in by a sync don't count as ours.
UPSTREAM_REF="$(git rev-parse -q --verify upstream/master || git rev-parse -q --verify origin/master || echo master)"
BASE="$(git merge-base HEAD "$UPSTREAM_REF")"
echo "  comparing against upstream at ${BASE:0:10} (merge base with $UPSTREAM_REF)"
expect "no-changes-in-UI-Qt" "$(git diff --name-only "$BASE" -- UI/Qt | tr '\n' ' ')" \
    test -z "$(git diff --name-only "$BASE" -- UI/Qt)"
# Fork-owned directories may hold anything. Any file that exists upstream may only gain lines, marked FORK:.
FORK_DIRS='^(UI/SwiftUI/|Tests/SwiftUIFrontend/|Tests/UI/SwiftUI/)'
# Engine fixes upstream should take too may change upstream files in place, or add files, when listed (with why) in
# upstream-patches.txt. A listed source file's change still needs a FORK: comment.
PATCHES="$SOURCE_DIR/Tests/SwiftUIFrontend/upstream-patches.txt"
listed() { grep -v '^#' "$PATCHES" 2>/dev/null | cut -f1 | grep -q -x -F -- "$1"; }
for file in $(git diff --name-only "$BASE" | grep -Ev "$FORK_DIRS"); do
    if listed "$file"; then
        expect "listed-patch-says-why-$file" "no reason after the tab in upstream-patches.txt" \
            bash -c "grep -v '^#' '$PATCHES' | awk -F '\t' -v f='$file' '\$1 == f && length(\$2) > 10 { found = 1 } END { exit !found }'"
        if [[ "$file" =~ \.(cpp|h|mm|swift|py|js|cmake)$ || "$file" == */CMakeLists.txt ]]; then
            expect "listed-patch-is-marked-$file" "the change carries no FORK: comment" bash -c "git diff '$BASE' -- '$file' | grep -q '^+.*FORK:'"
        fi
        continue
    fi
    if ! git cat-file -e "$BASE:$file" 2>/dev/null; then
        fail "new-file-outside-fork-dirs-$file" "a new file outside the fork's own directories"
        continue
    fi
    removed="$(git diff "$BASE" -U0 -- "$file" | grep -E '^-[^-]' | head -3 | tr '\n' ' ')"
    expect "upstream-file-only-appends-$file" "lines removed or changed: $removed" test -z "$removed"
    expect "upstream-file-change-is-marked-$file" "the added lines carry no FORK: marker" \
        bash -c "git diff '$BASE' -- '$file' | grep -q '^+.*FORK:'"
done
qt_expect "qt-bundle-id-unchanged" "Qt CFBundleIdentifier is '$QT_ID'" test "$QT_ID" = "$QT_BUNDLE_ID_EXPECTED"
for helper in "${HELPERS[@]}"; do
    p="$QT_APP/Contents/MacOS/$helper"
    expect "qt-helper-intact-$helper" "missing, symlinked or not executable" bash -c "test -f '$p' -a ! -L '$p' -a -x '$p'"
done
expect "qt-resources-real-directory" "Ladybird.app/Contents/Resources is not a real directory" \
    bash -c "test -d '$QT_APP/Contents/Resources' -a ! -L '$QT_APP/Contents/Resources'"

# ---------------------------------------------------------------------------------------------------------------------
section "8. Build targets (read-only: ninja -t / -n, never a build)"

if pgrep -x ninja >/dev/null; then
    fail "build-checks-skipped" "a ninja build is running; rerun when it is done"
else
    expect "target-ladybird_swiftui-exists" "ninja knows no ladybird_swiftui target" \
        ninja -C "$BUILD_DIR" -t query ladybird_swiftui
    expect "target-run-swiftui-exists" "no run-swiftui target (spec: an option or a separate target to build and run it)" \
        ninja -C "$BUILD_DIR" -t query UI/SwiftUI/run-swiftui
    # Only root causes count. Upstream's BuildInformation depends on every tracked file and on .git, so after any commit
    # a dry run lists it and everything downstream of its header, though the header is rewritten only when it changes.
    swiftui_dirty_reasons() {
        ninja -C "$BUILD_DIR" -d explain -n ladybird_swiftui 2>&1 | grep '^ninja explain:' | grep -v ' is dirty$' |
            grep -v 'BuildInformation' | grep -iE 'swiftui|SwiftUI' | sed 's/^ninja explain: //' | head -3 | tr '\n' ' '
    }
    dirty="$(swiftui_dirty_reasons)"
    dirty_before_touch="$dirty"
    expect "swiftui-rebuild-is-a-no-op" "a second build would redo SwiftUI work, because: $dirty" test -z "$dirty"

    # A change to the bridge's interface must recompile the Swift sources (and must not drag Qt along). Checked by
    # touching each file, asking ninja what it would do (-n: it does nothing), then putting the original time back.
    for iface in Bridge/LadybirdBridge.h Bridge/module.modulemap; do
        src="$SOURCE_DIR/UI/SwiftUI/$iface"
        stamp="$WORK/mtime-ref"
        touch -r "$src" "$stamp"
        touch "$src"
        ninja -C "$BUILD_DIR" -n ladybird_swiftui >"$WORK/plan.txt" 2>&1
        touch -r "$stamp" "$src"
        expect "bridge-change-recompiles-swift-$(basename "$iface")" \
            "touching $iface would not recompile Swift: $(grep '^\[' "$WORK/plan.txt" | tr '\n' ' ')" \
            grep -qE "Building Swift (Module|object)" "$WORK/plan.txt"
        expect "bridge-change-relinks-app-$(basename "$iface")" "touching $iface would not relink the app" \
            grep -q "Linking Swift executable" "$WORK/plan.txt"
        # Which build outputs depend on this file, from the dependencies ninja recorded. Upstream's BuildInformation
        # depends on every git-tracked file (it reports whether the tree is modified), and rewrites its header only when
        # that changes; anything else outside UI/SwiftUI would mean Qt or the engine reads our bridge.
        dependents="$(ninja -C "$BUILD_DIR" -t deps 2>/dev/null | awk -v f="UI/SwiftUI/$iface" '/^[^ ].*: #deps/{t=$1} index($0, f){print t}' | sort -u)"
        foreign="$(grep -v -e '^UI/SwiftUI/' -e "^$BUILD_DIR/UI/SwiftUI/" -e 'Libraries/LibWebView/BuildInformation\.\(stamp\|h\):$' <<<"$dependents" | grep -v '^$' | head -3 | tr '\n' ' ')"
        expect "bridge-change-leaves-qt-alone-$(basename "$iface")" "outputs outside UI/SwiftUI depend on $iface: $foreign" test -z "$foreign"
    done
    # The timestamps are back, so nothing may be pending again.
    dirty_after="$(swiftui_dirty_reasons)"
    expect "bridge-touch-check-left-no-trace" "before: '$dirty_before_touch' after: '$dirty_after'" test "$dirty_after" = "$dirty_before_touch"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "9. Launch"

WINDOW_PROBE="$WORK/window-probe"
xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/WindowProbe.swift" -o "$WINDOW_PROBE" >"$WORK/window-probe.log" 2>&1 ||
    WINDOW_PROBE=""

# pids_of <pattern>: the processes whose program (not whose arguments) matches. pgrep -f alone also finds a shell whose
# command line only mentions the path, as the tester's own did on 2026-12-10.
pids_of() { local p; for p in $(pgrep -f "$1"); do ps -o comm= -p "$p" 2>/dev/null | grep -qE "$1" && echo "$p"; done; return 0; }
running() { [[ -n "$(pids_of "$1")" ]]; }

launch_check() { # label, app-path, process-pattern, bundle-id, min-width, min-height
    local label="$1" app="$2" pattern="$3" bundle_id="$4" min_w="$5" min_h="$6"
    local started crashes pid windows
    started="$(date +%s)"
    if running "$pattern"; then
        fail "$label-launch" "already running; quit it and rerun: $(ps -o pid=,lstart=,args= -p "$(pids_of "$pattern" | paste -sd, -)" 2>/dev/null | cut -c1-260 | paste -sd ';' -)"
        return
    fi
    # As Finder and the Dock do, but for two things: -n, so the user's own Spinne (same bundle id, in /Applications)
    # is never handed the request, and Spinne gets a profile of its own, never the user's default profile.
    if [[ "$label" == qt ]]; then
        open -g "$app" 2>"$WORK/$label-open.log" || { fail "$label-launch" "$(cat "$WORK/$label-open.log")"; return; }
    else
        open -n -g "$app" --args -LadybirdSkipWelcome YES --profile-path "$WORK/$label-profile" 2>"$WORK/$label-open.log" || { fail "$label-launch" "$(cat "$WORK/$label-open.log")"; return; }
    fi
    pid=""
    # Fresh binaries stall ~20 s in macOS validation on first launch.
    for _ in $(seq 1 45); do
        pid="$(pids_of "$pattern" | head -1)"
        [[ -n "$pid" ]] && break
        sleep 1
    done
    if [[ -z "$pid" ]]; then
        fail "$label-launch" "process '$pattern' never appeared within 45 s"
        return
    fi
    windows=""
    if [[ -n "$WINDOW_PROBE" ]]; then
        for _ in $(seq 1 20); do
            windows="$("$WINDOW_PROBE" "$pid")"
            [[ -n "$windows" ]] && break
            sleep 1
        done
        expect "$label-shows-a-window" "no window 20 s after the process started" test -n "$windows"
        expect "$label-window-at-least-${min_w}x${min_h}" "window sizes: $(tr '\n' ',' <<<"$windows")" \
            bash -c "awk -v w=$min_w -v h=$min_h '\$1>=w && \$2>=h {ok=1} END {exit !ok}' <<<'$windows'"
    else
        fail "$label-window-probe" "WindowProbe did not compile: $(tail -3 "$WORK/window-probe.log" | tr '\n' ' ')"
    fi
    sleep 3
    if kill -0 "$pid" 2>/dev/null; then pass "$label-stays-up"; else fail "$label-stays-up" "exited soon after launch"; fi
    # By pid for Spinne, never by bundle id: the user's own Spinne shares the id.
    if [[ "$label" == qt ]]; then
        osascript -e "tell application id \"$bundle_id\" to quit" >/dev/null 2>&1
    else
        [[ -x "$WORK/axd" ]] || xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/AXDriver.swift" -o "$WORK/axd" >/dev/null 2>&1
        "$WORK/axd" "$pid" quit >/dev/null 2>&1
    fi
    for _ in $(seq 1 15); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
    done
    if kill -0 "$pid" 2>/dev/null; then
        fail "$label-quits-cleanly" "still running 15 s after Quit"
        kill "$pid" 2>/dev/null
        sleep 2
    else
        pass "$label-quits-cleanly"
    fi
    crashes="$(find "$HOME/Library/Logs/DiagnosticReports" -newermt "@$started" \( -name 'ladybird*' -o -name 'Ladybird*' \) 2>/dev/null | tr '\n' ' ')"
    expect "$label-no-crash-reports" "new crash reports: $crashes" test -z "$crashes"
}

if [[ $LAUNCH == 1 ]]; then
    # Three launches in a row: the window must appear every time, including after a quit and relaunch.
    for run in 1 2 3; do
        echo "  -- SwiftUI launch $run"
        launch_check "swiftui-run$run" "$APP" "bin/Spinne.app/Contents/MacOS/$EXE_NAME" "$SWIFTUI_ID" 640 400
    done
    if [[ $QT_BUILT == yes ]]; then
        echo "  -- Qt launch"
        launch_check "qt" "$QT_APP" "Ladybird.app/Contents/MacOS/ladybird\$" "$QT_ID" 300 200
    else
        echo "  NOT RUN (no Qt browser in this build): the Qt launch"
    fi
else
    echo "  (skipped: --no-launch)"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "9. The user's installed copy (/Applications/Spinne.app), looked at only"

# The user browses with a copy made by UI/SwiftUI/Scripts/install-spinne.sh. It must stand alone: a build must never
# change what it loads. This section never launches, quits or signals it.
INSTALLED="/Applications/Spinne.app"
if [[ ! -d "$INSTALLED" ]]; then
    echo "  (skipped: no $INSTALLED)"
else
    expect "installed-signature-verifies" "$(codesign --verify --deep --strict "$INSTALLED" 2>&1 | tail -2 | tr '\n' ' ')" codesign --verify --deep --strict "$INSTALLED"
    req_build="$(codesign -dr - "$APP" 2>&1 | sed -n 's/^designated => //p')"
    req_inst="$(codesign -dr - "$INSTALLED" 2>&1 | sed -n 's/^designated => //p')"
    leaf() { grep -o 'certificate leaf = H"[0-9a-f]*"' <<<"$1"; }
    expect "installed-is-org-spinne-spinne" "installed: '$req_inst'" bash -c "[[ \$0 == 'identifier \"org.spinne.Spinne\" and '* ]]" "$req_inst"
    expect "installed-is-signed-like-the-build" "build: '$req_build'; installed: '$req_inst'" bash -c "[[ -n \$0 && \$0 == \$1 ]]" "$(leaf "$req_inst")" "$(leaf "$req_build")"
    expect "installed-keeps-the-users-passkeys" "LadybirdPasskeyKeychainService is '$(plist "$INSTALLED/Contents/Info.plist" LadybirdPasskeyKeychainService)'" test "$(plist "$INSTALLED/Contents/Info.plist" LadybirdPasskeyKeychainService)" = "Spinne Passkeys"
    expect "installed-lib-is-a-real-folder" "$INSTALLED/Contents/lib is a symlink or missing" bash -c "test -d '$INSTALLED/Contents/lib' && test ! -L '$INSTALLED/Contents/lib'"
    : >"$WORK/installed-bad.txt"
    while IFS= read -r f; do
        file -b "$f" | grep -q Mach-O || continue
        otool -L "$f" 2>/dev/null | tail -n +2 | grep -q -E "$SOURCE_DIR|Build/|vcpkg_installed" && echo "links: $f" >>"$WORK/installed-bad.txt"
        otool -l "$f" 2>/dev/null | grep -A2 LC_RPATH | grep -q -E "path /(Users|private|tmp|opt)" && echo "rpath: $f" >>"$WORK/installed-bad.txt"
    done < <(find "$INSTALLED/Contents" -type f \( -perm -u+x -o -name '*.dylib' \))
    expect "installed-loads-nothing-from-the-build" "$(head -3 "$WORK/installed-bad.txt" | tr '\n' ';')" test ! -s "$WORK/installed-bad.txt"
    expect "installed-has-every-helper" "missing: $(for h in "${HELPERS[@]}"; do [[ -x "$INSTALLED/Contents/MacOS/$h" ]] || printf '%s ' "$h"; done)" \
        bash -c 'for h in "$@"; do [[ -x "'"$INSTALLED"'/Contents/MacOS/$h" ]] || exit 1; done' _ "${HELPERS[@]}"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "10. The build's own default profile"

# Launched with no --profile-path, the build must use "Spinne Development", never the user's "Spinne" profile: a
# browser that finds a profile in use hands its URLs to the one that owns it, which would be the user's Spinne. Only
# launched once the build is known to carry the fix; otherwise it fails without launching.
USER_PROFILE="$HOME/Library/Application Support/Spinne"
DEV_PROFILE="$HOME/Library/Application Support/Spinne Development"
if ! grep -a -q "Spinne Development" "$APP/Contents/MacOS/$EXE_NAME"; then
    fail "build-has-its-own-default-profile" "no \"Spinne Development\" in $EXE_NAME: not launched without --profile-path"
elif [[ $LAUNCH != 1 ]]; then
    echo "  (skipped: --no-launch)"
elif running "bin/Spinne.app/Contents/MacOS/$EXE_NAME"; then
    fail "default-profile-launch" "a build is already running; quit it and rerun: $(ps -o pid=,lstart=,args= -p "$(pids_of "bin/Spinne.app/Contents/MacOS/$EXE_NAME" | paste -sd, -)" 2>/dev/null | cut -c1-260 | paste -sd ';' -)"
else
    pass "build-has-its-own-default-profile"
    dev_existed=0; [[ -e "$DEV_PROFILE" ]] && dev_existed=1
    # The user may be browsing, so their profile changes on its own: look at its lock and pid files, and at what the
    # build and its helpers hold open.
    snap() { find "$USER_PROFILE" -maxdepth 2 \( -iname '*lock*' -o -iname '*.pid' \) -print0 2>/dev/null | xargs -0 cat 2>/dev/null | shasum | cut -c1-16; }
    user_before="$(snap)"
    open -n -g "$APP" --args -LadybirdSkipWelcome YES 2>"$WORK/default-open.log"
    pid=""; for _ in $(seq 1 45); do pid="$(pids_of "bin/Spinne.app/Contents/MacOS/$EXE_NAME" | head -1)"; [[ -n "$pid" ]] && break; sleep 1; done
    expect "default-profile-launch" "no process: $(cat "$WORK/default-open.log")" test -n "$pid"
    if [[ -n "$pid" ]]; then
        expect "it-uses-spinne-development" "no $DEV_PROFILE after 30 s" bash -c "for _ in \$(seq 1 30); do [[ -d '$DEV_PROFILE' ]] && exit 0; sleep 1; done; exit 1"
        sleep 3
        expect "it-stays-running-on-its-own" "pid $pid gone (handed off to another browser?)" kill -0 "$pid"
        held="$(for q in "$pid" $(pgrep -P "$pid"); do lsof -p "$q" -Fn 2>/dev/null; done | grep -F "n$USER_PROFILE/" | head -3 | tr '\n' ' ')"
        expect "it-opens-nothing-in-the-users-profile" "open: $held" test -z "$held"
        [[ -x "$WORK/axd" ]] || xcrun swiftc -O "$SOURCE_DIR/Tests/SwiftUIFrontend/AXDriver.swift" -o "$WORK/axd" >/dev/null 2>&1
        "$WORK/axd" "$pid" quit >/dev/null 2>&1
        for _ in $(seq 1 15); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
        kill -0 "$pid" 2>/dev/null && kill "$pid" 2>/dev/null
        sleep 1
    fi
    expect "the-users-profile-is-untouched" "lock or pid files under $USER_PROFILE changed" test "$user_before" == "$(snap)"
    [[ $dev_existed == 0 && -d "$DEV_PROFILE" ]] && rm -rf "$DEV_PROFILE"
fi

# ---------------------------------------------------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
if [[ $FAILED -gt 0 ]]; then
    printf 'Failed:\n'
    printf '  %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
exit 0
