/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure C desktop input translation state machine mapping iPadOS keyboard,
 * indirect pointer, direct touch fallback, trackpad scroll, pinch-to-zoom,
 * GCMouse pointer-lock, and Apple Pencil pressure/tilt events into macOS
 * NSEvent-compatible structs.
 */
#ifndef KIDOCK_INPUT_CORE_H
#define KIDOCK_INPUT_CORE_H

#include "kidock_vk_keymap.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Event type values matching AppKit NSEventType. */
typedef enum {
    KIDOCK_EVT_NONE                = 0,
    KIDOCK_EVT_LEFT_MOUSE_DOWN     = 1,
    KIDOCK_EVT_LEFT_MOUSE_UP       = 2,
    KIDOCK_EVT_RIGHT_MOUSE_DOWN    = 3,
    KIDOCK_EVT_RIGHT_MOUSE_UP      = 4,
    KIDOCK_EVT_MOUSE_MOVED         = 5,
    KIDOCK_EVT_LEFT_MOUSE_DRAGGED  = 6,
    KIDOCK_EVT_RIGHT_MOUSE_DRAGGED = 7,
    KIDOCK_EVT_MOUSE_ENTERED       = 8,
    KIDOCK_EVT_MOUSE_EXITED        = 9,
    KIDOCK_EVT_KEY_DOWN            = 10,
    KIDOCK_EVT_KEY_UP              = 11,
    KIDOCK_EVT_FLAGS_CHANGED       = 12,
    KIDOCK_EVT_SCROLL_WHEEL        = 22,
    KIDOCK_EVT_TABLET_POINT        = 23,
    KIDOCK_EVT_TABLET_PROXIMITY    = 24,
    KIDOCK_EVT_OTHER_MOUSE_DOWN    = 25,
    KIDOCK_EVT_OTHER_MOUSE_UP      = 26,
    KIDOCK_EVT_OTHER_MOUSE_DRAGGED = 27,
    KIDOCK_EVT_MAGNIFY             = 30,
    KIDOCK_EVT_MOUSE_CANCELLED     = 40,
} kidock_event_type_t;

/* Subtypes matching AppKit NSEventSubtype. */
typedef enum {
    KIDOCK_SUBTYPE_MOUSE            = 0,
    KIDOCK_SUBTYPE_TABLET_POINT     = 1,
    KIDOCK_SUBTYPE_TABLET_PROXIMITY = 2,
    KIDOCK_SUBTYPE_TOUCH            = 3,
} kidock_event_subtype_t;

/* Gesture phase values matching AppKit NSEventPhase. */
typedef enum {
    KIDOCK_GESTURE_NONE       = 0,
    KIDOCK_GESTURE_BEGAN      = 1 << 0,
    KIDOCK_GESTURE_STATIONARY = 1 << 1,
    KIDOCK_GESTURE_CHANGED    = 1 << 2,
    KIDOCK_GESTURE_ENDED      = 1 << 3,
    KIDOCK_GESTURE_CANCELLED  = 1 << 4,
    KIDOCK_GESTURE_MAY_BEGIN  = 1 << 5,
} kidock_gesture_phase_t;

/* Pointer / stylus touch lifecycle. */
typedef enum {
    KIDOCK_INDIRECT_BEGAN      = 0,
    KIDOCK_INDIRECT_MOVED      = 1,
    KIDOCK_INDIRECT_STATIONARY = 2,
    KIDOCK_INDIRECT_ENDED      = 3,
    KIDOCK_INDIRECT_CANCELLED  = 4,
} kidock_indirect_state_t;

/* Mouse button mask bits (0=left, 1=right, 2=middle, 3=back/side1, 4=forward/side2). */
#define KIDOCK_BTN_LEFT      (1u << 0)
#define KIDOCK_BTN_RIGHT     (1u << 1)
#define KIDOCK_BTN_MIDDLE    (1u << 2)
#define KIDOCK_BTN_EXTRA1    (1u << 3)
#define KIDOCK_BTN_EXTRA2    (1u << 4)
#define KIDOCK_BTN_ALL_MASK  (KIDOCK_BTN_LEFT | KIDOCK_BTN_RIGHT | KIDOCK_BTN_MIDDLE | \
                              KIDOCK_BTN_EXTRA1 | KIDOCK_BTN_EXTRA2)
#define KIDOCK_MAX_BUTTONS   5u

