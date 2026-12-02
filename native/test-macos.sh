#!/bin/bash
# Copyright 2026, GenieTerm. Apache-2.0.
set -euo pipefail

cd "$(dirname "$0")/.."
target="$PWD/native/target"
export CARGO_TARGET_DIR="$target"
export GENIETERM_TEST_HELPER="$target/GenieTerm Native.app/Contents/Helpers/genie"
cargo=${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}
"$cargo" test --locked --manifest-path native/Cargo.toml -- --include-ignored
xcrun swiftc -O -target "$(uname -m)-apple-macosx12.0" \
    -import-objc-header native/macos/native.h native/macos/terminalkeys.swift \
    native/macos/terminalview.swift native/macos/terminaltabs.swift native/tests/window.swift \
    "$target/release/libgenieterm_native.a" -framework AppKit -framework CoreText \
    -framework Security -o "$target/window-test"
"$target/window-test" "$GENIETERM_TEST_HELPER"
