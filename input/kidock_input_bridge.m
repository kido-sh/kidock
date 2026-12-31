/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * UIKit + GameController input bridge implementation.
 */
#import "kidock_input_bridge.h"

#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <pthread.h>

/* Custom gesture recognizer explicitly opting into UIEventButtonMaskSecondary
 * on iPadOS for zero-delay right-click and continuous right-drag in Free Pointer mode. */
@interface KiDockSecondaryButtonGestureRecognizer : UIGestureRecognizer
@property (nonatomic, readonly, nullable) UITouch *trackedTouch;
@property (nonatomic, readonly) CGPoint lastViewLocation;
@property (nonatomic, readonly) UIKeyModifierFlags lastModifierFlags;
@end

@implementation KiDockSecondaryButtonGestureRecognizer {
    UITouch *_trackedTouch;
    CGPoint _lastViewLocation;
    UIKeyModifierFlags _lastModifierFlags;
}

@synthesize trackedTouch = _trackedTouch;
@synthesize lastViewLocation = _lastViewLocation;
@synthesize lastModifierFlags = _lastModifierFlags;

- (BOOL)shouldReceiveEvent:(UIEvent *)event {
    if (!event) return NO;
    if (self.state == UIGestureRecognizerStateBegan ||
        self.state == UIGestureRecognizerStateChanged) {
        return YES;
    }
    return (event.type == UIEventTypeTouches &&
            (event.buttonMask & UIEventButtonMaskSecondary) != 0);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (_trackedTouch != nil || (event.buttonMask & UIEventButtonMaskSecondary) == 0) {
        return;
    }
    for (UITouch *t in touches) {
        if (t.type == UITouchTypeIndirectPointer) {
            _trackedTouch = t;
            _lastViewLocation = [t locationInView:self.view];
            _lastModifierFlags = event.modifierFlags;
            self.state = UIGestureRecognizerStateBegan;
            return;
        }
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    if (_trackedTouch && [touches containsObject:_trackedTouch]) {
        _lastViewLocation = [_trackedTouch locationInView:self.view];
        _lastModifierFlags = event.modifierFlags;
        self.state = UIGestureRecognizerStateChanged;
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    if (_trackedTouch && [touches containsObject:_trackedTouch]) {
        _lastViewLocation = [_trackedTouch locationInView:self.view];
        _lastModifierFlags = event.modifierFlags;
        self.state = UIGestureRecognizerStateEnded;
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    if (_trackedTouch && [touches containsObject:_trackedTouch]) {
        _lastViewLocation = [_trackedTouch locationInView:self.view];
        _lastModifierFlags = event.modifierFlags;
        self.state = UIGestureRecognizerStateCancelled;
    }
}

- (void)reset {
    [super reset];
    _trackedTouch = nil;
}

@end

/* Arbitrates singleton [GCMouse current] callback ownership across multi-window scenes. */
static __weak KiDockInputBridge *gActiveGCMouseOwner = nil;

/* Thread-safe CoreGraphics pointer-lock and cursor-warp callback bridge. */
static pthread_mutex_t gPointerControlLock = PTHREAD_MUTEX_INITIALIZER;
static __weak KiDockInputBridge *gActivePointerControlBridge = nil;

typedef void (*kidock_cg_mouse_assoc_cb)(bool connected, void *context);
typedef void (*kidock_cg_mouse_warp_cb)(CGPoint cursorPos, void *context);
typedef void (*kidock_cg_set_ptr_ctrl_fn)(kidock_cg_mouse_assoc_cb assocCb,
                                          kidock_cg_mouse_warp_cb warpCb,
                                          void *context);
typedef void (*kidock_cg_set_mouse_assoc_fn)(bool associated);

static void kidock_cg_register_pointer_callbacks(kidock_cg_mouse_assoc_cb assocCb,
                                                 kidock_cg_mouse_warp_cb warpCb,
                                                 void *context) {
    void *sym = dlsym(RTLD_DEFAULT, "KidoCGSetPointerControlCallbacks");
    if (!sym) return;
    kidock_cg_set_ptr_ctrl_fn fn = NULL;
    memcpy(&fn, &sym, sizeof(fn));
    if (fn) fn(assocCb, warpCb, context);
}

static void kidock_cg_sync_mouse_associated(bool associated) {
    void *sym = dlsym(RTLD_DEFAULT, "KidoCGSetMouseAssociated");
    if (!sym) return;
    kidock_cg_set_mouse_assoc_fn fn = NULL;
    memcpy(&fn, &sym, sizeof(fn));
    if (fn) fn(associated);
}

static void kidock_cg_on_mouse_association(bool connected, void *context) {
    (void)context;
    pthread_mutex_lock(&gPointerControlLock);
    KiDockInputBridge *bridge = gActivePointerControlBridge;
    pthread_mutex_unlock(&gPointerControlLock);
    if (!bridge) return;
    BOOL wantLock = connected ? NO : YES;
    if ([NSThread isMainThread]) {
        [bridge setGuestPointerLockRequested:wantLock];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [bridge setGuestPointerLockRequested:wantLock];
        });
    }
}

static void kidock_cg_on_mouse_warp(CGPoint cursorPos, void *context) {
    (void)context;
    pthread_mutex_lock(&gPointerControlLock);
    KiDockInputBridge *bridge = gActivePointerControlBridge;
    pthread_mutex_unlock(&gPointerControlLock);
    if (!bridge) return;
    if ([NSThread isMainThread]) {
        [bridge warpCursorToCGPoint:cursorPos];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [bridge warpCursorToCGPoint:cursorPos];
        });
    }
}

static void kidock_sync_appkit_warped_cursor(double appkit_x, double appkit_y) {
    Class cls = NSClassFromString(@"KidoAppKitHost");
    SEL sel = NSSelectorFromString(@"syncWarpedCursorLocation:");
    if (cls && [cls respondsToSelector:sel]) {
        ((void (*)(id, SEL, CGPoint))objc_msgSend)(cls, sel, CGPointMake((CGFloat)appkit_x, (CGFloat)appkit_y));
    }
}

static uint32_t ui_button_mask_to_kidock(UIEventButtonMask mask) {
    uint32_t out = 0u;
    if ((mask & UIEventButtonMaskPrimary) != 0)    out |= KIDOCK_BTN_LEFT;
    if ((mask & UIEventButtonMaskSecondary) != 0)  out |= KIDOCK_BTN_RIGHT;
    if ((mask & (UIEventButtonMask)(1 << 2)) != 0) out |= KIDOCK_BTN_MIDDLE;
    if ((mask & (UIEventButtonMask)(1 << 3)) != 0) out |= KIDOCK_BTN_EXTRA1;
    if ((mask & (UIEventButtonMask)(1 << 4)) != 0) out |= KIDOCK_BTN_EXTRA2;
    return out;
}

static uint32_t ui_key_modifiers_to_kidock(UIKeyModifierFlags flags) {
    uint32_t out = 0u;
    if ((flags & UIKeyModifierAlphaShift) != 0) out |= KIDOCK_MOD_CAPS_LOCK;
    if ((flags & UIKeyModifierShift) != 0)      out |= KIDOCK_MOD_SHIFT;
    if ((flags & UIKeyModifierControl) != 0)    out |= KIDOCK_MOD_CONTROL;
    if ((flags & UIKeyModifierAlternate) != 0)  out |= KIDOCK_MOD_OPTION;
    if ((flags & UIKeyModifierCommand) != 0)    out |= KIDOCK_MOD_COMMAND;
    return out;
}

static kidock_indirect_state_t ui_touch_phase_to_state(UITouchPhase phase) {
    switch (phase) {
        case UITouchPhaseBegan:      return KIDOCK_INDIRECT_BEGAN;
        case UITouchPhaseMoved:      return KIDOCK_INDIRECT_MOVED;
        case UITouchPhaseStationary: return KIDOCK_INDIRECT_STATIONARY;
        case UITouchPhaseEnded:      return KIDOCK_INDIRECT_ENDED;
        case UITouchPhaseCancelled:
        default:                     return KIDOCK_INDIRECT_CANCELLED;
    }
}

