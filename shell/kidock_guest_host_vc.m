/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Guest Metal/UIKit canvas surface and full-bleed workspace host view
 * controller: zero top-left navigation bar, interactive-pop suppression,
 * auto-fading top-right corner handle, compact unified control popover,
 * virtual keys bar, hardware keyboard shortcuts, optional draggable Perf HUD,
 * scaled logical surface bounds, and deferred mouse-bridge attachment.
 */
#import "kidock_shell_app.h"
#import "kidock_control_popover.h"
#import "kidock_hud_overlay.h"
#import "kidock_settings_vc.h"
#import "kidock_soft_keyboard.h"
#import "kidock_symbol_report.h"

#import <QuartzCore/QuartzCore.h>
#include <limits.h>
#include <math.h>
#include <objc/message.h>
#include <stdlib.h>
#include <string.h>

static const CGFloat kHandleActiveAlpha = 0.85;
static const CGFloat kHandleIdleAlpha   = 0.15;
static const double  kHandleFadeDelayS  = 3.0;

static uint32_t ui_mods_to_shortcut_mask(UIKeyModifierFlags flags) {
    uint32_t out = 0u;
    if ((flags & UIKeyModifierShift) != 0)     out |= KIDOCK_SHORTCUT_MOD_SHIFT;
    if ((flags & UIKeyModifierControl) != 0)   out |= KIDOCK_SHORTCUT_MOD_CONTROL;
    if ((flags & UIKeyModifierAlternate) != 0) out |= KIDOCK_SHORTCUT_MOD_OPTION;
    if ((flags & UIKeyModifierCommand) != 0)   out |= KIDOCK_SHORTCUT_MOD_COMMAND;
    return out;
}

/* Weak proxy preventing CADisplayLink from retaining KiDockGuestHostViewController. */
@interface KiDockDisplayLinkProxy : NSObject
@property (nonatomic, weak) id target;
@property (nonatomic, assign) SEL selector;
- (void)onDisplayLinkTick:(CADisplayLink *)link;
@end

@implementation KiDockDisplayLinkProxy
- (void)onDisplayLinkTick:(CADisplayLink *)link {
    id tgt = _target;
    if (tgt && _selector && [tgt respondsToSelector:_selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(tgt, _selector, link);
    } else {
        [link invalidate];
    }
}
@end

/* --- KiDockGuestSurfaceView --- */

@implementation KiDockGuestSurfaceView {
    BOOL _inputBridgeAttached;
    NSMutableSet<NSNumber *> *_suppressedShortcutKeyCodes;
}

@synthesize inputBridgeAttached = _inputBridgeAttached;

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor blackColor];
    self.multipleTouchEnabled = YES;
    self.userInteractionEnabled = YES;
    /* Create bridge lazily without attaching so unlaunched/rejected scenes never steal GCMouse. */
    _inputBridge = [[KiDockInputBridge alloc] initWithEventHandler:nil];
    _suppressedShortcutKeyCodes = [[NSMutableSet alloc] init];
    return self;
}

- (void)attachInputBridge {
    if (_inputBridgeAttached) return;
    _inputBridgeAttached = YES;
    [_inputBridge attachToView:self];
    [_inputBridge updateSurfaceSize:self.bounds.size];
}

- (void)detachInputBridge {
    [_suppressedShortcutKeyCodes removeAllObjects];
    if (!_inputBridgeAttached) return;
    _inputBridgeAttached = NO;
    [_inputBridge releaseAllHeldInputs];
    [_inputBridge detach];
}

- (BOOL)canBecomeFirstResponder { return YES; }

- (void)layoutSubviews {
    [super layoutSubviews];
    [_inputBridge updateSurfaceSize:self.bounds.size];
}

- (NSSet<UIPress *> *)splitPresses:(NSSet<UIPress *> *)presses
                           isBegin:(BOOL)isBegin
                     shortcutOut:(NSMutableSet<UIPress *> * _Nonnull * _Nonnull)outShortcuts {
    NSMutableSet<UIPress *> *guestPresses = [NSMutableSet setWithCapacity:presses.count];
    NSMutableSet<UIPress *> *shortcuts = nil;
    for (UIPress *p in presses) {
        UIKey *k = p.key;
        if (k) {
            NSNumber *kc = @((NSInteger)k.keyCode);
            BOOL match = isBegin
                ? (kidock_match_host_shortcut(ui_mods_to_shortcut_mask(k.modifierFlags),
                                              (uint32_t)k.keyCode) != KiDockHostShortcutNone)
                : [_suppressedShortcutKeyCodes containsObject:kc];
            if (match) {
                if (isBegin) [_suppressedShortcutKeyCodes addObject:kc];
                else [_suppressedShortcutKeyCodes removeObject:kc];
                if (!shortcuts) shortcuts = [NSMutableSet set];
                [shortcuts addObject:p];
                continue;
            }
        }
        [guestPresses addObject:p];
    }
    *outShortcuts = shortcuts;
    return guestPresses;
}

- (NSSet<UIPress *> *)forwardGuestPresses:(NSSet<UIPress *> *)presses
                                withEvent:(nullable UIPressesEvent *)event
                                    phase:(NSInteger)phase {
    if (!_inputBridgeAttached) return presses;
    BOOL isBegin = (phase == 0);
    NSMutableSet<UIPress *> *shortcuts = nil;
    NSSet<UIPress *> *guest = [self splitPresses:presses isBegin:isBegin shortcutOut:&shortcuts];
    NSMutableSet<UIPress *> *unhandled = [NSMutableSet set];
    if (guest.count > 0u) {
        if (phase == 0) [unhandled unionSet:[_inputBridge handlePressesBegan:guest withEvent:event]];
        else if (phase == 1) [unhandled unionSet:[_inputBridge handlePressesEnded:guest withEvent:event]];
        else [unhandled unionSet:[_inputBridge handlePressesCancelled:guest withEvent:event]];
    }
    if (shortcuts.count > 0u) [unhandled unionSet:shortcuts];
    return unhandled;
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (_onUserInteraction) _onUserInteraction();
    NSSet<UIPress *> *unhandled = [self forwardGuestPresses:presses withEvent:event phase:0];
    if (unhandled.count > 0u) [super pressesBegan:unhandled withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    NSSet<UIPress *> *unhandled = [self forwardGuestPresses:presses withEvent:event phase:1];
    if (unhandled.count > 0u) [super pressesEnded:unhandled withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    NSSet<UIPress *> *unhandled = [self forwardGuestPresses:presses withEvent:event phase:2];
    if (unhandled.count > 0u) [super pressesCancelled:unhandled withEvent:event];
}

- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
    if (_onUserInteraction) _onUserInteraction();
    if (_inputBridgeAttached) [_inputBridge handleTouchesBegan:t withEvent:e];
}
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
    if (_inputBridgeAttached) [_inputBridge handleTouchesMoved:t withEvent:e];
}
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
    if (_inputBridgeAttached) [_inputBridge handleTouchesEnded:t withEvent:e];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
    if (_inputBridgeAttached) [_inputBridge handleTouchesCancelled:t withEvent:e];
}

- (void)dealloc {
    [_inputBridge detach];
}

@end

/* --- KiDockGuestHostViewController --- */

@interface KiDockGuestHostViewController () <UIPopoverPresentationControllerDelegate, UIGestureRecognizerDelegate>
@end

