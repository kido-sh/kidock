/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Dark-obsidian translucent HUD widget views with true multi-touch routing,
 * animated ribbed scroll wheel ticks, toggle-lock rings, and edit-mode handles.
 */
#import "kidock_hud_widgets.h"

#if TARGET_OS_IPHONE
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <string.h>

static kidock_touch_phase_t hud_ui_phase(UITouchPhase ph) {
    switch (ph) {
        case UITouchPhaseBegan:      return KIDOCK_TOUCH_PHASE_BEGAN;
        case UITouchPhaseMoved:
        case UITouchPhaseStationary: return KIDOCK_TOUCH_PHASE_MOVED;
        case UITouchPhaseEnded:      return KIDOCK_TOUCH_PHASE_ENDED;
        case UITouchPhaseCancelled:
        default:                     return KIDOCK_TOUCH_PHASE_CANCELLED;
    }
}

static uint16_t dpad_dir_vk(uint32_t dirBit, uint32_t binding) {
    bool arrows = (binding == KIDOCK_HUD_DPAD_ARROWS);
    switch (dirBit) {
        case KIDOCK_DIR_UP:    return arrows ? KIDOCK_VK_UpArrow    : KIDOCK_VK_ANSI_W;
        case KIDOCK_DIR_DOWN:  return arrows ? KIDOCK_VK_DownArrow  : KIDOCK_VK_ANSI_S;
        case KIDOCK_DIR_LEFT:  return arrows ? KIDOCK_VK_LeftArrow  : KIDOCK_VK_ANSI_A;
        case KIDOCK_DIR_RIGHT: return arrows ? KIDOCK_VK_RightArrow : KIDOCK_VK_ANSI_D;
        default:               return KIDOCK_VK_INVALID;
    }
}

static UIColor *gamepad_ring_tint(uint32_t binding) {
    switch (binding) {
        case KIDOCK_HUD_GP_A: return [UIColor colorWithRed:0.24 green:0.84 blue:0.48 alpha:0.85];
        case KIDOCK_HUD_GP_B: return [UIColor colorWithRed:0.96 green:0.36 blue:0.38 alpha:0.85];
        case KIDOCK_HUD_GP_X: return [UIColor colorWithRed:0.30 green:0.68 blue:0.98 alpha:0.85];
        case KIDOCK_HUD_GP_Y: return [UIColor colorWithRed:0.98 green:0.78 blue:0.26 alpha:0.85];
        default:              return [UIColor colorWithWhite:1.0 alpha:0.24];
    }
}

@implementation KiDockHUDWidgetView {
    kidock_hud_widget_t _config;
    UIView *_bodyView;
    UILabel *_titleLabel;
    UIView *_lockDot;
    CAShapeLayer *_editHaloLayer;

    /* D-Pad / Stick visuals & runtime state. */
    UIView *_knobView;
    UILabel *_dirLabels[4]; /* Up, Down, Left, Right */
    uint32_t _heldDirMask;

    /* Scroll Wheel ribbed visual & FSM state. */
    CAShapeLayer *_ribLayer;
    UILabel *_mmbBadgeLabel;
    kidock_scroll_wheel_fsm_t _scrollFSM;
    NSTimer *_scrollLatchTimer;

    /* Button / Key hold & toggle-lock state. */
    BOOL _pressedActive;
    BOOL _toggleLocked;
    BOOL _touchActive;
    uint64_t _activeTouchID;

    /* Edit mode drag tracking. */
    BOOL _editTouchActive;
    uint64_t _editTouchID;
    CGPoint _editStartSuper;
    CGPoint _editLastSuper;
    BOOL _editDragged;
}

