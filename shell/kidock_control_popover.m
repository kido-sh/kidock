/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Compact in-app control popover with live touch mode, sensitivity sliders,
 * virtual controls toggles, and automatic per-app persistence.
 */
#import "kidock_control_popover.h"

#if TARGET_OS_IPHONE
#include <math.h>

static UIButton *make_pop_button(NSString *title,
                                 UIColor *fgColor,
                                 UIColor *bgColor,
                                 BOOL destructive) {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.title = title;
    cfg.baseForegroundColor = fgColor;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(0.0, 12.0, 0.0, 12.0);
    UIFont *font = [UIFont systemFontOfSize:13.5
                                     weight:(destructive ? UIFontWeightSemibold : UIFontWeightMedium)];
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(
        NSDictionary<NSAttributedStringKey, id> *incoming) {
        NSMutableDictionary<NSAttributedStringKey, id> *out = [incoming mutableCopy];
        out[NSFontAttributeName] = font;
        return out;
    };
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.backgroundColor = bgColor;
    btn.layer.cornerRadius = 9.0;
    btn.clipsToBounds = YES;
    btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [btn.heightAnchor constraintEqualToConstant:36.0].active = YES;
    return btn;
}

static void set_pop_button_title(UIButton * _Nullable btn, NSString *title) {
    if (!btn) return;
    UIButtonConfiguration *cfg = btn.configuration;
    if (cfg) {
        cfg.title = title;
        btn.configuration = cfg;
    } else {
        [btn setTitle:title forState:UIControlStateNormal];
    }
}

static UILabel *make_section_label(NSString *text) {
    UILabel *lbl = [[UILabel alloc] init];
    lbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    lbl.textColor = [UIColor colorWithWhite:0.62 alpha:1.0];
    lbl.text = text;
    return lbl;
}

