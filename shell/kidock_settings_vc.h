/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Native iPadOS Settings UIKit table view controller for global display,
 * overlay, input, and per-app launch/cache preferences.
 */
#ifndef KIDOCK_SHELL_SETTINGS_VC_H
#define KIDOCK_SHELL_SETTINGS_VC_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>

#import "kidock_app_catalog.h"
#import "kidock_settings.h"

NS_ASSUME_NONNULL_BEGIN

@interface KiDockSettingsViewController : UITableViewController

@property (nonatomic, strong, readonly) KiDockSettings *settings;
@property (nonatomic, strong, readonly, nullable) KiDockAppEntry *appEntry;
@property (nonatomic, copy, nullable) dispatch_block_t onDidDismiss;

- (instancetype)initWithSettings:(KiDockSettings *)settings
                        appEntry:(nullable KiDockAppEntry *)appEntry
    NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

+ (UINavigationController *)wrappedModalWithSettings:(KiDockSettings *)settings
                                            appEntry:(nullable KiDockAppEntry *)appEntry
                                        onDidDismiss:(nullable dispatch_block_t)onDidDismiss;

@end

NS_ASSUME_NONNULL_END
#endif /* TARGET_OS_IPHONE */

#endif /* KIDOCK_SHELL_SETTINGS_VC_H */
