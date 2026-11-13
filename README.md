# Big Walk on Unity's iOS player

This project runs the **macOS** build of [Big Walk](https://store.steampowered.com/app/1478500/) (1.6.0,
Unity 6000.3.17f1, IL2CPP) on Unity's **iOS** player, without the game's source.

The game's compiled code (`GameAssembly`) and data are linked against Unity's iOS player library and
Xcode trampoline. They are unchanged apart from a few byte-checked patches. Native shims cover what the
desktop game expects but the iOS player doesn't provide.

It runs in two places:

- **Apple Silicon Mac**, as a "Designed for iPad" app. Keyboard, mouse with pointer lock, controllers
  and voice chat all work.
- **iPhone** (tested on iPhone 16, iOS 27). It has on-screen touch controls, the software keyboard,
  controllers, voice chat and online play. With an external display (USB-C or AirPlay), the game fills
  that screen and the iPhone becomes the controller and trackpad.

Online play uses Epic Online Services (EOS), the same service the game already uses for lobbies. Steam is
not part of the app: a stand-in `steam_api` reports that Steam isn't running, and the game takes its own
"no Steam" paths.

> **Unofficial.** This is an independent experiment and is not affiliated with or endorsed by House
> House, Unity or Epic Games. **No game files are included.** You need your own copy of Big Walk for
> macOS. The scripts read it from your Steam folder and build the app locally. Don't redistribute the
> built apps.

## Requirements

- An Apple Silicon Mac with Xcode (iOS 27 SDK) and Python 3.
- **Big Walk 1.6.0 for macOS** (Steam). Every patch checks the bytes it changes, so other versions are
  rejected rather than broken.
- **Unity 6000.3.17f1 iOS Build Support**. Use either of these:
  - an editor installed with Unity Hub with the iOS module:
    `/Applications/Unity/Hub/Editor/6000.3.17f1/PlaybackEngines/iOSSupport`
  - the installer package `UnitySetup-iOS-Support-for-Editor-6000.3.17f1.pkg` from the Unity download
    archive, expanded with `pkgutil --expand-full <pkg> unity-ios`. Its folder is
    `unity-ios/TargetSupport.pkg.tmp/Payload/iOSSupport`.