@implementation KiDockGuestHostViewController {
    BOOL _wantsPointerLock;
    BOOL _pointerLockEffective;
    BOOL _guestLaunched;
    BOOL _launchVerifying;
    BOOL _teardownDone;
    BOOL _explicitCloseRequested;
    BOOL _transientDetached;

    /* Saved navigation controller state for interactive pop gesture restoration. */
    BOOL _savedNavStateValid;
    BOOL _savedNavBarHidden;
    BOOL _savedInteractivePopEnabled;
    BOOL _savedInteractiveContentPopEnabled;

    NSUInteger _memoryObserverToken;
    id _settingsObs;
    id _jitObs;
    id _sceneActObs;
    id _sceneDeactObs;
    id _windowKeyObs;

    /* Decoupled customizable HUD overlay + native HID virtual gamepad + Trackpad cursor. */
    KiDockHUDOverlayView *_hudOverlay;
    BOOL _hasAppliedHUDConfig;
    KiDockHUDPreset _lastAppliedHUDPreset;
    NSString *_lastAppliedHUDSerialized;
    UIImpactFeedbackGenerator *_touchHapticGenerator;

    /* Non-intrusive corner handle + auto-fade timer generation. */
    UIButton *_cornerHandleButton;
    UIView *_cornerHandlePill;
    uint64_t _handleFadeGeneration;
    UISwipeGestureRecognizer *_edgeMenuSwipeGR;

    /* Optional draggable Performance HUD pill (zero overhead when disabled). */
    UIView *_perfHUDContainer;
    UILabel *_perfHUDLabel;
    BOOL _perfHUDHasUserCenter;
    CGPoint _perfHUDCenter;
    CADisplayLink *_perfDisplayLink;
    CFTimeInterval _fpsWindowStart;
    NSUInteger _fpsFrameCount;
    double _lastMeasuredFPS;

    /* Full iPadOS soft keyboard controller with dark frosted accessory bar. */
    KiDockSoftKeyboardController *_softKeyboard;

    __weak KiDockControlPopoverViewController *_activePopover;
    UILabel *_statusLabel;
    UIButton *_reportSymbolsButton;
    NSString *_lastLaunchDLError;
    CGSize _lastReportedSurfaceSize;
    CGFloat _lastReportedSurfaceScale;
    double _lastReportedRefreshHz;
}

@synthesize explicitCloseRequested = _explicitCloseRequested;
@synthesize teardownDone = _teardownDone;

- (instancetype)initWithAppEntry:(KiDockAppEntry *)entry
                 runtimeDelegate:(nullable id<KiDockRuntimeHostDelegate>)runtimeDelegate {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _appEntry = entry;
    _runtimeDelegate = runtimeDelegate;
    _settings = [KiDockSettings sharedSettings];
    _menuBridge = [[KiDockMenuBridge alloc] initWithSceneIdentifier:NSUUID.UUID.UUIDString];
    self.title = entry.displayName;
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    self.modalPresentationCapturesStatusBarAppearance = YES;
    return self;
}

- (BOOL)isGuestSessionLive {
    return _guestLaunched && !_teardownDone;
}

- (BOOL)isLaunchInFlightOrLive {
    return (_guestLaunched || _launchVerifying) && !_teardownDone;
}

- (BOOL)mouseBindingEligible {
    return _guestLaunched && !_teardownDone;
}

- (BOOL)prefersPointerLocked { return _wantsPointerLock; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (BOOL)prefersStatusBarHidden { return _settings.hideStatusBarInFullscreen; }
- (UIStatusBarAnimation)preferredStatusBarUpdateAnimation { return UIStatusBarAnimationFade; }

static UIKeyCommand *make_priority_shortcut(NSString *title, NSString *input, SEL action) {
    UIKeyCommand *cmd = [UIKeyCommand commandWithTitle:title
                                                 image:nil
                                                action:action
                                                 input:input
                                         modifierFlags:(UIKeyModifierCommand | UIKeyModifierAlternate)
                                          propertyList:nil];
    cmd.wantsPriorityOverSystemBehavior = YES;
    return cmd;
}

- (NSArray<UIKeyCommand *> *)keyCommands {
    return @[
        make_priority_shortcut(@"Toggle KiDock Menu", @"k", @selector(kidockToggleControlPopover:)),
        make_priority_shortcut(@"Toggle Pointer Lock", @"l", @selector(kidockTogglePointerLockCommand:)),
        make_priority_shortcut(@"Close App", @"w", @selector(kidockCloseGuestCommand:)),
    ];
}

- (void)setRuntimeDelegate:(nullable id<KiDockRuntimeHostDelegate>)runtimeDelegate {
    _runtimeDelegate = runtimeDelegate;
    if (runtimeDelegate && self.isViewLoaded && self.view.window != nil) {
        [self launchGuestIfNeeded];
    }
}

- (BOOL)hasFocusedSceneWindow {
    UIWindow *win = self.view.window;
    UIWindowScene *ws = win.windowScene;
    if (!win || !ws) return NO;
    return (ws.activationState == UISceneActivationStateForegroundActive) &&
           (win.isKeyWindow || _surfaceView.isFirstResponder);
}

- (BOOL)canPerformAction:(SEL)action withSender:(nullable id)sender {
    if (action == @selector(kidockHandleGuestMenuCommand:)) {
        if ([sender isKindOfClass:[UICommand class]]) {
            return [_menuBridge matchesPropertyList:((UICommand *)sender).propertyList];
        }
        return _menuBridge.activeRootMenu != nil;
    }
    if (action == @selector(kidockToggleControlPopover:) ||
        action == @selector(kidockTogglePointerLockCommand:) ||
        action == @selector(kidockCloseGuestCommand:)) {
        return !_teardownDone;
    }
    return [super canPerformAction:action withSender:sender];
}

- (void)kidockHandleGuestMenuCommand:(UICommand *)command {
    if ([command isKindOfClass:[UICommand class]]) {
        (void)[_menuBridge handleTriggeredCommand:command];
    }
}

- (void)kidockToggleControlPopover:(nullable id)sender {
    (void)sender;
    if (_teardownDone) return;
    if (_activePopover && _activePopover.presentingViewController == self) {
        [_activePopover dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    [self presentControlPopover];
}

- (void)kidockTogglePointerLockCommand:(nullable id)sender {
    (void)sender;
    if (_teardownDone) return;
    [self setGuestPointerLockRequested:!_wantsPointerLock];
}

- (void)kidockCloseGuestCommand:(nullable id)sender {
    (void)sender;
    if (_teardownDone) return;
    [self onCloseTapped];
}

- (void)dispatchEventToGuest:(const kidock_input_event_t *)event {
    if (!event || !_guestLaunched || _teardownDone) return;
    id<KiDockRuntimeHostDelegate> del = self.runtimeDelegate;
    if ([del respondsToSelector:@selector(kidockShellDispatchInputEvent:forApp:fromController:)]) {
        [del kidockShellDispatchInputEvent:event forApp:_appEntry fromController:self];
    } else if ([del respondsToSelector:@selector(kidockShellDispatchInputEvent:forApp:)]) {
        [del kidockShellDispatchInputEvent:event forApp:_appEntry];
    }
}

- (void)setupCornerHandleAndEdgeGesture {
    _cornerHandleButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _cornerHandleButton.translatesAutoresizingMaskIntoConstraints = NO;
    _cornerHandleButton.backgroundColor = [UIColor clearColor];
    _cornerHandleButton.accessibilityLabel = @"KiDock Controls";
    _cornerHandleButton.alpha = kHandleActiveAlpha;
    [_cornerHandleButton addTarget:self
                            action:@selector(onCornerHandleTapped)
                  forControlEvents:UIControlEventTouchUpInside];

    _cornerHandlePill = [[UIView alloc] init];
    _cornerHandlePill.translatesAutoresizingMaskIntoConstraints = NO;
    _cornerHandlePill.userInteractionEnabled = NO;
    _cornerHandlePill.backgroundColor = [UIColor colorWithWhite:0.95 alpha:0.92];
    _cornerHandlePill.layer.cornerRadius = 2.0;
    _cornerHandlePill.layer.borderWidth = 0.5;
    _cornerHandlePill.layer.borderColor = [UIColor colorWithWhite:0.0 alpha:0.35].CGColor;
    [_cornerHandleButton addSubview:_cornerHandlePill];

    UIHoverGestureRecognizer *hover =
        [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(onCornerHandleHover:)];
    [_cornerHandleButton addGestureRecognizer:hover];
    [self.view addSubview:_cornerHandleButton];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_cornerHandleButton.topAnchor constraintEqualToAnchor:safe.topAnchor constant:2.0],
        [_cornerHandleButton.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-6.0],
        [_cornerHandleButton.widthAnchor constraintEqualToConstant:44.0],
        [_cornerHandleButton.heightAnchor constraintEqualToConstant:28.0],

        [_cornerHandlePill.centerXAnchor constraintEqualToAnchor:_cornerHandleButton.centerXAnchor],
        [_cornerHandlePill.centerYAnchor constraintEqualToAnchor:_cornerHandleButton.centerYAnchor],
        [_cornerHandlePill.widthAnchor constraintEqualToConstant:28.0],
        [_cornerHandlePill.heightAnchor constraintEqualToConstant:4.0],
    ]];

    _edgeMenuSwipeGR = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(onEdgeMenuSwipe:)];
    _edgeMenuSwipeGR.numberOfTouchesRequired = 3;
    _edgeMenuSwipeGR.direction = UISwipeGestureRecognizerDirectionDown;
    _edgeMenuSwipeGR.cancelsTouchesInView = NO;
    _edgeMenuSwipeGR.delaysTouchesBegan = NO;
    _edgeMenuSwipeGR.delegate = self;
    [self.view addGestureRecognizer:_edgeMenuSwipeGR];
}