#define KIDOCK_CHARS_CAP     16u
#define KIDOCK_MAX_BATCH     8u

typedef struct {
    kidock_event_type_t type;
    kidock_event_subtype_t subtype;
    uint32_t modifiers;
    double timestamp_sec;

    /* AppKit bottom-left (Y-up) coordinates in window points. */
    double window_x;
    double window_y;

    /* Relative pointer delta (NSEvent convention: +dx right, +dy down). */
    double delta_x;
    double delta_y;

    /* Scroll payload: continuous points + integer clamped wheel ticks. */
    double scroll_delta_x;
    double scroll_delta_y;
    int32_t scroll_line_x;
    int32_t scroll_line_y;
    bool scroll_precise;
    kidock_gesture_phase_t gesture_phase;

    /* Pinch magnification delta (NSEvent.magnification). */
    double magnification;

    /* Keyboard payload. */
    uint16_t key_code;
    bool is_repeat;
    char characters[KIDOCK_CHARS_CAP];
    char characters_unmodified[KIDOCK_CHARS_CAP];

    /* Pointer button payload (macOS buttonNumber: 0=L, 1=R, 2=M, 3=Side1, 4=Side2). */
    int32_t button_number;
    uint32_t button_mask;
    int32_t click_count;

    /* Tablet / Apple Pencil payload. */
    float pressure;        /* [0.0, 1.0] */
    double tilt_x;         /* [-1.0, 1.0], +right */
    double tilt_y;         /* [-1.0, 1.0], +bottom, -top */
    float rotation_deg;    /* [0.0, 360.0) */
    bool entering_proximity;
} kidock_input_event_t;

typedef enum {
    KIDOCK_VKEY_SRC_GENERAL  = 0,
    KIDOCK_VKEY_SRC_VPAD     = 1,
    KIDOCK_VKEY_SRC_RAIL     = 2,
    KIDOCK_VKEY_SRC_KEYS_BAR = 3,
    KIDOCK_VKEY_SRC_TWIST    = 4,
    KIDOCK_VKEY_SRC_HUD      = 5,
    KIDOCK_VKEY_SRC_SOFT_KB  = 6,
    KIDOCK_VKEY_SRC_COUNT    = 7,
} kidock_vkey_source_t;

typedef struct {
    uint64_t pressed_bits[2];                             /* Derived active physical kVK 0..127 */
    uint64_t pressed_hid_bits[4];                         /* Exact physical USB HID 0x00..0xFF tracking */
    uint64_t virtual_src_bits[KIDOCK_VKEY_SRC_COUNT][2];  /* Per-producer virtual kVK 0..127 ownership */
    uint64_t virtual_pressed_bits[2];                     /* Union of virtual_src_bits across producers */
    uint8_t hud_vk_refcount[128];                         /* Per-key refcount for independent HUD widgets */
    uint32_t modifier_flags;                              /* Physical + virtual + OS-reconciled modifier flags */
    uint32_t os_external_mods;                            /* Pre-held OS modifiers seen from UIKey/UIEvent */
    bool caps_lock_latched;
} kidock_key_state_t;

typedef struct {
    double accum_x;
    double accum_y;
} kidock_scroll_state_t;

typedef struct {
    bool requested;
    bool granted;
    bool app_active;
    uint64_t gc_binding_gen;
} kidock_pointer_lock_t;

typedef struct {
    double cur_x; /* AppKit bottom-left X */
    double cur_y; /* AppKit bottom-left Y */
    double view_w;
    double view_h;

    /* Last raw OS/UIKit indirect pointer sample (AppKit coords), kept separate from warped cur_x/y. */
    bool has_os_cursor;
    double os_cur_x;
    double os_cur_y;
    bool mouse_associated;

    /* Live sensitivity & display scaling configuration. */
    double pointer_sensitivity; /* [0.25, 2.0], default 1.0 */
    double scroll_sensitivity;  /* [0.25, 2.5], default 1.0 */
    double display_scale;       /* [1.0, 4.0], default 1.0 (set to UIScreen.scale by bridge) */
    bool natural_scrolling;     /* default true */

    /* Per-source button ownership masks; buttons_down is their union. */
    uint32_t buttons_indirect;
    uint32_t buttons_secondary;
    uint32_t buttons_direct;
    uint32_t buttons_virtual;
    uint32_t buttons_hud;
    uint8_t hud_btn_refcount[KIDOCK_MAX_BUTTONS];
    uint32_t buttons_pencil;
    uint32_t buttons_gc;
    uint32_t buttons_gc_free;
    uint32_t buttons_down;

    bool inside_view;
    bool indirect_primary_fallback;

    /* Multi-click tracking (shared by indirect pointer and Pencil). */
    int32_t last_click_button;
    int32_t click_count;
    double last_click_time;
    double last_click_x;
    double last_click_y;

    /* Pinch tracking. */
    bool pinch_active;
    double pinch_last_scale;

    /* Apple Pencil hover-owned vs contact-owned proximity tracking. */
    bool pencil_hover_active;
    bool pencil_in_proximity;
    bool pencil_down;
    double pencil_last_x;
    double pencil_last_y;
} kidock_pointer_state_t;

