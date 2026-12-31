/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Dynamic bridge from customizable HUD gamepad widgets to libKidoIOKit's
 * native IOHIDManager virtual controller injection ABI.
 */
#ifndef KIDOCK_SHELL_VIRTUAL_GAMEPAD_BRIDGE_H
#define KIDOCK_SHELL_VIRTUAL_GAMEPAD_BRIDGE_H

#import <Foundation/Foundation.h>
#include <stdbool.h>
#include <stdint.h>

#include "../input/kidock_hud_layout.h"

#ifdef __cplusplus
extern "C" {
#endif

/* ABI-exact mirror of KidoHIDBridge.h exported by libKidoIOKit.dylib. */
enum {
    KIDOCK_HID_BTN_A        = (1u << 0),
    KIDOCK_HID_BTN_B        = (1u << 1),
    KIDOCK_HID_BTN_X        = (1u << 2),
    KIDOCK_HID_BTN_Y        = (1u << 3),
    KIDOCK_HID_BTN_L1       = (1u << 4),
    KIDOCK_HID_BTN_R1       = (1u << 5),
    KIDOCK_HID_BTN_L2       = (1u << 6),
    KIDOCK_HID_BTN_R2       = (1u << 7),
    KIDOCK_HID_BTN_OPTIONS  = (1u << 8),
    KIDOCK_HID_BTN_MENU     = (1u << 9),
    KIDOCK_HID_BTN_L3       = (1u << 10),
    KIDOCK_HID_BTN_R3       = (1u << 11),
    KIDOCK_HID_BTN_HOME     = (1u << 12),
    KIDOCK_HID_BTN_TOUCHPAD = (1u << 13),
    KIDOCK_HID_BTN_MISC1    = (1u << 14),
    KIDOCK_HID_BTN_MISC2    = (1u << 15),
};

enum {
    KIDOCK_HID_DPAD_UP    = (1u << 0),
    KIDOCK_HID_DPAD_DOWN  = (1u << 1),
    KIDOCK_HID_DPAD_LEFT  = (1u << 2),
    KIDOCK_HID_DPAD_RIGHT = (1u << 3),
};

typedef struct {
    uint32_t kind;
    uint32_t vendor_id;
    uint32_t product_id;
    uint32_t version_number;
    uint32_t usage_page;
    uint32_t usage;
    uint32_t location_id;
    uint8_t backed_by_gc_controller;
    uint8_t has_haptics;
    uint8_t is_synthetic;
    uint8_t reserved;
    char product_name[128];
    char manufacturer[128];
    char transport[32];
    char serial_number[64];
} kidock_hid_controller_desc_t;

typedef struct {
    float left_x;
    float left_y;       /* -1.0 (down) .. +1.0 (up) */
    float right_x;
    float right_y;      /* -1.0 (down) .. +1.0 (up) */
    float left_trigger; /*  0.0 .. 1.0 */
    float right_trigger;/*  0.0 .. 1.0 */
    uint32_t buttons;
    uint8_t dpad_mask;
    uint8_t reserved[3];
    uint64_t timestamp;
} kidock_hid_gamepad_state_t;

/* Map a HUD gamepad button enum to its native HID button bitmask. */
uint32_t kidock_hid_button_bit_for_hud_btn(kidock_hud_gamepad_btn_t btn);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_BEGIN

@interface KiDockVirtualGamepadBridge : NSObject

@property (nonatomic, readonly, getter=isConnected) BOOL connected;
@property (nonatomic, readonly, getter=isDesiredActive) BOOL desiredActive;
@property (nonatomic, readonly) uint32_t controllerID;
@property (nonatomic, readonly) kidock_hid_gamepad_state_t currentState;
@property (nonatomic, readonly) NSUInteger openHandleBalance;

- (instancetype)init;
- (instancetype)initWithLibraryPath:(nullable NSString *)libraryPath NS_DESIGNATED_INITIALIZER;

/* Connect synthetic HID controller when active=YES, neutralize & disconnect when NO. */
- (void)setGamepadActive:(BOOL)active;

/* Retry connecting if desiredActive=YES and libKidoIOKit was loaded lazily after activation. */
- (BOOL)retryConnectIfNeeded;

/* UIKit Y-down analog stick inputs are clamped to [-1, 1] and converted to HID Y-up. */
- (void)setLeftStickX:(float)nx yDown:(float)nyDown;
- (void)setRightStickX:(float)nx yDown:(float)nyDown;
- (void)setLeftStickX:(float)nx yDown:(float)nyDown forWidgetID:(uint32_t)widgetID;
- (void)setRightStickX:(float)nx yDown:(float)nyDown forWidgetID:(uint32_t)widgetID;
- (void)setLeftTrigger:(float)value;
- (void)setRightTrigger:(float)value;
- (void)setDPadMask:(uint8_t)dpadMask;
- (void)setDPadMask:(uint8_t)dpadMask forWidgetID:(uint32_t)widgetID;

/* Refcounted HUD gamepad button press/release (supports duplicate button widgets). */
- (void)setGamepadButton:(kidock_hud_gamepad_btn_t)button down:(BOOL)down;

/* Direct 16-button bit update for full HID controller testing. */
- (void)setRawButtonBit:(uint32_t)buttonBit down:(BOOL)down;

/* Neutralize all sticks, triggers, D-Pad, and buttons cleanly without disconnecting. */
- (void)cancelAllInputs;

@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_VIRTUAL_GAMEPAD_BRIDGE_H */
