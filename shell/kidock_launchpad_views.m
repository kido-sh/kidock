/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Launchpad visual surfaces: dark obsidian-graphite studio frosted backdrop,
 * dark translucent floating glass capsules, and dual-style macOS squircle /
 * visionOS circular liquid-glass icon cells with pointer hover and 3D tilt.
 */
#import "kidock_launchpad_views.h"

#if TARGET_OS_IPHONE
#import <QuartzCore/QuartzCore.h>
#import "kidock_icon_loader.h"
#import "kidock_launchpad_vc.h"
#include <math.h>

/* --- Obsidian Graphite Studio Frosted Backdrop View --- */

@implementation KiDockLaunchpadBackdropView {
    CAGradientLayer *_baseGradient;
    CAGradientLayer *_radialGlow;
    CAGradientLayer *_accentGlow;
    UIVisualEffectView *_frostView;
    UIView *_tintOverlay;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.backgroundColor = [UIColor colorWithRed:0.039 green:0.047 blue:0.067 alpha:1.0];

    _baseGradient = [CAGradientLayer layer];
    _baseGradient.startPoint = CGPointMake(0.08, 0.0);
    _baseGradient.endPoint = CGPointMake(0.92, 1.0);
    _baseGradient.locations = @[@0.0, @0.50, @1.0];
    [self.layer addSublayer:_baseGradient];

    /* Subtle upper studio slate radial dome for refined depth behind top bar and grid. */
    _radialGlow = [CAGradientLayer layer];
    _radialGlow.type = kCAGradientLayerRadial;
    _radialGlow.startPoint = CGPointMake(0.48, 0.16);
    _radialGlow.endPoint = CGPointMake(1.12, 0.92);
    _radialGlow.locations = @[@0.0, @0.52, @1.0];
    [self.layer addSublayer:_radialGlow];

    /* Subtle lower-right warm amber-graphite ambient counterbalance. */
    _accentGlow = [CAGradientLayer layer];
    _accentGlow.type = kCAGradientLayerRadial;
    _accentGlow.startPoint = CGPointMake(0.86, 0.88);
    _accentGlow.endPoint = CGPointMake(0.18, 0.18);
    _accentGlow.locations = @[@0.0, @0.48, @1.0];
    [self.layer addSublayer:_accentGlow];

    /* Keep UIVisualEffectView strictly at alpha 1.0 per UIKit compositing contract. */
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    _frostView = [[UIVisualEffectView alloc] initWithEffect:blur];
    _frostView.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_frostView];

    _tintOverlay = [[UIView alloc] init];
    _tintOverlay.translatesAutoresizingMaskIntoConstraints = NO;
    _tintOverlay.userInteractionEnabled = NO;
    [_frostView.contentView addSubview:_tintOverlay];

    [NSLayoutConstraint activateConstraints:@[
        [_frostView.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_frostView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_frostView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_frostView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

        [_tintOverlay.topAnchor constraintEqualToAnchor:_frostView.contentView.topAnchor],
        [_tintOverlay.leadingAnchor constraintEqualToAnchor:_frostView.contentView.leadingAnchor],
        [_tintOverlay.trailingAnchor constraintEqualToAnchor:_frostView.contentView.trailingAnchor],
        [_tintOverlay.bottomAnchor constraintEqualToAnchor:_frostView.contentView.bottomAnchor],
    ]];

    [self applyPaletteAnimated:NO];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _baseGradient.frame = self.bounds;
    _radialGlow.frame = self.bounds;
    _accentGlow.frame = self.bounds;
    [CATransaction commit];
}

- (void)setIconStyle:(KiDockHomeIconStyle)iconStyle {
    if (_iconStyle == iconStyle) return;
    _iconStyle = iconStyle;
    [self applyPaletteAnimated:YES];
}

