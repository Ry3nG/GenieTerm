#!/bin/bash
# Copyright 2026, GenieTerm. Apache-2.0.
set -euo pipefail

cd "$(dirname "$0")/.."
arch=$(uname -m)
case "$arch" in
    arm64) suffix=arm64 ;;
    x86_64) suffix=x64 ;;
    *) echo "Unsupported macOS architecture: $arch" >&2; exit 1 ;;
esac

version=$(node version.cjs)
target="$PWD/native/target"
app="$target/GenieTerm.app"
[[ -d "$app" ]] || { echo "Missing app bundle: $app" >&2; exit 1; }

zip="$target/GenieTerm-darwin-$suffix-$version.zip"
dmg="$target/GenieTerm-darwin-$suffix-$version.dmg"

rm -f "$zip" "$dmg"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"

stage=$(mktemp -d "$target/dmg.XXXXXX")
trap 'rm -rf "$stage"' EXIT
cp -R "$app" "$stage/GenieTerm.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "GenieTerm $version" -srcfolder "$stage" -ov -format UDZO -imagekey zlib-level=9 "$dmg" >/dev/null

echo "Packaged:"
ls -lh "$dmg" "$zip"
shasum -a 256 "$dmg" "$zip"
