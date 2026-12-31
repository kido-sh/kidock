/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure C desktop input translation state machine.
 */
#include "kidock_input_core.h"

#include <math.h>
#include <string.h>

static const double kPiHalf = 1.57079632679489661923;
static const double kTwoPi = 6.28318530717958647692;
static const double kRadToDeg = 57.29577951308232087680;
static const double kDoubleClickWindowSec = 0.40;
static const double kDoubleClickMaxDistPt = 6.0;
static const double kContinuousPtsPerLine = 14.0;
static const double kDiscretePtsPerDetent = 24.0;
static const double kMaxWheelLinesF = 32.0;
static const double kMaxScrollDeltaF = 4096.0;
static const double kMaxMagnifyDeltaF = 4.0;
static const double kMinPointerSens = 0.25;
static const double kMaxPointerSens = 2.0;
static const double kMinScrollSens = 0.25;
static const double kMaxScrollSens = 2.5;
static const double kMinDisplayScale = 1.0;
static const double kMaxDisplayScale = 4.0;

double kidock_clamp_pointer_sensitivity(double sens) {
    if (!isfinite(sens)) return 1.0;
    if (sens < kMinPointerSens) return kMinPointerSens;
    if (sens > kMaxPointerSens) return kMaxPointerSens;
    return sens;
}

double kidock_clamp_scroll_sensitivity(double sens) {
    if (!isfinite(sens)) return 1.0;
    if (sens < kMinScrollSens) return kMinScrollSens;
    if (sens > kMaxScrollSens) return kMaxScrollSens;
    return sens;
}

double kidock_clamp_display_scale(double scale) {
    if (!isfinite(scale) || scale <= 0.0) return 1.0;
    if (scale < kMinDisplayScale) return kMinDisplayScale;
    if (scale > kMaxDisplayScale) return kMaxDisplayScale;
    return scale;
}

static inline double clamp_d(double v, double lo, double hi) {
    if (!isfinite(v)) return lo;
    return (v < lo) ? lo : ((v > hi) ? hi : v);
}

/* Clamp strictly inside [0, limit) so NSPointInRect never rejects right/top viewport edges. */
static inline double clamp_interior_d(double v, double limit) {
    if (!isfinite(v) || !isfinite(limit) || limit <= 0.0) return 0.0;
    double hi = nextafter(limit, 0.0);
    if (hi < 0.0) hi = 0.0;
    return (v < 0.0) ? 0.0 : ((v > hi) ? hi : v);
}

/* Clamp locked virtual cursor strictly inside [0, limit - 1e-3] so float and double hit-tests stay inside. */
static inline double clamp_locked_interior_d(double v, double limit) {
    if (!isfinite(v) || !isfinite(limit) || limit <= 0.0) return 0.0;
    double hi = fmax(0.0, limit - 1e-3);
    double na = nextafter(limit, 0.0);
    if (na < hi) hi = fmax(0.0, na);
    return (v < 0.0) ? 0.0 : ((v > hi) ? hi : v);
}

static inline double finite_or_zero(double v) {
    return isfinite(v) ? v : 0.0;
}

/* Copy UTF-8 string strictly on scalar codepoint boundaries (never emit partial UTF-8). */
static void copy_utf8_chars(char dst[KIDOCK_CHARS_CAP], const char *src) {
    dst[0] = '\0';
    if (!src || src[0] == '\0') return;
    size_t max_bytes = KIDOCK_CHARS_CAP - 1u;
    size_t len = 0u;
    while (src[len] != '\0') {
        unsigned char lead = (unsigned char)src[len];
        size_t seq = 1u;
        if ((lead & 0x80u) == 0x00u) seq = 1u;
        else if ((lead & 0xE0u) == 0xC0u) seq = 2u;
        else if ((lead & 0xF0u) == 0xE0u) seq = 3u;
        else if ((lead & 0xF8u) == 0xF0u) seq = 4u;
        else break;
        if (len + seq > max_bytes) break;
        bool valid = true;
        for (size_t j = 1u; j < seq; j++) {
            if (((unsigned char)src[len + j] & 0xC0u) != 0x80u) {
                valid = false;
                break;
            }
        }
        if (!valid) break;
        len += seq;
    }
    memcpy(dst, src, len);
    dst[len] = '\0';
}

static inline bool hid_is_pressed(const kidock_key_state_t *ks, uint32_t hid) {
    return (hid < 256u) && (((ks->pressed_hid_bits[hid >> 6] >> (hid & 63u)) & 1ull) != 0ull);
}

static inline void hid_set_pressed(kidock_key_state_t *ks, uint32_t hid, bool down) {
    if (hid >= 256u) return;
    uint64_t bit = 1ull << (hid & 63u);
    if (down) ks->pressed_hid_bits[hid >> 6] |= bit;
    else ks->pressed_hid_bits[hid >> 6] &= ~bit;
}

static inline bool vk_is_pressed(const kidock_key_state_t *ks, uint16_t vk) {
    return (vk < 128u) && (((ks->pressed_bits[vk >> 6] >> (vk & 63u)) & 1ull) != 0ull);
}

static inline void vk_set_pressed(kidock_key_state_t *ks, uint16_t vk, bool down) {
    if (vk >= 128u) return;
    uint64_t bit = 1ull << (vk & 63u);
    if (down) ks->pressed_bits[vk >> 6] |= bit;
    else ks->pressed_bits[vk >> 6] &= ~bit;
}

static inline bool vvk_is_pressed(const kidock_key_state_t *ks, uint16_t vk) {
    return (vk < 128u) && (((ks->virtual_pressed_bits[vk >> 6] >> (vk & 63u)) & 1ull) != 0ull);
}

static inline void vvk_recompute_union(kidock_key_state_t *ks) {
    uint64_t u0 = 0ull, u1 = 0ull;
    for (int s = 0; s < (int)KIDOCK_VKEY_SRC_COUNT; s++) {
        u0 |= ks->virtual_src_bits[s][0];
        u1 |= ks->virtual_src_bits[s][1];
    }
    ks->virtual_pressed_bits[0] = u0;
    ks->virtual_pressed_bits[1] = u1;
}

static inline bool vvk_src_is_pressed(const kidock_key_state_t *ks, kidock_vkey_source_t src, uint16_t vk) {
    if (vk >= 128u || src < 0 || src >= KIDOCK_VKEY_SRC_COUNT) return false;
    return (((ks->virtual_src_bits[src][vk >> 6] >> (vk & 63u)) & 1ull) != 0ull);
}

static inline void vvk_src_set_pressed(kidock_key_state_t *ks, kidock_vkey_source_t src, uint16_t vk, bool down) {
    if (vk >= 128u || src < 0 || src >= KIDOCK_VKEY_SRC_COUNT) return;
    uint64_t bit = 1ull << (vk & 63u);
    if (down) ks->virtual_src_bits[src][vk >> 6] |= bit;
    else ks->virtual_src_bits[src][vk >> 6] &= ~bit;
    vvk_recompute_union(ks);
}

static inline void vvk_clear_all_sources_for_vk(kidock_key_state_t *ks, uint16_t vk) {
    if (vk >= 128u) return;
    uint64_t bit = 1ull << (vk & 63u);
    for (int s = 0; s < (int)KIDOCK_VKEY_SRC_COUNT; s++) {
        ks->virtual_src_bits[s][vk >> 6] &= ~bit;
    }
    ks->hud_vk_refcount[vk] = 0u;
    vvk_recompute_union(ks);
}

static inline bool vk_any_source_down(const kidock_key_state_t *ks, uint16_t vk) {
    return vk_is_pressed(ks, vk) || vvk_is_pressed(ks, vk);
}

static bool any_hid_pressed_for_vk(const kidock_key_state_t *ks, uint16_t target_vk) {
    for (uint32_t w = 0u; w < 4u; w++) {
        uint64_t bits = ks->pressed_hid_bits[w];
        while (bits != 0ull) {
            unsigned b = (unsigned)__builtin_ctzll(bits);
            bits &= (bits - 1ull);
            uint16_t vk = KIDOCK_VK_INVALID;
            if (kidock_hid_usage_to_vk((w << 6) | b, &vk) && vk == target_vk) return true;
        }
    }
    return false;
}

static uint32_t physical_modifier_flags(const kidock_key_state_t *ks) {
    uint32_t phys = 0u;
    if (vk_any_source_down(ks, KIDOCK_VK_Shift) || vk_any_source_down(ks, KIDOCK_VK_RightShift)) phys |= KIDOCK_MOD_SHIFT;
    if (vk_any_source_down(ks, KIDOCK_VK_Control) || vk_any_source_down(ks, KIDOCK_VK_RightControl)) phys |= KIDOCK_MOD_CONTROL;
    if (vk_any_source_down(ks, KIDOCK_VK_Option) || vk_any_source_down(ks, KIDOCK_VK_RightOption)) phys |= KIDOCK_MOD_OPTION;
    if (vk_any_source_down(ks, KIDOCK_VK_Command) || vk_any_source_down(ks, KIDOCK_VK_RightCommand)) phys |= KIDOCK_MOD_COMMAND;
    if (vk_any_source_down(ks, KIDOCK_VK_Function)) phys |= KIDOCK_MOD_FUNCTION;
    return phys;
}

static void recompute_modifier_flags(kidock_key_state_t *ks) {
    uint32_t phys = physical_modifier_flags(ks);
    uint32_t f = phys | (ks->os_external_mods & (KIDOCK_MOD_SHIFT | KIDOCK_MOD_CONTROL |
                                                 KIDOCK_MOD_OPTION | KIDOCK_MOD_COMMAND));
    if (ks->caps_lock_latched) f |= KIDOCK_MOD_CAPS_LOCK;
    ks->modifier_flags = f;
}

static inline uint32_t union_buttons(const kidock_pointer_state_t *p) {
    return (p->buttons_indirect | p->buttons_secondary | p->buttons_direct |
            p->buttons_virtual | p->buttons_hud | p->buttons_pencil |
            p->buttons_gc | p->buttons_gc_free) &
           KIDOCK_BTN_ALL_MASK;
}