- (void)applyPaletteAnimated:(BOOL)animated {
    BOOL vision = (_iconStyle == KiDockHomeIconStyleVisionOS);

    UIColor *c0 = vision ? [UIColor colorWithRed:0.059 green:0.078 blue:0.114 alpha:1.0]
                         : [UIColor colorWithRed:0.055 green:0.067 blue:0.090 alpha:1.0];
    UIColor *c1 = vision ? [UIColor colorWithRed:0.043 green:0.059 blue:0.090 alpha:1.0]
                         : [UIColor colorWithRed:0.039 green:0.047 blue:0.067 alpha:1.0];
    UIColor *c2 = vision ? [UIColor colorWithRed:0.024 green:0.031 blue:0.051 alpha:1.0]
                         : [UIColor colorWithRed:0.024 green:0.027 blue:0.039 alpha:1.0];
    NSArray *baseColors = @[(__bridge id)c0.CGColor, (__bridge id)c1.CGColor, (__bridge id)c2.CGColor];

    UIColor *g0 = vision ? [UIColor colorWithRed:0.408 green:0.565 blue:0.808 alpha:0.24]
                         : [UIColor colorWithRed:0.345 green:0.447 blue:0.620 alpha:0.20];
    UIColor *g1 = vision ? [UIColor colorWithRed:0.227 green:0.322 blue:0.478 alpha:0.09]
                         : [UIColor colorWithRed:0.204 green:0.259 blue:0.369 alpha:0.07];
    UIColor *gClear = [UIColor colorWithWhite:0.0 alpha:0.0];
    NSArray *glowColors = @[(__bridge id)g0.CGColor, (__bridge id)g1.CGColor, (__bridge id)gClear.CGColor];

    UIColor *a0 = vision ? [UIColor colorWithRed:0.580 green:0.463 blue:0.361 alpha:0.075]
                         : [UIColor colorWithRed:0.690 green:0.486 blue:0.282 alpha:0.10];
    UIColor *a1 = vision ? [UIColor colorWithRed:0.345 green:0.290 blue:0.259 alpha:0.025]
                         : [UIColor colorWithRed:0.431 green:0.314 blue:0.204 alpha:0.035];
    NSArray *accentColors = @[(__bridge id)a0.CGColor, (__bridge id)a1.CGColor, (__bridge id)gClear.CGColor];

    UIColor *overlayTint = vision
        ? [UIColor colorWithRed:0.035 green:0.047 blue:0.075 alpha:0.24]
        : [UIColor colorWithRed:0.031 green:0.039 blue:0.059 alpha:0.34];

    [CATransaction begin];
    [CATransaction setAnimationDuration:(animated ? 0.35 : 0.0)];
    _baseGradient.colors = baseColors;
    _radialGlow.colors = glowColors;
    _accentGlow.colors = accentColors;
    [CATransaction commit];

    if (animated) {
        [UIView animateWithDuration:0.35 animations:^{
            self->_tintOverlay.backgroundColor = overlayTint;
        }];
    } else {
        _tintOverlay.backgroundColor = overlayTint;
    }
}

@end

/* --- Dark Frosted Translucent Capsule Chrome --- */

@implementation KiDockGlassCapsuleView {
    UIVisualEffectView *_blurView;
    CGFloat _radius;
}