- An **Apple Developer account**, for signing (development profiles; see [Signing](#signing)).
- For the iPhone only:
  - **EOS SDK for iOS 1.19.0.3** (`EOSSDK.framework`), either from the Epic Developer Portal or from
    [PlayEveryWare's EOS plugin for Unity](https://github.com/PlayEveryWare/eos_plugin_for_unity) 6.0.2
    at `Assets/Plugins/iOS/EOSSDK.framework`.
  - [pymobiledevice3](https://github.com/doronz88/pymobiledevice3) with a RemotePairing record for the
    phone. It works over the local network or a VPN such as Tailscale.
- Optional: [UnityPy](https://github.com/K0lb3/UnityPy), to extract the game's icon font for the touch
  controls. Without it they use SF Symbols.

## Setup

```sh
cp config.example.sh config.sh     # then fill in paths, signing identity, profiles, iPhone address
```

`config.sh` is git-ignored. Every setting can also be passed as an environment variable.

## Build and run

### In Xcode (iPhone)

1. Fill in `config.sh` (the game, Unity's iOS support and the iOS EOS SDK; see [Setup](#setup)).
2. Put your team and bundle ID in `xcode/Local.xcconfig` (git-ignored):

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   PRODUCT_BUNDLE_IDENTIFIER = com.example.bigwalk
   ```

3. Open `BigWalk.xcodeproj`, pick the iPhone, and Run.

- Xcode signs automatically. The entitlements ask for the increased-memory-limit capabilities, which
  Xcode adds to the app ID.
- The first build prepares Unity's player and the game (`tools/prepare_player.sh`, a few minutes); later
  builds only redo what changed. Our Swift code (`src/`) builds as an ordinary app target.
- The app carries the game's 3.4 GB of data, so the first install takes a while. With `BW_SLIM = YES` in
  `xcode/Local.xcconfig` it leaves the large files out and reads them from Documents/Data
  (`device/push_data.py`). Data already in Documents/Data is used in preference to the app's.
- `project.yml` is the XcodeGen spec of the project; run `xcodegen` after changing it.

### With the scripts

```sh
# Mac
./build.sh && ./package_mac.sh && ./run_mac.sh

# iPhone
./build.sh && SLIM=1 ./package_device.sh   # ~185 MB app; the 3.4 GB of data is copied separately
device/install.py                          # install the app
device/push_data.py                        # copy the data to the app's Documents (first time: 3.4 GB)
device/run.py                              # launch and stream the output (also build/device-run.log)
```

- Without `SLIM=1`, the data is inside the app (3.6 GB to install every time).
- With `SLIM=1`, re-run `device/push_data.py` after each repackage. It skips the large files that are
  already on the phone and re-sends only the small ones (~25 MB).
- `device/pull_crashes.py` copies crash and out-of-memory (jetsam) reports to `build/device-crashes`.

Optional, once, for the touch controls' menu, chat and mute icons:

```sh
python3 -m venv build/venv && build/venv/bin/pip install UnityPy
build/venv/bin/python tools/extract_icon_font.py   # -> build/assets/HouseHouseIcons.ttf, takes a few minutes
```

## Signing

| | Bundle ID | Profile |
|---|---|---|
| Mac | `MAC_BUNDLE_ID` | iOS App Development profile that includes this Mac's device ID |
| iPhone | `DEVICE_BUNDLE_ID` | iOS App Development profile with **Increased Memory Limit** and **Extended Virtual Addressing** |

The iPhone build needs the memory capabilities. Without them, iOS kills the game at 3.4 GB, while it needs
about 5 GB in a world. The quickest way to get such a profile is to let Xcode create it:

```sh
cd tools/profilegen && DEVICE_BUNDLE_ID=com.example.bigwalk TEAM_ID=ABCDE12345 xcodegen   # needs xcodegen
open BigWalkProfile.xcodeproj    # build once to your iPhone, then point DEVICE_PROFILE at the profile
                                 # in ~/Library/Developer/Xcode/UserData/Provisioning Profiles
```

## Layout

```
config.example.sh      settings template (copy to config.sh)
env.sh                 shared by the scripts: settings, data copy, icon, signing
build.sh               compile our code (swiftc) and link it with the prepared player -> app for the package scripts
BigWalk.xcodeproj      Xcode project (generated from project.yml by XcodeGen); settings in xcode/
package_mac.sh         Mac: Info.plist, data, plugins, icon, signing ("Designed for iPad" wrapper)
run_mac.sh             Mac: register with LaunchServices and launch; passes BW_* variables on
run_sim.sh             iOS Simulator (e.g. iPhone Duo): the device app retagged to the simulator, data, launch
package_device.sh      iPhone: plain app, iOS EOS SDK + proxy, data, signing
retag_plugins.sh       the game's macOS native plugins -> arm64, platform retagged to iOS

src/                     our code, all Swift (UI in SwiftUI)
  Bridge.h               what Swift sees of the C / C++ / Objective-C side: il2cpp API, trampoline,
                         player functions (by mangled name)
  main.swift             single-binary entry point
  Shims.swift            start-up hook, internal-call overrides, audio plugin, microphone, OpenSSL trust
  Il2Cpp.swift           calling managed code through the il2cpp API
  InputShim.swift        keyboard, mouse, pointer lock -> Unity's input manager
  TouchControls.swift    on-screen controls (iPhone; SwiftUI)
  DeviceTuning.swift     texture memory budget, landscape, frame rate, resolution choices
  ExternalDisplay.swift  game on an external display, trackpad on the iPhone (SwiftUI)
  FoldLayout.swift       iPhone Duo: game above the fold, controls below; slides down for menus when folded
  MouseCursor.swift      mouse in the game's menus; the game's cursor where iOS draws no pointer (SwiftUI)
  plugins/SteamAPI.swift         stand-in steam_api: Steam is not running
  plugins/EOSDeviceIdShim.swift  EOS proxy: creates the Device ID before login (EOSTypes.h: SDK types)

patches/
  trampoline.diff        changes to Unity's trampoline (applied to a copy in build/tramp)
  patch_player.py        libiPhone-lib.a: accept data built for macOS
  patch_gameassembly.py  GameAssembly: online over EOS without Steam, Rewired backend (14 sites, see the file)
  patch_eos_name.py      point the game's EOS P/Invokes at the EOS proxy

device/                  iPhone over pymobiledevice3: install, push_data, run, pull_crashes
tools/
  gen_registration.py    engine module / internal-call registration (run by build.sh)
  extract_icon_font.py   the game's icon font, for the touch controls
  prepare_player.sh      Unity's trampoline (patched) + registration compiled, patched player library,
                         GameAssembly retagged + patched, the game's data -> build/player (build.sh, Xcode)
  xcode_embed.sh         Xcode build phase: frameworks, plugins, EOS SDK + proxy, data and icon into the app
  check_ios_imports.py   check a Mach-O's imports against the iOS SDK
  profilegen/            placeholder app for creating the iPhone provisioning profile
```

## How it works

### Running macOS game code on the iOS player

| Problem | Fix |
|---|---|
| The iOS player normally registers only the engine modules and internal calls the game uses (code stripping) | `tools/gen_registration.py` registers all of them: 76 modules and about 10.8k internal calls |
| The data is built for macOS (build target 2) | `patch_player.py`: `SerializedFile::ReadMetadata` accepts it and treats it as iOS |
| GameAssembly and the native plugins are macOS dylibs | arm64 slice, `LC_BUILD_VERSION` retagged to iOS (Steam's library is replaced by the stand-in, not shipped). The Dissonance audio plugin is loaded and registered with `UnityRegisterAudioPlugin` |
| `Application.platform` is now `IPhonePlayer`, and the game ships no working iOS EOS settings | The data copy's `eos_ios_config.json` takes the client and deployment from `eos_macos_config.json` (data only; the game's files are untouched) |
| `Screen.mainWindowDisplayInfo` is desktop-only and missing from the iOS player | Implemented in `Shims.swift` from `UIScreen` |
| `Microphone.Start` blocks the main thread on the permission prompt | Permission is requested asynchronously at launch |
| macOS only runs iOS apps it knows about | A LaunchServices "Designed for iPad" wrapper (`Wrapper/` + `WrappedBundle`) |

### Input

- **Keyboard**: UIPress events and `GCKeyboard` feed `UnitySetKeyboardKeyState`, so key releases are
  real. Typed characters go to the IMGUI event queue.
- **Mouse in menus**: the game's UI (Rewired's input module) needs several things before it uses a
  mouse:
  - Unity has to report a mouse. The iOS player reports none, so `Input.mousePresent` is overridden
    while a mouse or the external-display trackpad is in use.
  - On touch devices the module ignores the mouse unless `allowMouseInputIfTouchSupported` is set. The
    shim sets it while a pointer is in use.
  - The module also follows the game's virtual pointer (a Rewired PlayerMouse). Rewired never attaches it
    to the hardware pointer on iOS, so the shim puts it on the real pointer position every frame.
- **Mouse (Mac)**: an AppKit `NSEvent` monitor writes buttons, raw deltas and scroll into the player's
  input manager; UIKit would only report a click once the button is released. A locked cursor
  (`Cursor.lockState`) detaches and hides the system cursor.
- **Controllers**: Rewired's macOS backend uses IOKit HID, which the iOS sandbox refuses. A patch selects
  Rewired's Apple GameController backend instead.
- **Touch (iPhone)**: on-screen controls drawn in the game's hand-drawn style, icons only:
  - a floating move stick on the left, and drag-to-look on the right
  - buttons for jump, use, drop, crouch, sit, sprint and wave left/right
  - menu, chat and mute buttons. They use the game's icon font when it has been extracted, and the mute
    icon follows the voice chat state.
  - Most buttons drive a hidden `GCVirtualController`, which the game sees as a normal gamepad.
    Actions with no virtual-controller element (sprint, sit, menu, chat) are sent as keys.
  - The controls appear only while touch is the active input, no physical controller is connected, and
    the game has locked the cursor (in play, not in menus).
- **Text fields**: the game sees the real platform (iPhone), so TextMeshPro and uGUI open the software
  keyboard as they would in an iOS build. The trampoline retries focus once if the keyboard doesn't take
  first responder.

### iPhone specifics

- **Memory**:
  - The profile's memory capabilities raise the per-app limit from 3.4 GB to 6.6 GB.
  - Texture mip limit 2 is applied before the first level loads.
  - It stays fixed when the graphics quality changes, because re-uploading every texture at runtime
    briefly doubles texture memory.
- **Data**: the trampoline reads `Documents/Data` when present, so app reinstalls stay small (`SLIM=1`).
- **EOS**:
  - The iOS EOS SDK replaces the macOS one.
  - Its OpenSSL has its build machine's CA path compiled in, so `SSL_CERT_FILE` points at a CA bundle
    shipped in the app; without it, the EOS lobby and messaging WebSockets fail TLS.
  - On both Mac and iPhone, the game's P/Invokes load a small proxy (`libEOSSDK-DeviceIdShim`) that re-exports the SDK. Before a
    Device ID login, the proxy creates the Device ID; the game left that step to platform code that
    doesn't run here.
- **External display**: iOS hands the screen to the app instead of mirroring because Info.plist declares
  an external-display scene and, from iOS 27, Unity's view controller registers it as a scene accessory.
  - That registration only lasts while the registering view controller is on the iPhone, so Unity's
    view sits in a container view (a one-line trampoline change), and only Unity's view moves to the
    external screen, where it is rendered at that screen's resolution.
  - The iPhone shows the touch controls in play. In menus it becomes a trackpad: one finger moves the
    cursor, tap clicks, hold then move drags, and two fingers scroll. The software keyboard stays on the
    iPhone. Everything moves back when the display is disconnected.
  - The cursor is the game's own, its player settings' default cursor. Desktop players hand that texture
    to the OS. The iOS player never loads it, so the shim follows the reference in the player settings,
    has the engine load the texture from the game's data, and draws it at the pointer.
- **iPhone Duo** (foldable, iOS 27.1): with the inner screen in portrait (fold horizontal), the game sits
  above the fold and the touch controls below it, folded or flat. Folded (the laptop posture: hinge partly
  open), the game slides down into the lower half for menus, where it can be touched, and back up for
  play, when opened flat, or when the software keyboard comes up. The hinge comes from
  `UIHingeInteraction`, the fold from the screen's division region. While split there is no requested
  rendering size: Unity turns any requested size portrait while the interface is portrait.
- **Software keyboard**: the touch controls hide while it is up, so its Done / Cancel buttons can be
  reached. Done (or Return) also presses Enter: the game sends chat and posts on the Enter key.
- **Frame rate**: the iOS player runs at 30 fps unless `Application.targetFrameRate` is set (the game
  never sets it) and it honours `QualitySettings.vSyncCount`, which the game's quality levels set to 2.
  iOS always syncs to the display, so vSync is kept off and the frame rate defaults to the display's
  maximum. Unity still lowers it when the device gets hot (30 fps at "serious", 15 at "critical").
- **Resolution**: the game's own resolution setting gets steps of the current screen's native size
  (100/85/70/50 %). A lower one lowers the view's scale, so the drawable is that size and iOS scales it up
  with filtering. The choice is saved as that fraction and restored at launch (desktop players save it
  themselves; the iOS player doesn't). Moving to or from an external display goes back to that screen's
  full resolution.
- **Voice chat audio**: while the microphone is on, iOS would route game audio to the earpiece. The
  shim adds the speaker and Bluetooth A2DP options that Unity's iOS player setting would have set.
- **Orientation**: forced to landscape (on iPhone Duo, portrait too while the inner screen is open). The
  game's iOS player settings carry Unity's portrait default.

### GameAssembly patches

`patches/patch_gameassembly.py` patches 14 places. Each one checks the original bytes first, so
re-running it is safe.

Steam is not running, so the game already skips most of its Steam code. The patches cover the places
that don't:

- EOS setup waits for Steam, and the network uses the EOS transport only when Steam is up. The patches
  remove the wait and use EOS + IP regardless.
- Some code uses Steam without checking first:
  - EOS login uses a Device ID (with the product name as display name) instead of a Steam ticket.
  - No Steam connection monitor is added; the game's own "no monitor" path then reports online.
  - Rich presence keeps its object, minus the calls to Steam friends.
- Rewired uses its Apple GameController backend.

## Runtime options

`run_mac.sh` and `run_sim.sh` pass every `BW_*` environment variable to the app. On the iPhone, give them to
`device/run.py` as `KEY=VALUE` arguments.

| Variable | Effect |
|---|---|
| `BW_MOUSE_SCALE` | mouse delta multiplier (default 1) |
| `BW_TEX_MIP_LIMIT` | texture mip limit (default 2 on iPhone, 0 on Mac); also Info.plist `BWTextureMipLimit` |
| `BW_KEEP_ORIENTATION=1` | don't force landscape |
| `BW_TOUCH_CONTROLS=always\|off` | override when the touch controls are shown |
| `BW_LOOK_SCALE` | touch look sensitivity (default 1.6) |
| `BW_IGNORE_CONTROLLERS=1` | treat controllers as absent (e.g. the simulator's own gamepad) |

## Changing the trampoline

`build.sh` copies Unity's `Trampoline/Classes` to `build/tramp` and applies `patches/trampoline.diff`.
After editing files there, regenerate the diff from a pristine copy:

```sh
mkdir -p /tmp/t && cp -R "$UNITY_IOS_SUPPORT/Trampoline/Classes" /tmp/t/a && cp -R build/tramp /tmp/t/b
rm /tmp/t/b/.patched; (cd /tmp/t && diff -ruN a b) > patches/trampoline.diff
```

## Known limitations

- **Crossplay with the Steam build** works only where the Steam build can reach EOS. The Steam macOS
  build's EOS SDK looks for its CA bundle at `/usr/local/ssl/cert.pem`. On a Mac without that file, its
  lobby WebSocket fails TLS, and players can't join each other's lobbies by code in either direction.
- **Achievements, Steam friends and invites** are unavailable.
- **A mouse on an iPhone** isn't supported. iPhone only takes a mouse through AssistiveTouch, which
  shows its own pointer (it can't be hidden or locked) and delivers clicks as touches. Mice work on iPad
  and Mac.
- **Game updates** move the patched code. The scripts refuse a different build until the patch offsets
  are updated.

## License

The code in this repository is MIT licensed (see `LICENSE`). Big Walk, Unity, the EOS SDK and Steamworks
are not included and belong to their respective owners.
