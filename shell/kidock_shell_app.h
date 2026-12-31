/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Native iPadOS KiDock launcher shell, multi-window scene host, guest Metal/UIKit
 * workspace controller, persistent settings, and pluggable runtime launch delegate.
 */
#ifndef KIDOCK_SHELL_APP_H
#define KIDOCK_SHELL_APP_H

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#import "kidock_build_config.h"
#import "../input/kidock_input_bridge.h"
#import "kidock_app_catalog.h"
#import "kidock_memory_guard.h"
#import "kidock_menu_bridge.h"
#import "kidock_panel_bridge.h"
#import "kidock_settings.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString *const KiDockLaunchGuestActivityType;
extern NSString *const KiDockLaunchGuestCatalogIDKey;
extern NSString *const KiDockLaunchGuestBundleIDKey;
extern NSString *const KiDockJITStatusDidChangeNotification;

typedef NS_ENUM(NSInteger, KiDockJITStatus) {
    KiDockJITStatusDisabledByProfile    = KIDOCK_JIT_STATUS_DISABLED_BY_PROFILE,
    KiDockJITStatusInactive             = KIDOCK_JIT_STATUS_INACTIVE,
    KiDockJITStatusActive               = KIDOCK_JIT_STATUS_ACTIVE,
    KiDockJITStatusActivePendingRestart = KIDOCK_JIT_STATUS_ACTIVE_PENDING_RESTART,
};

@class KiDockGuestHostViewController;

/*
 * Narrow runtime hook contract decoupling the iPadOS UI shell from the
 * Mach-O importer, rewriter, signer, and dlopen guest execution runtime.
 */
@protocol KiDockRuntimeHostDelegate <NSObject>

- (BOOL)kidockShellLaunchApp:(KiDockAppEntry *)entry
               inSurfaceView:(UIView *)surfaceView
              hostController:(KiDockGuestHostViewController *)hostController
                       error:(NSError * _Nullable * _Nullable)outError;

@optional
- (void)kidockShellDispatchInputEvent:(const kidock_input_event_t *)event
                              forApp:(KiDockAppEntry *)entry;
- (void)kidockShellDispatchInputEvent:(const kidock_input_event_t *)event
                              forApp:(KiDockAppEntry *)entry
                      fromController:(KiDockGuestHostViewController *)hostController;
- (void)kidockShellRequestCloseApp:(KiDockAppEntry *)entry;
- (void)kidockShellRequestCloseApp:(KiDockAppEntry *)entry
                    fromController:(KiDockGuestHostViewController *)hostController;
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
- (void)kidockShellImportStagedPackageAtURL:(NSURL *)stagedURL
                                       kind:(KiDockImportKind)kind
                                 completion:(void (^)(BOOL success, NSString * _Nullable message))completion;
- (BOOL)kidockShellHasSigningCertificateWithTeamID:(NSString * _Nullable * _Nullable)outTeamID;
- (BOOL)kidockShellStoreSigningCertificateData:(NSData *)p12Data
                                    passphrase:(NSString *)passphrase
                                     outTeamID:(NSString * _Nullable * _Nullable)outTeamID
                                         error:(NSError * _Nullable * _Nullable)outError;
- (BOOL)kidockShellRemoveSigningCertificateWithError:(NSError * _Nullable * _Nullable)outError;
#endif
- (KiDockJITStatus)kidockShellReprobeJITStatusWithCSFlags:(uint32_t * _Nullable)outFlags;
- (uint64_t)kidockShellActiveSymbolMissSessionIDForApp:(KiDockAppEntry *)entry
                                        fromController:(KiDockGuestHostViewController *)hostController;
- (void)kidockShellHandleMemoryPressure:(KiDockMemoryPressureLevel)level
                              telemetry:(kidock_memory_telemetry_t)telemetry
                                 forApp:(KiDockAppEntry *)entry;
- (void)kidockShellSurfaceDidResize:(CGSize)size
                              scale:(CGFloat)scale
                          refreshHz:(double)refreshHz
                             forApp:(KiDockAppEntry *)entry;