static kidock_event_type_t button_event_type(int32_t btn_num, bool down, bool dragged) {
    if (btn_num == 0) return dragged ? KIDOCK_EVT_LEFT_MOUSE_DRAGGED : (down ? KIDOCK_EVT_LEFT_MOUSE_DOWN : KIDOCK_EVT_LEFT_MOUSE_UP);
    if (btn_num == 1) return dragged ? KIDOCK_EVT_RIGHT_MOUSE_DRAGGED : (down ? KIDOCK_EVT_RIGHT_MOUSE_DOWN : KIDOCK_EVT_RIGHT_MOUSE_UP);
    return dragged ? KIDOCK_EVT_OTHER_MOUSE_DRAGGED : (down ? KIDOCK_EVT_OTHER_MOUSE_DOWN : KIDOCK_EVT_OTHER_MOUSE_UP);
}

static int32_t active_drag_button_number(uint32_t mask) {
    if (mask & KIDOCK_BTN_LEFT) return 0;
    if (mask & KIDOCK_BTN_RIGHT) return 1;
    if (mask & KIDOCK_BTN_MIDDLE) return 2;
    if (mask & KIDOCK_BTN_EXTRA1) return 3;
    if (mask & KIDOCK_BTN_EXTRA2) return 4;
    return -1;
}

static void init_event(kidock_input_event_t *ev, const kidock_input_core_t *core,
                       kidock_event_type_t type, double ts) {
    memset(ev, 0, sizeof(*ev));
    ev->type = type;
    ev->subtype = KIDOCK_SUBTYPE_MOUSE;
    ev->modifiers = core ? core->keys.modifier_flags : 0u;
    ev->timestamp_sec = finite_or_zero(ts);
    if (core) {
        ev->window_x = core->pointer.cur_x;
        ev->window_y = core->pointer.cur_y;
        ev->button_mask = core->pointer.buttons_down;
    }
}

static int32_t record_click_count(kidock_pointer_state_t *p, int32_t btn, bool is_down, double ts) {
    if (is_down) {
        double dt = ts - p->last_click_time;
        double dist = hypot(p->cur_x - p->last_click_x, p->cur_y - p->last_click_y);
        int32_t clicks = 1;
        if (p->last_click_button == btn && isfinite(dt) && dt >= 0.0 &&
            dt <= kDoubleClickWindowSec && dist <= kDoubleClickMaxDistPt) {
            clicks = p->click_count + 1;
        }
        p->last_click_button = btn;
        p->click_count = clicks;
        p->last_click_time = finite_or_zero(ts);
        p->last_click_x = p->cur_x;
        p->last_click_y = p->cur_y;
        return clicks;
    }
    return (p->last_click_button == btn && p->click_count > 0) ? p->click_count : 1;
}

void kidock_input_core_init(kidock_input_core_t *core, double view_w, double view_h) {
    if (!core) return;
    memset(core, 0, sizeof(*core));
    double w = (isfinite(view_w) && view_w >= 1.0) ? view_w : 1280.0;
    double h = (isfinite(view_h) && view_h >= 1.0) ? view_h : 800.0;
    core->pointer.view_w = w;
    core->pointer.view_h = h;
    core->pointer.cur_x = w * 0.5;
    core->pointer.cur_y = h * 0.5;
    core->pointer.mouse_associated = true;
    core->pointer.pointer_sensitivity = 1.0;
    core->pointer.scroll_sensitivity = 1.0;
    core->pointer.display_scale = 1.0;
    core->pointer.natural_scrolling = true;
    core->pointer.last_click_button = -1;
    core->pointer_lock.app_active = true;
}

void kidock_input_core_set_view_size(kidock_input_core_t *core, double view_w, double view_h) {
    if (!core || !isfinite(view_w) || !isfinite(view_h) || view_w < 1.0 || view_h < 1.0) return;
    core->pointer.view_w = view_w;
    core->pointer.view_h = view_h;
    core->pointer.cur_x = clamp_interior_d(core->pointer.cur_x, view_w);
    core->pointer.cur_y = clamp_interior_d(core->pointer.cur_y, view_h);
    if (core->pointer.has_os_cursor) {
        core->pointer.os_cur_x = clamp_interior_d(core->pointer.os_cur_x, view_w);
        core->pointer.os_cur_y = clamp_interior_d(core->pointer.os_cur_y, view_h);
    }
}

void kidock_input_core_set_sensitivity(kidock_input_core_t *core,
                                       double pointer_sensitivity,
                                       double scroll_sensitivity,
                                       bool natural_scrolling) {
    if (!core) return;
    core->pointer.pointer_sensitivity = kidock_clamp_pointer_sensitivity(pointer_sensitivity);
    core->pointer.scroll_sensitivity = kidock_clamp_scroll_sensitivity(scroll_sensitivity);
    core->pointer.natural_scrolling = natural_scrolling;
}

void kidock_input_core_set_display_scale(kidock_input_core_t *core, double display_scale) {
    if (!core) return;
    core->pointer.display_scale = kidock_clamp_display_scale(display_scale);
}

void kidock_input_core_set_mouse_associated(kidock_input_core_t *core, bool associated) {
    if (!core) return;
    core->pointer.mouse_associated = associated;
}

bool kidock_input_warp_cursor(kidock_input_core_t *core, double ui_x, double ui_y,
                              double *out_ak_x, double *out_ak_y) {
    if (!core) return false;
    double ax = 0.0, ay = 0.0;
    if (!kidock_uikit_to_appkit_point(ui_x, ui_y, core->pointer.view_w, core->pointer.view_h, &ax, &ay)) {
        return false;
    }
    /* Update logical guest cursor ONLY; keep os_cur_x/y untouched so next OS move delta stays accurate. */
    core->pointer.cur_x = ax;
    core->pointer.cur_y = ay;
    if (out_ak_x) *out_ak_x = ax;
    if (out_ak_y) *out_ak_y = ay;
    return true;
}

bool kidock_uikit_to_appkit_point(double ui_x, double ui_y, double view_w, double view_h,
                                  double *out_ak_x, double *out_ak_y) {
    if (!isfinite(ui_x) || !isfinite(ui_y) || !isfinite(view_w) || !isfinite(view_h) ||
        view_w < 1.0 || view_h < 1.0) return false;
    if (out_ak_x) *out_ak_x = clamp_interior_d(ui_x, view_w);
    if (out_ak_y) *out_ak_y = clamp_interior_d(view_h - ui_y, view_h);
    return true;
}

bool kidock_appkit_to_uikit_point(double ak_x, double ak_y, double view_w, double view_h,
                                  double *out_ui_x, double *out_ui_y) {
    if (!isfinite(ak_x) || !isfinite(ak_y) || !isfinite(view_w) || !isfinite(view_h) ||
        view_w < 1.0 || view_h < 1.0) return false;
    if (out_ui_x) *out_ui_x = clamp_d(ak_x, 0.0, view_w);
    if (out_ui_y) *out_ui_y = clamp_d(view_h - ak_y, 0.0, view_h);
    return true;
}

float kidock_pencil_compute_pressure(double force, double max_possible_force) {
    if (!isfinite(force) || force <= 0.0) return 0.0f;
    if (!isfinite(max_possible_force) || max_possible_force <= 0.0) return 1.0f;
    return (float)clamp_d(force / max_possible_force, 0.0, 1.0);
}

void kidock_pencil_compute_tilt(double altitude_rad, double azimuth_rad,
                                double *out_tilt_x, double *out_tilt_y) {
    if (out_tilt_x) *out_tilt_x = 0.0;
    if (out_tilt_y) *out_tilt_y = 0.0;
    if (!isfinite(altitude_rad) || !isfinite(azimuth_rad)) return;
    double mag = cos(clamp_d(altitude_rad, 0.0, kPiHalf));
    double tx = clamp_d(mag * cos(azimuth_rad), -1.0, 1.0);
    double ty = clamp_d(mag * sin(azimuth_rad), -1.0, 1.0);
    if (fabs(tx) < 1e-12) tx = 0.0;
    if (fabs(ty) < 1e-12) ty = 0.0;
    if (out_tilt_x) *out_tilt_x = tx;
    if (out_tilt_y) *out_tilt_y = ty;
}

float kidock_pencil_roll_to_degrees(double roll_rad) {
    if (!isfinite(roll_rad)) return 0.0f;
    double wrapped = fmod(roll_rad, kTwoPi);
    if (wrapped < 0.0) wrapped += kTwoPi;
    float deg = (float)(wrapped * kRadToDeg);
    return (deg >= 360.0f || deg < 0.0f) ? 0.0f : deg;
}

void kidock_input_sync_os_modifiers(kidock_input_core_t *core, uint32_t os_mod_flags) {
    kidock_input_sync_os_modifiers_except(core, os_mod_flags, 0u, true);
}

void kidock_input_sync_os_modifiers_except(kidock_input_core_t *core, uint32_t os_mod_flags,
                                           uint32_t exclude_mod_mask, bool sync_caps_lock) {
    if (!core) return;
    if (sync_caps_lock) {
        core->keys.caps_lock_latched = ((os_mod_flags & KIDOCK_MOD_CAPS_LOCK) != 0u);
    }
    uint32_t mask = (KIDOCK_MOD_SHIFT | KIDOCK_MOD_CONTROL | KIDOCK_MOD_OPTION | KIDOCK_MOD_COMMAND) &
                    ~exclude_mod_mask;
    core->keys.os_external_mods = (core->keys.os_external_mods & ~mask) | (os_mod_flags & mask);
    recompute_modifier_flags(&core->keys);
}

bool kidock_input_handle_os_caps_lock(kidock_input_core_t *core, uint32_t hid_usage, bool down,
                                      bool os_caps_active, double timestamp_sec,
                                      kidock_input_event_t *out_event) {
    if (!core || !out_event || hid_usage >= 256u) return false;
    uint16_t vk = KIDOCK_VK_INVALID;
    if (!kidock_hid_usage_to_vk(hid_usage, &vk) || vk != KIDOCK_VK_CapsLock) return false;
    bool hid_was_down = hid_is_pressed(&core->keys, hid_usage);
    bool prev_caps = core->keys.caps_lock_latched;

    if (down) {
        if (hid_was_down) return false;
        hid_set_pressed(&core->keys, hid_usage, true);
        vk_set_pressed(&core->keys, vk, true);
        core->keys.caps_lock_latched = os_caps_active;
        recompute_modifier_flags(&core->keys);
        init_event(out_event, core, KIDOCK_EVT_FLAGS_CHANGED, timestamp_sec);
        out_event->key_code = vk;
        return true;
    }

    if (hid_was_down) {
        hid_set_pressed(&core->keys, hid_usage, false);
        vk_set_pressed(&core->keys, vk, any_hid_pressed_for_vk(&core->keys, vk));
    }
    core->keys.caps_lock_latched = os_caps_active;
    recompute_modifier_flags(&core->keys);
    if (os_caps_active != prev_caps) {
        init_event(out_event, core, KIDOCK_EVT_FLAGS_CHANGED, timestamp_sec);
        out_event->key_code = vk;
        return true;
    }
    return false;
}

