/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure-C dual-mode iPad touchscreen state machine (Trackpad + Direct).
 */
#include "kidock_touch_input.h"

#include <math.h>
#include <string.h>

static const double kPi = 3.14159265358979323846;
static const double kTwoPi = 6.28318530717958647692;

/* Gesture timing & geometry constants (points / seconds / radians). */
static const double kTapDeadzonePt = 8.0;
static const double kTrackpadTapMaxDurSec = 0.28;
static const double kTrackpadDoubleTapWinSec = 0.30;
static const double kTrackpadDoubleTapDistPt = 28.0;
static const double kTrackpadTapDragMovePt = 4.0;
static const double kTrackpadTapDragHoldSec = 0.16;
static const double kTwoFingerTapMaxDurSec = 0.32;
static const double kTwoFingerTapMaxMovePt = 12.0;
static const double kTwoFingerScrollMovePt = 6.0;
static const double kTwoFingerPinchSpanPt = 14.0;
static const double kTwoFingerPinchRatio = 0.08;
static const double kDirectLongPressSec = 0.35;
static const double kDirectTwoFingerDragPt = 8.0;
static const double kDirectTwistThresholdRad = 0.21; /* ~12 deg */
static const double kDirectTwistFlipHysteresisRad = 0.05; /* ~3 deg reversal hysteresis */
static const double kPinchScrollGainPts = 2.4;
static const double kTwistDragPtsPerRad = 180.0;

static void push_ev(kidock_input_event_t *out, size_t cap, size_t *count, const kidock_input_event_t *ev) {
    if (out && count && *count < cap) {
        out[(*count)++] = *ev;
    }
}

static void push_batch(kidock_input_event_t *out, size_t cap, size_t *count,
                       const kidock_input_event_t *batch, size_t n) {
    for (size_t i = 0u; i < n; i++) push_ev(out, cap, count, &batch[i]);
}

static double wrap_angle_delta(double da) {
    while (da > kPi) da -= kTwoPi;
    while (da < -kPi) da += kTwoPi;
    return da;
}

static uint32_t override_to_button_mask(kidock_mouse_button_override_t ov) {
    switch (ov) {
        case KIDOCK_BTN_OVERRIDE_MIDDLE: return KIDOCK_BTN_MIDDLE;
        case KIDOCK_BTN_OVERRIDE_RIGHT:  return KIDOCK_BTN_RIGHT;
        case KIDOCK_BTN_OVERRIDE_LEFT:
        case KIDOCK_BTN_OVERRIDE_NONE:
        default:                         return KIDOCK_BTN_LEFT;
    }
}

void kidock_touch_config_default(kidock_touch_config_t *cfg) {
    if (!cfg) return;
    memset(cfg, 0, sizeof(*cfg));
    cfg->mode = KIDOCK_TOUCH_MODE_TRACKPAD;
    cfg->two_finger_drag_action = KIDOCK_2F_DRAG_RIGHT;
    cfg->pinch_action = KIDOCK_PINCH_MAGNIFY;
    cfg->twist_action = KIDOCK_TWIST_KEYS_QE;
    cfg->button_override = KIDOCK_BTN_OVERRIDE_NONE;
    cfg->pointer_sensitivity = 1.0;
    cfg->scroll_sensitivity = 1.0;
    cfg->natural_scrolling = true;
}

double kidock_trackpad_accel_gain(double speed_pts_per_sec, double pointer_sensitivity) {
    double sens = kidock_clamp_pointer_sensitivity(pointer_sensitivity);
    double v = (isfinite(speed_pts_per_sec) && speed_pts_per_sec > 0.0) ? speed_pts_per_sec : 0.0;
    double base = 0.72;
    if (v <= 80.0) {
        base = 0.72 + (v / 80.0) * 0.28; /* 0.72 .. 1.00 */
    } else if (v <= 500.0) {
        double t = (v - 80.0) / 420.0;
        double smooth = t * t * (3.0 - 2.0 * t);
        base = 1.00 + smooth * 0.85; /* 1.00 .. 1.85 */
    } else {
        double extra = (v - 500.0) / 600.0;
        if (extra > 1.0) extra = 1.0;
        base = 1.85 + extra * 0.75; /* 1.85 .. 2.60 */
    }
    return base * sens;
}

static kidock_touch_slot_t *find_slot(kidock_touch_state_t *ts, uint64_t tid) {
    for (size_t i = 0u; i < KIDOCK_TOUCH_MAX_FINGERS; i++) {
        if (ts->slots[i].active && ts->slots[i].id == tid) return &ts->slots[i];
    }
    return NULL;
}

static kidock_touch_slot_t *alloc_slot(kidock_touch_state_t *ts, uint64_t tid) {
    kidock_touch_slot_t *existing = find_slot(ts, tid);
    if (existing) return existing;
    for (size_t i = 0u; i < KIDOCK_TOUCH_MAX_FINGERS; i++) {
        if (!ts->slots[i].active) {
            memset(&ts->slots[i], 0, sizeof(ts->slots[i]));
            ts->slots[i].active = true;
            ts->slots[i].id = tid;
            ts->active_count++;
            return &ts->slots[i];
        }
    }
    return NULL;
}

static void free_slot(kidock_touch_state_t *ts, uint64_t tid) {
    for (size_t i = 0u; i < KIDOCK_TOUCH_MAX_FINGERS; i++) {
        if (ts->slots[i].active && ts->slots[i].id == tid) {
            ts->slots[i].active = false;
            ts->slots[i].id = 0ull;
            if (ts->active_count > 0u) ts->active_count--;
            return;
        }
    }
}

static size_t collect_active_slots(kidock_touch_state_t *ts, kidock_touch_slot_t *out[KIDOCK_TOUCH_MAX_FINGERS]) {
    size_t n = 0u;
    for (size_t i = 0u; i < KIDOCK_TOUCH_MAX_FINGERS; i++) {
        if (ts->slots[i].active) out[n++] = &ts->slots[i];
    }
    return n;
}

static void compute_centroid(kidock_touch_slot_t *const *slots, size_t n, double *ox, double *oy) {
    double sx = 0.0, sy = 0.0;
    for (size_t i = 0u; i < n; i++) {
        sx += slots[i]->cur_x;
        sy += slots[i]->cur_y;
    }
    if (n > 0u) {
        sx /= (double)n;
        sy /= (double)n;
    }
    if (ox) *ox = sx;
    if (oy) *oy = sy;
}

static void compute_pair_geometry(const kidock_touch_slot_t *a, const kidock_touch_slot_t *b,
                                  double *mid_x, double *mid_y, double *span, double *angle) {
    double dx = b->cur_x - a->cur_x;
    double dy = b->cur_y - a->cur_y;
    if (mid_x) *mid_x = 0.5 * (a->cur_x + b->cur_x);
    if (mid_y) *mid_y = 0.5 * (a->cur_y + b->cur_y);
    if (span) *span = hypot(dx, dy);
    if (angle) *angle = atan2(dy, dx);
}

