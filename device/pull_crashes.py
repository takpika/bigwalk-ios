#!/usr/bin/env python3
"""Copy Big Walk crash and jetsam (out-of-memory) reports from the iPhone to build/device-crashes."""
import asyncio
from pymobiledevice3.services.crash_reports import CrashReportsManager
from common import BUILD, connected_device

OUT = BUILD / "device-crashes"


async def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    async with connected_device() as device, CrashReportsManager(device) as crash:
        await crash.flush()
        entries = await crash.ls("/", depth=1)
        print("\n".join(sorted(e for e in entries if "BigWalk" in e or "Jetsam" in e)[-20:]), flush=True)
        await crash.pull(str(OUT), "/", match=r"(BigWalk|JetsamEvent).*", progress_bar=False)
    print("copied to", OUT)


if __name__ == "__main__":
    asyncio.run(main())