static kidock_gesture_phase_t ui_gesture_state_to_phase(UIGestureRecognizerState st) {
    switch (st) {
        case UIGestureRecognizerStateBegan:     return KIDOCK_GESTURE_BEGAN;
        case UIGestureRecognizerStateChanged:   return KIDOCK_GESTURE_CHANGED;
        case UIGestureRecognizerStateEnded:     return KIDOCK_GESTURE_ENDED;
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:    return KIDOCK_GESTURE_CANCELLED;
        default:                                return KIDOCK_GESTURE_NONE;
    }
}

static double probe_touch_roll_angle(UITouch *touch) {
    SEL sel = @selector(rollAngle);
    if (!touch || ![touch respondsToSelector:sel]) return 0.0;
    return (double)((CGFloat (*)(id, SEL))objc_msgSend)(touch, sel);
}

static void read_pencil_hover_angles(UIHoverGestureRecognizer *gr, UIView *view,
                                     double *out_alt, double *out_az) {
    if (out_alt) *out_alt = 1.5707963267948966;
    if (out_az) *out_az = 0.0;
    if (!gr || !view) return;
    SEL altSel = @selector(altitudeAngle);
    SEL azSel = @selector(azimuthAngleInView:);
    if ([gr respondsToSelector:altSel] && [gr respondsToSelector:azSel]) {
        if (out_alt) *out_alt = (double)((CGFloat (*)(id, SEL))objc_msgSend)(gr, altSel);
        if (out_az) *out_az = (double)((CGFloat (*)(id, SEL, id))objc_msgSend)(gr, azSel, view);
    }
}

static inline CGPoint view_local_point(CGPoint pt, UIView *v) {
    CGRect b = v.bounds;
    return CGPointMake(pt.x - b.origin.x, pt.y - b.origin.y);
}

static kidock_touch_phase_t ui_touch_phase_to_touch_phase(UITouchPhase phase) {
    switch (phase) {
        case UITouchPhaseBegan:     return KIDOCK_TOUCH_PHASE_BEGAN;
        case UITouchPhaseMoved:
        case UITouchPhaseStationary:return KIDOCK_TOUCH_PHASE_MOVED;
        case UITouchPhaseEnded:     return KIDOCK_TOUCH_PHASE_ENDED;
        case UITouchPhaseCancelled:
        default:                    return KIDOCK_TOUCH_PHASE_CANCELLED;
    }
}

@implementation KiDockInputBridge {
    kidock_input_core_t _core;
    kidock_touch_state_t _touch;
    NSTimer *_touchTickTimer;
    BOOL _lastCursorVisible;
    CGPoint _lastCursorUI;
    BOOL _userPointerLockRequested;
    BOOL _guestPointerLockRequested;

    __weak UIView *_surfaceView;
    __weak UITouch *_ownedSecondaryTouch;

    UIHoverGestureRecognizer *_pointerHoverGR;
    UIHoverGestureRecognizer *_pencilHoverGR;
    KiDockSecondaryButtonGestureRecognizer *_secondaryClickGR;
    UIPanGestureRecognizer *_discreteScrollGR;
    UIPanGestureRecognizer *_continuousScrollGR;
    UIPinchGestureRecognizer *_pinchGR;
    CGPoint _lastDiscreteScroll;
    CGPoint _lastContinuousScroll;

    GCMouse *_activeMouse;
    BOOL _gcBoundLocked;
    NSMutableArray<GCControllerButtonInput *> *_boundAuxButtons;
    uint32_t _gcButtonMask;
    uint32_t _gcFreeButtonMask;
    NSMutableArray<id> *_observers;
}

- (instancetype)init {
    return [self initWithEventHandler:nil];
}

- (instancetype)initWithEventHandler:(nullable KiDockInputEventBlock)handler {
    self = [super init];
    if (!self) return nil;
    _eventHandler = [handler copy];
    _relativePointerSensitivity = 1.0;
    _scrollSensitivity = 1.0;
    _naturalScrolling = YES;
    _enableDirectTouchFallback = YES;
    _touchMode = KIDOCK_TOUCH_MODE_TRACKPAD;
    _twoFingerDragAction = KIDOCK_2F_DRAG_RIGHT;
    _pinchAction = KIDOCK_PINCH_MAGNIFY;
    _twistAction = KIDOCK_TWIST_KEYS_QE;
    _mouseButtonOverride = KIDOCK_BTN_OVERRIDE_NONE;
    _observers = [[NSMutableArray alloc] init];
    _boundAuxButtons = [[NSMutableArray alloc] init];
    kidock_input_core_init(&_core, 1280.0, 800.0);
    kidock_touch_config_t tcfg;
    kidock_touch_config_default(&tcfg);
    kidock_touch_init(&_touch, &tcfg);
    return self;
}

- (void)syncTouchConfigToCore {
    kidock_touch_config_t tcfg;
    tcfg.mode = _touchMode;
    tcfg.two_finger_drag_action = _twoFingerDragAction;
    tcfg.pinch_action = _pinchAction;
    tcfg.twist_action = _twistAction;
    tcfg.button_override = _mouseButtonOverride;
    tcfg.pointer_sensitivity = _relativePointerSensitivity;
    tcfg.scroll_sensitivity = _scrollSensitivity;
    tcfg.natural_scrolling = _naturalScrolling ? true : false;

    kidock_input_event_t evs[KIDOCK_TOUCH_MAX_OUT];
    size_t n = kidock_touch_apply_config(&_touch, &_core, &tcfg, CACurrentMediaTime(), evs, KIDOCK_TOUCH_MAX_OUT);
    [self emitEvents:evs count:n];
    [self updateTouchTickTimer];
    [self publishFloatingCursorIfChanged];
}

- (void)applyTouchConfiguration:(const kidock_touch_config_t *)config
              enableDirectTouch:(BOOL)enableDirectTouch {
    if (!config) return;
    BOOL disablingDirect = (_enableDirectTouchFallback && !enableDirectTouch);
    _enableDirectTouchFallback = enableDirectTouch;
    _touchMode = config->mode;
    _twoFingerDragAction = config->two_finger_drag_action;
    _pinchAction = config->pinch_action;
    _twistAction = config->twist_action;
    _mouseButtonOverride = config->button_override;
    _relativePointerSensitivity = kidock_clamp_pointer_sensitivity(config->pointer_sensitivity);
    _scrollSensitivity = kidock_clamp_scroll_sensitivity(config->scroll_sensitivity);
    _naturalScrolling = config->natural_scrolling ? YES : NO;
    if (disablingDirect) {
        [self cancelActiveDirectTouchAtTime:CACurrentMediaTime()];
    }
    [self syncTouchConfigToCore];
}

- (void)setEnableDirectTouchFallback:(BOOL)enable {
    if (_enableDirectTouchFallback == enable) return;
    BOOL disabling = (_enableDirectTouchFallback && !enable);
    _enableDirectTouchFallback = enable;
    if (disabling) {
        [self cancelActiveDirectTouchAtTime:CACurrentMediaTime()];
    }
}

- (void)setRelativePointerSensitivity:(double)sens {
    double clean = kidock_clamp_pointer_sensitivity(sens);
    if (fabs(_relativePointerSensitivity - clean) < 1e-6) return;
    _relativePointerSensitivity = clean;
    [self syncTouchConfigToCore];
}

- (void)setScrollSensitivity:(double)sens {
    double clean = kidock_clamp_scroll_sensitivity(sens);
    if (fabs(_scrollSensitivity - clean) < 1e-6) return;
    _scrollSensitivity = clean;
    [self syncTouchConfigToCore];
}

- (void)setNaturalScrolling:(BOOL)natural {
    if (_naturalScrolling == natural) return;
    _naturalScrolling = natural;
    [self syncTouchConfigToCore];
}

- (void)setTouchMode:(kidock_touch_mode_t)mode {
    if (_touchMode == mode) return;
    _touchMode = mode;
    [self syncTouchConfigToCore];
}

