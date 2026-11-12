"""Shared settings and the iPhone connection for the device/ scripts.

Settings come from config.sh (see config.example.sh). The iPhone is reached with pymobiledevice3 over a
RemotePairing link (the phone's remote pairing service on the local network or a VPN such as Tailscale);
pair it once with pymobiledevice3 first.
"""
import os, subprocess
from contextlib import AsyncExitStack, asynccontextmanager
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"


def _load_config() -> dict:
    keys = ("DEVICE_BUNDLE_ID", "IPHONE_UDID", "IPHONE_HOST", "IPHONE_PORT")
    script = f'. "{ROOT}/env.sh"; ' + "; ".join(f'printf "%s\\0" "${k}"' for k in keys)
    values = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=True).stdout.split("\0")
    return dict(zip(keys, values))


CONFIG = _load_config()
BUNDLE_ID = CONFIG["DEVICE_BUNDLE_ID"]


def require(*keys: str) -> None:
    missing = [k for k in keys if not CONFIG.get(k)]
    if missing:
        raise SystemExit(f"set {', '.join(missing)} in config.sh (see config.example.sh)")


@asynccontextmanager
async def connected_device():
    """A RemoteServiceDiscoveryService for the configured iPhone (userspace tunnel, no root needed)."""
    require("IPHONE_UDID", "IPHONE_HOST")
    from pymobiledevice3.remote import tunnel_service
    from pymobiledevice3.remote.remote_service_discovery import RemoteServiceDiscoveryService
    from pymobiledevice3.remote.userspace_tunnel import UserspaceDialPlane

    async with AsyncExitStack() as stack:
        tunnel_service.USE_USERSPACE_TUNNEL = True
        service = await tunnel_service.create_core_device_tunnel_service_using_remotepairing(
            CONFIG["IPHONE_UDID"], CONFIG["IPHONE_HOST"], int(CONFIG["IPHONE_PORT"] or 49152), autopair=False
        )
        stack.push_async_callback(service.close)
        tunnel = await stack.enter_async_context(service.start_tcp_tunnel())
        network = tunnel.client.tun
        network.set_peer(tunnel.address)
        dial_plane = await stack.enter_async_context(UserspaceDialPlane(network, tunnel.address))
        device = RemoteServiceDiscoveryService(
            (tunnel.address, tunnel.port), open_connection=dial_plane.dial, auxiliary_metadata=tunnel.auxiliary_metadata
        )
        stack.push_async_callback(device.close)
        await device.connect()
        print(f"connected: {device.product_type} iOS {device.product_version}", flush=True)
        yield device
