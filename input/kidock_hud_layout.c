/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure-C decoupled HUD widget layout model, preset definitions, safe
 * serialization/deserialization, and tri-state scroll wheel + MMB FSM.
 */
#include "kidock_hud_layout.h"

#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <xlocale.h>

static float clamp_f(float v, float lo, float hi, float def) {
    if (!isfinite(v)) return def;
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static bool valid_kind(uint32_t k) {
    return k >= (uint32_t)KIDOCK_HUD_WIDGET_DPAD && k <= (uint32_t)KIDOCK_HUD_WIDGET_GAMEPAD_BTN;
}

static bool valid_preset(uint32_t p) {
    return p <= (uint32_t)KIDOCK_HUD_PRESET_GAMEPAD;
}

static uint32_t clamp_binding(kidock_hud_widget_kind_t kind, uint32_t binding) {
    switch (kind) {
        case KIDOCK_HUD_WIDGET_DPAD:
            return (binding <= (uint32_t)KIDOCK_HUD_DPAD_GAMEPAD) ? binding : (uint32_t)KIDOCK_HUD_DPAD_WASD;
        case KIDOCK_HUD_WIDGET_STICK:
            return (binding <= (uint32_t)KIDOCK_HUD_STICK_GAMEPAD_RIGHT) ? binding : (uint32_t)KIDOCK_HUD_STICK_GAMEPAD_LEFT;
        case KIDOCK_HUD_WIDGET_MOUSE_BTN:
            return (binding <= (uint32_t)KIDOCK_HUD_MOUSE_MMB) ? binding : (uint32_t)KIDOCK_HUD_MOUSE_LMB;
        case KIDOCK_HUD_WIDGET_SCROLL_WHEEL:
            return 0u;
        case KIDOCK_HUD_WIDGET_KEY:
            return (binding < 128u) ? binding : (uint32_t)KIDOCK_VK_Space;
        case KIDOCK_HUD_WIDGET_GAMEPAD_BTN:
            return (binding < (uint32_t)KIDOCK_HUD_GP_COUNT) ? binding : (uint32_t)KIDOCK_HUD_GP_A;
        case KIDOCK_HUD_WIDGET_NONE:
        default:
            return 0u;
    }
}

static void sanitize_ascii_label(char dst[KIDOCK_HUD_LABEL_CAP], const char *src,
                                 kidock_hud_widget_kind_t kind, uint32_t binding) {
    size_t w = 0u;
    if (src) {
        for (size_t i = 0u; src[i] != '\0' && w + 1u < KIDOCK_HUD_LABEL_CAP; i++) {
            unsigned char c = (unsigned char)src[i];
            if (c >= 0x20u && c <= 0x7Eu) {
                dst[w++] = (char)c;
            }
        }
    }
    dst[w] = '\0';
    if (w == 0u) {
        kidock_hud_default_label(kind, binding, dst, KIDOCK_HUD_LABEL_CAP);
    }
}

void kidock_hud_default_label(kidock_hud_widget_kind_t kind, uint32_t binding,
                              char *out_buf, size_t out_cap) {
    if (!out_buf || out_cap == 0u) return;
    const char *s = "Btn";
    char single[2] = {0, 0};

    switch (kind) {
        case KIDOCK_HUD_WIDGET_DPAD:
            if (binding == KIDOCK_HUD_DPAD_ARROWS) s = "Arrows";
            else if (binding == KIDOCK_HUD_DPAD_GAMEPAD) s = "D-Pad";
            else s = "WASD";
            break;
        case KIDOCK_HUD_WIDGET_STICK:
            if (binding == KIDOCK_HUD_STICK_GAMEPAD_LEFT) s = "L-Stick";
            else if (binding == KIDOCK_HUD_STICK_GAMEPAD_RIGHT) s = "R-Stick";
            else s = "Stick";
            break;
        case KIDOCK_HUD_WIDGET_MOUSE_BTN:
            if (binding == KIDOCK_HUD_MOUSE_RMB) s = "RMB";
            else if (binding == KIDOCK_HUD_MOUSE_MMB) s = "MMB";
            else s = "LMB";
            break;
        case KIDOCK_HUD_WIDGET_SCROLL_WHEEL:
            s = "Wheel";
            break;
        case KIDOCK_HUD_WIDGET_KEY:
            switch (binding) {
                case KIDOCK_VK_Tab:        s = "Tab"; break;
                case KIDOCK_VK_Escape:     s = "Esc"; break;
                case KIDOCK_VK_Space:      s = "Space"; break;
                case KIDOCK_VK_Return:     s = "Ret"; break;
                case KIDOCK_VK_Delete:     s = "Del"; break;
                case KIDOCK_VK_Shift:      s = "Shift"; break;
                case KIDOCK_VK_Option:     s = "Opt"; break;
                case KIDOCK_VK_Command:    s = "Cmd"; break;
                case KIDOCK_VK_Control:    s = "Ctrl"; break;
                case KIDOCK_VK_UpArrow:    s = "Up"; break;
                case KIDOCK_VK_DownArrow:  s = "Down"; break;
                case KIDOCK_VK_LeftArrow:  s = "Left"; break;
                case KIDOCK_VK_RightArrow: s = "Right"; break;
                default: {
                    char ch = kidock_vk_default_ascii((uint16_t)binding, false, false);
                    if (ch >= 'a' && ch <= 'z') ch = (char)(ch - 'a' + 'A');
                    if (ch >= 0x21 && ch <= 0x7E) {
                        single[0] = ch;
                        s = single;
                    } else {
                        s = "Key";
                    }
                    break;
                }
            }
            break;
        case KIDOCK_HUD_WIDGET_GAMEPAD_BTN:
            switch (binding) {
                case KIDOCK_HUD_GP_A:      s = "A"; break;
                case KIDOCK_HUD_GP_B:      s = "B"; break;
                case KIDOCK_HUD_GP_X:      s = "X"; break;
                case KIDOCK_HUD_GP_Y:      s = "Y"; break;
                case KIDOCK_HUD_GP_L1:     s = "L1"; break;
                case KIDOCK_HUD_GP_L2:     s = "L2"; break;
                case KIDOCK_HUD_GP_R1:     s = "R1"; break;
                case KIDOCK_HUD_GP_R2:     s = "R2"; break;
                case KIDOCK_HUD_GP_L3:     s = "L3"; break;
                case KIDOCK_HUD_GP_R3:     s = "R3"; break;
                case KIDOCK_HUD_GP_SELECT: s = "Sel"; break;
                case KIDOCK_HUD_GP_START:  s = "Start"; break;
                default:                   s = "GP"; break;
            }
            break;
        case KIDOCK_HUD_WIDGET_NONE:
        default:
            s = "None";
            break;
    }
    snprintf(out_buf, out_cap, "%s", s);
}

void kidock_hud_widget_clamp(kidock_hud_widget_t *w) {
    if (!w) return;
    if (!valid_kind((uint32_t)w->kind)) {
        w->kind = KIDOCK_HUD_WIDGET_KEY;
    }
    w->binding = clamp_binding(w->kind, w->binding);
    w->x_norm = clamp_f(w->x_norm, KIDOCK_HUD_X_MIN, KIDOCK_HUD_X_MAX, 0.50f);
    w->y_norm = clamp_f(w->y_norm, KIDOCK_HUD_Y_MIN, KIDOCK_HUD_Y_MAX, 0.50f);
    w->scale = clamp_f(w->scale, KIDOCK_HUD_SCALE_MIN, KIDOCK_HUD_SCALE_MAX, 1.00f);
    w->opacity = clamp_f(w->opacity, KIDOCK_HUD_OPACITY_MIN, KIDOCK_HUD_OPACITY_MAX, 0.85f);
    if (w->kind == KIDOCK_HUD_WIDGET_DPAD || w->kind == KIDOCK_HUD_WIDGET_STICK ||
        w->kind == KIDOCK_HUD_WIDGET_SCROLL_WHEEL) {
        w->toggle_lock = false;
    }
    sanitize_ascii_label(w->label, w->label, w->kind, w->binding);
}

static kidock_hud_widget_t *add_preset_widget(kidock_hud_layout_t *l,
                                              kidock_hud_widget_kind_t kind,
                                              uint32_t binding,
                                              float x, float y,
                                              float scale, float opacity) {
    kidock_hud_widget_t *w = kidock_hud_layout_add_widget(l, kind, binding, x, y, NULL);
    if (w) {
        w->scale = scale;
        w->opacity = opacity;
        kidock_hud_widget_clamp(w);
    }
    return w;
}

void kidock_hud_layout_init_preset(kidock_hud_layout_t *layout, kidock_hud_preset_t preset) {
    if (!layout) return;
    memset(layout, 0, sizeof(*layout));
    layout->preset = valid_preset((uint32_t)preset) ? preset : KIDOCK_HUD_PRESET_OFF;
    layout->next_id = 1u;

    if (layout->preset == KIDOCK_HUD_PRESET_DESKTOP_GAME) {
        /* Left WASD D-Pad + Right decoupled LMB, Scroll Wheel/MMB, RMB + compact action keys. */
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_DPAD, KIDOCK_HUD_DPAD_WASD, 0.13f, 0.72f, 1.00f, 0.85f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_MOUSE_BTN, KIDOCK_HUD_MOUSE_LMB, 0.80f, 0.72f, 1.05f, 0.88f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_SCROLL_WHEEL, 0u, 0.87f, 0.68f, 1.00f, 0.88f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_MOUSE_BTN, KIDOCK_HUD_MOUSE_RMB, 0.94f, 0.72f, 1.05f, 0.88f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_KEY, KIDOCK_VK_Tab, 0.08f, 0.24f, 0.90f, 0.80f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_KEY, KIDOCK_VK_Escape, 0.15f, 0.24f, 0.90f, 0.80f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_KEY, KIDOCK_VK_ANSI_E, 0.80f, 0.52f, 0.92f, 0.82f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_KEY, KIDOCK_VK_ANSI_Q, 0.87f, 0.48f, 0.92f, 0.82f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_KEY, KIDOCK_VK_ANSI_R, 0.94f, 0.52f, 0.92f, 0.82f);
    } else if (layout->preset == KIDOCK_HUD_PRESET_GAMEPAD) {
        /* Full native HID Console Gamepad (every element independently draggable & resizable). */
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_STICK, KIDOCK_HUD_STICK_GAMEPAD_LEFT, 0.14f, 0.56f, 1.00f, 0.85f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_DPAD, KIDOCK_HUD_DPAD_GAMEPAD, 0.26f, 0.78f, 0.92f, 0.85f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_STICK, KIDOCK_HUD_STICK_GAMEPAD_RIGHT, 0.74f, 0.78f, 0.95f, 0.85f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_A, 0.88f, 0.68f, 1.00f, 0.88f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_B, 0.94f, 0.58f, 1.00f, 0.88f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_X, 0.82f, 0.58f, 1.00f, 0.88f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_Y, 0.88f, 0.48f, 1.00f, 0.88f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_L1, 0.10f, 0.26f, 0.95f, 0.84f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_L2, 0.10f, 0.16f, 0.95f, 0.84f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_R1, 0.90f, 0.26f, 0.95f, 0.84f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_R2, 0.90f, 0.16f, 0.95f, 0.84f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_L3, 0.36f, 0.86f, 0.85f, 0.78f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_R3, 0.64f, 0.86f, 0.85f, 0.78f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_SELECT, 0.44f, 0.18f, 0.85f, 0.78f);
        add_preset_widget(layout, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, KIDOCK_HUD_GP_START, 0.56f, 0.18f, 0.85f, 0.78f);
    }
}