- (void)setTwoFingerDragAction:(kidock_two_finger_drag_action_t)action {
    if (_twoFingerDragAction == action) return;
    _twoFingerDragAction = action;
    [self syncTouchConfigToCore];
}

- (void)setPinchAction:(kidock_pinch_action_t)action {
    if (_pinchAction == action) return;
    _pinchAction = action;
    [self syncTouchConfigToCore];
}

- (void)setTwistAction:(kidock_twist_action_t)action {
    if (_twistAction == action) return;
    _twistAction = action;
    [self syncTouchConfigToCore];
}

- (void)setMouseButtonOverride:(kidock_mouse_button_override_t)ov {
    if (_mouseButtonOverride == ov) return;
    _mouseButtonOverride = ov;
    [self syncTouchConfigToCore];
}

- (void)publishFloatingCursorIfChanged {
    double ux = 0.0, uy = 0.0;
    BOOL vis = kidock_touch_get_floating_cursor(&_touch, &_core, &ux, &uy) ? YES : NO;
    CGPoint pt = CGPointMake((CGFloat)ux, (CGFloat)uy);
    if (vis != _lastCursorVisible ||
        (vis && (fabs((double)(pt.x - _lastCursorUI.x)) > 0.25 ||
                 fabs((double)(pt.y - _lastCursorUI.y)) > 0.25))) {
        _lastCursorVisible = vis;
        _lastCursorUI = pt;
        KiDockFloatingCursorBlock cb = self.onFloatingCursorChanged;
        if (cb) cb(vis, pt);
    }
}

- (void)stopTouchTickTimer {
    if (_touchTickTimer) {
        [_touchTickTimer invalidate];
        _touchTickTimer = nil;
    }
}

- (void)updateTouchTickTimer {
    if (kidock_touch_needs_timer_tick(&_touch)) {
        if (!_touchTickTimer) {
            __weak KiDockInputBridge *weakSelf = self;
            _touchTickTimer = [NSTimer scheduledTimerWithTimeInterval:0.04
                                                              repeats:YES
                                                                block:^(NSTimer * _Nonnull t) {
                KiDockInputBridge *ss = weakSelf;
                if (!ss) { [t invalidate]; return; }
                kidock_input_event_t evs[KIDOCK_TOUCH_MAX_OUT];
                bool haptic = false;
                size_t n = kidock_touch_tick(&ss->_touch, &ss->_core, CACurrentMediaTime(),
                                             evs, KIDOCK_TOUCH_MAX_OUT, &haptic);
                if (n > 0u) [ss emitEvents:evs count:n];
                if (haptic && ss.onTouchHapticRequested) ss.onTouchHapticRequested();
                [ss publishFloatingCursorIfChanged];
                if (!kidock_touch_needs_timer_tick(&ss->_touch)) {
                    [ss stopTouchTickTimer];
                }
            }];
        }
    } else {
        [self stopTouchTickTimer];
    }
}

- (BOOL)pointerLockRequested { return _core.pointer_lock.requested ? YES : NO; }
- (BOOL)pointerLockEffective { return kidock_pointer_lock_is_effective(&_core.pointer_lock) ? YES : NO; }

- (BOOL)shouldSuppressUIKitPointer {
    return (kidock_pointer_lock_is_effective(&_core.pointer_lock) &&
            _activeMouse != nil && _gcBoundLocked) ? YES : NO;
}

- (void)emitEvents:(const kidock_input_event_t *)events count:(size_t)count {
    KiDockInputEventBlock handler = self.eventHandler;
    if (!handler || !events) return;
    for (size_t i = 0u; i < count; i++) handler(&events[i]);
}

- (void)notifyPointerLockChanged {
    id<KiDockInputBridgeDelegate> del = self.delegate;
    if ([del respondsToSelector:@selector(kidockInputBridgeDidChangePointerLockRequested:effective:)]) {
        [del kidockInputBridgeDidChangePointerLockRequested:self.pointerLockRequested
                                                  effective:self.pointerLockEffective];
    }
}

- (void)updateSurfaceSize:(CGSize)size {
    if (size.width >= 1.0 && size.height >= 1.0) {
        kidock_input_core_set_view_size(&_core, (double)size.width, (double)size.height);
    }
    UIView *v = _surfaceView;
    UIScreen *scr = v.window.windowScene.screen ?: v.window.screen;
    if (scr && scr.scale > 0.0) {
        kidock_input_core_set_display_scale(&_core, (double)scr.scale);
    }
}

- (void)observeNotification:(NSNotificationName)name usingBlock:(void (^)(NSNotification *))block {
    id tok = [[NSNotificationCenter defaultCenter] addObserverForName:name
                                                               object:nil
                                                                queue:[NSOperationQueue mainQueue]
                                                           usingBlock:block];
    if (tok) [_observers addObject:tok];
}

- (UIPanGestureRecognizer *)makeScrollRecognizerForMask:(UIScrollTypeMask)mask action:(SEL)action {
    UIPanGestureRecognizer *gr = [[UIPanGestureRecognizer alloc] initWithTarget:self action:action];
    gr.allowedScrollTypesMask = mask;
    gr.minimumNumberOfTouches = 0;
    gr.maximumNumberOfTouches = 0;
    gr.cancelsTouchesInView = NO;
    gr.delaysTouchesBegan = NO;
    gr.delaysTouchesEnded = NO;
    gr.delegate = self;
    return gr;
}

- (void)handleSceneInactive {
    bool changed = kidock_pointer_lock_set_app_active(&_core.pointer_lock, false);
    [self releaseAllHeldInputs];
    [self unbindGCMouse];
    if (changed) [self notifyPointerLockChanged];
}

- (void)handleSceneActive:(nullable UIScene *)scene {
    bool changed = kidock_pointer_lock_set_app_active(&_core.pointer_lock, true);
    [self syncScenePointerLockState:scene];
    [self refreshGCMouseBinding];
    if (changed) [self notifyPointerLockChanged];
}