static NSInteger popover_screen_max_fps(UIView * _Nullable view, NSInteger explicitFPS) {
    if (explicitFPS > 0) return explicitFPS;
    UIScreen *scr = view.window.windowScene.screen ?: view.window.screen;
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

@implementation KiDockControlPopoverViewController {
    UILabel *_subtitleLabel;

    UISegmentedControl *_touchModeSeg;
    UILabel *_pointerSensLabel;
    UISlider *_pointerSensSlider;
    UILabel *_scrollSensLabel;
    UISlider *_scrollSensSlider;
    UISwitch *_naturalScrollSwitch;

    UISegmentedControl *_hudPresetSeg;
    UISegmentedControl *_twoFingerDragSeg;
    UISegmentedControl *_pinchZoomSeg;

    UISegmentedControl *_fpsCapSeg;
    int _fpsCapOptions[4];
    size_t _fpsCapOptionCount;

    UIButton *_editLayoutBtn;
    UIButton *_keyboardBtn;
    UIButton *_touchGuideBtn;
    UIButton *_pointerBtn;
    UIButton *_statusBarBtn;
    UIButton *_perfHUDBtn;
}

- (instancetype)initWithSettings:(KiDockSettings *)settings
                        appEntry:(nullable KiDockAppEntry *)appEntry {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _settings = settings ?: [KiDockSettings sharedSettings];
    _appEntry = appEntry;
    return self;
}

- (NSString *)activeAppID {
    return _appEntry.bundleIdentifier ?: @"";
}

- (UIView *)makeLabeledRow:(NSString *)title control:(UIView *)control {
    UILabel *lbl = [[UILabel alloc] init];
    lbl.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    lbl.textColor = [UIColor whiteColor];
    lbl.text = title;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[lbl, control]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.distribution = UIStackViewDistributionEqualSpacing;
    row.spacing = 8.0;
    return row;
}

- (UIView *)makeSliderBlock:(NSString *)title
                        min:(float)minVal
                        max:(float)maxVal
                      value:(float)curVal
                     action:(SEL)action
                   outLabel:(UILabel * __strong _Nonnull * _Nonnull)outLabel
                  outSlider:(UISlider * __strong _Nonnull * _Nonnull)outSlider {
    UILabel *titleLbl = [[UILabel alloc] init];
    titleLbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    titleLbl.textColor = [UIColor whiteColor];
    titleLbl.text = title;

    UILabel *valLbl = [[UILabel alloc] init];
    valLbl.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightSemibold];
    valLbl.textColor = [UIColor colorWithRed:0.45 green:0.75 blue:1.0 alpha:1.0];
    valLbl.text = [NSString stringWithFormat:@"%.2fx", (double)curVal];

    UIStackView *hdr = [[UIStackView alloc] initWithArrangedSubviews:@[titleLbl, valLbl]];
    hdr.axis = UILayoutConstraintAxisHorizontal;
    hdr.distribution = UIStackViewDistributionEqualSpacing;

    UISlider *sl = [[UISlider alloc] init];
    sl.minimumValue = minVal;
    sl.maximumValue = maxVal;
    sl.value = curVal;
    sl.continuous = YES;
    [sl addTarget:self action:action forControlEvents:UIControlEventValueChanged];

    UIStackView *blk = [[UIStackView alloc] initWithArrangedSubviews:@[hdr, sl]];
    blk.axis = UILayoutConstraintAxisVertical;
    blk.spacing = 2.0;

    *outLabel = valLbl;
    *outSlider = sl;
    return blk;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithRed:0.09 green:0.10 blue:0.13 alpha:0.96];
    self.preferredContentSize = CGSizeMake(322.0, 628.0);

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    [self.view addSubview:scroll];

    UILabel *titleLbl = [[UILabel alloc] init];
    titleLbl.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    titleLbl.textColor = [UIColor whiteColor];
    titleLbl.text = self.appTitle.length > 0u ? self.appTitle : @"KiDock";

    _subtitleLabel = [[UILabel alloc] init];
    _subtitleLabel.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightRegular];
    _subtitleLabel.textColor = [UIColor colorWithWhite:0.70 alpha:1.0];
    _subtitleLabel.text = self.statusSubtitle ?: @"";

    /* Touch & Sensitivity section */
    UILabel *touchSec = make_section_label(@"TOUCH & SENSITIVITY");
    _touchModeSeg = [[UISegmentedControl alloc] initWithItems:@[@"Trackpad", @"Direct"]];
    [_touchModeSeg addTarget:self action:@selector(onTouchModeChanged:)
            forControlEvents:UIControlEventValueChanged];

    UIView *ptrSliderBlk = [self makeSliderBlock:@"Pointer Sensitivity"
                                             min:0.25f max:2.0f value:1.0f
                                          action:@selector(onPointerSensChanged:)
                                        outLabel:&_pointerSensLabel
                                       outSlider:&_pointerSensSlider];
    UIView *scrSliderBlk = [self makeSliderBlock:@"Scroll Speed"
                                             min:0.25f max:2.5f value:1.0f
                                          action:@selector(onScrollSensChanged:)
                                        outLabel:&_scrollSensLabel
                                       outSlider:&_scrollSensSlider];

    _naturalScrollSwitch = [[UISwitch alloc] init];
    [_naturalScrollSwitch addTarget:self action:@selector(onNaturalScrollChanged:)
                   forControlEvents:UIControlEventValueChanged];
    UIView *natRow = [self makeLabeledRow:@"Natural Scrolling" control:_naturalScrollSwitch];

    _twoFingerDragSeg = [[UISegmentedControl alloc] initWithItems:@[@"Right", @"Middle"]];
    [_twoFingerDragSeg addTarget:self action:@selector(onTwoFingerDragChanged:)
                forControlEvents:UIControlEventValueChanged];
    UIView *twoFRow = [self makeLabeledRow:@"2-Finger Drag" control:_twoFingerDragSeg];

    _pinchZoomSeg = [[UISegmentedControl alloc] initWithItems:@[@"Magnify", @"Scroll"]];
    [_pinchZoomSeg addTarget:self action:@selector(onPinchZoomChanged:)
            forControlEvents:UIControlEventValueChanged];
    UIView *pinchRow = [self makeLabeledRow:@"Pinch Zoom" control:_pinchZoomSeg];

    /* HUD & Keyboard section */
    UILabel *hudSec = make_section_label(@"HUD CONTROLS & KEYBOARD");
    _hudPresetSeg = [[UISegmentedControl alloc] initWithItems:@[@"Off", @"Desktop Mouse", @"Gamepad"]];
    [_hudPresetSeg addTarget:self action:@selector(onHUDPresetChanged:)
            forControlEvents:UIControlEventValueChanged];

    UIColor *rowBg = [UIColor colorWithWhite:1.0 alpha:0.08];
    _editLayoutBtn = make_pop_button(@"Edit Layout", [UIColor whiteColor],
                                     [UIColor colorWithRed:0.16 green:0.42 blue:0.82 alpha:0.65], NO);
    [_editLayoutBtn addTarget:self action:@selector(onEditLayoutTapped)
             forControlEvents:UIControlEventTouchUpInside];

    _keyboardBtn = make_pop_button(@"Keyboard: Hidden", [UIColor whiteColor], rowBg, NO);
    [_keyboardBtn addTarget:self action:@selector(onKeyboardTapped)
           forControlEvents:UIControlEventTouchUpInside];

    _touchGuideBtn = make_pop_button(@"Touch Guide", [UIColor whiteColor], rowBg, NO);
    [_touchGuideBtn addTarget:self action:@selector(onTouchGuideTapped)
             forControlEvents:UIControlEventTouchUpInside];

    /* Host Controls section */
    UILabel *hostSec = make_section_label(@"DISPLAY & SESSION");
    _fpsCapSeg = [[UISegmentedControl alloc] init];
    [_fpsCapSeg addTarget:self action:@selector(onFPSCapSegmentChanged:)
         forControlEvents:UIControlEventValueChanged];
    [self syncFPSCapSegmentsForMaxFPS:popover_screen_max_fps(self.view, self.maxDisplayFPS)];
    UIView *fpsRow = [self makeLabeledRow:@"Frame Rate" control:_fpsCapSeg];

    _pointerBtn = make_pop_button(@"", [UIColor whiteColor], rowBg, NO);
    [_pointerBtn addTarget:self action:@selector(onPointerTapped) forControlEvents:UIControlEventTouchUpInside];

    _statusBarBtn = make_pop_button(@"", [UIColor whiteColor], rowBg, NO);
    [_statusBarBtn addTarget:self action:@selector(onStatusBarTapped) forControlEvents:UIControlEventTouchUpInside];

    _perfHUDBtn = make_pop_button(@"", [UIColor whiteColor], rowBg, NO);
    [_perfHUDBtn addTarget:self action:@selector(onPerfHUDTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *symbolsBtn = make_pop_button(@"Inspect Missing Symbols...", [UIColor whiteColor], rowBg, NO);
    [symbolsBtn addTarget:self action:@selector(onInspectSymbolsTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *settingsBtn = make_pop_button(@"All Settings...", [UIColor whiteColor], rowBg, NO);
    [settingsBtn addTarget:self action:@selector(onSettingsTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *closeBtn = make_pop_button(@"Return to Launcher / Close App",
                                         [UIColor systemRedColor],
                                         [UIColor colorWithRed:0.35 green:0.09 blue:0.11 alpha:0.65],
                                         YES);
    [closeBtn addTarget:self action:@selector(onCloseTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        titleLbl, _subtitleLabel,
        hudSec, _hudPresetSeg, _editLayoutBtn, _keyboardBtn, _touchGuideBtn,
        touchSec, _touchModeSeg, ptrSliderBlk, scrSliderBlk, natRow, twoFRow, pinchRow,
        hostSec, fpsRow, _pointerBtn, _statusBarBtn, _perfHUDBtn, symbolsBtn, settingsBtn, closeBtn
    ]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8.0;
    [stack setCustomSpacing:2.0 afterView:titleLbl];
    [stack setCustomSpacing:10.0 afterView:_subtitleLabel];
    [stack setCustomSpacing:12.0 afterView:_touchGuideBtn];
    [stack setCustomSpacing:12.0 afterView:pinchRow];
    [scroll addSubview:stack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],

        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:12.0],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-14.0],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:12.0],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-12.0],
    ]];

    [self refreshTitles];
}