bool kidock_input_is_vk_down(const kidock_input_core_t *core, uint16_t vk) {
    return core ? vk_any_source_down(&core->keys, vk) : false;
}

static void populate_key_characters(kidock_input_event_t *ev, uint16_t vk,
                                    uint32_t mod_flags, bool caps_latched,
                                    const char *chars_utf8, const char *unmod_utf8) {
    bool shift = (mod_flags & KIDOCK_MOD_SHIFT) != 0u;
    if (vk == KIDOCK_VK_Tab && shift) {
        /* AppKit NSBackTabCharacter (0x19) for Shift+Tab. */
        copy_utf8_chars(ev->characters, "\x19");
        copy_utf8_chars(ev->characters_unmodified, "\x19");
        return;
    }

    const char *special = kidock_vk_special_utf8(vk);
    if (special) {
        copy_utf8_chars(ev->characters, special);
        copy_utf8_chars(ev->characters_unmodified, special);
        return;
    }

    bool has_non_shift_mod = (mod_flags & (KIDOCK_MOD_CONTROL | KIDOCK_MOD_OPTION | KIDOCK_MOD_COMMAND)) != 0u;

    /* NULL means caller supplied no layout text (synthesize US-ANSI); "" preserves dead keys. */
    if (chars_utf8 != NULL) {
        copy_utf8_chars(ev->characters, chars_utf8);
    } else {
        char c = kidock_vk_default_ascii(vk, shift, caps_latched);
        if (c != '\0') { ev->characters[0] = c; ev->characters[1] = '\0'; }
    }

    /*
     * AppKit NSEvent.charactersIgnoringModifiers preserves Shift ONLY, ignores
     * CapsLock, Control, Option, and Command, and respects non-US keyboard layouts.
     */
    if (unmod_utf8 != NULL) {
        if (unmod_utf8[0] == '\0') {
            ev->characters_unmodified[0] = '\0';
        } else if (unmod_utf8[1] == '\0' && unmod_utf8[0] >= 'a' && unmod_utf8[0] <= 'z') {
            /* ASCII letters: Shift uppercases; CapsLock alone keeps lowercase. */
            ev->characters_unmodified[0] = shift ? (char)(unmod_utf8[0] - 'a' + 'A') : unmod_utf8[0];
            ev->characters_unmodified[1] = '\0';
        } else if (unmod_utf8[1] == '\0' && unmod_utf8[0] >= 'A' && unmod_utf8[0] <= 'Z' &&
                   !shift && caps_latched) {
            /* Normalize uppercase unmod letter under CapsLock back to lowercase when Shift is off. */
            ev->characters_unmodified[0] = (char)(unmod_utf8[0] - 'A' + 'a');
            ev->characters_unmodified[1] = '\0';
        } else if (!shift) {
            copy_utf8_chars(ev->characters_unmodified, unmod_utf8);
        } else {
            bool option_down = (mod_flags & KIDOCK_MOD_OPTION) != 0u;
            bool chars_printable = (chars_utf8 != NULL &&
                                    (unsigned char)chars_utf8[0] >= 0x20u &&
                                    (unsigned char)chars_utf8[0] != 0x7Fu);
            if (!has_non_shift_mod && chars_printable) {
                /* Layout-shifted non-letter (including CapsLock + Shift + '1' -> '!'). */
                copy_utf8_chars(ev->characters_unmodified, chars_utf8);
            } else if (has_non_shift_mod && !option_down && chars_printable &&
                       strcmp(chars_utf8, unmod_utf8) != 0) {
                /* Layout supplied a distinct shifted printable char without Option (e.g. QWERTZ Cmd+Shift+7 -> '/'). */
                copy_utf8_chars(ev->characters_unmodified, chars_utf8);
            } else if (unmod_utf8[1] == '\0' &&
                       unmod_utf8[0] == kidock_vk_default_ascii(vk, false, false)) {
                /* Base key matches US-ANSI unshifted layout; synthesize Shift punctuation (e.g. Cmd/Opt+Shift+= -> '+'). */
                char shifted = kidock_vk_default_ascii(vk, true, false);
                if (shifted != '\0') {
                    ev->characters_unmodified[0] = shifted;
                    ev->characters_unmodified[1] = '\0';
                } else {
                    copy_utf8_chars(ev->characters_unmodified, unmod_utf8);
                }
            } else {
                copy_utf8_chars(ev->characters_unmodified, unmod_utf8);
            }
        }
    } else {
        char c = kidock_vk_default_ascii(vk, shift, false);
        if (c != '\0') { ev->characters_unmodified[0] = c; ev->characters_unmodified[1] = '\0'; }
    }
}

bool kidock_input_handle_hid_key_with_os_mods(kidock_input_core_t *core, uint32_t hid_usage, bool down,
                                              const char *chars_utf8, const char *unmod_utf8,
                                              uint32_t os_mod_flags, bool has_os_mods,
                                              double timestamp_sec, kidock_input_event_t *out_event) {
    if (!core || !out_event || hid_usage >= 256u) return false;
    uint16_t vk = KIDOCK_VK_INVALID;
    if (!kidock_hid_usage_to_vk(hid_usage, &vk) || vk >= 128u) return false;

    bool hid_was_down = hid_is_pressed(&core->keys, hid_usage);

    if (kidock_vk_is_modifier(vk)) {
        if (vk == KIDOCK_VK_CapsLock) {
            if (down && !hid_was_down) {
                hid_set_pressed(&core->keys, hid_usage, true);
                vk_set_pressed(&core->keys, vk, true);
                core->keys.caps_lock_latched = !core->keys.caps_lock_latched;
                recompute_modifier_flags(&core->keys);
                init_event(out_event, core, KIDOCK_EVT_FLAGS_CHANGED, timestamp_sec);
                out_event->key_code = vk;
                return true;
            }
            if (!down && hid_was_down) {
                hid_set_pressed(&core->keys, hid_usage, false);
                vk_set_pressed(&core->keys, vk, any_hid_pressed_for_vk(&core->keys, vk));
                recompute_modifier_flags(&core->keys);
            }
            return false;
        }
        uint32_t mod_bit = kidock_vk_modifier_flag(vk);
        bool os_still_holds = has_os_mods && ((os_mod_flags & mod_bit) != 0u);
        if (!down && !hid_was_down) {
            /* Pre-held OS modifier released before a down event was seen by this bridge. */
            if ((core->keys.os_external_mods & mod_bit) == 0u || os_still_holds) return false;
            core->keys.os_external_mods &= ~mod_bit;
            recompute_modifier_flags(&core->keys);
            init_event(out_event, core, KIDOCK_EVT_FLAGS_CHANGED, timestamp_sec);
            out_event->key_code = vk;
            return true;
        }
        if (down == hid_was_down) return false;
        bool was_any_down = vk_any_source_down(&core->keys, vk);
        hid_set_pressed(&core->keys, hid_usage, down);
        bool vk_now_down = any_hid_pressed_for_vk(&core->keys, vk);
        vk_set_pressed(&core->keys, vk, vk_now_down);
        if (!down) {
            bool phys_still_holds = (physical_modifier_flags(&core->keys) & mod_bit) != 0u;
            if (os_still_holds && !phys_still_holds) {
                core->keys.os_external_mods |= mod_bit;
            } else {
                core->keys.os_external_mods &= ~mod_bit;
            }
        }
        recompute_modifier_flags(&core->keys);
        bool now_any_down = vk_any_source_down(&core->keys, vk);
        if (now_any_down == was_any_down) return false;
        init_event(out_event, core, KIDOCK_EVT_FLAGS_CHANGED, timestamp_sec);
        out_event->key_code = vk;
        return true;
    }

    bool repeat = false;
    bool virt_held = vvk_is_pressed(&core->keys, vk);
    if (down) {
        if (hid_was_down) repeat = true;
        else {
            hid_set_pressed(&core->keys, hid_usage, true);
            vk_set_pressed(&core->keys, vk, true);
            if (virt_held) return false; /* Already held down by a virtual overlay control. */
        }
    } else {
        if (!hid_was_down) return false;
        hid_set_pressed(&core->keys, hid_usage, false);
        bool still_phys = any_hid_pressed_for_vk(&core->keys, vk);
        vk_set_pressed(&core->keys, vk, still_phys);
        if (still_phys || virt_held) return false;
    }

    init_event(out_event, core, down ? KIDOCK_EVT_KEY_DOWN : KIDOCK_EVT_KEY_UP, timestamp_sec);
    out_event->modifiers |= kidock_vk_implicit_flags(vk);
    out_event->key_code = vk;
    out_event->is_repeat = repeat;
    populate_key_characters(out_event, vk, core->keys.modifier_flags, core->keys.caps_lock_latched,
                            chars_utf8, unmod_utf8);
    return true;
}

bool kidock_input_handle_hid_key(kidock_input_core_t *core, uint32_t hid_usage, bool down,
                                 const char *chars_utf8, const char *unmod_utf8,
                                 double timestamp_sec, kidock_input_event_t *out_event) {
    return kidock_input_handle_hid_key_with_os_mods(core, hid_usage, down, chars_utf8, unmod_utf8,
                                                    0u, false, timestamp_sec, out_event);
}

