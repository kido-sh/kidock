/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Guest Metal/UIKit canvas surface and full-bleed workspace host view
 * controller with auto-fading corner handle, unified control popover,
 * hardware shortcuts, optional draggable Perf HUD, and scene-preserving
 * lifecycle hooks.
 */
#ifndef KIDOCK_SHELL_GUEST_HOST_VC_H
#define KIDOCK_SHELL_GUEST_HOST_VC_H

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#import "../input/kidock_input_bridge.h"
#import "kidock_app_catalog.h"
#import "kidock_memory_guard.h"
#import "kidock_menu_bridge.h"
#import "kidock_settings.h"

NS_ASSUME_NONNULL_BEGIN

@protocol KiDockRuntimeHostDelegate;

/* Dedicated guest Metal/UIKit canvas view forwarding hardware keyboard, mouse, and Pencil events. */
@interface KiDockGuestSurfaceView : UIView

@property (nonatomic, strong, readonly) KiDockInputBridge *inputBridge;
@property (nonatomic, readonly, getter=isInputBridgeAttached) BOOL inputBridgeAttached;
@property (nonatomic, copy, nullable) dispatch_block_t onUserInteraction;

/* Attach or detach KiDockInputBridge explicitly once guest launch succeeds or ends. */
- (void)attachInputBridge;
- (void)detachInputBridge;

@end

/* Full-bleed workspace view controller hosting a running macOS app inside an iPadOS scene. */
@interface KiDockGuestHostViewController : UIViewController <KiDockInputBridgeDelegate>

@property (nonatomic, strong, readonly) KiDockAppEntry *appEntry;
@property (nonatomic, strong, readonly) KiDockGuestSurfaceView *surfaceView;
@property (nonatomic, strong, readonly) KiDockMenuBridge *menuBridge;
@property (nonatomic, strong, readonly) KiDockSettings *settings;
@property (nonatomic, weak, nullable) id<KiDockRuntimeHostDelegate> runtimeDelegate;

/* Lifecycle & input ownership state. */
@property (nonatomic, readonly, getter=isGuestSessionLive) BOOL guestSessionLive;
@property (nonatomic, readonly, getter=isLaunchInFlightOrLive) BOOL launchInFlightOrLive;
@property (nonatomic, readonly) BOOL mouseBindingEligible;
@property (nonatomic, readonly, getter=isExplicitCloseRequested) BOOL explicitCloseRequested;
@property (nonatomic, readonly) BOOL teardownDone;
@property (nonatomic, assign) BOOL dedicatedSceneHost;
@property (nonatomic, copy, nullable) NSString *attachedSceneSessionID;

- (instancetype)initWithAppEntry:(KiDockAppEntry *)entry
                 runtimeDelegate:(nullable id<KiDockRuntimeHostDelegate>)runtimeDelegate
    NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

- (void)setGuestPointerLockRequested:(BOOL)requested;
- (void)updateGuestMainMenu:(nullable id)guestNSMenu;
- (void)refreshMemoryStatusSummary;
- (void)detachForTransientSceneDisconnect;
- (void)reattachAfterSceneReconnect;
- (void)teardownGuestIfNeeded;
- (void)guestProcessDidExitWithStatus:(int)status;

/* Responder-chain actions for guest menu items and host keyboard shortcuts. */
- (void)kidockHandleGuestMenuCommand:(UICommand *)command;
- (void)kidockToggleControlPopover:(nullable id)sender;
- (void)kidockTogglePointerLockCommand:(nullable id)sender;
- (void)kidockCloseGuestCommand:(nullable id)sender;

@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_GUEST_HOST_VC_H */
