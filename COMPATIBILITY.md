# KiDock Compatibility Guide

KiDock runs supported Apple Silicon (ARM64) macOS apps and games directly on stock iPadOS without a VM or jailbreak.

## What Works

- **Architecture:** Pure Apple Silicon (`arm64`) macOS binaries, or Universal (`arm64` + `x86_64`) binaries using their `arm64` slice.
- **Packaging:** Standard `.app` bundles, `.zip` archives containing a `.app`, and `.dmg` disk images containing a `.app`.
- **Distribution:** DRM-free macOS apps and games that you already own.
- **Graphics and Audio:** Apps using Metal, AppKit, CoreGraphics, QuartzCore, CoreAudio, AudioToolbox, AVFoundation, GameController, and IOKit HID gamepads.
- **Managed Runtimes:** ARM64 Mono and Unity games can run in Zero-JIT interpreter mode on stock iPadOS, or with native JIT where supported (see [docs/JIT.md](docs/JIT.md)).

## What Does Not Run

- **Intel-only (`x86_64`) apps:** KiDock v0.1 executes native ARM64 instructions only. There is no `x86_64` translation in v0.1.
- **32-bit binaries:** Not supported on Apple Silicon or iPadOS.
- **Kernel and System Extensions:** Apps requiring kexts, DriverKit dext extensions, EndpointSecurity, or root daemons.
- **Anti-Cheat and Hardware DRM:** Games with kernel/user-mode anti-cheat, Mac App Store receipt validation tied to Mac hardware, or online DRM launchers that reject non-Mac environments.
- **Private macOS Subsystems:** Apps relying on macOS-only private Apple services (such as WindowServer internals, Dock private SPIs, or Mac-only virtualization APIs).

## Memory and Signing Notes

- **TrollStore (`16.0 to 16.6.1`, `16.7 RC (20H18)`, `17.0`):** Includes `increased-memory-limit` and `extended-virtual-addressing` out of the box plus built-in JIT.
- **Paid Apple Developer Account:** Reliably grants `increased-memory-limit` and `extended-virtual-addressing` for larger games and creative apps.
- **Free Apple ID Sideloading:** Standard iPadOS memory limits may apply depending on your signing tool, which can cause memory-heavy titles to exit under Jetsam.
- **On-Device Signing for Imported Apps (Sideloading):** Stock iPadOS requires rewritten binaries inside `Documents/` to match KiDock's signing Team ID unless running with `CS_DEBUGGED=1` under TrollStore. You can import your own `.p12` signing certificate locally in KiDock Settings (stored only in your device Keychain).

## Reporting Missing macOS APIs

If an app fails to launch or hits a missing framework symbol:

1. Tap **Inspect & Report Missing Symbols** on the launch error screen (or open the Control menu during a session).
2. Review the verbatim redacted Markdown table shown on screen. Personal file paths, UUIDs, and local directories are stripped automatically.
3. Tap **Copy Markdown** (copies to local clipboard only) and **Open GitHub Issue**, then paste into the `Missing macOS Symbols` issue form if you choose to submit.

Please never attach or link copyrighted apps, games, or Apple system files in issues.