size_t kidock_input_release_all_keys(kidock_input_core_t *core, double timestamp_sec,
                                     kidock_input_event_t *out_events, size_t cap) {
    if (!core || !out_events || cap == 0u) return 0u;
    size_t written = 0u;
    for (uint32_t w = 0u; w < 2u && written < cap; w++) {
        uint64_t scan = core->keys.pressed_bits[w] | core->keys.virtual_pressed_bits[w];
        while (scan != 0ull && written < cap) {
            unsigned bit_idx = (unsigned)__builtin_ctzll(scan);
            scan &= (scan - 1ull);
            uint16_t vk = (uint16_t)((w << 6) | bit_idx);
            /* Clear matching HID, physical VK, and all per-producer virtual VK bits before recomputing modifiers. */
            vk_set_pressed(&core->keys, vk, false);
            vvk_clear_all_sources_for_vk(&core->keys, vk);
            for (uint32_t hw = 0u; hw < 4u; hw++) {
                uint64_t hb = core->keys.pressed_hid_bits[hw];
                while (hb != 0ull) {
                    unsigned hbi = (unsigned)__builtin_ctzll(hb);
                    hb &= (hb - 1ull);
                    uint32_t hid = (hw << 6) | hbi;
                    uint16_t mapped = KIDOCK_VK_INVALID;
                    if (kidock_hid_usage_to_vk(hid, &mapped) && mapped == vk) {
                        hid_set_pressed(&core->keys, hid, false);
                    }
                }
            }
            if (vk == KIDOCK_VK_CapsLock) continue;
            bool is_mod = kidock_vk_is_modifier(vk);
            if (is_mod) {
                core->keys.os_external_mods &= ~kidock_vk_modifier_flag(vk);
                recompute_modifier_flags(&core->keys);
            }
            init_event(&out_events[written], core,
                       is_mod ? KIDOCK_EVT_FLAGS_CHANGED : KIDOCK_EVT_KEY_UP,
                       timestamp_sec);
            if (!is_mod) {
                out_events[written].modifiers |= kidock_vk_implicit_flags(vk);
                populate_key_characters(&out_events[written], vk, core->keys.modifier_flags,
                                        core->keys.caps_lock_latched, NULL, NULL);
            }
            out_events[written].key_code = vk;
            written++;
        }
    }
    if (core->keys.pressed_bits[0] == 0ull && core->keys.pressed_bits[1] == 0ull &&
        core->keys.virtual_pressed_bits[0] == 0ull && core->keys.virtual_pressed_bits[1] == 0ull) {
        core->keys.os_external_mods = 0u;
        recompute_modifier_flags(&core->keys);
    }
    return written;
}

size_t kidock_input_release_physical_keys(kidock_input_core_t *core, double timestamp_sec,
                                          kidock_input_event_t *out_events, size_t cap) {
    if (!core || !out_events || cap == 0u) return 0u;
    size_t written = 0u;
    for (uint32_t w = 0u; w < 2u && written < cap; w++) {
        uint64_t scan = core->keys.pressed_bits[w];
        while (scan != 0ull && written < cap) {
            unsigned bit_idx = (unsigned)__builtin_ctzll(scan);
            scan &= (scan - 1ull);
            uint16_t vk = (uint16_t)((w << 6) | bit_idx);
            vk_set_pressed(&core->keys, vk, false);
            for (uint32_t hw = 0u; hw < 4u; hw++) {
                uint64_t hb = core->keys.pressed_hid_bits[hw];
                while (hb != 0ull) {
                    unsigned hbi = (unsigned)__builtin_ctzll(hb);
                    hb &= (hb - 1ull);
                    uint32_t hid = (hw << 6) | hbi;
                    uint16_t mapped = KIDOCK_VK_INVALID;
                    if (kidock_hid_usage_to_vk(hid, &mapped) && mapped == vk) {
                        hid_set_pressed(&core->keys, hid, false);
                    }
                }
            }
            if (vk == KIDOCK_VK_CapsLock) continue;
            bool is_mod = kidock_vk_is_modifier(vk);
            if (is_mod) {
                core->keys.os_external_mods &= ~kidock_vk_modifier_flag(vk);
                uint32_t prev_mods = core->keys.modifier_flags;
                recompute_modifier_flags(&core->keys);
                if (vvk_is_pressed(&core->keys, vk) || core->keys.modifier_flags == prev_mods) continue;
            } else if (vvk_is_pressed(&core->keys, vk)) {
                continue;
            }
            init_event(&out_events[written], core,
                       is_mod ? KIDOCK_EVT_FLAGS_CHANGED : KIDOCK_EVT_KEY_UP,
                       timestamp_sec);
            if (!is_mod) {
                out_events[written].modifiers |= kidock_vk_implicit_flags(vk);
                populate_key_characters(&out_events[written], vk, core->keys.modifier_flags,
                                        core->keys.caps_lock_latched, NULL, NULL);
            }
            out_events[written].key_code = vk;
            written++;
        }
    }
    if (core->keys.pressed_bits[0] == 0ull && core->keys.pressed_bits[1] == 0ull) {
        core->keys.os_external_mods = 0u;
        recompute_modifier_flags(&core->keys);
    }
    return written;
}

bool kidock_input_handle_virtual_vk_from(kidock_input_core_t *core, kidock_vkey_source_t source,
                                         uint16_t vk, bool down, double timestamp_sec,
                                         kidock_input_event_t *out_event) {
    if (!core || !out_event || vk >= 128u || source < 0 || source >= KIDOCK_VKEY_SRC_COUNT) return false;
    bool src_was_down = vvk_src_is_pressed(&core->keys, source, vk);
    if (down == src_was_down) return false;

    bool any_was_down = vk_any_source_down(&core->keys, vk);
    vvk_src_set_pressed(&core->keys, source, vk, down);
    bool any_now_down = vk_any_source_down(&core->keys, vk);

    if (kidock_vk_is_modifier(vk)) {
        if (vk == KIDOCK_VK_CapsLock) {
            if (down) {
                core->keys.caps_lock_latched = !core->keys.caps_lock_latched;
                recompute_modifier_flags(&core->keys);
                init_event(out_event, core, KIDOCK_EVT_FLAGS_CHANGED, timestamp_sec);
                out_event->key_code = vk;
                return true;
            }
            return false;
        }
        recompute_modifier_flags(&core->keys);
        if (any_now_down == any_was_down) return false;
        init_event(out_event, core, KIDOCK_EVT_FLAGS_CHANGED, timestamp_sec);
        out_event->key_code = vk;
        return true;
    }

    if (any_now_down == any_was_down) return false;
    init_event(out_event, core, down ? KIDOCK_EVT_KEY_DOWN : KIDOCK_EVT_KEY_UP, timestamp_sec);
    out_event->modifiers |= kidock_vk_implicit_flags(vk);
    out_event->key_code = vk;
    out_event->is_repeat = false;
    populate_key_characters(out_event, vk, core->keys.modifier_flags, core->keys.caps_lock_latched,
                            NULL, NULL);
    return true;
}

bool kidock_input_handle_virtual_vk(kidock_input_core_t *core, uint16_t vk, bool down,
                                    double timestamp_sec, kidock_input_event_t *out_event) {
    return kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_GENERAL, vk, down, timestamp_sec, out_event);
}

bool kidock_input_handle_hud_vk(kidock_input_core_t *core, uint16_t vk, bool down,
                                double timestamp_sec, kidock_input_event_t *out_event) {
    if (!core || !out_event || vk >= 128u) return false;
    if (down) {
        if (core->keys.hud_vk_refcount[vk] < UINT8_MAX) {
            core->keys.hud_vk_refcount[vk]++;
        }
        if (core->keys.hud_vk_refcount[vk] == 1u) {
            return kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_HUD, vk, true,
                                                       timestamp_sec, out_event);
        }
        return false;
    }
    if (core->keys.hud_vk_refcount[vk] == 0u) return false;
    core->keys.hud_vk_refcount[vk]--;
    if (core->keys.hud_vk_refcount[vk] == 0u) {
        return kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_HUD, vk, false,
                                                   timestamp_sec, out_event);
    }
    return false;
}

size_t kidock_input_release_hud_keys(kidock_input_core_t *core, double timestamp_sec,
                                     kidock_input_event_t *out_events, size_t cap) {
    if (!core || !out_events || cap == 0u) return 0u;
    size_t written = 0u;
    for (uint16_t vk = 0u; vk < 128u && written < cap; vk++) {
        if (core->keys.hud_vk_refcount[vk] == 0u &&
            !vvk_src_is_pressed(&core->keys, KIDOCK_VKEY_SRC_HUD, vk)) {
            continue;
        }
        core->keys.hud_vk_refcount[vk] = 0u;
        kidock_input_event_t ev;
        if (kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_HUD, vk, false,
                                                timestamp_sec, &ev)) {
            out_events[written++] = ev;
        }
    }
    return written;
}

bool kidock_input_handle_soft_key(kidock_input_core_t *core, uint16_t vk, uint32_t extra_modifiers,
                                  const char *chars_utf8, const char *unmod_utf8, bool down,
                                  double timestamp_sec, kidock_input_event_t *out_event) {
    if (!core || !out_event) return false;
    if (vk == KIDOCK_VK_INVALID) {
        /* Text-only non-ASCII Unicode injection without touching physical key ownership. */
        if (!chars_utf8 || chars_utf8[0] == '\0') return false;
        uint32_t eff_mods = core->keys.modifier_flags | extra_modifiers;
        init_event(out_event, core, down ? KIDOCK_EVT_KEY_DOWN : KIDOCK_EVT_KEY_UP, timestamp_sec);
        out_event->modifiers = eff_mods;
        out_event->key_code = KIDOCK_VK_INVALID;
        out_event->is_repeat = false;
        copy_utf8_chars(out_event->characters, chars_utf8);
        copy_utf8_chars(out_event->characters_unmodified,
                        (unmod_utf8 && unmod_utf8[0] != '\0') ? unmod_utf8 : chars_utf8);
        return true;
    }
    if (vk >= 128u) return false;
    if (kidock_vk_is_modifier(vk)) {
        return kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_SOFT_KB, vk, down,
                                                   timestamp_sec, out_event);
    }

    /* Route non-modifier soft keystrokes through the shared key ownership union. */
    bool any_was_down = vk_any_source_down(&core->keys, vk);
    vvk_src_set_pressed(&core->keys, KIDOCK_VKEY_SRC_SOFT_KB, vk, down);
    bool any_now_down = vk_any_source_down(&core->keys, vk);
    if (any_now_down == any_was_down) return false;

    uint32_t eff_mods = core->keys.modifier_flags | extra_modifiers | kidock_vk_implicit_flags(vk);
    init_event(out_event, core, down ? KIDOCK_EVT_KEY_DOWN : KIDOCK_EVT_KEY_UP, timestamp_sec);
    out_event->modifiers = eff_mods;
    out_event->key_code = vk;
    out_event->is_repeat = false;
    populate_key_characters(out_event, vk, eff_mods, core->keys.caps_lock_latched,
                            chars_utf8, unmod_utf8);
    return true;
}

