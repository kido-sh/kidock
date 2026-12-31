/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * USB HID Usage Page 0x07 (UIKeyboardHIDUsage / GCKeyCode) <-> macOS Carbon
 * virtual keyCode (kVK_*) lookup tables, special-key UTF-8 strings, and
 * modifier helpers.
 */
#ifndef KIDOCK_INPUT_VK_KEYMAP_H
#define KIDOCK_INPUT_VK_KEYMAP_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Standard macOS virtual key codes matching HIToolbox/Events.h. */
enum {
    KIDOCK_VK_ANSI_A              = 0x00u,
    KIDOCK_VK_ANSI_S              = 0x01u,
    KIDOCK_VK_ANSI_D              = 0x02u,
    KIDOCK_VK_ANSI_F              = 0x03u,
    KIDOCK_VK_ANSI_H              = 0x04u,
    KIDOCK_VK_ANSI_G              = 0x05u,
    KIDOCK_VK_ANSI_Z              = 0x06u,
    KIDOCK_VK_ANSI_X              = 0x07u,
    KIDOCK_VK_ANSI_C              = 0x08u,
    KIDOCK_VK_ANSI_V              = 0x09u,
    KIDOCK_VK_ISO_Section         = 0x0Au,
    KIDOCK_VK_ANSI_B              = 0x0Bu,
    KIDOCK_VK_ANSI_Q              = 0x0Cu,
    KIDOCK_VK_ANSI_W              = 0x0Du,
    KIDOCK_VK_ANSI_E              = 0x0Eu,
    KIDOCK_VK_ANSI_R              = 0x0Fu,
    KIDOCK_VK_ANSI_Y              = 0x10u,
    KIDOCK_VK_ANSI_T              = 0x11u,
    KIDOCK_VK_ANSI_1              = 0x12u,
    KIDOCK_VK_ANSI_2              = 0x13u,
    KIDOCK_VK_ANSI_3              = 0x14u,
    KIDOCK_VK_ANSI_4              = 0x15u,
    KIDOCK_VK_ANSI_6              = 0x16u,
    KIDOCK_VK_ANSI_5              = 0x17u,
    KIDOCK_VK_ANSI_Equal          = 0x18u,
    KIDOCK_VK_ANSI_9              = 0x19u,
    KIDOCK_VK_ANSI_7              = 0x1Au,
    KIDOCK_VK_ANSI_Minus          = 0x1Bu,
    KIDOCK_VK_ANSI_8              = 0x1Cu,
    KIDOCK_VK_ANSI_0              = 0x1Du,
    KIDOCK_VK_ANSI_RightBracket   = 0x1Eu,
    KIDOCK_VK_ANSI_O              = 0x1Fu,
    KIDOCK_VK_ANSI_U              = 0x20u,
    KIDOCK_VK_ANSI_LeftBracket    = 0x21u,
    KIDOCK_VK_ANSI_I              = 0x22u,
    KIDOCK_VK_ANSI_P              = 0x23u,
    KIDOCK_VK_Return              = 0x24u,
    KIDOCK_VK_ANSI_L              = 0x25u,
    KIDOCK_VK_ANSI_J              = 0x26u,
    KIDOCK_VK_ANSI_Quote          = 0x27u,
    KIDOCK_VK_ANSI_K              = 0x28u,
    KIDOCK_VK_ANSI_Semicolon      = 0x29u,
    KIDOCK_VK_ANSI_Backslash      = 0x2Au,
    KIDOCK_VK_ANSI_Comma          = 0x2Bu,
    KIDOCK_VK_ANSI_Slash          = 0x2Cu,
    KIDOCK_VK_ANSI_N              = 0x2Du,
    KIDOCK_VK_ANSI_M              = 0x2Eu,
    KIDOCK_VK_ANSI_Period         = 0x2Fu,
    KIDOCK_VK_Tab                 = 0x30u,
    KIDOCK_VK_Space               = 0x31u,
    KIDOCK_VK_ANSI_Grave          = 0x32u,
    KIDOCK_VK_Delete              = 0x33u,
    KIDOCK_VK_Escape              = 0x35u,
    KIDOCK_VK_RightCommand        = 0x36u,
    KIDOCK_VK_Command             = 0x37u,
    KIDOCK_VK_Shift               = 0x38u,
    KIDOCK_VK_CapsLock            = 0x39u,
    KIDOCK_VK_Option              = 0x3Au,
    KIDOCK_VK_Control             = 0x3Bu,
    KIDOCK_VK_RightShift          = 0x3Cu,
    KIDOCK_VK_RightOption         = 0x3Du,
    KIDOCK_VK_RightControl        = 0x3Eu,
    KIDOCK_VK_Function            = 0x3Fu,
    KIDOCK_VK_F17                 = 0x40u,
    KIDOCK_VK_ANSI_KeypadDecimal  = 0x41u,
    KIDOCK_VK_ANSI_KeypadMultiply = 0x43u,
    KIDOCK_VK_ANSI_KeypadPlus     = 0x45u,
    KIDOCK_VK_ANSI_KeypadClear    = 0x47u,
    KIDOCK_VK_VolumeUp            = 0x48u,
    KIDOCK_VK_VolumeDown          = 0x49u,
    KIDOCK_VK_Mute                = 0x4Au,
    KIDOCK_VK_ANSI_KeypadDivide   = 0x4Bu,
    KIDOCK_VK_ANSI_KeypadEnter    = 0x4Cu,
    KIDOCK_VK_ANSI_KeypadMinus    = 0x4Eu,
    KIDOCK_VK_F18                 = 0x4Fu,
    KIDOCK_VK_F19                 = 0x50u,
    KIDOCK_VK_ANSI_KeypadEquals   = 0x51u,
    KIDOCK_VK_ANSI_Keypad0        = 0x52u,
    KIDOCK_VK_ANSI_Keypad1        = 0x53u,
    KIDOCK_VK_ANSI_Keypad2        = 0x54u,
    KIDOCK_VK_ANSI_Keypad3        = 0x55u,
    KIDOCK_VK_ANSI_Keypad4        = 0x56u,
    KIDOCK_VK_ANSI_Keypad5        = 0x57u,
    KIDOCK_VK_ANSI_Keypad6        = 0x58u,
    KIDOCK_VK_ANSI_Keypad7        = 0x59u,
    KIDOCK_VK_F20                 = 0x5Au,
    KIDOCK_VK_ANSI_Keypad8        = 0x5Bu,
    KIDOCK_VK_ANSI_Keypad9        = 0x5Cu,
    KIDOCK_VK_JIS_Yen             = 0x5Du,
    KIDOCK_VK_JIS_Underscore      = 0x5Eu,
    KIDOCK_VK_JIS_KeypadComma     = 0x5Fu,
    KIDOCK_VK_F5                  = 0x60u,
    KIDOCK_VK_F6                  = 0x61u,
    KIDOCK_VK_F7                  = 0x62u,
    KIDOCK_VK_F3                  = 0x63u,
    KIDOCK_VK_F8                  = 0x64u,
    KIDOCK_VK_F9                  = 0x65u,
    KIDOCK_VK_JIS_Eisu            = 0x66u,
    KIDOCK_VK_F11                 = 0x67u,
    KIDOCK_VK_JIS_Kana            = 0x68u,
    KIDOCK_VK_F13                 = 0x69u,
    KIDOCK_VK_F16                 = 0x6Au,
    KIDOCK_VK_F14                 = 0x6Bu,
    KIDOCK_VK_F10                 = 0x6Du,
    KIDOCK_VK_ContextualMenu      = 0x6Eu,
    KIDOCK_VK_F12                 = 0x6Fu,
    KIDOCK_VK_F15                 = 0x71u,
    KIDOCK_VK_Help                = 0x72u,
    KIDOCK_VK_Home                = 0x73u,
    KIDOCK_VK_PageUp              = 0x74u,
    KIDOCK_VK_ForwardDelete       = 0x75u,
    KIDOCK_VK_F4                  = 0x76u,
    KIDOCK_VK_End                 = 0x77u,
    KIDOCK_VK_F2                  = 0x78u,
    KIDOCK_VK_PageDown            = 0x79u,
    KIDOCK_VK_F1                  = 0x7Au,
    KIDOCK_VK_LeftArrow           = 0x7Bu,
    KIDOCK_VK_RightArrow          = 0x7Cu,
    KIDOCK_VK_DownArrow           = 0x7Du,
    KIDOCK_VK_UpArrow             = 0x7Eu,
    KIDOCK_VK_INVALID             = 0xFFFFu,
};

