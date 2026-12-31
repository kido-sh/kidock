/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Dynamic RTLD_NOLOAD bridge to libKidoIOKit's KidoHIDInjectController* ABI
 * with balanced dlclose, multi-widget button refcounting, and clean teardown.
 */
#import "kidock_virtual_gamepad_bridge.h"

#include <dlfcn.h>
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

_Static_assert(sizeof(kidock_hid_controller_desc_t) == 384u,
               "kidock_hid_controller_desc_t ABI size mismatch");
_Static_assert(sizeof(kidock_hid_gamepad_state_t) == 40u,
               "kidock_hid_gamepad_state_t ABI size mismatch");
_Static_assert(offsetof(kidock_hid_gamepad_state_t, buttons) == 24u,
               "kidock_hid_gamepad_state_t buttons offset mismatch");
_Static_assert(offsetof(kidock_hid_gamepad_state_t, dpad_mask) == 28u,
               "kidock_hid_gamepad_state_t dpad_mask offset mismatch");
_Static_assert(offsetof(kidock_hid_gamepad_state_t, timestamp) == 32u,
               "kidock_hid_gamepad_state_t timestamp offset mismatch");

typedef uint32_t (*kidock_hid_connect_fn)(const kidock_hid_controller_desc_t *desc);
typedef bool (*kidock_hid_state_fn)(uint32_t controller_id,
                                    const kidock_hid_gamepad_state_t *state);
typedef bool (*kidock_hid_disconnect_fn)(uint32_t controller_id);

static float clamp_axis(float v) {
    if (!isfinite(v)) return 0.0f;
    if (v < -1.0f) return -1.0f;
    if (v > 1.0f) return 1.0f;
    return (fabsf(v) < 1e-5f) ? 0.0f : v;
}

static float clamp_trigger(float v) {
    if (!isfinite(v) || v <= 0.0f) return 0.0f;
    if (v >= 1.0f) return 1.0f;
    return v;
}

uint32_t kidock_hid_button_bit_for_hud_btn(kidock_hud_gamepad_btn_t btn) {
    switch (btn) {
        case KIDOCK_HUD_GP_A:      return KIDOCK_HID_BTN_A;
        case KIDOCK_HUD_GP_B:      return KIDOCK_HID_BTN_B;
        case KIDOCK_HUD_GP_X:      return KIDOCK_HID_BTN_X;
        case KIDOCK_HUD_GP_Y:      return KIDOCK_HID_BTN_Y;
        case KIDOCK_HUD_GP_L1:     return KIDOCK_HID_BTN_L1;
        case KIDOCK_HUD_GP_L2:     return KIDOCK_HID_BTN_L2;
        case KIDOCK_HUD_GP_R1:     return KIDOCK_HID_BTN_R1;
        case KIDOCK_HUD_GP_R2:     return KIDOCK_HID_BTN_R2;
        case KIDOCK_HUD_GP_L3:     return KIDOCK_HID_BTN_L3;
        case KIDOCK_HUD_GP_R3:     return KIDOCK_HID_BTN_R3;
        case KIDOCK_HUD_GP_SELECT: return KIDOCK_HID_BTN_OPTIONS;
        case KIDOCK_HUD_GP_START:  return KIDOCK_HID_BTN_MENU;
        case KIDOCK_HUD_GP_COUNT:
        default:                   return 0u;
    }
}

typedef struct {
    bool in_use;
    uint32_t widget_id;
    float x;
    float y;
} kidock_stick_contrib_t;

typedef struct {
    bool in_use;
    uint32_t widget_id;
    uint8_t mask;
} kidock_dpad_contrib_t;

@implementation KiDockVirtualGamepadBridge {
    NSString *_libraryPath;
    void *_dlHandle;
    NSUInteger _openHandleBalance;
    kidock_hid_connect_fn _connectFn;
    kidock_hid_state_fn _stateFn;
    kidock_hid_disconnect_fn _disconnectFn;

    BOOL _desiredActive;
    uint32_t _controllerID;
    kidock_hid_gamepad_state_t _state;
    uint8_t _btnRefcount[KIDOCK_HUD_GP_COUNT];
    uint32_t _rawButtons;
    float _manualLeftTrigger;
    float _manualRightTrigger;
    kidock_stick_contrib_t _leftSticks[KIDOCK_HUD_MAX_WIDGETS];
    kidock_stick_contrib_t _rightSticks[KIDOCK_HUD_MAX_WIDGETS];
    kidock_dpad_contrib_t _dpadContribs[KIDOCK_HUD_MAX_WIDGETS];
}