size_t kidock_input_release_all_virtual_keys(kidock_input_core_t *core, double timestamp_sec,
                                             kidock_input_event_t *out_events, size_t cap) {
    if (!core || !out_events || cap == 0u) return 0u;
    size_t written = 0u;
    for (uint32_t w = 0u; w < 2u && written < cap; w++) {
        uint64_t scan = core->keys.virtual_pressed_bits[w];
        while (scan != 0ull && written < cap) {
            unsigned bit_idx = (unsigned)__builtin_ctzll(scan);
            scan &= (scan - 1ull);
            uint16_t vk = (uint16_t)((w << 6) | bit_idx);
            bool phys_down = vk_is_pressed(&core->keys, vk);
            vvk_clear_all_sources_for_vk(&core->keys, vk);
            if (vk == KIDOCK_VK_CapsLock || phys_down) continue;
            bool is_mod = kidock_vk_is_modifier(vk);
            if (is_mod) recompute_modifier_flags(&core->keys);
            init_event(&out_events[written], core,
                       is_mod ? KIDOCK_EVT_FLAGS_CHANGED : KIDOCK_EVT_KEY_UP,
                       timestamp_sec);
            if (!is_mod) {
                out_events[written].modifiers |= kidock_vk_implicit_flags(vk);
                populate_key_characters(&out_events[written], vk, core->keys.modifier_flags,
                                        core->keys.caps_lock_latched, NULL, NULL);
            }
            out_events[written].key_code = vk;
            written++;
        }
    }
    return written;
}

size_t kidock_input_handle_hover(kidock_input_core_t *core, kidock_gesture_phase_t state,
                                 double ui_x, double ui_y, bool is_pencil,
                                 double altitude_rad, double azimuth_rad,
                                 double timestamp_sec, kidock_input_event_t out_events[3]) {
    if (!core || !out_events) return 0u;
    size_t n = 0u;
    double ax = core->pointer.cur_x, ay = core->pointer.cur_y;
    bool valid_pt = kidock_uikit_to_appkit_point(ui_x, ui_y, core->pointer.view_w, core->pointer.view_h, &ax, &ay);

    if (state == KIDOCK_GESTURE_ENDED || state == KIDOCK_GESTURE_CANCELLED) {
        if (!is_pencil) {
            core->pointer.has_os_cursor = false;
        }
        if (is_pencil) {
            core->pointer.pencil_hover_active = false;
            if (!core->pointer.pencil_down && core->pointer.pencil_in_proximity) {
                core->pointer.pencil_in_proximity = false;
                init_event(&out_events[n], core, KIDOCK_EVT_TABLET_PROXIMITY, timestamp_sec);
                out_events[n].subtype = KIDOCK_SUBTYPE_TABLET_PROXIMITY;
                out_events[n].entering_proximity = false;
                n++;
            }
        }
        if (core->pointer.inside_view && n < 3u) {
            core->pointer.inside_view = false;
            init_event(&out_events[n++], core, KIDOCK_EVT_MOUSE_EXITED, timestamp_sec);
        }
        return n;
    }

    if (!valid_pt) return 0u;
    double raw_dx = core->pointer.has_os_cursor ? (ax - core->pointer.os_cur_x) : 0.0;
    double raw_dy = core->pointer.has_os_cursor ? -(ay - core->pointer.os_cur_y) : 0.0;
    core->pointer.os_cur_x = ax;
    core->pointer.os_cur_y = ay;
    core->pointer.has_os_cursor = true;
    double sens = is_pencil ? 1.0 : core->pointer.pointer_sensitivity;
    double dx = raw_dx * sens;
    double dy = raw_dy * sens;
    if (core->pointer.mouse_associated || is_pencil) {
        core->pointer.cur_x = ax;
        core->pointer.cur_y = ay;
    }

    if (is_pencil) {
        core->pointer.pencil_hover_active = true;
        if (!core->pointer.pencil_in_proximity && n < 3u) {
            core->pointer.pencil_in_proximity = true;
            init_event(&out_events[n], core, KIDOCK_EVT_TABLET_PROXIMITY, timestamp_sec);
            out_events[n].subtype = KIDOCK_SUBTYPE_TABLET_PROXIMITY;
            out_events[n].entering_proximity = true;
            n++;
        }
    }
    if (!core->pointer.inside_view && n < 3u) {
        core->pointer.inside_view = true;
        init_event(&out_events[n++], core, KIDOCK_EVT_MOUSE_ENTERED, timestamp_sec);
    }

    if (n < 3u) {
        int32_t drag_btn = active_drag_button_number(core->pointer.buttons_down);
        kidock_event_type_t et = (drag_btn >= 0) ? button_event_type(drag_btn, true, true) : KIDOCK_EVT_MOUSE_MOVED;
        init_event(&out_events[n], core, et, timestamp_sec);
        out_events[n].delta_x = dx;
        out_events[n].delta_y = dy;
        out_events[n].button_number = (drag_btn >= 0) ? drag_btn : 0;
        if (is_pencil) {
            out_events[n].subtype = KIDOCK_SUBTYPE_TABLET_POINT;
            out_events[n].pressure = 0.0f;
            kidock_pencil_compute_tilt(altitude_rad, azimuth_rad, &out_events[n].tilt_x, &out_events[n].tilt_y);
        }
        n++;
    }
    return n;
}

static size_t emit_union_button_diff(kidock_input_core_t *core, uint32_t prev_union,
                                     double dx, double dy, bool emit_move_if_same,
                                     double timestamp_sec,
                                     kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    uint32_t clean = union_buttons(&core->pointer);
    core->pointer.buttons_down = clean;
    uint32_t diff = prev_union ^ clean;

    if (diff == 0u) {
        if (!emit_move_if_same) return 0u;
        int32_t drag_btn = active_drag_button_number(clean);
        kidock_event_type_t et = (drag_btn >= 0) ? button_event_type(drag_btn, true, true) : KIDOCK_EVT_MOUSE_MOVED;
        init_event(&out_events[0], core, et, timestamp_sec);
        out_events[0].delta_x = dx;
        out_events[0].delta_y = dy;
        out_events[0].button_number = (drag_btn >= 0) ? drag_btn : 0;
        out_events[0].pressure = (drag_btn >= 0) ? 1.0f : 0.0f;
        return 1u;
    }

    size_t n = 0u;
    for (int32_t b = 0; b < (int32_t)KIDOCK_MAX_BUTTONS && n < KIDOCK_MAX_BATCH; b++) {
        uint32_t bit = 1u << (uint32_t)b;
        if ((diff & bit) == 0u) continue;
        bool is_down = (clean & bit) != 0u;
        int32_t clicks = record_click_count(&core->pointer, b, is_down, timestamp_sec);
        init_event(&out_events[n], core, button_event_type(b, is_down, false), timestamp_sec);
        out_events[n].button_number = b;
        out_events[n].click_count = clicks;
        out_events[n].pressure = is_down ? 1.0f : 0.0f;
        n++;
    }
    return n;
}

size_t kidock_input_handle_indirect_pointer(kidock_input_core_t *core, kidock_indirect_state_t state,
                                            double ui_x, double ui_y, bool raw_mask_nonzero,
                                            uint32_t mapped_button_mask, double timestamp_sec,
                                            kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events) return 0u;
    double ax = core->pointer.cur_x, ay = core->pointer.cur_y;
    bool mapped = kidock_uikit_to_appkit_point(ui_x, ui_y, core->pointer.view_w, core->pointer.view_h, &ax, &ay);
    bool end_or_cancel = (state == KIDOCK_INDIRECT_ENDED || state == KIDOCK_INDIRECT_CANCELLED);
    if (!mapped && !end_or_cancel) return 0u;

    double dx = 0.0, dy = 0.0;
    if (mapped) {
        double raw_dx = core->pointer.has_os_cursor ? (ax - core->pointer.os_cur_x) : 0.0;
        double raw_dy = core->pointer.has_os_cursor ? -(ay - core->pointer.os_cur_y) : 0.0;
        core->pointer.os_cur_x = ax;
        core->pointer.os_cur_y = ay;
        core->pointer.has_os_cursor = true;
        dx = raw_dx * core->pointer.pointer_sensitivity;
        dy = raw_dy * core->pointer.pointer_sensitivity;
        if (core->pointer.mouse_associated) {
            core->pointer.cur_x = ax;
            core->pointer.cur_y = ay;
        }
    }

    uint32_t prev_union = core->pointer.buttons_down;
    uint32_t clean = mapped_button_mask & KIDOCK_BTN_ALL_MASK;
    if (end_or_cancel) {
        core->pointer.indirect_primary_fallback = false;
        core->pointer.buttons_indirect = 0u;
    } else if (state == KIDOCK_INDIRECT_BEGAN) {
        core->pointer.indirect_primary_fallback = !raw_mask_nonzero;
        core->pointer.buttons_indirect = raw_mask_nonzero ? clean : KIDOCK_BTN_LEFT;
    } else if (!raw_mask_nonzero) {
        /* Preserve held indirect buttons across MOVED/STATIONARY frames that report mask 0 on iPadOS. */
        if (core->pointer.buttons_indirect == 0u && core->pointer.indirect_primary_fallback) {
            core->pointer.buttons_indirect = KIDOCK_BTN_LEFT;
        }
    } else {
        core->pointer.indirect_primary_fallback = false;
        core->pointer.buttons_indirect = clean;
    }
    return emit_union_button_diff(core, prev_union, dx, dy, true, timestamp_sec, out_events);
}

