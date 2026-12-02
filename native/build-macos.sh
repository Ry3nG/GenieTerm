#!/bin/bash
# Copyright 2026, GenieTerm. Apache-2.0.
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin ]]; then
    echo "The native window currently requires macOS." >&2
    exit 1
fi

arch=$(uname -m)
case "$arch" in
    arm64) suffix=arm64; rust_arch=aarch64 ;;
    x86_64) suffix=x64; rust_arch=x86_64 ;;
    *) echo "Unsupported macOS architecture: $arch" >&2; exit 1 ;;
esac
version=$(node -p 'require("./package.json").version')
name="genie-$version-darwin.$suffix"
installedBin=/Applications/GenieTerm.app/Contents/Resources/app.asar.unpacked/dist/bin
server=${GENIETERM_NATIVE_SERVER:-"dist/bin/wavesrv.$suffix"}
if [[ -z ${GENIETERM_NATIVE_SERVER:-} && ! -x "$server" ]]; then
    if [[ -x "$installedBin/$name" && -x "$installedBin/wavesrv.$suffix" ]]; then
        server="$installedBin/wavesrv.$suffix"
    else
        task native:server
    fi
fi
helper=${GENIETERM_NATIVE_HELPER:-"dist/bin/$name"}
if [[ -z ${GENIETERM_NATIVE_HELPER:-} && ! -x "$helper" ]]; then
    installed="$installedBin/$name"
    if [[ -x "$installed" ]]; then
        helper=$installed
    else
        task native:helper
    fi
fi
if [[ ! -x "$helper" ]]; then
    echo "Missing executable GenieTerm helper: $helper" >&2
    exit 1
fi
cargo=${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}
export MACOSX_DEPLOYMENT_TARGET=12.0
target="$PWD/native/target"
export CARGO_TARGET_DIR="$target"
"$cargo" build --locked --release --manifest-path native/Cargo.toml

stage=$(mktemp -d "$target/bundle.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/GenieTerm Native.app"
mkdir -p "$app/Contents/"{MacOS,Helpers,Resources}
xcrun swiftc -O -whole-module-optimization -target "$arch-apple-macosx$MACOSX_DEPLOYMENT_TARGET" \
    -import-objc-header native/macos/native.h native/macos/*.swift \
    "$target/release/libgenieterm_native.a" -framework AppKit -framework CoreText \
    -framework Security -Xlinker -dead_strip -o "$app/Contents/MacOS/GenieTerm Native"
cp native/macos/Info.plist "$app/Contents/Info.plist"
cp build/icon.icns "$app/Contents/Resources/GenieTerm.icns"
cp frontend/app/asset/genieterm-logo-{black,white}.png "$app/Contents/Resources/"
cp LICENSE NOTICE ACKNOWLEDGEMENTS.md "$app/Contents/Resources/"
node native/build-commands.mjs "$app/Contents/Resources"
node native/build-vdom.mjs "$app/Contents/Resources"
node native/build-editor.mjs "$app/Contents/Resources"
cp node_modules/mermaid/dist/mermaid.min.js "$app/Contents/Resources/mermaid.js"
cp node_modules/mermaid/LICENSE "$app/Contents/Resources/Mermaid-License.txt"
"$cargo" metadata --locked --offline --format-version 1 --filter-platform "$rust_arch-apple-darwin" \
    --manifest-path native/Cargo.toml > "$stage/crates.json"
node - "$stage/crates.json" > "$app/Contents/Resources/Rust-Licenses.txt" <<'JS'
const fs = require("node:fs");
const path = require("node:path");
const { packages } = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
for (const crate of packages.filter(crate => crate.source)) {
    const directory = path.dirname(crate.manifest_path);
    console.log(crate.name, crate.version, crate.license);
    for (const file of fs.readdirSync(directory).filter(file => /^(LICENSE|COPYING|NOTICE)/i.test(file))) {
        const entry = path.join(directory, file);
        if (fs.statSync(entry).isFile()) console.log(fs.readFileSync(entry, "utf8"));
    }
}
JS
cp "$helper" "$app/Contents/Helpers/genie"
cp "$server" "$app/Contents/Helpers/wavesrv"
codesign --force --sign - --identifier dev.ry3ng.genieterm.native.server "$app/Contents/Helpers/wavesrv"
codesign --force --sign - --identifier dev.ry3ng.genieterm.native.helper "$app/Contents/Helpers/genie"
# wavesrv looks up the target OS and architecture when installing a remote helper.
bin="$app/Contents/Resources/bin"
mkdir -p "$bin"
ln -s ../../Helpers/genie "$bin/$name"
ln -s "$name" "$bin/wsh-${name#genie-}"
if [[ ${GENIETERM_TEST_LOCAL_ONLY:-0} != 1 ]]; then
    for targetOS in darwin linux windows; do
        arches=(arm64 amd64)
        [[ $targetOS != linux ]] || arches+=(mips mips64)
        for targetArch in "${arches[@]}"; do
            payload="genie-$version-$targetOS.${targetArch/amd64/x64}"
            [[ $targetOS != windows ]] || payload+=".exe"
            if [[ ! -f "$bin/$payload" && ! -f "dist/bin/$payload" && ! -f "$installedBin/$payload" ]]; then
                task native:helper TARGET_OS="$targetOS" TARGET_ARCH="$targetArch"
            fi
        done
    done
fi
for file in dist/bin/genie-"$version"-* "$installedBin"/genie-"$version"-*; do
    [[ -f "$file" ]] || continue
    payload=$(basename "$file")
    [[ -e "$bin/$payload" ]] && continue
    cp "$file" "$bin/$payload"
    ln -s "$payload" "$bin/wsh-${payload#genie-}"
done
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

destination="$target/GenieTerm Native.app"
if [[ -d "$destination" ]]; then
    mv "$destination" "$stage/previous.app"
fi
if ! mv "$app" "$destination"; then
    [[ ! -d "$stage/previous.app" ]] || mv "$stage/previous.app" "$destination"
    exit 1
fi
printf '%s\n' "$destination"