- (instancetype)init {
    return [self initWithLibraryPath:nil];
}

- (instancetype)initWithLibraryPath:(nullable NSString *)libraryPath {
    self = [super init];
    if (!self) return nil;
    _libraryPath = [libraryPath copy];
    return self;
}

- (void)dealloc {
    [self setGamepadActive:NO];
}

- (BOOL)isConnected {
    return _controllerID != 0u;
}

- (BOOL)isDesiredActive {
    return _desiredActive;
}

- (uint32_t)controllerID {
    return _controllerID;
}

- (kidock_hid_gamepad_state_t)currentState {
    return _state;
}

- (NSUInteger)openHandleBalance {
    return _openHandleBalance;
}

- (BOOL)tryResolveFromPath:(const char *)path {
    if (!path || path[0] == '\0') return NO;
    void *handle = dlopen(path, RTLD_LAZY | RTLD_NOLOAD | RTLD_LOCAL);
    if (!handle) {
        (void)dlerror();
        return NO;
    }
    kidock_hid_connect_fn cfn =
        (kidock_hid_connect_fn)dlsym(handle, "KidoHIDInjectControllerConnect");
    kidock_hid_state_fn sfn =
        (kidock_hid_state_fn)dlsym(handle, "KidoHIDInjectControllerState");
    kidock_hid_disconnect_fn dfn =
        (kidock_hid_disconnect_fn)dlsym(handle, "KidoHIDInjectControllerDisconnect");
    if (!cfn || !sfn || !dfn) {
        (void)dlerror();
        (void)dlclose(handle);
        return NO;
    }
    _dlHandle = handle;
    _openHandleBalance++;
    _connectFn = cfn;
    _stateFn = sfn;
    _disconnectFn = dfn;
    return YES;
}

- (BOOL)resolveSymbols {
    if (_connectFn && _stateFn && _disconnectFn) return YES;

    if (_libraryPath.length > 0u) {
        return [self tryResolveFromPath:_libraryPath.UTF8String];
    }

    if ([self tryResolveFromPath:"@rpath/libKidoIOKit.dylib"]) return YES;
    NSString *fwDir = [[NSBundle mainBundle] privateFrameworksPath];
    if (fwDir.length > 0u) {
        NSString *absPath = [fwDir stringByAppendingPathComponent:@"libKidoIOKit.dylib"];
        if ([self tryResolveFromPath:absPath.UTF8String]) return YES;
    }

    /* Fallback when libKidoIOKit is already loaded in the global namespace. */
    kidock_hid_connect_fn cfn =
        (kidock_hid_connect_fn)dlsym(RTLD_DEFAULT, "KidoHIDInjectControllerConnect");
    kidock_hid_state_fn sfn =
        (kidock_hid_state_fn)dlsym(RTLD_DEFAULT, "KidoHIDInjectControllerState");
    kidock_hid_disconnect_fn dfn =
        (kidock_hid_disconnect_fn)dlsym(RTLD_DEFAULT, "KidoHIDInjectControllerDisconnect");
    if (cfn && sfn && dfn) {
        _connectFn = cfn;
        _stateFn = sfn;
        _disconnectFn = dfn;
        return YES;
    }
    (void)dlerror();
    return NO;
}

- (void)releaseResolvedHandle {
    _connectFn = NULL;
    _stateFn = NULL;
    _disconnectFn = NULL;
    if (_dlHandle) {
        (void)dlclose(_dlHandle);
        _dlHandle = NULL;
        if (_openHandleBalance > 0u) _openHandleBalance--;
    }
}

- (void)recomputeButtonAndTriggerState {
    uint32_t mask = _rawButtons & 0xFFFFu;
    for (uint32_t i = 0u; i < (uint32_t)KIDOCK_HUD_GP_COUNT; i++) {
        if (_btnRefcount[i] > 0u) {
            mask |= kidock_hid_button_bit_for_hud_btn((kidock_hud_gamepad_btn_t)i);
        }
    }
    _state.buttons = mask;
    _state.left_trigger = (_btnRefcount[KIDOCK_HUD_GP_L2] > 0u) ? 1.0f : _manualLeftTrigger;
    _state.right_trigger = (_btnRefcount[KIDOCK_HUD_GP_R2] > 0u) ? 1.0f : _manualRightTrigger;
}

