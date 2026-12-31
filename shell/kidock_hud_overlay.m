/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Full-bounds customizable HUD overlay with live Edit Layout mode, alignment
 * grid, floating dark glass toolbar, widget inspector popover, and native HID
 * virtual gamepad lifecycle management.
 */
#import "kidock_hud_overlay.h"

#if TARGET_OS_IPHONE
#import "kidock_hud_widgets.h"
#import "kidock_virtual_controls.h"

#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <stdlib.h>

static UIButton *make_bar_button(NSString *title, UIColor *bgColor, UIColor *fgColor) {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.title = title;
    cfg.baseForegroundColor = fgColor;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(5.0, 12.0, 5.0, 12.0);
    UIFont *font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(
        NSDictionary<NSAttributedStringKey, id> *inAttrs) {
        NSMutableDictionary *out = [inAttrs mutableCopy];
        out[NSFontAttributeName] = font;
        return out;
    };
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.backgroundColor = bgColor;
    btn.layer.cornerRadius = 15.0;
    btn.clipsToBounds = YES;
    [btn.heightAnchor constraintEqualToConstant:30.0].active = YES;
    return btn;
}

typedef struct {
    const char *title;
    uint32_t binding;
} kidock_key_option_t;

static const kidock_key_option_t kKeyOptions[] = {
    {"Tab", KIDOCK_VK_Tab}, {"Esc", KIDOCK_VK_Escape}, {"Space", KIDOCK_VK_Space},
    {"E", KIDOCK_VK_ANSI_E}, {"Q", KIDOCK_VK_ANSI_Q}, {"R", KIDOCK_VK_ANSI_R},
    {"F", KIDOCK_VK_ANSI_F}, {"M", KIDOCK_VK_ANSI_M}, {"Shift", KIDOCK_VK_Shift},
    {"Opt", KIDOCK_VK_Option}, {"Cmd", KIDOCK_VK_Command}, {"Ctrl", KIDOCK_VK_Control},
    {"Return", KIDOCK_VK_Return}, {"Delete", KIDOCK_VK_Delete},
    {"1", KIDOCK_VK_ANSI_1}, {"2", KIDOCK_VK_ANSI_2}, {"3", KIDOCK_VK_ANSI_3},
    {"4", KIDOCK_VK_ANSI_4}, {"5", KIDOCK_VK_ANSI_5}, {"6", KIDOCK_VK_ANSI_6},
    {"7", KIDOCK_VK_ANSI_7}, {"8", KIDOCK_VK_ANSI_8}, {"9", KIDOCK_VK_ANSI_9},
};

static const kidock_key_option_t kGamepadBtnOptions[] = {
    {"A", KIDOCK_HUD_GP_A}, {"B", KIDOCK_HUD_GP_B}, {"X", KIDOCK_HUD_GP_X}, {"Y", KIDOCK_HUD_GP_Y},
    {"L1", KIDOCK_HUD_GP_L1}, {"L2", KIDOCK_HUD_GP_L2}, {"R1", KIDOCK_HUD_GP_R1}, {"R2", KIDOCK_HUD_GP_R2},
    {"L3", KIDOCK_HUD_GP_L3}, {"R3", KIDOCK_HUD_GP_R3},
    {"Select", KIDOCK_HUD_GP_SELECT}, {"Start", KIDOCK_HUD_GP_START},
};

@implementation KiDockHUDOverlayView {
    kidock_hud_layout_t _layout;
    NSMutableArray<KiDockHUDWidgetView *> *_widgetViews;
    KiDockFloatingCursorView *_cursorView;
    UIImpactFeedbackGenerator *_lightHaptic;
    UIImpactFeedbackGenerator *_mediumHaptic;

    BOOL _editMode;
    BOOL _guestLive;
    uint32_t _selectedWidgetID;
    CAShapeLayer *_gridLayer;
    UIView *_editTopBar;
    UIButton *_addButton;
    UIButton *_presetButton;

    /* Compact floating inspector card for selected widget in Edit Mode. */
    UIView *_inspectorCard;
    UILabel *_inspTitleLabel;
    UILabel *_inspSizeValLabel;
    UISlider *_inspSizeSlider;
    UILabel *_inspOpacityValLabel;
    UISlider *_inspOpacitySlider;
    UIStackView *_inspLockRow;
    UISwitch *_inspLockSwitch;
    UIButton *_inspActionButton;
}

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithFrame:frame inputBridge:nil];
}

