#!/usr/bin/env python3
"""Launch Big Walk on the iPhone and show its output.

usage: device/run.py [seconds] [KEY=VALUE ...]     KEY=VALUE pairs are set in the app's environment
  build/device-run.log     the app's stdout / stderr
  build/device-syslog.log  system log lines about the app (jetsam, watchdog, crashes)
Runs until the app exits, the time limit passes, or Ctrl-C; the app is stopped with it (its output
goes to this script, and nothing would read it afterwards, so the app would block on its next log line).
To play without a time limit or logs, start the app from the home screen.
"""
import asyncio, sys
from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl
from pymobiledevice3.services.os_trace import OsTraceService
from common import BUILD, BUNDLE_ID, connected_device, require

args = sys.argv[1:]
SECS = float(args.pop(0)) if args and "=" not in args[0] else None
ENV = dict(a.split("=", 1) for a in args)
SYSLOG_KEYS = ("BigWalk", "jetsam", "Jetsam", "memorystatus", "watchdog", "termination", "Termination",
               "crash", "Crash", "8badf00d", "per-process-limit")


async def pump_output(process, log):
    async for event in process:
        line = event.message.rstrip()
        print(line, flush=True)
        log.write(line + "\n"); log.flush()


async def pump_syslog(device, log):
    async with OsTraceService(device) as trace:
        async for e in trace.syslog():
            msg = f"{e.timestamp} {e.filename.split('/')[-1] if e.filename else '?'}[{e.pid}] {e.message}"
            if any(k in msg for k in SYSLOG_KEYS):
                log.write(msg.replace("\n", " ")[:600] + "\n"); log.flush()


async def main() -> None:
    require("DEVICE_BUNDLE_ID")
    BUILD.mkdir(exist_ok=True)
    with open(BUILD / "device-run.log", "w") as run_log, open(BUILD / "device-syslog.log", "w") as sys_log:
        async with connected_device() as device:
            syslog = asyncio.create_task(pump_syslog(device, sys_log))
            async with DvtProvider(device) as dvt, ProcessControl(dvt) as process:
                pid = await process.launch(BUNDLE_ID, environment=ENV or None)
                print(f"launched {BUNDLE_ID} (pid {pid})", flush=True)
                try:
                    await asyncio.wait_for(pump_output(process, run_log), timeout=SECS)
                except asyncio.TimeoutError:
                    pass
                finally:
                    try:
                        await process.kill(pid)
                    except Exception:
                        pass   # already gone
            syslog.cancel()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
