/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure-C decoupled HUD widget layout model, preset definitions, bounds-checked
 * serialization, and tri-state scroll wheel + middle-click state machine.
 */
#ifndef KIDOCK_HUD_LAYOUT_H
#define KIDOCK_HUD_LAYOUT_H

#include "kidock_input_core.h"
#include "kidock_touch_input.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define KIDOCK_HUD_MAX_WIDGETS         32u
#define KIDOCK_HUD_LABEL_CAP           16u
#define KIDOCK_HUD_MAX_SERIALIZED_LEN  8192u

#define KIDOCK_HUD_X_MIN               0.04f
#define KIDOCK_HUD_X_MAX               0.96f
#define KIDOCK_HUD_Y_MIN               0.06f
#define KIDOCK_HUD_Y_MAX               0.94f
#define KIDOCK_HUD_SCALE_MIN           0.65f
#define KIDOCK_HUD_SCALE_MAX           1.60f
#define KIDOCK_HUD_OPACITY_MIN         0.25f
#define KIDOCK_HUD_OPACITY_MAX         1.00f

#define KIDOCK_SW_DEADZONE_PT          6.0
#define KIDOCK_SW_TAP_MAX_SEC          0.22
#define KIDOCK_SW_HOLD_LATCH_SEC       0.25
#define KIDOCK_SW_DETENT_PT            18.0

typedef enum {
    KIDOCK_HUD_PRESET_OFF          = 0,
    KIDOCK_HUD_PRESET_DESKTOP_GAME = 1,
    KIDOCK_HUD_PRESET_GAMEPAD      = 2,
} kidock_hud_preset_t;

typedef enum {
    KIDOCK_HUD_WIDGET_NONE         = 0,
    KIDOCK_HUD_WIDGET_DPAD         = 1,
    KIDOCK_HUD_WIDGET_STICK        = 2,
    KIDOCK_HUD_WIDGET_MOUSE_BTN    = 3,
    KIDOCK_HUD_WIDGET_SCROLL_WHEEL = 4,
    KIDOCK_HUD_WIDGET_KEY          = 5,
    KIDOCK_HUD_WIDGET_GAMEPAD_BTN  = 6,
} kidock_hud_widget_kind_t;

typedef enum {
    KIDOCK_HUD_DPAD_WASD    = 0,
    KIDOCK_HUD_DPAD_ARROWS  = 1,
    KIDOCK_HUD_DPAD_GAMEPAD = 2,
} kidock_hud_dpad_binding_t;

typedef enum {
    KIDOCK_HUD_STICK_WASD          = 0,
    KIDOCK_HUD_STICK_GAMEPAD_LEFT  = 1,
    KIDOCK_HUD_STICK_GAMEPAD_RIGHT = 2,
} kidock_hud_stick_binding_t;

typedef enum {
    KIDOCK_HUD_MOUSE_LMB = 0,
    KIDOCK_HUD_MOUSE_RMB = 1,
    KIDOCK_HUD_MOUSE_MMB = 2,
} kidock_hud_mouse_binding_t;

typedef enum {
    KIDOCK_HUD_GP_A      = 0,
    KIDOCK_HUD_GP_B      = 1,
    KIDOCK_HUD_GP_X      = 2,
    KIDOCK_HUD_GP_Y      = 3,
    KIDOCK_HUD_GP_L1     = 4,
    KIDOCK_HUD_GP_L2     = 5,
    KIDOCK_HUD_GP_R1     = 6,
    KIDOCK_HUD_GP_R2     = 7,
    KIDOCK_HUD_GP_L3     = 8,
    KIDOCK_HUD_GP_R3     = 9,
    KIDOCK_HUD_GP_SELECT = 10,
    KIDOCK_HUD_GP_START  = 11,
    KIDOCK_HUD_GP_COUNT  = 12,
} kidock_hud_gamepad_btn_t;

typedef struct {
    uint32_t id;
    kidock_hud_widget_kind_t kind;
    uint32_t binding;
    float x_norm;
    float y_norm;
    float scale;
    float opacity;
    bool toggle_lock;
    char label[KIDOCK_HUD_LABEL_CAP];
} kidock_hud_widget_t;

typedef struct {
    kidock_hud_preset_t preset;
    uint32_t next_id;
    size_t count;
    kidock_hud_widget_t widgets[KIDOCK_HUD_MAX_WIDGETS];
} kidock_hud_layout_t;