- (instancetype)initWithFrame:(CGRect)frame
                  inputBridge:(nullable KiDockInputBridge *)bridge {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _inputBridge = bridge;
    _gamepadBridge = [[KiDockVirtualGamepadBridge alloc] init];
    _widgetViews = [[NSMutableArray alloc] init];
    kidock_hud_layout_init_preset(&_layout, KIDOCK_HUD_PRESET_OFF);

    self.backgroundColor = [UIColor clearColor];
    self.multipleTouchEnabled = YES;

    _lightHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    _mediumHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];

    _gridLayer = [CAShapeLayer layer];
    _gridLayer.fillColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    _gridLayer.hidden = YES;
    [self.layer addSublayer:_gridLayer];

    _cursorView = [[KiDockFloatingCursorView alloc] initWithFrame:CGRectZero];
    [self addSubview:_cursorView];

    [self buildEditTopBar];
    [self buildInspectorCard];
    return self;
}

- (void)dealloc {
    [_gamepadBridge setGamepadActive:NO];
}

- (kidock_hud_preset_t)activePreset { return _layout.preset; }
- (BOOL)isEditMode { return _editMode; }
- (BOOL)isGuestLive { return _guestLive; }

- (void)setGuestLive:(BOOL)guestLive {
    _guestLive = guestLive;
    if (!guestLive) {
        /* Disconnect virtual gamepad before cancelling controls so neutral releases cannot reconnect. */
        [self syncGamepadBridgeActiveState];
        [self cancelAllActiveControls];
    } else {
        [self syncGamepadBridgeActiveState];
    }
}

/* --- Pass-Through Multi-Touch Hit Testing --- */

- (nullable UIView *)hitTest:(CGPoint)point withEvent:(nullable UIEvent *)event {
    if (!self.userInteractionEnabled || self.hidden || self.alpha < 0.01) return nil;

    if (_editMode) {
        if (!_editTopBar.hidden && CGRectContainsPoint(_editTopBar.frame, point)) {
            CGPoint p = [self convertPoint:point toView:_editTopBar];
            UIView *hit = [_editTopBar hitTest:p withEvent:event];
            return hit ?: _editTopBar;
        }
        if (!_inspectorCard.hidden && CGRectContainsPoint(_inspectorCard.frame, point)) {
            CGPoint p = [self convertPoint:point toView:_inspectorCard];
            UIView *hit = [_inspectorCard hitTest:p withEvent:event];
            return hit ?: _inspectorCard;
        }
        for (NSInteger i = (NSInteger)_widgetViews.count - 1; i >= 0; i--) {
            KiDockHUDWidgetView *wv = _widgetViews[(NSUInteger)i];
            if (!wv.hidden && CGRectContainsPoint(CGRectInset(wv.frame, -6.0, -6.0), point)) {
                return wv;
            }
        }
        /* Capture empty-grid taps in Edit Mode to dismiss widget inspector cleanly. */
        return self;
    }

    for (NSInteger i = (NSInteger)_widgetViews.count - 1; i >= 0; i--) {
        KiDockHUDWidgetView *wv = _widgetViews[(NSUInteger)i];
        if (!wv.hidden && wv.userInteractionEnabled && CGRectContainsPoint(wv.frame, point)) {
            return wv;
        }
    }
    return nil;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)touches; (void)event;
    if (_editMode) {
        [self selectWidgetWithID:0u];
    }
}

/* --- Edit Mode Chrome (Top Floating Glass Bar & Widget Inspector) --- */

- (void)buildEditTopBar {
    _editTopBar = [[UIView alloc] init];
    _editTopBar.translatesAutoresizingMaskIntoConstraints = NO;
    _editTopBar.backgroundColor = [UIColor colorWithRed:0.07 green:0.08 blue:0.12 alpha:0.92];
    _editTopBar.layer.cornerRadius = 21.0;
    _editTopBar.layer.borderWidth = 0.75;
    _editTopBar.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
    _editTopBar.hidden = YES;

    UIColor *chipBg = [UIColor colorWithWhite:1.0 alpha:0.12];
    _addButton = make_bar_button(@"+ Add", [UIColor colorWithRed:0.18 green:0.48 blue:0.92 alpha:0.85], [UIColor whiteColor]);
    _addButton.showsMenuAsPrimaryAction = YES;
    _addButton.menu = [self buildAddWidgetMenu];

    _presetButton = make_bar_button(@"Preset", chipBg, [UIColor whiteColor]);
    _presetButton.showsMenuAsPrimaryAction = YES;
    _presetButton.menu = [self buildPresetMenu];

    UIButton *resetBtn = make_bar_button(@"Reset", chipBg, [UIColor colorWithWhite:0.90 alpha:1.0]);
    [resetBtn addTarget:self action:@selector(onResetTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *doneBtn = make_bar_button(@"Done", [UIColor colorWithRed:0.18 green:0.68 blue:0.38 alpha:0.90], [UIColor whiteColor]);
    [doneBtn addTarget:self action:@selector(onDoneTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[
        _addButton, _presetButton, resetBtn, doneBtn
    ]];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 8.0;
    row.alignment = UIStackViewAlignmentCenter;
    [_editTopBar addSubview:row];
    [self addSubview:_editTopBar];

    UILayoutGuide *safe = self.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_editTopBar.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8.0],
        [_editTopBar.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_editTopBar.heightAnchor constraintEqualToConstant:42.0],

        [row.leadingAnchor constraintEqualToAnchor:_editTopBar.leadingAnchor constant:8.0],
        [row.trailingAnchor constraintEqualToAnchor:_editTopBar.trailingAnchor constant:-8.0],
        [row.centerYAnchor constraintEqualToAnchor:_editTopBar.centerYAnchor],
    ]];
}