- (void)syncFPSCapSegmentsForMaxFPS:(NSInteger)maxFPS {
    if (!_fpsCapSeg) return;
    int caps[4] = {0, 0, 0, 0};
    size_t cnt = kidock_settings_fps_cap_options((int)maxFPS, caps, 4u);
    BOOL same = (cnt == _fpsCapOptionCount);
    for (size_t i = 0u; same && i < cnt; i++) {
        if (_fpsCapOptions[i] != caps[i]) same = NO;
    }
    if (!same) {
        [_fpsCapSeg removeAllSegments];
        for (size_t i = 0u; i < cnt; i++) {
            _fpsCapOptions[i] = caps[i];
            NSString *title = (caps[i] == KiDockFrameRateCapAuto)
                ? @"Auto"
                : [NSString stringWithFormat:@"%d", caps[i]];
            [_fpsCapSeg insertSegmentWithTitle:title atIndex:(NSUInteger)i animated:NO];
        }
        _fpsCapOptionCount = cnt;
    }
}

- (void)refreshTitles {
    NSString *bid = [self activeAppID];
    NSURL *burl = _appEntry.bundleURL;
    NSInteger effMaxFPS = popover_screen_max_fps(self.view, self.maxDisplayFPS);

    if (_fpsCapSeg) {
        [self syncFPSCapSegmentsForMaxFPS:effMaxFPS];
        KiDockFrameRateCap effCap = [_settings effectiveFPSCapForApp:bid maxDisplayFPS:effMaxFPS];
        NSInteger selIdx = 0;
        for (size_t i = 0u; i < _fpsCapOptionCount; i++) {
            if (_fpsCapOptions[i] == (int)effCap) {
                selIdx = (NSInteger)i;
                break;
            }
        }
        _fpsCapSeg.selectedSegmentIndex = selIdx;
    }

    if (_touchModeSeg) {
        KiDockTouchMode effMode = [_settings effectiveTouchModeForApp:bid bundleURL:burl];
        _touchModeSeg.selectedSegmentIndex = (effMode == KiDockTouchModeDirect) ? 1 : 0;
    }
    if (_pointerSensSlider && !_pointerSensSlider.isTracking) {
        double ps = [_settings pointerSensitivityForApp:bid];
        _pointerSensSlider.value = (float)ps;
        _pointerSensLabel.text = [NSString stringWithFormat:@"%.2fx", ps];
    }
    if (_scrollSensSlider && !_scrollSensSlider.isTracking) {
        double ss = [_settings scrollSensitivityForApp:bid];
        _scrollSensSlider.value = (float)ss;
        _scrollSensLabel.text = [NSString stringWithFormat:@"%.2fx", ss];
    }
    if (_naturalScrollSwitch) {
        _naturalScrollSwitch.on = [_settings naturalScrollForApp:bid];
    }
    if (_twoFingerDragSeg) {
        KiDockTwoFingerDragAction act = [_settings twoFingerDragActionForApp:bid];
        _twoFingerDragSeg.selectedSegmentIndex = (act == KiDockTwoFingerDragMiddle) ? 1 : 0;
    }
    if (_pinchZoomSeg) {
        BOOL pinchScroll = [_settings effectivePinchToScrollForApp:bid bundleURL:burl];
        _pinchZoomSeg.selectedSegmentIndex = pinchScroll ? 1 : 0;
    }
    if (_hudPresetSeg) {
        KiDockHUDPreset hp = [_settings hudPresetForApp:bid];
        _hudPresetSeg.selectedSegmentIndex = (NSInteger)hp;
    }

    set_pop_button_title(_keyboardBtn,
        [NSString stringWithFormat:@"Keyboard: %@",
         self.softKeyboardVisible ? @"Shown" : @"Hidden"]);
    set_pop_button_title(_pointerBtn,
        [NSString stringWithFormat:@"Pointer Lock: %@  (Cmd+Opt+L)",
         self.pointerStateLabel ?: @"Free"]);
    set_pop_button_title(_statusBarBtn,
        [NSString stringWithFormat:@"Hide Status Bar: %@",
         self.statusBarHidden ? @"On" : @"Off"]);
    set_pop_button_title(_perfHUDBtn,
        [NSString stringWithFormat:@"Performance HUD: %@",
         self.perfHUDEnabled ? @"On" : @"Off"]);
    if (_subtitleLabel) _subtitleLabel.text = self.statusSubtitle ?: @"";
}

