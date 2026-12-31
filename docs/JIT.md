# KiDock JIT Guide

KiDock runs native ARM64 macOS apps directly on iPadOS. Many native C, C++, Objective-C, Swift, and Metal apps do not require JIT at all. JIT is optional and primarily benefits runtimes that generate machine code dynamically at runtime (such as Mono or scripting engines).

## Summary by iPadOS Version

| Environment | iPadOS Versions | JIT Mode | Notes |
| --- | --- | --- | --- |
| TrollStore (`KiDock-v0.1.0-TrollStore.tipa`) | `16.0 to 16.6.1`, `16.7 RC (20H18)`, `17.0` | Built in (Open with JIT) | Regular `16.7.x` builds are NOT supported by TrollStore. |
| Sideload + External JIT (`KiDock-v0.1.0-unsigned.ipa`) | `16`, `17`, `18` | Optional via StikDebug or SideJITServer | Enable Developer Mode once. Re-probe live from Settings or `kidock://reprobe-jit`. |
| Stock iPadOS 26 and 27 (`KiDock-v0.1.0-unsigned.ipa`) | `26`, `27` | Zero-JIT mode (TXM) | Automatic Zero-JIT mode avoids TXM/SPTM crashes when attached. |

## 1. TrollStore (iPadOS 16.0 to 16.6.1, 16.7 RC 20H18, 17.0)

1. Install `KiDock-v0.1.0-TrollStore.tipa` through TrollStore.
2. Turn on Developer Mode in iPadOS Settings once if prompted.
3. Launch KiDock using TrollStore's **Open with JIT** option (or tap the TrollStore JIT action inside KiDock Settings, which invokes `apple-magnifier://enable-jit?bundle-id=sh.kido.kidock`).

### TrollStore Entitlements

`KiDock-v0.1.0-TrollStore.tipa` intentionally uses only four safe entitlements:

- `application-identifier` (`TROLLSTORE.sh.kido.kidock`)
- `get-task-allow` (`true`)
- `com.apple.developer.kernel.increased-memory-limit` (`true`)
- `com.apple.developer.kernel.extended-virtual-addressing` (`true`)

It intentionally excludes PPL-banned entitlements (`dynamic-codesigning`, `com.apple.private.cs.debugger`, `com.apple.private.skip-library-validation`) and keeps the standard app container sandbox intact so Files.app sharing and per-app VFS isolation work normally.

When launched with `CS_DEBUGGED=1` under TrollStore, KiDock can automatically ad-hoc sign rewritten guest apps inside `Documents/` without requiring a `.p12` certificate.

## 2. Sideloading with StikDebug or SideJITServer (iPadOS 16 to 18)

1. Install `KiDock-v0.1.0-unsigned.ipa` with AltStore, SideStore, or Sideloadly.
2. Enable Developer Mode in iPadOS Settings.
3. Attach JIT using [StikDebug](https://github.com/StikDebug/StikDebug) or [SideJITServer](https://github.com/nythepegasus/SideJITServer).
4. Return to KiDock. KiDock automatically re-probes `CS_DEBUGGED` when returning to the foreground, before launching a guest app, when tapping **Re-probe JIT** in Settings, or when opened via the `kidock://reprobe-jit` URL scheme.

If JIT is attached while a Zero-JIT guest app is already running, KiDock keeps the active session stable and reports `Active (Restart App)` until you relaunch that guest.

## 3. iPadOS 26 and 27 (TXM Zero-JIT Mode)

On iPadOS 26 and later, Apple's Trusted Execution Monitor (TXM / SPTM) enforces stricter dynamic code execution requirements. To keep apps and managed runtimes stable without unexpected crashes when a debugger is attached, release `sideload` and `trollstore` builds automatically stay in **Zero-JIT (iPadOS 26+ TXM)** mode on iPadOS 26 and later.

Native ARM64 apps, Metal rendering, and Zero-JIT interpreted Mono workloads continue to run in this mode without needing any JIT helper.

## 4. Verifying Offline Behavior

KiDock itself makes zero network requests and contains zero telemetry. Note that imported macOS apps and optional external JIT tools have their own independent network behavior.

You can verify KiDock's own offline behavior on a Mac connected to your iPad via USB using Apple's Remote Virtual Interface:

```sh
rvictl -s <YOUR_IPAD_UDID>
sudo tcpdump -i rvi0 -n
```

When done, remove the interface with `rvictl -x <YOUR_IPAD_UDID>`.
