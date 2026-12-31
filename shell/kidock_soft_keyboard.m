/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Full iPadOS soft keyboard translator and hidden UIKeyInput responder with
 * dark frosted accessory bar (Esc | Tab | Ctrl | Opt | Cmd | < v ^ > | Hide).
 */
#import "kidock_soft_keyboard.h"

#include <string.h>

static uint16_t soft_mod_bit_to_vk(uint32_t mod_bit) {
    switch (mod_bit) {
        case KIDOCK_MOD_SHIFT:   return KIDOCK_VK_Shift;
        case KIDOCK_MOD_CONTROL: return KIDOCK_VK_Control;
        case KIDOCK_MOD_OPTION:  return KIDOCK_VK_Option;
        case KIDOCK_MOD_COMMAND: return KIDOCK_VK_Command;
        default:                 return KIDOCK_VK_INVALID;
    }
}

void kidock_soft_kb_init(kidock_soft_kb_state_t *kb) {
    if (!kb) return;
    memset(kb, 0, sizeof(*kb));
}

bool kidock_soft_kb_translate_ascii(char ch, uint32_t active_mods,
                                    kidock_soft_kb_key_action_t *out_action) {
    if (!out_action) return false;
    memset(out_action, 0, sizeof(*out_action));
    unsigned char uc = (unsigned char)ch;
    if (uc > 0x7Fu) return false;

    uint16_t vk = KIDOCK_VK_INVALID;
    bool needs_shift = false;
    char unmod_char = ch;

    if (ch == '\n' || ch == '\r') {
        out_action->vk = KIDOCK_VK_Return; out_action->characters[0] = '\r';
        out_action->characters_unmodified[0] = '\r'; out_action->valid = true; return true;
    }
    if (ch == '\t' || ch == 0x08 || ch == 0x7F || ch == 0x1B || ch == ' ') {
        char c = (ch == '\t') ? (((active_mods & KIDOCK_MOD_SHIFT) != 0u) ? '\x19' : '\t')
               : (ch == 0x08 || ch == 0x7F) ? 0x7F : ch;
        out_action->vk = (ch == '\t') ? KIDOCK_VK_Tab
                       : (ch == 0x08 || ch == 0x7F) ? KIDOCK_VK_Delete
                       : (ch == 0x1B) ? KIDOCK_VK_Escape : KIDOCK_VK_Space;
        out_action->characters[0] = c;
        out_action->characters_unmodified[0] = c;
        out_action->valid = true;
        return true;
    }

    static const struct { char unshifted; char shifted; uint16_t vk; } kAsciiTable[] = {
        {'a','A',KIDOCK_VK_ANSI_A}, {'b','B',KIDOCK_VK_ANSI_B}, {'c','C',KIDOCK_VK_ANSI_C}, {'d','D',KIDOCK_VK_ANSI_D},
        {'e','E',KIDOCK_VK_ANSI_E}, {'f','F',KIDOCK_VK_ANSI_F}, {'g','G',KIDOCK_VK_ANSI_G}, {'h','H',KIDOCK_VK_ANSI_H},
        {'i','I',KIDOCK_VK_ANSI_I}, {'j','J',KIDOCK_VK_ANSI_J}, {'k','K',KIDOCK_VK_ANSI_K}, {'l','L',KIDOCK_VK_ANSI_L},
        {'m','M',KIDOCK_VK_ANSI_M}, {'n','N',KIDOCK_VK_ANSI_N}, {'o','O',KIDOCK_VK_ANSI_O}, {'p','P',KIDOCK_VK_ANSI_P},
        {'q','Q',KIDOCK_VK_ANSI_Q}, {'r','R',KIDOCK_VK_ANSI_R}, {'s','S',KIDOCK_VK_ANSI_S}, {'t','T',KIDOCK_VK_ANSI_T},
        {'u','U',KIDOCK_VK_ANSI_U}, {'v','V',KIDOCK_VK_ANSI_V}, {'w','W',KIDOCK_VK_ANSI_W}, {'x','X',KIDOCK_VK_ANSI_X},
        {'y','Y',KIDOCK_VK_ANSI_Y}, {'z','Z',KIDOCK_VK_ANSI_Z}, {'1','!',KIDOCK_VK_ANSI_1}, {'2','@',KIDOCK_VK_ANSI_2},
        {'3','#',KIDOCK_VK_ANSI_3}, {'4','$',KIDOCK_VK_ANSI_4}, {'5','%',KIDOCK_VK_ANSI_5}, {'6','^',KIDOCK_VK_ANSI_6},
        {'7','&',KIDOCK_VK_ANSI_7}, {'8','*',KIDOCK_VK_ANSI_8}, {'9','(',KIDOCK_VK_ANSI_9}, {'0',')',KIDOCK_VK_ANSI_0},
        {'-','_',KIDOCK_VK_ANSI_Minus}, {'=','+',KIDOCK_VK_ANSI_Equal},
        {'[','{',KIDOCK_VK_ANSI_LeftBracket}, {']','}',KIDOCK_VK_ANSI_RightBracket},
        {'\\','|',KIDOCK_VK_ANSI_Backslash}, {';',':',KIDOCK_VK_ANSI_Semicolon},
        {'\'','"',KIDOCK_VK_ANSI_Quote}, {'`','~',KIDOCK_VK_ANSI_Grave},
        {',','<',KIDOCK_VK_ANSI_Comma}, {'.','>',KIDOCK_VK_ANSI_Period}, {'/','?',KIDOCK_VK_ANSI_Slash},
    };

    for (size_t i = 0u; i < sizeof(kAsciiTable) / sizeof(kAsciiTable[0]); i++) {
        if (ch == kAsciiTable[i].unshifted) {
            vk = kAsciiTable[i].vk;
            needs_shift = ((active_mods & KIDOCK_MOD_SHIFT) != 0u);
            unmod_char = needs_shift ? kAsciiTable[i].shifted : kAsciiTable[i].unshifted;
            ch = unmod_char;
            break;
        }
        if (ch == kAsciiTable[i].shifted) {
            vk = kAsciiTable[i].vk;
            needs_shift = true;
            unmod_char = kAsciiTable[i].shifted;
            break;
        }
    }
    if (vk == KIDOCK_VK_INVALID) return false;

    out_action->valid = true;
    out_action->vk = vk;
    out_action->extra_modifiers = needs_shift ? KIDOCK_MOD_SHIFT : 0u;
    out_action->characters[0] = ch;
    out_action->characters[1] = '\0';
    out_action->characters_unmodified[0] = unmod_char;
    out_action->characters_unmodified[1] = '\0';
    return true;
}