+ (CGSize)baseSizeForKind:(kidock_hud_widget_kind_t)kind binding:(uint32_t)binding {
    switch (kind) {
        case KIDOCK_HUD_WIDGET_DPAD:
            return CGSizeMake(132.0, 132.0);
        case KIDOCK_HUD_WIDGET_STICK:
            return CGSizeMake(136.0, 136.0);
        case KIDOCK_HUD_WIDGET_MOUSE_BTN:
            return CGSizeMake(68.0, 68.0);
        case KIDOCK_HUD_WIDGET_SCROLL_WHEEL:
            return CGSizeMake(52.0, 142.0);
        case KIDOCK_HUD_WIDGET_KEY:
            if (binding == KIDOCK_VK_Space) return CGSizeMake(86.0, 48.0);
            if (binding == KIDOCK_VK_Shift || binding == KIDOCK_VK_Return) return CGSizeMake(64.0, 50.0);
            return CGSizeMake(54.0, 54.0);
        case KIDOCK_HUD_WIDGET_GAMEPAD_BTN:
            if (binding == KIDOCK_HUD_GP_L1 || binding == KIDOCK_HUD_GP_L2 ||
                binding == KIDOCK_HUD_GP_R1 || binding == KIDOCK_HUD_GP_R2) {
                return CGSizeMake(76.0, 44.0);
            }
            if (binding == KIDOCK_HUD_GP_L3 || binding == KIDOCK_HUD_GP_R3 ||
                binding == KIDOCK_HUD_GP_SELECT || binding == KIDOCK_HUD_GP_START) {
                return CGSizeMake(62.0, 36.0);
            }
            return CGSizeMake(58.0, 58.0);
        case KIDOCK_HUD_WIDGET_NONE:
        default:
            return CGSizeMake(56.0, 56.0);
    }
}

- (instancetype)initWithConfig:(const kidock_hud_widget_t *)config {
    kidock_hud_widget_t safe;
    memset(&safe, 0, sizeof(safe));
    if (config) safe = *config;
    kidock_hud_widget_clamp(&safe);

    CGSize base = [KiDockHUDWidgetView baseSizeForKind:safe.kind binding:safe.binding];
    self = [super initWithFrame:CGRectMake(0.0, 0.0, base.width * safe.scale, base.height * safe.scale)];
    if (!self) return nil;

    _config = safe;
    kidock_scroll_wheel_init(&_scrollFSM);
    self.backgroundColor = [UIColor clearColor];
    self.multipleTouchEnabled = YES;
    self.exclusiveTouch = NO;

    _bodyView = [[UIView alloc] initWithFrame:self.bounds];
    _bodyView.userInteractionEnabled = NO;
    _bodyView.layer.borderWidth = 1.0;
    [self addSubview:_bodyView];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.userInteractionEnabled = NO;
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.adjustsFontSizeToFitWidth = YES;
    _titleLabel.minimumScaleFactor = 0.65;
    [_bodyView addSubview:_titleLabel];

    _lockDot = [[UIView alloc] init];
    _lockDot.userInteractionEnabled = NO;
    _lockDot.backgroundColor = [UIColor colorWithRed:1.0 green:0.76 blue:0.24 alpha:0.95];
    _lockDot.hidden = YES;
    [_bodyView addSubview:_lockDot];

    _editHaloLayer = [CAShapeLayer layer];
    _editHaloLayer.fillColor = [UIColor clearColor].CGColor;
    _editHaloLayer.strokeColor = [UIColor colorWithRed:0.32 green:0.76 blue:1.0 alpha:0.95].CGColor;
    _editHaloLayer.lineWidth = 2.0;
    _editHaloLayer.lineDashPattern = @[@5, @4];
    _editHaloLayer.hidden = YES;
    [self.layer addSublayer:_editHaloLayer];

    [self buildKindSpecificSubviews];
    [self applyConfig:&safe];
    return self;
}

- (void)dealloc {
    [self stopScrollLatchTimer];
}

- (uint32_t)widgetID { return _config.id; }
- (kidock_hud_widget_t)config { return _config; }

- (void)buildKindSpecificSubviews {
    if (_config.kind == KIDOCK_HUD_WIDGET_DPAD) {
        for (int i = 0; i < 4; i++) {
            UILabel *l = [[UILabel alloc] init];
            l.userInteractionEnabled = NO;
            l.textAlignment = NSTextAlignmentCenter;
            l.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightBold];
            [_bodyView addSubview:l];
            _dirLabels[i] = l;
        }
    } else if (_config.kind == KIDOCK_HUD_WIDGET_STICK) {
        _knobView = [[UIView alloc] init];
        _knobView.userInteractionEnabled = NO;
        _knobView.layer.borderWidth = 1.25;
        [_bodyView addSubview:_knobView];
    } else if (_config.kind == KIDOCK_HUD_WIDGET_SCROLL_WHEEL) {
        _ribLayer = [CAShapeLayer layer];
        _ribLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.24].CGColor;
        _ribLayer.lineWidth = 1.5;
        _ribLayer.lineCap = kCALineCapRound;
        [_bodyView.layer addSublayer:_ribLayer];

        _mmbBadgeLabel = [[UILabel alloc] init];
        _mmbBadgeLabel.userInteractionEnabled = NO;
        _mmbBadgeLabel.textAlignment = NSTextAlignmentCenter;
        _mmbBadgeLabel.font = [UIFont monospacedSystemFontOfSize:10.0 weight:UIFontWeightBold];
        _mmbBadgeLabel.text = @"MMB";
        _mmbBadgeLabel.layer.cornerRadius = 6.0;
        _mmbBadgeLabel.clipsToBounds = YES;
        [_bodyView addSubview:_mmbBadgeLabel];
    }
}