/* Device-independent NSEventModifierFlags bits. */
enum {
    KIDOCK_MOD_CAPS_LOCK   = 1u << 16,
    KIDOCK_MOD_SHIFT       = 1u << 17,
    KIDOCK_MOD_CONTROL     = 1u << 18,
    KIDOCK_MOD_OPTION      = 1u << 19,
    KIDOCK_MOD_COMMAND     = 1u << 20,
    KIDOCK_MOD_NUMERIC_PAD = 1u << 21,
    KIDOCK_MOD_HELP        = 1u << 22,
    KIDOCK_MOD_FUNCTION    = 1u << 23,
};

/* Translate USB HID Usage Page 0x07 code into macOS virtual keyCode. */
static inline bool kidock_hid_usage_to_vk(uint32_t hid_usage, uint16_t *out_vk) {
    uint16_t vk = KIDOCK_VK_INVALID;
    switch (hid_usage) {
        case 0x04u: vk = KIDOCK_VK_ANSI_A; break;
        case 0x05u: vk = KIDOCK_VK_ANSI_B; break;
        case 0x06u: vk = KIDOCK_VK_ANSI_C; break;
        case 0x07u: vk = KIDOCK_VK_ANSI_D; break;
        case 0x08u: vk = KIDOCK_VK_ANSI_E; break;
        case 0x09u: vk = KIDOCK_VK_ANSI_F; break;
        case 0x0Au: vk = KIDOCK_VK_ANSI_G; break;
        case 0x0Bu: vk = KIDOCK_VK_ANSI_H; break;
        case 0x0Cu: vk = KIDOCK_VK_ANSI_I; break;
        case 0x0Du: vk = KIDOCK_VK_ANSI_J; break;
        case 0x0Eu: vk = KIDOCK_VK_ANSI_K; break;
        case 0x0Fu: vk = KIDOCK_VK_ANSI_L; break;
        case 0x10u: vk = KIDOCK_VK_ANSI_M; break;
        case 0x11u: vk = KIDOCK_VK_ANSI_N; break;
        case 0x12u: vk = KIDOCK_VK_ANSI_O; break;
        case 0x13u: vk = KIDOCK_VK_ANSI_P; break;
        case 0x14u: vk = KIDOCK_VK_ANSI_Q; break;
        case 0x15u: vk = KIDOCK_VK_ANSI_R; break;
        case 0x16u: vk = KIDOCK_VK_ANSI_S; break;
        case 0x17u: vk = KIDOCK_VK_ANSI_T; break;
        case 0x18u: vk = KIDOCK_VK_ANSI_U; break;
        case 0x19u: vk = KIDOCK_VK_ANSI_V; break;
        case 0x1Au: vk = KIDOCK_VK_ANSI_W; break;
        case 0x1Bu: vk = KIDOCK_VK_ANSI_X; break;
        case 0x1Cu: vk = KIDOCK_VK_ANSI_Y; break;
        case 0x1Du: vk = KIDOCK_VK_ANSI_Z; break;
        case 0x1Eu: vk = KIDOCK_VK_ANSI_1; break;
        case 0x1Fu: vk = KIDOCK_VK_ANSI_2; break;
        case 0x20u: vk = KIDOCK_VK_ANSI_3; break;
        case 0x21u: vk = KIDOCK_VK_ANSI_4; break;
        case 0x22u: vk = KIDOCK_VK_ANSI_5; break;
        case 0x23u: vk = KIDOCK_VK_ANSI_6; break;
        case 0x24u: vk = KIDOCK_VK_ANSI_7; break;
        case 0x25u: vk = KIDOCK_VK_ANSI_8; break;
        case 0x26u: vk = KIDOCK_VK_ANSI_9; break;
        case 0x27u: vk = KIDOCK_VK_ANSI_0; break;
        case 0x28u: vk = KIDOCK_VK_Return; break;
        case 0x29u: vk = KIDOCK_VK_Escape; break;
        case 0x2Au: vk = KIDOCK_VK_Delete; break;
        case 0x2Bu: vk = KIDOCK_VK_Tab; break;
        case 0x2Cu: vk = KIDOCK_VK_Space; break;
        case 0x2Du: vk = KIDOCK_VK_ANSI_Minus; break;
        case 0x2Eu: vk = KIDOCK_VK_ANSI_Equal; break;
        case 0x2Fu: vk = KIDOCK_VK_ANSI_LeftBracket; break;
        case 0x30u: vk = KIDOCK_VK_ANSI_RightBracket; break;
        case 0x31u: vk = KIDOCK_VK_ANSI_Backslash; break;
        case 0x32u: vk = KIDOCK_VK_ANSI_Backslash; break;
        case 0x33u: vk = KIDOCK_VK_ANSI_Semicolon; break;
        case 0x34u: vk = KIDOCK_VK_ANSI_Quote; break;
        case 0x35u: vk = KIDOCK_VK_ANSI_Grave; break;
        case 0x36u: vk = KIDOCK_VK_ANSI_Comma; break;
        case 0x37u: vk = KIDOCK_VK_ANSI_Period; break;
        case 0x38u: vk = KIDOCK_VK_ANSI_Slash; break;
        case 0x39u: vk = KIDOCK_VK_CapsLock; break;
        case 0x3Au: vk = KIDOCK_VK_F1; break;
        case 0x3Bu: vk = KIDOCK_VK_F2; break;
        case 0x3Cu: vk = KIDOCK_VK_F3; break;
        case 0x3Du: vk = KIDOCK_VK_F4; break;
        case 0x3Eu: vk = KIDOCK_VK_F5; break;
        case 0x3Fu: vk = KIDOCK_VK_F6; break;
        case 0x40u: vk = KIDOCK_VK_F7; break;
        case 0x41u: vk = KIDOCK_VK_F8; break;
        case 0x42u: vk = KIDOCK_VK_F9; break;
        case 0x43u: vk = KIDOCK_VK_F10; break;
        case 0x44u: vk = KIDOCK_VK_F11; break;
        case 0x45u: vk = KIDOCK_VK_F12; break;
        case 0x46u: vk = KIDOCK_VK_F13; break;
        case 0x47u: vk = KIDOCK_VK_F14; break;
        case 0x48u: vk = KIDOCK_VK_F15; break;
        case 0x49u: vk = KIDOCK_VK_Help; break;
        case 0x4Au: vk = KIDOCK_VK_Home; break;
        case 0x4Bu: vk = KIDOCK_VK_PageUp; break;
        case 0x4Cu: vk = KIDOCK_VK_ForwardDelete; break;
        case 0x4Du: vk = KIDOCK_VK_End; break;
        case 0x4Eu: vk = KIDOCK_VK_PageDown; break;
        case 0x4Fu: vk = KIDOCK_VK_RightArrow; break;
        case 0x50u: vk = KIDOCK_VK_LeftArrow; break;
        case 0x51u: vk = KIDOCK_VK_DownArrow; break;
        case 0x52u: vk = KIDOCK_VK_UpArrow; break;
        case 0x53u: vk = KIDOCK_VK_ANSI_KeypadClear; break;
        case 0x54u: vk = KIDOCK_VK_ANSI_KeypadDivide; break;
        case 0x55u: vk = KIDOCK_VK_ANSI_KeypadMultiply; break;
        case 0x56u: vk = KIDOCK_VK_ANSI_KeypadMinus; break;
        case 0x57u: vk = KIDOCK_VK_ANSI_KeypadPlus; break;
        case 0x58u: vk = KIDOCK_VK_ANSI_KeypadEnter; break;
        case 0x59u: vk = KIDOCK_VK_ANSI_Keypad1; break;
        case 0x5Au: vk = KIDOCK_VK_ANSI_Keypad2; break;
        case 0x5Bu: vk = KIDOCK_VK_ANSI_Keypad3; break;
        case 0x5Cu: vk = KIDOCK_VK_ANSI_Keypad4; break;
        case 0x5Du: vk = KIDOCK_VK_ANSI_Keypad5; break;
        case 0x5Eu: vk = KIDOCK_VK_ANSI_Keypad6; break;
        case 0x5Fu: vk = KIDOCK_VK_ANSI_Keypad7; break;
        case 0x60u: vk = KIDOCK_VK_ANSI_Keypad8; break;
        case 0x61u: vk = KIDOCK_VK_ANSI_Keypad9; break;
        case 0x62u: vk = KIDOCK_VK_ANSI_Keypad0; break;
        case 0x63u: vk = KIDOCK_VK_ANSI_KeypadDecimal; break;
        case 0x64u: vk = KIDOCK_VK_ISO_Section; break;
        case 0x65u: vk = KIDOCK_VK_ContextualMenu; break;
        case 0x67u: vk = KIDOCK_VK_ANSI_KeypadEquals; break;
        case 0x68u: vk = KIDOCK_VK_F13; break;
        case 0x69u: vk = KIDOCK_VK_F14; break;
        case 0x6Au: vk = KIDOCK_VK_F15; break;
        case 0x6Bu: vk = KIDOCK_VK_F16; break;
        case 0x6Cu: vk = KIDOCK_VK_F17; break;
        case 0x6Du: vk = KIDOCK_VK_F18; break;
        case 0x6Eu: vk = KIDOCK_VK_F19; break;
        case 0x6Fu: vk = KIDOCK_VK_F20; break;
        case 0x75u: vk = KIDOCK_VK_Help; break;
        case 0x7Fu: vk = KIDOCK_VK_Mute; break;
        case 0x80u: vk = KIDOCK_VK_VolumeUp; break;
        case 0x81u: vk = KIDOCK_VK_VolumeDown; break;
        case 0x82u: vk = KIDOCK_VK_CapsLock; break;
        case 0x85u: vk = KIDOCK_VK_JIS_KeypadComma; break;
        case 0x87u: vk = KIDOCK_VK_JIS_Underscore; break;
        case 0x89u: vk = KIDOCK_VK_JIS_Yen; break;
        case 0x90u: vk = KIDOCK_VK_JIS_Kana; break;
        case 0x91u: vk = KIDOCK_VK_JIS_Eisu; break;
        case 0xE0u: vk = KIDOCK_VK_Control; break;
        case 0xE1u: vk = KIDOCK_VK_Shift; break;
        case 0xE2u: vk = KIDOCK_VK_Option; break;
        case 0xE3u: vk = KIDOCK_VK_Command; break;
        case 0xE4u: vk = KIDOCK_VK_RightControl; break;
        case 0xE5u: vk = KIDOCK_VK_RightShift; break;
        case 0xE6u: vk = KIDOCK_VK_RightOption; break;
        case 0xE7u: vk = KIDOCK_VK_RightCommand; break;
        default: return false;
    }
    if (out_vk) *out_vk = vk;
    return true;
}