- (void)attachToView:(UIView *)surfaceView {
    [self detach];
    if (!surfaceView) return;

    _surfaceView = surfaceView;
    [self updateSurfaceSize:surfaceView.bounds.size];

    /* Dedicated recognizers isolate mouse/trackpad hover from Apple Pencil hover cleanly. */
    _pointerHoverGR = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(onPointerHover:)];
    _pointerHoverGR.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];

    _pencilHoverGR = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(onPencilHover:)];
    _pencilHoverGR.allowedTouchTypes = @[@(UITouchTypePencil)];

    _secondaryClickGR = [[KiDockSecondaryButtonGestureRecognizer alloc] initWithTarget:self
                                                                                action:@selector(onSecondaryClick:)];
    _secondaryClickGR.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];
    _secondaryClickGR.cancelsTouchesInView = NO;
    _secondaryClickGR.delaysTouchesBegan = NO;
    _secondaryClickGR.delaysTouchesEnded = NO;
    _secondaryClickGR.delegate = self;

    _discreteScrollGR = [self makeScrollRecognizerForMask:UIScrollTypeMaskDiscrete action:@selector(onDiscreteScroll:)];
    _continuousScrollGR = [self makeScrollRecognizerForMask:UIScrollTypeMaskContinuous action:@selector(onContinuousScroll:)];
    _pinchGR = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(onPinch:)];
    _pinchGR.cancelsTouchesInView = NO;
    _pinchGR.delaysTouchesBegan = NO;
    _pinchGR.delaysTouchesEnded = NO;
    _pinchGR.delegate = self;

    [surfaceView addGestureRecognizer:_pointerHoverGR];
    [surfaceView addGestureRecognizer:_pencilHoverGR];
    [surfaceView addGestureRecognizer:_secondaryClickGR];
    [surfaceView addGestureRecognizer:_discreteScrollGR];
    [surfaceView addGestureRecognizer:_continuousScrollGR];
    [surfaceView addGestureRecognizer:_pinchGR];

    __weak KiDockInputBridge *weakSelf = self;
    [self observeNotification:UIApplicationWillResignActiveNotification usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf handleSceneInactive];
    }];
    [self observeNotification:UIApplicationDidBecomeActiveNotification usingBlock:^(NSNotification *note) {
        (void)note;
        KiDockInputBridge *ss = weakSelf;
        if (!ss) return;
        UIWindowScene *ws = ss->_surfaceView.window.windowScene;
        if (!ws || ws.activationState == UISceneActivationStateForegroundActive) {
            [ss handleSceneActive:ws];
        }
    }];
    [self observeNotification:UISceneWillDeactivateNotification usingBlock:^(NSNotification *note) {
        KiDockInputBridge *ss = weakSelf;
        if (!ss) return;
        UIScene *myScene = ss->_surfaceView.window.windowScene;
        if (myScene && note.object == myScene) [ss handleSceneInactive];
    }];
    [self observeNotification:UISceneDidDisconnectNotification usingBlock:^(NSNotification *note) {
        KiDockInputBridge *ss = weakSelf;
        if (!ss) return;
        UIScene *myScene = ss->_surfaceView.window.windowScene;
        if (myScene && note.object == myScene) [ss handleSceneInactive];
    }];
    [self observeNotification:UISceneDidActivateNotification usingBlock:^(NSNotification *note) {
        KiDockInputBridge *ss = weakSelf;
        if (!ss) return;
        UIScene *myScene = ss->_surfaceView.window.windowScene;
        if (myScene && note.object == myScene) [ss handleSceneActive:myScene];
    }];
    [self observeNotification:UIPointerLockStateDidChangeNotification usingBlock:^(NSNotification *note) {
        KiDockInputBridge *ss = weakSelf;
        if (!ss) return;
        UIScene *noteScene = note.userInfo[UIPointerLockStateSceneUserInfoKey];
        UIScene *myScene = ss->_surfaceView.window.windowScene;
        if (noteScene && myScene && noteScene != myScene) return;
        [ss syncScenePointerLockState:(noteScene ?: myScene)];
    }];
    [self observeNotification:GCMouseDidConnectNotification usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf refreshGCMouseBinding];
    }];
    [self observeNotification:GCMouseDidDisconnectNotification usingBlock:^(NSNotification *note) {
        KiDockInputBridge *ss = weakSelf;
        if (!ss) return;
        GCMouse *disc = [note.object isKindOfClass:[GCMouse class]] ? (GCMouse *)note.object : nil;
        if (disc && disc == ss->_activeMouse) [ss unbindGCMouse];
        else if (!disc || [GCMouse current] != ss->_activeMouse) [ss releaseGCButtons];
        [ss refreshGCMouseBinding];
    }];
    [self observeNotification:GCMouseDidBecomeCurrentNotification usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf refreshGCMouseBinding];
    }];
    [self observeNotification:GCKeyboardDidDisconnectNotification usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf releasePhysicalHeldKeys];
    }];

    UIWindowScene *ws = surfaceView.window.windowScene;
    if (ws && ws.activationState != UISceneActivationStateForegroundActive) {
        kidock_pointer_lock_set_app_active(&_core.pointer_lock, false);
    }
    pthread_mutex_lock(&gPointerControlLock);
    gActivePointerControlBridge = self;
    pthread_mutex_unlock(&gPointerControlLock);
    kidock_cg_register_pointer_callbacks(kidock_cg_on_mouse_association, kidock_cg_on_mouse_warp, NULL);
    [self syncScenePointerLockState:ws];
    [self refreshGCMouseBinding];
}

- (void)detach {
    BOOL shouldClearCG = NO;
    pthread_mutex_lock(&gPointerControlLock);
    if (gActivePointerControlBridge == self) {
        gActivePointerControlBridge = nil;
        shouldClearCG = YES;
    }
    pthread_mutex_unlock(&gPointerControlLock);
    if (shouldClearCG) {
        kidock_cg_register_pointer_callbacks(NULL, NULL, NULL);
    }

    [self releaseAllHeldInputs];
    [self unbindGCMouse];
    [self stopTouchTickTimer];
    _userPointerLockRequested = NO;
    _guestPointerLockRequested = NO;
    kidock_input_core_set_mouse_associated(&_core, true);
    if (shouldClearCG) {
        kidock_cg_sync_mouse_associated(true);
    }

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    for (id tok in _observers) [nc removeObserver:tok];
    [_observers removeAllObjects];

    UIView *v = _surfaceView;
    if (v) {
        if (_pointerHoverGR) [v removeGestureRecognizer:_pointerHoverGR];
        if (_pencilHoverGR) [v removeGestureRecognizer:_pencilHoverGR];
        if (_secondaryClickGR) [v removeGestureRecognizer:_secondaryClickGR];
        if (_discreteScrollGR) [v removeGestureRecognizer:_discreteScrollGR];
        if (_continuousScrollGR) [v removeGestureRecognizer:_continuousScrollGR];
        if (_pinchGR) [v removeGestureRecognizer:_pinchGR];
    }
    _pointerHoverGR = nil;
    _pencilHoverGR = nil;
    _secondaryClickGR = nil;
    _discreteScrollGR = nil;
    _continuousScrollGR = nil;
    _pinchGR = nil;
    _surfaceView = nil;
}

- (void)dealloc { [self detach]; }

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr shouldReceiveTouch:(UITouch *)touch {
    if (gr == _discreteScrollGR || gr == _continuousScrollGR) return NO;
    /* Direct touchscreen pinch is handled by kidock_touch_input; keep UIPinchGR for indirect trackpad only. */
    if (gr == _pinchGR && touch.type != UITouchTypeIndirectPointer) return NO;
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    (void)gr; (void)other;
    return YES;
}

- (void)onPointerHover:(UIHoverGestureRecognizer *)gr {
    UIView *v = _surfaceView;
    if (!v || [self shouldSuppressUIKitPointer]) return;
    /* Avoid double-emitting drag deltas while UIKit indirect/secondary touch drag owns motion. */
    if ((_core.pointer.buttons_indirect | _core.pointer.buttons_secondary) != 0u) return;
    kidock_touch_notify_hardware_pointer(&_touch);
    [self publishFloatingCursorIfChanged];
    [self updateSurfaceSize:v.bounds.size];
    kidock_input_sync_os_modifiers(&_core, ui_key_modifiers_to_kidock(gr.modifierFlags));
    CGPoint pt = view_local_point([gr locationInView:v], v);
    kidock_input_event_t events[3];
    size_t n = kidock_input_handle_hover(&_core, ui_gesture_state_to_phase(gr.state),
                                         (double)pt.x, (double)pt.y,
                                         false, 0.0, 0.0, CACurrentMediaTime(), events);
    [self emitEvents:events count:n];
}

- (void)onPencilHover:(UIHoverGestureRecognizer *)gr {
    UIView *v = _surfaceView;
    if (!v) return;
    kidock_touch_notify_hardware_pointer(&_touch);
    [self publishFloatingCursorIfChanged];
    [self updateSurfaceSize:v.bounds.size];
    kidock_input_sync_os_modifiers(&_core, ui_key_modifiers_to_kidock(gr.modifierFlags));
    CGPoint pt = view_local_point([gr locationInView:v], v);
    double alt = 1.5707963267948966, az = 0.0;
    read_pencil_hover_angles(gr, v, &alt, &az);
    kidock_input_event_t events[3];
    size_t n = kidock_input_handle_hover(&_core, ui_gesture_state_to_phase(gr.state),
                                         (double)pt.x, (double)pt.y,
                                         true, alt, az, CACurrentMediaTime(), events);
    [self emitEvents:events count:n];
}

- (void)onSecondaryClick:(KiDockSecondaryButtonGestureRecognizer *)gr {
    UIView *v = _surfaceView;
    if (!v || [self shouldSuppressUIKitPointer]) return;
    kidock_touch_notify_hardware_pointer(&_touch);
    [self publishFloatingCursorIfChanged];
    [self updateSurfaceSize:v.bounds.size];
    kidock_input_sync_os_modifiers(&_core, ui_key_modifiers_to_kidock(gr.lastModifierFlags));
    CGPoint pt = view_local_point(gr.lastViewLocation, v);
    kidock_input_event_t events[KIDOCK_MAX_BATCH];
    size_t n = kidock_input_handle_secondary_button(&_core, ui_gesture_state_to_phase(gr.state),
                                                    (double)pt.x, (double)pt.y,
                                                    CACurrentMediaTime(), events);
    [self emitEvents:events count:n];
}

