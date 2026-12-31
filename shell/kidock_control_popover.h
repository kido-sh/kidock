/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Compact in-app control popover providing instant live adjustment and
 * automatic per-app persistence for Touch Mode, Pointer/Scroll Sensitivity,
 * Natural Scrolling, Virtual Controls, and window/session actions.
 */
#ifndef KIDOCK_SHELL_CONTROL_POPOVER_H
#define KIDOCK_SHELL_CONTROL_POPOVER_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>

#import "kidock_app_catalog.h"
#import "kidock_settings.h"

NS_ASSUME_NONNULL_BEGIN

@interface KiDockControlPopoverViewController : UIViewController

@property (nonatomic, strong, readonly) KiDockSettings *settings;
@property (nonatomic, strong, readonly, nullable) KiDockAppEntry *appEntry;

@property (nonatomic, copy) NSString *appTitle;
@property (nonatomic, copy) NSString *statusSubtitle;
@property (nonatomic, copy) NSString *pointerStateLabel;
@property (nonatomic, assign) BOOL statusBarHidden;
@property (nonatomic, assign) BOOL softKeyboardVisible;
@property (nonatomic, assign) BOOL perfHUDEnabled;
@property (nonatomic, assign) NSInteger maxDisplayFPS;

@property (nonatomic, copy, nullable) void (^onFPSCapChanged)(KiDockFrameRateCap fpsCap);
@property (nonatomic, copy, nullable) dispatch_block_t onTogglePointerLock;
@property (nonatomic, copy, nullable) dispatch_block_t onToggleStatusBar;
@property (nonatomic, copy, nullable) dispatch_block_t onEditHUDLayout;
@property (nonatomic, copy, nullable) dispatch_block_t onToggleSoftKeyboard;
@property (nonatomic, copy, nullable) dispatch_block_t onShowTouchGuide;
@property (nonatomic, copy, nullable) dispatch_block_t onTogglePerfHUD;
@property (nonatomic, copy, nullable) dispatch_block_t onInspectMissingSymbols;
@property (nonatomic, copy, nullable) dispatch_block_t onOpenSettings;
@property (nonatomic, copy, nullable) dispatch_block_t onCloseApp;

- (instancetype)initWithSettings:(KiDockSettings *)settings
                        appEntry:(nullable KiDockAppEntry *)appEntry NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

- (void)refreshTitles;

@end

NS_ASSUME_NONNULL_END
#endif /* TARGET_OS_IPHONE */

#endif /* KIDOCK_SHELL_CONTROL_POPOVER_H */