- (void)onTouchModeChanged:(UISegmentedControl *)seg {
    KiDockTouchMode mode = (seg.selectedSegmentIndex == 1) ? KiDockTouchModeDirect : KiDockTouchModeTrackpad;
    NSString *bid = [self activeAppID];
    if (bid.length > 0u) [_settings setTouchModeOverride:mode forApp:bid];
    else _settings.defaultTouchMode = mode;
}

- (void)onPointerSensChanged:(UISlider *)sl {
    double snapped = round((double)sl.value * 20.0) / 20.0; /* Smooth 0.05x steps */
    _pointerSensLabel.text = [NSString stringWithFormat:@"%.2fx", snapped];
    NSString *bid = [self activeAppID];
    if (bid.length > 0u) [_settings setPointerSensitivity:snapped forApp:bid];
    else _settings.pointerSensitivity = snapped;
}

- (void)onScrollSensChanged:(UISlider *)sl {
    double snapped = round((double)sl.value * 20.0) / 20.0;
    _scrollSensLabel.text = [NSString stringWithFormat:@"%.2fx", snapped];
    NSString *bid = [self activeAppID];
    if (bid.length > 0u) [_settings setScrollSensitivity:snapped forApp:bid];
    else _settings.scrollSensitivity = snapped;
}

- (void)onNaturalScrollChanged:(UISwitch *)sw {
    NSString *bid = [self activeAppID];
    if (bid.length > 0u) [_settings setNaturalScroll:sw.isOn forApp:bid];
    else _settings.naturalScrollEnabled = sw.isOn;
}