size_t kidock_input_handle_secondary_button(kidock_input_core_t *core, kidock_gesture_phase_t state,
                                            double ui_x, double ui_y, double timestamp_sec,
                                            kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events) return 0u;
    bool end_or_cancel = (state == KIDOCK_GESTURE_ENDED || state == KIDOCK_GESTURE_CANCELLED);
    if (!end_or_cancel && state != KIDOCK_GESTURE_BEGAN && state != KIDOCK_GESTURE_CHANGED) {
        return 0u;
    }
    double ax = core->pointer.cur_x, ay = core->pointer.cur_y;
    bool mapped = kidock_uikit_to_appkit_point(ui_x, ui_y, core->pointer.view_w, core->pointer.view_h, &ax, &ay);
    if (!mapped && !end_or_cancel) return 0u;

    double dx = 0.0, dy = 0.0;
    if (mapped) {
        double raw_dx = core->pointer.has_os_cursor ? (ax - core->pointer.os_cur_x) : 0.0;
        double raw_dy = core->pointer.has_os_cursor ? -(ay - core->pointer.os_cur_y) : 0.0;
        core->pointer.os_cur_x = ax;
        core->pointer.os_cur_y = ay;
        core->pointer.has_os_cursor = true;
        dx = raw_dx * core->pointer.pointer_sensitivity;
        dy = raw_dy * core->pointer.pointer_sensitivity;
        if (core->pointer.mouse_associated) {
            core->pointer.cur_x = ax;
            core->pointer.cur_y = ay;
        }
    }

    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.buttons_secondary = end_or_cancel ? 0u : KIDOCK_BTN_RIGHT;
    return emit_union_button_diff(core, prev_union, dx, dy, !end_or_cancel, timestamp_sec, out_events);
}

size_t kidock_input_handle_direct_touch(kidock_input_core_t *core, kidock_indirect_state_t state,
                                        double ui_x, double ui_y, double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events) return 0u;
    /* Ignore direct touches while Apple Pencil, pinch, or indirect pointer owns interaction. */
    if (core->pointer.pencil_down || core->pointer.pinch_active || core->pointer.buttons_indirect != 0u) {
        return kidock_input_cancel_direct_touch(core, timestamp_sec, out_events);
    }
    if (state == KIDOCK_INDIRECT_CANCELLED) {
        return kidock_input_cancel_direct_touch(core, timestamp_sec, out_events);
    }
    double ax = core->pointer.cur_x, ay = core->pointer.cur_y;
    bool mapped = kidock_uikit_to_appkit_point(ui_x, ui_y, core->pointer.view_w, core->pointer.view_h, &ax, &ay);
    bool ended = (state == KIDOCK_INDIRECT_ENDED);
    if (!mapped && !ended) return 0u;

    double dx = 0.0, dy = 0.0;
    if (mapped) {
        dx = ax - core->pointer.cur_x;
        dy = -(ay - core->pointer.cur_y);
        core->pointer.cur_x = ax;
        core->pointer.cur_y = ay;
    }
    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.buttons_direct = ended ? 0u : KIDOCK_BTN_LEFT;
    return emit_union_button_diff(core, prev_union, dx, dy, !ended, timestamp_sec, out_events);
}

size_t kidock_input_cancel_direct_touch(kidock_input_core_t *core, double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events || core->pointer.buttons_direct == 0u) return 0u;
    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.buttons_direct = 0u;
    uint32_t clean = union_buttons(&core->pointer);
    core->pointer.buttons_down = clean;
    if ((prev_union & KIDOCK_BTN_LEFT) != 0u && (clean & KIDOCK_BTN_LEFT) == 0u) {
        init_event(&out_events[0], core, KIDOCK_EVT_MOUSE_CANCELLED, timestamp_sec);
        out_events[0].button_number = 0;
        out_events[0].button_mask = clean;
        return 1u;
    }
    return 0u;
}

void kidock_input_scroll_reset(kidock_input_core_t *core) {
    if (!core) return;
    core->scroll.accum_x = 0.0;
    core->scroll.accum_y = 0.0;
}

bool kidock_input_move_cursor_relative(kidock_input_core_t *core, double dx_pts, double dy_down_pts,
                                       double timestamp_sec, kidock_input_event_t *out_event) {
    if (!core || !out_event) return false;
    double ndx = clamp_d(finite_or_zero(dx_pts), -kMaxScrollDeltaF, kMaxScrollDeltaF);
    double ndy = clamp_d(finite_or_zero(dy_down_pts), -kMaxScrollDeltaF, kMaxScrollDeltaF);
    if (core->pointer.mouse_associated) {
        core->pointer.cur_x = clamp_interior_d(core->pointer.cur_x + ndx, core->pointer.view_w);
        core->pointer.cur_y = clamp_interior_d(core->pointer.cur_y - ndy, core->pointer.view_h);
    }
    int32_t drag_btn = active_drag_button_number(core->pointer.buttons_down);
    kidock_event_type_t et = (drag_btn >= 0) ? button_event_type(drag_btn, true, true) : KIDOCK_EVT_MOUSE_MOVED;
    init_event(out_event, core, et, timestamp_sec);
    out_event->delta_x = ndx;
    out_event->delta_y = ndy;
    out_event->button_number = (drag_btn >= 0) ? drag_btn : 0;
    out_event->pressure = (drag_btn >= 0) ? 1.0f : 0.0f;
    return true;
}

bool kidock_input_move_cursor_absolute(kidock_input_core_t *core, double ui_x, double ui_y,
                                       bool scale_delta, double timestamp_sec,
                                       kidock_input_event_t *out_event) {
    if (!core || !out_event) return false;
    double ax = core->pointer.cur_x, ay = core->pointer.cur_y;
    if (!kidock_uikit_to_appkit_point(ui_x, ui_y, core->pointer.view_w, core->pointer.view_h, &ax, &ay)) {
        return false;
    }
    double sens = scale_delta ? core->pointer.pointer_sensitivity : 1.0;
    double dx = (ax - core->pointer.cur_x) * sens;
    double dy = -(ay - core->pointer.cur_y) * sens;
    if (core->pointer.mouse_associated) {
        core->pointer.cur_x = ax;
        core->pointer.cur_y = ay;
    }
    int32_t drag_btn = active_drag_button_number(core->pointer.buttons_down);
    kidock_event_type_t et = (drag_btn >= 0) ? button_event_type(drag_btn, true, true) : KIDOCK_EVT_MOUSE_MOVED;
    init_event(out_event, core, et, timestamp_sec);
    out_event->delta_x = dx;
    out_event->delta_y = dy;
    out_event->button_number = (drag_btn >= 0) ? drag_btn : 0;
    out_event->pressure = (drag_btn >= 0) ? 1.0f : 0.0f;
    return true;
}

bool kidock_input_move_cursor_direct(kidock_input_core_t *core, double ui_x, double ui_y,
                                     double raw_dx_pts, double raw_dy_down_pts,
                                     double timestamp_sec, kidock_input_event_t *out_event) {
    if (!core || !out_event) return false;
    double ax = core->pointer.cur_x, ay = core->pointer.cur_y;
    bool mapped = kidock_uikit_to_appkit_point(ui_x, ui_y, core->pointer.view_w, core->pointer.view_h, &ax, &ay);
    if (!mapped && core->pointer.mouse_associated) return false;
    if (mapped && core->pointer.mouse_associated) {
        core->pointer.cur_x = ax;
        core->pointer.cur_y = ay;
    }
    double sens = core->pointer.pointer_sensitivity;
    double ndx = clamp_d(finite_or_zero(raw_dx_pts) * sens, -kMaxScrollDeltaF, kMaxScrollDeltaF);
    double ndy = clamp_d(finite_or_zero(raw_dy_down_pts) * sens, -kMaxScrollDeltaF, kMaxScrollDeltaF);
    int32_t drag_btn = active_drag_button_number(core->pointer.buttons_down);
    kidock_event_type_t et = (drag_btn >= 0) ? button_event_type(drag_btn, true, true) : KIDOCK_EVT_MOUSE_MOVED;
    init_event(out_event, core, et, timestamp_sec);
    out_event->delta_x = ndx;
    out_event->delta_y = ndy;
    out_event->button_number = (drag_btn >= 0) ? drag_btn : 0;
    out_event->pressure = (drag_btn >= 0) ? 1.0f : 0.0f;
    return true;
}

size_t kidock_input_set_virtual_buttons(kidock_input_core_t *core, uint32_t new_virtual_mask,
                                        double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events) return 0u;
    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.buttons_virtual = new_virtual_mask & KIDOCK_BTN_ALL_MASK;
    return emit_union_button_diff(core, prev_union, 0.0, 0.0, false, timestamp_sec, out_events);
}

size_t kidock_input_cancel_virtual_buttons(kidock_input_core_t *core, double timestamp_sec,
                                           kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events || core->pointer.buttons_virtual == 0u) return 0u;
    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.buttons_virtual = 0u;
    uint32_t clean = union_buttons(&core->pointer);
    core->pointer.buttons_down = clean;
    uint32_t dropped = prev_union & ~clean;
    size_t n = 0u;
    for (int32_t b = 0; b < (int32_t)KIDOCK_MAX_BUTTONS && n < KIDOCK_MAX_BATCH; b++) {
        uint32_t bit = 1u << (uint32_t)b;
        if ((dropped & bit) == 0u) continue;
        init_event(&out_events[n], core, KIDOCK_EVT_MOUSE_CANCELLED, timestamp_sec);
        out_events[n].button_number = b;
        out_events[n].button_mask = clean;
        n++;
    }
    return n;
}

size_t kidock_input_handle_hud_mouse_button(kidock_input_core_t *core, int32_t button_number,
                                            bool down, double timestamp_sec,
                                            kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events || button_number < 0 || button_number >= (int32_t)KIDOCK_MAX_BUTTONS) {
        return 0u;
    }
    uint32_t bit = 1u << (uint32_t)button_number;
    uint32_t prev_union = core->pointer.buttons_down;
    if (down) {
        if (core->pointer.hud_btn_refcount[button_number] < UINT8_MAX) {
            core->pointer.hud_btn_refcount[button_number]++;
        }
        core->pointer.buttons_hud |= bit;
    } else {
        if (core->pointer.hud_btn_refcount[button_number] == 0u) return 0u;
        core->pointer.hud_btn_refcount[button_number]--;
        if (core->pointer.hud_btn_refcount[button_number] == 0u) {
            core->pointer.buttons_hud &= ~bit;
        }
    }
    return emit_union_button_diff(core, prev_union, 0.0, 0.0, false, timestamp_sec, out_events);
}

