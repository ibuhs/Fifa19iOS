<div align="center">

# Fifa19iOS

**FIFA 19 Legacy Edition for Xbox 360, recompiled to native ARM64 and running on an iPhone.**

![Platform](https://img.shields.io/badge/platform-iOS%2026-black)
![CPU](https://img.shields.io/badge/CPU-native%20ARM64-blue)
![Graphics](https://img.shields.io/badge/graphics-direct%20Metal-orange)
![Frame rate](https://img.shields.io/badge/iPhone%20Duo-60%20FPS-brightgreen)
![Status](https://img.shields.io/badge/status-experimental-yellow)

</div>

This is an experimental static recompilation of the Xbox 360 release of FIFA 19 Legacy Edition, built with [ReXGlue](https://github.com/rexglue/rexglue-sdk). The game's PowerPC code is translated to C++ ahead of time and compiled for the phone, so no CPU is emulated at run time. Graphics go straight to Metal through the [XeniOS](https://github.com/xenios-jp/XeniOS) renderer. It runs at 60 FPS on an iPhone Duo.

This repository holds only the build recipe, the iOS app shell, the Metal driver glue and the runtime patches. It contains no game code or assets. You need your own disc image and your own iOS signing.

## Contents

- [Status](#status)
- [How it works](#how-it-works)
- [What you need](#what-you-need)
- [Build](#build)
- [Install and run](#install-and-run)
- [Controls, HUD and settings](#controls-hud-and-settings)
- [Performance](#performance)
- [Technical notes](#technical-notes)
- [Repository layout](#repository-layout)
- [License](#license)

## Status

| Area | State |
| --- | --- |
| Boot, title screen, menus | Working |
| 3D pitch (pre-match practice arena) | Renders correctly on macOS |
| Frame rate | 60 FPS on an iPhone Duo outside loading, see [Performance](#performance) |

A full match has not been played through yet, and the touch layout has not been tuned for this game.

## How it works

```mermaid
flowchart LR
    A[default.xex + 3 DLLs<br/>PowerPC] -->|ReXGlue codegen| B[458 C++ files]
    B -->|clang, ARM64| C[Native game code<br/>app + 3 libraries]
    C --> D[ReXGlue runtime<br/>kernel, XAM, files, audio, input]
    C --> E[Xenos GPU emulation]
    E -->|direct Metal driver| F[iPhone GPU]
```

| Layer | Approach |
| --- | --- |
| CPU | Recompiled ahead of time to native ARM64. Nothing is interpreted or JIT-compiled. |
| GPU | Emulated. Xbox 360 graphics commands and shaders are translated straight to Metal by the bundled driver. |
| System | Reimplemented. ReXGlue provides the Xbox kernel, XAM, file system, audio and input. |

### Direct Metal driver

The app renders straight to Metal, without Vulkan or MoltenVK, using the XeniOS renderer packaged as a ReXGlue graphics driver in [metal-driver](metal-driver). It is the same driver as in [RivalsiOS](https://github.com/ibuhs/RivalsiOS) and [CryiOS](https://github.com/ibuhs/CryiOS). The driver needs iOS 26.

When the driver is bundled the app uses it. Without it, or with `FIFA19_GPU=vulkan` in the environment, the app falls back to ReXGlue's Vulkan driver on MoltenVK. That path has not been tested with this game.

## What you need

- An Apple Silicon Mac with Xcode, CMake, Ninja and Python 3.9 or later
- The [ReXGlue 0.13.1](https://github.com/rexglue/rexglue-sdk/releases/tag/v0.13.1) macOS ARM64 SDK
- The [MoltenVK 1.4.2](https://github.com/KhronosGroup/MoltenVK/releases/expanded_assets/v1.4.2) iOS release, which the runtime links
- A [XeniOS](https://github.com/xenios-jp/XeniOS) checkout built for iOS, for the Metal driver
- Your own FIFA 19 Legacy Edition disc image, in the revision below
- An iOS development signing identity, or another way to sideload

### Verified disc revision

The Europe English/German/Italian release is a single disc.

| Field | Value |
| --- | --- |
| Title ID | `454109F9` |
| Media ID | `4319052B` |
| Base executable version | `0.0.0.4` |
| Disc | 1 of 1 |
| Executables | `default.xex`, `cardsdllzf.xex.dll`, `powdllzf.xex.dll`, `footballcompengzf.xex.dll` |

[disc-manifest.json](disc-manifest.json) pins the hash of each of the four executables. `stage.py` refuses any other revision.

## Build

All commands run from the repository root. Everything generated lands in `local/`, which git ignores. Keep it private: it holds the original executables, the generated C++ and the compiled game code.

### 1. Translate the game code

```sh
rexglue_sdk='/path/to/extracted/rexglue-sdk'
python3 stage.py '/path/to/FIFA 19.iso'
"$rexglue_sdk/bin/rexglue" codegen local/fifa19_manifest.toml
```

`stage.py` verifies the disc revision and the four executable hashes, then stages only those four files. Code generation writes 458 C++ files in about 16 seconds.

### 2. Build the iOS runtime

The released ReXGlue 0.13.1 libraries target macOS, so the runtime is built from source with the [runtime patches](runtime-patches) applied. Set `moltenvk_ios` to the full path of `static/MoltenVK.xcframework/ios-arm64/libMoltenVK.a` in the MoltenVK package.

```sh
git clone --branch v0.13.1 --recurse-submodules \
  https://github.com/rexglue/rexglue-sdk.git local/rexglue-source
for patch in runtime-patches/*.patch; do
  git -C local/rexglue-source apply "$PWD/$patch" || break
done
moltenvk_ios='/path/to/ios-arm64/libMoltenVK.a'
ios_sdk=$(xcrun --sdk iphoneos --show-sdk-path)
cmake -S local/rexglue-source -B local/runtime-ios -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 \
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY -DCMAKE_MACOSX_BUNDLE=OFF \
  -DCMAKE_BUILD_TYPE=Release -DREXGLUE_BUILD_TESTS=OFF -DREXGLUE_ENABLE_TRACY=OFF \
  -DIconv_IS_BUILT_IN=OFF -DIconv_LIBRARY="$ios_sdk/usr/lib/libiconv.tbd" \
  -DREXGLUE_IOS_MOLTENVK_LIBRARY="$moltenvk_ios"
cmake --build local/runtime-ios --parallel 8 --target \
  rexapp rexxam rexxbdm rexfilesystem rexapu rexhid rexui rexgpu-xenos-vulkan \
  rexapu-sdl3 rexhid-sdl3 rexui-sdl3
```

### 3. Build the Metal driver

The driver compiles the XeniOS graphics sources unmodified against the stand-in headers in [metal-driver/shim](metal-driver/shim) and links XeniOS's own static libraries. Build XeniOS for iOS first, following its instructions, with Ninja in Release mode. This project was built against XeniOS commit `0761cac`.

```sh
XENIOS_SOURCE='/path/to/XeniOS' \
XENIOS_BUILD='/path/to/XeniOS/ios-release-build' \
REXGLUE_SDK="$rexglue_sdk" \
  metal-driver/build-ios.sh
```

The result is `local/xenios-gpu/ios/librexgpu-xenos-metal.dylib`.

### 4. Build the app

```sh
cmake -S ios-app -B local/build-ios -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 \
  -DCMAKE_BUILD_TYPE=Release -DREXGLUE_RECOMP_OPTIMIZATION=O1 \
  -DREXGLUE_SDK="$rexglue_sdk" -DREXGLUE_IOS_SOURCE="$PWD/local/rexglue-source" \
  -DFIFA19_METAL_DRIVER="$PWD/local/xenios-gpu/ios/librexgpu-xenos-metal.dylib"
cmake --build local/build-ios --parallel 8
```

This builds the main executable into the app and each of the three game DLLs into its own library in the bundle's `Frameworks` folder.

### Windowed macOS build for testing

`stage.py` also copies [mac-app](mac-app) into `local/`, which makes `local/` a buildable source tree for the same translated code. It is the quickest way to check a change before touching a phone. For Metal on the Mac, build XeniOS for macOS, run `metal-driver/build-mac.sh` with the same variables as above, and copy `local/xenios-gpu/librexgpu-xenos-metal.dylib` next to the executable.

```sh
cmake -S local -B local/build-mac -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DREXGLUE_RECOMP_OPTIMIZATION=O1 \
  -Drexglue_DIR="$rexglue_sdk/lib/cmake/rexglue"
cmake --build local/build-mac --parallel 10
local/build-mac/fifa19 --app.root="$PWD/local/mac-run" \
  --title.game_root='/path/to/FIFA 19.iso' \
  --gpu.driver=metal --ui.fullscreen=false --hid.mnk_mode=true
```

## Install and run

1. Sign `local/build-ios/fifa19.app` with your development identity, or sideload it. The bundle ID is `org.fifa19recomp.ios`. The bundle contains compiled game code, so keep it with your private build outputs.
2. Copy the verified disc image to `Documents/FIFA 19.iso` inside the app's container.
3. Launch **FIFA 19** from the home screen.

**Icon.** To use your own icon, place an asset catalog with an `AppIcon.appiconset` at `local/AppIcon.xcassets` before configuring, or pass `-DFIFA19_APP_ICON_ASSETS=/path/to/AppIcon.xcassets`.

**Memory.** The [entitlements file](ios-app/App.entitlements) requests the [Increased Memory Limit](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.kernel.increased-memory-limit) entitlement. When signing a Ninja build by hand, merge that key into the entitlements for your signing profile.

## Controls, HUD and settings

**Touch controls.** The landscape overlay provides two analog sticks, a D-pad, ABXY, both bumpers and triggers, stick clicks, View and Menu. Tap **Layout** to drag individual controls, then **Done** to play. Positions are saved, and **Reset** restores the default layout. The layout is the generic one shared by these ports and has not been tuned for this game.

**Settings.** Tap the top-right corner of the screen to open the settings panel. The tap area is invisible, so nothing covers the game.

**Fit and Fill.** The **Screen** setting keeps the original aspect ratio (**Fit**) or stretches the image to the full display (**Fill**).

**Performance HUD.** The panel shows FPS, the app's CPU share, GPU use, memory footprint and the iOS [thermal state](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.enum). It can be turned off in the settings panel.

**Controllers.** Back paddles (Xbox Elite, GameSir G8 and similar) are ignored by default, because holding the controller presses them and fires passes and shots. Turn on **Controller Back Paddles** in the settings panel to map them to A, B, X and Y again.

**Leaving the app.** When the app goes to the background, the Metal driver lets the GPU finish its work and holds it until the app is active again, because iOS refuses GPU work from the background. Audio reopens when the app returns, after an interruption such as a call, and when the output changes, for example when headphones are connected.

## Performance

Measured on an iPhone Duo with the direct Metal driver, in one session of about five minutes during which iOS reported the phone as hot throughout.

| Measure | Result |
| --- | --- |
| Five-second windows at 59.8 FPS or higher | 50 of 59 |
| Longest frame in those windows | 20–34 ms |
| GPU busy in the heaviest stretch, 21 windows in a row at 60 FPS | 68–71% |
| Windows below 59.8 FPS | 9, between 29.9 and 58.2 FPS |

Six of the slower windows fall in one stretch of about 30 seconds with single frames of 200–480 ms, which is the game loading and compiling shaders for the first time.

On macOS the title screen holds 60 FPS with the GPU about 2% busy.

The driver writes one line to `Documents/logs` for every 300 frames the game presents, with the frame rate, the longest frame, the share of time the GPU was busy and the phone's thermal state. The figures above come from those lines.

## Technical notes

### Recompilation

ReXGlue 0.13.1 generated 458 C++ files holding 135,296 functions from the four verified executables.

| Executable | Loaded at | Functions |
| --- | --- | --- |
| `default.xex` | `0x82000000` | 109,134 |
| `cardsdllzf.xex.dll` | `0x89000000` | 21,227 |
| `dlc/dlc_powdll/dlc/powdll/powdllzf.xex.dll` | `0x89700000` | 2,901 |
| `dlc/dlc_footballcompeng/dlc/footballcompeng/footballcompengzf.xex.dll` | `0x88000000` | 2,034 |

The local [registration template](templates/codegen/register_cpp.inja) walks the existing function mapping table instead of emitting one call per function, which keeps that unit quick to compile.

### Game DLLs

The game loads three more executables from the disc after it starts, two of them from the `dlc` folder. With only `default.xex` recompiled, the game aborted during startup on its first call into `powdllzf.xex.dll`, because the runtime had no native code for that address. The [manifest](fifa19_manifest.toml) lists each DLL as a module, ReXGlue translates each one separately, and the runtime loads the matching native library when the game asks for the DLL by its disc path.

### Runtime patches

| Patch | Purpose |
| --- | --- |
| [0001](runtime-patches/0001-darwin-vm-region.patch) | Memory region queries on Darwin |
| [0002](runtime-patches/0002-ios-runtime-build.patch) | Build the runtime libraries for iPhoneOS |
| [0003](runtime-patches/0003-ios-metal-presentation.patch) | Present through the UIKit window's Metal layer |
| [0004](runtime-patches/0004-ios-guest-memory.patch) | Guest memory backing on iOS |
| [0005](runtime-patches/0005-stream-large-disc-images.patch) | Read large disc images in chunks when a whole-file mapping fails |
| [0006](runtime-patches/0006-ios-gpu-timing.patch) | GPU timing for the HUD |
| [0007](runtime-patches/0007-sdl-display-pixel-density.patch) | Selectable output pixel density |
| [0008](runtime-patches/0008-integer-resolve-destinations.patch) | Correct integer-format render-target copies |
| [0009](runtime-patches/0009-readback-size-limit.patch) | `gpu.xenos.readback_resolve_max_kb` |
| [0010](runtime-patches/0010-idle-yield-sleep.patch) | Idle workers sleep instead of spinning |
| [0011](runtime-patches/0011-guest-memory-uploads-at-submission-start.patch) | `gpu.vulkan.upload_guest_memory_at_submission_start` |
| [0012](runtime-patches/0012-pause-gpu-while-inactive.patch) | Stop GPU work while the app is not active |
| [0013](runtime-patches/0013-resolve-to-texture.patch) | `gpu.xenos.resolve_to_texture` |
| [0014](runtime-patches/0014-no-placeholder-pipelines.patch) | No render-thread stalls for shader compilation |
| [0015](runtime-patches/0015-reset-gpu-ring-on-initialization.patch) | Reset both GPU ring positions when a ring is initialized again |
| [0016](runtime-patches/0016-memexport-readback-changed-words.patch) | Copy back only the words a shader export changed |
| [0017](runtime-patches/0017-physical-heap-release-race.patch) | Release, decommit and protect physical memory without racing allocations (upstream [971e765a](https://github.com/rexglue/rexglue-sdk/commit/971e765a), issue #715) |
| [0018](runtime-patches/0018-optional-back-paddles.patch) | `hid.sdl.paddles`: back paddles are ignored unless turned on |
| [0019](runtime-patches/0019-guest-state-in-crash-reports.patch) | Crash reports on ARM64 include the guest registers, memory around guest pointers and the guest stack frames |

The patches are shared with the other ports they were written for. Patches 0007 to 0016 affect the Vulkan fallback driver only.

### Audio

The [iOS audio driver](ios-app/remoteio.mm) feeds a stereo RemoteIO device from a small ring buffer. A separate thread asks ReXGlue for 256 samples every 5.33 ms, matching the Xbox audio frame interval, and the device callback only copies available samples.

iOS can leave the RemoteIO unit reporting that it is running while the audio session is inactive, so nothing is heard. The driver reports the device as lost when the app becomes active, after an audio interruption, after an output change and after a media services reset. ReXGlue then closes the device and opens it again.

## Repository layout

| Path | Contents |
| --- | --- |
| [stage.py](stage.py), [tools/](tools) | Disc verification and staging |
| [fifa19_manifest.toml](fifa19_manifest.toml), [disc-manifest.json](disc-manifest.json) | Recompilation manifest and pinned disc hashes |
| [templates/](templates) | Code generation template |
| [ios-cpu/](ios-cpu) | Build of the recompiled main executable |
| [ios-app/](ios-app) | App shell: entry point, touch overlay, settings, audio driver, guest hooks |
| [mac-app/](mac-app) | Windowed macOS host for testing |
| [metal-driver/](metal-driver) | Direct Metal graphics driver built on the XeniOS renderer |
| [runtime-patches/](runtime-patches) | Patches for the ReXGlue 0.13.1 runtime |
| [third-party/](third-party) | Upstream license notices |
| `local/` | Your private build outputs, ignored by git |

## License

The ReXGlue-derived patches and code generation template retain the [upstream license notice](third-party/ReXGlue-LICENSE). The Metal driver's stand-in headers mirror interfaces from XeniOS and Xenia, whose [license notice](third-party/XeniOS-LICENSE) is included.

FIFA 19 Legacy Edition is the property of its respective owners. This project is not affiliated with or endorsed by them, ships none of their code or assets, and requires a disc you own.