static size_t release_latched_mods(kidock_soft_kb_state_t *kb,
                                   kidock_input_core_t *core,
                                   double ts,
                                   kidock_input_event_t *out_events,
                                   size_t written,
                                   size_t cap) {
    if (!kb || kb->latched_mods == 0u) return written;
    static const uint32_t kBits[4] = {
        KIDOCK_MOD_SHIFT, KIDOCK_MOD_CONTROL, KIDOCK_MOD_OPTION, KIDOCK_MOD_COMMAND
    };
    uint32_t prev = kb->latched_mods;
    kb->latched_mods = 0u;
    for (size_t i = 0u; i < 4u; i++) {
        if ((prev & kBits[i]) == 0u) continue;
        uint16_t vk = soft_mod_bit_to_vk(kBits[i]);
        kidock_input_event_t ev;
        if (vk != KIDOCK_VK_INVALID && core &&
            kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_SOFT_KB, vk, false, ts, &ev)) {
            if (out_events && written < cap) out_events[written++] = ev;
        }
    }
    return written;
}

static size_t validate_utf8_scalar(const char *utf8, size_t pos, size_t *out_len) {
    unsigned char b0 = (unsigned char)utf8[pos];
    size_t seq = 0u;
    if (b0 >= 0xC2u && b0 <= 0xDFu) seq = 2u;
    else if (b0 >= 0xE0u && b0 <= 0xEFu) seq = 3u;
    else if (b0 >= 0xF0u && b0 <= 0xF4u) seq = 4u;
    else { *out_len = 0u; return 1u; }

    for (size_t k = 1u; k < seq; k++) {
        unsigned char bk = (unsigned char)utf8[pos + k];
        if (bk == 0u || (bk & 0xC0u) != 0x80u) {
            *out_len = 0u;
            return 1u;
        }
    }
    unsigned char b1 = (unsigned char)utf8[pos + 1u];
    if ((b0 == 0xE0u && b1 < 0xA0u) || (b0 == 0xEDu && b1 >= 0xA0u) ||
        (b0 == 0xF0u && b1 < 0x90u) || (b0 == 0xF4u && b1 >= 0x90u)) {
        *out_len = 0u;
        return 1u;
    }
    *out_len = seq;
    return seq;
}