- (instancetype)initWithCornerRadius:(CGFloat)radius {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _radius = radius;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOffset = CGSizeMake(0.0, 8.0);
    self.layer.shadowRadius = 16.0;
    self.layer.shadowOpacity = 0.36f;

    /* Keep UIVisualEffectView strictly at alpha 1.0 per UIKit compositing contract. */
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark];
    _blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
    _blurView.translatesAutoresizingMaskIntoConstraints = NO;
    _blurView.clipsToBounds = YES;
    _blurView.layer.cornerCurve = kCACornerCurveContinuous;
    _blurView.layer.cornerRadius = radius;
    _blurView.layer.borderWidth = 0.75;
    _blurView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    _blurView.contentView.backgroundColor = [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.24];
    [self addSubview:_blurView];

    [NSLayoutConstraint activateConstraints:@[
        [_blurView.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_blurView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_blurView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_blurView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    return self;
}

- (UIView *)contentContainer {
    return _blurView.contentView;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.shadowPath =
        [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:_radius].CGPath;
}

@end

/* --- Dual-Style Launchpad Icon Cell (macOS Squircle + visionOS Circular Glass) --- */

@implementation KiDockLaunchpadCell {
    UIView *_tiltHost;
    UIView *_shadowHost;
    UIView *_visionHaloView;
    UIView *_clipHost;
    CAGradientLayer *_glassFillLayer;
    CAGradientLayer *_placeholderGradient;
    UILabel *_placeholderLabel;
    UIImageView *_iconImageView;
    CAGradientLayer *_specularSheen;
    CAGradientLayer *_rimGradient;
    CAShapeLayer *_rimMask;
    UILabel *_titleLabel;

    NSLayoutConstraint *_iconWidthConstraint;
    NSLayoutConstraint *_iconHeightConstraint;
    NSLayoutConstraint *_imgTopConstraint;
    NSLayoutConstraint *_imgLeadConstraint;
    NSLayoutConstraint *_imgTrailConstraint;
    NSLayoutConstraint *_imgBotConstraint;

    KiDockHomeIconStyle _iconStyle;
    CGFloat _iconSize;
    uint64_t _requestToken;
    BOOL _hasRealIcon;
    BOOL _isFallbackIcon;
    BOOL _showingPlaceholder;
    BOOL _isHovered;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _iconStyle = KiDockHomeIconStyleMacOS;
    _iconSize = 90.0;
    _requestToken = 1u;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    _tiltHost = [[UIView alloc] init];
    _tiltHost.translatesAutoresizingMaskIntoConstraints = NO;
    _tiltHost.clipsToBounds = NO;
    [self.contentView addSubview:_tiltHost];

    _shadowHost = [[UIView alloc] init];
    _shadowHost.translatesAutoresizingMaskIntoConstraints = NO;
    _shadowHost.clipsToBounds = NO;
    [_tiltHost addSubview:_shadowHost];

    _visionHaloView = [[UIView alloc] init];
    _visionHaloView.translatesAutoresizingMaskIntoConstraints = NO;
    _visionHaloView.alpha = 0.0;
    _visionHaloView.userInteractionEnabled = NO;
    [_shadowHost addSubview:_visionHaloView];

    _clipHost = [[UIView alloc] init];
    _clipHost.translatesAutoresizingMaskIntoConstraints = NO;
    _clipHost.clipsToBounds = YES;
    [_shadowHost addSubview:_clipHost];

    /* Lightweight translucent glass plate (avoids per-cell live UIVisualEffectView overhead). */
    _glassFillLayer = [CAGradientLayer layer];
    _glassFillLayer.startPoint = CGPointMake(0.15, 0.0);
    _glassFillLayer.endPoint = CGPointMake(0.85, 1.0);
    [_clipHost.layer addSublayer:_glassFillLayer];

    /* Zero-cost main-thread monogram placeholder while background decode runs. */
    _placeholderGradient = [CAGradientLayer layer];
    _placeholderGradient.startPoint = CGPointMake(0.0, 0.0);
    _placeholderGradient.endPoint = CGPointMake(0.0, 1.0);
    _placeholderGradient.hidden = YES;
    [_clipHost.layer addSublayer:_placeholderGradient];

    _placeholderLabel = [[UILabel alloc] init];
    _placeholderLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _placeholderLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.95];
    _placeholderLabel.textAlignment = NSTextAlignmentCenter;
    _placeholderLabel.hidden = YES;
    [_clipHost addSubview:_placeholderLabel];

    _iconImageView = [[UIImageView alloc] init];
    _iconImageView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconImageView.contentMode = UIViewContentModeScaleAspectFit;
    _iconImageView.clipsToBounds = YES;
    [_clipHost addSubview:_iconImageView];

    _specularSheen = [CAGradientLayer layer];
    _specularSheen.startPoint = CGPointMake(0.0, 0.0);
    _specularSheen.endPoint = CGPointMake(1.0, 1.0);
    _specularSheen.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.30].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.06].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
    ];
    _specularSheen.locations = @[@0.0, @0.42, @1.0];
    _specularSheen.opacity = 0.0;
    [_clipHost.layer addSublayer:_specularSheen];

    _rimGradient = [CAGradientLayer layer];
    _rimGradient.startPoint = CGPointMake(0.12, 0.0);
    _rimGradient.endPoint = CGPointMake(0.88, 1.0);
    _rimMask = [CAShapeLayer layer];
    _rimMask.fillColor = [UIColor clearColor].CGColor;
    _rimMask.strokeColor = [UIColor whiteColor].CGColor;
    _rimGradient.mask = _rimMask;
    [_clipHost.layer addSublayer:_rimGradient];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    _titleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.93];
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.numberOfLines = 2;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.contentView addSubview:_titleLabel];

    _iconWidthConstraint = [_tiltHost.widthAnchor constraintEqualToConstant:_iconSize];
    _iconHeightConstraint = [_tiltHost.heightAnchor constraintEqualToConstant:_iconSize];
    _imgTopConstraint = [_iconImageView.topAnchor constraintEqualToAnchor:_clipHost.topAnchor];
    _imgLeadConstraint = [_iconImageView.leadingAnchor constraintEqualToAnchor:_clipHost.leadingAnchor];
    _imgTrailConstraint = [_iconImageView.trailingAnchor constraintEqualToAnchor:_clipHost.trailingAnchor];
    _imgBotConstraint = [_iconImageView.bottomAnchor constraintEqualToAnchor:_clipHost.bottomAnchor];

    [NSLayoutConstraint activateConstraints:@[
        [_tiltHost.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4.0],
        [_tiltHost.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
        _iconWidthConstraint,
        _iconHeightConstraint,

        [_shadowHost.topAnchor constraintEqualToAnchor:_tiltHost.topAnchor],
        [_shadowHost.leadingAnchor constraintEqualToAnchor:_tiltHost.leadingAnchor],
        [_shadowHost.trailingAnchor constraintEqualToAnchor:_tiltHost.trailingAnchor],
        [_shadowHost.bottomAnchor constraintEqualToAnchor:_tiltHost.bottomAnchor],

        [_visionHaloView.topAnchor constraintEqualToAnchor:_shadowHost.topAnchor constant:-5.0],
        [_visionHaloView.leadingAnchor constraintEqualToAnchor:_shadowHost.leadingAnchor constant:-5.0],
        [_visionHaloView.trailingAnchor constraintEqualToAnchor:_shadowHost.trailingAnchor constant:5.0],
        [_visionHaloView.bottomAnchor constraintEqualToAnchor:_shadowHost.bottomAnchor constant:5.0],

        [_clipHost.topAnchor constraintEqualToAnchor:_shadowHost.topAnchor],
        [_clipHost.leadingAnchor constraintEqualToAnchor:_shadowHost.leadingAnchor],
        [_clipHost.trailingAnchor constraintEqualToAnchor:_shadowHost.trailingAnchor],
        [_clipHost.bottomAnchor constraintEqualToAnchor:_shadowHost.bottomAnchor],

        [_placeholderLabel.centerXAnchor constraintEqualToAnchor:_clipHost.centerXAnchor],
        [_placeholderLabel.centerYAnchor constraintEqualToAnchor:_clipHost.centerYAnchor],

        _imgTopConstraint,
        _imgLeadConstraint,
        _imgTrailConstraint,
        _imgBotConstraint,

        [_titleLabel.topAnchor constraintEqualToAnchor:_tiltHost.bottomAnchor constant:9.0],
        [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:2.0],
        [_titleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-2.0],
    ]];

    /* Attach hover recognizer to untransformed contentView to avoid self-transform jitter. */
    UIHoverGestureRecognizer *hover =
        [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(handleHoverGesture:)];
    [self.contentView addGestureRecognizer:hover];

    UIPointerInteraction *ptr = [[UIPointerInteraction alloc] initWithDelegate:self];
    [_tiltHost addInteraction:ptr];

    [self updateAppearanceColors];
    return self;
}