static uint32_t alloc_unique_widget_id(kidock_hud_layout_t *layout) {
    uint32_t cand = (layout->next_id == 0u) ? 1u : layout->next_id;
    for (size_t tries = 0u; tries <= (size_t)KIDOCK_HUD_MAX_WIDGETS + 1u; tries++) {
        if (cand == 0u) cand = 1u;
        if (kidock_hud_layout_find_widget(layout, cand) == NULL) {
            layout->next_id = (cand == UINT32_MAX) ? 1u : (cand + 1u);
            return cand;
        }
        cand = (cand == UINT32_MAX) ? 1u : (cand + 1u);
    }
    return 0u;
}

kidock_hud_widget_t *kidock_hud_layout_add_widget(kidock_hud_layout_t *layout,
                                                  kidock_hud_widget_kind_t kind,
                                                  uint32_t binding,
                                                  float x_norm,
                                                  float y_norm,
                                                  const char *label_or_null) {
    if (!layout || layout->count >= KIDOCK_HUD_MAX_WIDGETS || !valid_kind((uint32_t)kind)) {
        return NULL;
    }
    uint32_t new_id = alloc_unique_widget_id(layout);
    if (new_id == 0u) return NULL;
    kidock_hud_widget_t *w = &layout->widgets[layout->count++];
    memset(w, 0, sizeof(*w));
    w->id = new_id;
    w->kind = kind;
    w->binding = binding;
    w->x_norm = x_norm;
    w->y_norm = y_norm;
    w->scale = 1.0f;
    w->opacity = 0.85f;
    w->toggle_lock = false;
    if (label_or_null) {
        snprintf(w->label, sizeof(w->label), "%s", label_or_null);
    }
    kidock_hud_widget_clamp(w);
    return w;
}

