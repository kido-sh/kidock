/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * KiDock Launchpad Home Screen view controller supporting classic macOS
 * continuous-squircle icons (default) and visionOS circular liquid-glass
 * spatial icons, live search filtering, responsive compositional grid layout,
 * real .icns app icon loading, and native context menus.
 */
#ifndef KIDOCK_SHELL_LAUNCHPAD_VC_H
#define KIDOCK_SHELL_LAUNCHPAD_VC_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>
#include <stdbool.h>

#import "kidock_build_config.h"
#import "kidock_app_catalog.h"
#import "kidock_settings.h"

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
@protocol KiDockRuntimeHostDelegate;
#endif

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    int columns;
    double icon_size;
    double cell_height;
    double inter_item_spacing;
    double line_spacing;
    double horizontal_inset;
} kidock_launchpad_layout_metrics_t;

#ifdef __cplusplus
extern "C" {
#endif

/* Compute responsive Launchpad grid columns, icon size, spacing, and centered insets. */
kidock_launchpad_layout_metrics_t kidock_launchpad_layout_metrics(double container_width,
                                                                  double container_height,
                                                                  bool compact_horizontal);

/* Return icon corner radius: 0.225 * size for macOS squircle, 0.5 * size for visionOS circle. */
double kidock_launchpad_icon_corner_radius(double icon_size, KiDockHomeIconStyle style);

/* Compute bounded 3D hover tilt angles (radians) for visionOS circular glass icons. */
void kidock_launchpad_parallax_angles(double norm_x,
                                      double norm_y,
                                      double * _Nullable out_rot_x,
                                      double * _Nullable out_rot_y);

/* Return true iff this build profile and catalog allow importing or removing apps. */
bool kidock_launchpad_allows_catalog_mutation(bool is_read_only_bundled_catalog);

/* Return true iff Launchpad may expose keyboard shortcuts without stealing modal guest input. */
bool kidock_launchpad_should_expose_key_commands(bool has_window,
                                                 bool has_presented_vc,
                                                 bool has_nav_presented_vc);

#ifdef __cplusplus
}
#endif

/* Filter installed app entries by displayName, bundleIdentifier, or catalogIdentifier. */
FOUNDATION_EXPORT NSArray<KiDockAppEntry *> *kidock_launchpad_filter_apps(
    NSArray<KiDockAppEntry *> *apps,
    NSString * _Nullable query);

#if TARGET_OS_IPHONE

@interface KiDockLaunchpadViewController : UIViewController

@property (nonatomic, strong, readonly) KiDockAppCatalog *catalog;
@property (nonatomic, weak, nullable) id<KiDockRuntimeHostDelegate> runtimeDelegate;

- (instancetype)initWithCatalog:(KiDockAppCatalog *)catalog
                runtimeDelegate:(nullable id<KiDockRuntimeHostDelegate>)runtimeDelegate
    NS_DESIGNATED_INITIALIZER;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

- (void)reloadInstalledApps;
- (void)presentSettingsForApp:(nullable KiDockAppEntry *)entry;
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
- (void)importExternalURLs:(NSArray<NSURL *> *)urls requiresSecurityScope:(BOOL)requiresScope;
#endif

@end

#endif /* TARGET_OS_IPHONE */

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_LAUNCHPAD_VC_H */