- (void)handleScrollPan:(UIPanGestureRecognizer *)gr isDiscrete:(BOOL)isDiscrete last:(CGPoint *)lastPt {
    UIView *v = _surfaceView;
    if (!v || [self shouldSuppressUIKitPointer]) return;
    [self updateSurfaceSize:v.bounds.size];
    UIGestureRecognizerState st = gr.state;
    if (st == UIGestureRecognizerStateBegan) {
        *lastPt = CGPointZero;
        kidock_input_scroll_reset(&_core);
    }
    kidock_gesture_phase_t gphase = isDiscrete ? KIDOCK_GESTURE_NONE : ui_gesture_state_to_phase(st);
    if (st == UIGestureRecognizerStateBegan ||
        st == UIGestureRecognizerStateChanged ||
        st == UIGestureRecognizerStateEnded ||
        st == UIGestureRecognizerStateCancelled) {
        CGPoint cur = [gr translationInView:v];
        double dx = (double)(cur.x - lastPt->x), dy = (double)(cur.y - lastPt->y);
        *lastPt = cur;
        kidock_input_event_t ev;
        if (kidock_input_handle_scroll(&_core, dx, dy, isDiscrete ? true : false,
                                       gphase, CACurrentMediaTime(), &ev)) {
            [self emitEvents:&ev count:1u];
        }
    }
    if (st == UIGestureRecognizerStateEnded || st == UIGestureRecognizerStateCancelled ||
        st == UIGestureRecognizerStateFailed) {
        *lastPt = CGPointZero;
        kidock_input_scroll_reset(&_core);
    }
}

- (void)onDiscreteScroll:(UIPanGestureRecognizer *)gr {
    [self handleScrollPan:gr isDiscrete:YES last:&_lastDiscreteScroll];
}

- (void)onContinuousScroll:(UIPanGestureRecognizer *)gr {
    [self handleScrollPan:gr isDiscrete:NO last:&_lastContinuousScroll];
}

- (void)cancelActiveDirectTouchAtTime:(double)ts {
    kidock_input_event_t events[KIDOCK_TOUCH_MAX_OUT];
    size_t n = kidock_touch_cancel_all(&_touch, &_core, ts, events, KIDOCK_TOUCH_MAX_OUT);
    [self emitEvents:events count:n];
    kidock_input_event_t leg[KIDOCK_MAX_BATCH];
    size_t ln = kidock_input_cancel_direct_touch(&_core, ts, leg);
    [self emitEvents:leg count:ln];
    [self updateTouchTickTimer];
    [self publishFloatingCursorIfChanged];
}

- (void)onPinch:(UIPinchGestureRecognizer *)gr {
    UIView *v = _surfaceView;
    if (!v) return;
    [self updateSurfaceSize:v.bounds.size];
    double ts = CACurrentMediaTime();
    if (gr.state == UIGestureRecognizerStateBegan) {
        [self cancelActiveDirectTouchAtTime:ts];
    }
    CGPoint anchor = view_local_point([gr locationInView:v], v);
    kidock_input_event_t ev;
    if (kidock_input_handle_pinch(&_core, ui_gesture_state_to_phase(gr.state), (double)gr.scale,
                                  (double)anchor.x, (double)anchor.y, ts, &ev)) {
        [self emitEvents:&ev count:1u];
    }
}

- (NSSet<UIPress *> *)handlePresses:(NSSet<UIPress *> *)presses down:(BOOL)down ts:(NSTimeInterval)ts {
    if (presses.count == 0u) return [NSSet set];
    NSMutableSet<UIPress *> *unhandled = nil;
    for (UIPress *p in presses) {
        UIKey *key = p.key;
        uint16_t vk = KIDOCK_VK_INVALID;
        if (!key || !kidock_hid_usage_to_vk((uint32_t)key.keyCode, &vk)) {
            if (!unhandled) unhandled = [NSMutableSet setWithCapacity:presses.count];
            [unhandled addObject:p];
            continue;
        }
        uint32_t osMods = ui_key_modifiers_to_kidock(key.modifierFlags);
        double evTs = ts > 0.0 ? ts : CACurrentMediaTime();
        kidock_input_event_t ev;
        if (vk == KIDOCK_VK_CapsLock) {
            kidock_input_sync_os_modifiers_except(&_core, osMods, 0u, false);
            bool osCaps = (osMods & KIDOCK_MOD_CAPS_LOCK) != 0u;
            if (kidock_input_handle_os_caps_lock(&_core, (uint32_t)key.keyCode, down ? true : false,
                                                 osCaps, evTs, &ev)) {
                [self emitEvents:&ev count:1u];
            }
            continue;
        }
        if (kidock_vk_is_modifier(vk)) {
            kidock_input_sync_os_modifiers_except(&_core, osMods, kidock_vk_modifier_flag(vk), true);
        } else {
            kidock_input_sync_os_modifiers(&_core, osMods);
        }
        if (kidock_input_handle_hid_key_with_os_mods(&_core, (uint32_t)key.keyCode, down ? true : false,
                                                     key.characters.UTF8String,
                                                     key.charactersIgnoringModifiers.UTF8String,
                                                     osMods, true, evTs, &ev)) {
            [self emitEvents:&ev count:1u];
        }
    }
    return unhandled ? [unhandled copy] : [NSSet set];
}

- (NSSet<UIPress *> *)handlePressesBegan:(NSSet<UIPress *> *)p withEvent:(nullable UIPressesEvent *)e {
    return [self handlePresses:p down:YES ts:e ? e.timestamp : 0.0];
}
- (NSSet<UIPress *> *)handlePressesEnded:(NSSet<UIPress *> *)p withEvent:(nullable UIPressesEvent *)e {
    return [self handlePresses:p down:NO ts:e ? e.timestamp : 0.0];
}
- (NSSet<UIPress *> *)handlePressesCancelled:(NSSet<UIPress *> *)p withEvent:(nullable UIPressesEvent *)e {
    return [self handlePresses:p down:NO ts:e ? e.timestamp : 0.0];
}