- (void)setupPerfHUDView {
    _perfHUDContainer = [[UIView alloc] initWithFrame:CGRectMake(16.0, 16.0, 152.0, 26.0)];
    _perfHUDContainer.backgroundColor = [UIColor colorWithRed:0.06 green:0.07 blue:0.10 alpha:0.80];
    _perfHUDContainer.layer.cornerRadius = 13.0;
    _perfHUDContainer.layer.borderWidth = 0.5;
    _perfHUDContainer.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    _perfHUDContainer.hidden = YES;
    _perfHUDContainer.userInteractionEnabled = NO;

    _perfHUDLabel = [[UILabel alloc] init];
    _perfHUDLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _perfHUDLabel.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightMedium];
    _perfHUDLabel.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
    _perfHUDLabel.textAlignment = NSTextAlignmentCenter;
    _perfHUDLabel.text = @"-- FPS | -- MB";
    [_perfHUDContainer addSubview:_perfHUDLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_perfHUDLabel.leadingAnchor constraintEqualToAnchor:_perfHUDContainer.leadingAnchor constant:10.0],
        [_perfHUDLabel.trailingAnchor constraintEqualToAnchor:_perfHUDContainer.trailingAnchor constant:-10.0],
        [_perfHUDLabel.centerYAnchor constraintEqualToAnchor:_perfHUDContainer.centerYAnchor],
    ]];

    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPerfHUDPan:)];
    [_perfHUDContainer addGestureRecognizer:pan];
    [self.view addSubview:_perfHUDContainer];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.08 alpha:1.0];

    _surfaceView = [[KiDockGuestSurfaceView alloc] initWithFrame:self.view.bounds];
    _surfaceView.translatesAutoresizingMaskIntoConstraints = YES;
    _surfaceView.autoresizingMask = UIViewAutoresizingNone;
    _surfaceView.inputBridge.delegate = self;

    __weak KiDockGuestHostViewController *weakSelf = self;
    _surfaceView.onUserInteraction = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        /* Keep soft keyboard first responder alive when tapping guest text fields or mod+clicking. */
        if (!ss->_softKeyboard.isKeyboardVisible) {
            [ss->_surfaceView becomeFirstResponder];
        }
        [KiDockShellAppDelegate setActiveMenuBridge:ss->_menuBridge];
    };
    _surfaceView.inputBridge.eventHandler = ^(const kidock_input_event_t *event) {
        [weakSelf dispatchEventToGuest:event];
    };
    [self.view addSubview:_surfaceView];

    _touchHapticGenerator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [_touchHapticGenerator prepare];

    _hudOverlay = [[KiDockHUDOverlayView alloc] initWithFrame:self.view.bounds
                                                  inputBridge:_surfaceView.inputBridge];
    _hudOverlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _hudOverlay.onSaveLayout = ^(kidock_hud_preset_t preset, NSString *serialized) {
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        NSString *bid = ss->_appEntry.bundleIdentifier ?: @"";
        KiDockHUDPreset pEnum = (KiDockHUDPreset)preset;
        NSString *cleanSer = (pEnum == KiDockHUDPresetOff) ? nil : [serialized copy];
        ss->_hasAppliedHUDConfig = YES;
        ss->_lastAppliedHUDPreset = pEnum;
        ss->_lastAppliedHUDSerialized = cleanSer;
        if (bid.length > 0u) {
            /* Single atomic update avoids double HUD reload and gamepad disconnect/reconnect bounce. */
            [ss->_settings setHudPreset:pEnum serializedLayout:cleanSer forApp:bid];
        } else {
            ss->_settings.defaultHudPreset = pEnum;
        }
    };
    _hudOverlay.onEditModeChanged = ^(BOOL editing) {
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        BOOL showHandle = !editing && ss->_settings.showsCornerHandle;
        ss->_cornerHandleButton.hidden = !showHandle;
        ss->_cornerHandleButton.userInteractionEnabled = showHandle;
        if (showHandle) {
            [ss awakenCornerHandleAndScheduleFade];
        }
        if (!editing && !ss->_softKeyboard.isKeyboardVisible) {
            [ss->_surfaceView becomeFirstResponder];
        }
    };
    [self.view addSubview:_hudOverlay];

    _softKeyboard = [[KiDockSoftKeyboardController alloc] initWithInputBridge:_surfaceView.inputBridge];
    [_softKeyboard attachToHostView:self.view];
    _softKeyboard.onVisibilityChanged = ^(BOOL visible) {
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        if (!visible) {
            [ss->_surfaceView becomeFirstResponder];
        }
        [ss refreshActivePopoverIfShown];
    };
    _softKeyboard.onPressesBegan = ^NSSet<UIPress *> *(NSSet<UIPress *> *p, UIPressesEvent *e) {
        KiDockGuestHostViewController *ss = weakSelf;
        return ss ? [ss->_surfaceView forwardGuestPresses:p withEvent:e phase:0] : p;
    };
    _softKeyboard.onPressesEnded = ^NSSet<UIPress *> *(NSSet<UIPress *> *p, UIPressesEvent *e) {
        KiDockGuestHostViewController *ss = weakSelf;
        return ss ? [ss->_surfaceView forwardGuestPresses:p withEvent:e phase:1] : p;
    };
    _softKeyboard.onPressesCancelled = ^NSSet<UIPress *> *(NSSet<UIPress *> *p, UIPressesEvent *e) {
        KiDockGuestHostViewController *ss = weakSelf;
        return ss ? [ss->_surfaceView forwardGuestPresses:p withEvent:e phase:2] : p;
    };

    _surfaceView.inputBridge.onFloatingCursorChanged = ^(BOOL visible, CGPoint uiPoint) {
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        CGPoint overlayPt = [ss->_hudOverlay convertPoint:uiPoint fromView:ss->_surfaceView];
        [ss->_hudOverlay updateFloatingCursorVisible:visible atPoint:overlayPt];
    };
    _surfaceView.inputBridge.onTouchHapticRequested = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        [ss->_touchHapticGenerator impactOccurred];
        [ss->_touchHapticGenerator prepare];
    };
    _surfaceView.inputBridge.onDirectCanvasTouch = nil;
    _surfaceView.inputBridge.onHeldInputsReleased = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss) return;
        [ss->_hudOverlay cancelAllActiveControls];
        [ss->_softKeyboard syncModifiersClearedExternally];
    };

    _statusLabel = [[UILabel alloc] init];
    _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _statusLabel.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightMedium];
    _statusLabel.textColor = [UIColor colorWithWhite:0.72 alpha:1.0];
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    _statusLabel.numberOfLines = 0;
    _statusLabel.text = [NSString stringWithFormat:@"Ready to launch %@", _appEntry.displayName ?: @"App"];
    [self.view addSubview:_statusLabel];

    UIButtonConfiguration *repCfg = [UIButtonConfiguration tintedButtonConfiguration];
    repCfg.title = @"Inspect & Report Missing Symbols";
    repCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    _reportSymbolsButton = [UIButton buttonWithConfiguration:repCfg primaryAction:nil];
    _reportSymbolsButton.translatesAutoresizingMaskIntoConstraints = NO;
    _reportSymbolsButton.hidden = YES;
    [_reportSymbolsButton addTarget:self
                             action:@selector(onInspectMissingSymbolsTapped)
                   forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_reportSymbolsButton];

    [NSLayoutConstraint activateConstraints:@[
        [_statusLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_statusLabel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [_statusLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.leadingAnchor constant:24.0],
        [_statusLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-24.0],

        [_reportSymbolsButton.topAnchor constraintEqualToAnchor:_statusLabel.bottomAnchor constant:16.0],
        [_reportSymbolsButton.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_reportSymbolsButton.heightAnchor constraintEqualToConstant:40.0],
    ]];

    [self setupCornerHandleAndEdgeGesture];
    [self setupPerfHUDView];

    _jitObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:KiDockJITStatusDidChangeNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf refreshActivePopoverIfShown];
    }];

    _memoryObserverToken = [[KiDockMemoryGuard sharedGuard] addSheddingObserver:
        ^(KiDockMemoryPressureLevel level, kidock_memory_telemetry_t telemetry) {
            KiDockGuestHostViewController *ss = weakSelf;
            if (!ss) return;
            [ss updatePerfHUDLabelWithTelemetry:telemetry];
            id<KiDockRuntimeHostDelegate> del = ss.runtimeDelegate;
            if ([del respondsToSelector:@selector(kidockShellHandleMemoryPressure:telemetry:forApp:)]) {
                [del kidockShellHandleMemoryPressure:level telemetry:telemetry forApp:ss.appEntry];
            }
        }];

    _settingsObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:KiDockSettingsDidChangeNotification
                    object:_settings
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf applyCurrentSettingsAnimated:YES];
    }];

    [self installSceneAndWindowObservers];
    [self applyCurrentSettingsAnimated:NO];
    [self applySurfaceLayoutForCurrentSettings];
}

