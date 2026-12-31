/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure-C press-and-hold multi-touch state machines for D-Pad, Floating Analog
 * Stick, and Edge Modifier & Mouse-Button Rail.
 */
#include "kidock_virtual_controls_core.h"

#include <math.h>
#include <string.h>

static const double kDPadDeadzone = 0.18;
static const double kStickDeadzone = 0.22;
/* cos(67.5 deg) splits a circle into 8 equal 45-degree cardinal/diagonal sectors. */
static const double kOctantAxisThresh = 0.3826834323650898;
static const double kRailTapLockMaxSec = 0.28;

static void push_ev(kidock_input_event_t *out, size_t cap, size_t *count, const kidock_input_event_t *ev) {
    if (out && count && *count < cap) {
        out[(*count)++] = *ev;
    }
}

uint32_t kidock_vpad_dirs_from_vector(double nx, double ny, double deadzone) {
    if (!isfinite(nx) || !isfinite(ny)) return KIDOCK_DIR_NONE;
    double dz = (isfinite(deadzone) && deadzone >= 0.0 && deadzone < 0.95) ? deadzone : 0.20;
    double r = hypot(nx, ny);
    if (r < dz || r <= 1e-9) return KIDOCK_DIR_NONE;
    double ux = nx / r;
    double uy = ny / r;
    uint32_t mask = KIDOCK_DIR_NONE;
    if (uy <= -kOctantAxisThresh) mask |= KIDOCK_DIR_UP;
    if (uy >=  kOctantAxisThresh) mask |= KIDOCK_DIR_DOWN;
    if (ux <= -kOctantAxisThresh) mask |= KIDOCK_DIR_LEFT;
    if (ux >=  kOctantAxisThresh) mask |= KIDOCK_DIR_RIGHT;
    return mask;
}

uint16_t kidock_vpad_vk_for_dir(uint32_t dir_bit, kidock_vpad_keyset_t keyset) {
    if (keyset == KIDOCK_VPAD_KEYS_ARROWS) {
        switch (dir_bit) {
            case KIDOCK_DIR_UP:    return KIDOCK_VK_UpArrow;
            case KIDOCK_DIR_DOWN:  return KIDOCK_VK_DownArrow;
            case KIDOCK_DIR_LEFT:  return KIDOCK_VK_LeftArrow;
            case KIDOCK_DIR_RIGHT: return KIDOCK_VK_RightArrow;
            default:               return KIDOCK_VK_INVALID;
        }
    }
    switch (dir_bit) {
        case KIDOCK_DIR_UP:    return KIDOCK_VK_ANSI_W;
        case KIDOCK_DIR_DOWN:  return KIDOCK_VK_ANSI_S;
        case KIDOCK_DIR_LEFT:  return KIDOCK_VK_ANSI_A;
        case KIDOCK_DIR_RIGHT: return KIDOCK_VK_ANSI_D;
        default:               return KIDOCK_VK_INVALID;
    }
}

static void apply_dir_mask_diff(kidock_vpad_state_t *vp, kidock_input_core_t *core,
                                uint32_t new_mask, double timestamp_sec,
                                kidock_input_event_t *out, size_t cap, size_t *count) {
    static const uint32_t kAllDirs[4] = {
        KIDOCK_DIR_UP, KIDOCK_DIR_DOWN, KIDOCK_DIR_LEFT, KIDOCK_DIR_RIGHT
    };
    uint32_t old_mask = vp->held_dir_mask;
    if (old_mask == new_mask) return;
    vp->held_dir_mask = new_mask;

    /* Release dropped directions first, then press newly active directions cleanly. */
    for (size_t i = 0u; i < 4u; i++) {
        uint32_t bit = kAllDirs[i];
        if ((old_mask & bit) != 0u && (new_mask & bit) == 0u) {
            uint16_t vk = kidock_vpad_vk_for_dir(bit, vp->keyset);
            kidock_input_event_t ev;
            if (vk < 128u && kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_VPAD,
                                                                 vk, false, timestamp_sec, &ev)) {
                push_ev(out, cap, count, &ev);
            }
        }
    }
    for (size_t i = 0u; i < 4u; i++) {
        uint32_t bit = kAllDirs[i];
        if ((old_mask & bit) == 0u && (new_mask & bit) != 0u) {
            uint16_t vk = kidock_vpad_vk_for_dir(bit, vp->keyset);
            kidock_input_event_t ev;
            if (vk < 128u && kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_VPAD,
                                                                 vk, true, timestamp_sec, &ev)) {
                push_ev(out, cap, count, &ev);
            }
        }
    }
}