- (void)handleTouches:(NSSet<UITouch *> *)touches phase:(UITouchPhase)phase withEvent:(nullable UIEvent *)event {
    UIView *v = _surfaceView;
    if (!v || touches.count == 0u) return;
    [self updateSurfaceSize:v.bounds.size];
    if (event) {
        kidock_input_sync_os_modifiers(&_core, ui_key_modifiers_to_kidock(event.modifierFlags));
    }
    UIEventButtonMask rawMask = event ? event.buttonMask : 0;
    double ts = event ? (double)event.timestamp : CACurrentMediaTime();

    kidock_touch_sample_t directSamples[KIDOCK_TOUCH_MAX_FINGERS];
    size_t directCount = 0u;
    BOOL notifiedDirectCanvas = NO;
    BOOL isEndOrCancel = (phase == UITouchPhaseEnded || phase == UITouchPhaseCancelled);

    for (UITouch *t in touches) {
        if (t.type == UITouchTypePencil) {
            kidock_touch_notify_hardware_pointer(&_touch);
            [self cancelActiveDirectTouchAtTime:ts];
            CGPoint pt = view_local_point([t preciseLocationInView:v], v);
            kidock_input_event_t events[3];
            size_t n = kidock_input_handle_pencil_touch(&_core, ui_touch_phase_to_state(phase),
                                                        (double)pt.x, (double)pt.y,
                                                        (double)t.force, (double)t.maximumPossibleForce,
                                                        (double)t.altitudeAngle, (double)[t azimuthAngleInView:v],
                                                        probe_touch_roll_angle(t), ts, events);
            [self emitEvents:events count:n];
        } else if (t.type == UITouchTypeIndirectPointer && ![self shouldSuppressUIKitPointer]) {
            kidock_touch_notify_hardware_pointer(&_touch);
            [self publishFloatingCursorIfChanged];
            UITouch *secTouch = _secondaryClickGR ? _secondaryClickGR.trackedTouch : nil;
            if ((secTouch && t == secTouch) ||
                (phase == UITouchPhaseBegan && rawMask == UIEventButtonMaskSecondary)) {
                _ownedSecondaryTouch = t;
                if (isEndOrCancel) {
                    _ownedSecondaryTouch = nil;
                }
                continue; /* Handled exclusively by _secondaryClickGR without double-firing. */
            }
            if (_ownedSecondaryTouch == t) {
                if (isEndOrCancel) {
                    _ownedSecondaryTouch = nil;
                }
                continue; /* Trailing zero-mask ENDED/CANCELLED frame for secondary gesture touch. */
            }
            UIEventButtonMask indirectMask =
                (secTouch != nil || _ownedSecondaryTouch != nil)
                    ? (rawMask & ~UIEventButtonMaskSecondary)
                    : rawMask;
            CGPoint pt = view_local_point([t locationInView:v], v);
            kidock_input_event_t events[KIDOCK_MAX_BATCH];
            size_t n = kidock_input_handle_indirect_pointer(&_core, ui_touch_phase_to_state(phase),
                                                            (double)pt.x, (double)pt.y, indirectMask != 0,
                                                            ui_button_mask_to_kidock(indirectMask), ts, events);
            [self emitEvents:events count:n];
        } else if (t.type == UITouchTypeDirect && (self.enableDirectTouchFallback || isEndOrCancel)) {
            if (!isEndOrCancel && (_core.pointer.pencil_down || _core.pointer.buttons_indirect != 0u)) {
                [self cancelActiveDirectTouchAtTime:ts];
                continue;
            }
            if (directCount >= KIDOCK_TOUCH_MAX_FINGERS) {
                /* Flush accumulated batch so ENDED/CANCELLED touches are NEVER truncated or leaked. */
                if (phase == UITouchPhaseBegan && !notifiedDirectCanvas && self.onDirectCanvasTouch) {
                    notifiedDirectCanvas = YES;
                    self.onDirectCanvasTouch();
                }
                kidock_input_event_t events[KIDOCK_TOUCH_MAX_OUT];
                size_t n = kidock_touch_handle_batch(&_touch, &_core,
                                                     ui_touch_phase_to_touch_phase(phase),
                                                     directSamples, directCount, ts,
                                                     events, KIDOCK_TOUCH_MAX_OUT);
                [self emitEvents:events count:n];
                directCount = 0u;
            }
            CGPoint pt = view_local_point([t locationInView:v], v);
            directSamples[directCount].touch_id = (uint64_t)(uintptr_t)(__bridge const void *)t;
            directSamples[directCount].ui_x = (double)pt.x;
            directSamples[directCount].ui_y = (double)pt.y;
            directCount++;
        }
    }

    if (directCount > 0u) {
        if (phase == UITouchPhaseBegan && !notifiedDirectCanvas && self.onDirectCanvasTouch) {
            self.onDirectCanvasTouch();
        }
        kidock_input_event_t events[KIDOCK_TOUCH_MAX_OUT];
        size_t n = kidock_touch_handle_batch(&_touch, &_core,
                                             ui_touch_phase_to_touch_phase(phase),
                                             directSamples, directCount, ts,
                                             events, KIDOCK_TOUCH_MAX_OUT);
        [self emitEvents:events count:n];
        [self updateTouchTickTimer];
        [self publishFloatingCursorIfChanged];
    } else if (notifiedDirectCanvas) {
        [self updateTouchTickTimer];
        [self publishFloatingCursorIfChanged];
    }
}

- (void)handleTouchesBegan:(NSSet<UITouch *> *)t withEvent:(nullable UIEvent *)e { [self handleTouches:t phase:UITouchPhaseBegan withEvent:e]; }
- (void)handleTouchesMoved:(NSSet<UITouch *> *)t withEvent:(nullable UIEvent *)e { [self handleTouches:t phase:UITouchPhaseMoved withEvent:e]; }
- (void)handleTouchesEnded:(NSSet<UITouch *> *)t withEvent:(nullable UIEvent *)e { [self handleTouches:t phase:UITouchPhaseEnded withEvent:e]; }
- (void)handleTouchesCancelled:(NSSet<UITouch *> *)t withEvent:(nullable UIEvent *)e { [self handleTouches:t phase:UITouchPhaseCancelled withEvent:e]; }

- (void)unbindGCMouseReleasingButtons:(BOOL)releaseButtons {
    kidock_pointer_lock_bump_gen(&_core.pointer_lock);
    BOOL hadActive = (_activeMouse != nil || _gcButtonMask != 0u || _gcFreeButtonMask != 0u);
    if (_activeMouse) {
        if (gActiveGCMouseOwner == self) {
            GCMouseInput *mi = _activeMouse.mouseInput;
            mi.mouseMovedHandler = nil;
            mi.leftButton.pressedChangedHandler = nil;
            mi.rightButton.pressedChangedHandler = nil;
            mi.middleButton.pressedChangedHandler = nil;
            for (GCControllerButtonInput *aux in _boundAuxButtons) {
                aux.pressedChangedHandler = nil;
            }
            mi.scroll.valueChangedHandler = nil;
            gActiveGCMouseOwner = nil;
        }
        [_boundAuxButtons removeAllObjects];
        _activeMouse = nil;
    }
    _gcBoundLocked = NO;
    _gcButtonMask = 0u;
    _gcFreeButtonMask = 0u;
    if (releaseButtons && hadActive) [self releaseGCButtons];
}

- (void)unbindGCMouse {
    [self unbindGCMouseReleasingButtons:YES];
}