- (void)installSceneAndWindowObservers {
    [self removeSceneAndWindowObservers];
    __weak KiDockGuestHostViewController *weakSelf = self;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    _sceneActObs = [nc addObserverForName:UISceneDidActivateNotification
                                   object:nil
                                    queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification *note) {
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss) return;
        UIWindow *win = ss.view.window;
        UIWindowScene *myScene = win.windowScene;
        if (win && myScene && note.object == myScene && win.isKeyWindow) {
            [KiDockShellAppDelegate setActiveMenuBridge:ss->_menuBridge];
        }
    }];
    _sceneDeactObs = [nc addObserverForName:UISceneWillDeactivateNotification
                                     object:nil
                                      queue:[NSOperationQueue mainQueue]
                                 usingBlock:^(NSNotification *note) {
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss) return;
        UIWindowScene *myScene = ss.view.window.windowScene;
        if (myScene && note.object == myScene) {
            [ss->_hudOverlay cancelAllActiveControls];
            [ss->_softKeyboard hideKeyboard];
            [KiDockShellAppDelegate clearActiveMenuBridgeIfMatching:ss->_menuBridge];
        }
    }];
    _windowKeyObs = [nc addObserverForName:UIWindowDidBecomeKeyNotification
                                    object:nil
                                     queue:[NSOperationQueue mainQueue]
                                usingBlock:^(NSNotification *note) {
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss) return;
        UIWindow *win = ss.view.window;
        if (win && note.object == win) {
            [KiDockShellAppDelegate setActiveMenuBridge:ss->_menuBridge];
        }
    }];
}

- (void)removeSceneAndWindowObservers {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (_sceneActObs)   { [nc removeObserver:_sceneActObs];   _sceneActObs = nil; }
    if (_sceneDeactObs) { [nc removeObserver:_sceneDeactObs]; _sceneDeactObs = nil; }
    if (_windowKeyObs)  { [nc removeObserver:_windowKeyObs];  _windowKeyObs = nil; }
}

- (void)applySurfaceLayoutForCurrentSettings {
    if (!self.isViewLoaded || !_surfaceView) return;
    CGRect bounds = self.view.bounds;
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) return;

    UIScreen *scr = self.view.window.windowScene.screen ?: self.view.window.screen;
    CGFloat nativeScale = (scr && scr.scale > 0.0) ? scr.scale : 2.0;
    KiDockResolutionScale pref = [_settings effectiveResolutionScaleForApp:_appEntry.bundleIdentifier];
    kidock_scaled_surface_metrics_t m = kidock_compute_scaled_surface_metrics(
        (double)bounds.size.width, (double)bounds.size.height, (double)nativeScale, (int)pref);

    _surfaceView.transform = CGAffineTransformIdentity;
    _surfaceView.bounds = CGRectMake(0.0, 0.0, (CGFloat)m.logical_width, (CGFloat)m.logical_height);
    _surfaceView.center = CGPointMake(bounds.size.width * 0.5, bounds.size.height * 0.5);
    if (m.normalized_percent != KiDockResolutionScaleNative) {
        _surfaceView.transform = CGAffineTransformMakeScale((CGFloat)m.scale_x, (CGFloat)m.scale_y);
    }
    [_surfaceView.inputBridge updateSurfaceSize:_surfaceView.bounds.size];
    [self reportSurfaceMetricsIfChanged];
}

- (void)applyInputAndVirtualControlSettings {
    if (!_surfaceView) return;
    NSString *bid = _appEntry.bundleIdentifier;
    NSURL *burl = _appEntry.bundleURL;
    KiDockInputBridge *bridge = _surfaceView.inputBridge;

    KiDockTouchMode effTouch = [_settings effectiveTouchModeForApp:bid bundleURL:burl];
    KiDockTouchMode recTouch = [KiDockSettings recommendedTouchModeForBundleAtURL:burl];
    KiDockTwoFingerDragAction dragAct = [_settings twoFingerDragActionForApp:bid];
    BOOL pinchScroll = [_settings effectivePinchToScrollForApp:bid bundleURL:burl];

    kidock_touch_config_t tcfg;
    kidock_touch_config_default(&tcfg);
    tcfg.mode = (effTouch == KiDockTouchModeDirect)
        ? KIDOCK_TOUCH_MODE_DIRECT : KIDOCK_TOUCH_MODE_TRACKPAD;
    tcfg.two_finger_drag_action = (dragAct == KiDockTwoFingerDragMiddle)
        ? KIDOCK_2F_DRAG_MIDDLE : KIDOCK_2F_DRAG_RIGHT;
    tcfg.pinch_action = pinchScroll ? KIDOCK_PINCH_SCROLL_ZOOM : KIDOCK_PINCH_MAGNIFY;
    tcfg.twist_action = (recTouch == KiDockTouchModeDirect) ? KIDOCK_TWIST_KEYS_QE : KIDOCK_TWIST_OFF;
    tcfg.button_override = bridge.mouseButtonOverride;
    tcfg.pointer_sensitivity = [_settings pointerSensitivityForApp:bid];
    tcfg.scroll_sensitivity = [_settings scrollSensitivityForApp:bid];
    tcfg.natural_scrolling = [_settings naturalScrollForApp:bid] ? true : false;
    [bridge applyTouchConfiguration:&tcfg enableDirectTouch:_settings.directTouchFallbackEnabled];

    if (_hudOverlay && !_hudOverlay.isEditMode) {
        KiDockHUDPreset hp = [_settings hudPresetForApp:bid];
        NSString *ser = [_settings hudLayoutSerializedForApp:bid preset:hp];
        BOOL sameSer = (_lastAppliedHUDSerialized == ser) ||
                       (_lastAppliedHUDSerialized != nil && ser != nil &&
                        [_lastAppliedHUDSerialized isEqualToString:ser]);
        if (!_hasAppliedHUDConfig || hp != _lastAppliedHUDPreset || !sameSer) {
            _hasAppliedHUDConfig = YES;
            _lastAppliedHUDPreset = hp;
            _lastAppliedHUDSerialized = [ser copy];
            [_hudOverlay loadPreset:(kidock_hud_preset_t)hp serializedLayout:ser];
        }
    }
}

- (NSInteger)currentMaxDisplayFPS {
    UIScreen *scr = self.view.window.windowScene.screen ?: self.view.window.screen;
    if (!scr) {
        UIApplication *app = [UIApplication sharedApplication];
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.screen) {
                scr = ws.screen;
                if (ws.activationState == UISceneActivationStateForegroundActive) break;
            }
        }
    }
    if (!scr) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        scr = [UIScreen mainScreen];
#pragma clang diagnostic pop
    }
    NSInteger fps = scr ? scr.maximumFramesPerSecond : 0;
    return (fps > 0) ? fps : 60;
}