static bool collect_mmb_slots(kidock_touch_state_t *ts, kidock_touch_slot_t *out[3]) {
    for (size_t i = 0u; i < 3u; i++) {
        kidock_touch_slot_t *s = find_slot(ts, ts->mmb_ids[i]);
        if (!s) return false;
        out[i] = s;
    }
    return true;
}

static bool is_mmb_participant(const kidock_touch_state_t *ts, uint64_t tid) {
    return (tid == ts->mmb_ids[0] || tid == ts->mmb_ids[1] || tid == ts->mmb_ids[2]);
}

static void release_active_holds(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                 bool is_cancel, double timestamp_sec,
                                 kidock_input_event_t *out, size_t cap, size_t *count) {
    if (!ts || !core) return;
    if (ts->held_button_mask != 0u) {
        ts->held_button_mask = 0u;
        kidock_input_event_t batch[KIDOCK_MAX_BATCH];
        size_t n = is_cancel
            ? kidock_input_cancel_virtual_buttons(core, timestamp_sec, batch)
            : kidock_input_set_virtual_buttons(core, 0u, timestamp_sec, batch);
        push_batch(out, cap, count, batch, n);
    }
    if (ts->held_twist_vk != KIDOCK_VK_INVALID) {
        uint16_t vk = ts->held_twist_vk;
        ts->held_twist_vk = KIDOCK_VK_INVALID;
        kidock_input_event_t ev;
        if (kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_TWIST,
                                                vk, false, timestamp_sec, &ev)) {
            push_ev(out, cap, count, &ev);
        }
    }
    if (ts->scroll_gesture_open) {
        ts->scroll_gesture_open = false;
        kidock_input_event_t ev;
        kidock_gesture_phase_t ph = is_cancel ? KIDOCK_GESTURE_CANCELLED : KIDOCK_GESTURE_ENDED;
        if (kidock_input_handle_scroll(core, 0.0, 0.0, false, ph, timestamp_sec, &ev)) {
            push_ev(out, cap, count, &ev);
        }
    }
    if (ts->magnify_gesture_open) {
        ts->magnify_gesture_open = false;
        kidock_input_event_t ev;
        kidock_gesture_phase_t ph = is_cancel ? KIDOCK_GESTURE_CANCELLED : KIDOCK_GESTURE_ENDED;
        double ux = 0.0, uy = 0.0;
        kidock_appkit_to_uikit_point(core->pointer.cur_x, core->pointer.cur_y,
                                     core->pointer.view_w, core->pointer.view_h, &ux, &uy);
        double term_scale = (isfinite(core->pointer.pinch_last_scale) && core->pointer.pinch_last_scale > 0.0001)
                                ? core->pointer.pinch_last_scale : 1.0;
        if (kidock_input_handle_pinch(core, ph, term_scale, ux, uy, timestamp_sec, &ev)) {
            push_ev(out, cap, count, &ev);
        }
    }
}

static void emit_click_at_cursor(kidock_input_core_t *core, uint32_t btn_mask, double ts,
                                 kidock_input_event_t *out, size_t cap, size_t *count) {
    kidock_input_event_t batch[KIDOCK_MAX_BATCH];
    size_t n = kidock_input_set_virtual_buttons(core, btn_mask, ts, batch);
    push_batch(out, cap, count, batch, n);
    n = kidock_input_set_virtual_buttons(core, 0u, ts + 0.016, batch);
    push_batch(out, cap, count, batch, n);
}

static void set_held_button(kidock_touch_state_t *ts, kidock_input_core_t *core,
                            uint32_t btn_mask, double ts_sec,
                            kidock_input_event_t *out, size_t cap, size_t *count) {
    if (ts->held_button_mask == btn_mask) return;
    ts->held_button_mask = btn_mask;
    kidock_input_event_t batch[KIDOCK_MAX_BATCH];
    size_t n = kidock_input_set_virtual_buttons(core, btn_mask, ts_sec, batch);
    push_batch(out, cap, count, batch, n);
}

void kidock_touch_init(kidock_touch_state_t *ts, const kidock_touch_config_t *cfg) {
    if (!ts) return;
    memset(ts, 0, sizeof(*ts));
    if (cfg) {
        ts->config = *cfg;
    } else {
        kidock_touch_config_default(&ts->config);
    }
    ts->config.pointer_sensitivity = kidock_clamp_pointer_sensitivity(ts->config.pointer_sensitivity);
    ts->config.scroll_sensitivity = kidock_clamp_scroll_sensitivity(ts->config.scroll_sensitivity);
    ts->held_twist_vk = KIDOCK_VK_INVALID;
    ts->floating_cursor_visible = false;
}

size_t kidock_touch_apply_config(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                 const kidock_touch_config_t *cfg, double timestamp_sec,
                                 kidock_input_event_t *out_events, size_t cap) {
    if (!ts || !cfg) return 0u;
    size_t count = 0u;
    bool mode_changed = (ts->config.mode != cfg->mode);
    ts->config = *cfg;
    ts->config.pointer_sensitivity = kidock_clamp_pointer_sensitivity(cfg->pointer_sensitivity);
    ts->config.scroll_sensitivity = kidock_clamp_scroll_sensitivity(cfg->scroll_sensitivity);
    if (core) {
        kidock_input_core_set_sensitivity(core, ts->config.pointer_sensitivity,
                                          ts->config.scroll_sensitivity,
                                          ts->config.natural_scrolling);
    }
    if (mode_changed) {
        if (core) {
            release_active_holds(ts, core, true, timestamp_sec, out_events, cap, &count);
        }
        memset(ts->slots, 0, sizeof(ts->slots));
        ts->active_count = 0u;
        ts->gesture = KIDOCK_TG_IDLE;
        ts->has_recent_tap = false;
        ts->floating_cursor_visible = false;
        ts->began_with_hud_button = false;
    }
    return count;
}

void kidock_touch_notify_hardware_pointer(kidock_touch_state_t *ts) {
    if (!ts) return;
    ts->floating_cursor_visible = false;
}

size_t kidock_touch_cancel_all(kidock_touch_state_t *ts, kidock_input_core_t *core,
                               double timestamp_sec, kidock_input_event_t *out_events, size_t cap) {
    if (!ts) return 0u;
    size_t count = 0u;
    if (core) {
        release_active_holds(ts, core, true, timestamp_sec, out_events, cap, &count);
    }
    memset(ts->slots, 0, sizeof(ts->slots));
    ts->active_count = 0u;
    ts->gesture = KIDOCK_TG_IDLE;
    ts->has_recent_tap = false;
    ts->began_with_hud_button = false;
    return count;
}

static void start_two_finger_group(kidock_touch_state_t *ts, double timestamp_sec) {
    kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
    if (collect_active_slots(ts, act) < 2u) return;
    compute_pair_geometry(act[0], act[1], &ts->anchor_mid_x, &ts->anchor_mid_y,
                          &ts->anchor_span, &ts->anchor_angle);
    ts->prev_mid_x = ts->anchor_mid_x;
    ts->prev_mid_y = ts->anchor_mid_y;
    ts->prev_span = ts->anchor_span;
    ts->prev_angle = ts->anchor_angle;
    ts->accum_twist_rad = 0.0;
    ts->twist_flip_accum_rad = 0.0;
    ts->group_start_time = timestamp_sec;
}