/* Reverse lookup from canonical macOS virtual keyCode to primary USB HID usage. */
static inline bool kidock_vk_to_hid_usage(uint16_t vk, uint32_t *out_hid) {
    uint32_t hid = 0u;
    switch (vk) {
        case KIDOCK_VK_ANSI_A:              hid = 0x04u; break;
        case KIDOCK_VK_ANSI_B:              hid = 0x05u; break;
        case KIDOCK_VK_ANSI_C:              hid = 0x06u; break;
        case KIDOCK_VK_ANSI_D:              hid = 0x07u; break;
        case KIDOCK_VK_ANSI_E:              hid = 0x08u; break;
        case KIDOCK_VK_ANSI_F:              hid = 0x09u; break;
        case KIDOCK_VK_ANSI_G:              hid = 0x0Au; break;
        case KIDOCK_VK_ANSI_H:              hid = 0x0Bu; break;
        case KIDOCK_VK_ANSI_I:              hid = 0x0Cu; break;
        case KIDOCK_VK_ANSI_J:              hid = 0x0Du; break;
        case KIDOCK_VK_ANSI_K:              hid = 0x0Eu; break;
        case KIDOCK_VK_ANSI_L:              hid = 0x0Fu; break;
        case KIDOCK_VK_ANSI_M:              hid = 0x10u; break;
        case KIDOCK_VK_ANSI_N:              hid = 0x11u; break;
        case KIDOCK_VK_ANSI_O:              hid = 0x12u; break;
        case KIDOCK_VK_ANSI_P:              hid = 0x13u; break;
        case KIDOCK_VK_ANSI_Q:              hid = 0x14u; break;
        case KIDOCK_VK_ANSI_R:              hid = 0x15u; break;
        case KIDOCK_VK_ANSI_S:              hid = 0x16u; break;
        case KIDOCK_VK_ANSI_T:              hid = 0x17u; break;
        case KIDOCK_VK_ANSI_U:              hid = 0x18u; break;
        case KIDOCK_VK_ANSI_V:              hid = 0x19u; break;
        case KIDOCK_VK_ANSI_W:              hid = 0x1Au; break;
        case KIDOCK_VK_ANSI_X:              hid = 0x1Bu; break;
        case KIDOCK_VK_ANSI_Y:              hid = 0x1Cu; break;
        case KIDOCK_VK_ANSI_Z:              hid = 0x1Du; break;
        case KIDOCK_VK_ANSI_1:              hid = 0x1Eu; break;
        case KIDOCK_VK_ANSI_2:              hid = 0x1Fu; break;
        case KIDOCK_VK_ANSI_3:              hid = 0x20u; break;
        case KIDOCK_VK_ANSI_4:              hid = 0x21u; break;
        case KIDOCK_VK_ANSI_5:              hid = 0x22u; break;
        case KIDOCK_VK_ANSI_6:              hid = 0x23u; break;
        case KIDOCK_VK_ANSI_7:              hid = 0x24u; break;
        case KIDOCK_VK_ANSI_8:              hid = 0x25u; break;
        case KIDOCK_VK_ANSI_9:              hid = 0x26u; break;
        case KIDOCK_VK_ANSI_0:              hid = 0x27u; break;
        case KIDOCK_VK_Return:              hid = 0x28u; break;
        case KIDOCK_VK_Escape:              hid = 0x29u; break;
        case KIDOCK_VK_Delete:              hid = 0x2Au; break;
        case KIDOCK_VK_Tab:                 hid = 0x2Bu; break;
        case KIDOCK_VK_Space:               hid = 0x2Cu; break;
        case KIDOCK_VK_ANSI_Minus:          hid = 0x2Du; break;
        case KIDOCK_VK_ANSI_Equal:          hid = 0x2Eu; break;
        case KIDOCK_VK_ANSI_LeftBracket:    hid = 0x2Fu; break;
        case KIDOCK_VK_ANSI_RightBracket:   hid = 0x30u; break;
        case KIDOCK_VK_ANSI_Backslash:      hid = 0x31u; break;
        case KIDOCK_VK_ANSI_Semicolon:      hid = 0x33u; break;
        case KIDOCK_VK_ANSI_Quote:          hid = 0x34u; break;
        case KIDOCK_VK_ANSI_Grave:          hid = 0x35u; break;
        case KIDOCK_VK_ANSI_Comma:          hid = 0x36u; break;
        case KIDOCK_VK_ANSI_Period:         hid = 0x37u; break;
        case KIDOCK_VK_ANSI_Slash:          hid = 0x38u; break;
        case KIDOCK_VK_CapsLock:            hid = 0x39u; break;
        case KIDOCK_VK_F1:                  hid = 0x3Au; break;
        case KIDOCK_VK_F2:                  hid = 0x3Bu; break;
        case KIDOCK_VK_F3:                  hid = 0x3Cu; break;
        case KIDOCK_VK_F4:                  hid = 0x3Du; break;
        case KIDOCK_VK_F5:                  hid = 0x3Eu; break;
        case KIDOCK_VK_F6:                  hid = 0x3Fu; break;
        case KIDOCK_VK_F7:                  hid = 0x40u; break;
        case KIDOCK_VK_F8:                  hid = 0x41u; break;
        case KIDOCK_VK_F9:                  hid = 0x42u; break;
        case KIDOCK_VK_F10:                 hid = 0x43u; break;
        case KIDOCK_VK_F11:                 hid = 0x44u; break;
        case KIDOCK_VK_F12:                 hid = 0x45u; break;
        case KIDOCK_VK_Help:                hid = 0x49u; break;
        case KIDOCK_VK_Home:                hid = 0x4Au; break;
        case KIDOCK_VK_PageUp:              hid = 0x4Bu; break;
        case KIDOCK_VK_ForwardDelete:       hid = 0x4Cu; break;
        case KIDOCK_VK_End:                 hid = 0x4Du; break;
        case KIDOCK_VK_PageDown:            hid = 0x4Eu; break;
        case KIDOCK_VK_RightArrow:          hid = 0x4Fu; break;
        case KIDOCK_VK_LeftArrow:           hid = 0x50u; break;
        case KIDOCK_VK_DownArrow:           hid = 0x51u; break;
        case KIDOCK_VK_UpArrow:             hid = 0x52u; break;
        case KIDOCK_VK_ANSI_KeypadClear:    hid = 0x53u; break;
        case KIDOCK_VK_ANSI_KeypadDivide:   hid = 0x54u; break;
        case KIDOCK_VK_ANSI_KeypadMultiply: hid = 0x55u; break;
        case KIDOCK_VK_ANSI_KeypadMinus:    hid = 0x56u; break;
        case KIDOCK_VK_ANSI_KeypadPlus:     hid = 0x57u; break;
        case KIDOCK_VK_ANSI_KeypadEnter:    hid = 0x58u; break;
        case KIDOCK_VK_ANSI_Keypad1:        hid = 0x59u; break;
        case KIDOCK_VK_ANSI_Keypad2:        hid = 0x5Au; break;
        case KIDOCK_VK_ANSI_Keypad3:        hid = 0x5Bu; break;
        case KIDOCK_VK_ANSI_Keypad4:        hid = 0x5Cu; break;
        case KIDOCK_VK_ANSI_Keypad5:        hid = 0x5Du; break;
        case KIDOCK_VK_ANSI_Keypad6:        hid = 0x5Eu; break;
        case KIDOCK_VK_ANSI_Keypad7:        hid = 0x5Fu; break;
        case KIDOCK_VK_ANSI_Keypad8:        hid = 0x60u; break;
        case KIDOCK_VK_ANSI_Keypad9:        hid = 0x61u; break;
        case KIDOCK_VK_ANSI_Keypad0:        hid = 0x62u; break;
        case KIDOCK_VK_ANSI_KeypadDecimal:  hid = 0x63u; break;
        case KIDOCK_VK_ISO_Section:         hid = 0x64u; break;
        case KIDOCK_VK_ContextualMenu:      hid = 0x65u; break;
        case KIDOCK_VK_ANSI_KeypadEquals:   hid = 0x67u; break;
        case KIDOCK_VK_F13:                 hid = 0x68u; break;
        case KIDOCK_VK_F14:                 hid = 0x69u; break;
        case KIDOCK_VK_F15:                 hid = 0x6Au; break;
        case KIDOCK_VK_F16:                 hid = 0x6Bu; break;
        case KIDOCK_VK_F17:                 hid = 0x6Cu; break;
        case KIDOCK_VK_F18:                 hid = 0x6Du; break;
        case KIDOCK_VK_F19:                 hid = 0x6Eu; break;
        case KIDOCK_VK_F20:                 hid = 0x6Fu; break;
        case KIDOCK_VK_Mute:                hid = 0x7Fu; break;
        case KIDOCK_VK_VolumeUp:            hid = 0x80u; break;
        case KIDOCK_VK_VolumeDown:          hid = 0x81u; break;
        case KIDOCK_VK_JIS_KeypadComma:     hid = 0x85u; break;
        case KIDOCK_VK_JIS_Underscore:      hid = 0x87u; break;
        case KIDOCK_VK_JIS_Yen:             hid = 0x89u; break;
        case KIDOCK_VK_JIS_Kana:            hid = 0x90u; break;
        case KIDOCK_VK_JIS_Eisu:            hid = 0x91u; break;
        case KIDOCK_VK_Control:             hid = 0xE0u; break;
        case KIDOCK_VK_Shift:               hid = 0xE1u; break;
        case KIDOCK_VK_Option:              hid = 0xE2u; break;
        case KIDOCK_VK_Command:             hid = 0xE3u; break;
        case KIDOCK_VK_RightControl:        hid = 0xE4u; break;
        case KIDOCK_VK_RightShift:          hid = 0xE5u; break;
        case KIDOCK_VK_RightOption:         hid = 0xE6u; break;
        case KIDOCK_VK_RightCommand:        hid = 0xE7u; break;
        default: return false;
    }
    if (out_hid) *out_hid = hid;
    return true;
}