- (void)buildInspectorCard {
    _inspectorCard = [[UIView alloc] initWithFrame:CGRectMake(20.0, 80.0, 276.0, 212.0)];
    _inspectorCard.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.13 alpha:0.95];
    _inspectorCard.layer.cornerRadius = 16.0;
    _inspectorCard.layer.borderWidth = 0.75;
    _inspectorCard.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    _inspectorCard.hidden = YES;

    _inspTitleLabel = [[UILabel alloc] init];
    _inspTitleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    _inspTitleLabel.textColor = [UIColor whiteColor];

    _inspSizeValLabel = [[UILabel alloc] init];
    _inspSizeValLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightSemibold];
    _inspSizeValLabel.textColor = [UIColor colorWithRed:0.46 green:0.78 blue:1.0 alpha:1.0];

    UILabel *szLbl = [[UILabel alloc] init];
    szLbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    szLbl.textColor = [UIColor colorWithWhite:0.86 alpha:1.0];
    szLbl.text = @"Size";

    UIStackView *szHdr = [[UIStackView alloc] initWithArrangedSubviews:@[szLbl, _inspSizeValLabel]];
    szHdr.axis = UILayoutConstraintAxisHorizontal;
    szHdr.distribution = UIStackViewDistributionEqualSpacing;

    _inspSizeSlider = [[UISlider alloc] init];
    _inspSizeSlider.minimumValue = KIDOCK_HUD_SCALE_MIN;
    _inspSizeSlider.maximumValue = KIDOCK_HUD_SCALE_MAX;
    [_inspSizeSlider addTarget:self action:@selector(onInspectorSizeChanged:)
              forControlEvents:UIControlEventValueChanged];

    _inspOpacityValLabel = [[UILabel alloc] init];
    _inspOpacityValLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightSemibold];
    _inspOpacityValLabel.textColor = [UIColor colorWithRed:0.46 green:0.78 blue:1.0 alpha:1.0];

    UILabel *opLbl = [[UILabel alloc] init];
    opLbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    opLbl.textColor = [UIColor colorWithWhite:0.86 alpha:1.0];
    opLbl.text = @"Opacity";

    UIStackView *opHdr = [[UIStackView alloc] initWithArrangedSubviews:@[opLbl, _inspOpacityValLabel]];
    opHdr.axis = UILayoutConstraintAxisHorizontal;
    opHdr.distribution = UIStackViewDistributionEqualSpacing;

    _inspOpacitySlider = [[UISlider alloc] init];
    _inspOpacitySlider.minimumValue = KIDOCK_HUD_OPACITY_MIN;
    _inspOpacitySlider.maximumValue = KIDOCK_HUD_OPACITY_MAX;
    [_inspOpacitySlider addTarget:self action:@selector(onInspectorOpacityChanged:)
                 forControlEvents:UIControlEventValueChanged];

    UILabel *lockLbl = [[UILabel alloc] init];
    lockLbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    lockLbl.textColor = [UIColor colorWithWhite:0.86 alpha:1.0];
    lockLbl.text = @"Toggle Lock";

    _inspLockSwitch = [[UISwitch alloc] init];
    [_inspLockSwitch addTarget:self action:@selector(onInspectorLockChanged:)
              forControlEvents:UIControlEventValueChanged];

    _inspLockRow = [[UIStackView alloc] initWithArrangedSubviews:@[lockLbl, _inspLockSwitch]];
    _inspLockRow.axis = UILayoutConstraintAxisHorizontal;
    _inspLockRow.alignment = UIStackViewAlignmentCenter;
    _inspLockRow.distribution = UIStackViewDistributionEqualSpacing;

    UIButton *dupBtn = make_bar_button(@"Duplicate", [UIColor colorWithWhite:1.0 alpha:0.14], [UIColor whiteColor]);
    [dupBtn addTarget:self action:@selector(onInspectorDuplicate) forControlEvents:UIControlEventTouchUpInside];

    _inspActionButton = make_bar_button(@"Action", [UIColor colorWithRed:0.18 green:0.46 blue:0.86 alpha:0.85], [UIColor whiteColor]);
    _inspActionButton.showsMenuAsPrimaryAction = YES;

    UIButton *delBtn = make_bar_button(@"Delete", [UIColor colorWithRed:0.55 green:0.14 blue:0.16 alpha:0.88], [UIColor whiteColor]);
    [delBtn addTarget:self action:@selector(onInspectorDelete) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[dupBtn, _inspActionButton, delBtn]];
    actions.axis = UILayoutConstraintAxisHorizontal;
    actions.spacing = 6.0;
    actions.distribution = UIStackViewDistributionFillProportionally;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _inspTitleLabel, szHdr, _inspSizeSlider, opHdr, _inspOpacitySlider, _inspLockRow, actions
    ]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 6.0;
    [_inspectorCard addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:_inspectorCard.topAnchor constant:12.0],
        [stack.bottomAnchor constraintEqualToAnchor:_inspectorCard.bottomAnchor constant:-12.0],
        [stack.leadingAnchor constraintEqualToAnchor:_inspectorCard.leadingAnchor constant:12.0],
        [stack.trailingAnchor constraintEqualToAnchor:_inspectorCard.trailingAnchor constant:-12.0],
    ]];
    [self addSubview:_inspectorCard];
}