static void start_three_finger_mmb(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                   double timestamp_sec,
                                   kidock_input_event_t *out, size_t cap, size_t *count) {
    /* Already in 3-finger MMB drag: ignore additional 4th+ fingers without bouncing MMB. */
    if (ts->gesture == KIDOCK_TG_TP_3F_MMB_DRAG) return;
    kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
    size_t n = collect_active_slots(ts, act);
    if (n < 3u) return;
    release_active_holds(ts, core, false, timestamp_sec, out, cap, count);
    ts->mmb_ids[0] = act[0]->id;
    ts->mmb_ids[1] = act[1]->id;
    ts->mmb_ids[2] = act[2]->id;
    compute_centroid(act, 3u, &ts->anchor_mid_x, &ts->anchor_mid_y);
    ts->prev_mid_x = ts->anchor_mid_x;
    ts->prev_mid_y = ts->anchor_mid_y;
    ts->group_start_time = timestamp_sec;
    ts->gesture = KIDOCK_TG_TP_3F_MMB_DRAG;
    set_held_button(ts, core, KIDOCK_BTN_MIDDLE, timestamp_sec, out, cap, count);
}

static void trackpad_move_cursor(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                 double raw_dx, double raw_dy, double dt, double timestamp_sec,
                                 kidock_input_event_t *out, size_t cap, size_t *count) {
    double safe_dt = (isfinite(dt) && dt >= 0.002 && dt <= 0.25) ? dt : 0.016;
    double speed = hypot(raw_dx, raw_dy) / safe_dt;
    double gain = kidock_trackpad_accel_gain(speed, ts->config.pointer_sensitivity);
    kidock_input_event_t ev;
    if (kidock_input_move_cursor_relative(core, raw_dx * gain, raw_dy * gain, timestamp_sec, &ev)) {
        push_ev(out, cap, count, &ev);
    }
}