typedef struct {
    kidock_key_state_t keys;
    kidock_scroll_state_t scroll;
    kidock_pointer_state_t pointer;
    kidock_pointer_lock_t pointer_lock;
} kidock_input_core_t;

/* Initialize full input core state machine for a viewport of (view_w, view_h) points. */
void kidock_input_core_init(kidock_input_core_t *core, double view_w, double view_h);
void kidock_input_core_set_view_size(kidock_input_core_t *core, double view_w, double view_h);

/* Sensitivity, natural scrolling, Retina scale normalization, and mouse association state. */
double kidock_clamp_pointer_sensitivity(double sens);
double kidock_clamp_scroll_sensitivity(double sens);
double kidock_clamp_display_scale(double scale);
void kidock_input_core_set_sensitivity(kidock_input_core_t *core,
                                       double pointer_sensitivity,
                                       double scroll_sensitivity,
                                       bool natural_scrolling);
void kidock_input_core_set_display_scale(kidock_input_core_t *core, double display_scale);
void kidock_input_core_set_mouse_associated(kidock_input_core_t *core, bool associated);

/* Warp virtual cursor from UIKit/CG top-left coordinates and return AppKit bottom-left coordinates. */
bool kidock_input_warp_cursor(kidock_input_core_t *core, double ui_x, double ui_y,
                              double *out_ak_x, double *out_ak_y);

/* Coordinate transforms between UIKit top-left (Y-down) and AppKit bottom-left (Y-up). */
bool kidock_uikit_to_appkit_point(double ui_x, double ui_y, double view_w, double view_h,
                                  double *out_ak_x, double *out_ak_y);
bool kidock_appkit_to_uikit_point(double ak_x, double ak_y, double view_w, double view_h,
                                  double *out_ui_x, double *out_ui_y);

/* Apple Pencil math helpers (pressure in [0,1], tilt in [-1,1], roll in [0,360)). */
float kidock_pencil_compute_pressure(double force, double max_possible_force);
void kidock_pencil_compute_tilt(double altitude_rad, double azimuth_rad,
                                double *out_tilt_x, double *out_tilt_y);
float kidock_pencil_roll_to_degrees(double roll_rad);

/* Reconcile pre-held OS modifier flags and CapsLock latch from UIKey/UIEvent. */
void kidock_input_sync_os_modifiers(kidock_input_core_t *core, uint32_t os_mod_flags);

/* Reconcile non-active modifier bits while processing a specific modifier key event. */
void kidock_input_sync_os_modifiers_except(kidock_input_core_t *core, uint32_t os_mod_flags,
                                           uint32_t exclude_mod_mask, bool sync_caps_lock);

/* Authoritative OS CapsLock reconciliation on CapsLock key down/up (emits FLAGS_CHANGED if needed). */
bool kidock_input_handle_os_caps_lock(kidock_input_core_t *core, uint32_t hid_usage, bool down,
                                      bool os_caps_active, double timestamp_sec,
                                      kidock_input_event_t *out_event);

/*
 * Keyboard HID usage processing.
 * Passing chars_utf8 == NULL triggers US-ANSI ASCII synthesis; passing "" preserves
 * dead-key empty text. Special kVK_* keys always emit canonical macOS UTF-8.
 */
bool kidock_input_handle_hid_key(kidock_input_core_t *core, uint32_t hid_usage, bool down,
                                 const char *chars_utf8, const char *unmod_utf8,
                                 double timestamp_sec, kidock_input_event_t *out_event);

/*
 * Extended keyboard HID entry point that also passes live OS modifier flags so
 * releasing one modifier key preserves os_external_mods when its opposite key
 * remains held in OS state.
 */
