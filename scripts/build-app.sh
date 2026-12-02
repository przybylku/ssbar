#!/bin/bash
# Build ssbar.app: Rust core (sscore) + Swift menu bar shell, bundled and ad-hoc signed.
# Requires: rust (brew install rust) and Swift compiler from Command Line Tools (no Xcode needed).
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> cargo build --release (sscore)"
(cd sscore && cargo build --release)

echo "==> swiftc (ssbar)"
mkdir -p build
swiftc -O -parse-as-library -o build/SSBar ssbar/*.swift

APP=build/SSBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp build/SSBar "$APP/Contents/MacOS/SSBar"
cp sscore/target/release/sscore "$APP/Contents/MacOS/sscore"
cp ssbar/Info.plist "$APP/Contents/Info.plist"

echo "==> codesign (ad-hoc)"
codesign --force -s - "$APP"

echo "OK: $APP"
echo "Uruchom:  open $APP"
