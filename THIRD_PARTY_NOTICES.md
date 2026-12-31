# Third-Party Notices

## KiDock Open-Source Shell

All source files in this repository under `shell/`, `input/`, `include/`, `scripts/`, `docs/`, and `Makefile` are original implementations licensed under the Apache License, Version 2.0 (see [LICENSE](LICENSE)).

## Prebuilt KiDockCore Runtime

The prebuilt `KiDockCore.xcframework` binary release asset (`libKiDockCore.a` and the 35 bundled compatibility shim libraries `libKido*.dylib` and `libswiftAppKit.dylib`) is an original implementation distributed under [LICENSE-KiDockCore](LICENSE-KiDockCore).

`KiDockCore` contains zero GPL, LGPL, MPL-2.0, or APSL source code. All compatibility shim libraries, including `libKidoCS.dylib` (CoreServices / LaunchServices / FileManager), `libKidoAppKit.dylib`, `libKidoMetal.dylib`, `libKidoIOKit.dylib`, and `libKidoAudioToolbox.dylib`, are original implementations with zero third-party source files embedded.

## System Libraries Dynamically Linked at Runtime

KiDock dynamically links exclusively against stock system frameworks and libraries provided by iPadOS / iOS on the user's device:

- Apple system frameworks: `UIKit`, `Foundation`, `CoreFoundation`, `CoreGraphics`, `ImageIO`, `QuartzCore`, `Security`, `GameController`, `UniformTypeIdentifiers`, `CoreText`, `CoreAudio`, `AudioToolbox`, `AVFoundation`, `ColorSync`, `VideoToolbox`, `Metal`, `SwiftUI`, `PDFKit`, `CoreData`, `IOKit`, and weakly linked `DeveloperToolsSupport` (iOS 17.0+).
- Apple system dynamic libraries: `libSystem.B.dylib`, `libobjc.A.dylib`, `libz`, `libbz2`, and `libcompression`.

## Optional External Tools Mentioned in Documentation

Documentation references optional user-installed tools such as TrollStore, AltStore, SideStore, Sideloadly, StikDebug, and SideJITServer. These are independent third-party projects governed by their own licenses and are not bundled with or distributed by KiDock.

Apple, macOS, iPadOS, iPad, iPhone, Xcode, and Metal are trademarks of Apple Inc.
