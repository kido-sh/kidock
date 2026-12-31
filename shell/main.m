/*
 * Copyright (c) 2026-2027 The KiDock authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * KiDock.app UIApplicationMain entrypoint wiring KiDockRuntimeHost (provided by
 * the prebuilt KiDockCore.xcframework) into the Apache-2.0 UIKit shell before
 * scene initialization.
 */
#import <UIKit/UIKit.h>

#import "kidock_shell_app.h"
#import "KiDockRuntimeHost.h"

int main(int argc, char *argv[]) {
    @autoreleasepool {
        KiDockRuntimeHost *host = [KiDockRuntimeHost sharedHost];
        [host installHostInterpositionHooksOnce];
        [KiDockShellAppDelegate setSharedRuntimeDelegate:host];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([KiDockShellAppDelegate class]));
    }
}