- (BOOL)retryConnectIfNeeded {
    if (!_desiredActive) return NO;
    if (_controllerID != 0u) return YES;
    if (![self resolveSymbols]) return NO;

    kidock_hid_controller_desc_t desc;
    memset(&desc, 0, sizeof(desc));
    desc.kind = 0u; /* KIDO_HID_KIND_GENERIC_MFI */
    desc.backed_by_gc_controller = 0u;
    desc.has_haptics = 0u;
    desc.is_synthetic = 1u;
    snprintf(desc.product_name, sizeof(desc.product_name), "KiDock Virtual Gamepad");
    snprintf(desc.manufacturer, sizeof(desc.manufacturer), "KiDock");
    snprintf(desc.transport, sizeof(desc.transport), "Virtual");

    uint32_t cid = _connectFn(&desc);
    if (cid == 0u) {
        [self releaseResolvedHandle];
        return NO;
    }
    _controllerID = cid;
    [self recomputeButtonAndTriggerState];
    _state.timestamp = 0u;
    (void)_stateFn(_controllerID, &_state);
    return YES;
}

- (void)pushStateIfConnected {
    if (_controllerID == 0u) {
        bool isNeutral = (_state.left_x == 0.0f && _state.left_y == 0.0f &&
                          _state.right_x == 0.0f && _state.right_y == 0.0f &&
                          _state.left_trigger == 0.0f && _state.right_trigger == 0.0f &&
                          _state.buttons == 0u && _state.dpad_mask == 0u);
        if (isNeutral || !_desiredActive || ![self retryConnectIfNeeded]) return;
        return;
    }
    if (!_stateFn) return;
    _state.timestamp = 0u;
    (void)_stateFn(_controllerID, &_state);
}

- (void)setGamepadActive:(BOOL)active {
    _desiredActive = active;
    if (active) {
        (void)[self retryConnectIfNeeded];
        return;
    }

    /* Neutralize before disconnecting so guests never observe stuck inputs. */
    [self cancelAllInputs];
    if (_controllerID != 0u && _disconnectFn) {
        uint32_t cid = _controllerID;
        _controllerID = 0u;
        (void)_disconnectFn(cid);
    } else {
        _controllerID = 0u;
    }
    [self releaseResolvedHandle];
}

static void update_stick_table(kidock_stick_contrib_t table[KIDOCK_HUD_MAX_WIDGETS],
                               uint32_t widget_id, float x, float y,
                               float *out_x, float *out_y) {
    bool zero = (x == 0.0f && y == 0.0f);
    ssize_t free_idx = -1;
    for (size_t i = 0u; i < KIDOCK_HUD_MAX_WIDGETS; i++) {
        if (table[i].in_use && table[i].widget_id == widget_id) {
            if (zero) table[i].in_use = false;
            else { table[i].x = x; table[i].y = y; }
            free_idx = -2;
            break;
        }
        if (!table[i].in_use && free_idx == -1) free_idx = (ssize_t)i;
    }
    if (!zero && free_idx >= 0) {
        table[free_idx].in_use = true;
        table[free_idx].widget_id = widget_id;
        table[free_idx].x = x;
        table[free_idx].y = y;
    }
    float sx = 0.0f, sy = 0.0f;
    for (size_t i = 0u; i < KIDOCK_HUD_MAX_WIDGETS; i++) {
        if (table[i].in_use) {
            sx += table[i].x;
            sy += table[i].y;
        }
    }
    *out_x = clamp_axis(sx);
    *out_y = clamp_axis(sy);
}

- (void)setLeftStickX:(float)nx yDown:(float)nyDown {
    [self setLeftStickX:nx yDown:nyDown forWidgetID:0u];
}

- (void)setRightStickX:(float)nx yDown:(float)nyDown {
    [self setRightStickX:nx yDown:nyDown forWidgetID:0u];
}

