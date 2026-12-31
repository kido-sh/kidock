/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Persistent NSUserDefaults-backed settings model for global display, overlay,
 * input, and per-app launch/cache preferences, plus pure surface-scaling and
 * host-shortcut helper routines testable on macOS host.
 */
#ifndef KIDOCK_SHELL_SETTINGS_H
#define KIDOCK_SHELL_SETTINGS_H

#import <Foundation/Foundation.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "kidock_build_config.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const KiDockSettingsDidChangeNotification;

typedef NS_ENUM(NSInteger, KiDockHomeIconStyle) {
    KiDockHomeIconStyleMacOS    = 0,
    KiDockHomeIconStyleVisionOS = 1,
};

typedef NS_ENUM(NSInteger, KiDockResolutionScale) {
    KiDockResolutionScaleInherit = 0,
    KiDockResolutionScale50      = 50,
    KiDockResolutionScale75      = 75,
    KiDockResolutionScaleNative  = 100,
};

typedef NS_ENUM(NSInteger, KiDockFrameRateCap) {
    KiDockFrameRateCapAuto = 0,
    KiDockFrameRateCap30   = 30,
    KiDockFrameRateCap40   = 40,
    KiDockFrameRateCap60   = 60,
};

typedef NS_ENUM(NSInteger, KiDockOverlayStyle) {
    KiDockOverlayStyleAutoHideHandle = 0,
    KiDockOverlayStyleShortcutsOnly  = 1,
    KiDockOverlayStylePerformanceHUD = 2,
};

typedef NS_ENUM(NSInteger, KiDockDefaultPointerMode) {
    KiDockDefaultPointerModeFree   = 0,
    KiDockDefaultPointerModeLocked = 1,
};

typedef NS_ENUM(NSInteger, KiDockTouchMode) {
    KiDockTouchModeAuto     = 0,
    KiDockTouchModeTrackpad = 1,
    KiDockTouchModeDirect   = 2,
};

typedef NS_ENUM(NSInteger, KiDockTwoFingerDragAction) {
    KiDockTwoFingerDragRight  = 0,
    KiDockTwoFingerDragMiddle = 1,
};

typedef NS_ENUM(NSInteger, KiDockPinchGestureAction) {
    KiDockPinchGestureAuto    = 0,
    KiDockPinchGestureMagnify = 1,
    KiDockPinchGestureScroll  = 2,
};

typedef NS_ENUM(NSInteger, KiDockVirtualPadMode) {
    KiDockVirtualPadOff         = 0,
    KiDockVirtualPadAnalogStick = 1,
    KiDockVirtualPadDPad        = 2,
};

typedef NS_ENUM(NSInteger, KiDockVirtualPadKeyset) {
    KiDockVirtualPadKeysWASD   = 0,
    KiDockVirtualPadKeysArrows = 1,
};

typedef NS_ENUM(NSInteger, KiDockHUDPreset) {
    KiDockHUDPresetOff         = 0,
    KiDockHUDPresetDesktopGame = 1,
    KiDockHUDPresetGamepad     = 2,
};

typedef NS_ENUM(NSInteger, KiDockHostShortcutAction) {
    KiDockHostShortcutNone              = 0,
    KiDockHostShortcutToggleControlMenu = 1,
    KiDockHostShortcutTogglePointerLock = 2,
    KiDockHostShortcutCloseGuest        = 3,
};

/* Modifier bits for pure host-shortcut matching (mirrors UIKeyModifierFlags subset). */
enum {
    KIDOCK_SHORTCUT_MOD_SHIFT   = (1u << 0),
    KIDOCK_SHORTCUT_MOD_CONTROL = (1u << 1),
    KIDOCK_SHORTCUT_MOD_OPTION  = (1u << 2),
    KIDOCK_SHORTCUT_MOD_COMMAND = (1u << 3),
};

/* USB HID Keyboard/Keypad usage IDs for host shortcuts (K, L, W). */
enum {
    KIDOCK_HID_USAGE_K = 0x0Eu,
    KIDOCK_HID_USAGE_L = 0x0Fu,
    KIDOCK_HID_USAGE_W = 0x1Au,
};

typedef struct {
    double logical_width;
    double logical_height;
    double scale_x;
    double scale_y;
    double pixel_width;
    double pixel_height;
    double scale_factor;
    int normalized_percent;
} kidock_scaled_surface_metrics_t;

typedef struct {
    double x;
    double y;
} kidock_hud_point_t;

