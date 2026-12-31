/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Extended input event dispatcher bridging kidock_input_event_t into KidoAppKitHost.
 */
#import "kidock_input_dispatch.h"

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>

#include <math.h>
#include <string.h>

bool kidock_input_dispatch_fill_payload(const kidock_input_event_t *ev,
                                        kidock_appkit_guest_event_t *out_payload) {
    if (!ev || !out_payload || ev->type == KIDOCK_EVT_NONE) {
        return false;
    }

    memset(out_payload, 0, sizeof(*out_payload));
    out_payload->struct_size = (uint32_t)sizeof(*out_payload);
    out_payload->version = KIDOCK_APPKIT_GUEST_EVENT_VERSION;
    out_payload->event_type = (uint32_t)ev->type;
    out_payload->subtype = (uint32_t)ev->subtype;
    out_payload->modifier_flags = (uint64_t)ev->modifiers;
    out_payload->timestamp = isfinite(ev->timestamp_sec) ? ev->timestamp_sec : 0.0;
    out_payload->location_x = isfinite(ev->window_x) ? ev->window_x : 0.0;
    out_payload->location_y = isfinite(ev->window_y) ? ev->window_y : 0.0;

    if (ev->type == KIDOCK_EVT_SCROLL_WHEEL) {
        out_payload->delta_x = (double)ev->scroll_line_x;
        out_payload->delta_y = (double)ev->scroll_line_y;
        out_payload->scrolling_delta_x = isfinite(ev->scroll_delta_x) ? ev->scroll_delta_x : 0.0;
        out_payload->scrolling_delta_y = isfinite(ev->scroll_delta_y) ? ev->scroll_delta_y : 0.0;
        out_payload->has_precise_scrolling_deltas = ev->scroll_precise ? 1u : 0u;
        out_payload->phase = (uint32_t)ev->gesture_phase;
        out_payload->momentum_phase = 0u;
    } else {
        out_payload->delta_x = isfinite(ev->delta_x) ? ev->delta_x : 0.0;
        out_payload->delta_y = isfinite(ev->delta_y) ? ev->delta_y : 0.0;
        out_payload->scrolling_delta_x = isfinite(ev->scroll_delta_x) ? ev->scroll_delta_x : 0.0;
        out_payload->scrolling_delta_y = isfinite(ev->scroll_delta_y) ? ev->scroll_delta_y : 0.0;
        out_payload->has_precise_scrolling_deltas = ev->scroll_precise ? 1u : 0u;
        out_payload->phase = (uint32_t)ev->gesture_phase;
        out_payload->momentum_phase = 0u;
    }

    out_payload->magnification = isfinite(ev->magnification) ? ev->magnification : 0.0;
    out_payload->tilt_x = isfinite(ev->tilt_x) ? ev->tilt_x : 0.0;
    out_payload->tilt_y = isfinite(ev->tilt_y) ? ev->tilt_y : 0.0;
    out_payload->pressure = isfinite(ev->pressure) ? ev->pressure : 0.0f;
    out_payload->rotation = isfinite(ev->rotation_deg) ? ev->rotation_deg : 0.0f;
    out_payload->click_count = ev->click_count;
    out_payload->button_number = ev->button_number;
    out_payload->button_mask = ev->button_mask;
    out_payload->key_code = ev->key_code;
    out_payload->is_repeat = ev->is_repeat ? 1u : 0u;
    out_payload->is_entering_proximity = ev->entering_proximity ? 1u : 0u;
    out_payload->characters_utf8 = (ev->characters[0] != '\0') ? ev->characters : NULL;
    out_payload->characters_unmodified_utf8 =
        (ev->characters_unmodified[0] != '\0') ? ev->characters_unmodified : NULL;
    return true;
}

void kidock_input_dispatch_event(const kidock_input_event_t *ev) {
    kidock_appkit_guest_event_t payload;
    if (!kidock_input_dispatch_fill_payload(ev, &payload)) {
        return;
    }

    Class cls = NSClassFromString(@"KidoAppKitHost");
    if (!cls) return;

    SEL extSel = NSSelectorFromString(@"postExtendedGuestEvent:");
    if ([cls respondsToSelector:extSel]) {
        typedef void (*PostExtFn)(id, SEL, const kidock_appkit_guest_event_t *);
        ((PostExtFn)objc_msgSend)(cls, extSel, &payload);
        return;
    }

    if (ev->type == KIDOCK_EVT_MOUSE_CANCELLED) {
        /* Legacy fallback cannot cancel NSControl directly; release out-of-bounds with clickCount 0. */
        if (payload.button_number == 0) payload.event_type = (uint32_t)KIDOCK_EVT_LEFT_MOUSE_UP;
        else if (payload.button_number == 1) payload.event_type = (uint32_t)KIDOCK_EVT_RIGHT_MOUSE_UP;
        else payload.event_type = (uint32_t)KIDOCK_EVT_OTHER_MOUSE_UP;
        payload.location_x = -10000.0;
        payload.location_y = -10000.0;
        payload.click_count = 0;
    }
    SEL legacySel = NSSelectorFromString(
        @"postGuestEventType:location:modifierFlags:timestamp:deltaX:deltaY:"
        @"scrollDeltaX:scrollDeltaY:characters:charactersIgnoringModifiers:"
        @"keyCode:clickCount:buttonNumber:");
    if (![cls respondsToSelector:legacySel]) return;

    NSString *chars = payload.characters_utf8
                          ? [NSString stringWithUTF8String:payload.characters_utf8]
                          : nil;
    NSString *unchars = payload.characters_unmodified_utf8
                            ? [NSString stringWithUTF8String:payload.characters_unmodified_utf8]
                            : nil;
    typedef void (*PostLegacyFn)(id, SEL, NSUInteger, CGPoint, NSUInteger, NSTimeInterval,
                                 CGFloat, CGFloat, CGFloat, CGFloat, NSString *, NSString *,
                                 unsigned short, NSInteger, NSInteger);
    ((PostLegacyFn)objc_msgSend)(cls, legacySel, (NSUInteger)payload.event_type,
                                 CGPointMake((CGFloat)payload.location_x, (CGFloat)payload.location_y),
                                 (NSUInteger)payload.modifier_flags,
                                 (NSTimeInterval)payload.timestamp,
                                 (CGFloat)payload.delta_x, (CGFloat)payload.delta_y,
                                 (CGFloat)payload.scrolling_delta_x, (CGFloat)payload.scrolling_delta_y,
                                 chars, unchars, payload.key_code,
                                 (NSInteger)payload.click_count, (NSInteger)payload.button_number);
}

void kidock_input_dispatch_sync_warped_cursor(double appkit_x, double appkit_y) {
    if (!isfinite(appkit_x) || !isfinite(appkit_y)) return;
    Class cls = NSClassFromString(@"KidoAppKitHost");
    SEL sel = NSSelectorFromString(@"syncWarpedCursorLocation:");
    if (cls && [cls respondsToSelector:sel]) {
        ((void (*)(id, SEL, CGPoint))objc_msgSend)(
            cls, sel, CGPointMake((CGFloat)appkit_x, (CGFloat)appkit_y));
    }
}
