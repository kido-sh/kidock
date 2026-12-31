/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure-C dual-mode iPad touchscreen state machine supporting:
 *   - Trackpad Mode (indirect floating software cursor, acceleration curve,
 *     1f tap / double-tap-drag, 2f tap / smooth scroll / pinch, 3f MMB drag)
 *   - Direct Mode (1:1 direct touch with tap deadzone, 1f drag, 350ms haptic
 *     long-press right-click/right-drag, 2f tap / RMB or MMB drag / pinch-to-
 *     scroll zoom / twist rotation, clean finger-transition & cancel safety)
 */
#ifndef KIDOCK_TOUCH_INPUT_H
#define KIDOCK_TOUCH_INPUT_H

#include "kidock_input_core.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    KIDOCK_TOUCH_MODE_TRACKPAD = 0,
    KIDOCK_TOUCH_MODE_DIRECT   = 1,
} kidock_touch_mode_t;

typedef enum {
    KIDOCK_2F_DRAG_RIGHT  = 0,
    KIDOCK_2F_DRAG_MIDDLE = 1,
} kidock_two_finger_drag_action_t;

typedef enum {
    KIDOCK_PINCH_MAGNIFY     = 0,
    KIDOCK_PINCH_SCROLL_ZOOM = 1,
} kidock_pinch_action_t;

typedef enum {
    KIDOCK_TWIST_KEYS_QE    = 0,
    KIDOCK_TWIST_RIGHT_DRAG = 1,
    KIDOCK_TWIST_OFF        = 2,
} kidock_twist_action_t;

typedef enum {
    KIDOCK_BTN_OVERRIDE_NONE   = 0,
    KIDOCK_BTN_OVERRIDE_LEFT   = 1,
    KIDOCK_BTN_OVERRIDE_MIDDLE = 2,
    KIDOCK_BTN_OVERRIDE_RIGHT  = 3,
} kidock_mouse_button_override_t;

typedef enum {
    KIDOCK_TOUCH_PHASE_BEGAN     = 0,
    KIDOCK_TOUCH_PHASE_MOVED     = 1,
    KIDOCK_TOUCH_PHASE_ENDED     = 2,
    KIDOCK_TOUCH_PHASE_CANCELLED = 3,
} kidock_touch_phase_t;

#define KIDOCK_TOUCH_MAX_FINGERS 10u
#define KIDOCK_TOUCH_MAX_OUT     16u

typedef struct {
    kidock_touch_mode_t mode;
    kidock_two_finger_drag_action_t two_finger_drag_action;
    kidock_pinch_action_t pinch_action;
    kidock_twist_action_t twist_action;
    kidock_mouse_button_override_t button_override;
    double pointer_sensitivity; /* [0.25, 2.0] */
    double scroll_sensitivity;  /* [0.25, 2.5] */
    bool natural_scrolling;
} kidock_touch_config_t;

typedef struct {
    uint64_t id;
    double start_x;
    double start_y;
    double cur_x;
    double cur_y;
    double prev_x;
    double prev_y;
    double start_time;
    double last_time;
    bool active;
} kidock_touch_slot_t;

typedef enum {
    KIDOCK_TG_IDLE = 0,
    /* Trackpad states */
    KIDOCK_TG_TP_1F_PENDING,
    KIDOCK_TG_TP_1F_MOVE,
    KIDOCK_TG_TP_TAP_DRAG_CANDIDATE,
    KIDOCK_TG_TP_TAP_DRAG_ACTIVE,
    KIDOCK_TG_TP_2F_PENDING,
    KIDOCK_TG_TP_2F_SCROLL,
    KIDOCK_TG_TP_2F_PINCH,
    KIDOCK_TG_TP_3F_MMB_DRAG,
    /* Direct states */
    KIDOCK_TG_DIR_1F_PENDING,
    KIDOCK_TG_DIR_1F_DRAG,
    KIDOCK_TG_DIR_LONG_PRESS_RMB,
    KIDOCK_TG_DIR_2F_PENDING,
    KIDOCK_TG_DIR_2F_DRAG,
    KIDOCK_TG_DIR_2F_PINCH,
    KIDOCK_TG_DIR_2F_TWIST,
    /* Wait until all fingers lift after a multi-finger gesture ends */
    KIDOCK_TG_COOLDOWN,
} kidock_touch_gesture_state_t;