- (void)applyFrameRateCapForCurrentSettings {
    if (!_guestLaunched || _teardownDone) return;
    NSInteger maxFPS = [self currentMaxDisplayFPS];
    KiDockFrameRateCap cap = [_settings effectiveFPSCapForApp:_appEntry.bundleIdentifier
                                                maxDisplayFPS:maxFPS];
    id<KiDockRuntimeHostDelegate> del = self.runtimeDelegate;
    if ([del respondsToSelector:@selector(kidockShellSetFrameRateCap:forApp:fromController:)]) {
        [del kidockShellSetFrameRateCap:(uint32_t)cap forApp:_appEntry fromController:self];
    } else if ([del respondsToSelector:@selector(kidockShellSetFrameRateCap:forApp:)]) {
        [del kidockShellSetFrameRateCap:(uint32_t)cap forApp:_appEntry];
    }
}

- (void)applyCurrentSettingsAnimated:(BOOL)animated {
    if (!self.isViewLoaded) return;
    [self applyInputAndVirtualControlSettings];
    [self applyFrameRateCapForCurrentSettings];

    BOOL showHandle = _settings.showsCornerHandle && !_hudOverlay.isEditMode;
    _cornerHandleButton.hidden = !showHandle;
    _cornerHandleButton.userInteractionEnabled = showHandle;
    if (showHandle) {
        [self awakenCornerHandleAndScheduleFade];
    }

    [self updatePerfHUDVisibility];
    [self applySurfaceLayoutForCurrentSettings];

    if (animated) {
        [UIView animateWithDuration:0.20 animations:^{
            [self setNeedsStatusBarAppearanceUpdate];
            if (self.navigationController) {
                [self.navigationController setNeedsStatusBarAppearanceUpdate];
            }
        }];
    } else {
        [self setNeedsStatusBarAppearanceUpdate];
        if (self.navigationController) {
            [self.navigationController setNeedsStatusBarAppearanceUpdate];
        }
    }
    [self refreshActivePopoverIfShown];
}

- (void)awakenCornerHandleAndScheduleFade {
    if (_cornerHandleButton.hidden) return;
    uint64_t gen = ++_handleFadeGeneration;
    [UIView animateWithDuration:0.15 animations:^{
        self->_cornerHandleButton.alpha = kHandleActiveAlpha;
    }];
    __weak KiDockGuestHostViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kHandleFadeDelayS * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone || ss->_handleFadeGeneration != gen) return;
        if (ss->_activePopover != nil || ss->_cornerHandleButton.hidden) return;
        [UIView animateWithDuration:0.35 animations:^{
            ss->_cornerHandleButton.alpha = kHandleIdleAlpha;
        }];
    });
}

- (void)onCornerHandleHover:(UIHoverGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan || gr.state == UIGestureRecognizerStateChanged) {
        _handleFadeGeneration++;
        [UIView animateWithDuration:0.15 animations:^{
            self->_cornerHandleButton.alpha = kHandleActiveAlpha;
        }];
    } else if (gr.state == UIGestureRecognizerStateEnded || gr.state == UIGestureRecognizerStateCancelled) {
        [self awakenCornerHandleAndScheduleFade];
    }
}

- (void)onCornerHandleTapped {
    [self awakenCornerHandleAndScheduleFade];
    [self presentControlPopover];
}

- (void)onEdgeMenuSwipe:(UISwipeGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateRecognized || _teardownDone) return;
    CGPoint pt = [gr locationInView:self.view];
    CGSize sz = self.view.bounds.size;
    if (pt.x >= sz.width * 0.5 && pt.y <= fmax(180.0, sz.height * 0.40)) {
        [self presentControlPopover];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    (void)otherGestureRecognizer;
    return (gestureRecognizer == _edgeMenuSwipeGR);
}

/* --- Optional Draggable Perf HUD --- */

- (void)startPerfDisplayLinkIfNeeded {
    if (_perfDisplayLink || _teardownDone || _transientDetached) return;
    KiDockDisplayLinkProxy *proxy = [[KiDockDisplayLinkProxy alloc] init];
    proxy.target = self;
    proxy.selector = @selector(onPerfDisplayLinkTick:);
    _fpsWindowStart = 0.0;
    _fpsFrameCount = 0u;
    _perfDisplayLink = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(onDisplayLinkTick:)];
    [_perfDisplayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)stopPerfDisplayLink {
    if (_perfDisplayLink) {
        [_perfDisplayLink invalidate];
        _perfDisplayLink = nil;
    }
}

- (void)updatePerfHUDVisibility {
    BOOL show = _settings.effectiveShowPerformanceHUD && !_teardownDone;
    _perfHUDContainer.hidden = !show;
    _perfHUDContainer.userInteractionEnabled = show;
    if (show) {
        [self positionPerfHUDWithinSafeArea];
        [self updatePerfHUDLabelWithTelemetry:[[KiDockMemoryGuard sharedGuard] captureTelemetry]];
        [self startPerfDisplayLinkIfNeeded];
    } else {
        [self stopPerfDisplayLink];
    }
}

- (void)onPerfDisplayLinkTick:(CADisplayLink *)link {
    CFTimeInterval now = link.timestamp;
    if (_fpsWindowStart <= 0.0) {
        _fpsWindowStart = now;
        _fpsFrameCount = 0u;
        return;
    }
    _fpsFrameCount++;
    CFTimeInterval elapsed = now - _fpsWindowStart;
    if (elapsed >= 0.5) {
        _lastMeasuredFPS = (double)_fpsFrameCount / elapsed;
        _fpsWindowStart = now;
        _fpsFrameCount = 0u;
        [self updatePerfHUDLabelWithTelemetry:[[KiDockMemoryGuard sharedGuard] captureTelemetry]];
    }
}

- (void)updatePerfHUDLabelWithTelemetry:(kidock_memory_telemetry_t)telemetry {
    unsigned long long mb = (unsigned long long)((telemetry.phys_footprint_bytes + (512ULL * 1024ULL)) /
                                                 (1024ULL * 1024ULL));
    int fpsInt = (_lastMeasuredFPS > 0.5) ? (int)llround(_lastMeasuredFPS) : 0;
    NSString *text = (fpsInt > 0)
        ? [NSString stringWithFormat:@"%d FPS | %llu MB", fpsInt, mb]
        : [NSString stringWithFormat:@"-- FPS | %llu MB", mb];
    _perfHUDLabel.text = text;
    [_perfHUDLabel sizeToFit];
    CGFloat wantW = fmax(126.0, ceil(_perfHUDLabel.bounds.size.width) + 22.0);
    CGRect f = _perfHUDContainer.bounds;
    if (fabs(f.size.width - wantW) > 1.0) {
        _perfHUDContainer.bounds = CGRectMake(0.0, 0.0, wantW, 26.0);
        [self positionPerfHUDWithinSafeArea];
    }
    [self refreshActivePopoverIfShown];
}

- (void)positionPerfHUDWithinSafeArea {
    if (!self.isViewLoaded || !_perfHUDContainer) return;
    CGRect safe = self.view.safeAreaLayoutGuide.layoutFrame;
    if (safe.size.width < 1.0 || safe.size.height < 1.0) safe = self.view.bounds;
    CGSize pill = _perfHUDContainer.bounds.size;
    CGPoint raw = _perfHUDHasUserCenter
        ? _perfHUDCenter
        : CGPointMake(CGRectGetMinX(safe) + pill.width * 0.5 + 12.0,
                      CGRectGetMinY(safe) + pill.height * 0.5 + 10.0);
    kidock_hud_point_t clamped = kidock_clamp_hud_center(
        raw.x, raw.y, safe.origin.x, safe.origin.y, safe.size.width, safe.size.height,
        pill.width, pill.height, 8.0);
    _perfHUDCenter = CGPointMake((CGFloat)clamped.x, (CGFloat)clamped.y);
    _perfHUDContainer.center = _perfHUDCenter;
}

- (void)onPerfHUDPan:(UIPanGestureRecognizer *)gr {
    CGPoint tr = [gr translationInView:self.view];
    [gr setTranslation:CGPointZero inView:self.view];
    _perfHUDHasUserCenter = YES;
    _perfHUDCenter = CGPointMake(_perfHUDContainer.center.x + tr.x,
                                 _perfHUDContainer.center.y + tr.y);
    [self positionPerfHUDWithinSafeArea];
}