kidock_hud_widget_t *kidock_hud_layout_duplicate_widget(kidock_hud_layout_t *layout,
                                                        uint32_t widget_id) {
    if (!layout || layout->count >= KIDOCK_HUD_MAX_WIDGETS) return NULL;
    const kidock_hud_widget_t *src = kidock_hud_layout_find_widget_const(layout, widget_id);
    if (!src) return NULL;

    kidock_hud_widget_t copy = *src;
    float nx = (copy.x_norm > 0.50f) ? (copy.x_norm - 0.10f) : (copy.x_norm + 0.10f);
    float ny = (copy.y_norm > 0.50f) ? (copy.y_norm - 0.06f) : (copy.y_norm + 0.06f);
    kidock_hud_widget_t *dst = kidock_hud_layout_add_widget(layout, copy.kind, copy.binding,
                                                            nx, ny, copy.label);
    if (!dst) return NULL;
    dst->scale = copy.scale;
    dst->opacity = copy.opacity;
    dst->toggle_lock = copy.toggle_lock;
    kidock_hud_widget_clamp(dst);
    return dst;
}

bool kidock_hud_layout_remove_widget(kidock_hud_layout_t *layout, uint32_t widget_id) {
    if (!layout || widget_id == 0u) return false;
    for (size_t i = 0u; i < layout->count; i++) {
        if (layout->widgets[i].id == widget_id) {
            if (i + 1u < layout->count) {
                memmove(&layout->widgets[i], &layout->widgets[i + 1u],
                        (layout->count - i - 1u) * sizeof(layout->widgets[0]));
            }
            layout->count--;
            memset(&layout->widgets[layout->count], 0, sizeof(layout->widgets[0]));
            return true;
        }
    }
    return false;
}