static size_t next_soft_kb_action(const char *utf8, size_t pos, uint32_t latched_mods,
                                  kidock_soft_kb_key_action_t *out) {
    unsigned char lead = (unsigned char)utf8[pos];
    if (lead < 0x80u) {
        (void)kidock_soft_kb_translate_ascii((char)lead, latched_mods, out);
        return 1u;
    }
    memset(out, 0, sizeof(*out));
    size_t valid_len = 0u;
    size_t advance = validate_utf8_scalar(utf8, pos, &valid_len);
    if (valid_len == 0u || valid_len >= KIDOCK_CHARS_CAP) {
        return advance;
    }
    memcpy(out->characters, utf8 + pos, valid_len);
    out->characters[valid_len] = '\0';
    memcpy(out->characters_unmodified, utf8 + pos, valid_len);
    out->characters_unmodified[valid_len] = '\0';
    /* Text-only Unicode keystroke without touching physical kVK_ANSI_A ownership. */
    out->vk = KIDOCK_VK_INVALID;
    out->valid = true;
    return advance;
}

size_t kidock_soft_kb_process_text(kidock_soft_kb_state_t *kb,
                                   kidock_input_core_t *core,
                                   const char *utf8_text,
                                   double timestamp_sec,
                                   kidock_input_event_t *out_events,
                                   size_t cap) {
    if (!kb || !core || !utf8_text || utf8_text[0] == '\0') return 0u;
    size_t written = 0u, i = 0u;
    while (utf8_text[i] != '\0') {
        kidock_soft_kb_key_action_t act;
        i += next_soft_kb_action(utf8_text, i, kb->latched_mods, &act);
        if (!act.valid) continue;
        for (int phase = 0; phase < 2; phase++) {
            kidock_input_event_t ev;
            if (kidock_input_handle_soft_key(core, act.vk, act.extra_modifiers,
                                             act.characters, act.characters_unmodified,
                                             phase == 0, timestamp_sec, &ev)) {
                if (out_events && written < cap) out_events[written++] = ev;
            }
        }
    }
    return release_latched_mods(kb, core, timestamp_sec, out_events, written, cap);
}

size_t kidock_soft_kb_delete_backward(kidock_soft_kb_state_t *kb,
                                      kidock_input_core_t *core,
                                      double timestamp_sec,
                                      kidock_input_event_t *out_events,
                                      size_t cap) {
    return kidock_soft_kb_press_special(kb, core, KIDOCK_VK_Delete, timestamp_sec, out_events, cap);
}

bool kidock_soft_kb_toggle_modifier(kidock_soft_kb_state_t *kb,
                                    kidock_input_core_t *core,
                                    uint32_t mod_bit,
                                    double timestamp_sec,
                                    kidock_input_event_t *out_event) {
    if (!kb || !core || !out_event) return false;
    uint16_t vk = soft_mod_bit_to_vk(mod_bit);
    if (vk == KIDOCK_VK_INVALID) return false;
    bool next_down = ((kb->latched_mods & mod_bit) == 0u);
    if (next_down) kb->latched_mods |= mod_bit;
    else kb->latched_mods &= ~mod_bit;
    return kidock_input_handle_virtual_vk_from(core, KIDOCK_VKEY_SRC_SOFT_KB, vk, next_down,
                                               timestamp_sec, out_event);
}