static inline bool kidock_vk_is_modifier(uint16_t vk) {
    switch (vk) {
        case KIDOCK_VK_CapsLock:
        case KIDOCK_VK_Shift:
        case KIDOCK_VK_RightShift:
        case KIDOCK_VK_Control:
        case KIDOCK_VK_RightControl:
        case KIDOCK_VK_Option:
        case KIDOCK_VK_RightOption:
        case KIDOCK_VK_Command:
        case KIDOCK_VK_RightCommand:
        case KIDOCK_VK_Function:
            return true;
        default:
            return false;
    }
}

static inline uint32_t kidock_vk_modifier_flag(uint16_t vk) {
    switch (vk) {
        case KIDOCK_VK_CapsLock:     return KIDOCK_MOD_CAPS_LOCK;
        case KIDOCK_VK_Shift:
        case KIDOCK_VK_RightShift:   return KIDOCK_MOD_SHIFT;
        case KIDOCK_VK_Control:
        case KIDOCK_VK_RightControl: return KIDOCK_MOD_CONTROL;
        case KIDOCK_VK_Option:
        case KIDOCK_VK_RightOption:  return KIDOCK_MOD_OPTION;
        case KIDOCK_VK_Command:
        case KIDOCK_VK_RightCommand: return KIDOCK_MOD_COMMAND;
        case KIDOCK_VK_Function:     return KIDOCK_MOD_FUNCTION;
        default:                     return 0u;
    }
}