kidock_hud_widget_t *kidock_hud_layout_find_widget(kidock_hud_layout_t *layout, uint32_t widget_id) {
    if (!layout || widget_id == 0u) return NULL;
    for (size_t i = 0u; i < layout->count; i++) {
        if (layout->widgets[i].id == widget_id) return &layout->widgets[i];
    }
    return NULL;
}

const kidock_hud_widget_t *kidock_hud_layout_find_widget_const(const kidock_hud_layout_t *layout,
                                                               uint32_t widget_id) {
    if (!layout || widget_id == 0u) return NULL;
    for (size_t i = 0u; i < layout->count; i++) {
        if (layout->widgets[i].id == widget_id) return &layout->widgets[i];
    }
    return NULL;
}

bool kidock_hud_layout_has_gamepad_widgets(const kidock_hud_layout_t *layout) {
    if (!layout) return false;
    for (size_t i = 0u; i < layout->count; i++) {
        const kidock_hud_widget_t *w = &layout->widgets[i];
        if (w->kind == KIDOCK_HUD_WIDGET_GAMEPAD_BTN) return true;
        if (w->kind == KIDOCK_HUD_WIDGET_DPAD && w->binding == KIDOCK_HUD_DPAD_GAMEPAD) return true;
        if (w->kind == KIDOCK_HUD_WIDGET_STICK &&
            (w->binding == KIDOCK_HUD_STICK_GAMEPAD_LEFT ||
             w->binding == KIDOCK_HUD_STICK_GAMEPAD_RIGHT)) {
            return true;
        }
    }
    return false;
}