- (void)applyConfig:(const kidock_hud_widget_t *)config {
    if (!config) return;
    kidock_hud_widget_t clean = *config;
    kidock_hud_widget_clamp(&clean);
    BOOL kindChanged = (clean.kind != _config.kind);
    if (clean.binding != _config.binding || kindChanged ||
        (!clean.toggle_lock && _toggleLocked)) {
        [self cancelActiveInput];
    }
    _config = clean;

    CGPoint oldCenter = self.center;
    CGSize base = [KiDockHUDWidgetView baseSizeForKind:_config.kind binding:_config.binding];
    self.bounds = CGRectMake(0.0, 0.0, round(base.width * _config.scale), round(base.height * _config.scale));
    self.center = oldCenter;
    self.alpha = _editMode ? fmax((CGFloat)_config.opacity, 0.55) : (CGFloat)_config.opacity;

    if (kindChanged) {
        for (int i = 0; i < 4; i++) { [_dirLabels[i] removeFromSuperview]; _dirLabels[i] = nil; }
        [_knobView removeFromSuperview]; _knobView = nil;
        [_ribLayer removeFromSuperlayer]; _ribLayer = nil;
        [_mmbBadgeLabel removeFromSuperview]; _mmbBadgeLabel = nil;
        [self buildKindSpecificSubviews];
    }

    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self updateVisualState];
}

- (void)setEditMode:(BOOL)editMode {
    if (_editMode == editMode) return;
    if (editMode) [self cancelActiveInput];
    _editMode = editMode;
    _editTouchActive = NO;
    self.alpha = editMode ? fmax((CGFloat)_config.opacity, 0.55) : (CGFloat)_config.opacity;
    [self updateVisualState];
}