static inline uint32_t kidock_vk_implicit_flags(uint16_t vk) {
    switch (vk) {
        case KIDOCK_VK_ANSI_KeypadDecimal:
        case KIDOCK_VK_ANSI_KeypadMultiply:
        case KIDOCK_VK_ANSI_KeypadPlus:
        case KIDOCK_VK_ANSI_KeypadClear:
        case KIDOCK_VK_ANSI_KeypadDivide:
        case KIDOCK_VK_ANSI_KeypadEnter:
        case KIDOCK_VK_ANSI_KeypadMinus:
        case KIDOCK_VK_ANSI_KeypadEquals:
        case KIDOCK_VK_ANSI_Keypad0:
        case KIDOCK_VK_ANSI_Keypad1:
        case KIDOCK_VK_ANSI_Keypad2:
        case KIDOCK_VK_ANSI_Keypad3:
        case KIDOCK_VK_ANSI_Keypad4:
        case KIDOCK_VK_ANSI_Keypad5:
        case KIDOCK_VK_ANSI_Keypad6:
        case KIDOCK_VK_ANSI_Keypad7:
        case KIDOCK_VK_ANSI_Keypad8:
        case KIDOCK_VK_ANSI_Keypad9:
        case KIDOCK_VK_JIS_KeypadComma:
            return KIDOCK_MOD_NUMERIC_PAD;
        case KIDOCK_VK_LeftArrow:
        case KIDOCK_VK_RightArrow:
        case KIDOCK_VK_DownArrow:
        case KIDOCK_VK_UpArrow:
            return KIDOCK_MOD_NUMERIC_PAD | KIDOCK_MOD_FUNCTION;
        case KIDOCK_VK_F1:
        case KIDOCK_VK_F2:
        case KIDOCK_VK_F3:
        case KIDOCK_VK_F4:
        case KIDOCK_VK_F5:
        case KIDOCK_VK_F6:
        case KIDOCK_VK_F7:
        case KIDOCK_VK_F8:
        case KIDOCK_VK_F9:
        case KIDOCK_VK_F10:
        case KIDOCK_VK_F11:
        case KIDOCK_VK_F12:
        case KIDOCK_VK_F13:
        case KIDOCK_VK_F14:
        case KIDOCK_VK_F15:
        case KIDOCK_VK_F16:
        case KIDOCK_VK_F17:
        case KIDOCK_VK_F18:
        case KIDOCK_VK_F19:
        case KIDOCK_VK_F20:
        case KIDOCK_VK_Home:
        case KIDOCK_VK_End:
        case KIDOCK_VK_PageUp:
        case KIDOCK_VK_PageDown:
        case KIDOCK_VK_ForwardDelete:
        case KIDOCK_VK_Help:
            return KIDOCK_MOD_FUNCTION;
        default:
            return 0u;
    }
}

