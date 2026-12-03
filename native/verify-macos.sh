#!/bin/bash
# Copyright 2026, GenieTerm. Apache-2.0.
set -euo pipefail

cd "$(dirname "$0")/.."
fail() { echo "macOS package verification failed: $*" >&2; exit 1; }
version=$(node version.cjs)
archive=${1:?Provide the release ZIP}
dmg=${2:-}
[[ $(basename "$archive") == "GenieTerm-darwin-arm64-$version.zip" ]] || fail "release ZIP filename"
stage=$(mktemp -d)
mountpoint=""
cleanup() {
    if [[ -n "$mountpoint" && -d "$mountpoint" ]]; then
        hdiutil detach "$mountpoint" -quiet 2>/dev/null || true
    fi
    rm -rf "$stage"
}
trap cleanup EXIT

ditto -x -k "$archive" "$stage"
name="GenieTerm"
app="$stage/$name.app"
contents="$app/Contents"
codesign --verify --deep --strict "$app"

check() {
    local value
    value=$(plutil -extract "$1" raw "$contents/Info.plist")
    [[ $value == "$2" ]] || fail "$1 expected $2, found $value"
}
check CFBundleIdentifier dev.ry3ng.genieterm
check CFBundleName "$name"
check CFBundleDisplayName "$name"
check CFBundleExecutable "$name"
check CFBundleShortVersionString "${version%%-*}"
check GenieTermVersion "$version"
check CFBundleVersion "$(plutil -extract CFBundleVersion raw native/macos/Info.plist)"
check LSMinimumSystemVersion 13.0
diff -r schema "$contents/Resources/schema"
cmp "docs/releases/v$version.md" "$contents/Resources/ReleaseNotes.md"

# A server built against the host SDK can require a newer OS than the app itself.
for binary in "$contents/MacOS/$name" "$contents/Helpers/wavesrv" "$contents/Helpers/genie"; do
    [[ -x "$binary" && $(lipo -archs "$binary") == arm64 ]] || fail "$binary must be an arm64 executable"
    minos=$(otool -l "$binary" | awk '$1 == "minos" {print $2}')
    [[ $minos == "13.0" || $minos == "13.0.0" ]] || fail "$binary targets macOS $minos"
done
check_go() {
    local info
    info=$(go version -m "$1")$'\n'
    [[ $info == *" main.WaveVersion=$version\""* ]] || fail "version of $1"
    [[ $info == *"GOOS=$2"$'\n'* && $info == *"GOARCH=$3"$'\n'* ]] || fail "platform of $1"
}
check_go "$contents/Helpers/wavesrv" darwin arm64
bin="$contents/Resources/bin"
files=("$bin"/*)
[[ ${#files[@]} == 16 ]] || fail "expected eight helper pairs"
[[ $(readlink "$bin/genie-$version-darwin.arm64") == ../../Helpers/genie ]] || fail "local helper"
for target in darwin.arm64 darwin.x64 linux.arm64 linux.x64 linux.mips linux.mips64 windows.arm64.exe windows.x64.exe; do
    payload="genie-$version-$target"
    [[ -x "$bin/$payload" && $(readlink "$bin/wsh-$version-$target") == "$payload" ]] || fail "$target helper pair"
    arch=${target#*.}
    arch=${arch%.exe}
    check_go "$bin/$payload" "${target%%.*}" "${arch/x64/amd64}"
done

if [[ -n "$dmg" ]]; then
    [[ $(basename "$dmg") == "GenieTerm-darwin-arm64-$version.dmg" ]] || fail "release DMG filename"
    mountpoint="$stage/mnt"
    mkdir -p "$mountpoint"
    hdiutil attach "$dmg" -nobrowse -readonly -mountpoint "$mountpoint" -quiet
    [[ -d "$mountpoint/$name.app" ]] || fail "DMG missing $name.app"
    [[ $(readlink "$mountpoint/Applications") == "/Applications" ]] || fail "DMG missing /Applications symlink"
    codesign --verify --deep --strict "$mountpoint/$name.app"
    hdiutil detach "$mountpoint" -quiet
    mountpoint=""
fi

unset GENIETERM_NATIVE_SERVER GENIETERM_NATIVE_HELPER GENIETERM_NATIVE_APP_PATH
node native/tests/benchmark.mjs --native "$app" --tabs 1 --runs 1 --keep-position --out "$stage/smoke.json"
echo "Verified GenieTerm $version signature, bundled helpers, DMG and shell output."
shasum -a 256 "$archive" ${dmg:+"$dmg"}
