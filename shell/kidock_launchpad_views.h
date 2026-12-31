/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Reusable iPadOS Launchpad visual views: dark obsidian-graphite frosted
 * backdrop, dark translucent glass capsule chrome, and dual-style icon grid
 * cell (macOS continuous squircle and visionOS circular liquid-glass icon).
 */
#ifndef KIDOCK_SHELL_LAUNCHPAD_VIEWS_H
#define KIDOCK_SHELL_LAUNCHPAD_VIEWS_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>
#include <stdint.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>

#import "kidock_app_catalog.h"
#import "kidock_settings.h"

NS_ASSUME_NONNULL_BEGIN

@interface KiDockLaunchpadBackdropView : UIView
@property (nonatomic, assign) KiDockHomeIconStyle iconStyle;
- (void)applyPaletteAnimated:(BOOL)animated;
@end

@interface KiDockGlassCapsuleView : UIView
@property (nonatomic, strong, readonly) UIView *contentContainer;
- (instancetype)initWithCornerRadius:(CGFloat)radius;
@end

@interface KiDockLaunchpadCell : UICollectionViewCell <UIPointerInteractionDelegate>
@property (nonatomic, copy, nullable) NSString *representedCatalogID;
@property (nonatomic, assign, readonly) uint64_t requestToken;
@property (nonatomic, strong, readonly) UIView *iconPreviewView;
@property (nonatomic, assign, readonly) KiDockHomeIconStyle iconStyle;
@property (nonatomic, assign, readonly) CGFloat iconSize;
@property (nonatomic, assign, readonly) BOOL isFramelessMacOSIcon;

- (void)configureWithEntry:(KiDockAppEntry *)entry
                 iconStyle:(KiDockHomeIconStyle)style
                  iconSize:(CGFloat)iconSize;
- (void)updateIconSize:(CGFloat)iconSize;
- (void)applyIconStyle:(KiDockHomeIconStyle)style animated:(BOOL)animated;
- (void)showMonogramPlaceholderForEntry:(KiDockAppEntry *)entry;
- (void)setDecodedIconImage:(UIImage *)image isFallback:(BOOL)isFallback animated:(BOOL)animated;
- (void)performLaunchZoomPulseWithCompletion:(dispatch_block_t)completion;
@end

NS_ASSUME_NONNULL_END
#endif /* TARGET_OS_IPHONE */

#endif /* KIDOCK_SHELL_LAUNCHPAD_VIEWS_H */