- (void)onTwoFingerDragChanged:(UISegmentedControl *)seg {
    NSString *bid = [self activeAppID];
    if (bid.length == 0u) return;
    KiDockTwoFingerDragAction act = (seg.selectedSegmentIndex == 1)
        ? KiDockTwoFingerDragMiddle : KiDockTwoFingerDragRight;
    [_settings setTwoFingerDragAction:act forApp:bid];
}

- (void)onPinchZoomChanged:(UISegmentedControl *)seg {
    NSString *bid = [self activeAppID];
    if (bid.length == 0u) return;
    KiDockPinchGestureAction act = (seg.selectedSegmentIndex == 1)
        ? KiDockPinchGestureScroll : KiDockPinchGestureMagnify;
    [_settings setPinchGestureAction:act forApp:bid];
}

- (void)onHUDPresetChanged:(UISegmentedControl *)seg {
    KiDockHUDPreset hp = (KiDockHUDPreset)seg.selectedSegmentIndex;
    NSString *bid = [self activeAppID];
    if (bid.length > 0u) [_settings setHudPreset:hp forApp:bid];
    else _settings.defaultHudPreset = hp;
}

- (void)onFPSCapSegmentChanged:(UISegmentedControl *)seg {
    NSInteger idx = seg.selectedSegmentIndex;
    if (idx < 0 || (size_t)idx >= _fpsCapOptionCount) return;
    KiDockFrameRateCap cap = (KiDockFrameRateCap)_fpsCapOptions[(size_t)idx];
    NSString *bid = [self activeAppID];
    if (bid.length > 0u) {
        [_settings setPreferredFPSCap:cap forApp:bid];
    }
    if (self.onFPSCapChanged) {
        self.onFPSCapChanged(cap);
    }
}

- (void)onEditLayoutTapped {
    dispatch_block_t cb = self.onEditHUDLayout;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(); }];
}

- (void)onKeyboardTapped {
    dispatch_block_t cb = self.onToggleSoftKeyboard;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(); }];
}

- (void)onTouchGuideTapped {
    dispatch_block_t cb = self.onShowTouchGuide;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(); }];
}

- (void)onPointerTapped { if (self.onTogglePointerLock) self.onTogglePointerLock(); }
- (void)onStatusBarTapped { if (self.onToggleStatusBar) self.onToggleStatusBar(); }
- (void)onPerfHUDTapped { if (self.onTogglePerfHUD) self.onTogglePerfHUD(); }

- (void)onInspectSymbolsTapped {
    dispatch_block_t cb = self.onInspectMissingSymbols;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(); }];
}

- (void)onSettingsTapped {
    dispatch_block_t cb = self.onOpenSettings;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(); }];
}

- (void)onCloseTapped {
    dispatch_block_t cb = self.onCloseApp;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(); }];
}

@end

#endif /* TARGET_OS_IPHONE */
