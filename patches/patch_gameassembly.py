#!/usr/bin/env python3
"""Static patches to the macOS-built GameAssembly (retagged to iOS) for Big Walk 1.6.0
(build 20260930162358). Offsets are file offsets == __TEXT vm offsets in this dylib.

Steam is not running (src/plugins/steam_api_shim.c makes SteamAPI_Init fail), so SteamManager.Initialized
is false and the game skips most of its Steam code by itself. What remains:
  - places that wait for Steam or use EOS only when Steam is up: EOS setup, the network transport
  - places that use Steam without checking: log-in ticket and name, the connection monitor, rich
    presence (friends), ticket cleanup
  - Rewired: use its Apple GameController backend (IOKit HID is refused by the iOS sandbox)

Each entry is (offset, expected original bytes, replacement); re-running is a no-op.
"""
import struct, sys


def words(*w): return struct.pack(f'<{len(w)}I', *w)


RET = words(0xD65F03C0)
MOV_W0_0, MOV_W0_1 = words(0x52800000), words(0x52800020)
RETURN_TRUE = MOV_W0_1 + RET

def b(pc, target): return words(0x14000000 | (((target - pc) >> 2) & 0x3FFFFFF))


SET_TO_BOTH_TRANSPORTS = 0xb61e18   # NetworkMinder.SetToBothTransports: EOS + IP

PATCHES = [
    # --- start-up and online play without Steam -------------------------------------------------
    # EOSProjectManager.Setup waits until SteamManager.Initialized before setting up EOS; don't wait
    # (the wait condition, <>c.<Setup>b__24_0 -> true).
    (0xa7daac, words(0xD2800000, 0x14009840), RETURN_TRUE),
    # NetworkMinder uses the EOS transport only when Steam is up, otherwise IP only. Use EOS + IP.
    (0xb61d18, words(0xA9BE4FF4), b(0xb61d18, SET_TO_BOTH_TRANSPORTS)),   # SetHostTransport
    (0xb61d98, words(0xA9BE4FF4), b(0xb61d98, SET_TO_BOTH_TRANSPORTS)),   # SetPlatformTransport
    (0xb629b8, words(0x97FD047E), MOV_W0_1),   # StartHost: "if (SteamManager.Initialized) SetToBothTransports()"

    # --- log in to EOS with a Device ID instead of a Steam ticket -------------------------------
    # EOSProjectManager.AuthenticateUser: skip the Steam ticket task (token = null) and take the
    # existing EOSLogin path with the Device ID credential type.
    (0xa7e7cc, words(0x97FFF9B2, 0xB4001C00), words(0xAA1F03F5, 0x14000012)),
    # EOS requires a display name: Application.productName instead of SteamFriends.GetPersonaName.
    (0xa7e81c, words(0x940B871E), words(0x950A2502)),
    (0xa7e868, words(0x52800241), words(0x52800141)),
    # SteamUser.CancelAuthTicket -> ret. Called from the EOS login callback, where its "Steam not
    # initialized" exception would terminate the app (no unwinding through the EOS SDK).
    (0xd997a0, words(0xA9BD57F6), RET),

    # --- no Steam connection monitor ------------------------------------------------------------
    # GlobalNetworkMonitor.Awake adds a SteamNetworkMonitor; take the game's own "No networkMonitor
    # component instanced for the current setup" path instead (IsOnline is then always true).
    (0x42e18bc, words(0x97402F68), b(0x42e18bc, 0x42e1938)),

    # --- rich presence without Steam friends ----------------------------------------------------
    # The game always creates a SteamPresence (12 places use it without a null check). Keep it, minus
    # the parts that talk to Steam:
    (0x42de278, words(0x972AFE69), MOV_W0_0),            # .ctor: SteamUtils.GetAppID() -> 0
    (0x42e0878, words(0xD10203FF), RET),                 # Refresh (Steam friends list; called by Init)
    (0x42e0b3c, words(0xD10183FF), words(0x17FFFE27)),   # SetPresenceData -> BasePresence.ConnectionInit (completed UniTask)
    (0x42e0d74, words(0xA9BD57F6), words(0x17FFFD99)),   # ClearPresenceData -> same

    # --- controllers ----------------------------------------------------------------------------
    # Rewired ConfigVars.GetPlatformVar_useAppleGameController -> true (instead of IOKit HID).
    (0x3ff7e50, words(0xA9BD57F6, 0xA9014FF4), RETURN_TRUE),
]

path = sys.argv[1]
data = bytearray(open(path, 'rb').read())
for off, old, new in PATCHES:
    cur = bytes(data[off:off + len(old)])
    if cur == new:
        continue
    assert cur == old, f'unexpected bytes at {off:#x}: {cur.hex()}'
    data[off:off + len(new)] = new
open(path, 'wb').write(data)
print(f'patched {len(PATCHES)} site(s) in {path}')