size_t kidock_soft_kb_press_special(kidock_soft_kb_state_t *kb,
                                    kidock_input_core_t *core,
                                    uint16_t vk,
                                    double timestamp_sec,
                                    kidock_input_event_t *out_events,
                                    size_t cap) {
    if (!kb || !core || vk >= 128u) return 0u;
    size_t written = 0u;
    kidock_input_event_t ev;
    if (kidock_input_handle_soft_key(core, vk, 0u, NULL, NULL, true, timestamp_sec, &ev)) {
        if (out_events && written < cap) out_events[written++] = ev;
    }
    if (kidock_input_handle_soft_key(core, vk, 0u, NULL, NULL, false, timestamp_sec, &ev)) {
        if (out_events && written < cap) out_events[written++] = ev;
    }
    return release_latched_mods(kb, core, timestamp_sec, out_events, written, cap);
}

size_t kidock_soft_kb_reset(kidock_soft_kb_state_t *kb,
                            kidock_input_core_t *core,
                            double timestamp_sec,
                            kidock_input_event_t *out_events,
                            size_t cap) {
    return release_latched_mods(kb, core, timestamp_sec, out_events, 0u, cap);
}

#if TARGET_OS_IPHONE

@interface KiDockSoftKeyboardResponderView : UIView <UIKeyInput>
@property (nonatomic, copy, nullable) void (^onInsertText)(NSString *text);
@property (nonatomic, copy, nullable) dispatch_block_t onDeleteBackward;
@property (nonatomic, copy, nullable) dispatch_block_t onDidResign;
@property (nonatomic, copy, nullable) KiDockSoftKeyboardPressForwardBlock onPressesBegan;
@property (nonatomic, copy, nullable) KiDockSoftKeyboardPressForwardBlock onPressesEnded;
@property (nonatomic, copy, nullable) KiDockSoftKeyboardPressForwardBlock onPressesCancelled;
@property (nonatomic, strong, nullable) UIView *customAccessoryView;
@end

@implementation KiDockSoftKeyboardResponderView

- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)hasText { return YES; }

- (UITextAutocorrectionType)autocorrectionType { return UITextAutocorrectionTypeNo; }
- (UITextAutocapitalizationType)autocapitalizationType { return UITextAutocapitalizationTypeNone; }
- (UITextSpellCheckingType)spellCheckingType { return UITextSpellCheckingTypeNo; }
- (UITextSmartQuotesType)smartQuotesType { return UITextSmartQuotesTypeNo; }
- (UITextSmartDashesType)smartDashesType { return UITextSmartDashesTypeNo; }
- (UITextSmartInsertDeleteType)smartInsertDeleteType { return UITextSmartInsertDeleteTypeNo; }
- (UIKeyboardAppearance)keyboardAppearance { return UIKeyboardAppearanceDark; }

- (nullable UIView *)inputAccessoryView {
    return _customAccessoryView;
}

- (void)insertText:(NSString *)text {
    if (_onInsertText && text.length > 0u) _onInsertText(text);
}