void kidock_vpad_init(kidock_vpad_state_t *vp, kidock_vpad_mode_t mode,
                      kidock_vpad_keyset_t keyset, double max_radius_pt) {
    if (!vp) return;
    memset(vp, 0, sizeof(*vp));
    vp->mode = mode;
    vp->keyset = keyset;
    vp->max_radius_pt = (isfinite(max_radius_pt) && max_radius_pt >= 16.0) ? max_radius_pt : 56.0;
}

size_t kidock_vpad_reset(kidock_vpad_state_t *vp, kidock_input_core_t *core,
                         double timestamp_sec, kidock_input_event_t *out_events, size_t cap) {
    if (!vp) return 0u;
    size_t count = 0u;
    if (core && vp->held_dir_mask != KIDOCK_DIR_NONE) {
        apply_dir_mask_diff(vp, core, KIDOCK_DIR_NONE, timestamp_sec, out_events, cap, &count);
    } else {
        vp->held_dir_mask = KIDOCK_DIR_NONE;
    }
    vp->touch_active = false;
    vp->touch_id = 0ull;
    vp->knob_norm_x = 0.0;
    vp->knob_norm_y = 0.0;
    return count;
}

size_t kidock_vpad_set_config(kidock_vpad_state_t *vp, kidock_input_core_t *core,
                              kidock_vpad_mode_t mode, kidock_vpad_keyset_t keyset,
                              double timestamp_sec, kidock_input_event_t *out_events, size_t cap) {
    if (!vp) return 0u;
    size_t count = 0u;
    if (vp->mode != mode || vp->keyset != keyset) {
        count = kidock_vpad_reset(vp, core, timestamp_sec, out_events, cap);
        vp->mode = mode;
        vp->keyset = keyset;
    }
    return count;
}

size_t kidock_vpad_handle_touch(kidock_vpad_state_t *vp, kidock_input_core_t *core,
                                uint64_t touch_id, kidock_touch_phase_t phase,
                                double local_x, double local_y,
                                double pad_center_x, double pad_center_y,
                                double timestamp_sec, kidock_input_event_t *out_events, size_t cap) {
    if (!vp || !core || !out_events || cap == 0u || vp->mode == KIDOCK_VPAD_OFF) return 0u;

    size_t count = 0u;
    double rad = (isfinite(vp->max_radius_pt) && vp->max_radius_pt >= 16.0) ? vp->max_radius_pt : 56.0;

    if (phase == KIDOCK_TOUCH_PHASE_BEGAN) {
        if (vp->touch_active) return 0u; /* Ignore second finger inside same pad; keep first thumb rock-solid. */
        if (!isfinite(local_x) || !isfinite(local_y)) return 0u;
        vp->touch_active = true;
        vp->touch_id = touch_id;
        if (vp->mode == KIDOCK_VPAD_ANALOG_STICK) {
            /* Floating stick centers on initial thumb landing inside the pad. */
            vp->origin_x = local_x;
            vp->origin_y = local_y;
            vp->knob_norm_x = 0.0;
            vp->knob_norm_y = 0.0;
            apply_dir_mask_diff(vp, core, KIDOCK_DIR_NONE, timestamp_sec, out_events, cap, &count);
        } else {
            /* D-Pad has fixed center: immediately press direction on touch-down! */
            vp->origin_x = isfinite(pad_center_x) ? pad_center_x : 0.0;
            vp->origin_y = isfinite(pad_center_y) ? pad_center_y : 0.0;
            double nx = (local_x - vp->origin_x) / rad;
            double ny = (local_y - vp->origin_y) / rad;
            double r = hypot(nx, ny);
            if (r > 1.0) { nx /= r; ny /= r; }
            vp->knob_norm_x = nx;
            vp->knob_norm_y = ny;
            uint32_t dirs = kidock_vpad_dirs_from_vector(nx, ny, kDPadDeadzone);
            apply_dir_mask_diff(vp, core, dirs, timestamp_sec, out_events, cap, &count);
        }
        return count;
    }

    if (!vp->touch_active || vp->touch_id != touch_id) return 0u;

    if (phase == KIDOCK_TOUCH_PHASE_MOVED) {
        if (!isfinite(local_x) || !isfinite(local_y)) return 0u;
        double dx = local_x - vp->origin_x;
        double dy = local_y - vp->origin_y;
        double nx = dx / rad;
        double ny = dy / rad;
        double r = hypot(nx, ny);
        if (r > 1.0) {
            nx /= r;
            ny /= r;
        }
        vp->knob_norm_x = nx;
        vp->knob_norm_y = ny;
        double dz = (vp->mode == KIDOCK_VPAD_ANALOG_STICK) ? kStickDeadzone : kDPadDeadzone;
        uint32_t dirs = kidock_vpad_dirs_from_vector(nx, ny, dz);
        apply_dir_mask_diff(vp, core, dirs, timestamp_sec, out_events, cap, &count);
        return count;
    }

    /* ENDED or CANCELLED */
    return kidock_vpad_reset(vp, core, timestamp_sec, out_events, cap);
}