/*
 * Canonical AppKit NSEvent UTF-8 character strings for non-printing special keys
 * (arrows, function keys, navigation, Delete/ForwardDelete, Escape, keypad Enter).
 * Returns NULL for normal text keys.
 */
static inline const char *kidock_vk_special_utf8(uint16_t vk) {
    switch (vk) {
        case KIDOCK_VK_UpArrow:        return "\xEF\x9C\x80"; /* U+F700 NSUpArrowFunctionKey */
        case KIDOCK_VK_DownArrow:      return "\xEF\x9C\x81"; /* U+F701 NSDownArrowFunctionKey */
        case KIDOCK_VK_LeftArrow:      return "\xEF\x9C\x82"; /* U+F702 NSLeftArrowFunctionKey */
        case KIDOCK_VK_RightArrow:     return "\xEF\x9C\x83"; /* U+F703 NSRightArrowFunctionKey */
        case KIDOCK_VK_F1:             return "\xEF\x9C\x84"; /* U+F704 */
        case KIDOCK_VK_F2:             return "\xEF\x9C\x85"; /* U+F705 */
        case KIDOCK_VK_F3:             return "\xEF\x9C\x86"; /* U+F706 */
        case KIDOCK_VK_F4:             return "\xEF\x9C\x87"; /* U+F707 */
        case KIDOCK_VK_F5:             return "\xEF\x9C\x88"; /* U+F708 */
        case KIDOCK_VK_F6:             return "\xEF\x9C\x89"; /* U+F709 */
        case KIDOCK_VK_F7:             return "\xEF\x9C\x8A"; /* U+F70A */
        case KIDOCK_VK_F8:             return "\xEF\x9C\x8B"; /* U+F70B */
        case KIDOCK_VK_F9:             return "\xEF\x9C\x8C"; /* U+F70C */
        case KIDOCK_VK_F10:            return "\xEF\x9C\x8D"; /* U+F70D */
        case KIDOCK_VK_F11:            return "\xEF\x9C\x8E"; /* U+F70E */
        case KIDOCK_VK_F12:            return "\xEF\x9C\x8F"; /* U+F70F */
        case KIDOCK_VK_F13:            return "\xEF\x9C\x90"; /* U+F710 */
        case KIDOCK_VK_F14:            return "\xEF\x9C\x91"; /* U+F711 */
        case KIDOCK_VK_F15:            return "\xEF\x9C\x92"; /* U+F712 */
        case KIDOCK_VK_F16:            return "\xEF\x9C\x93"; /* U+F713 */
        case KIDOCK_VK_F17:            return "\xEF\x9C\x94"; /* U+F714 */
        case KIDOCK_VK_F18:            return "\xEF\x9C\x95"; /* U+F715 */
        case KIDOCK_VK_F19:            return "\xEF\x9C\x96"; /* U+F716 */
        case KIDOCK_VK_F20:            return "\xEF\x9C\x97"; /* U+F717 */
        case KIDOCK_VK_ForwardDelete:  return "\xEF\x9C\xA8"; /* U+F728 NSDeleteFunctionKey */
        case KIDOCK_VK_Home:           return "\xEF\x9C\xA9"; /* U+F729 NSHomeFunctionKey */
        case KIDOCK_VK_End:            return "\xEF\x9C\xAB"; /* U+F72B NSEndFunctionKey */
        case KIDOCK_VK_PageUp:         return "\xEF\x9C\xAC"; /* U+F72C NSPageUpFunctionKey */
        case KIDOCK_VK_PageDown:       return "\xEF\x9C\xAD"; /* U+F72D NSPageDownFunctionKey */
        case KIDOCK_VK_Help:           return "\xEF\x9D\x86"; /* U+F746 NSHelpFunctionKey */
        case KIDOCK_VK_Escape:         return "\x1B";
        case KIDOCK_VK_Delete:         return "\x7F";
        case KIDOCK_VK_Return:         return "\r";
        case KIDOCK_VK_Tab:            return "\t";
        case KIDOCK_VK_ANSI_KeypadEnter: return "\x03";       /* NSEnterCharacter */
        case KIDOCK_VK_ANSI_KeypadClear: return "\x1B";
        default:                       return NULL;
    }
}

