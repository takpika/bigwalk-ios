#!/usr/bin/env python3
"""Extract the game's icon font (HouseHouseIcons) from its data into build/assets/HouseHouseIcons.ttf.

The touch controls draw their menu / chat / mute icons with it; without it they fall back to SF Symbols.
It is part of the game, so it is not included in this repository.

usage:  python3 -m venv build/venv && build/venv/bin/pip install UnityPy
        build/venv/bin/python tools/extract_icon_font.py ["/path/to/Big Walk.app"]   (default: GAME_APP)
Reading data.unity3d (3.4 GB) takes several minutes.
"""
import subprocess, sys
from pathlib import Path

import UnityPy

ROOT = Path(__file__).resolve().parent.parent
FONT_NAME = "HouseHouseIcons-Regular v4"
OUT = ROOT / "build/assets/HouseHouseIcons.ttf"


def game_app() -> Path:
    if len(sys.argv) > 1:
        return Path(sys.argv[1])
    out = subprocess.run(["bash", "-c", f'. "{ROOT}/env.sh"; printf %s "$GAME_APP"'], capture_output=True, text=True)
    return Path(out.stdout)


def main() -> None:
    data = game_app() / "Contents/Resources/Data/data.unity3d"
    if not data.is_file():
        raise SystemExit(f"not found: {data}")
    print(f"reading {data} ...", flush=True)
    for obj in UnityPy.load(str(data)).objects:
        if obj.type.name != "Font":
            continue
        font = obj.read()
        if font.m_Name == FONT_NAME and font.m_FontData:
            OUT.parent.mkdir(parents=True, exist_ok=True)
            OUT.write_bytes(bytes(font.m_FontData))
            print(f"wrote {OUT} ({OUT.stat().st_size} bytes)")
            return
    raise SystemExit(f"font {FONT_NAME!r} not found")


if __name__ == "__main__":
    main()