- (void)deleteBackward {
    if (_onDeleteBackward) _onDeleteBackward();
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    NSSet<UIPress *> *unhandled = _onPressesBegan ? _onPressesBegan(presses, event) : presses;
    if (unhandled.count > 0u) [super pressesBegan:unhandled withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    NSSet<UIPress *> *unhandled = _onPressesEnded ? _onPressesEnded(presses, event) : presses;
    if (unhandled.count > 0u) [super pressesEnded:unhandled withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    NSSet<UIPress *> *unhandled = _onPressesCancelled ? _onPressesCancelled(presses, event) : presses;
    if (unhandled.count > 0u) [super pressesCancelled:unhandled withEvent:event];
}

- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (ok && _onDidResign) _onDidResign();
    return ok;
}

@end

@implementation KiDockSoftKeyboardController {
    KiDockSoftKeyboardResponderView *_responder;
    UIView *_accessoryBar;
    NSMutableDictionary<NSNumber *, UIButton *> *_modButtons;
    uint32_t _latchedMods;
    BOOL _keyboardVisible;
}

- (instancetype)initWithInputBridge:(nullable KiDockInputBridge *)inputBridge {
    self = [super init];
    if (!self) return nil;
    _inputBridge = inputBridge;
    _modButtons = [[NSMutableDictionary alloc] init];
    return self;
}

- (void)dealloc {
    [self detach];
}

- (BOOL)isKeyboardVisible {
    return _keyboardVisible && _responder.isFirstResponder;
}

- (UIButton *)makeAccessoryButton:(NSString *)title tag:(NSInteger)tag action:(SEL)action {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.title = title;
    cfg.baseForegroundColor = [UIColor whiteColor];
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(4.0, 10.0, 4.0, 10.0);
    UIFont *font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(
        NSDictionary<NSAttributedStringKey, id> *inAttrs) {
        NSMutableDictionary *out = [inAttrs mutableCopy];
        out[NSFontAttributeName] = font;
        return out;
    };
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    btn.layer.cornerRadius = 7.0;
    btn.layer.borderWidth = 0.5;
    btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    btn.clipsToBounds = YES;
    btn.tag = tag;
    [btn.heightAnchor constraintEqualToConstant:32.0].active = YES;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (UIView *)buildAccessoryBar {
    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 320.0, 44.0)];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    bar.backgroundColor = [UIColor clearColor];

    UIVisualEffectView *blur =
        [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    blur.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:blur];

    UIView *hairline = [[UIView alloc] init];
    hairline.translatesAutoresizingMaskIntoConstraints = NO;
    hairline.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
    [bar addSubview:hairline];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.showsHorizontalScrollIndicator = NO;
    [bar addSubview:scroll];

    UIButton *escBtn   = [self makeAccessoryButton:@"Esc"  tag:(NSInteger)KIDOCK_VK_Escape     action:@selector(onSpecialTap:)];
    UIButton *tabBtn   = [self makeAccessoryButton:@"Tab"  tag:(NSInteger)KIDOCK_VK_Tab        action:@selector(onSpecialTap:)];
    UIButton *ctrlBtn  = [self makeAccessoryButton:@"Ctrl" tag:(NSInteger)KIDOCK_MOD_CONTROL   action:@selector(onModToggle:)];
    UIButton *optBtn   = [self makeAccessoryButton:@"Opt"  tag:(NSInteger)KIDOCK_MOD_OPTION    action:@selector(onModToggle:)];
    UIButton *cmdBtn   = [self makeAccessoryButton:@"Cmd"  tag:(NSInteger)KIDOCK_MOD_COMMAND   action:@selector(onModToggle:)];
    UIButton *leftBtn  = [self makeAccessoryButton:@"<"    tag:(NSInteger)KIDOCK_VK_LeftArrow  action:@selector(onSpecialTap:)];
    UIButton *downBtn  = [self makeAccessoryButton:@"v"    tag:(NSInteger)KIDOCK_VK_DownArrow  action:@selector(onSpecialTap:)];
    UIButton *upBtn    = [self makeAccessoryButton:@"^"    tag:(NSInteger)KIDOCK_VK_UpArrow    action:@selector(onSpecialTap:)];
    UIButton *rightBtn = [self makeAccessoryButton:@">"    tag:(NSInteger)KIDOCK_VK_RightArrow action:@selector(onSpecialTap:)];
    UIButton *hideBtn  = [self makeAccessoryButton:@"Hide" tag:0                               action:@selector(onHideTap)];
    hideBtn.backgroundColor = [UIColor colorWithRed:0.20 green:0.42 blue:0.75 alpha:0.65];

    _modButtons[@(KIDOCK_MOD_CONTROL)] = ctrlBtn;
    _modButtons[@(KIDOCK_MOD_OPTION)]  = optBtn;
    _modButtons[@(KIDOCK_MOD_COMMAND)] = cmdBtn;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[
        escBtn, tabBtn, ctrlBtn, optBtn, cmdBtn,
        leftBtn, downBtn, upBtn, rightBtn, hideBtn
    ]];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 6.0;
    row.alignment = UIStackViewAlignmentCenter;
    [scroll addSubview:row];

    [NSLayoutConstraint activateConstraints:@[
        [blur.topAnchor constraintEqualToAnchor:bar.topAnchor],
        [blur.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
        [blur.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [blur.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],

        [hairline.topAnchor constraintEqualToAnchor:bar.topAnchor],
        [hairline.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [hairline.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],
        [hairline.heightAnchor constraintEqualToConstant:0.5],

        [scroll.topAnchor constraintEqualToAnchor:bar.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],

        [row.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:10.0],
        [row.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-10.0],
        [row.centerYAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.centerYAnchor],
    ]];
    return bar;
}

- (void)attachToHostView:(UIView *)hostView {
    [self detach];
    if (!hostView) return;

    _accessoryBar = [self buildAccessoryBar];
    /* Keep responder unhidden (1x1 alpha 0.01) so iPadOS always allows becomeFirstResponder. */
    _responder = [[KiDockSoftKeyboardResponderView alloc] initWithFrame:CGRectMake(0.0, 0.0, 1.0, 1.0)];
    _responder.hidden = NO;
    _responder.alpha = 0.01;
    _responder.userInteractionEnabled = NO;
    _responder.customAccessoryView = _accessoryBar;

    __weak KiDockSoftKeyboardController *weakSelf = self;
    _responder.onInsertText = ^(NSString *text) {
        [weakSelf handleInsertedText:text];
    };
    _responder.onDeleteBackward = ^{
        [weakSelf handleDeleteBackward];
    };
    _responder.onDidResign = ^{
        [weakSelf handleResponderResigned];
    };
    _responder.onPressesBegan = ^NSSet<UIPress *> *(NSSet<UIPress *> *p, UIPressesEvent *e) {
        KiDockSoftKeyboardController *ss = weakSelf;
        return (ss && ss.onPressesBegan) ? ss.onPressesBegan(p, e) : p;
    };
    _responder.onPressesEnded = ^NSSet<UIPress *> *(NSSet<UIPress *> *p, UIPressesEvent *e) {
        KiDockSoftKeyboardController *ss = weakSelf;
        return (ss && ss.onPressesEnded) ? ss.onPressesEnded(p, e) : p;
    };
    _responder.onPressesCancelled = ^NSSet<UIPress *> *(NSSet<UIPress *> *p, UIPressesEvent *e) {
        KiDockSoftKeyboardController *ss = weakSelf;
        return (ss && ss.onPressesCancelled) ? ss.onPressesCancelled(p, e) : p;
    };
    [hostView addSubview:_responder];
}

- (void)detach {
    [self clearLatchedModifiersAndEmit:YES];
    if (_responder) {
        _responder.onDidResign = nil;
        _responder.onPressesBegan = nil;
        _responder.onPressesEnded = nil;
        _responder.onPressesCancelled = nil;
        [_responder resignFirstResponder];
        [_responder removeFromSuperview];
        _responder = nil;
    }
    _accessoryBar = nil;
    [_modButtons removeAllObjects];
    _keyboardVisible = NO;
}

- (void)showKeyboard {
    if (!_responder || !_responder.window) return;
    BOOL became = [_responder becomeFirstResponder];
    _keyboardVisible = became;
    if (became && self.onVisibilityChanged) self.onVisibilityChanged(YES);
}

- (void)hideKeyboard {
    BOOL wasVis = _keyboardVisible;
    [self clearLatchedModifiersAndEmit:YES];
    _keyboardVisible = NO;
    if (_responder.isFirstResponder) {
        [_responder resignFirstResponder];
    }
    if (wasVis && self.onVisibilityChanged) self.onVisibilityChanged(NO);
}

- (void)toggleKeyboard {
    if (self.isKeyboardVisible) [self hideKeyboard];
    else [self showKeyboard];
}

- (void)syncModifiersClearedExternally {
    if (_latchedMods == 0u) return;
    _latchedMods = 0u;
    [self refreshModButtonStyles];
}

- (void)refreshModButtonStyles {
    for (NSNumber *bitNum in _modButtons) {
        UIButton *btn = _modButtons[bitNum];
        BOOL on = (_latchedMods & bitNum.unsignedIntValue) != 0u;
        btn.backgroundColor = on
            ? [UIColor colorWithRed:0.22 green:0.54 blue:0.96 alpha:0.90]
            : [UIColor colorWithWhite:1.0 alpha:0.12];
    }
}

- (void)clearLatchedModifiersAndEmit:(BOOL)emit {
    if (_latchedMods == 0u) return;
    uint32_t prev = _latchedMods;
    _latchedMods = 0u;
    [self refreshModButtonStyles];
    KiDockInputBridge *bridge = _inputBridge;
    if (!emit || !bridge) return;
    static const uint32_t kBits[4] = {
        KIDOCK_MOD_SHIFT, KIDOCK_MOD_CONTROL, KIDOCK_MOD_OPTION, KIDOCK_MOD_COMMAND
    };
    for (size_t i = 0u; i < 4u; i++) {
        if ((prev & kBits[i]) == 0u) continue;
        uint16_t vk = soft_mod_bit_to_vk(kBits[i]);
        if (vk != KIDOCK_VK_INVALID) [bridge emitSoftModifierKeyCode:vk down:NO];
    }
}

- (void)handleResponderResigned {
    [self clearLatchedModifiersAndEmit:YES];
    if (_keyboardVisible) {
        _keyboardVisible = NO;
        if (self.onVisibilityChanged) self.onVisibilityChanged(NO);
    }
}

- (void)handleInsertedText:(NSString *)text {
    KiDockInputBridge *bridge = _inputBridge;
    const char *utf8 = (bridge && text.length > 0u) ? text.UTF8String : NULL;
    if (!utf8) return;
    size_t i = 0u;
    while (utf8[i] != '\0') {
        kidock_soft_kb_key_action_t act;
        i += next_soft_kb_action(utf8, i, _latchedMods, &act);
        if (!act.valid) continue;
        NSString *cs = [NSString stringWithUTF8String:act.characters];
        NSString *us = [NSString stringWithUTF8String:act.characters_unmodified];
        [bridge emitSoftKeyCode:act.vk extraModifiers:act.extra_modifiers characters:cs unmodified:us down:YES];
        [bridge emitSoftKeyCode:act.vk extraModifiers:act.extra_modifiers characters:cs unmodified:us down:NO];
    }
    [self clearLatchedModifiersAndEmit:YES];
}

- (void)handleDeleteBackward {
    KiDockInputBridge *bridge = _inputBridge;
    if (!bridge) return;
    [bridge emitSoftKeyCode:KIDOCK_VK_Delete extraModifiers:0u characters:nil unmodified:nil down:YES];
    [bridge emitSoftKeyCode:KIDOCK_VK_Delete extraModifiers:0u characters:nil unmodified:nil down:NO];
    [self clearLatchedModifiersAndEmit:YES];
}

- (void)onModToggle:(UIButton *)sender {
    uint32_t bit = (uint32_t)sender.tag;
    uint16_t vk = soft_mod_bit_to_vk(bit);
    if (vk == KIDOCK_VK_INVALID) return;
    BOOL nextDown = ((_latchedMods & bit) == 0u);
    if (nextDown) _latchedMods |= bit;
    else _latchedMods &= ~bit;
    [self refreshModButtonStyles];
    [_inputBridge emitSoftModifierKeyCode:vk down:nextDown];
}

- (void)onSpecialTap:(UIButton *)sender {
    uint16_t vk = (uint16_t)sender.tag;
    KiDockInputBridge *bridge = _inputBridge;
    if (bridge) {
        [bridge emitSoftKeyCode:vk extraModifiers:0u characters:nil unmodified:nil down:YES];
        [bridge emitSoftKeyCode:vk extraModifiers:0u characters:nil unmodified:nil down:NO];
    }
    [self clearLatchedModifiersAndEmit:YES];
}

- (void)onHideTap {
    [self hideKeyboard];
}

@end

#endif /* TARGET_OS_IPHONE */