/* --- Menus (+ Add, Preset, Change Action) --- */

- (UIMenu *)buildAddWidgetMenu {
    __weak KiDockHUDOverlayView *weakSelf = self;
    UIAction *(^addAct)(NSString *, kidock_hud_widget_kind_t, uint32_t) =
        ^UIAction *(NSString *title, kidock_hud_widget_kind_t kind, uint32_t binding) {
        return [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *a) {
            (void)a;
            [weakSelf addWidgetOfKind:kind binding:binding];
        }];
    };

    UIMenu *mouseMenu = [UIMenu menuWithTitle:@"Mouse" children:@[
        addAct(@"LMB (Left Click)", KIDOCK_HUD_WIDGET_MOUSE_BTN, KIDOCK_HUD_MOUSE_LMB),
        addAct(@"RMB (Right Click)", KIDOCK_HUD_WIDGET_MOUSE_BTN, KIDOCK_HUD_MOUSE_RMB),
        addAct(@"MMB (Middle Click)", KIDOCK_HUD_WIDGET_MOUSE_BTN, KIDOCK_HUD_MOUSE_MMB),
        addAct(@"Scroll Wheel / MMB", KIDOCK_HUD_WIDGET_SCROLL_WHEEL, 0u),
    ]];

    UIMenu *moveMenu = [UIMenu menuWithTitle:@"Pads & Sticks" children:@[
        addAct(@"D-Pad (WASD)", KIDOCK_HUD_WIDGET_DPAD, KIDOCK_HUD_DPAD_WASD),
        addAct(@"D-Pad (Arrows)", KIDOCK_HUD_WIDGET_DPAD, KIDOCK_HUD_DPAD_ARROWS),
        addAct(@"D-Pad (Gamepad)", KIDOCK_HUD_WIDGET_DPAD, KIDOCK_HUD_DPAD_GAMEPAD),
        addAct(@"Analog Stick (WASD)", KIDOCK_HUD_WIDGET_STICK, KIDOCK_HUD_STICK_WASD),
        addAct(@"Left Stick (Gamepad)", KIDOCK_HUD_WIDGET_STICK, KIDOCK_HUD_STICK_GAMEPAD_LEFT),
        addAct(@"Right Stick (Gamepad)", KIDOCK_HUD_WIDGET_STICK, KIDOCK_HUD_STICK_GAMEPAD_RIGHT),
    ]];

    NSMutableArray<UIAction *> *keyActs = [NSMutableArray array];
    for (size_t i = 0u; i < sizeof(kKeyOptions) / sizeof(kKeyOptions[0]); i++) {
        NSString *t = [NSString stringWithUTF8String:kKeyOptions[i].title];
        [keyActs addObject:addAct(t, KIDOCK_HUD_WIDGET_KEY, kKeyOptions[i].binding)];
    }
    UIMenu *keyMenu = [UIMenu menuWithTitle:@"Action Keys" children:keyActs];

    NSMutableArray<UIAction *> *gpActs = [NSMutableArray array];
    for (size_t i = 0u; i < sizeof(kGamepadBtnOptions) / sizeof(kGamepadBtnOptions[0]); i++) {
        NSString *t = [NSString stringWithUTF8String:kGamepadBtnOptions[i].title];
        [gpActs addObject:addAct(t, KIDOCK_HUD_WIDGET_GAMEPAD_BTN, kGamepadBtnOptions[i].binding)];
    }
    UIMenu *gpMenu = [UIMenu menuWithTitle:@"Gamepad Buttons" children:gpActs];

    return [UIMenu menuWithTitle:@"Add Widget" children:@[mouseMenu, moveMenu, keyMenu, gpMenu]];
}