size_t kidock_input_release_hud_buttons(kidock_input_core_t *core, double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events) return 0u;
    uint32_t prev_union = core->pointer.buttons_down;
    bool had_any = (core->pointer.buttons_hud != 0u);
    memset(core->pointer.hud_btn_refcount, 0, sizeof(core->pointer.hud_btn_refcount));
    core->pointer.buttons_hud = 0u;
    if (!had_any) return 0u;
    return emit_union_button_diff(core, prev_union, 0.0, 0.0, false, timestamp_sec, out_events);
}

static bool handle_scroll_scaled(kidock_input_core_t *core, double dx_pt, double dy_pt,
                                 bool is_discrete, bool apply_natural_flip,
                                 kidock_gesture_phase_t state, double timestamp_sec,
                                 kidock_input_event_t *out_event) {
    if (!core || !out_event) return false;
    double sign = (apply_natural_flip && !core->pointer.natural_scrolling) ? -1.0 : 1.0;
    double s = core->pointer.scroll_sensitivity;
    double dx = finite_or_zero(dx_pt) * s * sign;
    double dy = finite_or_zero(dy_pt) * s * sign;
    int32_t line_x = 0, line_y = 0;
    double precise_x = clamp_d(dx, -kMaxScrollDeltaF, kMaxScrollDeltaF);
    double precise_y = clamp_d(dy, -kMaxScrollDeltaF, kMaxScrollDeltaF);

    if (is_discrete) {
        if (state == KIDOCK_GESTURE_CANCELLED) {
            kidock_input_scroll_reset(core);
            return false;
        }
        if (fabs(dx) >= 0.25) {
            double sc = clamp_d(dx / kDiscretePtsPerDetent, -kMaxWheelLinesF, kMaxWheelLinesF);
            line_x = (sc > 0.0) ? (int32_t)ceil(sc) : (int32_t)floor(sc);
        }
        if (fabs(dy) >= 0.25) {
            double sc = clamp_d(dy / kDiscretePtsPerDetent, -kMaxWheelLinesF, kMaxWheelLinesF);
            line_y = (sc > 0.0) ? (int32_t)ceil(sc) : (int32_t)floor(sc);
        }
        kidock_input_scroll_reset(core);
        if (line_x == 0 && line_y == 0) return false;
        init_event(out_event, core, KIDOCK_EVT_SCROLL_WHEEL, timestamp_sec);
        out_event->delta_x = (double)line_x;
        out_event->delta_y = (double)line_y;
        out_event->scroll_delta_x = (double)line_x;
        out_event->scroll_delta_y = (double)line_y;
        out_event->scroll_line_x = line_x;
        out_event->scroll_line_y = line_y;
        out_event->scroll_precise = false;
        out_event->gesture_phase = KIDOCK_GESTURE_NONE;
        return true;
    }

    if (state == KIDOCK_GESTURE_CANCELLED) {
        kidock_input_scroll_reset(core);
        init_event(out_event, core, KIDOCK_EVT_SCROLL_WHEEL, timestamp_sec);
        out_event->scroll_precise = true;
        out_event->gesture_phase = KIDOCK_GESTURE_CANCELLED;
        return true;
    }

    if (state == KIDOCK_GESTURE_BEGAN) kidock_input_scroll_reset(core);
    double raw_x = core->scroll.accum_x + (dx / kContinuousPtsPerLine);
    double raw_y = core->scroll.accum_y + (dy / kContinuousPtsPerLine);
    if (!isfinite(raw_x)) raw_x = 0.0;
    if (!isfinite(raw_y)) raw_y = 0.0;
    double whole_x = 0.0, whole_y = 0.0;
    core->scroll.accum_x = modf(raw_x, &whole_x);
    core->scroll.accum_y = modf(raw_y, &whole_y);
    line_x = (int32_t)clamp_d(whole_x, -kMaxWheelLinesF, kMaxWheelLinesF);
    line_y = (int32_t)clamp_d(whole_y, -kMaxWheelLinesF, kMaxWheelLinesF);
    if (state == KIDOCK_GESTURE_ENDED) kidock_input_scroll_reset(core);
    if (precise_x == 0.0 && precise_y == 0.0 && line_x == 0 && line_y == 0 &&
        state != KIDOCK_GESTURE_BEGAN && state != KIDOCK_GESTURE_ENDED) {
        return false;
    }

    init_event(out_event, core, KIDOCK_EVT_SCROLL_WHEEL, timestamp_sec);
    out_event->delta_x = (double)line_x;
    out_event->delta_y = (double)line_y;
    out_event->scroll_delta_x = precise_x;
    out_event->scroll_delta_y = precise_y;
    out_event->scroll_line_x = line_x;
    out_event->scroll_line_y = line_y;
    out_event->scroll_precise = true;
    out_event->gesture_phase = state;
    return true;
}

bool kidock_input_handle_scroll(kidock_input_core_t *core, double dx_pt, double dy_pt,
                                bool is_discrete, kidock_gesture_phase_t state,
                                double timestamp_sec, kidock_input_event_t *out_event) {
    return handle_scroll_scaled(core, dx_pt, dy_pt, is_discrete, true, state, timestamp_sec, out_event);
}

bool kidock_input_handle_zoom_scroll(kidock_input_core_t *core, double dy_pt,
                                     kidock_gesture_phase_t state, double timestamp_sec,
                                     kidock_input_event_t *out_event) {
    return handle_scroll_scaled(core, 0.0, dy_pt, false, false, state, timestamp_sec, out_event);
}

bool kidock_input_handle_pinch(kidock_input_core_t *core, kidock_gesture_phase_t state,
                               double scale, double ui_x, double ui_y,
                               double timestamp_sec, kidock_input_event_t *out_event) {
    if (!core || !out_event) return false;
    if (!isfinite(scale) || scale <= 0.0001) {
        if (state == KIDOCK_GESTURE_ENDED || state == KIDOCK_GESTURE_CANCELLED) {
            core->pointer.pinch_active = false;
            core->pointer.pinch_last_scale = 1.0;
        }
        return false;
    }
    double ax = core->pointer.cur_x, ay = core->pointer.cur_y;
    if (kidock_uikit_to_appkit_point(ui_x, ui_y, core->pointer.view_w, core->pointer.view_h, &ax, &ay)) {
        core->pointer.cur_x = ax;
        core->pointer.cur_y = ay;
    }
    double mag = 0.0;
    if (state == KIDOCK_GESTURE_ENDED || state == KIDOCK_GESTURE_CANCELLED) {
        /* Terminal pinch events never synthesize a snap-back delta back toward 1.0. */
        core->pointer.pinch_active = false;
        core->pointer.pinch_last_scale = 1.0;
        mag = 0.0;
    } else if (state == KIDOCK_GESTURE_BEGAN || !core->pointer.pinch_active) {
        core->pointer.pinch_active = true;
        core->pointer.pinch_last_scale = scale;
    } else {
        double prev = (isfinite(core->pointer.pinch_last_scale) && core->pointer.pinch_last_scale > 0.0001)
                          ? core->pointer.pinch_last_scale : 1.0;
        mag = clamp_d((scale - prev) / prev, -kMaxMagnifyDeltaF, kMaxMagnifyDeltaF);
        core->pointer.pinch_last_scale = scale;
    }
    init_event(out_event, core, KIDOCK_EVT_MAGNIFY, timestamp_sec);
    out_event->magnification = mag;
    out_event->gesture_phase = state;
    return true;
}

size_t kidock_input_handle_pencil_touch(kidock_input_core_t *core, kidock_indirect_state_t state,
                                        double ui_x, double ui_y, double force, double max_possible_force,
                                        double altitude_rad, double azimuth_rad, double roll_rad,
                                        double timestamp_sec, kidock_input_event_t out_events[3]) {
    if (!core || !out_events) return 0u;
    size_t n = 0u;
    double ax = core->pointer.cur_x, ay = core->pointer.cur_y;
    bool mapped = kidock_uikit_to_appkit_point(ui_x, ui_y, core->pointer.view_w, core->pointer.view_h, &ax, &ay);
    bool end_or_cancel = (state == KIDOCK_INDIRECT_ENDED || state == KIDOCK_INDIRECT_CANCELLED);
    if (!mapped && !end_or_cancel) return 0u;

    double dx = 0.0, dy = 0.0;
    if (mapped) {
        dx = ax - core->pointer.cur_x;
        dy = -(ay - core->pointer.cur_y);
        core->pointer.cur_x = ax;
        core->pointer.cur_y = ay;
        core->pointer.pencil_last_x = ax;
        core->pointer.pencil_last_y = ay;
    }

    if (state == KIDOCK_INDIRECT_BEGAN && !core->pointer.pencil_in_proximity) {
        core->pointer.pencil_in_proximity = true;
        init_event(&out_events[n], core, KIDOCK_EVT_TABLET_PROXIMITY, timestamp_sec);
        out_events[n].subtype = KIDOCK_SUBTYPE_TABLET_PROXIMITY;
        out_events[n].entering_proximity = true;
        n++;
    }

    uint32_t prev_union = core->pointer.buttons_down;
    bool prev_left = (prev_union & KIDOCK_BTN_LEFT) != 0u;
    kidock_event_type_t et = KIDOCK_EVT_LEFT_MOUSE_DRAGGED;
    float pressure = kidock_pencil_compute_pressure(force, max_possible_force);
    int32_t clicks = 1;
    if (state == KIDOCK_INDIRECT_BEGAN || (!end_or_cancel && !core->pointer.pencil_down)) {
        core->pointer.pencil_down = true;
        core->pointer.buttons_pencil = KIDOCK_BTN_LEFT;
        core->pointer.buttons_down = union_buttons(&core->pointer);
        if (!prev_left) {
            clicks = record_click_count(&core->pointer, 0, true, timestamp_sec);
            et = KIDOCK_EVT_LEFT_MOUSE_DOWN;
        } else {
            clicks = core->pointer.click_count > 0 ? core->pointer.click_count : 1;
            et = KIDOCK_EVT_LEFT_MOUSE_DRAGGED;
        }
    } else if (end_or_cancel) {
        if (!core->pointer.pencil_down) return n;
        core->pointer.pencil_down = false;
        core->pointer.buttons_pencil = 0u;
        core->pointer.buttons_down = union_buttons(&core->pointer);
        bool still_left = (core->pointer.buttons_down & KIDOCK_BTN_LEFT) != 0u;
        pressure = 0.0f;
        if (!still_left) {
            clicks = record_click_count(&core->pointer, 0, false, timestamp_sec);
            et = KIDOCK_EVT_LEFT_MOUSE_UP;
        } else {
            clicks = core->pointer.click_count > 0 ? core->pointer.click_count : 1;
            et = KIDOCK_EVT_LEFT_MOUSE_DRAGGED;
        }
    } else {
        clicks = core->pointer.click_count > 0 ? core->pointer.click_count : 1;
    }

    if (n < 3u) {
        init_event(&out_events[n], core, et, timestamp_sec);
        out_events[n].subtype = KIDOCK_SUBTYPE_TABLET_POINT;
        out_events[n].delta_x = dx;
        out_events[n].delta_y = dy;
        out_events[n].button_number = 0;
        out_events[n].click_count = clicks;
        out_events[n].pressure = pressure;
        kidock_pencil_compute_tilt(altitude_rad, azimuth_rad, &out_events[n].tilt_x, &out_events[n].tilt_y);
        out_events[n].rotation_deg = kidock_pencil_roll_to_degrees(roll_rad);
        n++;
    }

    /* On non-hover iPads (hover inactive), exit proximity immediately when Pencil lifts/cancels. */
    if (end_or_cancel && !core->pointer.pencil_hover_active && core->pointer.pencil_in_proximity && n < 3u) {
        core->pointer.pencil_in_proximity = false;
        init_event(&out_events[n], core, KIDOCK_EVT_TABLET_PROXIMITY, timestamp_sec);
        out_events[n].subtype = KIDOCK_SUBTYPE_TABLET_PROXIMITY;
        out_events[n].entering_proximity = false;
        n++;
    }
    return n;
}