/* --- Touch Guide & Unified Popover --- */

- (void)presentTouchGuideAlert {
    if (_teardownDone || self.presentedViewController != nil) return;
    NSString *msg =
        @"Right-Click Gestures:\n"
        @"1. Two-finger tap anywhere on screen.\n"
        @"2. Two-finger drag for right-drag (or middle-drag in menu).\n"
        @"3. Hold one finger stationary for 350 ms.\n"
        @"4. Tap or hold a standalone HUD RMB button.\n\n"
        @"Scroll Wheel / MMB Widget:\n"
        @"Drag vertically to smooth scroll. Quick tap for middle-click (MMB). "
        @"Hold stationary for 250 ms to latch MMB, then drag to orbit or pan.";
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Touch & HUD Guide"
                                            message:msg
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak KiDockGuestHostViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Got It"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf.surfaceView becomeFirstResponder];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (NSString *)currentPointerStateLabel {
    if (_pointerLockEffective) return @"Locked";
    if (_wantsPointerLock) return @"Pending";
    return @"Free";
}

- (NSString *)formattedPopoverStatusSubtitle {
    NSString *mem = [[KiDockMemoryGuard sharedGuard] formattedStatusSummary] ?: @"";
    NSString *jitTag = @"Zero-JIT";
#if KIDOCK_ENABLE_JIT_AUTODETECT
    id<KiDockRuntimeHostDelegate> del = self.runtimeDelegate ?: [KiDockShellAppDelegate sharedRuntimeDelegate];
    if ([del respondsToSelector:@selector(kidockShellReprobeJITStatusWithCSFlags:)]) {
        KiDockJITStatus st = [del kidockShellReprobeJITStatusWithCSFlags:NULL];
        if (st == KiDockJITStatusActive) {
            jitTag = @"JIT";
        }
    }
#endif
    KiDockFrameRateCap effCap = [_settings effectiveFPSCapForApp:_appEntry.bundleIdentifier
                                                   maxDisplayFPS:[self currentMaxDisplayFPS]];
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:3u];
    if (mem.length > 0u) [parts addObject:mem];
    if (effCap != KiDockFrameRateCapAuto) {
        [parts addObject:[NSString stringWithFormat:@"%ld FPS", (long)effCap]];
    }
    [parts addObject:jitTag];
    return [parts componentsJoinedByString:@" | "];
}

- (uint64_t)activeSymbolMissSessionID {
    id<KiDockRuntimeHostDelegate> del = self.runtimeDelegate ?: [KiDockShellAppDelegate sharedRuntimeDelegate];
    if ([del respondsToSelector:@selector(kidockShellActiveSymbolMissSessionIDForApp:fromController:)]) {
        return [del kidockShellActiveSymbolMissSessionIDForApp:_appEntry fromController:self];
    }
    return 0ULL;
}

- (void)presentMissingSymbolsSheetWithDLError:(nullable NSString *)dlerrorString
                           includeSessionRing:(BOOL)includeSessionRing {
    if (_teardownDone || self.presentedViewController != nil) return;
    uint64_t sid = includeSessionRing ? [self activeSymbolMissSessionID] : 0ULL;
    KiDockSymbolReport *report =
        [KiDockSymbolReport reportForCurrentEnvironmentWithDLErrorString:dlerrorString
                                                               sessionID:sid];
    __weak KiDockGuestHostViewController *weakSelf = self;
    UINavigationController *modal =
        [KiDockSymbolReportViewController wrappedModalWithReport:report
                                                    onDidDismiss:^{
            [weakSelf awakenCornerHandleAndScheduleFade];
            [weakSelf.surfaceView becomeFirstResponder];
        }];
    [self presentViewController:modal animated:YES completion:nil];
}

- (void)onInspectMissingSymbolsTapped {
    [self presentMissingSymbolsSheetWithDLError:_lastLaunchDLError includeSessionRing:YES];
}

- (void)refreshActivePopoverIfShown {
    KiDockControlPopoverViewController *pop = _activePopover;
    if (!pop) return;
    pop.maxDisplayFPS = [self currentMaxDisplayFPS];
    pop.statusSubtitle = [self formattedPopoverStatusSubtitle];
    pop.pointerStateLabel = [self currentPointerStateLabel];
    pop.statusBarHidden = _settings.hideStatusBarInFullscreen;
    pop.softKeyboardVisible = _softKeyboard.isKeyboardVisible;
    pop.perfHUDEnabled = _settings.effectiveShowPerformanceHUD;
    [pop refreshTitles];
}

- (void)presentControlPopover {
    if (_teardownDone || self.presentedViewController != nil) return;
    if (_hudOverlay.isEditMode) [_hudOverlay commitEditsAndExit];

    KiDockControlPopoverViewController *pop =
        [[KiDockControlPopoverViewController alloc] initWithSettings:_settings appEntry:_appEntry];
    pop.appTitle = _appEntry.displayName ?: @"KiDock";
    pop.maxDisplayFPS = [self currentMaxDisplayFPS];
    pop.statusSubtitle = [self formattedPopoverStatusSubtitle];
    pop.pointerStateLabel = [self currentPointerStateLabel];
    pop.statusBarHidden = _settings.hideStatusBarInFullscreen;
    pop.softKeyboardVisible = _softKeyboard.isKeyboardVisible;
    pop.perfHUDEnabled = _settings.effectiveShowPerformanceHUD;
    pop.modalPresentationStyle = UIModalPresentationPopover;

    __weak KiDockGuestHostViewController *weakSelf = self;
    pop.onFPSCapChanged = ^(KiDockFrameRateCap cap) {
        (void)cap;
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss) return;
        [ss applyFrameRateCapForCurrentSettings];
        [ss refreshActivePopoverIfShown];
    };
    pop.onTogglePointerLock = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss) return;
        [ss setGuestPointerLockRequested:!ss->_wantsPointerLock];
        [ss refreshActivePopoverIfShown];
    };
    pop.onToggleStatusBar = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss) return;
        ss->_settings.hideStatusBarInFullscreen = !ss->_settings.hideStatusBarInFullscreen;
    };
    pop.onEditHUDLayout = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        [ss->_softKeyboard hideKeyboard];
        [ss->_hudOverlay setEditMode:YES];
    };
    pop.onToggleSoftKeyboard = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        [ss->_softKeyboard toggleKeyboard];
    };
    pop.onShowTouchGuide = ^{
        [weakSelf presentTouchGuideAlert];
    };
    pop.onTogglePerfHUD = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss) return;
        ss->_settings.showPerformanceHUD = !ss->_settings.effectiveShowPerformanceHUD;
    };
    pop.onInspectMissingSymbols = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        [ss presentMissingSymbolsSheetWithDLError:ss->_lastLaunchDLError includeSessionRing:YES];
    };
    pop.onOpenSettings = ^{
        KiDockGuestHostViewController *ss = weakSelf;
        if (!ss || ss->_teardownDone) return;
        UINavigationController *modal =
            [KiDockSettingsViewController wrappedModalWithSettings:ss->_settings
                                                          appEntry:ss->_appEntry
                                                      onDidDismiss:^{
                [weakSelf awakenCornerHandleAndScheduleFade];
                [weakSelf.surfaceView becomeFirstResponder];
            }];
        [ss presentViewController:modal animated:YES completion:nil];
    };
    pop.onCloseApp = ^{
        [weakSelf onCloseTapped];
    };

    UIPopoverPresentationController *ppc = pop.popoverPresentationController;
    ppc.delegate = self;
    ppc.permittedArrowDirections = UIPopoverArrowDirectionUp;
    if (!_cornerHandleButton.hidden) {
        ppc.sourceView = _cornerHandleButton;
        ppc.sourceRect = _cornerHandleButton.bounds;
    } else {
        ppc.sourceView = self.view;
        CGRect safe = self.view.safeAreaLayoutGuide.layoutFrame;
        ppc.sourceRect = CGRectMake(CGRectGetMaxX(safe) - 36.0, CGRectGetMinY(safe) + 8.0, 28.0, 12.0);
    }
    _activePopover = pop;
    [self presentViewController:pop animated:YES completion:nil];
}