static void encode_hex_label(const char *label, char *out_hex, size_t out_cap) {
    static const char kHex[] = "0123456789abcdef";
    size_t w = 0u;
    for (size_t i = 0u; label[i] != '\0' && w + 2u < out_cap; i++) {
        unsigned char c = (unsigned char)label[i];
        out_hex[w++] = kHex[(c >> 4) & 0x0Fu];
        out_hex[w++] = kHex[c & 0x0Fu];
    }
    out_hex[w] = '\0';
}

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
    if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
    return -1;
}

static bool decode_hex_label(const char *hex, size_t hex_len, char out[KIDOCK_HUD_LABEL_CAP]) {
    if ((hex_len & 1u) != 0u || (hex_len / 2u) >= KIDOCK_HUD_LABEL_CAP) return false;
    size_t w = 0u;
    for (size_t i = 0u; i < hex_len; i += 2u) {
        int hi = hex_val(hex[i]);
        int lo = hex_val(hex[i + 1u]);
        if (hi < 0 || lo < 0) return false;
        unsigned char b = (unsigned char)((hi << 4) | lo);
        if (b < 0x20u || b > 0x7Eu) return false;
        out[w++] = (char)b;
    }
    out[w] = '\0';
    return true;
}

size_t kidock_hud_layout_serialize(const kidock_hud_layout_t *layout,
                                   char *out_buf, size_t out_cap) {
    if (!layout || !out_buf || out_cap < 32u || layout->count > KIDOCK_HUD_MAX_WIDGETS) return 0u;
    size_t pos = 0u;
    int n = snprintf_l(out_buf, out_cap, NULL, "KHUD1;p=%u;n=%zu\n",
                       (unsigned)layout->preset, layout->count);
    if (n <= 0 || (size_t)n >= out_cap) { out_buf[0] = '\0'; return 0u; }
    pos = (size_t)n;

    for (size_t i = 0u; i < layout->count; i++) {
        kidock_hud_widget_t w = layout->widgets[i];
        kidock_hud_widget_clamp(&w);
        char hex[KIDOCK_HUD_LABEL_CAP * 2u + 1u];
        encode_hex_label(w.label, hex, sizeof(hex));
        int wn = snprintf_l(out_buf + pos, out_cap - pos, NULL,
                            "w=%u,%u,%u,%.4f,%.4f,%.4f,%.4f,%u,%s\n",
                            w.id, (unsigned)w.kind, w.binding,
                            (double)w.x_norm, (double)w.y_norm,
                            (double)w.scale, (double)w.opacity,
                            w.toggle_lock ? 1u : 0u, hex);
        if (wn <= 0 || pos + (size_t)wn >= out_cap) {
            out_buf[0] = '\0';
            return 0u;
        }
        pos += (size_t)wn;
    }
    return pos;
}

static bool parse_u32_field(const char **p, char delim, uint32_t *out) {
    const char *s = *p;
    if (!s || !isdigit((unsigned char)*s)) return false;
    errno = 0;
    char *end = NULL;
    unsigned long v = strtoul_l(s, &end, 10, NULL);
    if (errno != 0 || end == s || v > UINT32_MAX) return false;
    if (delim != '\0') {
        if (*end != delim) return false;
        *p = end + 1;
    } else {
        *p = end;
    }
    *out = (uint32_t)v;
    return true;
}