bool kidock_input_handle_hid_key_with_os_mods(kidock_input_core_t *core, uint32_t hid_usage, bool down,
                                              const char *chars_utf8, const char *unmod_utf8,
                                              uint32_t os_mod_flags, bool has_os_mods,
                                              double timestamp_sec, kidock_input_event_t *out_event);

/*
 * Release held keys into out_events (up to cap). Returns exact count written (0 if
 * out_events == NULL or cap == 0); any keys exceeding cap remain tracked for a
 * follow-up call. Clears one key at a time before recomputing modifier flags.
 */
size_t kidock_input_release_all_keys(kidock_input_core_t *core, double timestamp_sec,
                                     kidock_input_event_t *out_events, size_t cap);
size_t kidock_input_release_physical_keys(kidock_input_core_t *core, double timestamp_sec,
                                          kidock_input_event_t *out_events, size_t cap);

bool kidock_input_is_vk_down(const kidock_input_core_t *core, uint16_t vk);

/* Virtual key injection (on-screen D-Pad, Analog Stick, Edge Modifier Rail, Virtual Keys bar). */
bool kidock_input_handle_virtual_vk(kidock_input_core_t *core, uint16_t vk, bool down,
                                    double timestamp_sec, kidock_input_event_t *out_event);
bool kidock_input_handle_virtual_vk_from(kidock_input_core_t *core, kidock_vkey_source_t source,
                                         uint16_t vk, bool down, double timestamp_sec,
                                         kidock_input_event_t *out_event);
size_t kidock_input_release_all_virtual_keys(kidock_input_core_t *core, double timestamp_sec,
                                             kidock_input_event_t *out_events, size_t cap);

/* Refcounted HUD widget virtual key and standalone mouse button helpers (supports duplicate widgets). */
bool kidock_input_handle_hud_vk(kidock_input_core_t *core, uint16_t vk, bool down,
                                double timestamp_sec, kidock_input_event_t *out_event);
size_t kidock_input_release_hud_keys(kidock_input_core_t *core, double timestamp_sec,
                                     kidock_input_event_t *out_events, size_t cap);
size_t kidock_input_handle_hud_mouse_button(kidock_input_core_t *core, int32_t button_number,
                                            bool down, double timestamp_sec,
                                            kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);
