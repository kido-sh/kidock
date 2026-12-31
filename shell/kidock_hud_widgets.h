/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Translucent dark-obsidian multi-touch HUD widget views (D-Pad, Analog Stick,
 * standalone LMB/RMB/MMB buttons, animated Tri-State Scroll Wheel/MMB strip,
 * holdable macOS action keys, and native HID gamepad buttons).
 */
#ifndef KIDOCK_SHELL_HUD_WIDGETS_H
#define KIDOCK_SHELL_HUD_WIDGETS_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>

#import "../input/kidock_hud_layout.h"
#import "../input/kidock_input_bridge.h"
#import "kidock_virtual_gamepad_bridge.h"

NS_ASSUME_NONNULL_BEGIN

@interface KiDockHUDWidgetView : UIView

@property (nonatomic, assign, readonly) uint32_t widgetID;
@property (nonatomic, assign, readonly) kidock_hud_widget_t config;
@property (nonatomic, assign) BOOL editMode;
@property (nonatomic, assign) BOOL selectedInEditMode;

@property (nonatomic, weak, nullable) KiDockInputBridge *inputBridge;
@property (nonatomic, weak, nullable) KiDockVirtualGamepadBridge *gamepadBridge;

@property (nonatomic, copy, nullable) dispatch_block_t onLightHaptic;
@property (nonatomic, copy, nullable) dispatch_block_t onMediumHaptic;
@property (nonatomic, copy, nullable) void (^onEditTapped)(KiDockHUDWidgetView *widget);
@property (nonatomic, copy, nullable) void (^onEditDragDelta)(KiDockHUDWidgetView *widget, CGPoint delta);

+ (CGSize)baseSizeForKind:(kidock_hud_widget_kind_t)kind binding:(uint32_t)binding;

- (instancetype)initWithConfig:(const kidock_hud_widget_t *)config NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/* Apply updated widget geometry, scale, opacity, binding, and label. */
- (void)applyConfig:(const kidock_hud_widget_t *)config;

/* Release any held keys, mouse buttons, toggle locks, scroll MMB latch, or gamepad inputs. */
- (void)cancelActiveInput;

@end

NS_ASSUME_NONNULL_END
#endif /* TARGET_OS_IPHONE */

#endif /* KIDOCK_SHELL_HUD_WIDGETS_H */