- (UIMenu *)buildPresetMenu {
    __weak KiDockHUDOverlayView *weakSelf = self;
    return [UIMenu menuWithTitle:@"HUD Preset" children:@[
        [UIAction actionWithTitle:@"Off (Clear Canvas)" image:nil identifier:nil handler:^(UIAction *a) {
            (void)a; [weakSelf applyPreset:KIDOCK_HUD_PRESET_OFF];
        }],
        [UIAction actionWithTitle:@"Desktop Mouse + WASD" image:nil identifier:nil handler:^(UIAction *a) {
            (void)a; [weakSelf applyPreset:KIDOCK_HUD_PRESET_DESKTOP_GAME];
        }],
        [UIAction actionWithTitle:@"Native HID Gamepad" image:nil identifier:nil handler:^(UIAction *a) {
            (void)a; [weakSelf applyPreset:KIDOCK_HUD_PRESET_GAMEPAD];
        }],
    ]];
}

- (UIMenu *)buildChangeActionMenuForWidget:(const kidock_hud_widget_t *)w {
    __weak KiDockHUDOverlayView *weakSelf = self;
    uint32_t wid = w->id;
    UIAction *(^bindAct)(NSString *, uint32_t) = ^UIAction *(NSString *title, uint32_t binding) {
        return [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *a) {
            (void)a;
            [weakSelf changeBinding:binding forWidgetID:wid];
        }];
    };

    NSMutableArray<UIAction *> *items = [NSMutableArray array];
    if (w->kind == KIDOCK_HUD_WIDGET_MOUSE_BTN) {
        [items addObject:bindAct(@"LMB", KIDOCK_HUD_MOUSE_LMB)];
        [items addObject:bindAct(@"RMB", KIDOCK_HUD_MOUSE_RMB)];
        [items addObject:bindAct(@"MMB", KIDOCK_HUD_MOUSE_MMB)];
    } else if (w->kind == KIDOCK_HUD_WIDGET_DPAD) {
        [items addObject:bindAct(@"WASD", KIDOCK_HUD_DPAD_WASD)];
        [items addObject:bindAct(@"Arrows", KIDOCK_HUD_DPAD_ARROWS)];
        [items addObject:bindAct(@"Gamepad D-Pad", KIDOCK_HUD_DPAD_GAMEPAD)];
    } else if (w->kind == KIDOCK_HUD_WIDGET_STICK) {
        [items addObject:bindAct(@"WASD", KIDOCK_HUD_STICK_WASD)];
        [items addObject:bindAct(@"Left Stick", KIDOCK_HUD_STICK_GAMEPAD_LEFT)];
        [items addObject:bindAct(@"Right Stick", KIDOCK_HUD_STICK_GAMEPAD_RIGHT)];
    } else if (w->kind == KIDOCK_HUD_WIDGET_KEY) {
        for (size_t i = 0u; i < sizeof(kKeyOptions) / sizeof(kKeyOptions[0]); i++) {
            [items addObject:bindAct([NSString stringWithUTF8String:kKeyOptions[i].title],
                                     kKeyOptions[i].binding)];
        }
    } else if (w->kind == KIDOCK_HUD_WIDGET_GAMEPAD_BTN) {
        for (size_t i = 0u; i < sizeof(kGamepadBtnOptions) / sizeof(kGamepadBtnOptions[0]); i++) {
            [items addObject:bindAct([NSString stringWithUTF8String:kGamepadBtnOptions[i].title],
                                     kGamepadBtnOptions[i].binding)];
        }
    }
    return [UIMenu menuWithTitle:@"Change Action" children:items];
}

/* --- Layout Synchronization & Widget Lifecycle --- */

- (void)syncGamepadBridgeActiveState {
    BOOL shouldConnect = _guestLive && !_editMode &&
                         (_layout.preset != KIDOCK_HUD_PRESET_OFF) &&
                         kidock_hud_layout_has_gamepad_widgets(&_layout);
    [_gamepadBridge setGamepadActive:shouldConnect];
}

- (void)loadPreset:(kidock_hud_preset_t)preset
  serializedLayout:(nullable NSString *)serialized {
    [self cancelAllActiveControls];
    if (preset == KIDOCK_HUD_PRESET_OFF) {
        /* Preset OFF is strictly empty and disconnected. */
        kidock_hud_layout_init_preset(&_layout, KIDOCK_HUD_PRESET_OFF);
    } else if (serialized.length > 0u) {
        const char *utf8 = serialized.UTF8String;
        if (utf8) {
            (void)kidock_hud_layout_deserialize(&_layout, utf8, strlen(utf8), preset);
        } else {
            kidock_hud_layout_init_preset(&_layout, preset);
        }
        if (_layout.preset == KIDOCK_HUD_PRESET_OFF) {
            _layout.preset = preset;
        }
    } else {
        kidock_hud_layout_init_preset(&_layout, preset);
    }
    [self rebuildWidgetViews];
    [self syncGamepadBridgeActiveState];
}

- (void)applyPreset:(kidock_hud_preset_t)preset {
    [self cancelAllActiveControls];
    kidock_hud_layout_init_preset(&_layout, preset);
    _selectedWidgetID = 0u;
    [self rebuildWidgetViews];
    [self refreshInspectorUI];
    [self syncGamepadBridgeActiveState];
}

