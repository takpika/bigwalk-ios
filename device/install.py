#!/usr/bin/env python3
"""Install build/device/BigWalk.app on the iPhone (streamed; no staging copy on the phone)."""
import asyncio
from pymobiledevice3.services.streaming_zip_conduit import StreamingZipConduitService
from common import BUILD, connected_device

APP = BUILD / "device/BigWalk.app"


async def main() -> None:
    if not APP.is_dir():
        raise SystemExit(f"not found: {APP} (run ./package_device.sh)")
    async with connected_device() as device, StreamingZipConduitService(device) as conduit:
        await conduit.install(APP, developer=True, handler=lambda p: print(f"\rinstalling: {p}%", end="", flush=True))
    print("\ninstalled", flush=True)


if __name__ == "__main__":
    asyncio.run(main())