- (BOOL)isFramelessMacOSIcon {
    return (_iconStyle == KiDockHomeIconStyleMacOS) &&
           _hasRealIcon &&
           !_isFallbackIcon &&
           !_showingPlaceholder;
}

- (UIView *)iconPreviewView {
    return [self isFramelessMacOSIcon] ? _iconImageView : _clipHost;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self.contentView layoutIfNeeded];
    [self updateGeometryLayersAnimated:NO];
}

- (void)updateGeometryLayersAnimated:(BOOL)animated {
    CGRect b = _clipHost.bounds;
    if (CGRectGetWidth(b) <= 0.0 || CGRectGetHeight(b) <= 0.0) return;

    CGFloat side = MIN(CGRectGetWidth(b), CGRectGetHeight(b));
    BOOL vision = (_iconStyle == KiDockHomeIconStyleVisionOS);
    BOOL framelessMac = [self isFramelessMacOSIcon];
    CGFloat radius = framelessMac ? 0.0 : (CGFloat)kidock_launchpad_icon_corner_radius((double)side, _iconStyle);

    [CATransaction begin];
    if (animated) {
        [CATransaction setAnimationDuration:0.32];
        [CATransaction setAnimationTimingFunction:
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    } else {
        [CATransaction setDisableActions:YES];
    }
    _clipHost.clipsToBounds = !framelessMac;
    _iconImageView.clipsToBounds = !framelessMac;
    _clipHost.layer.cornerCurve = vision ? kCACornerCurveCircular : kCACornerCurveContinuous;
    _clipHost.layer.cornerRadius = radius;

    _glassFillLayer.frame = b;
    _placeholderGradient.frame = b;
    _specularSheen.frame = b;
    _rimGradient.frame = b;
    CGFloat lineW = vision ? 1.5 : 0.75;
    _rimMask.lineWidth = lineW;
    if (framelessMac) {
        _rimMask.path = nil;
        _shadowHost.layer.shadowPath = nil;
    } else {
        CGRect insetRect = CGRectInset(b, lineW * 0.5, lineW * 0.5);
        CGFloat innerR = MAX(0.0, radius - lineW * 0.5);
        UIBezierPath *path = vision
            ? [UIBezierPath bezierPathWithOvalInRect:insetRect]
            : [UIBezierPath bezierPathWithRoundedRect:insetRect cornerRadius:innerR];
        _rimMask.path = path.CGPath;

        UIBezierPath *shadowPath = vision
            ? [UIBezierPath bezierPathWithOvalInRect:b]
            : [UIBezierPath bezierPathWithRoundedRect:b cornerRadius:radius];
        _shadowHost.layer.shadowPath = shadowPath.CGPath;
    }

    CGRect hb = _visionHaloView.bounds;
    _visionHaloView.layer.cornerCurve = kCACornerCurveCircular;
    _visionHaloView.layer.cornerRadius = MIN(CGRectGetWidth(hb), CGRectGetHeight(hb)) * 0.5;
    [CATransaction commit];
}

- (void)updateAppearanceColors {
    BOOL vision = (_iconStyle == KiDockHomeIconStyleVisionOS);
    BOOL framelessMac = [self isFramelessMacOSIcon];
    BOOL solidTile = (_isFallbackIcon || _showingPlaceholder);

    _shadowHost.layer.shadowColor = [UIColor blackColor].CGColor;
    _iconImageView.layer.shadowColor = [UIColor blackColor].CGColor;
    _iconImageView.layer.shadowPath = nil;

    if (vision) {
        _iconImageView.layer.shadowOpacity = 0.0f;
        _shadowHost.layer.shadowOpacity = _isHovered ? 0.62f : 0.48f;
        _shadowHost.layer.shadowRadius = _isHovered ? 24.0 : 18.0;
        _shadowHost.layer.shadowOffset = CGSizeMake(0.0, _isHovered ? 14.0 : 9.0);
        _glassFillLayer.hidden = NO;
        _glassFillLayer.opacity = solidTile ? 0.14f : 1.0f;
        _glassFillLayer.colors = @[
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.20].CGColor,
            (__bridge id)[UIColor colorWithRed:0.71 green:0.78 blue:0.92 alpha:0.06].CGColor,
        ];
        _clipHost.backgroundColor = [UIColor clearColor];
        _rimGradient.hidden = NO;
        _rimGradient.opacity = 1.0f;
        _rimGradient.colors = @[
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.58].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.14].CGColor,
            (__bridge id)[UIColor colorWithRed:0.76 green:0.84 blue:1.0 alpha:0.34].CGColor,
        ];
        _visionHaloView.backgroundColor = [UIColor colorWithRed:0.59 green:0.73 blue:0.96 alpha:0.18];
    } else if (framelessMac) {
        /* Authentic macOS Launchpad presentation: frameless icon with natural alpha-contour shadow. */
        _shadowHost.layer.shadowOpacity = 0.0f;
        _iconImageView.layer.shadowOpacity = _isHovered ? 0.62f : 0.48f;
        _iconImageView.layer.shadowRadius = _isHovered ? 16.0 : 11.0;
        _iconImageView.layer.shadowOffset = CGSizeMake(0.0, _isHovered ? 10.0 : 6.0);
        _glassFillLayer.hidden = YES;
        _glassFillLayer.opacity = 0.0f;
        _rimGradient.hidden = YES;
        _rimGradient.opacity = 0.0f;
        _specularSheen.opacity = 0.0f;
        _clipHost.backgroundColor = [UIColor clearColor];
        _visionHaloView.alpha = 0.0;
    } else {
        /* Classic macOS fallback monogram tile: continuous dark smoked-glass squircle + hairline rim. */
        _iconImageView.layer.shadowOpacity = 0.0f;
        _shadowHost.layer.shadowOpacity = _isHovered ? 0.56f : 0.44f;
        _shadowHost.layer.shadowRadius = _isHovered ? 22.0 : 16.0;
        _shadowHost.layer.shadowOffset = CGSizeMake(0.0, _isHovered ? 12.0 : 8.0);
        _glassFillLayer.hidden = NO;
        _glassFillLayer.opacity = solidTile ? 0.0f : 1.0f;
        _glassFillLayer.colors = @[
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.11].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.035].CGColor,
        ];
        _clipHost.backgroundColor = [UIColor clearColor];
        _rimGradient.hidden = NO;
        _rimGradient.opacity = 1.0f;
        _rimGradient.colors = @[
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.28].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.08].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.14].CGColor,
        ];
        _visionHaloView.alpha = 0.0;
    }

    _titleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.93];
    _titleLabel.layer.shadowColor = [UIColor blackColor].CGColor;
    _titleLabel.layer.shadowOpacity = 0.70f;
    _titleLabel.layer.shadowRadius = 3.0;
    _titleLabel.layer.shadowOffset = CGSizeMake(0.0, 1.0);
}