static void handle_trackpad_event(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                  uint64_t touch_id, kidock_touch_phase_t phase,
                                  double ui_x, double ui_y, double timestamp_sec,
                                  kidock_input_event_t *out, size_t cap, size_t *count) {
    ts->floating_cursor_visible = true;

    if (phase == KIDOCK_TOUCH_PHASE_BEGAN) {
        kidock_touch_slot_t *s = alloc_slot(ts, touch_id);
        if (!s) return;
        s->start_x = s->cur_x = s->prev_x = ui_x;
        s->start_y = s->cur_y = s->prev_y = ui_y;
        s->start_time = s->last_time = timestamp_sec;

        if (ts->gesture == KIDOCK_TG_COOLDOWN || ts->gesture == KIDOCK_TG_TP_3F_MMB_DRAG) return;

        if (ts->active_count == 1u) {
            bool is_double_tap_candidate =
                ts->has_recent_tap &&
                (timestamp_sec - ts->last_tap_up_time) >= 0.0 &&
                (timestamp_sec - ts->last_tap_up_time) <= kTrackpadDoubleTapWinSec &&
                hypot(ui_x - ts->last_tap_x, ui_y - ts->last_tap_y) <= kTrackpadDoubleTapDistPt;
            ts->has_recent_tap = false;
            if (is_double_tap_candidate && ts->config.button_override == KIDOCK_BTN_OVERRIDE_NONE) {
                ts->gesture = KIDOCK_TG_TP_TAP_DRAG_CANDIDATE;
            } else {
                ts->gesture = KIDOCK_TG_TP_1F_PENDING;
                if (ts->config.button_override != KIDOCK_BTN_OVERRIDE_NONE) {
                    set_held_button(ts, core, override_to_button_mask(ts->config.button_override),
                                    timestamp_sec, out, cap, count);
                }
            }
        } else if (ts->active_count == 2u) {
            if (ts->gesture == KIDOCK_TG_IDLE ||
                ts->gesture == KIDOCK_TG_TP_1F_PENDING ||
                ts->gesture == KIDOCK_TG_TP_1F_MOVE ||
                ts->gesture == KIDOCK_TG_TP_TAP_DRAG_CANDIDATE ||
                ts->gesture == KIDOCK_TG_TP_TAP_DRAG_ACTIVE) {
                release_active_holds(ts, core, true, timestamp_sec, out, cap, count);
                start_two_finger_group(ts, timestamp_sec);
                ts->gesture = KIDOCK_TG_TP_2F_PENDING;
            }
        } else if (ts->active_count >= 3u) {
            start_three_finger_mmb(ts, core, timestamp_sec, out, cap, count);
        }
        return;
    }

    kidock_touch_slot_t *s = find_slot(ts, touch_id);
    if (!s) return;

    if (phase == KIDOCK_TOUCH_PHASE_MOVED) {
        double dt = timestamp_sec - s->last_time;
        s->prev_x = s->cur_x;
        s->prev_y = s->cur_y;
        s->cur_x = ui_x;
        s->cur_y = ui_y;
        s->last_time = timestamp_sec;
        double dx = s->cur_x - s->prev_x;
        double dy = s->cur_y - s->prev_y;

        switch (ts->gesture) {
            case KIDOCK_TG_TP_1F_PENDING: {
                double travel = hypot(s->cur_x - s->start_x, s->cur_y - s->start_y);
                if (travel > kTapDeadzonePt) {
                    ts->gesture = KIDOCK_TG_TP_1F_MOVE;
                    /* Emit incremental (dx, dy) on breakout so single-frame dt never spikes velocity. */
                    trackpad_move_cursor(ts, core, dx, dy, dt, timestamp_sec, out, cap, count);
                }
                break;
            }
            case KIDOCK_TG_TP_1F_MOVE:
                trackpad_move_cursor(ts, core, dx, dy, dt, timestamp_sec, out, cap, count);
                break;
            case KIDOCK_TG_TP_TAP_DRAG_CANDIDATE: {
                double travel = hypot(s->cur_x - s->start_x, s->cur_y - s->start_y);
                if (travel > kTrackpadTapDragMovePt) {
                    ts->gesture = KIDOCK_TG_TP_TAP_DRAG_ACTIVE;
                    set_held_button(ts, core, KIDOCK_BTN_LEFT, timestamp_sec, out, cap, count);
                    trackpad_move_cursor(ts, core, dx, dy, dt, timestamp_sec, out, cap, count);
                }
                break;
            }
            case KIDOCK_TG_TP_TAP_DRAG_ACTIVE:
                trackpad_move_cursor(ts, core, dx, dy, dt, timestamp_sec, out, cap, count);
                break;
            case KIDOCK_TG_TP_2F_PENDING: {
                kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
                if (collect_active_slots(ts, act) < 2u) break;
                double mx = 0.0, my = 0.0, sp = 0.0, ang = 0.0;
                compute_pair_geometry(act[0], act[1], &mx, &my, &sp, &ang);
                double pan_dist = hypot(mx - ts->anchor_mid_x, my - ts->anchor_mid_y);
                double span_diff = fabs(sp - ts->anchor_span);
                double ratio = (ts->anchor_span > 1.0) ? fabs(sp / ts->anchor_span - 1.0) : 0.0;

                if (span_diff > kTwoFingerPinchSpanPt || ratio > kTwoFingerPinchRatio) {
                    ts->gesture = KIDOCK_TG_TP_2F_PINCH;
                    ts->prev_span = sp;
                    ts->prev_mid_x = mx;
                    ts->prev_mid_y = my;
                    if (ts->config.pinch_action == KIDOCK_PINCH_MAGNIFY) {
                        ts->magnify_gesture_open = true;
                        double ux = 0.0, uy = 0.0;
                        kidock_appkit_to_uikit_point(core->pointer.cur_x, core->pointer.cur_y,
                                                     core->pointer.view_w, core->pointer.view_h, &ux, &uy);
                        kidock_input_event_t ev;
                        if (kidock_input_handle_pinch(core, KIDOCK_GESTURE_BEGAN, 1.0, ux, uy, timestamp_sec, &ev)) {
                            push_ev(out, cap, count, &ev);
                        }
                    } else {
                        ts->scroll_gesture_open = true;
                        kidock_input_event_t ev;
                        if (kidock_input_handle_zoom_scroll(core, 0.0, KIDOCK_GESTURE_BEGAN, timestamp_sec, &ev)) {
                            push_ev(out, cap, count, &ev);
                        }
                    }
                } else if (pan_dist > kTwoFingerScrollMovePt) {
                    ts->gesture = KIDOCK_TG_TP_2F_SCROLL;
                    ts->scroll_gesture_open = true;
                    kidock_input_event_t ev;
                    if (kidock_input_handle_scroll(core, 0.0, 0.0, false, KIDOCK_GESTURE_BEGAN, timestamp_sec, &ev)) {
                        push_ev(out, cap, count, &ev);
                    }
                    double sdx = mx - ts->anchor_mid_x;
                    double sdy = my - ts->anchor_mid_y;
                    ts->prev_mid_x = mx;
                    ts->prev_mid_y = my;
                    if (kidock_input_handle_scroll(core, sdx, sdy, false, KIDOCK_GESTURE_CHANGED, timestamp_sec, &ev)) {
                        push_ev(out, cap, count, &ev);
                    }
                }
                break;
            }
            case KIDOCK_TG_TP_2F_SCROLL: {
                kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
                if (collect_active_slots(ts, act) < 2u) break;
                double mx = 0.0, my = 0.0, sp = 0.0, ang = 0.0;
                compute_pair_geometry(act[0], act[1], &mx, &my, &sp, &ang);
                double sdx = mx - ts->prev_mid_x;
                double sdy = my - ts->prev_mid_y;
                ts->prev_mid_x = mx;
                ts->prev_mid_y = my;
                kidock_input_event_t ev;
                if (kidock_input_handle_scroll(core, sdx, sdy, false, KIDOCK_GESTURE_CHANGED, timestamp_sec, &ev)) {
                    push_ev(out, cap, count, &ev);
                }
                break;
            }
            case KIDOCK_TG_TP_2F_PINCH: {
                kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
                if (collect_active_slots(ts, act) < 2u) break;
                double mx = 0.0, my = 0.0, sp = 0.0, ang = 0.0;
                compute_pair_geometry(act[0], act[1], &mx, &my, &sp, &ang);
                double dspan = sp - ts->prev_span;
                ts->prev_span = sp;
                if (ts->config.pinch_action == KIDOCK_PINCH_MAGNIFY) {
                    double scale = (ts->anchor_span > 1.0) ? (sp / ts->anchor_span) : 1.0;
                    double ux = 0.0, uy = 0.0;
                    kidock_appkit_to_uikit_point(core->pointer.cur_x, core->pointer.cur_y,
                                                 core->pointer.view_w, core->pointer.view_h, &ux, &uy);
                    kidock_input_event_t ev;
                    if (kidock_input_handle_pinch(core, KIDOCK_GESTURE_CHANGED, scale, ux, uy, timestamp_sec, &ev)) {
                        push_ev(out, cap, count, &ev);
                    }
                } else {
                    kidock_input_event_t ev;
                    if (kidock_input_handle_zoom_scroll(core, dspan * kPinchScrollGainPts,
                                                        KIDOCK_GESTURE_CHANGED, timestamp_sec, &ev)) {
                        push_ev(out, cap, count, &ev);
                    }
                }
                break;
            }
            case KIDOCK_TG_TP_3F_MMB_DRAG: {
                kidock_touch_slot_t *act[3];
                if (!collect_mmb_slots(ts, act)) break;
                double mx = 0.0, my = 0.0;
                compute_centroid(act, 3u, &mx, &my);
                double cdx = mx - ts->prev_mid_x;
                double cdy = my - ts->prev_mid_y;
                if (fabs(cdx) <= 1e-6 && fabs(cdy) <= 1e-6) break;
                ts->prev_mid_x = mx;
                ts->prev_mid_y = my;
                double sens = ts->config.pointer_sensitivity;
                kidock_input_event_t ev;
                if (kidock_input_move_cursor_relative(core, cdx * sens, cdy * sens, timestamp_sec, &ev)) {
                    push_ev(out, cap, count, &ev);
                }
                break;
            }
            default:
                break;
        }
        return;
    }

    /* ENDED or CANCELLED */
    bool is_cancel = (phase == KIDOCK_TOUCH_PHASE_CANCELLED);
    double start_x = s->start_x, start_y = s->start_y, start_t = s->start_time;
    double cur_x = s->cur_x, cur_y = s->cur_y;
    free_slot(ts, touch_id);

    if (is_cancel) {
        if (ts->gesture == KIDOCK_TG_TP_3F_MMB_DRAG && !is_mmb_participant(ts, touch_id)) {
            return;
        }
        release_active_holds(ts, core, true, timestamp_sec, out, cap, count);
        ts->gesture = (ts->active_count > 0u) ? KIDOCK_TG_COOLDOWN : KIDOCK_TG_IDLE;
        return;
    }

    switch (ts->gesture) {
        case KIDOCK_TG_TP_1F_PENDING: {
            double dur = timestamp_sec - start_t;
            double travel = hypot(cur_x - start_x, cur_y - start_y);
            if (ts->held_button_mask != 0u) {
                release_active_holds(ts, core, false, timestamp_sec, out, cap, count);
            } else if (dur <= kTrackpadTapMaxDurSec && travel <= kTapDeadzonePt) {
                emit_click_at_cursor(core, override_to_button_mask(ts->config.button_override),
                                     timestamp_sec, out, cap, count);
                if (ts->config.button_override == KIDOCK_BTN_OVERRIDE_NONE) {
                    ts->has_recent_tap = true;
                    ts->last_tap_up_time = timestamp_sec;
                    ts->last_tap_x = cur_x;
                    ts->last_tap_y = cur_y;
                }
            }
            ts->gesture = KIDOCK_TG_IDLE;
            break;
        }
        case KIDOCK_TG_TP_1F_MOVE:
            release_active_holds(ts, core, false, timestamp_sec, out, cap, count);
            ts->gesture = KIDOCK_TG_IDLE;
            break;
        case KIDOCK_TG_TP_TAP_DRAG_CANDIDATE:
            /* Quick 2nd tap -> double-click at cursor! */
            emit_click_at_cursor(core, KIDOCK_BTN_LEFT, timestamp_sec, out, cap, count);
            ts->gesture = KIDOCK_TG_IDLE;
            break;
        case KIDOCK_TG_TP_TAP_DRAG_ACTIVE:
            release_active_holds(ts, core, false, timestamp_sec, out, cap, count);
            ts->gesture = KIDOCK_TG_IDLE;
            break;
        case KIDOCK_TG_TP_2F_PENDING: {
            double dur = timestamp_sec - ts->group_start_time;
            double travel = hypot(cur_x - start_x, cur_y - start_y);
            if (dur <= kTwoFingerTapMaxDurSec && travel <= kTwoFingerTapMaxMovePt) {
                emit_click_at_cursor(core, KIDOCK_BTN_RIGHT, timestamp_sec, out, cap, count);
            }
            ts->gesture = (ts->active_count > 0u) ? KIDOCK_TG_COOLDOWN : KIDOCK_TG_IDLE;
            break;
        }
        case KIDOCK_TG_TP_2F_SCROLL:
        case KIDOCK_TG_TP_2F_PINCH:
            release_active_holds(ts, core, false, timestamp_sec, out, cap, count);
            ts->gesture = (ts->active_count > 0u) ? KIDOCK_TG_COOLDOWN : KIDOCK_TG_IDLE;
            break;
        case KIDOCK_TG_TP_3F_MMB_DRAG:
            if (is_mmb_participant(ts, touch_id)) {
                release_active_holds(ts, core, false, timestamp_sec, out, cap, count);
                ts->gesture = (ts->active_count > 0u) ? KIDOCK_TG_COOLDOWN : KIDOCK_TG_IDLE;
            }
            break;
        case KIDOCK_TG_COOLDOWN:
            if (ts->active_count == 0u) ts->gesture = KIDOCK_TG_IDLE;
            break;
        default:
            if (ts->active_count == 0u) ts->gesture = KIDOCK_TG_IDLE;
            break;
    }
    if (ts->gesture == KIDOCK_TG_IDLE) ts->began_with_hud_button = false;
}