#ifdef __cplusplus
extern "C" {
#endif

/* Normalize an integer scale percentage to 50, 75, or 100 (default 100). */
int kidock_settings_normalize_scale_percent(int raw_percent);

/* Normalize a stored FPS cap to 0 (Auto), 30, 40, or 60 (default 0 / Auto). */
int kidock_settings_normalize_fps_cap(int raw_fps);

/* Resolve effective runtime FPS cap for the active display's max refresh rate (Hz).
 * On <120 Hz displays, a persisted 40 FPS cap falls back cleanly to 60 FPS. */
int kidock_settings_effective_fps_cap(int raw_fps, int max_display_fps);

/* Populate screen-aware FPS cap options (Auto, 60, [40 on >=120 Hz], 30).
 * Returns the number of choices written (3 on <120 Hz, 4 on >=120 Hz). */
size_t kidock_settings_fps_cap_options(int max_display_fps, int * _Nullable out_caps, size_t out_cap);

/* Compute scaled guest logical bounds and container-fill transform factors. */
kidock_scaled_surface_metrics_t kidock_compute_scaled_surface_metrics(
    double container_width,
    double container_height,
    double display_scale,
    int resolution_scale_percent);

/* Match exact Cmd+Opt+{K, L, W} host control shortcuts (ignores CapsLock). */
KiDockHostShortcutAction kidock_match_host_shortcut(uint32_t modifier_mask,
                                                    uint32_t hid_usage);

/* Clamp draggable HUD pill center strictly inside a safe-area rectangle. */
kidock_hud_point_t kidock_clamp_hud_center(double raw_x,
                                           double raw_y,
                                           double safe_min_x,
                                           double safe_min_y,
                                           double safe_width,
                                           double safe_height,
                                           double pill_width,
                                           double pill_height,
                                           double margin);

/* Sanitize a bundle identifier into a single safe guest container directory name. */
void kidock_settings_sanitize_container_id(const char * _Nullable raw_id,
                                           char *out_buf,
                                           size_t out_cap);

/* Clamp macOS-style pointer (0.25..2.0) and scroll (0.25..2.5) sensitivities. */
double kidock_settings_clamp_pointer_sensitivity(double value);
double kidock_settings_clamp_scroll_sensitivity(double value);

#ifdef __cplusplus
}
#endif

@interface KiDockSettings : NSObject

@property (nonatomic, assign) KiDockHomeIconStyle homeIconStyle;
@property (nonatomic, assign) BOOL hideStatusBarInFullscreen;
@property (nonatomic, assign) KiDockResolutionScale resolutionScale;
@property (nonatomic, assign) KiDockOverlayStyle overlayStyle;
@property (nonatomic, assign) BOOL showPerformanceHUD;
@property (nonatomic, assign) KiDockDefaultPointerMode defaultPointerMode;
@property (nonatomic, assign) BOOL directTouchFallbackEnabled;
@property (nonatomic, assign) BOOL naturalScrollEnabled;
@property (nonatomic, assign) double pointerSensitivity;
@property (nonatomic, assign) double scrollSensitivity;
@property (nonatomic, assign) KiDockTouchMode defaultTouchMode;
@property (nonatomic, assign) KiDockVirtualPadMode defaultVirtualPadMode;
@property (nonatomic, assign) KiDockVirtualPadKeyset defaultVirtualPadKeyset;
@property (nonatomic, assign) BOOL defaultEdgeRailEnabled;
@property (nonatomic, assign) KiDockHUDPreset defaultHudPreset;

@property (nonatomic, readonly) BOOL effectiveShowPerformanceHUD;
@property (nonatomic, readonly) BOOL showsCornerHandle;

+ (instancetype)sharedSettings;
- (instancetype)initWithUserDefaults:(NSUserDefaults *)defaults NS_DESIGNATED_INITIALIZER;
- (instancetype)init;

/* Generic bundle heuristic recommending Direct for game runtimes and Trackpad otherwise. */
+ (KiDockTouchMode)recommendedTouchModeForBundleAtURL:(nullable NSURL *)bundleURL;

/* Per-app launch arguments and resolution scale override (0 = inherit global). */
- (nullable NSString *)customLaunchArgumentsForApp:(nullable NSString *)appIdentifier;
- (void)setCustomLaunchArguments:(nullable NSString *)arguments
                          forApp:(NSString *)appIdentifier;

- (KiDockResolutionScale)resolutionScaleOverrideForApp:(nullable NSString *)appIdentifier;
- (void)setResolutionScaleOverride:(KiDockResolutionScale)scale
                            forApp:(NSString *)appIdentifier;

- (KiDockResolutionScale)effectiveResolutionScaleForApp:(nullable NSString *)appIdentifier;

/* Per-app frame rate cap (0 = Auto, 30, 40 on >=120 Hz ProMotion, 60). */
- (KiDockFrameRateCap)preferredFPSCapForApp:(nullable NSString *)appIdentifier;
- (void)setPreferredFPSCap:(KiDockFrameRateCap)fpsCap forApp:(NSString *)appIdentifier;
- (KiDockFrameRateCap)effectiveFPSCapForApp:(nullable NSString *)appIdentifier
                              maxDisplayFPS:(NSInteger)maxDisplayFPS;