/* Fallback US-ANSI ASCII character for raw key synthesis when UIKey text is NULL. */
static inline char kidock_vk_default_ascii(uint16_t vk, bool shift, bool caps_lock) {
    bool upper = (shift != caps_lock);
    switch (vk) {
        case KIDOCK_VK_ANSI_A: return upper ? 'A' : 'a';
        case KIDOCK_VK_ANSI_B: return upper ? 'B' : 'b';
        case KIDOCK_VK_ANSI_C: return upper ? 'C' : 'c';
        case KIDOCK_VK_ANSI_D: return upper ? 'D' : 'd';
        case KIDOCK_VK_ANSI_E: return upper ? 'E' : 'e';
        case KIDOCK_VK_ANSI_F: return upper ? 'F' : 'f';
        case KIDOCK_VK_ANSI_G: return upper ? 'G' : 'g';
        case KIDOCK_VK_ANSI_H: return upper ? 'H' : 'h';
        case KIDOCK_VK_ANSI_I: return upper ? 'I' : 'i';
        case KIDOCK_VK_ANSI_J: return upper ? 'J' : 'j';
        case KIDOCK_VK_ANSI_K: return upper ? 'K' : 'k';
        case KIDOCK_VK_ANSI_L: return upper ? 'L' : 'l';
        case KIDOCK_VK_ANSI_M: return upper ? 'M' : 'm';
        case KIDOCK_VK_ANSI_N: return upper ? 'N' : 'n';
        case KIDOCK_VK_ANSI_O: return upper ? 'O' : 'o';
        case KIDOCK_VK_ANSI_P: return upper ? 'P' : 'p';
        case KIDOCK_VK_ANSI_Q: return upper ? 'Q' : 'q';
        case KIDOCK_VK_ANSI_R: return upper ? 'R' : 'r';
        case KIDOCK_VK_ANSI_S: return upper ? 'S' : 's';
        case KIDOCK_VK_ANSI_T: return upper ? 'T' : 't';
        case KIDOCK_VK_ANSI_U: return upper ? 'U' : 'u';
        case KIDOCK_VK_ANSI_V: return upper ? 'V' : 'v';
        case KIDOCK_VK_ANSI_W: return upper ? 'W' : 'w';
        case KIDOCK_VK_ANSI_X: return upper ? 'X' : 'x';
        case KIDOCK_VK_ANSI_Y: return upper ? 'Y' : 'y';
        case KIDOCK_VK_ANSI_Z: return upper ? 'Z' : 'z';
        case KIDOCK_VK_ANSI_1: return shift ? '!' : '1';
        case KIDOCK_VK_ANSI_2: return shift ? '@' : '2';
        case KIDOCK_VK_ANSI_3: return shift ? '#' : '3';
        case KIDOCK_VK_ANSI_4: return shift ? '$' : '4';
        case KIDOCK_VK_ANSI_5: return shift ? '%' : '5';
        case KIDOCK_VK_ANSI_6: return shift ? '^' : '6';
        case KIDOCK_VK_ANSI_7: return shift ? '&' : '7';
        case KIDOCK_VK_ANSI_8: return shift ? '*' : '8';
        case KIDOCK_VK_ANSI_9: return shift ? '(' : '9';
        case KIDOCK_VK_ANSI_0: return shift ? ')' : '0';
        case KIDOCK_VK_ANSI_Minus:        return shift ? '_' : '-';
        case KIDOCK_VK_ANSI_Equal:        return shift ? '+' : '=';
        case KIDOCK_VK_ANSI_LeftBracket:  return shift ? '{' : '[';
        case KIDOCK_VK_ANSI_RightBracket: return shift ? '}' : ']';
        case KIDOCK_VK_ANSI_Backslash:    return shift ? '|' : '\\';
        case KIDOCK_VK_ANSI_Semicolon:    return shift ? ':' : ';';
        case KIDOCK_VK_ANSI_Quote:        return shift ? '"' : '\'';
        case KIDOCK_VK_ANSI_Grave:        return shift ? '~' : '`';
        case KIDOCK_VK_ANSI_Comma:        return shift ? '<' : ',';
        case KIDOCK_VK_ANSI_Period:       return shift ? '>' : '.';
        case KIDOCK_VK_ANSI_Slash:        return shift ? '?' : '/';
        case KIDOCK_VK_Return:            return '\r';
        case KIDOCK_VK_Tab:               return '\t';
        case KIDOCK_VK_Space:             return ' ';
        case KIDOCK_VK_Delete:            return 0x7F;
        case KIDOCK_VK_Escape:            return 0x1B;
        case KIDOCK_VK_ANSI_Keypad0:      return '0';
        case KIDOCK_VK_ANSI_Keypad1:      return '1';
        case KIDOCK_VK_ANSI_Keypad2:      return '2';
        case KIDOCK_VK_ANSI_Keypad3:      return '3';
        case KIDOCK_VK_ANSI_Keypad4:      return '4';
        case KIDOCK_VK_ANSI_Keypad5:      return '5';
        case KIDOCK_VK_ANSI_Keypad6:      return '6';
        case KIDOCK_VK_ANSI_Keypad7:      return '7';
        case KIDOCK_VK_ANSI_Keypad8:      return '8';
        case KIDOCK_VK_ANSI_Keypad9:      return '9';
        case KIDOCK_VK_ANSI_KeypadDecimal:return '.';
        case KIDOCK_VK_ANSI_KeypadMultiply:return '*';
        case KIDOCK_VK_ANSI_KeypadPlus:   return '+';
        case KIDOCK_VK_ANSI_KeypadDivide: return '/';
        case KIDOCK_VK_ANSI_KeypadMinus:  return '-';
        case KIDOCK_VK_ANSI_KeypadEquals: return '=';
        case KIDOCK_VK_ANSI_KeypadEnter:  return 0x03;
        default: return '\0';
    }
}

#ifdef __cplusplus
}
#endif

#endif /* KIDOCK_INPUT_VK_KEYMAP_H */