- (void)refreshGCMouseBinding {
    GCMouse *current = [GCMouse current];
    if (!current || !_core.pointer_lock.app_active) {
        [self unbindGCMouse];
        return;
    }
    BOOL wantLocked = kidock_pointer_lock_is_effective(&_core.pointer_lock) ? YES : NO;
    BOOL sameMouse = (_activeMouse == current && gActiveGCMouseOwner == self);
    if (sameMouse && _gcBoundLocked == wantLocked) return;

    KiDockInputBridge *prevOwner = gActiveGCMouseOwner;
    if (prevOwner && prevOwner != self) {
        [prevOwner unbindGCMouse];
    }
    /* Preserve held buttons across same-mouse free<->locked rebinds; transfer emits exact diffs below. */
    [self unbindGCMouseReleasingButtons:!sameMouse];
    GCMouseInput *mi = current.mouseInput;
    if (!mi) return;

    _activeMouse = current;
    _gcBoundLocked = wantLocked;
    gActiveGCMouseOwner = self;
    current.handlerQueue = dispatch_get_main_queue();
    uint64_t bindGen = kidock_pointer_lock_bump_gen(&_core.pointer_lock);
    __weak KiDockInputBridge *weakSelf = self;

    if (!wantLocked) {
        uint32_t seededFree = 0u;
        if (mi.middleButton.isPressed) seededFree |= KIDOCK_BTN_MIDDLE;
        if (mi.auxiliaryButtons.count > 0u && mi.auxiliaryButtons[0].isPressed) seededFree |= KIDOCK_BTN_EXTRA1;
        if (mi.auxiliaryButtons.count > 1u && mi.auxiliaryButtons[1].isPressed) seededFree |= KIDOCK_BTN_EXTRA2;
        _gcFreeButtonMask = seededFree;
        if (sameMouse) {
            kidock_input_event_t txEvs[KIDOCK_MAX_BATCH];
            size_t tn = kidock_input_transfer_buttons_to_gc_free(&_core, seededFree, CACurrentMediaTime(), txEvs);
            [self emitEvents:txEvs count:tn];
        }
        /* Free Pointer mode: bind ONLY middle and auxiliary buttons via GCMouse so 3D
         * viewport orbit works without double-firing UIKit hover, primary, secondary, or scroll. */
        void (^bindFreeBtn)(GCControllerButtonInput *, uint32_t, BOOL) =
            ^(GCControllerButtonInput *btn, uint32_t bit, BOOL trackAux) {
            if (!btn) return;
            if (trackAux) [_boundAuxButtons addObject:btn];
            btn.pressedChangedHandler = ^(GCControllerButtonInput *b, float val, BOOL pressed) {
                (void)b; (void)val;
                KiDockInputBridge *ss = weakSelf;
                if (!ss || gActiveGCMouseOwner != ss || ss->_gcBoundLocked ||
                    !ss->_core.pointer_lock.app_active) return;
                if (pressed) ss->_gcFreeButtonMask |= bit;
                else ss->_gcFreeButtonMask &= ~bit;
                kidock_input_event_t events[KIDOCK_MAX_BATCH];
                size_t n = kidock_input_handle_gc_free_buttons(&ss->_core, ss->_gcFreeButtonMask,
                                                               CACurrentMediaTime(), events);
                [ss emitEvents:events count:n];
            };
        };
        bindFreeBtn(mi.middleButton, KIDOCK_BTN_MIDDLE, NO);
        if (mi.auxiliaryButtons.count > 0u) bindFreeBtn(mi.auxiliaryButtons[0], KIDOCK_BTN_EXTRA1, YES);
        if (mi.auxiliaryButtons.count > 1u) bindFreeBtn(mi.auxiliaryButtons[1], KIDOCK_BTN_EXTRA2, YES);
        return;
    }

    /* Transfer live GCMouse button state when entering pointer lock, emitting true diffs (zero stuck/bounced buttons). */
    uint32_t seededMask = 0u;
    if (mi.leftButton.isPressed) seededMask |= KIDOCK_BTN_LEFT;
    if (mi.rightButton.isPressed) seededMask |= KIDOCK_BTN_RIGHT;
    if (mi.middleButton.isPressed) seededMask |= KIDOCK_BTN_MIDDLE;
    if (mi.auxiliaryButtons.count > 0u && mi.auxiliaryButtons[0].isPressed) seededMask |= KIDOCK_BTN_EXTRA1;
    if (mi.auxiliaryButtons.count > 1u && mi.auxiliaryButtons[1].isPressed) seededMask |= KIDOCK_BTN_EXTRA2;
    _gcButtonMask = seededMask;
    kidock_input_event_t txEvs[KIDOCK_MAX_BATCH];
    size_t tn = kidock_input_transfer_buttons_to_gc(&_core, seededMask, CACurrentMediaTime(), txEvs);
    [self emitEvents:txEvs count:tn];

    mi.mouseMovedHandler = ^(GCMouseInput *mouse, float deltaX, float deltaY) {
        (void)mouse;
        KiDockInputBridge *ss = weakSelf;
        if (!ss || gActiveGCMouseOwner != ss) return;
        kidock_touch_notify_hardware_pointer(&ss->_touch);
        [ss publishFloatingCursorIfChanged];
        UIView *v = ss->_surfaceView;
        if (v) [ss updateSurfaceSize:v.bounds.size];
        kidock_input_event_t ev;
        if (kidock_input_handle_gc_relative(&ss->_core, bindGen, (double)deltaX, (double)deltaY,
                                            ss.relativePointerSensitivity, true, CACurrentMediaTime(), &ev)) {
            [ss emitEvents:&ev count:1u];
        }
    };

    void (^bindBtn)(GCControllerButtonInput *, uint32_t, BOOL) =
        ^(GCControllerButtonInput *btn, uint32_t bit, BOOL trackAux) {
        if (!btn) return;
        if (trackAux) [_boundAuxButtons addObject:btn];
        btn.pressedChangedHandler = ^(GCControllerButtonInput *b, float val, BOOL pressed) {
            (void)b; (void)val;
            KiDockInputBridge *ss = weakSelf;
            if (!ss || gActiveGCMouseOwner != ss ||
                !kidock_pointer_lock_accept_gen(&ss->_core.pointer_lock, bindGen)) return;
            if (pressed) ss->_gcButtonMask |= bit;
            else ss->_gcButtonMask &= ~bit;
            kidock_input_event_t events[KIDOCK_MAX_BATCH];
            size_t n = kidock_input_handle_gc_buttons(&ss->_core, bindGen, ss->_gcButtonMask,
                                                      CACurrentMediaTime(), events);
            [ss emitEvents:events count:n];
        };
    };
    bindBtn(mi.leftButton, KIDOCK_BTN_LEFT, NO);
    bindBtn(mi.rightButton, KIDOCK_BTN_RIGHT, NO);
    bindBtn(mi.middleButton, KIDOCK_BTN_MIDDLE, NO);
    if (mi.auxiliaryButtons.count > 0u) bindBtn(mi.auxiliaryButtons[0], KIDOCK_BTN_EXTRA1, YES);
    if (mi.auxiliaryButtons.count > 1u) bindBtn(mi.auxiliaryButtons[1], KIDOCK_BTN_EXTRA2, YES);

    mi.scroll.valueChangedHandler = ^(GCControllerDirectionPad *dpad, float xVal, float yVal) {
        (void)dpad;
        KiDockInputBridge *ss = weakSelf;
        if (!ss || gActiveGCMouseOwner != ss ||
            !kidock_pointer_lock_accept_gen(&ss->_core.pointer_lock, bindGen)) return;
        kidock_input_event_t ev;
        if (kidock_input_handle_scroll(&ss->_core, (double)xVal * 14.0, (double)yVal * 14.0,
                                       false, KIDOCK_GESTURE_NONE, CACurrentMediaTime(), &ev)) {
            [ss emitEvents:&ev count:1u];
        }
    };
}

- (void)applyCombinedPointerLockRequestReleaseInputs:(BOOL)releaseInputs {
    BOOL combined = _userPointerLockRequested || _guestPointerLockRequested;
    BOOL prevReq = self.pointerLockRequested;
    bool changed = kidock_pointer_lock_set_requested(&_core.pointer_lock, combined ? true : false);
    if (changed) {
        if (releaseInputs) [self releaseAllHeldInputs];
        [self refreshGCMouseBinding];
    }
    if (prevReq != self.pointerLockRequested || changed) [self notifyPointerLockChanged];
}

- (void)setPointerLockRequested:(BOOL)requested {
    _userPointerLockRequested = requested;
    if (!requested) {
        _guestPointerLockRequested = NO;
        kidock_input_core_set_mouse_associated(&_core, true);
        BOOL isActiveBridge = NO;
        pthread_mutex_lock(&gPointerControlLock);
        isActiveBridge = (gActivePointerControlBridge == self);
        pthread_mutex_unlock(&gPointerControlLock);
        if (isActiveBridge) {
            kidock_cg_sync_mouse_associated(true);
        }
    }
    [self applyCombinedPointerLockRequestReleaseInputs:YES];
    [self publishFloatingCursorIfChanged];
}

- (void)setGuestPointerLockRequested:(BOOL)requested {
    _guestPointerLockRequested = requested;
    kidock_input_core_set_mouse_associated(&_core, requested ? false : true);
    /* Preserve held buttons across guest-driven lock transitions (e.g. RMB camera drag). */
    [self applyCombinedPointerLockRequestReleaseInputs:NO];
    [self publishFloatingCursorIfChanged];
}

- (void)syncScenePointerLockState:(nullable UIScene *)scene {
    BOOL osLocked = NO;
    if ([scene isKindOfClass:[UIWindowScene class]]) {
        UIPointerLockState *pls = ((UIWindowScene *)scene).pointerLockState;
        osLocked = pls ? pls.isLocked : NO;
    }
    if (kidock_pointer_lock_set_granted(&_core.pointer_lock, osLocked ? true : false)) {
        if (!_guestPointerLockRequested) {
            [self releaseAllHeldInputs];
        }
        [self refreshGCMouseBinding];
        [self notifyPointerLockChanged];
    }
}

