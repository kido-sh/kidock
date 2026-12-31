# KiDock

**Run your own ARM64 macOS apps and games on iPad. No VM. No jailbreak.**

KiDock runs supported Apple Silicon (ARM64) macOS apps directly on stock iPadOS. Your app's ARM64 code runs natively while `KiDockCore` provides the macOS frameworks it expects.

**Free. Offline. Zero telemetry.**

[Download KiDock](https://github.com/kido-sh/kidock/releases) | [Compatible Apps](COMPATIBILITY.md) | [JIT Guide](docs/JIT.md)

## Quick Start (2 Minutes)

1. Install KiDock using one of the paths below.
2. Import a supported `.app`, `.zip`, or `.dmg` you already own from Files or AirDrop.
3. Open it from Launchpad and start playing or working.

**Bring your own apps.** KiDock does not include, host, or link to any macOS apps, games, or Apple system files.

## Install

| Method | Package | iPadOS | Memory Limit | JIT |
| --- | --- | --- | --- | --- |
| TrollStore | `KiDock-v0.1.0-TrollStore.tipa` | 16.0 to 16.6.1, 16.7 RC (20H18), 17.0 | High (built in) | Built in |
| AltStore / SideStore / Sideloadly | `KiDock-v0.1.0-unsigned.ipa` | 16, 17, 18, 26, 27 | Standard or High (depends on signing) | Optional |
| Build from Source | Makefile + Xcode CLI | 16 or later | Depends on signing team | Optional |

Grab release packages from [GitHub Releases](https://github.com/kido-sh/kidock/releases).

### 1. TrollStore (Recommended on Supported iPadOS)

1. Download `KiDock-v0.1.0-TrollStore.tipa` on your iPad.
2. Share it to [TrollStore](https://github.com/opa334/TrollStore) and tap **Install**.
3. Enable Developer Mode in iPadOS Settings once if prompted, then launch KiDock using TrollStore's **Open with JIT**.

Includes increased memory support and built-in JIT with no 7-day refresh and no paid developer account required. Note that TrollStore supports iPadOS `16.0 to 16.6.1`, `16.7 RC (20H18)`, and `17.0` only (regular `16.7.x` releases are not supported by TrollStore).

### 2. AltStore, SideStore, or Sideloadly

1. Download `KiDock-v0.1.0-unsigned.ipa` and install it with your preferred sideloading tool.
2. Enable Developer Mode in iPadOS Settings if prompted.
3. Optional: enable JIT on compatible OS versions with [StikDebug](https://github.com/StikDebug/StikDebug) or [SideJITServer](https://github.com/nythepegasus/SideJITServer) (see [docs/JIT.md](docs/JIT.md)).

- **Free Apple ID:** requires 7-day re-signing and may cap available memory depending on your signing tool, which can limit large games and creative apps.
- **Paid Apple Developer account (or TrollStore):** reliably unlocks KiDock's increased memory entitlement for heavier workloads.

### 3. Build from Source

Requires macOS with Xcode command-line tools and the iPhoneOS SDK installed.

```sh
git clone https://github.com/kido-sh/kidock.git
cd kidock
./scripts/fetch-kidock-core.sh
make ipa
```

`scripts/fetch-kidock-core.sh` downloads the matching prebuilt `KiDockCore-v0.1.0.xcframework.zip` from GitHub Releases and verifies its pinned SHA-256 checksum before extracting into `vendor/KiDockCore.xcframework/`. `make ipa` builds `build/KiDock-unsigned.ipa` (or run `make tipa` for `build/KiDock-TrollStore.tipa`, or `make app` for `build/KiDock.app`).

To verify shell changes without fetching `KiDockCore`, run `make check`.

## What Runs

- **Supported:** Pure ARM64 macOS apps and games that are DRM-free (Universal binaries run using their ARM64 slice).
- **Not supported:** Intel-only (`x86_64`) apps, kernel or system extensions, anti-cheat, and apps tied to Mac hardware licensing.
- **Unsure about a title?** Check [COMPATIBILITY.md](COMPATIBILITY.md) or try importing it directly.

## Built for Players and Creators

- **Launchpad:** Clean home grid for your imported Mac apps and games with per-app settings.
- **Customizable HUD:** Move, resize, map, or hide on-screen controls per app.
- **Flexible Input:** Touch (trackpad and direct modes), gamepads, hardware keyboards, and trackpad or mouse.

## Privacy

- **100% offline with zero telemetry.** No accounts, no analytics, no crash uploads, and no KiDock servers. (Apps you import and optional external JIT tools have their own network behavior.)
- **Opt-in Missing-Symbol Reporter:** If an app hits a macOS API KiDock does not support yet, tap **Copy & Report Missing Symbols**. KiDock shows you the exact redacted Markdown table verbatim before anything leaves your device:

  ```markdown
  | Library | Symbol | Source |
  | --- | --- | --- |
  | `@rpath/libKidoCG.dylib` | `_CGDisplayCopyAllDisplayModes` | `dlopen` |
  ```

  No personal paths, no UUIDs, no background network requests, and no report data in the GitHub URL. Tap **Copy Markdown** (local clipboard only) and paste it into the GitHub Issue form only if you choose to submit.
- **Independent Verification:** Every release publishes `SHA256SUMS.txt` (signed with `SHA256SUMS.sig`) and `KiDockCore-v0.1.0-undefined-symbols.txt` (`xcrun nm -u` output for `libKiDockCore.a` and all 35 shims). An undefined symbol list is link-time evidence rather than a mathematical proof, so you can also verify zero network traffic directly on-device using macOS `rvictl` and `tcpdump`.

## Roadmap

- **v0.1:** iPad
- **Next:** Dedicated **iPhone Duo** support with a full 7.6-inch unfolded display plus a 90-degree laptop mode (app screen on top, keyboard and trackpad on the bottom half)
- **Then:** Standard iPhone support

## Architecture and License

**Why is `KiDockCore` prebuilt instead of open source?**

Straight answer: `KiDockCore` is part of the shared proprietary runtime behind Kido, and keeping it prebuilt prevents overnight cloning and repackaging while letting me ship KiDock itself completely free with zero telemetry.

Everything user-facing in this repository (the iPadOS app shell, Launchpad, customizable HUD, touch/gamepad/keyboard input layer, settings, and the missing-symbol reporter) is open source under [Apache-2.0](LICENSE), and pull requests to all of it are welcome. `KiDockCore` ships as a prebuilt `.xcframework` under [LICENSE-KiDockCore](LICENSE-KiDockCore), and every release publishes the exact SHA-256 checksum and imported symbol list (`nm -u`) of the `KiDockCore` binary so you can build the shell from source and verify what is running.

## Contributing

PRs for UI, Launchpad, HUD presets, input, and upcoming iPhone Duo layouts are very welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). Requests involving unlicensed copies of apps will be closed.

---

KiDock is an independent project and is not affiliated with Apple Inc. macOS, iPadOS, iPad, and iPhone are trademarks of Apple Inc.