size_t kidock_input_release_hud_buttons(kidock_input_core_t *core, double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

/* Soft keyboard keystroke injection with explicit UTF-8 text and optional transient modifiers. */
bool kidock_input_handle_soft_key(kidock_input_core_t *core, uint16_t vk, uint32_t extra_modifiers,
                                  const char *chars_utf8, const char *unmod_utf8, bool down,
                                  double timestamp_sec, kidock_input_event_t *out_event);

/* Virtual cursor motion & button helpers for dual-mode touch and edge rail controls. */
bool kidock_input_move_cursor_relative(kidock_input_core_t *core, double dx_pts, double dy_down_pts,
                                       double timestamp_sec, kidock_input_event_t *out_event);
bool kidock_input_move_cursor_absolute(kidock_input_core_t *core, double ui_x, double ui_y,
                                       bool scale_delta, double timestamp_sec,
                                       kidock_input_event_t *out_event);
bool kidock_input_move_cursor_direct(kidock_input_core_t *core, double ui_x, double ui_y,
                                     double raw_dx_pts, double raw_dy_down_pts,
                                     double timestamp_sec, kidock_input_event_t *out_event);
size_t kidock_input_set_virtual_buttons(kidock_input_core_t *core, uint32_t new_virtual_mask,
                                        double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);
size_t kidock_input_cancel_virtual_buttons(kidock_input_core_t *core, double timestamp_sec,
                                           kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

/* Raw zoom-scroll synthesis (scaled by scroll_sensitivity, bypassing natural-scroll inversion). */
bool kidock_input_handle_zoom_scroll(kidock_input_core_t *core, double dy_pt,
                                     kidock_gesture_phase_t state, double timestamp_sec,
                                     kidock_input_event_t *out_event);

/* Transfer button ownership into GCMouse locked/free modes, emitting only true state diffs. */
size_t kidock_input_transfer_buttons_to_gc(kidock_input_core_t *core, uint32_t live_gc_mask,
                                           double timestamp_sec,
                                           kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);
size_t kidock_input_transfer_buttons_to_gc_free(kidock_input_core_t *core, uint32_t live_free_mask,
                                                double timestamp_sec,
                                                kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

/* Pointer or Apple Pencil hover (enter/move/exit). Writes up to 3 events. */
size_t kidock_input_handle_hover(kidock_input_core_t *core, kidock_gesture_phase_t state,
                                 double ui_x, double ui_y, bool is_pencil,
                                 double altitude_rad, double azimuth_rad,
                                 double timestamp_sec, kidock_input_event_t out_events[3]);

/* Indirect pointer touch update (trackpad / USB mouse clicks and drags). */
size_t kidock_input_handle_indirect_pointer(kidock_input_core_t *core, kidock_indirect_state_t state,
                                            double ui_x, double ui_y, bool raw_mask_nonzero,
                                            uint32_t mapped_button_mask, double timestamp_sec,
                                            kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

/* Secondary indirect pointer button gesture (right-click & right-drag in Free Pointer mode). */
size_t kidock_input_handle_secondary_button(kidock_input_core_t *core, kidock_gesture_phase_t state,
                                            double ui_x, double ui_y, double timestamp_sec,
                                            kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

/* Isolated single-finger direct touchscreen fallback (ignored while Pencil/pinch active). */
size_t kidock_input_handle_direct_touch(kidock_input_core_t *core, kidock_indirect_state_t state,
                                        double ui_x, double ui_y, double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

size_t kidock_input_cancel_direct_touch(kidock_input_core_t *core, double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

/* Scroll wheel translation (discrete or continuous with modf remainder & double clamp). */
bool kidock_input_handle_scroll(kidock_input_core_t *core, double dx_pt, double dy_pt,
                                bool is_discrete, kidock_gesture_phase_t state,
                                double timestamp_sec, kidock_input_event_t *out_event);

void kidock_input_scroll_reset(kidock_input_core_t *core);

/* Pinch-to-zoom magnify gesture at UIKit anchor (ui_x, ui_y). */
bool kidock_input_handle_pinch(kidock_input_core_t *core, kidock_gesture_phase_t state,
                               double scale, double ui_x, double ui_y,
                               double timestamp_sec, kidock_input_event_t *out_event);

/* Apple Pencil contact stroke update (UIKit coords). Writes up to 3 events. */
size_t kidock_input_handle_pencil_touch(kidock_input_core_t *core, kidock_indirect_state_t state,
                                        double ui_x, double ui_y, double force,
                                        double max_possible_force, double altitude_rad,
                                        double azimuth_rad, double roll_rad,
                                        double timestamp_sec, kidock_input_event_t out_events[3]);

/* Pointer-lock state machine & GCMouse relative motion/button handlers. */
bool kidock_pointer_lock_is_effective(const kidock_pointer_lock_t *pl);
bool kidock_pointer_lock_set_requested(kidock_pointer_lock_t *pl, bool requested);
bool kidock_pointer_lock_set_granted(kidock_pointer_lock_t *pl, bool granted);
bool kidock_pointer_lock_set_app_active(kidock_pointer_lock_t *pl, bool active);
uint64_t kidock_pointer_lock_bump_gen(kidock_pointer_lock_t *pl);
bool kidock_pointer_lock_accept_gen(const kidock_pointer_lock_t *pl, uint64_t gen);

bool kidock_input_handle_gc_relative(kidock_input_core_t *core, uint64_t binding_gen,
                                     double dx, double dy, double sensitivity, bool gc_y_up,
                                     double timestamp_sec, kidock_input_event_t *out_event);

size_t kidock_input_handle_gc_buttons(kidock_input_core_t *core, uint64_t binding_gen,
                                      uint32_t new_button_mask, double timestamp_sec,
                                      kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

/* Free-pointer GCMouse middle & auxiliary buttons (active when app_active without pointer lock). */
size_t kidock_input_handle_gc_free_buttons(kidock_input_core_t *core, uint32_t new_free_mask,
                                           double timestamp_sec,
                                           kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

/* Release only GCMouse-owned buttons without disturbing Pencil or indirect pointer drags. */
size_t kidock_input_release_gc_buttons(kidock_input_core_t *core, double timestamp_sec,
                                       kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

/* Release all held pointer buttons across all sources and exit Pencil proximity if active. */
size_t kidock_input_release_all_buttons(kidock_input_core_t *core, double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]);

#ifdef __cplusplus
}
#endif

#endif /* KIDOCK_INPUT_CORE_H */
