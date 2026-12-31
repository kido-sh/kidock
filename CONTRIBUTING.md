# Contributing to KiDock

Contributions to the Apache-2.0 KiDock app shell, input layer, HUD presets, documentation, and upcoming form-factor layouts are very welcome.

## License (No CLA)

All code in this repository is licensed under the [Apache License, Version 2.0](LICENSE). Contributions are accepted under the standard inbound=outbound terms of Apache-2.0 Section 5. There is no Contributor License Agreement (CLA).

Note that `KiDockCore` is maintained separately as a prebuilt proprietary binary under [LICENSE-KiDockCore](LICENSE-KiDockCore). Pull requests to this repository cover the open-source shell, input layer, UI, scripts, and documentation.

## Great Areas for Pull Requests

- Launchpad UI, library organization, search, and visual polish
- Customizable HUD presets, widget layouts, and per-app touch controls
- Touch (trackpad and direct), hardware keyboard, mouse, and gamepad input improvements
- Accessibility, VoiceOver, and localization
- Upcoming **iPhone Duo** (7.6-inch unfolded and 90-degree laptop split) and standard iPhone layouts
- Documentation, compatibility notes, and build script improvements

## Anti-Piracy Policy

KiDock is strictly bring-your-own-apps software.

- Never upload, host, share, or link to copyrighted macOS apps, games, ROMs, license keys, cracks, or Apple system files.
- Issues, PRs, or comments requesting or distributing unlicensed copies of software will be closed and removed.

## Building and Checking Locally

Requires macOS with Xcode command-line tools (iPhoneOS SDK).

1. Validate Info.plist, TrollStore entitlements, AppIcon assets, and compile-check all Apache-2.0 `shell/` and `input/` sources for `arm64-apple-ios16.0`:

   ```sh
   make check
   ```

2. To link a complete `.app`, unsigned `.ipa`, or TrollStore `.tipa`, fetch the verified `KiDockCore.xcframework` first:

   ```sh
   ./scripts/fetch-kidock-core.sh
   make ipa
   ```

## Style Guidelines

- Keep Objective-C and C code warning-free under `-Wall -Wextra -Werror -Wunguarded-availability -Wunguarded-availability-new -Wframe-larger-than=8192` targeting `iOS 16.0`.
- Keep all UI features 100% offline with zero telemetry or background network calls.
- Ensure any symbol-report or error UI preserves strict redaction of local paths, UUIDs, and credentials.
- Use plain ASCII punctuation in code comments, documentation, and commit subjects.