static bool parse_f32_field(const char **p, char delim, float *out) {
    const char *s = *p;
    if (!s || (*s != '-' && *s != '+' && !isdigit((unsigned char)*s))) return false;
    errno = 0;
    char *end = NULL;
    double v = strtod_l(s, &end, NULL);
    if (errno != 0 || end == s || !isfinite(v) || fabs(v) > 1e6) return false;
    if (*end != delim) return false;
    *p = end + 1;
    *out = (float)v;
    return true;
}

bool kidock_hud_layout_deserialize(kidock_hud_layout_t *layout,
                                   const char *data, size_t len,
                                   kidock_hud_preset_t fallback_preset) {
    if (!layout) return false;
    if (!data || len == 0u || len > KIDOCK_HUD_MAX_SERIALIZED_LEN) {
        kidock_hud_layout_init_preset(layout, fallback_preset);
        return false;
    }
    /* Reject embedded NUL bytes inside payload length. */
    if (memchr(data, '\0', len) != NULL) {
        kidock_hud_layout_init_preset(layout, fallback_preset);
        return false;
    }

    char *copy = (char *)malloc(len + 1u);
    if (!copy) {
        kidock_hud_layout_init_preset(layout, fallback_preset);
        return false;
    }
    memcpy(copy, data, len);
    copy[len] = '\0';

    bool ok = false;
    const char *cur = copy;
    if (strncmp(cur, "KHUD1;p=", 8u) != 0) goto done;
    cur += 8u;
    uint32_t preset_u = 0u, expected_count = 0u;
    if (!parse_u32_field(&cur, ';', &preset_u) || !valid_preset(preset_u) ||
        strncmp(cur, "n=", 2u) != 0) {
        goto done;
    }
    cur += 2u;
    if (!parse_u32_field(&cur, '\n', &expected_count) || expected_count > KIDOCK_HUD_MAX_WIDGETS) {
        goto done;
    }

    kidock_hud_layout_t parsed;
    memset(&parsed, 0, sizeof(parsed));
    parsed.preset = (kidock_hud_preset_t)preset_u;
    parsed.next_id = 1u;

    for (uint32_t i = 0u; i < expected_count; i++) {
        if (strncmp(cur, "w=", 2u) != 0) goto done;
        cur += 2u;
        uint32_t id = 0u, kind_u = 0u, binding = 0u, lock_u = 0u;
        float x = 0.0f, y = 0.0f, sc = 1.0f, op = 0.85f;
        if (!parse_u32_field(&cur, ',', &id) || id == 0u ||
            !parse_u32_field(&cur, ',', &kind_u) || !valid_kind(kind_u) ||
            !parse_u32_field(&cur, ',', &binding) ||
            !parse_f32_field(&cur, ',', &x) ||
            !parse_f32_field(&cur, ',', &y) ||
            !parse_f32_field(&cur, ',', &sc) ||
            !parse_f32_field(&cur, ',', &op) ||
            !parse_u32_field(&cur, ',', &lock_u) || lock_u > 1u) {
            goto done;
        }
        if (kidock_hud_layout_find_widget(&parsed, id) != NULL) goto done;
        const char *nl = strchr(cur, '\n');
        size_t hex_len = nl ? (size_t)(nl - cur) : strlen(cur);
        char lbl[KIDOCK_HUD_LABEL_CAP];
        if (!decode_hex_label(cur, hex_len, lbl)) goto done;
        cur = nl ? (nl + 1) : (cur + hex_len);

        kidock_hud_widget_t *w = &parsed.widgets[parsed.count++];
        w->id = id;
        w->kind = (kidock_hud_widget_kind_t)kind_u;
        w->binding = binding;
        w->x_norm = x;
        w->y_norm = y;
        w->scale = sc;
        w->opacity = op;
        w->toggle_lock = (lock_u != 0u);
        snprintf(w->label, sizeof(w->label), "%s", lbl);
        kidock_hud_widget_clamp(w);
        if (id >= parsed.next_id) {
            parsed.next_id = (id == UINT32_MAX) ? 1u : (id + 1u);
        }
    }

    if (*cur != '\0') goto done;
    *layout = parsed;
    ok = true;

done:
    free(copy);
    if (!ok) {
        kidock_hud_layout_init_preset(layout, fallback_preset);
    }
    return ok;
}