- (void)prepareForReuse {
    [super prepareForReuse];
    _requestToken++;
    _representedCatalogID = nil;
    _isHovered = NO;
    _hasRealIcon = NO;
    _isFallbackIcon = NO;
    _showingPlaceholder = NO;
    _iconImageView.image = nil;
    _iconImageView.clipsToBounds = YES;
    _iconImageView.layer.shadowOpacity = 0.0f;
    _clipHost.clipsToBounds = YES;
    _glassFillLayer.hidden = NO;
    _rimGradient.hidden = NO;
    _placeholderGradient.hidden = YES;
    _placeholderLabel.hidden = YES;
    [_tiltHost.layer removeAllAnimations];
    _tiltHost.layer.transform = CATransform3DIdentity;
    _tiltHost.alpha = 1.0;
    _specularSheen.opacity = 0.0;
    _visionHaloView.alpha = 0.0;
}

- (void)updateIconInsets {
    CGFloat pad = (!_isFallbackIcon && !_showingPlaceholder && _iconStyle == KiDockHomeIconStyleVisionOS)
                      ? floor(_iconSize * 0.08)
                      : 0.0;
    _imgTopConstraint.constant = pad;
    _imgLeadConstraint.constant = pad;
    _imgTrailConstraint.constant = -pad;
    _imgBotConstraint.constant = -pad;
}