bool kidock_pointer_lock_is_effective(const kidock_pointer_lock_t *pl) {
    return pl && pl->requested && pl->granted && pl->app_active;
}

bool kidock_pointer_lock_set_requested(kidock_pointer_lock_t *pl, bool requested) {
    if (!pl) return false;
    bool before = kidock_pointer_lock_is_effective(pl);
    pl->requested = requested;
    return kidock_pointer_lock_is_effective(pl) != before;
}

bool kidock_pointer_lock_set_granted(kidock_pointer_lock_t *pl, bool granted) {
    if (!pl) return false;
    bool before = kidock_pointer_lock_is_effective(pl);
    pl->granted = granted;
    return kidock_pointer_lock_is_effective(pl) != before;
}

bool kidock_pointer_lock_set_app_active(kidock_pointer_lock_t *pl, bool active) {
    if (!pl) return false;
    bool before = kidock_pointer_lock_is_effective(pl);
    pl->app_active = active;
    return kidock_pointer_lock_is_effective(pl) != before;
}

uint64_t kidock_pointer_lock_bump_gen(kidock_pointer_lock_t *pl) {
    if (!pl) return 0ull;
    pl->gc_binding_gen++;
    if (pl->gc_binding_gen == 0ull) pl->gc_binding_gen = 1ull;
    return pl->gc_binding_gen;
}

bool kidock_pointer_lock_accept_gen(const kidock_pointer_lock_t *pl, uint64_t gen) {
    return pl && gen != 0ull && kidock_pointer_lock_is_effective(pl) && pl->gc_binding_gen == gen;
}

bool kidock_input_handle_gc_relative(kidock_input_core_t *core, uint64_t binding_gen,
                                     double dx, double dy, double sensitivity, bool gc_y_up,
                                     double timestamp_sec, kidock_input_event_t *out_event) {
    if (!core || !out_event || !kidock_pointer_lock_accept_gen(&core->pointer_lock, binding_gen)) return false;
    double s = (isfinite(sensitivity) && sensitivity > 0.0) ? sensitivity : core->pointer.pointer_sensitivity;
    double scale_norm = (core->pointer.display_scale > 0.0) ? (1.0 / core->pointer.display_scale) : 1.0;
    double eff = s * scale_norm;
    double ndx = clamp_d(finite_or_zero(dx) * eff, -kMaxScrollDeltaF, kMaxScrollDeltaF);
    double ndy_down = clamp_d((gc_y_up ? -finite_or_zero(dy) : finite_or_zero(dy)) * eff,
                              -kMaxScrollDeltaF, kMaxScrollDeltaF);
    if (core->pointer.mouse_associated) {
        core->pointer.cur_x = clamp_locked_interior_d(core->pointer.cur_x + ndx, core->pointer.view_w);
        core->pointer.cur_y = clamp_locked_interior_d(core->pointer.cur_y - ndy_down, core->pointer.view_h);
    }
    int32_t drag_btn = active_drag_button_number(core->pointer.buttons_down);
    kidock_event_type_t et = (drag_btn >= 0) ? button_event_type(drag_btn, true, true) : KIDOCK_EVT_MOUSE_MOVED;
    init_event(out_event, core, et, timestamp_sec);
    out_event->delta_x = ndx;
    out_event->delta_y = ndy_down;
    out_event->button_number = (drag_btn >= 0) ? drag_btn : 0;
    out_event->pressure = (drag_btn >= 0) ? 1.0f : 0.0f;
    return true;
}

size_t kidock_input_transfer_buttons_to_gc(kidock_input_core_t *core, uint32_t live_gc_mask,
                                           double timestamp_sec,
                                           kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events) return 0u;
    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.has_os_cursor = false;
    core->pointer.buttons_gc = live_gc_mask & KIDOCK_BTN_ALL_MASK;
    core->pointer.buttons_indirect = 0u;
    core->pointer.buttons_secondary = 0u;
    core->pointer.buttons_gc_free = 0u;
    return emit_union_button_diff(core, prev_union, 0.0, 0.0, false, timestamp_sec, out_events);
}

size_t kidock_input_transfer_buttons_to_gc_free(kidock_input_core_t *core, uint32_t live_free_mask,
                                                double timestamp_sec,
                                                kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events) return 0u;
    const uint32_t allowed = KIDOCK_BTN_MIDDLE | KIDOCK_BTN_EXTRA1 | KIDOCK_BTN_EXTRA2;
    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.has_os_cursor = false;
    core->pointer.buttons_gc = 0u;
    core->pointer.buttons_gc_free = live_free_mask & allowed;
    return emit_union_button_diff(core, prev_union, 0.0, 0.0, false, timestamp_sec, out_events);
}

size_t kidock_input_handle_gc_buttons(kidock_input_core_t *core, uint64_t binding_gen,
                                      uint32_t new_button_mask, double timestamp_sec,
                                      kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events || !kidock_pointer_lock_accept_gen(&core->pointer_lock, binding_gen)) return 0u;
    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.buttons_gc = new_button_mask & KIDOCK_BTN_ALL_MASK;
    return emit_union_button_diff(core, prev_union, 0.0, 0.0, false, timestamp_sec, out_events);
}

size_t kidock_input_handle_gc_free_buttons(kidock_input_core_t *core, uint32_t new_free_mask,
                                           double timestamp_sec,
                                           kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events || !core->pointer_lock.app_active) return 0u;
    const uint32_t allowed = KIDOCK_BTN_MIDDLE | KIDOCK_BTN_EXTRA1 | KIDOCK_BTN_EXTRA2;
    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.buttons_gc_free = new_free_mask & allowed;
    return emit_union_button_diff(core, prev_union, 0.0, 0.0, false, timestamp_sec, out_events);
}

size_t kidock_input_release_gc_buttons(kidock_input_core_t *core, double timestamp_sec,
                                       kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events || (core->pointer.buttons_gc == 0u && core->pointer.buttons_gc_free == 0u)) return 0u;
    uint32_t prev_union = core->pointer.buttons_down;
    core->pointer.buttons_gc = 0u;
    core->pointer.buttons_gc_free = 0u;
    return emit_union_button_diff(core, prev_union, 0.0, 0.0, false, timestamp_sec, out_events);
}

size_t kidock_input_release_all_buttons(kidock_input_core_t *core, double timestamp_sec,
                                        kidock_input_event_t out_events[KIDOCK_MAX_BATCH]) {
    if (!core || !out_events) return 0u;
    uint32_t prev_union = core->pointer.buttons_down;
    bool had_prox = core->pointer.pencil_in_proximity;
    core->pointer.has_os_cursor = false;
    core->pointer.indirect_primary_fallback = false;
    core->pointer.pencil_down = false;
    core->pointer.pencil_hover_active = false;
    core->pointer.pencil_in_proximity = false;
    core->pointer.pinch_active = false;
    core->pointer.pinch_last_scale = 1.0;
    core->pointer.buttons_indirect = 0u;
    core->pointer.buttons_secondary = 0u;
    core->pointer.buttons_direct = 0u;
    core->pointer.buttons_virtual = 0u;
    core->pointer.buttons_hud = 0u;
    memset(core->pointer.hud_btn_refcount, 0, sizeof(core->pointer.hud_btn_refcount));
    core->pointer.buttons_pencil = 0u;
    core->pointer.buttons_gc = 0u;
    core->pointer.buttons_gc_free = 0u;
    kidock_input_scroll_reset(core);

    size_t n = 0u;
    if (prev_union != 0u) {
        n = emit_union_button_diff(core, prev_union, 0.0, 0.0, false, timestamp_sec, out_events);
    } else {
        core->pointer.buttons_down = 0u;
    }
    if (had_prox && n < KIDOCK_MAX_BATCH) {
        init_event(&out_events[n], core, KIDOCK_EVT_TABLET_PROXIMITY, timestamp_sec);
        out_events[n].subtype = KIDOCK_SUBTYPE_TABLET_PROXIMITY;
        out_events[n].entering_proximity = false;
        n++;
    }
    return n;
}