/* --- Tri-State Scroll Wheel + Middle-Click (MMB) FSM --- */

void kidock_scroll_wheel_init(kidock_scroll_wheel_fsm_t *fsm) {
    if (!fsm) return;
    memset(fsm, 0, sizeof(*fsm));
}

static int consume_scroll_detents(kidock_scroll_wheel_fsm_t *fsm, double delta_y) {
    if (!isfinite(delta_y)) return 0;
    double clamped_dy = delta_y;
    if (clamped_dy > 4096.0) clamped_dy = 4096.0;
    if (clamped_dy < -4096.0) clamped_dy = -4096.0;
    fsm->detent_accum += clamped_dy;
    if (!isfinite(fsm->detent_accum)) {
        fsm->detent_accum = 0.0;
        return 0;
    }
    double ticks_d = trunc(fsm->detent_accum / KIDOCK_SW_DETENT_PT);
    if (ticks_d == 0.0 || !isfinite(ticks_d)) return 0;
    fsm->detent_accum -= ticks_d * KIDOCK_SW_DETENT_PT;
    if (ticks_d > 1000.0) ticks_d = 1000.0;
    if (ticks_d < -1000.0) ticks_d = -1000.0;
    return (int)ticks_d;
}

void kidock_scroll_wheel_touch(kidock_scroll_wheel_fsm_t *fsm,
                               uint64_t touch_id,
                               kidock_touch_phase_t phase,
                               double x, double y,
                               double timestamp_sec,
                               kidock_scroll_wheel_out_t *out) {
    if (out) memset(out, 0, sizeof(*out));
    if (!fsm || !out) return;
    if (!isfinite(x)) x = 0.0;
    if (!isfinite(y)) y = 0.0;
    if (!isfinite(timestamp_sec)) timestamp_sec = 0.0;

    if (phase == KIDOCK_TOUCH_PHASE_BEGAN) {
        if (fsm->touch_active) return;
        fsm->touch_active = true;
        fsm->touch_id = touch_id;
        fsm->mode = KIDOCK_SW_MODE_PENDING;
        fsm->start_x = x;
        fsm->start_y = y;
        fsm->last_x = x;
        fsm->last_y = y;
        fsm->down_time = timestamp_sec;
        fsm->detent_accum = 0.0;
        return;
    }

    if (!fsm->touch_active || fsm->touch_id != touch_id) return;

    if (phase == KIDOCK_TOUCH_PHASE_CANCELLED) {
        kidock_scroll_wheel_cancel(fsm, out);
        return;
    }

    double prev_x = fsm->last_x;
    double prev_y = fsm->last_y;
    double dx = x - prev_x;
    double dy = y - prev_y;
    fsm->last_x = x;
    fsm->last_y = y;

    if (phase == KIDOCK_TOUCH_PHASE_MOVED) {
        if (fsm->mode == KIDOCK_SW_MODE_PENDING) {
            double prev_travel = hypot(prev_x - fsm->start_x, prev_y - fsm->start_y);
            double travel = hypot(x - fsm->start_x, y - fsm->start_y);
            double elapsed = timestamp_sec - fsm->down_time;
            /* Resolve elapsed stationary hold before classifying subsequent drag as scroll. */
            if (elapsed >= KIDOCK_SW_HOLD_LATCH_SEC && prev_travel <= KIDOCK_SW_DEADZONE_PT) {
                fsm->mode = KIDOCK_SW_MODE_MMB_LATCHED;
                out->emit_mmb_down = true;
                out->trigger_latch_haptic = true;
                if (fabs(dx) > 1e-6 || fabs(dy) > 1e-6) {
                    out->emit_mmb_drag = true;
                    out->drag_dx = dx;
                    out->drag_dy = dy;
                }
            } else if (travel > KIDOCK_SW_DEADZONE_PT) {
                /* Transition to continuous vertical scroll wheel. */
                fsm->mode = KIDOCK_SW_MODE_SCROLLING;
                double total_dy = y - fsm->start_y;
                if (total_dy > 4096.0) total_dy = 4096.0;
                if (total_dy < -4096.0) total_dy = -4096.0;
                fsm->visual_rib_offset += total_dy;
                out->detent_ticks = consume_scroll_detents(fsm, total_dy);
                out->emit_scroll = true;
                out->scroll_dy = total_dy;
                out->scroll_phase = KIDOCK_GESTURE_BEGAN;
            }
        } else if (fsm->mode == KIDOCK_SW_MODE_SCROLLING) {
            if (fabs(dy) > 1e-6) {
                double cdy = (dy > 4096.0) ? 4096.0 : ((dy < -4096.0) ? -4096.0 : dy);
                fsm->visual_rib_offset += cdy;
                out->detent_ticks = consume_scroll_detents(fsm, cdy);
                out->emit_scroll = true;
                out->scroll_dy = cdy;
                out->scroll_phase = KIDOCK_GESTURE_CHANGED;
            }
        } else if (fsm->mode == KIDOCK_SW_MODE_MMB_LATCHED) {
            if (fabs(dx) > 1e-6 || fabs(dy) > 1e-6) {
                out->emit_mmb_drag = true;
                out->drag_dx = dx;
                out->drag_dy = dy;
            }
        }
        return;
    }

    if (phase == KIDOCK_TOUCH_PHASE_ENDED) {
        if (fsm->mode == KIDOCK_SW_MODE_PENDING) {
            double travel = hypot(x - fsm->start_x, y - fsm->start_y);
            double elapsed = timestamp_sec - fsm->down_time;
            if (travel <= KIDOCK_SW_DEADZONE_PT && elapsed >= 0.0 && elapsed < KIDOCK_SW_TAP_MAX_SEC) {
                out->emit_mmb_click = true;
            }
        } else if (fsm->mode == KIDOCK_SW_MODE_SCROLLING) {
            out->emit_scroll = true;
            out->scroll_dy = 0.0;
            out->scroll_phase = KIDOCK_GESTURE_ENDED;
        } else if (fsm->mode == KIDOCK_SW_MODE_MMB_LATCHED) {
            out->emit_mmb_up = true;
        }
        fsm->touch_active = false;
        fsm->touch_id = 0u;
        fsm->mode = KIDOCK_SW_MODE_IDLE;
        fsm->detent_accum = 0.0;
    }
}