- (void)rebuildWidgetViews {
    for (KiDockHUDWidgetView *wv in _widgetViews) {
        [wv cancelActiveInput];
        [wv removeFromSuperview];
    }
    [_widgetViews removeAllObjects];

    __weak KiDockHUDOverlayView *weakSelf = self;
    for (size_t i = 0u; i < _layout.count; i++) {
        KiDockHUDWidgetView *wv = [[KiDockHUDWidgetView alloc] initWithConfig:&_layout.widgets[i]];
        wv.inputBridge = _inputBridge;
        wv.gamepadBridge = _gamepadBridge;
        wv.editMode = _editMode;
        wv.selectedInEditMode = (_editMode && wv.widgetID == _selectedWidgetID);
        wv.onLightHaptic = ^{
            KiDockHUDOverlayView *ss = weakSelf;
            if (!ss) return;
            [ss->_lightHaptic impactOccurred];
            [ss->_lightHaptic prepare];
        };
        wv.onMediumHaptic = ^{
            KiDockHUDOverlayView *ss = weakSelf;
            if (!ss) return;
            [ss->_mediumHaptic impactOccurred];
            [ss->_mediumHaptic prepare];
        };
        wv.onEditTapped = ^(KiDockHUDWidgetView *tapped) {
            [weakSelf selectWidgetWithID:tapped.widgetID];
        };
        wv.onEditDragDelta = ^(KiDockHUDWidgetView *dragged, CGPoint delta) {
            [weakSelf handleDragWidget:dragged delta:delta];
        };
        [self insertSubview:wv belowSubview:_cursorView];
        [_widgetViews addObject:wv];
    }
    [self positionAllWidgets];
}

- (CGRect)usableSafeRect {
    CGRect safe = self.safeAreaLayoutGuide.layoutFrame;
    if (safe.size.width < 10.0 || safe.size.height < 10.0) safe = self.bounds;
    return safe;
}

- (void)positionAllWidgets {
    CGRect safe = [self usableSafeRect];
    if (safe.size.width < 10.0 || safe.size.height < 10.0) return;

    for (KiDockHUDWidgetView *wv in _widgetViews) {
        const kidock_hud_widget_t *cfg = kidock_hud_layout_find_widget_const(&_layout, wv.widgetID);
        if (!cfg) continue;
        CGFloat cx = safe.origin.x + safe.size.width * (CGFloat)cfg->x_norm;
        CGFloat cy = safe.origin.y + safe.size.height * (CGFloat)cfg->y_norm;
        CGFloat halfW = wv.bounds.size.width * 0.5;
        CGFloat halfH = wv.bounds.size.height * 0.5;
        CGFloat minX = safe.origin.x + halfW + 4.0;
        CGFloat maxX = CGRectGetMaxX(safe) - halfW - 4.0;
        CGFloat minY = safe.origin.y + halfH + 4.0;
        CGFloat maxY = CGRectGetMaxY(safe) - halfH - 4.0;
        if (minX <= maxX) cx = fmax(minX, fmin(maxX, cx));
        if (minY <= maxY) cy = fmax(minY, fmin(maxY, cy));
        wv.center = CGPointMake(cx, cy);
    }
}

- (void)rebuildGridPath {
    CGRect b = self.bounds;
    if (!_editMode || b.size.width < 10.0 || b.size.height < 10.0) {
        _gridLayer.path = NULL;
        return;
    }
    UIBezierPath *dots = [UIBezierPath bezierPath];
    const CGFloat step = 28.0;
    for (CGFloat y = 18.0; y < b.size.height - 10.0; y += step) {
        for (CGFloat x = 18.0; x < b.size.width - 10.0; x += step) {
            [dots appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(x - 1.2, y - 1.2, 2.4, 2.4)]];
        }
    }
    _gridLayer.frame = b;
    _gridLayer.path = dots.CGPath;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self positionAllWidgets];
    [self rebuildGridPath];
    if (_editMode && _selectedWidgetID != 0u) {
        [self positionInspectorNearSelectedWidget];
    }
}

/* --- Edit Mode Actions --- */

- (void)setEditMode:(BOOL)editMode {
    if (_editMode == editMode) return;
    _editMode = editMode;
    if (editMode) {
        /* Deactivate gamepad bridge before cancelling active controls. */
        [self syncGamepadBridgeActiveState];
    }
    [self cancelAllActiveControls];
    _selectedWidgetID = 0u;

    _gridLayer.hidden = !editMode;
    _editTopBar.hidden = !editMode;
    _inspectorCard.hidden = YES;
    self.backgroundColor = editMode ? [UIColor colorWithWhite:0.0 alpha:0.28] : [UIColor clearColor];

    for (KiDockHUDWidgetView *wv in _widgetViews) {
        wv.editMode = editMode;
        wv.selectedInEditMode = NO;
    }
    [self rebuildGridPath];
    if (!editMode) {
        [self syncGamepadBridgeActiveState];
    }
    if (self.onEditModeChanged) self.onEditModeChanged(editMode);
}

