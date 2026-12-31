/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Translucent iPadOS multi-touch virtual control overlays and floating cursor.
 */
#import "kidock_virtual_controls.h"

#if TARGET_OS_IPHONE
#import <QuartzCore/QuartzCore.h>
#include <math.h>

static kidock_touch_phase_t vc_ui_phase(UITouchPhase ph) {
    switch (ph) {
        case UITouchPhaseBegan:      return KIDOCK_TOUCH_PHASE_BEGAN;
        case UITouchPhaseMoved:
        case UITouchPhaseStationary: return KIDOCK_TOUCH_PHASE_MOVED;
        case UITouchPhaseEnded:      return KIDOCK_TOUCH_PHASE_ENDED;
        case UITouchPhaseCancelled:
        default:                     return KIDOCK_TOUCH_PHASE_CANCELLED;
    }
}

/* --- KiDockFloatingCursorView --- */

@implementation KiDockFloatingCursorView {
    CAShapeLayer *_arrowLayer;
    BOOL _visible;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:CGRectMake(frame.origin.x, frame.origin.y, 24.0, 28.0)];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor clearColor];
    self.alpha = 0.0;
    self.hidden = YES;

    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(1.0, 1.0)];
    [p addLineToPoint:CGPointMake(1.0, 21.0)];
    [p addLineToPoint:CGPointMake(6.2, 16.4)];
    [p addLineToPoint:CGPointMake(10.0, 24.2)];
    [p addLineToPoint:CGPointMake(13.0, 22.8)];
    [p addLineToPoint:CGPointMake(9.3, 15.2)];
    [p addLineToPoint:CGPointMake(15.6, 15.2)];
    [p closePath];

    _arrowLayer = [CAShapeLayer layer];
    _arrowLayer.path = p.CGPath;
    _arrowLayer.fillColor = [UIColor colorWithWhite:0.06 alpha:0.96].CGColor;
    _arrowLayer.strokeColor = [UIColor whiteColor].CGColor;
    _arrowLayer.lineWidth = 1.6;
    _arrowLayer.lineJoin = kCALineJoinRound;
    _arrowLayer.shadowColor = [UIColor blackColor].CGColor;
    _arrowLayer.shadowOpacity = 0.45f;
    _arrowLayer.shadowOffset = CGSizeMake(0.0, 1.5);
    _arrowLayer.shadowRadius = 2.5;
    [self.layer addSublayer:_arrowLayer];
    return self;
}

- (void)setCursorVisible:(BOOL)visible atPoint:(CGPoint)point {
    if (isfinite((double)point.x) && isfinite((double)point.y)) {
        self.frame = CGRectMake(point.x - 1.0, point.y - 1.0, 24.0, 28.0);
    }
    if (visible == _visible) return;
    _visible = visible;
    if (visible) {
        self.hidden = NO;
        [UIView animateWithDuration:0.10 animations:^{
            self.alpha = 1.0;
        }];
    } else {
        [UIView animateWithDuration:0.18 animations:^{
            self.alpha = 0.0;
        } completion:^(BOOL finished) {
            if (finished && !self->_visible) self.hidden = YES;
        }];
    }
}

@end

/* --- KiDockVirtualPadView (Holdable D-Pad + Floating Analog Stick) --- */

@interface KiDockVirtualPadView : UIView
@property (nonatomic, weak, nullable) KiDockInputBridge *inputBridge;
@property (nonatomic, assign) kidock_vpad_mode_t padMode;
@property (nonatomic, assign) kidock_vpad_keyset_t padKeyset;
@property (nonatomic, readonly, getter=isPadTouchActive) BOOL padTouchActive;
@property (nonatomic, copy, nullable) dispatch_block_t onPadTouchBegan;
- (void)cancelActiveTouch;
@end