- (void)updateIconSize:(CGFloat)iconSize {
    if (fabs(_iconSize - iconSize) > 0.5) {
        _iconSize = iconSize;
        _iconWidthConstraint.constant = iconSize;
        _iconHeightConstraint.constant = iconSize;
        [self updateIconInsets];
        if (!_placeholderLabel.hidden) {
            CGFloat fsz = (_placeholderLabel.text.length > 1u) ? (_iconSize * 0.36) : (_iconSize * 0.44);
            _placeholderLabel.font = [UIFont systemFontOfSize:fsz weight:UIFontWeightSemibold];
        }
        [self setNeedsLayout];
        [self layoutIfNeeded];
    }
}

- (void)configureWithEntry:(KiDockAppEntry *)entry
                 iconStyle:(KiDockHomeIconStyle)style
                  iconSize:(CGFloat)iconSize {
    _requestToken++;
    _representedCatalogID = [entry.catalogIdentifier copy];
    _titleLabel.text = entry.displayName.length > 0u ? entry.displayName : @"App";
    [self updateIconSize:iconSize];
    [self applyIconStyle:style animated:NO];
}

- (void)showMonogramPlaceholderForEntry:(KiDockAppEntry *)entry {
    UIColor *topColor = nil;
    UIColor *botColor = nil;
    [KiDockIconLoader monogramPaletteColorsForEntry:entry topColor:&topColor bottomColor:&botColor];
    NSString *mono = [KiDockIconLoader monogramTextForDisplayName:entry.displayName];

    _hasRealIcon = NO;
    _showingPlaceholder = YES;
    _isFallbackIcon = YES;
    _iconImageView.image = nil;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _placeholderGradient.colors = @[(__bridge id)topColor.CGColor, (__bridge id)botColor.CGColor];
    _placeholderGradient.hidden = NO;
    [CATransaction commit];
    _placeholderLabel.text = mono;
    CGFloat fsz = (mono.length > 1u) ? (_iconSize * 0.36) : (_iconSize * 0.44);
    _placeholderLabel.font = [UIFont systemFontOfSize:fsz weight:UIFontWeightSemibold];
    _placeholderLabel.hidden = NO;
    [self updateIconInsets];
    [self updateGeometryLayersAnimated:NO];
    [self updateAppearanceColors];
}