static void update_direct_twist_key(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                    uint16_t want_vk, double timestamp_sec,
                                    kidock_input_event_t *out, size_t cap, size_t *count) {
    if (ts->held_twist_vk == want_vk) return;
    if (ts->held_twist_vk != KIDOCK_VK_INVALID) {
        kidock_input_event_t up;
        if (kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_TWIST,
                                                ts->held_twist_vk, false, timestamp_sec, &up)) {
            push_ev(out, cap, count, &up);
        }
        ts->held_twist_vk = KIDOCK_VK_INVALID;
    }
    if (want_vk != KIDOCK_VK_INVALID) {
        kidock_input_event_t dn;
        ts->held_twist_vk = want_vk;
        if (kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_TWIST,
                                                want_vk, true, timestamp_sec, &dn)) {
            push_ev(out, cap, count, &dn);
        }
    }
}

static void handle_direct_event(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                uint64_t touch_id, kidock_touch_phase_t phase,
                                double ui_x, double ui_y, double timestamp_sec,
                                kidock_input_event_t *out, size_t cap, size_t *count) {
    ts->floating_cursor_visible = false;

    if (phase == KIDOCK_TOUCH_PHASE_BEGAN) {
        kidock_touch_slot_t *s = alloc_slot(ts, touch_id);
        if (!s) return;
        s->start_x = s->cur_x = s->prev_x = ui_x;
        s->start_y = s->cur_y = s->prev_y = ui_y;
        s->start_time = s->last_time = timestamp_sec;

        if (ts->gesture == KIDOCK_TG_COOLDOWN || ts->gesture == KIDOCK_TG_TP_3F_MMB_DRAG) return;

        if (ts->active_count == 1u) {
            ts->began_with_hud_button = (core->pointer.buttons_hud != 0u);
            kidock_input_event_t mv;
            if (kidock_input_move_cursor_direct(core, ui_x, ui_y, 0.0, 0.0, timestamp_sec, &mv)) {
                push_ev(out, cap, count, &mv);
            }
            ts->gesture = KIDOCK_TG_DIR_1F_PENDING;
        } else if (ts->active_count == 2u) {
            /* Cleanly cancel any pending/active 1-finger hold on 1->2 finger transition. */
            release_active_holds(ts, core, true, timestamp_sec, out, cap, count);
            start_two_finger_group(ts, timestamp_sec);
            ts->gesture = KIDOCK_TG_DIR_2F_PENDING;
        } else if (ts->active_count >= 3u) {
            /* 3-finger drag in Direct mode also provides instant MMB orbit! */
            start_three_finger_mmb(ts, core, timestamp_sec, out, cap, count);
        }
        return;
    }

    kidock_touch_slot_t *s = find_slot(ts, touch_id);
    if (!s) return;

    if (phase == KIDOCK_TOUCH_PHASE_MOVED) {
        s->prev_x = s->cur_x;
        s->prev_y = s->cur_y;
        s->cur_x = ui_x;
        s->cur_y = ui_y;
        s->last_time = timestamp_sec;
        double inc_dx = s->cur_x - s->prev_x;
        double inc_dy = s->cur_y - s->prev_y;

        switch (ts->gesture) {
            case KIDOCK_TG_DIR_1F_PENDING: {
                double travel = hypot(s->cur_x - s->start_x, s->cur_y - s->start_y);
                if (travel > kTapDeadzonePt) {
                    /* Start drag at initial touch point and emit incremental displacement (warp/lock safe). */
                    ts->gesture = KIDOCK_TG_DIR_1F_DRAG;
                    if (ts->config.button_override != KIDOCK_BTN_OVERRIDE_NONE ||
                        (!ts->began_with_hud_button && core->pointer.buttons_hud == 0u)) {
                        uint32_t btn = override_to_button_mask(ts->config.button_override);
                        set_held_button(ts, core, btn, timestamp_sec, out, cap, count);
                    }
                    kidock_input_event_t mv;
                    if (kidock_input_move_cursor_direct(core, ui_x, ui_y, inc_dx, inc_dy, timestamp_sec, &mv)) {
                        push_ev(out, cap, count, &mv);
                    }
                }
                break;
            }
            case KIDOCK_TG_DIR_1F_DRAG:
            case KIDOCK_TG_DIR_LONG_PRESS_RMB: {
                kidock_input_event_t mv;
                if (kidock_input_move_cursor_direct(core, ui_x, ui_y, inc_dx, inc_dy, timestamp_sec, &mv)) {
                    push_ev(out, cap, count, &mv);
                }
                break;
            }
            case KIDOCK_TG_DIR_2F_PENDING: {
                kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
                if (collect_active_slots(ts, act) < 2u) break;
                double mx = 0.0, my = 0.0, sp = 0.0, ang = 0.0;
                compute_pair_geometry(act[0], act[1], &mx, &my, &sp, &ang);
                double pan_dist = hypot(mx - ts->anchor_mid_x, my - ts->anchor_mid_y);
                double span_diff = fabs(sp - ts->anchor_span);
                double ratio = (ts->anchor_span > 1.0) ? fabs(sp / ts->anchor_span - 1.0) : 0.0;
                double ang_step = wrap_angle_delta(ang - ts->prev_angle);
                ts->accum_twist_rad += ang_step;
                ts->prev_angle = ang;

                if (ts->config.twist_action != KIDOCK_TWIST_OFF &&
                    fabs(ts->accum_twist_rad) >= kDirectTwistThresholdRad &&
                    span_diff <= kTwoFingerPinchSpanPt * 1.4) {
                    ts->gesture = KIDOCK_TG_DIR_2F_TWIST;
                    ts->prev_mid_x = mx;
                    ts->prev_mid_y = my;
                    if (ts->config.twist_action == KIDOCK_TWIST_KEYS_QE) {
                        uint16_t vk = (ts->accum_twist_rad > 0.0) ? KIDOCK_VK_ANSI_E : KIDOCK_VK_ANSI_Q;
                        update_direct_twist_key(ts, core, vk, timestamp_sec, out, cap, count);
                    } else if (ts->config.twist_action == KIDOCK_TWIST_RIGHT_DRAG) {
                        kidock_input_event_t mv;
                        if (kidock_input_move_cursor_direct(core, mx, my, 0.0, 0.0, timestamp_sec, &mv)) {
                            push_ev(out, cap, count, &mv);
                        }
                        set_held_button(ts, core, KIDOCK_BTN_RIGHT, timestamp_sec, out, cap, count);
                    }
                } else if (span_diff > kTwoFingerPinchSpanPt || ratio > kTwoFingerPinchRatio) {
                    ts->gesture = KIDOCK_TG_DIR_2F_PINCH;
                    ts->prev_span = sp;
                    ts->prev_mid_x = mx;
                    ts->prev_mid_y = my;
                    kidock_input_event_t mv;
                    if (kidock_input_move_cursor_direct(core, mx, my, 0.0, 0.0, timestamp_sec, &mv)) {
                        push_ev(out, cap, count, &mv);
                    }
                    if (ts->config.pinch_action == KIDOCK_PINCH_MAGNIFY) {
                        ts->magnify_gesture_open = true;
                        kidock_input_event_t ev;
                        if (kidock_input_handle_pinch(core, KIDOCK_GESTURE_BEGAN, 1.0, mx, my, timestamp_sec, &ev)) {
                            push_ev(out, cap, count, &ev);
                        }
                    } else {
                        ts->scroll_gesture_open = true;
                        kidock_input_event_t ev;
                        if (kidock_input_handle_zoom_scroll(core, 0.0, KIDOCK_GESTURE_BEGAN, timestamp_sec, &ev)) {
                            push_ev(out, cap, count, &ev);
                        }
                    }
                } else if (pan_dist > kDirectTwoFingerDragPt) {
                    ts->gesture = KIDOCK_TG_DIR_2F_DRAG;
                    kidock_input_event_t mv;
                    if (kidock_input_move_cursor_direct(core, ts->anchor_mid_x, ts->anchor_mid_y,
                                                        0.0, 0.0, timestamp_sec, &mv)) {
                        push_ev(out, cap, count, &mv);
                    }
                    uint32_t drag_btn = (ts->config.two_finger_drag_action == KIDOCK_2F_DRAG_MIDDLE)
                                            ? KIDOCK_BTN_MIDDLE
                                            : KIDOCK_BTN_RIGHT;
                    set_held_button(ts, core, drag_btn, timestamp_sec, out, cap, count);
                    double mdx = (mx - ts->anchor_mid_x) * ts->config.pointer_sensitivity;
                    double mdy = (my - ts->anchor_mid_y) * ts->config.pointer_sensitivity;
                    ts->prev_mid_x = mx;
                    ts->prev_mid_y = my;
                    if (kidock_input_move_cursor_relative(core, mdx, mdy, timestamp_sec, &mv)) {
                        push_ev(out, cap, count, &mv);
                    }
                }
                break;
            }
            case KIDOCK_TG_DIR_2F_DRAG: {
                kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
                if (collect_active_slots(ts, act) < 2u) break;
                double mx = 0.0, my = 0.0, sp = 0.0, ang = 0.0;
                compute_pair_geometry(act[0], act[1], &mx, &my, &sp, &ang);
                double mdx = (mx - ts->prev_mid_x) * ts->config.pointer_sensitivity;
                double mdy = (my - ts->prev_mid_y) * ts->config.pointer_sensitivity;
                ts->prev_mid_x = mx;
                ts->prev_mid_y = my;
                kidock_input_event_t mv;
                if (kidock_input_move_cursor_relative(core, mdx, mdy, timestamp_sec, &mv)) {
                    push_ev(out, cap, count, &mv);
                }
                break;
            }
            case KIDOCK_TG_DIR_2F_PINCH: {
                kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
                if (collect_active_slots(ts, act) < 2u) break;
                double mx = 0.0, my = 0.0, sp = 0.0, ang = 0.0;
                compute_pair_geometry(act[0], act[1], &mx, &my, &sp, &ang);
                double dspan = sp - ts->prev_span;
                ts->prev_span = sp;
                if (ts->config.pinch_action == KIDOCK_PINCH_MAGNIFY) {
                    double scale = (ts->anchor_span > 1.0) ? (sp / ts->anchor_span) : 1.0;
                    kidock_input_event_t ev;
                    if (kidock_input_handle_pinch(core, KIDOCK_GESTURE_CHANGED, scale, mx, my, timestamp_sec, &ev)) {
                        push_ev(out, cap, count, &ev);
                    }
                } else {
                    kidock_input_event_t ev;
                    if (kidock_input_handle_zoom_scroll(core, dspan * kPinchScrollGainPts,
                                                        KIDOCK_GESTURE_CHANGED, timestamp_sec, &ev)) {
                        push_ev(out, cap, count, &ev);
                    }
                }
                break;
            }
            case KIDOCK_TG_DIR_2F_TWIST: {
                kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
                if (collect_active_slots(ts, act) < 2u) break;
                double mx = 0.0, my = 0.0, sp = 0.0, ang = 0.0;
                compute_pair_geometry(act[0], act[1], &mx, &my, &sp, &ang);
                double da = wrap_angle_delta(ang - ts->prev_angle);
                ts->prev_angle = ang;
                ts->accum_twist_rad += da;
                if (ts->config.twist_action == KIDOCK_TWIST_KEYS_QE) {
                    /* Accumulate reversal angle across frames so 120Hz reversals flip cleanly past ~3 deg. */
                    bool cur_pos = (ts->held_twist_vk == KIDOCK_VK_ANSI_E);
                    bool cur_neg = (ts->held_twist_vk == KIDOCK_VK_ANSI_Q);
                    if ((cur_pos && da > 0.0) || (cur_neg && da < 0.0)) {
                        ts->twist_flip_accum_rad = 0.0;
                    } else {
                        ts->twist_flip_accum_rad += da;
                        if (ts->twist_flip_accum_rad >= kDirectTwistFlipHysteresisRad) {
                            ts->twist_flip_accum_rad = 0.0;
                            update_direct_twist_key(ts, core, KIDOCK_VK_ANSI_E, timestamp_sec, out, cap, count);
                        } else if (ts->twist_flip_accum_rad <= -kDirectTwistFlipHysteresisRad) {
                            ts->twist_flip_accum_rad = 0.0;
                            update_direct_twist_key(ts, core, KIDOCK_VK_ANSI_Q, timestamp_sec, out, cap, count);
                        }
                    }
                } else if (ts->config.twist_action == KIDOCK_TWIST_RIGHT_DRAG) {
                    double dx = da * kTwistDragPtsPerRad * ts->config.pointer_sensitivity;
                    kidock_input_event_t mv;
                    if (kidock_input_move_cursor_relative(core, dx, 0.0, timestamp_sec, &mv)) {
                        push_ev(out, cap, count, &mv);
                    }
                }
                break;
            }
            case KIDOCK_TG_TP_3F_MMB_DRAG: {
                kidock_touch_slot_t *act[3];
                if (!collect_mmb_slots(ts, act)) break;
                double mx = 0.0, my = 0.0;
                compute_centroid(act, 3u, &mx, &my);
                double cdx = (mx - ts->prev_mid_x) * ts->config.pointer_sensitivity;
                double cdy = (my - ts->prev_mid_y) * ts->config.pointer_sensitivity;
                if (fabs(cdx) <= 1e-6 && fabs(cdy) <= 1e-6) break;
                ts->prev_mid_x = mx;
                ts->prev_mid_y = my;
                kidock_input_event_t mv;
                if (kidock_input_move_cursor_relative(core, cdx, cdy, timestamp_sec, &mv)) {
                    push_ev(out, cap, count, &mv);
                }
                break;
            }
            default:
                break;
        }
        return;
    }

    /* ENDED or CANCELLED */
    bool is_cancel = (phase == KIDOCK_TOUCH_PHASE_CANCELLED);
    double start_x = s->start_x, start_y = s->start_y;
    double cur_x = s->cur_x, cur_y = s->cur_y;
    free_slot(ts, touch_id);

    if (is_cancel) {
        if (ts->gesture == KIDOCK_TG_TP_3F_MMB_DRAG && !is_mmb_participant(ts, touch_id)) {
            return;
        }
        release_active_holds(ts, core, true, timestamp_sec, out, cap, count);
        ts->gesture = (ts->active_count > 0u) ? KIDOCK_TG_COOLDOWN : KIDOCK_TG_IDLE;
        if (ts->gesture == KIDOCK_TG_IDLE) ts->began_with_hud_button = false;
        return;
    }

    switch (ts->gesture) {
        case KIDOCK_TG_DIR_1F_PENDING: {
            /* Crisp tap inside deadzone: click at tap point without micro-drag. */
            kidock_input_event_t mv;
            if (kidock_input_move_cursor_direct(core, start_x, start_y, 0.0, 0.0, timestamp_sec, &mv)) {
                push_ev(out, cap, count, &mv);
            }
            if (ts->config.button_override != KIDOCK_BTN_OVERRIDE_NONE ||
                (!ts->began_with_hud_button && core->pointer.buttons_hud == 0u)) {
                emit_click_at_cursor(core, override_to_button_mask(ts->config.button_override),
                                     timestamp_sec, out, cap, count);
            }
            ts->gesture = KIDOCK_TG_IDLE;
            ts->began_with_hud_button = false;
            break;
        }
        case KIDOCK_TG_DIR_1F_DRAG:
        case KIDOCK_TG_DIR_LONG_PRESS_RMB:
            release_active_holds(ts, core, false, timestamp_sec, out, cap, count);
            ts->gesture = KIDOCK_TG_IDLE;
            ts->began_with_hud_button = false;
            break;
        case KIDOCK_TG_DIR_2F_PENDING: {
            double dur = timestamp_sec - ts->group_start_time;
            double travel = hypot(cur_x - start_x, cur_y - start_y);
            if (dur <= kTwoFingerTapMaxDurSec && travel <= kTwoFingerTapMaxMovePt) {
                kidock_input_event_t mv;
                if (kidock_input_move_cursor_direct(core, ts->anchor_mid_x, ts->anchor_mid_y,
                                                    0.0, 0.0, timestamp_sec, &mv)) {
                    push_ev(out, cap, count, &mv);
                }
                emit_click_at_cursor(core, KIDOCK_BTN_RIGHT, timestamp_sec, out, cap, count);
            }
            ts->gesture = (ts->active_count > 0u) ? KIDOCK_TG_COOLDOWN : KIDOCK_TG_IDLE;
            break;
        }
        case KIDOCK_TG_DIR_2F_DRAG:
        case KIDOCK_TG_DIR_2F_PINCH:
        case KIDOCK_TG_DIR_2F_TWIST:
            release_active_holds(ts, core, false, timestamp_sec, out, cap, count);
            ts->gesture = (ts->active_count > 0u) ? KIDOCK_TG_COOLDOWN : KIDOCK_TG_IDLE;
            break;
        case KIDOCK_TG_TP_3F_MMB_DRAG:
            if (is_mmb_participant(ts, touch_id)) {
                release_active_holds(ts, core, false, timestamp_sec, out, cap, count);
                ts->gesture = (ts->active_count > 0u) ? KIDOCK_TG_COOLDOWN : KIDOCK_TG_IDLE;
            }
            break;
        case KIDOCK_TG_COOLDOWN:
            if (ts->active_count == 0u) ts->gesture = KIDOCK_TG_IDLE;
            break;
        default:
            if (ts->active_count == 0u) ts->gesture = KIDOCK_TG_IDLE;
            break;
    }
    if (ts->gesture == KIDOCK_TG_IDLE) ts->began_with_hud_button = false;
}