- (nullable KiDockHUDWidgetView *)widgetViewForID:(uint32_t)widgetID {
    for (KiDockHUDWidgetView *wv in _widgetViews) {
        if (wv.widgetID == widgetID) return wv;
    }
    return nil;
}

- (void)selectWidgetWithID:(uint32_t)widgetID {
    _selectedWidgetID = widgetID;
    for (KiDockHUDWidgetView *wv in _widgetViews) {
        wv.selectedInEditMode = (_editMode && wv.widgetID == widgetID);
    }
    [self refreshInspectorUI];
}

- (void)handleDragWidget:(KiDockHUDWidgetView *)wv delta:(CGPoint)delta {
    kidock_hud_widget_t *cfg = kidock_hud_layout_find_widget(&_layout, wv.widgetID);
    CGRect safe = [self usableSafeRect];
    if (!cfg || safe.size.width < 10.0 || safe.size.height < 10.0) return;

    CGPoint next = CGPointMake(wv.center.x + delta.x, wv.center.y + delta.y);
    cfg->x_norm = (float)((next.x - safe.origin.x) / safe.size.width);
    cfg->y_norm = (float)((next.y - safe.origin.y) / safe.size.height);
    kidock_hud_widget_clamp(cfg);
    [self positionAllWidgets];
    if (_selectedWidgetID == wv.widgetID) {
        [self positionInspectorNearSelectedWidget];
    }
}

- (void)refreshInspectorUI {
    const kidock_hud_widget_t *w = (_editMode && _selectedWidgetID != 0u)
        ? kidock_hud_layout_find_widget_const(&_layout, _selectedWidgetID) : NULL;
    if (!w) {
        _inspectorCard.hidden = YES;
        return;
    }

    _inspTitleLabel.text = [NSString stringWithFormat:@"Widget: %s", w->label];
    _inspSizeSlider.value = w->scale;
    _inspSizeValLabel.text = [NSString stringWithFormat:@"%.2fx", (double)w->scale];
    _inspOpacitySlider.value = w->opacity;
    _inspOpacityValLabel.text = [NSString stringWithFormat:@"%d%%", (int)lround((double)w->opacity * 100.0)];

    BOOL supportsLock = (w->kind == KIDOCK_HUD_WIDGET_MOUSE_BTN ||
                         w->kind == KIDOCK_HUD_WIDGET_KEY ||
                         w->kind == KIDOCK_HUD_WIDGET_GAMEPAD_BTN);
    _inspLockRow.hidden = !supportsLock;
    _inspLockSwitch.on = w->toggle_lock ? YES : NO;

    BOOL hasActionChoices = (w->kind != KIDOCK_HUD_WIDGET_SCROLL_WHEEL);
    _inspActionButton.hidden = !hasActionChoices;
    if (hasActionChoices) {
        _inspActionButton.menu = [self buildChangeActionMenuForWidget:w];
    }

    _inspectorCard.hidden = NO;
    [self positionInspectorNearSelectedWidget];
}

- (void)positionInspectorNearSelectedWidget {
    KiDockHUDWidgetView *wv = [self widgetViewForID:_selectedWidgetID];
    if (!wv || _inspectorCard.hidden) return;
    CGRect safe = [self usableSafeRect];
    CGSize cardSz = CGSizeMake(276.0, _inspLockRow.hidden ? 186.0 : 224.0);

    /* Anchor on the opposite half horizontally so the selected widget stays unobstructed. */
    CGFloat cx = (wv.center.x > CGRectGetMidX(safe))
        ? (CGRectGetMinX(safe) + cardSz.width * 0.5 + 16.0)
        : (CGRectGetMaxX(safe) - cardSz.width * 0.5 - 16.0);
    CGFloat cy = fmax(CGRectGetMinY(safe) + 60.0 + cardSz.height * 0.5,
                      fmin(CGRectGetMaxY(safe) - cardSz.height * 0.5 - 12.0, wv.center.y));
    _inspectorCard.bounds = CGRectMake(0.0, 0.0, cardSz.width, cardSz.height);
    _inspectorCard.center = CGPointMake(cx, cy);
}

- (void)addWidgetOfKind:(kidock_hud_widget_kind_t)kind binding:(uint32_t)binding {
    kidock_hud_widget_t *added = kidock_hud_layout_add_widget(&_layout, kind, binding, 0.50f, 0.50f, NULL);
    if (!added) return;
    if (_layout.preset == KIDOCK_HUD_PRESET_OFF) {
        _layout.preset = kidock_hud_layout_has_gamepad_widgets(&_layout)
            ? KIDOCK_HUD_PRESET_GAMEPAD : KIDOCK_HUD_PRESET_DESKTOP_GAME;
    }
    [self rebuildWidgetViews];
    [self selectWidgetWithID:added->id];
}