- (UIModalPresentationStyle)adaptivePresentationStyleForPresentationController:(UIPresentationController *)controller {
    (void)controller;
    return UIModalPresentationNone;
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;
    [self awakenCornerHandleAndScheduleFade];
    [_surfaceView becomeFirstResponder];
}

/* --- Navigation Bar & Interactive Pop Suppression --- */

static UIGestureRecognizer * _Nullable nav_content_pop_recognizer(UINavigationController *nav) {
    SEL sel = NSSelectorFromString(@"interactiveContentPopGestureRecognizer");
    if (!nav || ![nav respondsToSelector:sel]) return nil;
    return ((UIGestureRecognizer *(*)(id, SEL))objc_msgSend)(nav, sel);
}

- (void)suppressNavigationChromeAndInteractivePop {
    UINavigationController *nav = self.navigationController;
    if (!nav) return;
    UIGestureRecognizer *contentPop = nav_content_pop_recognizer(nav);
    if (!_savedNavStateValid) {
        _savedNavBarHidden = nav.navigationBarHidden;
        _savedInteractivePopEnabled = nav.interactivePopGestureRecognizer
                                          ? nav.interactivePopGestureRecognizer.enabled : YES;
        _savedInteractiveContentPopEnabled = contentPop ? contentPop.enabled : YES;
        _savedNavStateValid = YES;
    }
    self.navigationItem.hidesBackButton = YES;
    [nav setNavigationBarHidden:YES animated:NO];
    if (nav.interactivePopGestureRecognizer) nav.interactivePopGestureRecognizer.enabled = NO;
    if (contentPop) contentPop.enabled = NO;
}

- (void)restoreNavigationChromeAndInteractivePop {
    if (!_savedNavStateValid) return;
    UINavigationController *nav = self.navigationController;
    _savedNavStateValid = NO;
    if (!nav) return;
    [nav setNavigationBarHidden:_savedNavBarHidden animated:NO];
    if (nav.interactivePopGestureRecognizer) {
        nav.interactivePopGestureRecognizer.enabled = _savedInteractivePopEnabled;
    }
    UIGestureRecognizer *contentPop = nav_content_pop_recognizer(nav);
    if (contentPop) contentPop.enabled = _savedInteractiveContentPopEnabled;
}

/* --- Surface Metrics & View Lifecycle --- */

- (void)reportSurfaceMetricsIfChanged {
    if (!_guestLaunched || _teardownDone || !_surfaceView) return;
    CGSize sz = _surfaceView.bounds.size;
    if (sz.width < 1.0 || sz.height < 1.0) return;
    UIScreen *scr = self.view.window.windowScene.screen ?: self.view.window.screen;
    CGFloat scale = (scr && scr.scale > 0.0) ? scr.scale : 2.0;
    double hz = (scr && scr.maximumFramesPerSecond > 0) ? (double)scr.maximumFramesPerSecond : 60.0;
    if (fabs(sz.width - _lastReportedSurfaceSize.width) < 0.5 &&
        fabs(sz.height - _lastReportedSurfaceSize.height) < 0.5 &&
        fabs(scale - _lastReportedSurfaceScale) < 1e-3 &&
        fabs(hz - _lastReportedRefreshHz) < 0.1) {
        return;
    }
    BOOL hzChanged = fabs(hz - _lastReportedRefreshHz) >= 0.1;
    _lastReportedSurfaceSize = sz;
    _lastReportedSurfaceScale = scale;
    _lastReportedRefreshHz = hz;
    id<KiDockRuntimeHostDelegate> del = self.runtimeDelegate;
    if ([del respondsToSelector:@selector(kidockShellSurfaceDidResize:scale:refreshHz:forApp:fromController:)]) {
        [del kidockShellSurfaceDidResize:sz scale:scale refreshHz:hz forApp:_appEntry fromController:self];
    } else if ([del respondsToSelector:@selector(kidockShellSurfaceDidResize:scale:refreshHz:forApp:)]) {
        [del kidockShellSurfaceDidResize:sz scale:scale refreshHz:hz forApp:_appEntry];
    }
    if (hzChanged) {
        [self applyFrameRateCapForCurrentSettings];
        [self refreshActivePopoverIfShown];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self suppressNavigationChromeAndInteractivePop];
    [self setNeedsStatusBarAppearanceUpdate];
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self applySurfaceLayoutForCurrentSettings];
    if (!_perfHUDContainer.hidden) {
        [self positionPerfHUDWithinSafeArea];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    self.attachedSceneSessionID = self.view.window.windowScene.session.persistentIdentifier;
    [KiDockShellAppDelegate registerActiveGuestHost:self];
    [_surfaceView becomeFirstResponder];
    if (self.mouseBindingEligible) {
        [_surfaceView attachInputBridge];
        [_surfaceView.inputBridge syncScenePointerLockState:self.view.window.windowScene];
    }
    if ([self hasFocusedSceneWindow]) {
        [KiDockShellAppDelegate setActiveMenuBridge:_menuBridge];
    }
    [self awakenCornerHandleAndScheduleFade];
    [self launchGuestIfNeeded];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_hudOverlay cancelAllActiveControls];
    [_softKeyboard hideKeyboard];
    [_surfaceView.inputBridge releaseAllHeldInputs];
    [KiDockShellAppDelegate clearActiveMenuBridgeIfMatching:_menuBridge];
    if (!_transientDetached && (self.isMovingFromParentViewController || self.isBeingDismissed)) {
        [self restoreNavigationChromeAndInteractivePop];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (!_transientDetached && (self.isMovingFromParentViewController || self.isBeingDismissed)) {
        [self teardownGuestIfNeeded];
    }
}

- (void)detachForTransientSceneDisconnect {
    if (_teardownDone) return;
    _transientDetached = YES;
    _hudOverlay.guestLive = NO;
    [_hudOverlay cancelAllActiveControls];
    [_softKeyboard hideKeyboard];
    [_surfaceView detachInputBridge];
    [self stopPerfDisplayLink];
    [self removeSceneAndWindowObservers];
    [KiDockShellAppDelegate clearActiveMenuBridgeIfMatching:_menuBridge];
}

- (void)reattachAfterSceneReconnect {
    if (_teardownDone) return;
    _transientDetached = NO;
    NSString *sid = self.view.window.windowScene.session.persistentIdentifier;
    if (sid.length > 0u) {
        self.attachedSceneSessionID = sid;
    }
    [self installSceneAndWindowObservers];
    if (self.mouseBindingEligible) {
        [self applyInputAndVirtualControlSettings];
        [self applyFrameRateCapForCurrentSettings];
        _hudOverlay.guestLive = YES;
        [_surfaceView attachInputBridge];
        [_surfaceView.inputBridge syncScenePointerLockState:self.view.window.windowScene];
    }
    [self updatePerfHUDVisibility];
    [self applySurfaceLayoutForCurrentSettings];
    [self awakenCornerHandleAndScheduleFade];
}

- (void)teardownGuestIfNeeded {
    if (_teardownDone) return;
    _teardownDone = YES;

    [self restoreNavigationChromeAndInteractivePop];
    _hudOverlay.guestLive = NO;
    [_hudOverlay teardown];
    [_softKeyboard detach];
    [self stopPerfDisplayLink];
    [_surfaceView detachInputBridge];
    [_menuBridge clearMenu];
    [KiDockShellAppDelegate clearActiveMenuBridgeIfMatching:_menuBridge];

    if (self.presentedViewController != nil && !self.presentedViewController.isBeingDismissed) {
        [self dismissViewControllerAnimated:NO completion:nil];
    }

    if (_memoryObserverToken != 0u) {
        [[KiDockMemoryGuard sharedGuard] removeObserverWithToken:_memoryObserverToken];
        _memoryObserverToken = 0u;
    }
    if (_settingsObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_settingsObs];
        _settingsObs = nil;
    }
    if (_jitObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_jitObs];
        _jitObs = nil;
    }
    [self removeSceneAndWindowObservers];
    [KiDockShellAppDelegate unregisterActiveGuestHost:self];

    if (_guestLaunched) {
        _guestLaunched = NO;
        id<KiDockRuntimeHostDelegate> del = self.runtimeDelegate;
        if ([del respondsToSelector:@selector(kidockShellRequestCloseApp:fromController:)]) {
            [del kidockShellRequestCloseApp:_appEntry fromController:self];
        } else if ([del respondsToSelector:@selector(kidockShellRequestCloseApp:)]) {
            [del kidockShellRequestCloseApp:_appEntry];
        }
    }
}