- (void)applyIconStyle:(KiDockHomeIconStyle)style animated:(BOOL)animated {
    _iconStyle = style;
    void (^applyBlock)(void) = ^{
        [self updateIconInsets];
        [self.contentView layoutIfNeeded];
        [self updateGeometryLayersAnimated:animated];
        [self updateAppearanceColors];
        if (style == KiDockHomeIconStyleMacOS) {
            self->_visionHaloView.alpha = 0.0;
            self->_specularSheen.opacity = 0.0;
            self->_tiltHost.layer.transform = CATransform3DIdentity;
        }
    };
    if (animated) {
        [UIView animateWithDuration:0.36
                              delay:0.0
             usingSpringWithDamping:0.82
              initialSpringVelocity:0.3
                            options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                         animations:applyBlock
                         completion:nil];
    } else {
        applyBlock();
    }
}

- (void)setDecodedIconImage:(UIImage *)image isFallback:(BOOL)isFallback animated:(BOOL)animated {
    BOOL wasPlaceholder = _showingPlaceholder;
    _showingPlaceholder = NO;
    _isFallbackIcon = isFallback;
    _hasRealIcon = (!isFallback && image != nil);
    _placeholderGradient.hidden = YES;
    _placeholderLabel.hidden = YES;
    _iconImageView.contentMode = isFallback ? UIViewContentModeScaleAspectFill : UIViewContentModeScaleAspectFit;
    [self updateIconInsets];
    [self updateGeometryLayersAnimated:NO];
    [self updateAppearanceColors];
    if (animated && (_iconImageView.image != nil || wasPlaceholder)) {
        [UIView transitionWithView:_iconImageView
                          duration:0.16
                           options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:^{ self->_iconImageView.image = image; }
                        completion:nil];
    } else {
        _iconImageView.image = image;
    }
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:(highlighted ? 0.14 : 0.28)
                          delay:0.0
         usingSpringWithDamping:0.78
          initialSpringVelocity:0.35
                        options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        if (highlighted) {
            self->_tiltHost.layer.transform = CATransform3DMakeScale(0.92, 0.92, 1.0);
        } else if (self->_isHovered && self->_iconStyle == KiDockHomeIconStyleVisionOS) {
            self->_tiltHost.layer.transform = CATransform3DMakeScale(1.06, 1.06, 1.0);
        } else {
            self->_tiltHost.layer.transform = CATransform3DIdentity;
        }
    } completion:nil];
}

- (void)handleHoverGesture:(UIHoverGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan || gr.state == UIGestureRecognizerStateChanged) {
        BOOL entered = !_isHovered;
        _isHovered = YES;

        CGRect contentB = self.contentView.bounds;
        if (CGRectGetWidth(contentB) <= 1.0 || _iconSize <= 1.0) return;

        if (_iconStyle == KiDockHomeIconStyleVisionOS) {
            CGRect iconRect = CGRectMake((CGRectGetWidth(contentB) - _iconSize) * 0.5, 4.0, _iconSize, _iconSize);
            CGPoint loc = [gr locationInView:self.contentView];
            double nx = ((double)(loc.x - CGRectGetMinX(iconRect)) / (double)_iconSize) * 2.0 - 1.0;
            double ny = ((double)(loc.y - CGRectGetMinY(iconRect)) / (double)_iconSize) * 2.0 - 1.0;
            double rotX = 0.0, rotY = 0.0;
            kidock_launchpad_parallax_angles(nx, ny, &rotX, &rotY);

            CATransform3D t = CATransform3DIdentity;
            t.m34 = -1.0 / 620.0;
            t = CATransform3DScale(t, 1.06, 1.06, 1.0);
            t = CATransform3DRotate(t, (CGFloat)rotX, 1.0, 0.0, 0.0);
            t = CATransform3DRotate(t, (CGFloat)rotY, 0.0, 1.0, 0.0);

            if (entered) {
                [self updateAppearanceColors];
                [UIView animateWithDuration:0.18
                                      delay:0.0
                                    options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                                 animations:^{
                    self->_tiltHost.layer.transform = t;
                    self->_visionHaloView.alpha = 1.0;
                } completion:nil];
            } else {
                [CATransaction begin];
                [CATransaction setAnimationDuration:0.08];
                _tiltHost.layer.transform = t;
                [CATransaction commit];
            }

            [CATransaction begin];
            [CATransaction setAnimationDuration:0.10];
            _specularSheen.startPoint = CGPointMake(MAX(0.0, MIN(1.0, 0.5 - nx * 0.45)),
                                                    MAX(0.0, MIN(1.0, 0.5 - ny * 0.45)));
            _specularSheen.endPoint = CGPointMake(MAX(0.0, MIN(1.0, 0.5 + nx * 0.45)),
                                                  MAX(0.0, MIN(1.0, 0.5 + ny * 0.45)));
            _specularSheen.opacity = 0.72f;
            [CATransaction commit];
        } else if (entered) {
            /* macOS mode: update shadow elevation once on enter (UIPointerLiftEffect handles lift). */
            [UIView animateWithDuration:0.18
                                  delay:0.0
                                options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                             animations:^{
                [self updateAppearanceColors];
            } completion:nil];
        }
    } else if (_isHovered) {
        _isHovered = NO;
        [UIView animateWithDuration:0.30
                              delay:0.0
             usingSpringWithDamping:0.80
              initialSpringVelocity:0.20
                            options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                         animations:^{
            self->_tiltHost.layer.transform = CATransform3DIdentity;
            self->_visionHaloView.alpha = 0.0;
            [self updateAppearanceColors];
        } completion:nil];
        [CATransaction begin];
        [CATransaction setAnimationDuration:0.22];
        _specularSheen.opacity = 0.0f;
        [CATransaction commit];
    }
}