size_t kidock_touch_handle_event(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                 uint64_t touch_id, kidock_touch_phase_t phase,
                                 double ui_x, double ui_y, double timestamp_sec,
                                 kidock_input_event_t *out_events, size_t cap) {
    if (!ts || !core || !out_events || cap == 0u) return 0u;
    if (!isfinite(ui_x) || !isfinite(ui_y)) {
        if (phase != KIDOCK_TOUCH_PHASE_ENDED && phase != KIDOCK_TOUCH_PHASE_CANCELLED) return 0u;
        ui_x = 0.0;
        ui_y = 0.0;
    }
    size_t count = 0u;
    if (ts->config.mode == KIDOCK_TOUCH_MODE_TRACKPAD) {
        handle_trackpad_event(ts, core, touch_id, phase, ui_x, ui_y, timestamp_sec,
                              out_events, cap, &count);
    } else {
        handle_direct_event(ts, core, touch_id, phase, ui_x, ui_y, timestamp_sec,
                            out_events, cap, &count);
    }
    return count;
}

size_t kidock_touch_handle_batch(kidock_touch_state_t *ts, kidock_input_core_t *core,
                                 kidock_touch_phase_t phase,
                                 const kidock_touch_sample_t *samples, size_t sample_count,
                                 double timestamp_sec,
                                 kidock_input_event_t *out_events, size_t cap) {
    if (!ts || !core || !samples || sample_count == 0u || !out_events || cap == 0u) return 0u;

    /* For simultaneous multi-finger BEGAN frames, stage initial slots first to avoid spurious 1f transitions. */
    if (phase == KIDOCK_TOUCH_PHASE_BEGAN && sample_count >= 2u &&
        ts->gesture != KIDOCK_TG_COOLDOWN && ts->gesture != KIDOCK_TG_TP_3F_MMB_DRAG) {
        size_t last_valid = sample_count;
        for (size_t i = 0u; i < sample_count; i++) {
            if (isfinite(samples[i].ui_x) && isfinite(samples[i].ui_y)) last_valid = i;
        }
        if (last_valid == sample_count) return 0u;
        for (size_t i = 0u; i < sample_count; i++) {
            if (i == last_valid) continue;
            if (!isfinite(samples[i].ui_x) || !isfinite(samples[i].ui_y)) continue;
            kidock_touch_slot_t *s = alloc_slot(ts, samples[i].touch_id);
            if (!s) continue;
            s->start_x = s->cur_x = s->prev_x = samples[i].ui_x;
            s->start_y = s->cur_y = s->prev_y = samples[i].ui_y;
            s->start_time = s->last_time = timestamp_sec;
        }
        return kidock_touch_handle_event(ts, core, samples[last_valid].touch_id,
                                         KIDOCK_TOUCH_PHASE_BEGAN,
                                         samples[last_valid].ui_x, samples[last_valid].ui_y,
                                         timestamp_sec, out_events, cap);
    }

    /* For multi-finger MOVED frames, stage all positions first so midpoint/span/twist are synchronized. */
    if (phase == KIDOCK_TOUCH_PHASE_MOVED && sample_count >= 2u && ts->active_count >= 2u) {
        size_t last_valid = sample_count;
        for (size_t i = 0u; i < sample_count; i++) {
            if (!isfinite(samples[i].ui_x) || !isfinite(samples[i].ui_y)) continue;
            kidock_touch_slot_t *slot = find_slot(ts, samples[i].touch_id);
            if (slot) last_valid = i;
        }
        if (last_valid == sample_count) return 0u;
        for (size_t i = 0u; i < sample_count; i++) {
            if (i == last_valid) continue;
            if (!isfinite(samples[i].ui_x) || !isfinite(samples[i].ui_y)) continue;
            kidock_touch_slot_t *slot = find_slot(ts, samples[i].touch_id);
            if (!slot) continue;
            slot->prev_x = slot->cur_x;
            slot->prev_y = slot->cur_y;
            slot->cur_x = samples[i].ui_x;
            slot->cur_y = samples[i].ui_y;
            slot->last_time = timestamp_sec;
        }
        return kidock_touch_handle_event(ts, core, samples[last_valid].touch_id,
                                         KIDOCK_TOUCH_PHASE_MOVED,
                                         samples[last_valid].ui_x, samples[last_valid].ui_y,
                                         timestamp_sec, out_events, cap);
    }

    size_t total = 0u;
    for (size_t i = 0u; i < sample_count && total < cap; i++) {
        size_t n = kidock_touch_handle_event(ts, core, samples[i].touch_id, phase,
                                             samples[i].ui_x, samples[i].ui_y,
                                             timestamp_sec, out_events + total, cap - total);
        total += n;
    }
    return total;
}