/* Per-app touch mode, sensitivity, gesture, and virtual control preferences (auto-persisted). */
- (KiDockTouchMode)touchModeOverrideForApp:(nullable NSString *)appIdentifier;
- (void)setTouchModeOverride:(KiDockTouchMode)mode forApp:(NSString *)appIdentifier;
- (KiDockTouchMode)effectiveTouchModeForApp:(nullable NSString *)appIdentifier
                                  bundleURL:(nullable NSURL *)bundleURL;

- (double)pointerSensitivityForApp:(nullable NSString *)appIdentifier;
- (void)setPointerSensitivity:(double)sensitivity forApp:(NSString *)appIdentifier;

- (double)scrollSensitivityForApp:(nullable NSString *)appIdentifier;
- (void)setScrollSensitivity:(double)sensitivity forApp:(NSString *)appIdentifier;

- (BOOL)naturalScrollForApp:(nullable NSString *)appIdentifier;
- (void)setNaturalScroll:(BOOL)enabled forApp:(NSString *)appIdentifier;

- (KiDockTwoFingerDragAction)twoFingerDragActionForApp:(nullable NSString *)appIdentifier;
- (void)setTwoFingerDragAction:(KiDockTwoFingerDragAction)action forApp:(NSString *)appIdentifier;

- (KiDockPinchGestureAction)pinchGestureActionForApp:(nullable NSString *)appIdentifier;
- (void)setPinchGestureAction:(KiDockPinchGestureAction)action forApp:(NSString *)appIdentifier;
- (BOOL)effectivePinchToScrollForApp:(nullable NSString *)appIdentifier
                           bundleURL:(nullable NSURL *)bundleURL;

- (KiDockVirtualPadMode)virtualPadModeForApp:(nullable NSString *)appIdentifier;
- (void)setVirtualPadMode:(KiDockVirtualPadMode)mode forApp:(NSString *)appIdentifier;

- (KiDockVirtualPadKeyset)virtualPadKeysetForApp:(nullable NSString *)appIdentifier;
- (void)setVirtualPadKeyset:(KiDockVirtualPadKeyset)keyset forApp:(NSString *)appIdentifier;

- (BOOL)edgeRailEnabledForApp:(nullable NSString *)appIdentifier;
- (void)setEdgeRailEnabled:(BOOL)enabled forApp:(NSString *)appIdentifier;

/* Per-app customizable HUD preset and serialized widget layout (auto-persisted). */
- (KiDockHUDPreset)hudPresetForApp:(nullable NSString *)appIdentifier;
- (void)setHudPreset:(KiDockHUDPreset)preset forApp:(NSString *)appIdentifier;

- (nullable NSString *)hudLayoutSerializedForApp:(nullable NSString *)appIdentifier
                                          preset:(KiDockHUDPreset)preset;
- (void)setHudLayoutSerialized:(nullable NSString *)serialized
                        forApp:(NSString *)appIdentifier
                        preset:(KiDockHUDPreset)preset;

/* Atomically persist preset and serialized layout with a single change notification. */
- (void)setHudPreset:(KiDockHUDPreset)preset
    serializedLayout:(nullable NSString *)serialized
              forApp:(NSString *)appIdentifier;

/* Clear custom per-app HUD layouts while keeping the selected preset. */
- (void)resetCustomHudLayoutsForApp:(NSString *)appIdentifier;

- (nullable NSString *)hudLayoutSerializedForApp:(nullable NSString *)appIdentifier;
- (void)setHudLayoutSerialized:(nullable NSString *)serialized
                        forApp:(NSString *)appIdentifier;

- (void)clearOverridesForApp:(NSString *)appIdentifier;

/* Reset all global settings and per-app overrides to factory defaults. */
- (void)resetToDefaults;

/* Resolve the guest container directory URL for a bundle identifier under Documents/Containers. */
+ (nullable NSURL *)containerURLForBundleIdentifier:(NSString *)bundleIdentifier
                                   documentsRootURL:(nullable NSURL *)documentsRootURL;

/*
 * Safely clear tmp/ and Library/Caches/ inside the app's guest container while
 * preserving Documents/ and Application Support/. Refuses symlink escapes.
 */
+ (BOOL)clearContainerCacheForBundleIdentifier:(NSString *)bundleIdentifier
                              documentsRootURL:(nullable NSURL *)documentsRootURL
                                bytesReclaimed:(uint64_t * _Nullable)outBytesReclaimed
                                         error:(NSError * _Nullable * _Nullable)outError;

@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_SETTINGS_H */
