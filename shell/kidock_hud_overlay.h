/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Full-bounds pass-through customizable HUD overlay managing independent
 * widgets, live Edit Layout mode (grid, top glass bar, floating widget
 * inspector, + Add / Preset / Reset / Done), floating Trackpad cursor,
 * and automatic native HID virtual gamepad lifecycle.
 */
#ifndef KIDOCK_SHELL_HUD_OVERLAY_H
#define KIDOCK_SHELL_HUD_OVERLAY_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>

#import "../input/kidock_hud_layout.h"
#import "../input/kidock_input_bridge.h"
#import "kidock_virtual_gamepad_bridge.h"

NS_ASSUME_NONNULL_BEGIN

@interface KiDockHUDOverlayView : UIView

@property (nonatomic, weak, nullable) KiDockInputBridge *inputBridge;
@property (nonatomic, strong, readonly) KiDockVirtualGamepadBridge *gamepadBridge;
@property (nonatomic, assign, readonly) kidock_hud_preset_t activePreset;
@property (nonatomic, assign, readonly, getter=isEditMode) BOOL editMode;
@property (nonatomic, assign, getter=isGuestLive) BOOL guestLive;

@property (nonatomic, copy, nullable) void (^onSaveLayout)(kidock_hud_preset_t preset,
                                                           NSString *serializedLayout);
@property (nonatomic, copy, nullable) void (^onEditModeChanged)(BOOL editing);

- (instancetype)initWithFrame:(CGRect)frame
                  inputBridge:(nullable KiDockInputBridge *)bridge NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/* Load layout from persisted serialized string, falling back cleanly to preset. */
- (void)loadPreset:(kidock_hud_preset_t)preset
  serializedLayout:(nullable NSString *)serialized;

/* Switch to a built-in preset immediately (clearing custom overrides for that preset). */
- (void)applyPreset:(kidock_hud_preset_t)preset;

/* Enter or exit live Edit Layout mode; commitEditsAndExit saves changes before exiting. */
- (void)setEditMode:(BOOL)editMode;
- (void)commitEditsAndExit;

/* Update floating Trackpad software cursor visibility and position in overlay coordinates. */
- (void)updateFloatingCursorVisible:(BOOL)visible atPoint:(CGPoint)overlayPoint;

/* Cleanly release all held widget inputs and neutralize virtual gamepad state. */
- (void)cancelAllActiveControls;

/* Release all inputs and disconnect virtual HID gamepad cleanly on guest exit/teardown. */
- (void)teardown;

@end

NS_ASSUME_NONNULL_END
#endif /* TARGET_OS_IPHONE */

#endif /* KIDOCK_SHELL_HUD_OVERLAY_H */
