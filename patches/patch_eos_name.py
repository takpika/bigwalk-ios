#!/usr/bin/env python3
"""Point the macOS build's EOS P/Invokes (GameAssembly + metadata) at the EOS proxy,
libEOSSDK-DeviceIdShim (src/plugins/eos_login_shim.c), which re-exports the real SDK.

The replacement has the same byte length as the original name.
usage: patch_eos_name.py <GameAssembly> <global-metadata.dat>
"""

from pathlib import Path
import sys

OLD = b"libEOSSDK-Mac-Shipping"
NEW = b"libEOSSDK-DeviceIdShim"
assert len(OLD) == len(NEW)


def patch(path: Path, expected: int) -> None:
    data = path.read_bytes()
    if data.count(NEW) == expected and data.count(OLD) == 0:
        return
    count = data.count(OLD)
    if count != expected:
        raise SystemExit(f"{path}: expected {expected} EOS names, found {count}")
    path.write_bytes(data.replace(OLD, NEW))
    print(f"retargeted {count} EOS name(s) in {path}")


if __name__ == "__main__":
    patch(Path(sys.argv[1]), 1)
    patch(Path(sys.argv[2]), 2)
