/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Translucent iPadOS multi-touch virtual control overlays (Holdable D-Pad,
 * Floating Analog Stick, Edge Modifier & Mouse-Button Rail) and macOS-style
 * Trackpad floating software cursor.
 */
#ifndef KIDOCK_SHELL_VIRTUAL_CONTROLS_H
#define KIDOCK_SHELL_VIRTUAL_CONTROLS_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>

#import "../input/kidock_input_bridge.h"
#import "../input/kidock_virtual_controls_core.h"

NS_ASSUME_NONNULL_BEGIN

/* Crisp vector macOS-style floating pointer cursor shown during Trackpad touch mode. */
@interface KiDockFloatingCursorView : UIView
- (void)setCursorVisible:(BOOL)visible atPoint:(CGPoint)point;
@end

/* Full-bounds pass-through overlay hosting virtual navigation pad, edge rail, and Trackpad cursor. */
@interface KiDockVirtualControlsOverlayView : UIView

@property (nonatomic, weak, nullable) KiDockInputBridge *inputBridge;
@property (nonatomic, assign) kidock_vpad_mode_t padMode;
@property (nonatomic, assign) kidock_vpad_keyset_t padKeyset;
@property (nonatomic, assign) BOOL edgeRailEnabled;

- (instancetype)initWithFrame:(CGRect)frame inputBridge:(nullable KiDockInputBridge *)bridge NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/* Update floating Trackpad software cursor visibility and position in overlay coordinates. */
- (void)updateFloatingCursorVisible:(BOOL)visible atPoint:(CGPoint)overlayPoint;

/* Notify when the user touches the main viewport so held Edge Rail keys act as chords. */
- (void)notifyOtherHandCanvasInteraction;

/* Cleanly release all held virtual pad directions, edge modifiers, and button overrides. */
- (void)cancelAllActiveControls;

@end

NS_ASSUME_NONNULL_END
#endif /* TARGET_OS_IPHONE */

#endif /* KIDOCK_SHELL_VIRTUAL_CONTROLS_H */