- (void)warpCursorToCGPoint:(CGPoint)cgPoint {
    UIView *v = _surfaceView;
    if (v) [self updateSurfaceSize:v.bounds.size];
    double ax = 0.0, ay = 0.0;
    if (kidock_input_warp_cursor(&_core, (double)cgPoint.x, (double)cgPoint.y, &ax, &ay)) {
        kidock_sync_appkit_warped_cursor(ax, ay);
        [self publishFloatingCursorIfChanged];
    }
}

- (void)emitVirtualKeyCode:(uint16_t)vk down:(BOOL)down {
    kidock_input_event_t ev;
    if (kidock_input_handle_virtual_vk_from(&_core, KIDOCK_VKEY_SRC_KEYS_BAR,
                                            vk, down ? true : false, CACurrentMediaTime(), &ev)) {
        [self emitEvents:&ev count:1u];
    }
}

- (void)releaseAllVirtualKeys {
    kidock_input_event_t *buf = (kidock_input_event_t *)calloc(128u, sizeof(*buf));
    if (!buf) return;
    size_t n = kidock_input_release_all_virtual_keys(&_core, CACurrentMediaTime(), buf, 128u);
    [self emitEvents:buf count:n];
    free(buf);
}

- (void)emitHUDKeyCode:(uint16_t)vk down:(BOOL)down {
    kidock_input_event_t ev;
    if (kidock_input_handle_hud_vk(&_core, vk, down ? true : false, CACurrentMediaTime(), &ev)) {
        [self emitEvents:&ev count:1u];
    }
}

- (void)releaseAllHUDKeys {
    kidock_input_event_t *buf = (kidock_input_event_t *)calloc(128u, sizeof(*buf));
    if (!buf) return;
    size_t n = kidock_input_release_hud_keys(&_core, CACurrentMediaTime(), buf, 128u);
    [self emitEvents:buf count:n];
    free(buf);
}

- (void)emitHUDMouseButton:(int32_t)buttonNumber down:(BOOL)down {
    kidock_input_event_t evs[KIDOCK_MAX_BATCH];
    size_t n = kidock_input_handle_hud_mouse_button(&_core, buttonNumber, down ? true : false,
                                                    CACurrentMediaTime(), evs);
    [self emitEvents:evs count:n];
}

- (void)releaseAllHUDMouseButtons {
    kidock_input_event_t evs[KIDOCK_MAX_BATCH];
    size_t n = kidock_input_release_hud_buttons(&_core, CACurrentMediaTime(), evs);
    [self emitEvents:evs count:n];
}

- (void)emitHUDScrollDeltaY:(double)deltaY phase:(kidock_gesture_phase_t)phase {
    kidock_input_event_t ev;
    if (kidock_input_handle_scroll(&_core, 0.0, deltaY, false, phase, CACurrentMediaTime(), &ev)) {
        [self emitEvents:&ev count:1u];
    }
}

- (void)emitHUDPointerDragDeltaX:(double)dx deltaY:(double)dy {
    kidock_input_event_t ev;
    if (kidock_input_move_cursor_relative(&_core, dx, dy, CACurrentMediaTime(), &ev)) {
        [self emitEvents:&ev count:1u];
        [self publishFloatingCursorIfChanged];
    }
}

- (void)emitSoftKeyCode:(uint16_t)vk
         extraModifiers:(uint32_t)extraMods
             characters:(nullable NSString *)chars
             unmodified:(nullable NSString *)unmod
                   down:(BOOL)down {
    kidock_input_event_t ev;
    const char *cStr = chars ? chars.UTF8String : NULL;
    const char *uStr = unmod ? unmod.UTF8String : NULL;
    if (kidock_input_handle_soft_key(&_core, vk, extraMods, cStr, uStr,
                                     down ? true : false, CACurrentMediaTime(), &ev)) {
        [self emitEvents:&ev count:1u];
    }
}

- (void)emitSoftModifierKeyCode:(uint16_t)vk down:(BOOL)down {
    kidock_input_event_t ev;
    if (kidock_input_handle_virtual_vk_from(&_core, KIDOCK_VKEY_SRC_SOFT_KB,
                                            vk, down ? true : false, CACurrentMediaTime(), &ev)) {
        [self emitEvents:&ev count:1u];
    }
}

- (void)dispatchVirtualPadState:(kidock_vpad_state_t *)pad
                        touchID:(uint64_t)touchID
                          phase:(kidock_touch_phase_t)phase
                     localPoint:(CGPoint)localPt
                      padCenter:(CGPoint)centerPt {
    if (!pad) return;
    kidock_input_event_t evs[KIDOCK_MAX_BATCH];
    size_t n = kidock_vpad_handle_touch(pad, &_core, touchID, phase,
                                        (double)localPt.x, (double)localPt.y,
                                        (double)centerPt.x, (double)centerPt.y,
                                        CACurrentMediaTime(), evs, KIDOCK_MAX_BATCH);
    [self emitEvents:evs count:n];
}

- (void)resetVirtualPadState:(kidock_vpad_state_t *)pad {
    if (!pad) return;
    kidock_input_event_t evs[KIDOCK_MAX_BATCH];
    size_t n = kidock_vpad_reset(pad, &_core, CACurrentMediaTime(), evs, KIDOCK_MAX_BATCH);
    [self emitEvents:evs count:n];
}

- (void)dispatchEdgeRailState:(kidock_edge_rail_state_t *)rail
                         item:(kidock_rail_item_t)item
                      touchID:(uint64_t)touchID
                        phase:(kidock_touch_phase_t)phase {
    if (!rail) return;
    kidock_input_event_t evs[KIDOCK_MAX_BATCH];
    size_t n = kidock_edge_rail_handle_touch(rail, &_core, item, touchID, phase,
                                             CACurrentMediaTime(), evs, KIDOCK_MAX_BATCH);
    [self emitEvents:evs count:n];
    self.mouseButtonOverride = kidock_edge_rail_active_button_override(rail);
}

- (void)resetEdgeRailState:(kidock_edge_rail_state_t *)rail {
    if (!rail) return;
    kidock_input_event_t evs[KIDOCK_MAX_BATCH];
    size_t n = kidock_edge_rail_reset(rail, &_core, CACurrentMediaTime(), evs, KIDOCK_MAX_BATCH);
    [self emitEvents:evs count:n];
    self.mouseButtonOverride = KIDOCK_BTN_OVERRIDE_NONE;
}

- (void)releaseHeldKeys {
    kidock_input_event_t *buf = (kidock_input_event_t *)calloc(128u, sizeof(*buf));
    if (!buf) return;
    size_t n = kidock_input_release_all_keys(&_core, CACurrentMediaTime(), buf, 128u);
    [self emitEvents:buf count:n];
    free(buf);
}

- (void)releasePhysicalHeldKeys {
    kidock_input_event_t *buf = (kidock_input_event_t *)calloc(128u, sizeof(*buf));
    if (!buf) return;
    size_t n = kidock_input_release_physical_keys(&_core, CACurrentMediaTime(), buf, 128u);
    [self emitEvents:buf count:n];
    free(buf);
}

- (void)releaseGCButtons {
    _gcButtonMask = 0u;
    _gcFreeButtonMask = 0u;
    kidock_input_event_t events[KIDOCK_MAX_BATCH];
    size_t n = kidock_input_release_gc_buttons(&_core, CACurrentMediaTime(), events);
    [self emitEvents:events count:n];
}

- (void)releaseHeldPointerButtons {
    double ts = CACurrentMediaTime();
    kidock_input_event_t tevs[KIDOCK_TOUCH_MAX_OUT];
    size_t tn = kidock_touch_cancel_all(&_touch, &_core, ts, tevs, KIDOCK_TOUCH_MAX_OUT);
    [self emitEvents:tevs count:tn];
    [self stopTouchTickTimer];
    kidock_input_event_t events[KIDOCK_MAX_BATCH];
    size_t n = kidock_input_release_all_buttons(&_core, ts, events);
    [self emitEvents:events count:n];
    [self publishFloatingCursorIfChanged];
}

- (void)releaseAllHeldInputs {
    [self releaseHeldKeys];
    [self releaseHeldPointerButtons];
    dispatch_block_t cb = self.onHeldInputsReleased;
    if (cb) cb();
}

@end