/* --- Edge Modifier & Mouse-Button Rail --- */

static uint16_t rail_item_vk(kidock_rail_item_t item) {
    switch (item) {
        case KIDOCK_RAIL_ITEM_SHIFT: return KIDOCK_VK_Shift;
        case KIDOCK_RAIL_ITEM_OPT:   return KIDOCK_VK_Option;
        case KIDOCK_RAIL_ITEM_CMD:   return KIDOCK_VK_Command;
        case KIDOCK_RAIL_ITEM_ESC:   return KIDOCK_VK_Escape;
        default:                     return KIDOCK_VK_INVALID;
    }
}

static bool rail_item_is_mouse_override(kidock_rail_item_t item) {
    return (item == KIDOCK_RAIL_ITEM_LMB ||
            item == KIDOCK_RAIL_ITEM_MMB ||
            item == KIDOCK_RAIL_ITEM_RMB);
}

static bool rail_item_is_momentary_only(kidock_rail_item_t item) {
    return (item == KIDOCK_RAIL_ITEM_ESC);
}

void kidock_edge_rail_init(kidock_edge_rail_state_t *rail) {
    if (!rail) return;
    memset(rail, 0, sizeof(*rail));
}

void kidock_edge_rail_notify_other_hand_used(kidock_edge_rail_state_t *rail) {
    if (!rail) return;
    for (int i = 0; i < (int)KIDOCK_RAIL_ITEM_COUNT; i++) {
        if (rail->items[i].held) {
            rail->items[i].used_as_chord = true;
        }
    }
}

kidock_mouse_button_override_t kidock_edge_rail_active_button_override(const kidock_edge_rail_state_t *rail) {
    if (!rail) return KIDOCK_BTN_OVERRIDE_NONE;
    /* Held buttons take priority over locked buttons for crisp momentary chording. */
    if (rail->items[KIDOCK_RAIL_ITEM_RMB].held) return KIDOCK_BTN_OVERRIDE_RIGHT;
    if (rail->items[KIDOCK_RAIL_ITEM_MMB].held) return KIDOCK_BTN_OVERRIDE_MIDDLE;
    if (rail->items[KIDOCK_RAIL_ITEM_LMB].held) return KIDOCK_BTN_OVERRIDE_LEFT;
    if (rail->items[KIDOCK_RAIL_ITEM_RMB].locked) return KIDOCK_BTN_OVERRIDE_RIGHT;
    if (rail->items[KIDOCK_RAIL_ITEM_MMB].locked) return KIDOCK_BTN_OVERRIDE_MIDDLE;
    if (rail->items[KIDOCK_RAIL_ITEM_LMB].locked) return KIDOCK_BTN_OVERRIDE_LEFT;
    return KIDOCK_BTN_OVERRIDE_NONE;
}