- (void)setSelectedInEditMode:(BOOL)selectedInEditMode {
    if (_selectedInEditMode == selectedInEditMode) return;
    _selectedInEditMode = selectedInEditMode;
    [self updateVisualState];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    _bodyView.frame = b;

    CGFloat minDim = fmin(b.size.width, b.size.height);
    if (_config.kind == KIDOCK_HUD_WIDGET_DPAD ||
        _config.kind == KIDOCK_HUD_WIDGET_STICK ||
        _config.kind == KIDOCK_HUD_WIDGET_MOUSE_BTN ||
        (_config.kind == KIDOCK_HUD_WIDGET_GAMEPAD_BTN &&
         _config.binding <= KIDOCK_HUD_GP_Y)) {
        _bodyView.layer.cornerRadius = minDim * 0.5;
    } else if (_config.kind == KIDOCK_HUD_WIDGET_SCROLL_WHEEL) {
        _bodyView.layer.cornerRadius = b.size.width * 0.44;
    } else {
        _bodyView.layer.cornerRadius = fmin(14.0, minDim * 0.30);
    }

    _editHaloLayer.frame = b;
    CGRect haloRect = CGRectInset(b, -4.0, -4.0);
    _editHaloLayer.path = [UIBezierPath bezierPathWithRoundedRect:haloRect
                                                     cornerRadius:_bodyView.layer.cornerRadius + 4.0].CGPath;

    CGFloat dotSz = fmax(6.0, round(7.0 * _config.scale));
    _lockDot.frame = CGRectMake(b.size.width - dotSz - 6.0, 6.0, dotSz, dotSz);
    _lockDot.layer.cornerRadius = dotSz * 0.5;

    if (_config.kind == KIDOCK_HUD_WIDGET_DPAD) {
        _titleLabel.hidden = YES;
        CGFloat cx = b.size.width * 0.5;
        CGFloat cy = b.size.height * 0.5;
        CGFloat off = minDim * 0.31;
        CGFloat sz = fmax(22.0, minDim * 0.24);
        CGFloat fontSz = fmax(11.0, round(13.0 * _config.scale));
        const char *txt[4];
        if (_config.binding == KIDOCK_HUD_DPAD_WASD) {
            txt[0] = "W"; txt[1] = "S"; txt[2] = "A"; txt[3] = "D";
        } else {
            txt[0] = "^"; txt[1] = "v"; txt[2] = "<"; txt[3] = ">";
        }
        CGPoint pts[4] = {
            CGPointMake(cx, cy - off), CGPointMake(cx, cy + off),
            CGPointMake(cx - off, cy), CGPointMake(cx + off, cy)
        };
        for (int i = 0; i < 4; i++) {
            _dirLabels[i].font = [UIFont monospacedSystemFontOfSize:fontSz weight:UIFontWeightBold];
            _dirLabels[i].text = [NSString stringWithUTF8String:txt[i]];
            _dirLabels[i].frame = CGRectMake(pts[i].x - sz * 0.5, pts[i].y - sz * 0.5, sz, sz);
        }
    } else if (_config.kind == KIDOCK_HUD_WIDGET_STICK) {
        _titleLabel.hidden = NO;
        _titleLabel.font = [UIFont monospacedSystemFontOfSize:fmax(9.0, round(10.0 * _config.scale))
                                                      weight:UIFontWeightSemibold];
        _titleLabel.text = [NSString stringWithUTF8String:_config.label];
        _titleLabel.frame = CGRectMake(8.0, b.size.height - 20.0, b.size.width - 16.0, 14.0);
        CGFloat knobSz = round(minDim * 0.42);
        if (_knobView.bounds.size.width < 1.0 || !_touchActive) {
            _knobView.bounds = CGRectMake(0.0, 0.0, knobSz, knobSz);
            _knobView.center = CGPointMake(b.size.width * 0.5, b.size.height * 0.5);
            _knobView.layer.cornerRadius = knobSz * 0.5;
        }
    } else if (_config.kind == KIDOCK_HUD_WIDGET_SCROLL_WHEEL) {
        _titleLabel.hidden = YES;
        CGFloat bw = fmax(30.0, b.size.width - 12.0);
        _mmbBadgeLabel.frame = CGRectMake((b.size.width - bw) * 0.5, (b.size.height - 18.0) * 0.5, bw, 18.0);
        [self updateScrollWheelRibs];
    } else {
        _titleLabel.hidden = NO;
        CGFloat fontSz = fmax(11.0, round(13.5 * _config.scale));
        _titleLabel.font = [UIFont monospacedSystemFontOfSize:fontSz weight:UIFontWeightBold];
        _titleLabel.text = [NSString stringWithUTF8String:_config.label];
        _titleLabel.frame = CGRectInset(b, 5.0, 4.0);
    }
}

- (void)updateScrollWheelRibs {
    if (!_ribLayer) return;
    CGRect b = _bodyView.bounds;
    CGFloat spacing = fmax(9.0, 12.0 * _config.scale);
    CGFloat phase = (CGFloat)fmod(_scrollFSM.visual_rib_offset, (double)spacing);
    if (phase < 0.0) phase += spacing;

    UIBezierPath *path = [UIBezierPath bezierPath];
    CGFloat marginX = b.size.width * 0.24;
    CGFloat midY = b.size.height * 0.5;
    for (CGFloat y = 12.0 + phase; y < b.size.height - 12.0; y += spacing) {
        if (fabs(y - midY) < 13.0) continue;
        [path moveToPoint:CGPointMake(marginX, y)];
        [path addLineToPoint:CGPointMake(b.size.width - marginX, y)];
    }
    _ribLayer.path = path.CGPath;
}