size_t kidock_touch_tick(kidock_touch_state_t *ts, kidock_input_core_t *core,
                         double now_sec, kidock_input_event_t *out_events, size_t cap,
                         bool *out_trigger_haptic) {
    if (out_trigger_haptic) *out_trigger_haptic = false;
    if (!ts || !core || !out_events || cap == 0u || !isfinite(now_sec)) return 0u;

    size_t count = 0u;
    kidock_touch_slot_t *act[KIDOCK_TOUCH_MAX_FINGERS];
    if (collect_active_slots(ts, act) != 1u) return 0u;
    kidock_touch_slot_t *s = act[0];
    double elapsed = now_sec - s->start_time;

    if (ts->gesture == KIDOCK_TG_DIR_1F_PENDING && elapsed >= kDirectLongPressSec &&
        (ts->config.button_override != KIDOCK_BTN_OVERRIDE_NONE ||
         (!ts->began_with_hud_button && core->pointer.buttons_hud == 0u))) {
        double travel = hypot(s->cur_x - s->start_x, s->cur_y - s->start_y);
        if (travel <= kTapDeadzonePt) {
            ts->gesture = KIDOCK_TG_DIR_LONG_PRESS_RMB;
            uint32_t btn = (ts->config.button_override != KIDOCK_BTN_OVERRIDE_NONE)
                               ? override_to_button_mask(ts->config.button_override)
                               : KIDOCK_BTN_RIGHT;
            set_held_button(ts, core, btn, now_sec, out_events, cap, &count);
            if (out_trigger_haptic) *out_trigger_haptic = true;
        }
    } else if (ts->gesture == KIDOCK_TG_TP_TAP_DRAG_CANDIDATE && elapsed >= kTrackpadTapDragHoldSec) {
        ts->gesture = KIDOCK_TG_TP_TAP_DRAG_ACTIVE;
        set_held_button(ts, core, KIDOCK_BTN_LEFT, now_sec, out_events, cap, &count);
    }
    return count;
}

bool kidock_touch_needs_timer_tick(const kidock_touch_state_t *ts) {
    if (!ts) return false;
    return (ts->gesture == KIDOCK_TG_DIR_1F_PENDING ||
            ts->gesture == KIDOCK_TG_TP_TAP_DRAG_CANDIDATE);
}

bool kidock_touch_get_floating_cursor(const kidock_touch_state_t *ts,
                                      const kidock_input_core_t *core,
                                      double *out_ui_x, double *out_ui_y) {
    if (!ts || !core) return false;
    if (!ts->floating_cursor_visible || ts->config.mode != KIDOCK_TOUCH_MODE_TRACKPAD ||
        !core->pointer.mouse_associated) {
        return false;
    }
    return kidock_appkit_to_uikit_point(core->pointer.cur_x, core->pointer.cur_y,
                                        core->pointer.view_w, core->pointer.view_h,
                                        out_ui_x, out_ui_y);
}
