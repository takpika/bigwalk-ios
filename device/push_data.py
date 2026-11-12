#!/usr/bin/env python3
"""Copy the game data (build/device/Data, from package_device.sh) to the app's Documents/Data on the iPhone.

Resumable: large files already present with the same size are skipped, so an interrupted push can
just be re-run. Small files (metadata, configs; ~25 MB in all) are always re-sent, since packaging
patches some of them without changing their size.
"""
import asyncio, posixpath, time
from pymobiledevice3.services.house_arrest import HouseArrestService
from common import BUILD, BUNDLE_ID, connected_device, require

SRC = BUILD / "device/Data"
DST = "/Documents/Data"
SMALL = 64 << 20

async def main() -> None:
    require("DEVICE_BUNDLE_ID")
    if not SRC.is_dir():
        raise SystemExit(f"not found: {SRC} (run ./package_device.sh)")
    files = [p for p in sorted(SRC.rglob("*")) if p.is_file() or p.is_symlink()]
    total = sum(p.stat().st_size for p in files if p.is_file() and not p.is_symlink())
    print(f"{len(files)} files, {total/1e9:.2f} GB from {SRC}", flush=True)
    async with connected_device() as device:
        async with await HouseArrestService.create(device, BUNDLE_ID) as afc:
            done = 0; t0 = time.time()
            for p in files:
                rel = p.relative_to(SRC).as_posix(); remote = posixpath.join(DST, rel)
                if p.is_symlink():   # il2cpp_data -> Managed : AFC can't make symlinks; copy is handled by the target files
                    continue
                size = p.stat().st_size
                try:
                    if size >= SMALL:
                        st = await afc.stat(remote)
                        if int(st.get("st_size", -1)) == size:
                            done += size; continue
                except Exception:
                    pass
                await afc.makedirs(posixpath.dirname(remote))
                await afc.push(str(p), remote, progress_bar=size > 64 << 20)
                done += size
                el = time.time() - t0
                print(f"  {rel} ({size/1e6:.0f} MB)  {done/1e9:.2f}/{total/1e9:.2f} GB  {done/1e6/max(el,1):.1f} MB/s", flush=True)
    print("push complete", flush=True)

if __name__ == "__main__":
    asyncio.run(main())