- (void)updateVisualState {
    BOOL latched = _toggleLocked || (_config.kind == KIDOCK_HUD_WIDGET_SCROLL_WHEEL &&
                                     _scrollFSM.mode == KIDOCK_SW_MODE_MMB_LATCHED);
    BOOL lit = _pressedActive || _touchActive || (_heldDirMask != 0u);

    UIColor *bg = [UIColor colorWithRed:0.06 green:0.07 blue:0.10 alpha:0.74];
    UIColor *border = [UIColor colorWithWhite:1.0 alpha:0.24];

    if (_config.kind == KIDOCK_HUD_WIDGET_GAMEPAD_BTN) {
        border = gamepad_ring_tint(_config.binding);
    }
    if (latched) {
        bg = [UIColor colorWithRed:0.78 green:0.52 blue:0.10 alpha:0.62];
        border = [UIColor colorWithRed:1.0 green:0.80 blue:0.32 alpha:0.96];
    } else if (lit) {
        bg = [UIColor colorWithRed:0.18 green:0.46 blue:0.86 alpha:0.68];
        border = [UIColor colorWithRed:0.46 green:0.82 blue:1.0 alpha:0.95];
    }

    _bodyView.backgroundColor = bg;
    _bodyView.layer.borderColor = border.CGColor;
    _bodyView.layer.borderWidth = (lit || latched || _selectedInEditMode) ? 1.5 : 1.0;

    _titleLabel.textColor = (lit || latched) ? [UIColor whiteColor] : [UIColor colorWithWhite:0.92 alpha:0.95];
    _lockDot.hidden = !(_config.toggle_lock && (_toggleLocked || _editMode));
    _editHaloLayer.hidden = !(_editMode && _selectedInEditMode);

    if (_config.kind == KIDOCK_HUD_WIDGET_DPAD) {
        static const uint32_t kBits[4] = {
            KIDOCK_DIR_UP, KIDOCK_DIR_DOWN, KIDOCK_DIR_LEFT, KIDOCK_DIR_RIGHT
        };
        for (int i = 0; i < 4; i++) {
            BOOL active = (_heldDirMask & kBits[i]) != 0u;
            _dirLabels[i].textColor = active
                ? [UIColor colorWithRed:0.55 green:0.88 blue:1.0 alpha:1.0]
                : [UIColor colorWithWhite:0.88 alpha:0.78];
        }
    } else if (_config.kind == KIDOCK_HUD_WIDGET_STICK && _knobView) {
        _knobView.backgroundColor = lit
            ? [UIColor colorWithRed:0.34 green:0.68 blue:1.0 alpha:0.72]
            : [UIColor colorWithWhite:1.0 alpha:0.20];
        _knobView.layer.borderColor = lit
            ? [UIColor colorWithRed:0.72 green:0.92 blue:1.0 alpha:0.95].CGColor
            : [UIColor colorWithWhite:1.0 alpha:0.38].CGColor;
    } else if (_config.kind == KIDOCK_HUD_WIDGET_SCROLL_WHEEL && _mmbBadgeLabel) {
        _mmbBadgeLabel.backgroundColor = latched
            ? [UIColor colorWithRed:0.96 green:0.68 blue:0.18 alpha:0.92]
            : [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.88];
        _mmbBadgeLabel.textColor = latched ? [UIColor blackColor] : [UIColor colorWithWhite:0.88 alpha:0.95];
        _ribLayer.strokeColor = (_scrollFSM.mode == KIDOCK_SW_MODE_SCROLLING)
            ? [UIColor colorWithRed:0.50 green:0.85 blue:1.0 alpha:0.75].CGColor
            : [UIColor colorWithWhite:1.0 alpha:0.26].CGColor;
    }
}

/* --- Scroll Wheel Latch Timer --- */

- (void)startScrollLatchTimer {
    [self stopScrollLatchTimer];
    __weak KiDockHUDWidgetView *weakSelf = self;
    _scrollLatchTimer = [NSTimer scheduledTimerWithTimeInterval:0.03
                                                        repeats:YES
                                                          block:^(NSTimer *timer) {
        KiDockHUDWidgetView *ss = weakSelf;
        if (!ss || ss->_scrollFSM.mode != KIDOCK_SW_MODE_PENDING) {
            [timer invalidate];
            return;
        }
        kidock_scroll_wheel_out_t out;
        kidock_scroll_wheel_tick(&ss->_scrollFSM, CACurrentMediaTime(), &out);
        [ss applyScrollWheelOutput:&out];
        if (ss->_scrollFSM.mode != KIDOCK_SW_MODE_PENDING) {
            [ss stopScrollLatchTimer];
        }
    }];
}

- (void)stopScrollLatchTimer {
    if (_scrollLatchTimer) {
        [_scrollLatchTimer invalidate];
        _scrollLatchTimer = nil;
    }
}