@implementation KiDockVirtualPadView {
    kidock_vpad_state_t _state;
    UIView *_ringView;
    UIView *_knobView;
    UILabel *_upLbl;
    UILabel *_downLbl;
    UILabel *_leftLbl;
    UILabel *_rightLbl;
    uint32_t _lastStyledDirMask;
    BOOL _lastStyledTouchActive;
    BOOL _visualsInitialized;
}

- (BOOL)isPadTouchActive {
    return _state.touch_active ? YES : NO;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.multipleTouchEnabled = YES;
    self.exclusiveTouch = NO;
    self.hidden = YES;
    self.userInteractionEnabled = NO;

    kidock_vpad_init(&_state, KIDOCK_VPAD_OFF, KIDOCK_VPAD_KEYS_WASD, 54.0);

    _ringView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 132.0, 132.0)];
    _ringView.userInteractionEnabled = NO;
    _ringView.backgroundColor = [UIColor colorWithRed:0.07 green:0.08 blue:0.12 alpha:0.54];
    _ringView.layer.cornerRadius = 66.0;
    _ringView.layer.borderWidth = 1.0;
    _ringView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
    [self addSubview:_ringView];

    _upLbl    = [self makeDirBadge:@"W"];
    _downLbl  = [self makeDirBadge:@"S"];
    _leftLbl  = [self makeDirBadge:@"A"];
    _rightLbl = [self makeDirBadge:@"D"];
    [_ringView addSubview:_upLbl];
    [_ringView addSubview:_downLbl];
    [_ringView addSubview:_leftLbl];
    [_ringView addSubview:_rightLbl];

    _knobView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 48.0, 48.0)];
    _knobView.userInteractionEnabled = NO;
    _knobView.backgroundColor = [UIColor colorWithWhite:0.94 alpha:0.32];
    _knobView.layer.cornerRadius = 24.0;
    _knobView.layer.borderWidth = 1.5;
    _knobView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
    [_ringView addSubview:_knobView];
    return self;
}

- (UILabel *)makeDirBadge:(NSString *)text {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 34.0, 34.0)];
    lbl.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightBold];
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.textColor = [UIColor colorWithWhite:0.92 alpha:0.90];
    lbl.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    lbl.layer.cornerRadius = 10.0;
    lbl.clipsToBounds = YES;
    lbl.text = text;
    return lbl;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGPoint c = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    if (!_state.touch_active || _state.mode != KIDOCK_VPAD_ANALOG_STICK) {
        _ringView.center = c;
    }
    CGFloat rw = _ringView.bounds.size.width;
    CGFloat rh = _ringView.bounds.size.height;
    _upLbl.center    = CGPointMake(rw * 0.5, 22.0);
    _downLbl.center  = CGPointMake(rw * 0.5, rh - 22.0);
    _leftLbl.center  = CGPointMake(22.0, rh * 0.5);
    _rightLbl.center = CGPointMake(rw - 22.0, rh * 0.5);
    [self refreshVisuals];
}

- (void)refreshLabels {
    BOOL arrows = (_padKeyset == KIDOCK_VPAD_KEYS_ARROWS);
    _upLbl.text    = arrows ? @"^" : @"W";
    _downLbl.text  = arrows ? @"v" : @"S";
    _leftLbl.text  = arrows ? @"<" : @"A";
    _rightLbl.text = arrows ? @">" : @"D";
}

- (void)styleBadge:(UILabel *)lbl active:(BOOL)active {
    static UIColor *sActiveBg = nil;
    static UIColor *sIdleBg = nil;
    static UIColor *sIdleFg = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sActiveBg = [UIColor colorWithRed:0.16 green:0.52 blue:1.0 alpha:0.88];
        sIdleBg   = [UIColor colorWithWhite:1.0 alpha:0.10];
        sIdleFg   = [UIColor colorWithWhite:0.90 alpha:0.85];
    });
    lbl.backgroundColor = active ? sActiveBg : sIdleBg;
    lbl.textColor = active ? [UIColor whiteColor] : sIdleFg;
}

