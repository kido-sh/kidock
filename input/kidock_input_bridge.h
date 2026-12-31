/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * UIKit + GameController input bridge translating iPadOS hardware keyboard,
 * trackpad, USB mouse, GCMouse pointer-lock, and Apple Pencil input into
 * macOS NSEvent-compatible kidock_input_event_t dispatches.
 */
#ifndef KIDOCK_INPUT_BRIDGE_H
#define KIDOCK_INPUT_BRIDGE_H

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include "kidock_input_core.h"
#include "kidock_touch_input.h"
#include "kidock_virtual_controls_core.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^KiDockInputEventBlock)(const kidock_input_event_t *event);
typedef void (^KiDockFloatingCursorBlock)(BOOL visible, CGPoint uiPoint);

@protocol KiDockInputBridgeDelegate <NSObject>
@optional
- (void)kidockInputBridgeDidChangePointerLockRequested:(BOOL)requested
                                             effective:(BOOL)effective;
@end

@interface KiDockInputBridge : NSObject <UIGestureRecognizerDelegate>

@property (nonatomic, weak, nullable) id<KiDockInputBridgeDelegate> delegate;
@property (nonatomic, copy, nullable) KiDockInputEventBlock eventHandler;
@property (nonatomic, copy, nullable) KiDockFloatingCursorBlock onFloatingCursorChanged;
@property (nonatomic, copy, nullable) dispatch_block_t onTouchHapticRequested;
@property (nonatomic, copy, nullable) dispatch_block_t onDirectCanvasTouch;
@property (nonatomic, copy, nullable) dispatch_block_t onHeldInputsReleased;
@property (nonatomic, readonly) BOOL pointerLockRequested;
@property (nonatomic, readonly) BOOL pointerLockEffective;
@property (nonatomic, assign) double relativePointerSensitivity;
@property (nonatomic, assign) double scrollSensitivity;
@property (nonatomic, assign) BOOL naturalScrolling;
@property (nonatomic, assign) BOOL enableDirectTouchFallback;
@property (nonatomic, assign) kidock_touch_mode_t touchMode;
@property (nonatomic, assign) kidock_two_finger_drag_action_t twoFingerDragAction;
@property (nonatomic, assign) kidock_pinch_action_t pinchAction;
@property (nonatomic, assign) kidock_twist_action_t twistAction;
@property (nonatomic, assign) kidock_mouse_button_override_t mouseButtonOverride;

- (instancetype)initWithEventHandler:(nullable KiDockInputEventBlock)handler NS_DESIGNATED_INITIALIZER;

/* Attach recognizers and system observers to the hosted guest surface view. */
- (void)attachToView:(UIView *)surfaceView;
- (void)detach;

/* Atomically apply full touch and sensitivity configuration in a single update. */
- (void)applyTouchConfiguration:(const kidock_touch_config_t *)config
              enableDirectTouch:(BOOL)enableDirectTouch;

/* Keep coordinate conversion synchronized when the surface view resizes. */
- (void)updateSurfaceSize:(CGSize)size;

/* Hardware keyboard press forwarding; returns unhandled presses for UIKit fallback. */
- (NSSet<UIPress *> *)handlePressesBegan:(NSSet<UIPress *> *)presses
                               withEvent:(nullable UIPressesEvent *)event;
- (NSSet<UIPress *> *)handlePressesEnded:(NSSet<UIPress *> *)presses
                               withEvent:(nullable UIPressesEvent *)event;
- (NSSet<UIPress *> *)handlePressesCancelled:(NSSet<UIPress *> *)presses
                                   withEvent:(nullable UIPressesEvent *)event;

/* Touch forwarding for UITouchTypeIndirectPointer, UITouchTypePencil, and optional direct touch. */
- (void)handleTouchesBegan:(NSSet<UITouch *> *)touches withEvent:(nullable UIEvent *)event;
- (void)handleTouchesMoved:(NSSet<UITouch *> *)touches withEvent:(nullable UIEvent *)event;
- (void)handleTouchesEnded:(NSSet<UITouch *> *)touches withEvent:(nullable UIEvent *)event;
- (void)handleTouchesCancelled:(NSSet<UITouch *> *)touches withEvent:(nullable UIEvent *)event;

/* Request or release OS pointer lock (driven alongside UIViewController.prefersPointerLocked). */
- (void)setPointerLockRequested:(BOOL)requested;
- (void)setGuestPointerLockRequested:(BOOL)requested;
- (void)syncScenePointerLockState:(nullable UIScene *)scene;

/* Synchronize virtual cursor position from CoreGraphics top-left display coordinates. */
- (void)warpCursorToCGPoint:(CGPoint)cgPoint;

/* Virtual controls (on-screen D-Pad, Analog Stick, Edge Rail, HUD widgets, and Soft Keyboard). */
- (void)emitVirtualKeyCode:(uint16_t)vk down:(BOOL)down;
- (void)releaseAllVirtualKeys;
- (void)emitHUDKeyCode:(uint16_t)vk down:(BOOL)down;
- (void)releaseAllHUDKeys;
- (void)emitHUDMouseButton:(int32_t)buttonNumber down:(BOOL)down;
- (void)releaseAllHUDMouseButtons;
- (void)emitHUDScrollDeltaY:(double)deltaY phase:(kidock_gesture_phase_t)phase;
- (void)emitHUDPointerDragDeltaX:(double)dx deltaY:(double)dy;
- (void)emitSoftKeyCode:(uint16_t)vk
         extraModifiers:(uint32_t)extraMods
             characters:(nullable NSString *)chars
             unmodified:(nullable NSString *)unmod
                   down:(BOOL)down;
- (void)emitSoftModifierKeyCode:(uint16_t)vk down:(BOOL)down;
- (void)dispatchVirtualPadState:(kidock_vpad_state_t *)pad
                        touchID:(uint64_t)touchID
                          phase:(kidock_touch_phase_t)phase
                     localPoint:(CGPoint)localPt
                      padCenter:(CGPoint)centerPt;
- (void)resetVirtualPadState:(kidock_vpad_state_t *)pad;
- (void)dispatchEdgeRailState:(kidock_edge_rail_state_t *)rail
                         item:(kidock_rail_item_t)item
                      touchID:(uint64_t)touchID
                        phase:(kidock_touch_phase_t)phase;
- (void)resetEdgeRailState:(kidock_edge_rail_state_t *)rail;

/* Release all held keys and buttons cleanly (on focus loss, close, or pause). */
- (void)releaseAllHeldInputs;

@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_INPUT_BRIDGE_H */