void kidock_scroll_wheel_tick(kidock_scroll_wheel_fsm_t *fsm,
                              double timestamp_sec,
                              kidock_scroll_wheel_out_t *out) {
    if (out) memset(out, 0, sizeof(*out));
    if (!fsm || !out || !fsm->touch_active || fsm->mode != KIDOCK_SW_MODE_PENDING) return;
    if (!isfinite(timestamp_sec)) return;
    double travel = hypot(fsm->last_x - fsm->start_x, fsm->last_y - fsm->start_y);
    double elapsed = timestamp_sec - fsm->down_time;
    if (travel <= KIDOCK_SW_DEADZONE_PT && elapsed >= KIDOCK_SW_HOLD_LATCH_SEC) {
        fsm->mode = KIDOCK_SW_MODE_MMB_LATCHED;
        out->emit_mmb_down = true;
        out->trigger_latch_haptic = true;
    }
}

void kidock_scroll_wheel_cancel(kidock_scroll_wheel_fsm_t *fsm,
                                kidock_scroll_wheel_out_t *out) {
    if (out) memset(out, 0, sizeof(*out));
    if (!fsm || !out) return;
    if (fsm->mode == KIDOCK_SW_MODE_MMB_LATCHED) {
        out->emit_mmb_up = true;
    } else if (fsm->mode == KIDOCK_SW_MODE_SCROLLING) {
        out->emit_scroll = true;
        out->scroll_dy = 0.0;
        out->scroll_phase = KIDOCK_GESTURE_CANCELLED;
    }
    fsm->touch_active = false;
    fsm->touch_id = 0u;
    fsm->mode = KIDOCK_SW_MODE_IDLE;
    fsm->detent_accum = 0.0;
}