- (void)refreshVisuals {
    static UIColor *sKnobActive = nil;
    static UIColor *sKnobIdle = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sKnobActive = [UIColor colorWithRed:0.22 green:0.58 blue:1.0 alpha:0.75];
        sKnobIdle   = [UIColor colorWithWhite:0.94 alpha:0.32];
    });

    BOOL isStick = (_padMode == KIDOCK_VPAD_ANALOG_STICK);
    _knobView.hidden = !isStick;
    _ringView.layer.cornerRadius = isStick ? 66.0 : 28.0;

    uint32_t m = _state.held_dir_mask;
    if (!_visualsInitialized || m != _lastStyledDirMask) {
        _lastStyledDirMask = m;
        [self styleBadge:_upLbl    active:((m & KIDOCK_DIR_UP) != 0u)];
        [self styleBadge:_downLbl  active:((m & KIDOCK_DIR_DOWN) != 0u)];
        [self styleBadge:_leftLbl  active:((m & KIDOCK_DIR_LEFT) != 0u)];
        [self styleBadge:_rightLbl active:((m & KIDOCK_DIR_RIGHT) != 0u)];
    }

    BOOL touchActive = _state.touch_active ? YES : NO;
    if (isStick) {
        CGFloat maxOff = 40.0;
        CGFloat rcX = _ringView.bounds.size.width * 0.5;
        CGFloat rcY = _ringView.bounds.size.height * 0.5;
        _knobView.center = CGPointMake(rcX + (CGFloat)_state.knob_norm_x * maxOff,
                                       rcY + (CGFloat)_state.knob_norm_y * maxOff);
        if (!_visualsInitialized || touchActive != _lastStyledTouchActive) {
            _knobView.backgroundColor = touchActive ? sKnobActive : sKnobIdle;
        }
        if (touchActive) {
            CGFloat cx = fmin(fmax((CGFloat)_state.origin_x, 66.0), fmax(66.0, self.bounds.size.width - 66.0));
            CGFloat cy = fmin(fmax((CGFloat)_state.origin_y, 66.0), fmax(66.0, self.bounds.size.height - 66.0));
            _ringView.center = CGPointMake(cx, cy);
        } else {
            _ringView.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
        }
    }
    _lastStyledTouchActive = touchActive;
    _visualsInitialized = YES;
}

- (void)setPadMode:(kidock_vpad_mode_t)padMode {
    if (_padMode == padMode) return;
    [self.inputBridge resetVirtualPadState:&_state];
    _padMode = padMode;
    _state.mode = padMode;
    _visualsInitialized = NO;
    BOOL visible = (padMode != KIDOCK_VPAD_OFF);
    self.hidden = !visible;
    self.userInteractionEnabled = visible;
    [self refreshLabels];
    [self refreshVisuals];
}

- (void)setPadKeyset:(kidock_vpad_keyset_t)padKeyset {
    if (_padKeyset == padKeyset) return;
    [self.inputBridge resetVirtualPadState:&_state];
    _padKeyset = padKeyset;
    _state.keyset = padKeyset;
    _visualsInitialized = NO;
    [self refreshLabels];
    [self refreshVisuals];
}

- (void)cancelActiveTouch {
    [self.inputBridge resetVirtualPadState:&_state];
    _visualsInitialized = NO;
    [self refreshVisuals];
}

- (void)dispatchTouches:(NSSet<UITouch *> *)touches phase:(UITouchPhase)phase {
    KiDockInputBridge *bridge = self.inputBridge;
    if (!bridge || _padMode == KIDOCK_VPAD_OFF) return;
    if (phase == UITouchPhaseBegan && self.onPadTouchBegan) {
        self.onPadTouchBegan();
    }
    CGPoint center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    kidock_touch_phase_t tp = vc_ui_phase(phase);
    for (UITouch *t in touches) {
        CGPoint pt = [t locationInView:self];
        uint64_t tid = (uint64_t)(uintptr_t)(__bridge const void *)t;
        [bridge dispatchVirtualPadState:&_state touchID:tid phase:tp localPoint:pt padCenter:center];
    }
    [self refreshVisuals];
}

- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { (void)e; [self dispatchTouches:t phase:UITouchPhaseBegan]; }
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { (void)e; [self dispatchTouches:t phase:UITouchPhaseMoved]; }
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { (void)e; [self dispatchTouches:t phase:UITouchPhaseEnded]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { (void)e; [self dispatchTouches:t phase:UITouchPhaseCancelled]; }

@end

/* --- KiDockEdgeModifierRailView (Shift / Opt / Cmd / Esc / LMB / MMB / RMB) --- */

@interface KiDockEdgeModifierRailView : UIView
@property (nonatomic, weak, nullable) KiDockInputBridge *inputBridge;
@property (nonatomic, copy, nullable) BOOL (^isOtherControlActive)(void);
- (void)notifyOtherHandUsed;
- (void)cancelAllItems;
@end

@implementation KiDockEdgeModifierRailView {
    kidock_edge_rail_state_t _state;
    NSArray<UILabel *> *_itemLabels;
    NSMapTable<UITouch *, NSNumber *> *_touchToItem;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor colorWithRed:0.07 green:0.08 blue:0.12 alpha:0.68];
    self.layer.cornerRadius = 14.0;
    self.layer.borderWidth = 0.75;
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    self.multipleTouchEnabled = YES;
    self.exclusiveTouch = NO;
    self.hidden = YES;
    self.userInteractionEnabled = NO;

    kidock_edge_rail_init(&_state);
    _touchToItem = [NSMapTable weakToStrongObjectsMapTable];

    NSArray<NSString *> *titles = @[@"Shift", @"Opt", @"Cmd", @"Esc", @"LMB", @"MMB", @"RMB"];
    NSMutableArray<UILabel *> *labels = [NSMutableArray arrayWithCapacity:titles.count];
    for (NSUInteger i = 0u; i < titles.count; i++) {
        UILabel *lbl = [[UILabel alloc] init];
        lbl.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightSemibold];
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.textColor = [UIColor colorWithWhite:0.93 alpha:1.0];
        lbl.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        lbl.layer.cornerRadius = 8.0;
        lbl.layer.borderWidth = 1.0;
        lbl.layer.borderColor = [UIColor clearColor].CGColor;
        lbl.clipsToBounds = YES;
        lbl.text = titles[i];
        lbl.userInteractionEnabled = NO;
        [self addSubview:lbl];
        [labels addObject:lbl];
    }
    _itemLabels = [labels copy];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat padX = 6.0;
    CGFloat itemW = fmax(36.0, w - padX * 2.0);
    CGFloat itemH = 34.0;
    CGFloat gap = 5.0;
    CGFloat y = 6.0;
    for (NSUInteger i = 0u; i < _itemLabels.count; i++) {
        if (i == 4u) y += 6.0; /* Visual break between modifiers/Esc and mouse buttons. */
        _itemLabels[i].frame = CGRectMake(padX, y, itemW, itemH);
        y += itemH + gap;
    }
}

- (CGSize)intrinsicContentSize {
    return CGSizeMake(56.0, 6.0 + 7.0 * 34.0 + 6.0 * 5.0 + 6.0 + 6.0);
}

