/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Full iPadOS soft keyboard responder + dark frosted accessory toolbar
 * translating UIKeyInput text and latched modifiers into macOS key events.
 */
#ifndef KIDOCK_SHELL_SOFT_KEYBOARD_H
#define KIDOCK_SHELL_SOFT_KEYBOARD_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "../input/kidock_input_core.h"

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#import "../input/kidock_input_bridge.h"
#endif

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    bool valid;
    uint16_t vk;
    uint32_t extra_modifiers;
    char characters[KIDOCK_CHARS_CAP];
    char characters_unmodified[KIDOCK_CHARS_CAP];
} kidock_soft_kb_key_action_t;

typedef struct {
    uint32_t latched_mods; /* KIDOCK_MOD_SHIFT | CONTROL | OPTION | COMMAND */
} kidock_soft_kb_state_t;

/* Pure-C host-testable keystroke translation and modifier latch helpers. */
void kidock_soft_kb_init(kidock_soft_kb_state_t *kb);

/* Map a single ASCII character into macOS kVK_*, Shift flag, and UTF-8 strings. */
bool kidock_soft_kb_translate_ascii(char ch, uint32_t active_mods,
                                    kidock_soft_kb_key_action_t *out_action);

/* Translate an inserted UTF-8 string into KEY_DOWN + KEY_UP events and release latched mods. */
size_t kidock_soft_kb_process_text(kidock_soft_kb_state_t *kb,
                                   kidock_input_core_t *core,
                                   const char * _Nullable utf8_text,
                                   double timestamp_sec,
                                   kidock_input_event_t * _Nullable out_events,
                                   size_t cap);

/* Emit Delete (Backspace) down + up and release any latched modifiers. */
size_t kidock_soft_kb_delete_backward(kidock_soft_kb_state_t *kb,
                                      kidock_input_core_t *core,
                                      double timestamp_sec,
                                      kidock_input_event_t * _Nullable out_events,
                                      size_t cap);

/* Toggle a latched modifier (KIDOCK_MOD_SHIFT/CONTROL/OPTION/COMMAND) and emit FLAGS_CHANGED. */
bool kidock_soft_kb_toggle_modifier(kidock_soft_kb_state_t *kb,
                                    kidock_input_core_t *core,
                                    uint32_t mod_bit,
                                    double timestamp_sec,
                                    kidock_input_event_t *out_event);

/* Press an accessory special key (Esc, Tab, Arrows) with active latched modifiers. */
size_t kidock_soft_kb_press_special(kidock_soft_kb_state_t *kb,
                                    kidock_input_core_t *core,
                                    uint16_t vk,
                                    double timestamp_sec,
                                    kidock_input_event_t * _Nullable out_events,
                                    size_t cap);

/* Release all latched modifiers cleanly on Hide, resignActive, or teardown. */
size_t kidock_soft_kb_reset(kidock_soft_kb_state_t *kb,
                            kidock_input_core_t *core,
                            double timestamp_sec,
                            kidock_input_event_t * _Nullable out_events,
                            size_t cap);

#ifdef __cplusplus
}
#endif

#if TARGET_OS_IPHONE

typedef NSSet<UIPress *> * _Nonnull (^KiDockSoftKeyboardPressForwardBlock)(
    NSSet<UIPress *> *presses, UIPressesEvent * _Nullable event);

@interface KiDockSoftKeyboardController : NSObject

@property (nonatomic, weak, nullable) KiDockInputBridge *inputBridge;
@property (nonatomic, readonly, getter=isKeyboardVisible) BOOL keyboardVisible;
@property (nonatomic, copy, nullable) void (^onVisibilityChanged)(BOOL visible);
@property (nonatomic, copy, nullable) KiDockSoftKeyboardPressForwardBlock onPressesBegan;
@property (nonatomic, copy, nullable) KiDockSoftKeyboardPressForwardBlock onPressesEnded;
@property (nonatomic, copy, nullable) KiDockSoftKeyboardPressForwardBlock onPressesCancelled;

- (instancetype)initWithInputBridge:(nullable KiDockInputBridge *)inputBridge NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)attachToHostView:(UIView *)hostView;
- (void)detach;

- (void)showKeyboard;
- (void)hideKeyboard;
- (void)toggleKeyboard;

/* Clear latched modifier UI state after external input reset without redundant release events. */
- (void)syncModifiersClearedExternally;

@end

#endif /* TARGET_OS_IPHONE */

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_SOFT_KEYBOARD_H */