- (nullable UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction
                                 styleForRegion:(UIPointerRegion *)region {
    (void)region;
    UIView *targetView = [self iconPreviewView];
    if (!targetView.window || !interaction.view) return nil;
    UIPreviewParameters *params = [[UIPreviewParameters alloc] init];
    params.backgroundColor = [UIColor clearColor];
    UITargetedPreview *preview = [[UITargetedPreview alloc] initWithView:targetView parameters:params];
    CGRect frame = [interaction.view convertRect:targetView.bounds fromView:targetView];
    CGFloat radius = (CGFloat)kidock_launchpad_icon_corner_radius((double)MIN(frame.size.width, frame.size.height),
                                                                  _iconStyle);
    if (_iconStyle == KiDockHomeIconStyleVisionOS) {
        UIPointerHoverEffect *hoverEff = [UIPointerHoverEffect effectWithPreview:preview];
        hoverEff.prefersScaledContent = NO;
        hoverEff.prefersShadow = NO;
        hoverEff.preferredTintMode = UIPointerEffectTintModeNone;
        UIPointerShape *shape = [UIPointerShape shapeWithRoundedRect:frame cornerRadius:radius];
        return [UIPointerStyle styleWithEffect:hoverEff shape:shape];
    }
    if ([self isFramelessMacOSIcon]) {
        UIPointerHoverEffect *hoverEff = [UIPointerHoverEffect effectWithPreview:preview];
        hoverEff.prefersScaledContent = YES;
        hoverEff.prefersShadow = NO;
        hoverEff.preferredTintMode = UIPointerEffectTintModeNone;
        UIPointerShape *shape = [UIPointerShape shapeWithRoundedRect:frame cornerRadius:radius];
        return [UIPointerStyle styleWithEffect:hoverEff shape:shape];
    }
    UIPointerLiftEffect *liftEff = [UIPointerLiftEffect effectWithPreview:preview];
    UIPointerShape *shape = [UIPointerShape shapeWithRoundedRect:frame cornerRadius:radius];
    return [UIPointerStyle styleWithEffect:liftEff shape:shape];
}

- (void)performLaunchZoomPulseWithCompletion:(dispatch_block_t)completion {
    uint64_t pulseToken = _requestToken;
    __weak KiDockLaunchpadCell *weakSelf = self;
    [UIView animateWithDuration:0.16
                          delay:0.0
         usingSpringWithDamping:0.86
          initialSpringVelocity:0.6
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self->_tiltHost.layer.transform = CATransform3DMakeScale(1.16, 1.16, 1.0);
        self->_tiltHost.alpha = 0.85;
    } completion:^(BOOL finished) {
        (void)finished;
        if (completion) completion();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            KiDockLaunchpadCell *ss = weakSelf;
            if (!ss || ss->_requestToken != pulseToken) return;
            ss->_tiltHost.layer.transform = CATransform3DIdentity;
            ss->_tiltHost.alpha = 1.0;
        });
    }];
}

@end

#endif /* TARGET_OS_IPHONE */
