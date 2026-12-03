#!/bin/bash
# Package SSBar.app into a styled, user-friendly DMG.
#
# Layout: SSBar.app + an Applications symlink side by side, README-FIRST.txt
# with install/Gatekeeper instructions, a rendered background and Finder
# window settings written headlessly via dmgbuild (no AppleScript needed,
# so it works the same locally and in CI).
#
# Requires: build/SSBar.app (scripts/build-app.sh runs if missing).
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/SSBar.app
if [ ! -d "$APP" ]; then
    ./scripts/build-app.sh
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
OUT="build/SSBar-${VERSION}.dmg"

mkdir -p build

# ---------- background picture (best-effort, cosmetic) ----------
BG="build/dmg-bg.png"
cat > build/render-bg.swift <<'EOF'
import AppKit

let size = NSSize(width: 660, height: 400)
let image = NSImage(size: size)
image.lockFocus()
let rect = NSRect(origin: .zero, size: size)
let gradient = NSGradient(colors: [
    NSColor(calibratedWhite: 0.98, alpha: 1),
    NSColor(calibratedWhite: 0.87, alpha: 1),
])!
gradient.draw(in: rect, angle: 90)
let hint = NSAttributedString(string: "Drag SSBar into Applications", attributes: [
    .font: NSFont.systemFont(ofSize: 24, weight: .semibold),
    .foregroundColor: NSColor(calibratedWhite: 0.35, alpha: 1),
])
let hintSize = hint.size()
hint.draw(at: NSPoint(x: (size.width - hintSize.width) / 2, y: 310))
image.unlockFocus()
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
EOF
swift build/render-bg.swift "$BG" 2>/dev/null || echo "warn: could not render background" >&2
rm -f build/render-bg.swift

# ---------- pick a python with dmgbuild ----------
PYBIN=""
if [ -x .venv/bin/python ]; then
    .venv/bin/python -c "import dmgbuild" 2>/dev/null && PYBIN=.venv/bin/python
fi
if [ -z "$PYBIN" ]; then
    python3 -c "import dmgbuild" 2>/dev/null && PYBIN=python3
fi

if [ -n "$PYBIN" ]; then
    "$PYBIN" scripts/dmg_pack.py "$VERSION"
else
    echo "warn: dmgbuild not installed — falling back to a plain DMG" >&2
    STAGE=$(mktemp -d)
    trap 'rm -rf "$STAGE"' EXIT
    cp -R "$APP" "$STAGE/SSBar.app"
    cp scripts/dmg-readme.txt "$STAGE/README-FIRST.txt"
    ln -s /Applications "$STAGE/Applications"
    rm -f "$OUT"
    hdiutil create -volname SSBar -srcfolder "$STAGE" -format UDZO -ov "$OUT" >/dev/null
    echo "OK: $OUT"
fi