- (void)applyScrollWheelOutput:(const kidock_scroll_wheel_out_t *)out {
    if (!out) return;
    KiDockInputBridge *bridge = _inputBridge;
    if (out->emit_scroll && bridge) {
        [bridge emitHUDScrollDeltaY:out->scroll_dy phase:out->scroll_phase];
    }
    if (out->detent_ticks != 0 && _onLightHaptic) {
        _onLightHaptic();
    }
    if (out->emit_mmb_click && bridge) {
        [bridge emitHUDMouseButton:2 down:YES];
        [bridge emitHUDMouseButton:2 down:NO];
        if (_onLightHaptic) _onLightHaptic();
    }
    if (out->emit_mmb_down && bridge) {
        [bridge emitHUDMouseButton:2 down:YES];
        if (out->trigger_latch_haptic && _onMediumHaptic) _onMediumHaptic();
    }
    if (out->emit_mmb_drag && bridge) {
        [bridge emitHUDPointerDragDeltaX:out->drag_dx deltaY:out->drag_dy];
    }
    if (out->emit_mmb_up && bridge) {
        [bridge emitHUDMouseButton:2 down:NO];
    }
    [self updateScrollWheelRibs];
    [self updateVisualState];
}

/* --- Direction & Analog Helpers --- */

- (void)applyDirectionMask:(uint32_t)newMask {
    if (newMask == _heldDirMask) return;
    uint32_t oldMask = _heldDirMask;
    _heldDirMask = newMask;

    if (_config.kind == KIDOCK_HUD_WIDGET_DPAD && _config.binding == KIDOCK_HUD_DPAD_GAMEPAD) {
        uint8_t gpMask = 0u;
        if (newMask & KIDOCK_DIR_UP)    gpMask |= KIDOCK_HID_DPAD_UP;
        if (newMask & KIDOCK_DIR_DOWN)  gpMask |= KIDOCK_HID_DPAD_DOWN;
        if (newMask & KIDOCK_DIR_LEFT)  gpMask |= KIDOCK_HID_DPAD_LEFT;
        if (newMask & KIDOCK_DIR_RIGHT) gpMask |= KIDOCK_HID_DPAD_RIGHT;
        [_gamepadBridge setDPadMask:gpMask forWidgetID:_config.id];
        return;
    }

    uint32_t keyBinding = (_config.kind == KIDOCK_HUD_WIDGET_DPAD)
        ? _config.binding : (uint32_t)KIDOCK_HUD_DPAD_WASD;
    static const uint32_t kBits[4] = {
        KIDOCK_DIR_UP, KIDOCK_DIR_DOWN, KIDOCK_DIR_LEFT, KIDOCK_DIR_RIGHT
    };
    for (int i = 0; i < 4; i++) {
        uint32_t bit = kBits[i];
        bool was = (oldMask & bit) != 0u;
        bool now = (newMask & bit) != 0u;
        if (was == now) continue;
        uint16_t vk = dpad_dir_vk(bit, keyBinding);
        if (vk != KIDOCK_VK_INVALID) {
            [_inputBridge emitHUDKeyCode:vk down:now ? YES : NO];
        }
    }
}

- (void)updateDirectionalTouchPoint:(CGPoint)localPt {
    CGPoint center = CGPointMake(self.bounds.size.width * 0.5, self.bounds.size.height * 0.5);
    CGFloat maxR = fmax(16.0, fmin(self.bounds.size.width, self.bounds.size.height) * 0.36);
    double dx = (double)(localPt.x - center.x);
    double dy = (double)(localPt.y - center.y);
    double dist = hypot(dx, dy);
    if (dist > (double)maxR && dist > 1e-6) {
        dx = dx * (double)maxR / dist;
        dy = dy * (double)maxR / dist;
    }
    double nx = dx / (double)maxR;
    double ny = dy / (double)maxR;

    if (_config.kind == KIDOCK_HUD_WIDGET_STICK) {
        if (_knobView) {
            _knobView.center = CGPointMake(center.x + (CGFloat)dx, center.y + (CGFloat)dy);
        }
        if (_config.binding == KIDOCK_HUD_STICK_GAMEPAD_LEFT) {
            [_gamepadBridge setLeftStickX:(float)nx yDown:(float)ny forWidgetID:_config.id];
        } else if (_config.binding == KIDOCK_HUD_STICK_GAMEPAD_RIGHT) {
            [_gamepadBridge setRightStickX:(float)nx yDown:(float)ny forWidgetID:_config.id];
        } else {
            uint32_t dirs = kidock_vpad_dirs_from_vector(nx, ny, 0.24);
            [self applyDirectionMask:dirs];
        }
    } else if (_config.kind == KIDOCK_HUD_WIDGET_DPAD) {
        uint32_t dirs = kidock_vpad_dirs_from_vector(nx, ny, 0.22);
        [self applyDirectionMask:dirs];
    }
}