- (void)guestProcessDidExitWithStatus:(int)status {
    _guestLaunched = NO;
    _hudOverlay.guestLive = NO;
    [_hudOverlay teardown];
    [_softKeyboard hideKeyboard];
    [_surfaceView detachInputBridge];
    [_menuBridge clearMenu];
    if (_transientDetached && self.attachedSceneSessionID.length > 0u) {
        [KiDockShellAppDelegate discardDetachedGuestHostForSceneSessionIdentifier:self.attachedSceneSessionID];
        return;
    }
    if (!_teardownDone) {
        _statusLabel.hidden = NO;
        _statusLabel.text = [NSString stringWithFormat:@"%@ exited (status %d)",
                             _appEntry.displayName ?: @"App", status];
    }
}

- (void)dealloc {
    [self teardownGuestIfNeeded];
}

- (void)launchGuestIfNeeded {
    if (_guestLaunched || _launchVerifying || _teardownDone) return;
    id<KiDockRuntimeHostDelegate> del = self.runtimeDelegate;
    if (!del) {
        _statusLabel.hidden = NO;
        _statusLabel.text = [NSString stringWithFormat:@"%@ (runtime delegate not attached)",
                             _appEntry.displayName ?: @"Guest"];
        return;
    }

    _launchVerifying = YES;
    if (![KiDockShellAppDelegate tryBeginGuestLaunchForHost:self]) {
        _launchVerifying = NO;
        _statusLabel.hidden = NO;
        _statusLabel.text = @"Cache cleanup in progress; please retry launch once finished.";
        return;
    }
    _statusLabel.hidden = NO;
    _statusLabel.text = [NSString stringWithFormat:@"Verifying %@...", _appEntry.displayName ?: @"App"];
    NSURL *bundleURL = _appEntry.bundleURL;
    NSString *expectedBundleID = _appEntry.bundleIdentifier;
    __weak KiDockGuestHostViewController *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        KiDockAppEntry *verified = [KiDockAppCatalog verifyBundleAtURL:bundleURL
                                              expectedBundleIdentifier:expectedBundleID];
        CFRunLoopRef mainRL = CFRunLoopGetMain();
        CFRunLoopPerformBlock(mainRL, kCFRunLoopCommonModes, ^{
            KiDockGuestHostViewController *ss = weakSelf;
            if (!ss) return;
            ss->_launchVerifying = NO;
            if (ss->_teardownDone || ss->_guestLaunched) return;
            if (!verified || ![verified.bundleIdentifier isEqualToString:ss->_appEntry.bundleIdentifier]) {
                ss->_statusLabel.hidden = NO;
                ss->_statusLabel.text = @"Launch blocked: bundle failed containment or identity verification.";
                return;
            }
            id<KiDockRuntimeHostDelegate> curDel = ss.runtimeDelegate;
            if (!curDel) {
                ss->_statusLabel.hidden = NO;
                ss->_statusLabel.text = [NSString stringWithFormat:@"%@ (runtime delegate not attached)",
                                         ss->_appEntry.displayName ?: @"Guest"];
                return;
            }
            ss->_appEntry = verified;
            [ss applySurfaceLayoutForCurrentSettings];

            NSError *err = nil;
            BOOL ok = [curDel kidockShellLaunchApp:ss->_appEntry
                                     inSurfaceView:ss->_surfaceView
                                    hostController:ss
                                             error:&err];

            if (ok) {
                ss->_guestLaunched = YES;
                ss->_statusLabel.hidden = YES;
                ss->_reportSymbolsButton.hidden = YES;
                ss->_lastLaunchDLError = nil;
                /* Attach input bridge and virtual gamepad ONLY after launch succeeds so rejected scenes stay isolated. */
                [ss applyInputAndVirtualControlSettings];
                [ss applyFrameRateCapForCurrentSettings];
                ss->_hudOverlay.guestLive = YES;
                [ss->_surfaceView attachInputBridge];
                [ss->_surfaceView.inputBridge syncScenePointerLockState:ss.view.window.windowScene];
                if (ss->_settings.defaultPointerMode == KiDockDefaultPointerModeLocked) {
                    [ss setGuestPointerLockRequested:YES];
                }
                [ss reportSurfaceMetricsIfChanged];
            } else {
                ss->_hudOverlay.guestLive = NO;
                [ss->_hudOverlay teardown];
                [ss->_surfaceView detachInputBridge];
                ss->_statusLabel.hidden = NO;
                NSString *errDesc = err.localizedDescription ?: @"unknown error";
                ss->_statusLabel.text = [NSString stringWithFormat:@"Launch failed: %@", errDesc];
                uint64_t missSid = [ss activeSymbolMissSessionID];
                BOOL isSymbolFailure = (err.code == 6) ||
                    ([KiDockSymbolReport parseEntriesFromDLErrorString:errDesc].count > 0u) ||
                    (missSid != 0ULL && kidock_symbol_miss_ring_count_for_session(missSid) > 0u);
                ss->_lastLaunchDLError = isSymbolFailure ? [errDesc copy] : nil;
                ss->_reportSymbolsButton.hidden = !isSymbolFailure;
            }
        });
        CFRunLoopWakeUp(mainRL);
    });
}

- (void)setGuestPointerLockRequested:(BOOL)requested {
    _wantsPointerLock = requested;
    [_surfaceView.inputBridge setPointerLockRequested:requested];
    [self setNeedsUpdateOfPrefersPointerLocked];
    [self refreshActivePopoverIfShown];
}

- (void)refreshMemoryStatusSummary {
    [self updatePerfHUDLabelWithTelemetry:[[KiDockMemoryGuard sharedGuard] captureTelemetry]];
}

- (void)updateGuestMainMenu:(nullable id)guestNSMenu {
    [_menuBridge setGuestMainMenu:guestNSMenu];
    KiDockMenuBridge *currentActive = [KiDockShellAppDelegate activeMenuBridge];
    if ((currentActive == nil || currentActive == _menuBridge) && [self hasFocusedSceneWindow]) {
        [KiDockShellAppDelegate setActiveMenuBridge:_menuBridge];
    }
}

- (void)onCloseTapped {
    _explicitCloseRequested = YES;
    if (self.navigationController && self.navigationController.viewControllers.count > 1u) {
        if (self.presentedViewController && !self.presentedViewController.isBeingDismissed) {
            [self dismissViewControllerAnimated:NO completion:nil];
        }
        [self teardownGuestIfNeeded];
        [self.navigationController popViewControllerAnimated:YES];
    } else if (self.presentingViewController) {
        UIViewController *presenter = self.presentingViewController;
        [self teardownGuestIfNeeded];
        /* Dismiss from presenter so any child popover/settings sheet closes alongside this host. */
        [presenter dismissViewControllerAnimated:YES completion:nil];
    } else {
        if (self.presentedViewController && !self.presentedViewController.isBeingDismissed) {
            [self dismissViewControllerAnimated:NO completion:nil];
        }
        UIWindowScene *ws = self.view.window.windowScene;
        if (ws && ws.session) {
            __weak KiDockGuestHostViewController *weakSelf = self;
            [[UIApplication sharedApplication]
                requestSceneSessionDestruction:ws.session
                                       options:nil
                                  errorHandler:^(NSError * _Nonnull err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    KiDockGuestHostViewController *ss = weakSelf;
                    if (!ss || ss->_teardownDone) return;
                    ss->_explicitCloseRequested = NO;
                    ss->_statusLabel.hidden = NO;
                    ss->_statusLabel.text = [NSString stringWithFormat:@"Could not close window: %@",
                                             err.localizedDescription ?: @"request declined"];
                });
            }];
        } else {
            [self teardownGuestIfNeeded];
        }
    }
}

- (void)kidockInputBridgeDidChangePointerLockRequested:(BOOL)requested
                                             effective:(BOOL)effective {
    BOOL reqChanged = (_wantsPointerLock != requested);
    _wantsPointerLock = requested;
    _pointerLockEffective = effective;
    if (reqChanged) {
        [self setNeedsUpdateOfPrefersPointerLocked];
    }
    [self refreshActivePopoverIfShown];
}

@end