- (void)setLeftStickX:(float)nx yDown:(float)nyDown forWidgetID:(uint32_t)widgetID {
    update_stick_table(_leftSticks, widgetID, clamp_axis(nx), clamp_axis(-nyDown),
                       &_state.left_x, &_state.left_y);
    [self pushStateIfConnected];
}

- (void)setRightStickX:(float)nx yDown:(float)nyDown forWidgetID:(uint32_t)widgetID {
    update_stick_table(_rightSticks, widgetID, clamp_axis(nx), clamp_axis(-nyDown),
                       &_state.right_x, &_state.right_y);
    [self pushStateIfConnected];
}

- (void)setLeftTrigger:(float)value {
    _manualLeftTrigger = clamp_trigger(value);
    [self recomputeButtonAndTriggerState];
    [self pushStateIfConnected];
}

- (void)setRightTrigger:(float)value {
    _manualRightTrigger = clamp_trigger(value);
    [self recomputeButtonAndTriggerState];
    [self pushStateIfConnected];
}

- (void)setDPadMask:(uint8_t)dpadMask {
    [self setDPadMask:dpadMask forWidgetID:0u];
}

- (void)setDPadMask:(uint8_t)dpadMask forWidgetID:(uint32_t)widgetID {
    uint8_t clean = (uint8_t)(dpadMask & 0x0Fu);
    ssize_t free_idx = -1;
    for (size_t i = 0u; i < KIDOCK_HUD_MAX_WIDGETS; i++) {
        if (_dpadContribs[i].in_use && _dpadContribs[i].widget_id == widgetID) {
            if (clean == 0u) _dpadContribs[i].in_use = false;
            else _dpadContribs[i].mask = clean;
            free_idx = -2;
            break;
        }
        if (!_dpadContribs[i].in_use && free_idx == -1) free_idx = (ssize_t)i;
    }
    if (clean != 0u && free_idx >= 0) {
        _dpadContribs[free_idx].in_use = true;
        _dpadContribs[free_idx].widget_id = widgetID;
        _dpadContribs[free_idx].mask = clean;
    }
    uint8_t merged = 0u;
    for (size_t i = 0u; i < KIDOCK_HUD_MAX_WIDGETS; i++) {
        if (_dpadContribs[i].in_use) merged |= _dpadContribs[i].mask;
    }
    if (_state.dpad_mask == merged && _controllerID != 0u) return;
    _state.dpad_mask = merged;
    [self pushStateIfConnected];
}

- (void)setGamepadButton:(kidock_hud_gamepad_btn_t)button down:(BOOL)down {
    if (button < 0 || button >= KIDOCK_HUD_GP_COUNT) return;
    if (down) {
        if (_btnRefcount[button] < UINT8_MAX) _btnRefcount[button]++;
    } else {
        if (_btnRefcount[button] == 0u) return;
        _btnRefcount[button]--;
    }
    [self recomputeButtonAndTriggerState];
    [self pushStateIfConnected];
}

- (void)setRawButtonBit:(uint32_t)buttonBit down:(BOOL)down {
    uint32_t bit = buttonBit & 0xFFFFu;
    if (bit == 0u) return;
    if (down) _rawButtons |= bit;
    else _rawButtons &= ~bit;
    [self recomputeButtonAndTriggerState];
    [self pushStateIfConnected];
}

- (void)cancelAllInputs {
    bool hadActive = (_state.left_x != 0.0f || _state.left_y != 0.0f ||
                      _state.right_x != 0.0f || _state.right_y != 0.0f ||
                      _state.left_trigger != 0.0f || _state.right_trigger != 0.0f ||
                      _state.buttons != 0u || _state.dpad_mask != 0u);
    memset(_btnRefcount, 0, sizeof(_btnRefcount));
    memset(_leftSticks, 0, sizeof(_leftSticks));
    memset(_rightSticks, 0, sizeof(_rightSticks));
    memset(_dpadContribs, 0, sizeof(_dpadContribs));
    _rawButtons = 0u;
    _manualLeftTrigger = 0.0f;
    _manualRightTrigger = 0.0f;
    memset(&_state, 0, sizeof(_state));
    if (hadActive && _controllerID != 0u && _stateFn) {
        _state.timestamp = 0u;
        (void)_stateFn(_controllerID, &_state);
    }
}

@end
