#!/bin/bash
# Builds vendor/GhosttyKit.xcframework (libghostty, Ghostty's embedding library) from a pinned Ghostty source
# tarball with a pinned Zig, universal (arm64 + x86_64), plus the colour themes the built-in terminal offers
# (vendor/ghostty-resources/themes) and the licences (vendor/licenses/). Everything stays under vendor/ (git-ignored).
#
#   bin/build-ghostty.sh           build (or: make ghostty)
#   bin/build-ghostty.sh --print   print the pinned versions, URLs and SHA-256s, download nothing
#
# Needs Xcode's Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`) for Ghostty's shaders.
# Bumping a pin: libghostty's embedding API is not stable, so a Ghostty bump means re-reading include/ghostty.h
# against Sources/xpnd/Terminal/Ghostty*.swift. Zig's SHA-256 comes from https://ziglang.org/download/index.json.
# Ghostty's tarball is signed with minisign (release.files.ghostty.org/<v>/ghostty-<v>.tar.gz.minisig); the
# SHA-256 below is of the tarball whose tree matched the v1.4.0 git tag. Zig checks every dependency Ghostty
# fetches against the hashes in its build.zig.zon.
set -euo pipefail

GHOSTTY_VERSION=1.4.0
GHOSTTY_URL=https://release.files.ghostty.org/1.4.0/ghostty-1.4.0.tar.gz
GHOSTTY_SHA256=cb188ac6c3a8278d5fd7bfef15d8c017104c87f638b5560eb38024a71ae0f005
ZIG_VERSION=0.17.1
ZIG_URL=https://ziglang.org/download/0.17.1/zig-aarch64-macos-0.17.1.tar.xz
ZIG_SHA256=75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d

if [ "${1:-}" = --print ]; then
    echo "Ghostty $GHOSTTY_VERSION $GHOSTTY_URL $GHOSTTY_SHA256"
    echo "Zig $ZIG_VERSION $ZIG_URL $ZIG_SHA256"
    exit 0
fi

# shortcut: the pinned Zig is the Apple silicon build, so this runs on Apple silicon only; pin the x86_64 Zig too if
# an Intel Mac ever has to build it
[ "$(uname -m)" = arm64 ] || { echo "build-ghostty.sh runs on Apple silicon only."; exit 1; }
xcrun -sdk macosx metal --version >/dev/null 2>&1 || {
    echo "Xcode's Metal toolchain is missing: run xcodebuild -downloadComponent MetalToolchain"; exit 1; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/vendor"
WORK="$VENDOR/build/ghostty"
START=$SECONDS
unset MAKEFLAGS MFLAGS MAKELEVEL

fetch() { # url sha256 file
    [ -f "$3" ] || { curl -fL --retry 3 -o "$3.part" "$1" && mv "$3.part" "$3"; }
    echo "$2  $3" | shasum -a 256 -c - || { rm -f "$3"; echo "Checksum mismatch for $3: aborting."; exit 1; }
}

mkdir -p "$WORK"
fetch "$ZIG_URL" "$ZIG_SHA256" "$WORK/zig.tar.xz"
fetch "$GHOSTTY_URL" "$GHOSTTY_SHA256" "$WORK/ghostty.tar.gz"
rm -rf "$WORK/zig" "$WORK/src"
mkdir -p "$WORK/zig" "$WORK/src"
tar -xf "$WORK/zig.tar.xz" -C "$WORK/zig" --strip-components 1
tar -xzf "$WORK/ghostty.tar.gz" -C "$WORK/src" --strip-components 1

# Sentry would write crash reports to ~/.local/state/ghostty; xpnd keeps nothing about a session.
(cd "$WORK/src" && env ZIG_GLOBAL_CACHE_DIR="$WORK/zig-cache" "$WORK/zig/zig" build \
    -Doptimize=ReleaseFast -Demit-xcframework=true -Demit-macos-app=false -Dxcframework-target=universal \
    -Dsentry=false -Dversion-string="$GHOSTTY_VERSION")

rm -rf "$VENDOR/GhosttyKit.xcframework" "$VENDOR/ghostty-resources"
cp -R "$WORK/src/macos/GhosttyKit.xcframework" "$VENDOR/GhosttyKit.xcframework"
# SwiftPM copies every binary target's headers into one include folder, FreeRDP's too; Ghostty's umbrella header
# would claim them all, so the module names ghostty.h alone.
printf 'module GhosttyKit {\n    header "ghostty.h"\n    export *\n}\n' \
    > "$VENDOR/GhosttyKit.xcframework/macos-arm64_x86_64/Headers/module.modulemap"
mkdir -p "$VENDOR/ghostty-resources"
cp -R "$WORK/src/zig-out/share/ghostty/themes" "$VENDOR/ghostty-resources/themes"

mkdir -p "$VENDOR/licenses"
cp "$WORK/src/LICENSE" "$VENDOR/licenses/Ghostty License.txt"
# libghostty links its dependencies in statically and embeds JetBrains Mono (OFL 1.1) and the Nerd Fonts symbols;
# every dependency's licence goes in one file, under the package's directory name.
NOTICES="$VENDOR/licenses/Ghostty Third-Party Licenses.txt"
: > "$NOTICES"
find "$WORK/src/zig-pkg" -maxdepth 2 -type f \( -iname 'LICENSE*' -o -iname 'OFL.txt' -o -iname 'COPYING*' \) \
    ! -name '._*' | sort | while read -r file; do
    printf '==== %s ====\n\n' "${file#"$WORK/src/zig-pkg/"}" >> "$NOTICES"
    cat "$file" >> "$NOTICES"
    printf '\n\n' >> "$NOTICES"
done
echo "GhosttyKit.xcframework built in $((SECONDS - START)) s."
