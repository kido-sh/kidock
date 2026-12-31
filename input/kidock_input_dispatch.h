/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Extended input event dispatcher bridging full kidock_input_event_t payloads
 * into KidoAppKitHost without dropping scroll precision, gesture phase,
 * magnification, key repeat, tablet dynamics, or touch cancellation.
 */
#ifndef KIDOCK_INPUT_DISPATCH_H
#define KIDOCK_INPUT_DISPATCH_H

#include "kidock_input_core.h"

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    KIDOCK_APPKIT_GUEST_EVENT_VERSION = 1u,
};

/* Binary-identical layout to KidoAppKitGuestEvent in KidoAppKitHostCompat.h. */
typedef struct {
    uint32_t struct_size;
    uint32_t version;
    uint32_t event_type;
    uint32_t subtype;
    uint64_t modifier_flags;
    double timestamp;
    double location_x;
    double location_y;
    double delta_x;
    double delta_y;
    double scrolling_delta_x;
    double scrolling_delta_y;
    double magnification;
    double tilt_x;
    double tilt_y;
    float pressure;
    float rotation;
    uint32_t phase;
    uint32_t momentum_phase;
    int32_t click_count;
    int32_t button_number;
    uint32_t button_mask;
    uint16_t key_code;
    uint8_t has_precise_scrolling_deltas;
    uint8_t is_repeat;
    uint8_t is_entering_proximity;
    uint8_t reserved[7];
    const char *characters_utf8;
    const char *characters_unmodified_utf8;
} kidock_appkit_guest_event_t;

_Static_assert(sizeof(kidock_appkit_guest_event_t) == 160u,
               "kidock_appkit_guest_event_t must match KidoAppKitGuestEvent ABI size");

/* Populate a host event payload from kidock_input_event_t; returns false for KIDOCK_EVT_NONE. */
bool kidock_input_dispatch_fill_payload(const kidock_input_event_t *ev,
                                        kidock_appkit_guest_event_t *out_payload);

/* Forward a full kidock_input_event_t to KidoAppKitHost (extended path with legacy fallback). */
void kidock_input_dispatch_event(const kidock_input_event_t *ev);

/* Synchronize warped AppKit bottom-left screen coordinates to KidoAppKitHost. */
void kidock_input_dispatch_sync_warped_cursor(double appkit_x, double appkit_y);

#ifdef __cplusplus
}
#endif

#endif /* KIDOCK_INPUT_DISPATCH_H */