- (void)changeBinding:(uint32_t)binding forWidgetID:(uint32_t)widgetID {
    kidock_hud_widget_t *w = kidock_hud_layout_find_widget(&_layout, widgetID);
    if (!w) return;
    w->binding = binding;
    w->label[0] = '\0';
    kidock_hud_widget_clamp(w);
    [[self widgetViewForID:widgetID] applyConfig:w];
    [self positionAllWidgets];
    [self refreshInspectorUI];
}

- (void)onInspectorSizeChanged:(UISlider *)sl {
    kidock_hud_widget_t *w = kidock_hud_layout_find_widget(&_layout, _selectedWidgetID);
    if (!w) return;
    w->scale = sl.value;
    kidock_hud_widget_clamp(w);
    _inspSizeValLabel.text = [NSString stringWithFormat:@"%.2fx", (double)w->scale];
    [[self widgetViewForID:w->id] applyConfig:w];
    [self positionAllWidgets];
}

- (void)onInspectorOpacityChanged:(UISlider *)sl {
    kidock_hud_widget_t *w = kidock_hud_layout_find_widget(&_layout, _selectedWidgetID);
    if (!w) return;
    w->opacity = sl.value;
    kidock_hud_widget_clamp(w);
    _inspOpacityValLabel.text = [NSString stringWithFormat:@"%d%%", (int)lround((double)w->opacity * 100.0)];
    [[self widgetViewForID:w->id] applyConfig:w];
}

- (void)onInspectorLockChanged:(UISwitch *)sw {
    kidock_hud_widget_t *w = kidock_hud_layout_find_widget(&_layout, _selectedWidgetID);
    if (!w) return;
    w->toggle_lock = sw.isOn ? true : false;
    kidock_hud_widget_clamp(w);
    [[self widgetViewForID:w->id] applyConfig:w];
}

- (void)onInspectorDuplicate {
    kidock_hud_widget_t *dup = kidock_hud_layout_duplicate_widget(&_layout, _selectedWidgetID);
    if (!dup) return;
    [self rebuildWidgetViews];
    [self selectWidgetWithID:dup->id];
}

- (void)onInspectorDelete {
    if (!kidock_hud_layout_remove_widget(&_layout, _selectedWidgetID)) return;
    _selectedWidgetID = 0u;
    [self rebuildWidgetViews];
    [self refreshInspectorUI];
}

- (void)onResetTapped {
    [self applyPreset:_layout.preset];
}

- (void)commitEditsAndExit {
    if (!_editMode) return;
    if (_layout.count == 0u) {
        /* Never overwrite saved Desktop/Gamepad layouts with an empty layout. */
        _layout.preset = KIDOCK_HUD_PRESET_OFF;
    } else if (_layout.preset == KIDOCK_HUD_PRESET_OFF) {
        _layout.preset = kidock_hud_layout_has_gamepad_widgets(&_layout)
            ? KIDOCK_HUD_PRESET_GAMEPAD : KIDOCK_HUD_PRESET_DESKTOP_GAME;
    }
    NSString *serialized = @"";
    if (_layout.preset != KIDOCK_HUD_PRESET_OFF) {
        char *buf = (char *)malloc(KIDOCK_HUD_MAX_SERIALIZED_LEN + 1u);
        if (buf) {
            size_t n = kidock_hud_layout_serialize(&_layout, buf, KIDOCK_HUD_MAX_SERIALIZED_LEN + 1u);
            if (n > 0u) {
                serialized = [[NSString alloc] initWithBytes:buf length:n encoding:NSUTF8StringEncoding] ?: @"";
            }
            free(buf);
        }
    } else {
        kidock_hud_layout_init_preset(&_layout, KIDOCK_HUD_PRESET_OFF);
        [self rebuildWidgetViews];
    }
    kidock_hud_preset_t preset = _layout.preset;
    [self setEditMode:NO];
    if (self.onSaveLayout) {
        self.onSaveLayout(preset, serialized);
    }
}

- (void)onDoneTapped {
    [self commitEditsAndExit];
}

/* --- Cursor & Lifecycle --- */

- (void)updateFloatingCursorVisible:(BOOL)visible atPoint:(CGPoint)overlayPoint {
    [_cursorView setCursorVisible:visible atPoint:overlayPoint];
}

- (void)cancelAllActiveControls {
    for (KiDockHUDWidgetView *wv in _widgetViews) {
        [wv cancelActiveInput];
    }
    [_gamepadBridge cancelAllInputs];
    [_inputBridge releaseAllHUDKeys];
    [_inputBridge releaseAllHUDMouseButtons];
}

- (void)teardown {
    _guestLive = NO;
    [_gamepadBridge setGamepadActive:NO];
    [self cancelAllActiveControls];
}

@end

#endif /* TARGET_OS_IPHONE */
