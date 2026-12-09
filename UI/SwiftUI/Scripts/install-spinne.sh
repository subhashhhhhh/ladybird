#!/usr/bin/env bash
#
# Copyright (c) 2026-present, the Ladybird developers.
#
# SPDX-License-Identifier: BSD-2-Clause
#
# FORK: Makes a Spinne.app that stands on its own, and puts it where it's asked to, /Applications by default.
#
# The Spinne.app of a build reaches the engine's libraries in the build directory: its lib is a link there, and its
# programs look for libraries there by absolute paths. A copy of it would go on using the build's libraries, and break
# as soon as the next build changes them. This copies the libraries that the app's programs need into its lib, makes
# every program and library look for them there only, signs it all again, and checks that nothing outside the app is
# left before it replaces the installed app.
#
# Usage: install-spinne.sh [build directory] [destination app]
#   e.g. UI/SwiftUI/Scripts/install-spinne.sh Build/release /Applications/Spinne.app
#
# The identity to sign with is the build's LADYBIRD_SWIFTUI_CODESIGN_IDENTITY, or SPINNE_CODESIGN_IDENTITY when set.
# Refuses to replace an app that is running.

set -euo pipefail

build_dir=$(cd "${1:-Build/release}" && pwd)
destination=${2:-/Applications/Spinne.app}
source_app="$build_dir/bin/Spinne.app"

die() {
    echo "install-spinne: $*" >&2
    exit 1
}

[[ -d "$source_app" ]] || die "no app at $source_app; build first"
[[ "$destination" == *.app ]] || die "the destination must be an .app: $destination"

identity=${SPINNE_CODESIGN_IDENTITY:-$(sed -n 's/^LADYBIRD_SWIFTUI_CODESIGN_IDENTITY:STRING=//p' "$build_dir/CMakeCache.txt")}
identity=${identity:--}

if pgrep -f "^$destination/Contents/MacOS/" >/dev/null; then
    die "$destination is running; quit it first"
fi

library_dirs=("$build_dir/lib" "$build_dir/vcpkg_installed/arm64-osx-dynamic/lib")

staging="$destination.installing"
rm -rf "${staging:?}"
mkdir -p "$(dirname "$destination")"
trap 'rm -rf "${staging:?}"' EXIT

# The bundle, without its link to the build's libraries.
ditto "$source_app" "$staging"
rm -f "$staging/Contents/lib"
mkdir "$staging/Contents/lib"

is_mach_o() {
    file -b "$1" | grep -q "Mach-O"
}

# The libraries that a program or library needs by @rpath, by name.
rpath_dependencies() {
    otool -L "$1" | tail -n +2 | awk '{ print $1 }' | sed -n 's|^@rpath/||p'
}

find_library() {
    local name=$1 dir
    for dir in "${library_dirs[@]}"; do
        if [[ -e "$dir/$name" ]]; then
            echo "$dir/$name"
            return
        fi
    done
    return 1
}

# Every library that the bundle's programs need, directly or through others, copied in under the name they use.
# NB: Written for the bash of macOS, 3.2, which has no maps: a library is copied when its file is in the bundle.
pending=()
for program in "$staging"/Contents/MacOS/*; do
    is_mach_o "$program" && pending+=("$program")
done
index=0
while ((index < ${#pending[@]})); do
    image=${pending[$index]}
    index=$((index + 1))
    while read -r name; do
        [[ -z "$name" || -e "$staging/Contents/lib/$name" ]] && continue
        library=$(find_library "$name") || die "$name, which $(basename "$image") needs, isn't in the build"
        cp -L "$library" "$staging/Contents/lib/$name"
        chmod u+w "$staging/Contents/lib/$name"
        pending+=("$staging/Contents/lib/$name")
    done < <(rpath_dependencies "$image")
done
library_count=$(find "$staging/Contents/lib" -type f | wc -l | tr -d ' ')

# Each looks for libraries in the bundle only: the absolute paths into the build go.
retarget() {
    local image=$1 own_path=$2 path
    while read -r path; do
        [[ "$path" == /* && "$path" != /usr/lib/* ]] && install_name_tool -delete_rpath "$path" "$image" 2>/dev/null
    done < <(otool -l "$image" | awk '/LC_RPATH/ { getline; getline; print $2 }')
    if ! otool -l "$image" | awk '/LC_RPATH/ { getline; getline; print $2 }' | grep -qx "$own_path"; then
        install_name_tool -add_rpath "$own_path" "$image" 2>/dev/null
    fi
}
for library in "$staging"/Contents/lib/*; do
    retarget "$library" "@loader_path"
done
for program in "$staging"/Contents/MacOS/*; do
    is_mach_o "$program" && retarget "$program" "@executable_path/../lib"
done

# Nothing may still name the build.
leftovers=$(for image in "$staging"/Contents/lib/* "$staging"/Contents/MacOS/*; do
    is_mach_o "$image" && otool -l "$image" | grep -F "$build_dir" | sed "s|^|$(basename "$image"): |"
done || true)
[[ -z "$leftovers" ]] || die "some still look in the build: $leftovers"
[[ -z "$(find "$staging" -type l -lname "$build_dir*")" ]] || die "a link into the build is left in the app"

# The installed copy is the user's Spinne, not the build's development copy: its own identity, so its settings,
# windows, permissions and passkeys are never the development copy's, and the signature names it.
plist="$staging/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier org.spinne.Spinne" "$plist" || die "unable to set the app's identifier"
/usr/libexec/PlistBuddy -c "Set :LadybirdPasskeyKeychainService Spinne Passkeys" "$plist" || die "unable to set the passkey service"

# Signed again from the inside out: the libraries, the helpers with what they were signed with, then the app.
for library in "$staging"/Contents/lib/*; do
    codesign -f -s "$identity" "$library" 2>/dev/null
done
for program in "$staging"/Contents/MacOS/*; do
    is_mach_o "$program" || continue
    [[ "$(basename "$program")" == Spinne ]] && continue
    codesign -f -s "$identity" --preserve-metadata=entitlements,flags "$program" 2>/dev/null
done
codesign -f -s "$identity" --preserve-metadata=entitlements,flags "$staging" 2>/dev/null
codesign --verify --deep --strict "$staging" || die "the app's signature doesn't verify"
[[ "$(codesign -d -r- "$staging" 2>&1)" == *'identifier "org.spinne.Spinne"'* ]] || die "the app's signature doesn't name org.spinne.Spinne"

# The app goes in place in one step, and an old one goes only once the new one is there.
if [[ -e "$destination" ]]; then
    old="$destination.replaced"
    rm -rf "${old:?}"
    mv "$destination" "$old"
    mv "$staging" "$destination"
    rm -rf "${old:?}"
else
    mv "$staging" "$destination"
fi
trap - EXIT

echo "install-spinne: $destination, with $library_count libraries, signed by \"$identity\""