- (void)emitMomentaryWidgetDown:(BOOL)down {
    if (_config.kind == KIDOCK_HUD_WIDGET_MOUSE_BTN) {
        [_inputBridge emitHUDMouseButton:(int32_t)_config.binding down:down];
    } else if (_config.kind == KIDOCK_HUD_WIDGET_KEY) {
        [_inputBridge emitHUDKeyCode:(uint16_t)_config.binding down:down];
    } else if (_config.kind == KIDOCK_HUD_WIDGET_GAMEPAD_BTN) {
        [_gamepadBridge setGamepadButton:(kidock_hud_gamepad_btn_t)_config.binding down:down];
    }
}

- (void)cancelActiveInput {
    [self stopScrollLatchTimer];
    if (_config.kind == KIDOCK_HUD_WIDGET_SCROLL_WHEEL) {
        kidock_scroll_wheel_out_t out;
        kidock_scroll_wheel_cancel(&_scrollFSM, &out);
        [self applyScrollWheelOutput:&out];
    }
    if (_config.kind == KIDOCK_HUD_WIDGET_STICK) {
        if (_config.binding == KIDOCK_HUD_STICK_GAMEPAD_LEFT) {
            [_gamepadBridge setLeftStickX:0.0f yDown:0.0f forWidgetID:_config.id];
        } else if (_config.binding == KIDOCK_HUD_STICK_GAMEPAD_RIGHT) {
            [_gamepadBridge setRightStickX:0.0f yDown:0.0f forWidgetID:_config.id];
        }
        if (_knobView) {
            _knobView.center = CGPointMake(self.bounds.size.width * 0.5, self.bounds.size.height * 0.5);
        }
    }
    if (_heldDirMask != 0u) {
        [self applyDirectionMask:KIDOCK_DIR_NONE];
    }
    BOOL emitUp = _toggleLocked || (!_config.toggle_lock && _pressedActive);
    _pressedActive = NO;
    _toggleLocked = NO;
    if (emitUp) {
        [self emitMomentaryWidgetDown:NO];
    }
    _touchActive = NO;
    _activeTouchID = 0u;
    [self updateVisualState];
}

/* --- Multi-Touch Handling --- */

- (void)handleEditTouches:(NSSet<UITouch *> *)touches phase:(UITouchPhase)phase {
    UIView *parent = self.superview;
    if (!parent) return;
    for (UITouch *t in touches) {
        uint64_t tid = (uint64_t)(uintptr_t)t;
        CGPoint p = [t locationInView:parent];
        if (phase == UITouchPhaseBegan) {
            if (_editTouchActive) continue;
            _editTouchActive = YES;
            _editTouchID = tid;
            _editStartSuper = p;
            _editLastSuper = p;
            _editDragged = NO;
        } else if (_editTouchActive && _editTouchID == tid) {
            if (phase == UITouchPhaseMoved) {
                CGFloat dx = p.x - _editLastSuper.x;
                CGFloat dy = p.y - _editLastSuper.y;
                _editLastSuper = p;
                if (hypot(p.x - _editStartSuper.x, p.y - _editStartSuper.y) > 4.0) {
                    _editDragged = YES;
                }
                if (_editDragged && _onEditDragDelta) {
                    _onEditDragDelta(self, CGPointMake(dx, dy));
                }
            } else {
                BOOL wasTap = (phase == UITouchPhaseEnded && !_editDragged);
                _editTouchActive = NO;
                _editTouchID = 0u;
                if (wasTap && _onEditTapped) {
                    _onEditTapped(self);
                }
            }
        }
    }
}