- (void)refreshItemStyles {
    static UIColor *sHeldBg = nil;
    static UIColor *sHeldBorder = nil;
    static UIColor *sLockedBg = nil;
    static UIColor *sLockedBorder = nil;
    static UIColor *sIdleBg = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sHeldBg       = [UIColor colorWithRed:0.18 green:0.55 blue:1.0 alpha:0.90];
        sHeldBorder   = [UIColor colorWithWhite:1.0 alpha:0.80];
        sLockedBg     = [UIColor colorWithRed:0.12 green:0.62 blue:0.78 alpha:0.88];
        sLockedBorder = [UIColor colorWithRed:0.55 green:0.92 blue:1.0 alpha:0.95];
        sIdleBg       = [UIColor colorWithWhite:1.0 alpha:0.10];
    });
    for (int i = 0; i < (int)KIDOCK_RAIL_ITEM_COUNT && i < (int)_itemLabels.count; i++) {
        UILabel *lbl = _itemLabels[(NSUInteger)i];
        BOOL held = _state.items[i].held ? YES : NO;
        BOOL locked = _state.items[i].locked ? YES : NO;
        if (held) {
            lbl.backgroundColor = sHeldBg;
            lbl.layer.borderColor = sHeldBorder.CGColor;
        } else if (locked) {
            lbl.backgroundColor = sLockedBg;
            lbl.layer.borderColor = sLockedBorder.CGColor;
        } else {
            lbl.backgroundColor = sIdleBg;
            lbl.layer.borderColor = [UIColor clearColor].CGColor;
        }
    }
}

- (NSInteger)itemIndexAtPoint:(CGPoint)pt {
    for (NSUInteger i = 0u; i < _itemLabels.count; i++) {
        if (CGRectContainsPoint(CGRectInset(_itemLabels[i].frame, -4.0, -3.0), pt)) {
            return (NSInteger)i;
        }
    }
    return -1;
}

- (void)notifyOtherHandUsed {
    kidock_edge_rail_notify_other_hand_used(&_state);
}

- (void)cancelAllItems {
    [_touchToItem removeAllObjects];
    [self.inputBridge resetEdgeRailState:&_state];
    [self refreshItemStyles];
}

- (void)dispatchTouches:(NSSet<UITouch *> *)touches phase:(UITouchPhase)phase {
    if (phase == UITouchPhaseMoved) return; /* Rail items are press/release only; zero 120Hz churn. */
    KiDockInputBridge *bridge = self.inputBridge;
    if (!bridge) return;
    kidock_touch_phase_t tp = vc_ui_phase(phase);
    BOOL anyChanged = NO;
    for (UITouch *t in touches) {
        uint64_t tid = (uint64_t)(uintptr_t)(__bridge const void *)t;
        if (phase == UITouchPhaseBegan) {
            NSInteger idx = [self itemIndexAtPoint:[t locationInView:self]];
            if (idx < 0 || idx >= (NSInteger)KIDOCK_RAIL_ITEM_COUNT) continue;
            [_touchToItem setObject:@(idx) forKey:t];
            [bridge dispatchEdgeRailState:&_state item:(kidock_rail_item_t)idx touchID:tid phase:tp];
            if (self.isOtherControlActive && self.isOtherControlActive()) {
                kidock_edge_rail_notify_other_hand_used(&_state);
            }
            anyChanged = YES;
        } else {
            NSNumber *num = [_touchToItem objectForKey:t];
            if (!num) continue;
            kidock_rail_item_t item = (kidock_rail_item_t)num.integerValue;
            [bridge dispatchEdgeRailState:&_state item:item touchID:tid phase:tp];
            if (phase == UITouchPhaseEnded || phase == UITouchPhaseCancelled) {
                [_touchToItem removeObjectForKey:t];
            }
            anyChanged = YES;
        }
    }
    if (anyChanged) [self refreshItemStyles];
}

- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { (void)e; [self dispatchTouches:t phase:UITouchPhaseBegan]; }
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { (void)t; (void)e; }
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { (void)e; [self dispatchTouches:t phase:UITouchPhaseEnded]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { (void)e; [self dispatchTouches:t phase:UITouchPhaseCancelled]; }

@end

/* --- KiDockVirtualControlsOverlayView --- */

@implementation KiDockVirtualControlsOverlayView {
    KiDockFloatingCursorView *_cursorView;
    KiDockVirtualPadView *_padView;
    KiDockEdgeModifierRailView *_railView;
}

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithFrame:frame inputBridge:nil];
}

