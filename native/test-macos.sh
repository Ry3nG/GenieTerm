#!/bin/bash
# Copyright 2026, GenieTerm. Apache-2.0.
set -euo pipefail

cd "$(dirname "$0")/.."
target="$PWD/native/target"
export CARGO_TARGET_DIR="$target"
contents="$target/GenieTerm Native.app/Contents"
export GENIETERM_TEST_HELPER="$contents/Helpers/genie"
minos=$(plutil -extract LSMinimumSystemVersion raw "$contents/Info.plist")
cargo=${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}
"$cargo" test --locked --manifest-path native/Cargo.toml -- --include-ignored
sources=()
for source in native/macos/*.swift native/tests/*.swift; do
    case "$source" in native/macos/main.swift|native/tests/pixels.swift) continue;; esac
    sources+=("$source")
done
xcrun swiftc -Onone -whole-module-optimization -target "$(uname -m)-apple-macosx$minos" \
    -import-objc-header native/macos/native.h "${sources[@]}" \
    "$target/release/libgenieterm_native.a" -framework AppKit -framework CoreText \
    -framework Security -o "$target/window-test"
"$target/window-test" "$GENIETERM_TEST_HELPER"
export GENIETERM_NATIVE_SERVER="$contents/Helpers/wavesrv"
export GENIETERM_NATIVE_APP_PATH="$contents/Resources"
python3 native/tests/ssh.py "$target/window-test" --workspace