typedef struct {
    kidock_touch_config_t config;
    kidock_touch_slot_t slots[KIDOCK_TOUCH_MAX_FINGERS];
    size_t active_count;
    kidock_touch_gesture_state_t gesture;

    /* Floating Trackpad software cursor visibility. */
    bool floating_cursor_visible;
    bool began_with_hud_button;

    /* Active button/key latches owned by touch state machine. */
    uint32_t held_button_mask;
    uint16_t held_twist_vk;
    bool scroll_gesture_open;
    bool magnify_gesture_open;

    /* Double-tap-and-drag state (Trackpad mode). */
    bool has_recent_tap;
    double last_tap_up_time;
    double last_tap_x;
    double last_tap_y;

    /* 2-finger / 3-finger geometry anchors. */
    uint64_t mmb_ids[3];
    double group_start_time;
    double anchor_mid_x;
    double anchor_mid_y;
    double prev_mid_x;
    double prev_mid_y;
    double anchor_span;
    double prev_span;
    double anchor_angle;
    double prev_angle;
    double accum_twist_rad;
    double twist_flip_accum_rad;
} kidock_touch_state_t;

/* Default configuration helper (Trackpad mode, 1.0x sensitivity, natural scrolling). */
void kidock_touch_config_default(kidock_touch_config_t *cfg);

/* Apple-style Trackpad pointer acceleration gain for speed (pts/sec) and sensitivity [0.25..2.0]. */
double kidock_trackpad_accel_gain(double speed_pts_per_sec, double pointer_sensitivity);

/* Initialize or reconfigure touch state machine cleanly (releasing active holds on mode switch). */
void kidock_touch_init(kidock_touch_state_t *ts, const kidock_touch_config_t *cfg);
size_t kidock_touch_apply_config(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                 const kidock_touch_config_t *cfg, double timestamp_sec,
                                 kidock_input_event_t *out_events, size_t cap);

/* Hide floating Trackpad software cursor when a real hardware mouse/trackpad or Pencil takes over. */
void kidock_touch_notify_hardware_pointer(kidock_touch_state_t *ts);

typedef struct {
    uint64_t touch_id;
    double ui_x;
    double ui_y;
} kidock_touch_sample_t;

/* Process a single direct finger touch update. Returns count of emitted events. */
size_t kidock_touch_handle_event(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                 uint64_t touch_id, kidock_touch_phase_t phase,
                                 double ui_x, double ui_y, double timestamp_sec,
                                 kidock_input_event_t *out_events, size_t cap);

/* Process a synchronized UIKit multi-touch frame batch (avoids half-frame span skew on 2f/3f move). */
size_t kidock_touch_handle_batch(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                 kidock_touch_phase_t phase,
                                 const kidock_touch_sample_t *samples, size_t sample_count,
                                 double timestamp_sec,
                                 kidock_input_event_t *out_events, size_t cap);

/*
 * Advance time-based transitions (Direct 350ms long-press right-click, Trackpad tap-drag hold).
 * Sets *out_trigger_haptic = true when Direct long-press activates.
 */
size_t kidock_touch_tick(kidock_touch_state_t *ts, kidock_input_core_t *core,
                         double now_sec, kidock_input_event_t *out_events, size_t cap,
                         bool *out_trigger_haptic);

/* Returns true when a pending timer tick is needed (long-press or tap-drag candidate). */
bool kidock_touch_needs_timer_tick(const kidock_touch_state_t *ts);

/* Cancel all active fingers, buttons, twist keys, and gestures safely (zero stuck state). */
size_t kidock_touch_cancel_all(kidock_touch_state_t *ts, kidock_input_core_t *core,
                               double timestamp_sec, kidock_input_event_t *out_events, size_t cap);

/* Query floating software cursor UIKit coordinates and visibility. */
bool kidock_touch_get_floating_cursor(const kidock_touch_state_t *ts,
                                      const kidock_input_core_t *core,
                                      double *out_ui_x, double *out_ui_y);

#ifdef __cplusplus
}
#endif

#endif /* KIDOCK_TOUCH_INPUT_H */