- (instancetype)initWithFrame:(CGRect)frame inputBridge:(nullable KiDockInputBridge *)bridge {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _inputBridge = bridge;
    self.backgroundColor = [UIColor clearColor];
    self.multipleTouchEnabled = YES;
    self.userInteractionEnabled = YES;

    _cursorView = [[KiDockFloatingCursorView alloc] initWithFrame:CGRectZero];
    [self addSubview:_cursorView];

    _padView = [[KiDockVirtualPadView alloc] initWithFrame:CGRectMake(0.0, 0.0, 176.0, 176.0)];
    _padView.inputBridge = bridge;
    [self addSubview:_padView];

    _railView = [[KiDockEdgeModifierRailView alloc] initWithFrame:CGRectZero];
    _railView.inputBridge = bridge;
    [self addSubview:_railView];

    __weak KiDockEdgeModifierRailView *weakRail = _railView;
    __weak KiDockVirtualPadView *weakPad = _padView;
    _padView.onPadTouchBegan = ^{
        [weakRail notifyOtherHandUsed];
    };
    _railView.isOtherControlActive = ^BOOL {
        return weakPad.isPadTouchActive;
    };
    return self;
}

- (void)setInputBridge:(nullable KiDockInputBridge *)inputBridge {
    _inputBridge = inputBridge;
    _padView.inputBridge = inputBridge;
    _railView.inputBridge = inputBridge;
}

- (void)setPadMode:(kidock_vpad_mode_t)padMode {
    _padMode = padMode;
    _padView.padMode = padMode;
    [self setNeedsLayout];
}

- (void)setPadKeyset:(kidock_vpad_keyset_t)padKeyset {
    _padKeyset = padKeyset;
    _padView.padKeyset = padKeyset;
}

- (void)setEdgeRailEnabled:(BOOL)edgeRailEnabled {
    if (_edgeRailEnabled == edgeRailEnabled) return;
    _edgeRailEnabled = edgeRailEnabled;
    if (!edgeRailEnabled) {
        [_railView cancelAllItems];
    }
    _railView.hidden = !edgeRailEnabled;
    _railView.userInteractionEnabled = edgeRailEnabled;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect safe = self.safeAreaLayoutGuide.layoutFrame;
    if (safe.size.width < 1.0 || safe.size.height < 1.0) safe = self.bounds;

    CGFloat padSz = 176.0;
    _padView.frame = CGRectMake(CGRectGetMinX(safe) + 14.0,
                                CGRectGetMaxY(safe) - padSz - 16.0,
                                padSz, padSz);

    CGSize railSz = _railView.intrinsicContentSize;
    CGFloat railY = CGRectGetMidY(safe) - railSz.height * 0.5;
    if (railY < CGRectGetMinY(safe) + 40.0) railY = CGRectGetMinY(safe) + 40.0;
    _railView.frame = CGRectMake(CGRectGetMaxX(safe) - railSz.width - 10.0,
                                 railY, railSz.width, railSz.height);
}

/* Pass empty-space touches straight through to the underlying guest viewport surface. */
- (nullable UIView *)hitTest:(CGPoint)point withEvent:(nullable UIEvent *)event {
    if (!_railView.hidden && _railView.userInteractionEnabled) {
        CGPoint rp = [self convertPoint:point toView:_railView];
        if ([_railView pointInside:rp withEvent:event]) return _railView;
    }
    if (!_padView.hidden && _padView.userInteractionEnabled) {
        CGPoint pp = [self convertPoint:point toView:_padView];
        if ([_padView pointInside:pp withEvent:event]) return _padView;
    }
    return nil;
}

- (void)updateFloatingCursorVisible:(BOOL)visible atPoint:(CGPoint)overlayPoint {
    [_cursorView setCursorVisible:visible atPoint:overlayPoint];
}

- (void)notifyOtherHandCanvasInteraction {
    [_railView notifyOtherHandUsed];
}

- (void)cancelAllActiveControls {
    [_padView cancelActiveTouch];
    [_railView cancelAllItems];
    [_cursorView setCursorVisible:NO atPoint:CGPointZero];
}

@end

#endif /* TARGET_OS_IPHONE */