- (void)kidockShellSurfaceDidResize:(CGSize)size
                              scale:(CGFloat)scale
                          refreshHz:(double)refreshHz
                             forApp:(KiDockAppEntry *)entry
                     fromController:(KiDockGuestHostViewController *)hostController;
- (void)kidockShellSetFrameRateCap:(uint32_t)fpsCap
                            forApp:(KiDockAppEntry *)entry;
- (void)kidockShellSetFrameRateCap:(uint32_t)fpsCap
                            forApp:(KiDockAppEntry *)entry
                    fromController:(KiDockGuestHostViewController *)hostController;
@end

NS_ASSUME_NONNULL_END

#import "kidock_guest_host_vc.h"
#import "kidock_launchpad_vc.h"

NS_ASSUME_NONNULL_BEGIN

/* Navigation container forwarding status bar, home indicator, and pointer lock appearance. */
@interface KiDockNavigationController : UINavigationController
@end

/* Root iPadOS Launchpad launcher showing installed macOS apps, search, and settings. */
@interface KiDockLauncherViewController : KiDockLaunchpadViewController
@end

/* Multi-window iPadOS scene delegate supporting launcher, guest windows, and transient reconnect. */
@interface KiDockShellSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong, nullable) UIWindow *window;
@end

/* Application delegate wiring multi-window scenes, memory guard, detached sessions, and menu bar. */
@interface KiDockShellAppDelegate : UIResponder <UIApplicationDelegate>
@property (class, nonatomic, weak, nullable) id<KiDockRuntimeHostDelegate> sharedRuntimeDelegate;
@property (class, nonatomic, weak, readonly, nullable) KiDockMenuBridge *activeMenuBridge;

+ (void)setActiveMenuBridge:(nullable KiDockMenuBridge *)bridge;
+ (void)clearActiveMenuBridgeIfMatching:(KiDockMenuBridge *)bridge;
+ (void)registerActiveGuestHost:(KiDockGuestHostViewController *)host;
+ (void)unregisterActiveGuestHost:(KiDockGuestHostViewController *)host;
+ (BOOL)isAppCurrentlyRunning:(KiDockAppEntry *)entry;
+ (BOOL)beginCacheCleanupForBundleIdentifier:(NSString *)bundleIdentifier;
+ (void)endCacheCleanupForBundleIdentifier:(NSString *)bundleIdentifier;
+ (BOOL)isCacheCleanupActiveForBundleIdentifier:(nullable NSString *)bundleIdentifier;
+ (BOOL)tryBeginGuestLaunchForHost:(KiDockGuestHostViewController *)host;

/* Present an alert safely once the hosting controller is idle and visible on main thread. */
+ (void)presentAlertOnController:(nullable UIViewController *)rootVC
                           title:(NSString *)title
                         message:(NSString *)message
                   confirmAction:(nullable UIAlertAction *)extraAction;

/* Retain live guest hosts across transient OS scene disconnects until reconnect or discard. */
+ (void)retainDetachedGuestHost:(KiDockGuestHostViewController *)host
      forSceneSessionIdentifier:(NSString *)sessionID;
+ (nullable KiDockGuestHostViewController *)takeDetachedGuestHostForSceneSessionIdentifier:(NSString *)sessionID;
+ (void)discardDetachedGuestHostForSceneSessionIdentifier:(NSString *)sessionID;

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
+ (void)importExternalURLs:(NSArray<NSURL *> *)urls
     requiresSecurityScope:(BOOL)requiresScope
                   catalog:(KiDockAppCatalog *)catalog
           runtimeDelegate:(nullable id<KiDockRuntimeHostDelegate>)runtimeDelegate
                 presenter:(nullable UIViewController *)presenter;
+ (void)importExternalURLs:(NSArray<NSURL *> *)urls
     requiresSecurityScope:(BOOL)requiresScope
                   catalog:(KiDockAppCatalog *)catalog
                 presenter:(nullable UIViewController *)presenter;
#endif
@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_APP_H */
