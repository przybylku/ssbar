#!/usr/bin/env python3
"""Package SSBar.app into a styled DMG using dmgbuild.

Headless-friendly: dmgbuild writes the .DS_Store (icon positions, background
picture, window settings) directly, so no Finder/AppleScript is involved —
works identically on a laptop and in CI.

Usage: dmg_pack.py <version>
Reads build/SSBar.app, build/dmg-stage/ (README-FIRST.txt, .background/bg.png),
writes build/SSBar-<version>.dmg.
"""

import pathlib
import shutil
import sys

import dmgbuild

ROOT = pathlib.Path(__file__).resolve().parent.parent


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: dmg_pack.py <version>", file=sys.stderr)
        return 2
    version = sys.argv[1]

    app = ROOT / "build" / "SSBar.app"
    stage = ROOT / "build" / "dmg-stage"
    readme = stage / "README-FIRST.txt"
    background = stage / ".background" / "bg.png"
    out = ROOT / "build" / f"SSBar-{version}.dmg"

    if not app.is_dir():
        print(f"error: {app} missing — run scripts/build-app.sh first", file=sys.stderr)
        return 1

    # dmgbuild copies what it needs itself; stage everything next to it
    shutil.rmtree(stage, ignore_errors=True)
    stage.mkdir(parents=True)
    readme_src = ROOT / "scripts" / "dmg-readme.txt"
    readme.write_text(readme_src.read_text())

    bg_src = ROOT / "build" / "dmg-bg.png"
    if not bg_src.is_file():
        # fall back to a plain color-free build if the background is missing
        background = None
    else:
        (stage / ".background").mkdir()
        shutil.copy(bg_src, background)

    settings = {
        "filename": str(out),
        "volume_name": "SSBar",
        "format": "UDZO",
        "size": None,  # auto
        "files": [str(app), str(readme)],
        "symlinks": {"Applications": "/Applications"},
        "icon_locations": {
            "SSBar.app": (180, 100),
            "Applications": (480, 100),
            "README-FIRST.txt": (330, 250),
        },
        "icon_size": 96,
        "text_size": 12,
        "window_rect": ((100, 100), (660, 400)),
        "default_view": "icon-view",
        "include_icon_view_options": True,
        "include_list_view_options": False,
        "show_icon_preview": True,
    }
    if background is not None:
        settings["background"] = str(background)

    dmgbuild.build_dmg(filename=str(out), volume_name="SSBar", settings=settings)
    print(f"OK: {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