typedef enum {
    KIDOCK_SW_MODE_IDLE        = 0,
    KIDOCK_SW_MODE_PENDING     = 1,
    KIDOCK_SW_MODE_SCROLLING   = 2,
    KIDOCK_SW_MODE_MMB_LATCHED = 3,
} kidock_scroll_wheel_mode_t;

typedef struct {
    kidock_scroll_wheel_mode_t mode;
    bool touch_active;
    uint64_t touch_id;
    double start_x;
    double start_y;
    double last_x;
    double last_y;
    double down_time;
    double detent_accum;
    double visual_rib_offset;
} kidock_scroll_wheel_fsm_t;

typedef struct {
    bool emit_scroll;
    double scroll_dy;
    kidock_gesture_phase_t scroll_phase;
    int detent_ticks;
    bool emit_mmb_click;
    bool emit_mmb_down;
    bool emit_mmb_up;
    bool emit_mmb_drag;
    double drag_dx;
    double drag_dy;
    bool trigger_latch_haptic;
} kidock_scroll_wheel_out_t;

/* Populate a clean short ASCII label for any widget kind and binding. */
void kidock_hud_default_label(kidock_hud_widget_kind_t kind, uint32_t binding,
                              char *out_buf, size_t out_cap);

/* Clamp position, scale, opacity, binding, and ASCII label in place. */
void kidock_hud_widget_clamp(kidock_hud_widget_t *w);

/* Initialize layout from a built-in preset (OFF, DESKTOP_GAME, GAMEPAD). */
void kidock_hud_layout_init_preset(kidock_hud_layout_t *layout, kidock_hud_preset_t preset);

/* Add an independent widget; returns pointer to inserted slot or NULL if full/invalid. */
kidock_hud_widget_t *kidock_hud_layout_add_widget(kidock_hud_layout_t *layout,
                                                  kidock_hud_widget_kind_t kind,
                                                  uint32_t binding,
                                                  float x_norm,
                                                  float y_norm,
                                                  const char *label_or_null);

/* Duplicate an existing widget with a unique ID and safe screen offset. */
kidock_hud_widget_t *kidock_hud_layout_duplicate_widget(kidock_hud_layout_t *layout,
                                                        uint32_t widget_id);

bool kidock_hud_layout_remove_widget(kidock_hud_layout_t *layout, uint32_t widget_id);
kidock_hud_widget_t *kidock_hud_layout_find_widget(kidock_hud_layout_t *layout, uint32_t widget_id);
const kidock_hud_widget_t *kidock_hud_layout_find_widget_const(const kidock_hud_layout_t *layout,
                                                               uint32_t widget_id);

/* Returns true if any widget in the layout binds to native HID gamepad state. */
bool kidock_hud_layout_has_gamepad_widgets(const kidock_hud_layout_t *layout);

/* Deterministic bounds-checked serialization (returns bytes written, or 0 on error/truncation). */
size_t kidock_hud_layout_serialize(const kidock_hud_layout_t *layout,
                                   char *out_buf, size_t out_cap);

/* Strict bounds-checked deserialization; falls back cleanly to fallback_preset on error. */
bool kidock_hud_layout_deserialize(kidock_hud_layout_t *layout,
                                   const char *data, size_t len,
                                   kidock_hud_preset_t fallback_preset);

/* Tri-state scroll wheel + middle-click (MMB) state machine. */
void kidock_scroll_wheel_init(kidock_scroll_wheel_fsm_t *fsm);
void kidock_scroll_wheel_touch(kidock_scroll_wheel_fsm_t *fsm,
                               uint64_t touch_id,
                               kidock_touch_phase_t phase,
                               double x, double y,
                               double timestamp_sec,
                               kidock_scroll_wheel_out_t *out);
void kidock_scroll_wheel_tick(kidock_scroll_wheel_fsm_t *fsm,
                              double timestamp_sec,
                              kidock_scroll_wheel_out_t *out);
void kidock_scroll_wheel_cancel(kidock_scroll_wheel_fsm_t *fsm,
                                kidock_scroll_wheel_out_t *out);

#ifdef __cplusplus
}
#endif

#endif /* KIDOCK_HUD_LAYOUT_H */
