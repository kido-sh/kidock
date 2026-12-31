/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure-C press-and-hold multi-touch state machines for on-screen D-Pad,
 * Floating Analog Stick, and Edge Modifier & Mouse-Button Rail controls.
 */
#ifndef KIDOCK_VIRTUAL_CONTROLS_CORE_H
#define KIDOCK_VIRTUAL_CONTROLS_CORE_H

#include "kidock_input_core.h"
#include "kidock_touch_input.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    KIDOCK_VPAD_OFF          = 0,
    KIDOCK_VPAD_ANALOG_STICK = 1,
    KIDOCK_VPAD_DPAD         = 2,
} kidock_vpad_mode_t;

typedef enum {
    KIDOCK_VPAD_KEYS_WASD   = 0,
    KIDOCK_VPAD_KEYS_ARROWS = 1,
} kidock_vpad_keyset_t;

/* 4-bit active direction mask supporting cardinal and diagonal holds. */
enum {
    KIDOCK_DIR_NONE  = 0u,
    KIDOCK_DIR_UP    = (1u << 0),
    KIDOCK_DIR_DOWN  = (1u << 1),
    KIDOCK_DIR_LEFT  = (1u << 2),
    KIDOCK_DIR_RIGHT = (1u << 3),
};

typedef enum {
    KIDOCK_RAIL_ITEM_SHIFT = 0,
    KIDOCK_RAIL_ITEM_OPT   = 1,
    KIDOCK_RAIL_ITEM_CMD   = 2,
    KIDOCK_RAIL_ITEM_ESC   = 3,
    KIDOCK_RAIL_ITEM_LMB   = 4,
    KIDOCK_RAIL_ITEM_MMB   = 5,
    KIDOCK_RAIL_ITEM_RMB   = 6,
    KIDOCK_RAIL_ITEM_COUNT = 7,
} kidock_rail_item_t;

typedef struct {
    kidock_vpad_mode_t mode;
    kidock_vpad_keyset_t keyset;

    bool touch_active;
    uint64_t touch_id;
    double origin_x;
    double origin_y;
    double knob_norm_x; /* [-1, 1] for Analog Stick visuals */
    double knob_norm_y; /* [-1, 1] for Analog Stick visuals */
    double max_radius_pt;
    uint32_t held_dir_mask;
} kidock_vpad_state_t;

typedef struct {
    bool held;
    bool locked;
    bool was_locked_on_down;
    bool used_as_chord;
    uint64_t touch_id;
    double down_time;
} kidock_rail_slot_t;

typedef struct {
    kidock_rail_slot_t items[KIDOCK_RAIL_ITEM_COUNT];
} kidock_edge_rail_state_t;

/* Compute 8-way direction bitmask from normalized offset (nx, ny) in [-1, 1] (UIKit Y-down). */
uint32_t kidock_vpad_dirs_from_vector(double nx, double ny, double deadzone);

/* Map single direction bit to macOS virtual key code for the selected keyset. */
uint16_t kidock_vpad_vk_for_dir(uint32_t dir_bit, kidock_vpad_keyset_t keyset);

/* Initialize or reconfigure virtual pad (releasing held direction keys cleanly on change). */
void kidock_vpad_init(kidock_vpad_state_t *vp, kidock_vpad_mode_t mode,
                      kidock_vpad_keyset_t keyset, double max_radius_pt);

size_t kidock_vpad_set_config(kidock_vpad_state_t *vp, kidock_input_core_t *core,
                              kidock_vpad_mode_t mode, kidock_vpad_keyset_t keyset,
                              double timestamp_sec, kidock_input_event_t *out_events, size_t cap);

/*
 * Raw touch entry point for D-Pad (center_x/y fixed to pad center) and Floating Analog Stick
 * (base centers on touch-down or fixed center, clamped by caller). Emits differential
 * KIDOCK_EVT_KEY_DOWN / KIDOCK_EVT_KEY_UP directly through kidock_input_core.
 */
size_t kidock_vpad_handle_touch(kidock_vpad_state_t *vp, kidock_input_core_t *core,
                                uint64_t touch_id, kidock_touch_phase_t phase,
                                double local_x, double local_y,
                                double pad_center_x, double pad_center_y,
                                double timestamp_sec, kidock_input_event_t *out_events, size_t cap);

/* Release all held virtual pad keys cleanly (on cancel, background, or hide). */
size_t kidock_vpad_reset(kidock_vpad_state_t *vp, kidock_input_core_t *core,
                         double timestamp_sec, kidock_input_event_t *out_events, size_t cap);

/* Edge Modifier & Mouse-Button Rail state machine. */
void kidock_edge_rail_init(kidock_edge_rail_state_t *rail);

size_t kidock_edge_rail_handle_touch(kidock_edge_rail_state_t *rail, kidock_input_core_t *core,
                                     kidock_rail_item_t item, uint64_t touch_id,
                                     kidock_touch_phase_t phase, double timestamp_sec,
                                     kidock_input_event_t *out_events, size_t cap);

/* Notify that the other hand interacted with the main canvas while a rail item is held. */
void kidock_edge_rail_notify_other_hand_used(kidock_edge_rail_state_t *rail);

/* Query active mouse-button override (LMB/MMB/RMB) from held or locked rail slots. */
kidock_mouse_button_override_t kidock_edge_rail_active_button_override(const kidock_edge_rail_state_t *rail);

/* Release and unlock every held/locked rail modifier and key cleanly. */
size_t kidock_edge_rail_reset(kidock_edge_rail_state_t *rail, kidock_input_core_t *core,
                              double timestamp_sec, kidock_input_event_t *out_events, size_t cap);

#ifdef __cplusplus
}
#endif

#endif /* KIDOCK_VIRTUAL_CONTROLS_CORE_H */