- (void)handlePlayTouches:(NSSet<UITouch *> *)touches phase:(UITouchPhase)phase {
    kidock_touch_phase_t cPhase = hud_ui_phase(phase);
    double now = CACurrentMediaTime();

    for (UITouch *t in touches) {
        uint64_t tid = (uint64_t)(uintptr_t)t;
        CGPoint localPt = [t locationInView:self];

        if (_config.kind == KIDOCK_HUD_WIDGET_SCROLL_WHEEL) {
            kidock_scroll_wheel_out_t out;
            kidock_scroll_wheel_touch(&_scrollFSM, tid, cPhase,
                                      (double)localPt.x, (double)localPt.y, now, &out);
            if (cPhase == KIDOCK_TOUCH_PHASE_BEGAN && _scrollFSM.mode == KIDOCK_SW_MODE_PENDING) {
                _touchActive = YES;
                _activeTouchID = tid;
                [self startScrollLatchTimer];
            } else if (_scrollFSM.mode != KIDOCK_SW_MODE_PENDING) {
                [self stopScrollLatchTimer];
            }
            if (!_scrollFSM.touch_active) {
                _touchActive = NO;
                _activeTouchID = 0u;
            }
            [self applyScrollWheelOutput:&out];
            continue;
        }

        if (cPhase == KIDOCK_TOUCH_PHASE_BEGAN) {
            if (_touchActive) continue;
            _touchActive = YES;
            _activeTouchID = tid;
            if (_config.kind == KIDOCK_HUD_WIDGET_DPAD || _config.kind == KIDOCK_HUD_WIDGET_STICK) {
                [self updateDirectionalTouchPoint:localPt];
            } else if (_config.toggle_lock) {
                /* Defer toggle-lock commit until ENDED so CANCELLED never leaves input latched. */
                _pressedActive = YES;
            } else {
                _pressedActive = YES;
                [self emitMomentaryWidgetDown:YES];
                if (_onLightHaptic) _onLightHaptic();
            }
            [self updateVisualState];
        } else if (_touchActive && _activeTouchID == tid) {
            if (cPhase == KIDOCK_TOUCH_PHASE_MOVED) {
                if (_config.kind == KIDOCK_HUD_WIDGET_DPAD || _config.kind == KIDOCK_HUD_WIDGET_STICK) {
                    [self updateDirectionalTouchPoint:localPt];
                    [self updateVisualState];
                }
            } else {
                BOOL isEnded = (cPhase == KIDOCK_TOUCH_PHASE_ENDED);
                _touchActive = NO;
                _activeTouchID = 0u;
                if (_config.kind == KIDOCK_HUD_WIDGET_DPAD) {
                    [self applyDirectionMask:KIDOCK_DIR_NONE];
                } else if (_config.kind == KIDOCK_HUD_WIDGET_STICK) {
                    if (_config.binding == KIDOCK_HUD_STICK_GAMEPAD_LEFT) {
                        [_gamepadBridge setLeftStickX:0.0f yDown:0.0f forWidgetID:_config.id];
                    } else if (_config.binding == KIDOCK_HUD_STICK_GAMEPAD_RIGHT) {
                        [_gamepadBridge setRightStickX:0.0f yDown:0.0f forWidgetID:_config.id];
                    } else {
                        [self applyDirectionMask:KIDOCK_DIR_NONE];
                    }
                    if (_knobView) {
                        _knobView.center = CGPointMake(self.bounds.size.width * 0.5,
                                                       self.bounds.size.height * 0.5);
                    }
                } else if (_config.toggle_lock) {
                    _pressedActive = NO;
                    if (isEnded) {
                        _toggleLocked = !_toggleLocked;
                        [self emitMomentaryWidgetDown:_toggleLocked];
                        if (_onLightHaptic) _onLightHaptic();
                    }
                } else if (_pressedActive) {
                    _pressedActive = NO;
                    [self emitMomentaryWidgetDown:NO];
                }
                [self updateVisualState];
            }
        }
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
    (void)e;
    if (_editMode) [self handleEditTouches:t phase:UITouchPhaseBegan];
    else [self handlePlayTouches:t phase:UITouchPhaseBegan];
}
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
    (void)e;
    if (_editMode) [self handleEditTouches:t phase:UITouchPhaseMoved];
    else [self handlePlayTouches:t phase:UITouchPhaseMoved];
}
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
    (void)e;
    if (_editMode) [self handleEditTouches:t phase:UITouchPhaseEnded];
    else [self handlePlayTouches:t phase:UITouchPhaseEnded];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
    (void)e;
    if (_editMode) [self handleEditTouches:t phase:UITouchPhaseCancelled];
    else [self handlePlayTouches:t phase:UITouchPhaseCancelled];
}

@end

#endif /* TARGET_OS_IPHONE */