size_t kidock_edge_rail_handle_touch(kidock_edge_rail_state_t *rail, kidock_input_core_t *core,
                                     kidock_rail_item_t item, uint64_t touch_id,
                                     kidock_touch_phase_t phase, double timestamp_sec,
                                     kidock_input_event_t *out_events, size_t cap) {
    if (!rail || !core || !out_events || cap == 0u ||
        item < 0 || item >= KIDOCK_RAIL_ITEM_COUNT) {
        return 0u;
    }

    size_t count = 0u;
    kidock_rail_slot_t *slot = &rail->items[item];
    uint16_t vk = rail_item_vk(item);

    if (phase == KIDOCK_TOUCH_PHASE_BEGAN) {
        if (slot->held) return 0u;
        slot->held = true;
        slot->touch_id = touch_id;
        slot->down_time = isfinite(timestamp_sec) ? timestamp_sec : 0.0;
        slot->was_locked_on_down = slot->locked;
        slot->used_as_chord = false;

        /* Mouse override buttons are mutually exclusive when locking/pressing. */
        if (rail_item_is_mouse_override(item)) {
            for (int m = (int)KIDOCK_RAIL_ITEM_LMB; m <= (int)KIDOCK_RAIL_ITEM_RMB; m++) {
                if (m != (int)item) {
                    rail->items[m].locked = false;
                }
            }
        } else if (vk < 128u && !slot->was_locked_on_down) {
            kidock_input_event_t ev;
            if (kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_RAIL,
                                                    vk, true, timestamp_sec, &ev)) {
                push_ev(out_events, cap, &count, &ev);
            }
        }
        return count;
    }

    if (!slot->held || slot->touch_id != touch_id) return 0u;
    if (phase == KIDOCK_TOUCH_PHASE_MOVED) return 0u;

    bool is_cancel = (phase == KIDOCK_TOUCH_PHASE_CANCELLED);
    double dur = (isfinite(timestamp_sec) ? timestamp_sec : 0.0) - slot->down_time;
    slot->held = false;
    slot->touch_id = 0ull;

    if (is_cancel || rail_item_is_momentary_only(item)) {
        slot->locked = false;
        if (vk < 128u) {
            kidock_input_event_t ev;
            if (kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_RAIL,
                                                    vk, false, timestamp_sec, &ev)) {
                push_ev(out_events, cap, &count, &ev);
            }
        }
        return count;
    }

    if (slot->was_locked_on_down) {
        /* Second tap unlocks and releases. */
        slot->locked = false;
        if (vk < 128u) {
            kidock_input_event_t ev;
            if (kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_RAIL,
                                                    vk, false, timestamp_sec, &ev)) {
                push_ev(out_events, cap, &count, &ev);
            }
        }
    } else if (slot->used_as_chord || dur >= kRailTapLockMaxSec) {
        /* Held chord: release immediately on lift without locking. */
        slot->locked = false;
        if (vk < 128u) {
            kidock_input_event_t ev;
            if (kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_RAIL,
                                                    vk, false, timestamp_sec, &ev)) {
                push_ev(out_events, cap, &count, &ev);
            }
        }
    } else {
        /* Crisp short tap without chord: lock active! */
        slot->locked = true;
    }
    return count;
}

size_t kidock_edge_rail_reset(kidock_edge_rail_state_t *rail, kidock_input_core_t *core,
                              double timestamp_sec, kidock_input_event_t *out_events, size_t cap) {
    if (!rail) return 0u;
    size_t count = 0u;
    for (int i = 0; i < (int)KIDOCK_RAIL_ITEM_COUNT; i++) {
        bool was_active = rail->items[i].held || rail->items[i].locked;
        memset(&rail->items[i], 0, sizeof(rail->items[i]));
        uint16_t vk = rail_item_vk((kidock_rail_item_t)i);
        if (was_active && core && vk < 128u) {
            kidock_input_event_t ev;
            if (kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_RAIL,
                                                    vk, false, timestamp_sec, &ev)) {
                push_ev(out_events, cap, &count, &ev);
            }
        }
    }
    return count;
}
