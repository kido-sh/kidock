/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * KiDock Launchpad Home Screen implementation: obsidian-graphite studio
 * frosted dark backdrop, floating dark glass search/action capsule bar,
 * responsive compositional icon grid, macOS squircle and visionOS circular
 * liquid-glass icon cells, spring zoom launch transition, and context menus.
 */
#import "kidock_launchpad_vc.h"

#include <math.h>
#include <string.h>

#if TARGET_OS_IPHONE
#import <QuartzCore/QuartzCore.h>
#import "kidock_guest_host_vc.h"
#import "kidock_icon_loader.h"
#import "kidock_launchpad_views.h"
#import "kidock_panel_bridge.h"
#import "kidock_settings_vc.h"
#import "kidock_shell_app.h"
#endif

/* --- Pure Layout, Filter, Geometry & Profile-Gating Helpers --- */

kidock_launchpad_layout_metrics_t kidock_launchpad_layout_metrics(double container_width,
                                                                  double container_height,
                                                                  bool compact_horizontal) {
    kidock_launchpad_layout_metrics_t m;
    memset(&m, 0, sizeof(m));

    double w = (isfinite(container_width) && container_width > 0.0) ? container_width : 1024.0;
    (void)container_height;

    if (compact_horizontal || w < 540.0) {
        m.columns = 3;
        m.inter_item_spacing = (w < 360.0) ? 10.0 : 14.0;
        m.line_spacing = 20.0;
        m.horizontal_inset = (w < 360.0) ? 14.0 : 20.0;
        double cellW = (w - m.horizontal_inset * 2.0 - m.inter_item_spacing * 2.0) / 3.0;
        double icon = floor(fmin(74.0, fmax(56.0, cellW - 14.0)));
        m.icon_size = icon;
        m.cell_height = icon + 44.0;
        return m;
    }

    double maxContentWidth = 1040.0;
    if (w >= 1060.0) {
        /* Wide landscape iPad (11-inch / 13-inch) and external displays: spacious 5-column grid. */
        m.columns = 5;
        m.icon_size = (w >= 1240.0) ? 100.0 : 94.0;
        m.inter_item_spacing = 28.0;
        m.line_spacing = 30.0;
        maxContentWidth = 1020.0;
    } else if (w >= 760.0) {
        /* Medium landscape or portrait iPad: balanced 4-column grid. */
        m.columns = 4;
        m.icon_size = (w >= 920.0) ? 92.0 : 86.0;
        m.inter_item_spacing = 24.0;
        m.line_spacing = 28.0;
        maxContentWidth = 820.0;
    } else {
        /* Narrow portrait iPad / Split View half-screen: calm 3-column grid. */
        m.columns = 3;
        m.icon_size = 82.0;
        m.inter_item_spacing = 22.0;
        m.line_spacing = 26.0;
        maxContentWidth = 600.0;
    }

    double targetW = fmin(w - 56.0, maxContentWidth);
    if (targetW < 240.0) targetW = fmax(240.0, w - 32.0);
    m.horizontal_inset = floor(fmax(24.0, (w - targetW) * 0.5));
    m.cell_height = m.icon_size + 46.0;
    return m;
}

double kidock_launchpad_icon_corner_radius(double icon_size, KiDockHomeIconStyle style) {
    if (!isfinite(icon_size) || icon_size <= 0.0) return 0.0;
    if (style == KiDockHomeIconStyleVisionOS) {
        return icon_size * 0.5;
    }
    return icon_size * 0.225;
}

void kidock_launchpad_parallax_angles(double norm_x,
                                      double norm_y,
                                      double * _Nullable out_rot_x,
                                      double * _Nullable out_rot_y) {
    double nx = isfinite(norm_x) ? norm_x : 0.0;
    double ny = isfinite(norm_y) ? norm_y : 0.0;
    /* Radial clamp keeps combined diagonal tilt strictly <= 9 degrees. */
    double mag = hypot(nx, ny);
    if (mag > 1.0) {
        nx /= mag;
        ny /= mag;
    }

    /* Max 9 degrees (~0.15708 rad) gentle spatial parallax tilt. */
    const double maxRad = 0.15707963267948966;
    if (out_rot_x) *out_rot_x = -ny * maxRad;
    if (out_rot_y) *out_rot_y = nx * maxRad;
}

bool kidock_launchpad_allows_catalog_mutation(bool is_read_only_bundled_catalog) {
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    return !is_read_only_bundled_catalog;
#else
    (void)is_read_only_bundled_catalog;
    return false;
#endif
}

bool kidock_launchpad_should_expose_key_commands(bool has_window,
                                                 bool has_presented_vc,
                                                 bool has_nav_presented_vc) {
    return has_window && !has_presented_vc && !has_nav_presented_vc;
}

NSArray<KiDockAppEntry *> *kidock_launchpad_filter_apps(NSArray<KiDockAppEntry *> *apps,
                                                        NSString * _Nullable query) {
    if (!apps || apps.count == 0u) return @[];
    NSString *trimmed = [query stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0u) {
        return [apps copy];
    }
    NSStringCompareOptions opts = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    NSMutableArray<KiDockAppEntry *> *matched = [NSMutableArray arrayWithCapacity:apps.count];
    for (KiDockAppEntry *entry in apps) {
        if ((entry.displayName.length > 0u &&
             [entry.displayName rangeOfString:trimmed options:opts].location != NSNotFound) ||
            (entry.bundleIdentifier.length > 0u &&
             [entry.bundleIdentifier rangeOfString:trimmed options:opts].location != NSNotFound) ||
            (entry.catalogIdentifier.length > 0u &&
             [entry.catalogIdentifier rangeOfString:trimmed options:opts].location != NSNotFound)) {
            [matched addObject:entry];
        }
    }
    return [matched copy];
}

#if TARGET_OS_IPHONE

static NSString *const kLaunchpadCellReuseID = @"KiDockLaunchpadCell";

static NSString *launchpad_format_bytes(uint64_t bytes) {
    double b = (double)bytes;
    if (bytes >= 1024ULL * 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%.2f GiB", b / (1024.0 * 1024.0 * 1024.0)];
    }
    if (bytes >= 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%.1f MiB", b / (1024.0 * 1024.0)];
    }
    if (bytes >= 1024ULL) {
        return [NSString stringWithFormat:@"%.0f KiB", b / 1024.0];
    }
    return [NSString stringWithFormat:@"%llu B", (unsigned long long)bytes];
}

/* --- KiDockLaunchpadViewController --- */

@interface KiDockLaunchpadViewController () <UICollectionViewDataSource,
                                             UICollectionViewDelegate,
                                             UITextFieldDelegate>
@end

@implementation KiDockLaunchpadViewController {
    KiDockLaunchpadBackdropView *_backdropView;
    UICollectionView *_collectionView;
    UIRefreshControl *_refreshControl;
    UIStackView *_topBarStack;
    KiDockGlassCapsuleView *_searchCapsule;
    UITextField *_searchField;
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    KiDockGlassCapsuleView *_importCapsule;
    UIButton *_emptyImportButton;
#endif
    KiDockGlassCapsuleView *_settingsCapsule;

    UIStackView *_emptyStateStack;
    UIImageView *_emptyIconView;
    UILabel *_emptyTitleLabel;
    UIButton *_clearSearchButton;

    NSArray<KiDockAppEntry *> *_allApps;
    NSArray<KiDockAppEntry *> *_filteredApps;
    KiDockHomeIconStyle _currentIconStyle;
    CGFloat _currentIconSize;
    CGFloat _lastAppliedIconSize;
    CGFloat _lastLayoutWidth;
    BOOL _isPresentingLaunch;
    BOOL _reloadInFlight;
    BOOL _reloadPending;
    BOOL _forceNextReload;

    id _catalogObs;
    id _settingsObs;
    id _foregroundObs;
    id _sceneActivateObs;
}

- (instancetype)initWithCatalog:(KiDockAppCatalog *)catalog
                runtimeDelegate:(nullable id<KiDockRuntimeHostDelegate>)runtimeDelegate {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _catalog = catalog;
    _runtimeDelegate = runtimeDelegate;
    _allApps = @[];
    _filteredApps = @[];
    _currentIconStyle = [KiDockSettings sharedSettings].homeIconStyle;
    _currentIconSize = 90.0;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.title = @"KiDock";
    return self;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil {
    (void)nibNameOrNil; (void)nibBundleOrNil;
    return [self initWithCatalog:[KiDockAppCatalog defaultCatalog]
                 runtimeDelegate:[KiDockShellAppDelegate sharedRuntimeDelegate]];
}

- (void)dealloc {
    if (_catalogObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_catalogObs];
        _catalogObs = nil;
    }
    if (_settingsObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_settingsObs];
        _settingsObs = nil;
    }
    if (_foregroundObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_foregroundObs];
        _foregroundObs = nil;
    }
    if (_sceneActivateObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_sceneActivateObs];
        _sceneActivateObs = nil;
    }
}

- (UICollectionViewCompositionalLayout *)makeCompositionalLayout {
    __weak KiDockLaunchpadViewController *weakSelf = self;
    return [[UICollectionViewCompositionalLayout alloc]
        initWithSectionProvider:^NSCollectionLayoutSection * _Nullable(NSInteger sectionIndex,
                                                                       id<NSCollectionLayoutEnvironment> env) {
        (void)sectionIndex;
        CGSize sz = env.container.effectiveContentSize;
        BOOL compactH = (env.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassCompact);
        kidock_launchpad_layout_metrics_t m =
            kidock_launchpad_layout_metrics((double)sz.width, (double)sz.height, compactH);

        KiDockLaunchpadViewController *ss = weakSelf;
        if (ss) {
            ss->_currentIconSize = (CGFloat)m.icon_size;
        }

        NSCollectionLayoutSize *itemSize =
            [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1.0 / (CGFloat)m.columns]
                                           heightDimension:[NSCollectionLayoutDimension absoluteDimension:(CGFloat)m.cell_height]];
        NSCollectionLayoutItem *item = [NSCollectionLayoutItem itemWithLayoutSize:itemSize];

        NSCollectionLayoutSize *groupSize =
            [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1.0]
                                           heightDimension:[NSCollectionLayoutDimension absoluteDimension:(CGFloat)m.cell_height]];
        NSCollectionLayoutGroup *group =
            [NSCollectionLayoutGroup horizontalGroupWithLayoutSize:groupSize
                                                  repeatingSubitem:item
                                                             count:m.columns];
        group.interItemSpacing = [NSCollectionLayoutSpacing fixedSpacing:(CGFloat)m.inter_item_spacing];

        NSCollectionLayoutSection *section = [NSCollectionLayoutSection sectionWithGroup:group];
        section.interGroupSpacing = (CGFloat)m.line_spacing;
        section.contentInsets = NSDirectionalEdgeInsetsMake(86.0,
                                                            (CGFloat)m.horizontal_inset,
                                                            44.0,
                                                            (CGFloat)m.horizontal_inset);
        return section;
    }];
}

- (UIButton *)makeCapsuleIconButtonWithSystemImage:(NSString *)symbolName
                                             title:(nullable NSString *)title
                                            action:(SEL)action {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.baseForegroundColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIImageSymbolConfiguration *symCfg =
        [UIImageSymbolConfiguration configurationWithPointSize:15.5 weight:UIImageSymbolWeightSemibold];
    cfg.image = [UIImage systemImageNamed:symbolName withConfiguration:symCfg];
    if (title.length > 0u) {
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold],
        };
        cfg.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:attrs];
        cfg.imagePadding = 6.0;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(0.0, 14.0, 0.0, 16.0);
    } else {
        cfg.contentInsets = NSDirectionalEdgeInsetsZero;
    }
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.pointerInteractionEnabled = YES;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)buildFloatingTopBar {
    _topBarStack = [[UIStackView alloc] init];
    _topBarStack.translatesAutoresizingMaskIntoConstraints = NO;
    _topBarStack.axis = UILayoutConstraintAxisHorizontal;
    _topBarStack.alignment = UIStackViewAlignmentCenter;
    _topBarStack.spacing = 10.0;
    [self.view addSubview:_topBarStack];

    /* Search capsule pill. */
    _searchCapsule = [[KiDockGlassCapsuleView alloc] initWithCornerRadius:22.0];
    [_searchCapsule setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [_searchCapsule setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIImageSymbolConfiguration *searchSym =
        [UIImageSymbolConfiguration configurationWithPointSize:14.5 weight:UIImageSymbolWeightMedium];
    UIImageView *magIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"
                                                                      withConfiguration:searchSym]];
    magIcon.translatesAutoresizingMaskIntoConstraints = NO;
    magIcon.tintColor = [UIColor colorWithWhite:1.0 alpha:0.62];
    [magIcon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _searchField = [[UITextField alloc] init];
    _searchField.translatesAutoresizingMaskIntoConstraints = NO;
    _searchField.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:@"Search Apps"
            attributes:@{
                NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.48],
                NSFontAttributeName: [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular],
            }];
    _searchField.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
    _searchField.textColor = [UIColor colorWithWhite:1.0 alpha:0.95];
    _searchField.tintColor = [UIColor colorWithRed:0.55 green:0.74 blue:1.0 alpha:1.0];
    _searchField.keyboardAppearance = UIKeyboardAppearanceDark;
    _searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _searchField.returnKeyType = UIReturnKeySearch;
    _searchField.autocorrectionType = UITextAutocorrectionTypeNo;
    _searchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _searchField.delegate = self;
    [_searchField addTarget:self action:@selector(onSearchTextChanged:)
           forControlEvents:UIControlEventEditingChanged];

    [_searchCapsule.contentContainer addSubview:magIcon];
    [_searchCapsule.contentContainer addSubview:_searchField];
    [NSLayoutConstraint activateConstraints:@[
        [_searchCapsule.heightAnchor constraintEqualToConstant:44.0],
        [magIcon.leadingAnchor constraintEqualToAnchor:_searchCapsule.contentContainer.leadingAnchor constant:14.0],
        [magIcon.centerYAnchor constraintEqualToAnchor:_searchCapsule.contentContainer.centerYAnchor],
        [_searchField.leadingAnchor constraintEqualToAnchor:magIcon.trailingAnchor constant:8.0],
        [_searchField.trailingAnchor constraintEqualToAnchor:_searchCapsule.contentContainer.trailingAnchor constant:-10.0],
        [_searchField.topAnchor constraintEqualToAnchor:_searchCapsule.contentContainer.topAnchor],
        [_searchField.bottomAnchor constraintEqualToAnchor:_searchCapsule.contentContainer.bottomAnchor],
    ]];
    [_topBarStack addArrangedSubview:_searchCapsule];

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    if (kidock_launchpad_allows_catalog_mutation(_catalog.isReadOnlyBundledCatalog)) {
        _importCapsule = [[KiDockGlassCapsuleView alloc] initWithCornerRadius:22.0];
        [_importCapsule setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_importCapsule setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIButton *importBtn = [self makeCapsuleIconButtonWithSystemImage:@"plus"
                                                                   title:@"Import"
                                                                  action:@selector(onImportTapped)];
        importBtn.accessibilityLabel = @"Import App";
        [_importCapsule.contentContainer addSubview:importBtn];
        [NSLayoutConstraint activateConstraints:@[
            [_importCapsule.heightAnchor constraintEqualToConstant:44.0],
            [importBtn.topAnchor constraintEqualToAnchor:_importCapsule.contentContainer.topAnchor],
            [importBtn.leadingAnchor constraintEqualToAnchor:_importCapsule.contentContainer.leadingAnchor],
            [importBtn.trailingAnchor constraintEqualToAnchor:_importCapsule.contentContainer.trailingAnchor],
            [importBtn.bottomAnchor constraintEqualToAnchor:_importCapsule.contentContainer.bottomAnchor],
        ]];
        [_topBarStack addArrangedSubview:_importCapsule];
    }
#endif

    _settingsCapsule = [[KiDockGlassCapsuleView alloc] initWithCornerRadius:22.0];
    UIButton *settingsBtn = [self makeCapsuleIconButtonWithSystemImage:@"gearshape"
                                                                 title:nil
                                                                action:@selector(onSettingsTapped)];
    settingsBtn.accessibilityLabel = @"Settings";
    [_settingsCapsule.contentContainer addSubview:settingsBtn];
    [NSLayoutConstraint activateConstraints:@[
        [_settingsCapsule.widthAnchor constraintEqualToConstant:44.0],
        [_settingsCapsule.heightAnchor constraintEqualToConstant:44.0],
        [settingsBtn.topAnchor constraintEqualToAnchor:_settingsCapsule.contentContainer.topAnchor],
        [settingsBtn.leadingAnchor constraintEqualToAnchor:_settingsCapsule.contentContainer.leadingAnchor],
        [settingsBtn.trailingAnchor constraintEqualToAnchor:_settingsCapsule.contentContainer.trailingAnchor],
        [settingsBtn.bottomAnchor constraintEqualToAnchor:_settingsCapsule.contentContainer.bottomAnchor],
    ]];
    [_topBarStack addArrangedSubview:_settingsCapsule];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *maxW = [_topBarStack.widthAnchor constraintLessThanOrEqualToConstant:680.0];
    NSLayoutConstraint *prefW = [_topBarStack.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-40.0];
    prefW.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [_topBarStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:14.0],
        [_topBarStack.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_topBarStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16.0],
        [_topBarStack.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16.0],
        maxW,
        prefW,
    ]];
}

- (void)buildEmptyStateView {
    _emptyStateStack = [[UIStackView alloc] init];
    _emptyStateStack.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyStateStack.axis = UILayoutConstraintAxisVertical;
    _emptyStateStack.alignment = UIStackViewAlignmentCenter;
    _emptyStateStack.spacing = 16.0;
    _emptyStateStack.hidden = YES;
    [self.view addSubview:_emptyStateStack];

    UIImageSymbolConfiguration *symCfg =
        [UIImageSymbolConfiguration configurationWithPointSize:44.0 weight:UIImageSymbolWeightLight];
    _emptyIconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"square.grid.2x2"
                                                                withConfiguration:symCfg]];
    _emptyIconView.tintColor = [UIColor colorWithWhite:1.0 alpha:0.52];
    [_emptyStateStack addArrangedSubview:_emptyIconView];

    _emptyTitleLabel = [[UILabel alloc] init];
    _emptyTitleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightMedium];
    _emptyTitleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.76];
    _emptyTitleLabel.textAlignment = NSTextAlignmentCenter;
    _emptyTitleLabel.numberOfLines = 0;
    [_emptyStateStack addArrangedSubview:_emptyTitleLabel];

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    if (kidock_launchpad_allows_catalog_mutation(_catalog.isReadOnlyBundledCatalog)) {
        UIButtonConfiguration *ctaCfg = [UIButtonConfiguration filledButtonConfiguration];
        ctaCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        ctaCfg.baseBackgroundColor = [UIColor systemBlueColor];
        ctaCfg.baseForegroundColor = [UIColor whiteColor];
        ctaCfg.contentInsets = NSDirectionalEdgeInsetsMake(12.0, 22.0, 12.0, 22.0);
        UIImageSymbolConfiguration *plusCfg =
            [UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightSemibold];
        ctaCfg.image = [UIImage systemImageNamed:@"plus" withConfiguration:plusCfg];
        ctaCfg.imagePadding = 7.0;
        ctaCfg.attributedTitle = [[NSAttributedString alloc]
            initWithString:@"Import App"
                attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold]}];
        _emptyImportButton = [UIButton buttonWithConfiguration:ctaCfg primaryAction:nil];
        _emptyImportButton.pointerInteractionEnabled = YES;
        [_emptyImportButton addTarget:self action:@selector(onImportTapped)
                     forControlEvents:UIControlEventTouchUpInside];
        [_emptyStateStack addArrangedSubview:_emptyImportButton];
    }
#endif

    UIButtonConfiguration *clearCfg = [UIButtonConfiguration tintedButtonConfiguration];
    clearCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    clearCfg.contentInsets = NSDirectionalEdgeInsetsMake(9.0, 18.0, 9.0, 18.0);
    clearCfg.title = @"Clear Search";
    _clearSearchButton = [UIButton buttonWithConfiguration:clearCfg primaryAction:nil];
    _clearSearchButton.hidden = YES;
    _clearSearchButton.pointerInteractionEnabled = YES;
    [_clearSearchButton addTarget:self action:@selector(onClearSearchTapped)
                 forControlEvents:UIControlEventTouchUpInside];
    [_emptyStateStack addArrangedSubview:_clearSearchButton];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_emptyStateStack.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_emptyStateStack.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:12.0],
        [_emptyStateStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:32.0],
        [_emptyStateStack.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-32.0],
    ]];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithRed:0.039 green:0.047 blue:0.067 alpha:1.0];

    _backdropView = [[KiDockLaunchpadBackdropView alloc] initWithFrame:self.view.bounds];
    _backdropView.translatesAutoresizingMaskIntoConstraints = NO;
    _backdropView.iconStyle = _currentIconStyle;
    [self.view addSubview:_backdropView];
    [NSLayoutConstraint activateConstraints:@[
        [_backdropView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_backdropView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_backdropView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_backdropView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    _collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero
                                         collectionViewLayout:[self makeCompositionalLayout]];
    _collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    _collectionView.backgroundColor = [UIColor clearColor];
    _collectionView.alwaysBounceVertical = YES;
    _collectionView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    [_collectionView registerClass:[KiDockLaunchpadCell class]
        forCellWithReuseIdentifier:kLaunchpadCellReuseID];
    _refreshControl = [[UIRefreshControl alloc] init];
    _refreshControl.tintColor = [UIColor colorWithWhite:1.0 alpha:0.65];
    [_refreshControl addTarget:self action:@selector(onPullToRefresh:)
              forControlEvents:UIControlEventValueChanged];
    _collectionView.refreshControl = _refreshControl;
    [self.view addSubview:_collectionView];
    [NSLayoutConstraint activateConstraints:@[
        [_collectionView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_collectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_collectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_collectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    [self buildFloatingTopBar];
    [self buildEmptyStateView];

    __weak KiDockLaunchpadViewController *weakSelf = self;
    _catalogObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:KiDockCatalogDidChangeNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        KiDockLaunchpadViewController *ss = weakSelf;
        if (!ss) return;
        [[KiDockIconLoader sharedLoader] invalidateAllCachedIcons];
        ss->_forceNextReload = YES;
        [ss reloadInstalledApps];
    }];

    _settingsObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:KiDockSettingsDidChangeNotification
                    object:[KiDockSettings sharedSettings]
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf handleSettingsDidChange];
    }];

    _foregroundObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationWillEnterForegroundNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf reloadIfVisibleAndUnobstructed];
    }];

    _sceneActivateObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:UISceneDidActivateNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        KiDockLaunchpadViewController *ss = weakSelf;
        if (!ss) return;
        UIWindowScene *myScene = ss.viewIfLoaded.window.windowScene;
        if (myScene && note.object == myScene) {
            [ss reloadIfVisibleAndUnobstructed];
        }
    }];

    [self reloadInstalledApps];
}

- (void)reloadIfVisibleAndUnobstructed {
    if (kidock_launchpad_should_expose_key_commands(
            self.viewIfLoaded.window != nil,
            self.presentedViewController != nil,
            self.navigationController.presentedViewController != nil)) {
        [self reloadInstalledApps];
    }
}

- (void)onPullToRefresh:(UIRefreshControl *)sender {
    (void)sender;
    [[KiDockIconLoader sharedLoader] invalidateAllCachedIcons];
    _forceNextReload = YES;
    [self reloadInstalledApps];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _isPresentingLaunch = NO;
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    [self handleSettingsDidChange];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [KiDockShellAppDelegate setActiveMenuBridge:nil];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = CGRectGetWidth(self.view.bounds);
    if (w > 0.0 && fabs(w - _lastLayoutWidth) > 0.5) {
        _lastLayoutWidth = w;
        [_collectionView.collectionViewLayout invalidateLayout];
        [_collectionView layoutIfNeeded];
    }
    if (fabs(_currentIconSize - _lastAppliedIconSize) > 0.5) {
        _lastAppliedIconSize = _currentIconSize;
        for (UICollectionViewCell *cell in _collectionView.visibleCells) {
            if ([cell isKindOfClass:[KiDockLaunchpadCell class]]) {
                [(KiDockLaunchpadCell *)cell updateIconSize:_currentIconSize];
            }
        }
    }
}

- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        [self->_collectionView.collectionViewLayout invalidateLayout];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        self->_lastAppliedIconSize = self->_currentIconSize;
        for (UICollectionViewCell *cell in self->_collectionView.visibleCells) {
            if ([cell isKindOfClass:[KiDockLaunchpadCell class]]) {
                [(KiDockLaunchpadCell *)cell updateIconSize:self->_currentIconSize];
            }
        }
    }];
}

- (NSArray<UIKeyCommand *> *)keyCommands {
    if (!kidock_launchpad_should_expose_key_commands(
            self.viewIfLoaded.window != nil,
            self.presentedViewController != nil,
            self.navigationController.presentedViewController != nil)) {
        return @[];
    }
    UIKeyCommand *findCmd = [UIKeyCommand commandWithTitle:@"Search Apps"
                                                     image:nil
                                                    action:@selector(onFocusSearchCommand)
                                                     input:@"f"
                                             modifierFlags:UIKeyModifierCommand
                                              propertyList:nil];
    UIKeyCommand *settingsCmd = [UIKeyCommand commandWithTitle:@"Settings"
                                                         image:nil
                                                        action:@selector(onSettingsTapped)
                                                         input:@","
                                                 modifierFlags:UIKeyModifierCommand
                                                  propertyList:nil];
    UIKeyCommand *refreshCmd = [UIKeyCommand commandWithTitle:@"Refresh Apps"
                                                        image:nil
                                                       action:@selector(reloadInstalledApps)
                                                        input:@"r"
                                                modifierFlags:UIKeyModifierCommand
                                                 propertyList:nil];
    UIKeyCommand *escCmd = [UIKeyCommand commandWithTitle:@"Clear Search"
                                                    image:nil
                                                   action:@selector(onEscapeCommand)
                                                    input:UIKeyInputEscape
                                            modifierFlags:0
                                             propertyList:nil];
    return @[findCmd, settingsCmd, refreshCmd, escCmd];
}

- (void)onFocusSearchCommand {
    [_searchField becomeFirstResponder];
}

- (void)onEscapeCommand {
    if (_searchField.text.length > 0u) {
        _searchField.text = @"";
        [self applySearchFilterAndRefresh];
    }
    [_searchField resignFirstResponder];
}

- (void)handleSettingsDidChange {
    KiDockHomeIconStyle newStyle = [KiDockSettings sharedSettings].homeIconStyle;
    if (newStyle == _currentIconStyle) return;
    _currentIconStyle = newStyle;
    _backdropView.iconStyle = newStyle;
    for (UICollectionViewCell *cell in _collectionView.visibleCells) {
        if ([cell isKindOfClass:[KiDockLaunchpadCell class]]) {
            [(KiDockLaunchpadCell *)cell applyIconStyle:newStyle animated:YES];
        }
    }
}

- (void)updateEmptyStateVisibility {
    BOOL hasApps = (_allApps.count > 0u);
    BOOL hasMatches = (_filteredApps.count > 0u);
    _emptyStateStack.hidden = hasMatches;
    if (hasMatches) return;

    if (!hasApps) {
        _emptyIconView.image = [UIImage systemImageNamed:@"square.grid.2x2"
                                       withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:44.0
                                                                                                         weight:UIImageSymbolWeightLight]];
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
        BOOL canMutate = kidock_launchpad_allows_catalog_mutation(_catalog.isReadOnlyBundledCatalog);
        _emptyTitleLabel.text = canMutate
            ? @"Import a macOS ARM64 app to get started"
            : @"No bundled macOS apps are installed";
        _emptyImportButton.hidden = !canMutate;
#else
        _emptyTitleLabel.text = @"No bundled macOS apps are installed";
#endif
        _clearSearchButton.hidden = YES;
    } else {
        _emptyIconView.image = [UIImage systemImageNamed:@"magnifyingglass"
                                       withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:40.0
                                                                                                         weight:UIImageSymbolWeightLight]];
        _emptyTitleLabel.text = @"No Matching Apps";
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
        _emptyImportButton.hidden = YES;
#endif
        _clearSearchButton.hidden = NO;
    }
}

static BOOL app_entries_visually_equal(NSArray<KiDockAppEntry *> *a, NSArray<KiDockAppEntry *> *b) {
    if (a.count != b.count) return NO;
    for (NSUInteger i = 0u; i < a.count; i++) {
        KiDockAppEntry *ea = a[i];
        KiDockAppEntry *eb = b[i];
        if (![ea.catalogIdentifier isEqualToString:eb.catalogIdentifier] ||
            ![ea.displayName isEqualToString:eb.displayName] ||
            ![ea.bundleIdentifier isEqualToString:eb.bundleIdentifier]) {
            return NO;
        }
        BOOL sameDate = (ea.modifiedDate == eb.modifiedDate) ||
                        (ea.modifiedDate != nil && eb.modifiedDate != nil &&
                         [ea.modifiedDate isEqualToDate:eb.modifiedDate]);
        if (!sameDate) return NO;
    }
    return YES;
}

- (void)applySearchFilterAndRefreshForceReload:(BOOL)forceReload {
    NSArray<KiDockAppEntry *> *next = kidock_launchpad_filter_apps(_allApps, _searchField.text);
    BOOL changed = forceReload || !app_entries_visually_equal(_filteredApps, next);
    _filteredApps = next;
    [self updateEmptyStateVisibility];
    if (changed) {
        [_collectionView reloadData];
    }
}

- (void)applySearchFilterAndRefresh {
    [self applySearchFilterAndRefreshForceReload:NO];
}

- (void)onSearchTextChanged:(UITextField *)field {
    /* Do not filter mid-composition during CJK / multi-character IME input. */
    if (field.markedTextRange != nil) return;
    [self applySearchFilterAndRefresh];
}

- (void)onClearSearchTapped {
    _searchField.text = @"";
    [_searchField resignFirstResponder];
    [self applySearchFilterAndRefresh];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    [self applySearchFilterAndRefresh];
    return YES;
}

- (void)reloadInstalledApps {
    if (_reloadInFlight) {
        _reloadPending = YES;
        return;
    }
    _reloadInFlight = YES;
    _reloadPending = NO;

    KiDockAppCatalog *cat = _catalog;
    __weak KiDockLaunchpadViewController *weakSelf = self;
    dispatch_async(cat.ioQueue, ^{
        NSArray<KiDockAppEntry *> *fresh = [cat listInstalledApps];
        dispatch_async(dispatch_get_main_queue(), ^{
            KiDockLaunchpadViewController *ss = weakSelf;
            if (!ss) return;
            ss->_reloadInFlight = NO;
            ss->_allApps = fresh ?: @[];
            BOOL forceReload = ss->_forceNextReload || ss->_refreshControl.isRefreshing;
            if (!ss->_reloadPending) {
                ss->_forceNextReload = NO;
            }
            [ss applySearchFilterAndRefreshForceReload:forceReload];
            if (ss->_reloadPending) {
                ss->_reloadPending = NO;
                [ss reloadInstalledApps];
            } else if (ss->_refreshControl.isRefreshing) {
                [ss->_refreshControl endRefreshing];
            }
        });
    });
}

- (void)onSettingsTapped {
    [self presentSettingsForApp:nil];
}

- (void)presentSettingsForApp:(nullable KiDockAppEntry *)entry {
    UINavigationController *modal =
        [KiDockSettingsViewController wrappedModalWithSettings:[KiDockSettings sharedSettings]
                                                      appEntry:entry
                                                  onDidDismiss:nil];
    modal.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self presentViewController:modal animated:YES completion:nil];
}

- (void)presentAlertWithTitle:(NSString *)title
                      message:(NSString *)message
                confirmAction:(nullable UIAlertAction *)extraAction {
    [KiDockShellAppDelegate presentAlertOnController:self
                                               title:title
                                             message:message
                                       confirmAction:extraAction];
}

/* --- Import, Launch, Cache Cleanup & Removal --- */

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
- (void)importExternalURLs:(NSArray<NSURL *> *)urls requiresSecurityScope:(BOOL)requiresScope {
    if (!kidock_launchpad_allows_catalog_mutation(_catalog.isReadOnlyBundledCatalog)) return;
    [KiDockShellAppDelegate importExternalURLs:urls
                         requiresSecurityScope:requiresScope
                                       catalog:_catalog
                               runtimeDelegate:self.runtimeDelegate
                                     presenter:self];
}

- (void)onImportTapped {
    if (!kidock_launchpad_allows_catalog_mutation(_catalog.isReadOnlyBundledCatalog)) return;
    KiDockPanelRequest *req = [KiDockPanelRequest openPanelRequest];
    req.allowedExtensions = @[@"app", @"zip", @"dmg"];
    req.canChooseFiles = YES;
    req.openAsCopy = YES;

    __weak KiDockLaunchpadViewController *weakSelf = self;
    [[KiDockPanelBridge sharedBridge] presentPanelWithRequest:req
                                           fromViewController:self
                                                   completion:^(KiDockPanelResult res, NSArray<NSURL *> *urls) {
        if (res != KiDockPanelResultOK || urls.count == 0u) return;
        [weakSelf importExternalURLs:urls requiresSecurityScope:NO];
    }];
}

- (void)confirmAndRemoveApp:(KiDockAppEntry *)entry {
    if (!entry || !kidock_launchpad_allows_catalog_mutation(_catalog.isReadOnlyBundledCatalog)) return;
    if ([KiDockShellAppDelegate isAppCurrentlyRunning:entry]) {
        [self presentAlertWithTitle:@"App Currently Running"
                            message:@"Close all running windows for this app before removing it."
                      confirmAction:nil];
        return;
    }
    __weak KiDockLaunchpadViewController *weakSelf = self;
    UIAlertAction *delAct = [UIAlertAction actionWithTitle:@"Remove"
                                                     style:UIAlertActionStyleDestructive
                                                   handler:^(UIAlertAction * _Nonnull a) {
        (void)a;
        KiDockLaunchpadViewController *ss = weakSelf;
        if (!ss) return;
        NSString *expectedBID = entry.bundleIdentifier ?: @"";
        BOOL lockAcquired = NO;
        if (expectedBID.length > 0u) {
            lockAcquired = [KiDockShellAppDelegate beginCacheCleanupForBundleIdentifier:expectedBID];
        }
        if ([KiDockShellAppDelegate isAppCurrentlyRunning:entry] ||
            (expectedBID.length > 0u && !lockAcquired)) {
            if (lockAcquired) {
                [KiDockShellAppDelegate endCacheCleanupForBundleIdentifier:expectedBID];
            }
            [ss presentAlertWithTitle:@"App Currently Busy"
                              message:@"Close all running windows for this app before removing it."
                        confirmAction:nil];
            return;
        }
        KiDockAppCatalog *cat = ss->_catalog;
        NSString *catID = entry.catalogIdentifier;
        dispatch_async(cat.ioQueue, ^{
            NSError *err = nil;
            BOOL ok = NO;
            @try {
                ok = [cat removeAppWithCatalogIdentifier:catID
                                expectedBundleIdentifier:expectedBID
                                                   error:&err];
            } @finally {
                if (lockAcquired) {
                    [KiDockShellAppDelegate endCacheCleanupForBundleIdentifier:expectedBID];
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!ok) {
                    [ss presentAlertWithTitle:@"Remove Failed"
                                      message:err.localizedDescription ?: @"Error"
                                confirmAction:nil];
                }
                [[NSNotificationCenter defaultCenter] postNotificationName:KiDockCatalogDidChangeNotification
                                                                    object:cat];
            });
        });
    }];
    NSString *msg = [NSString stringWithFormat:@"Remove %@ from KiDock?", entry.displayName ?: @"this app"];
    [self presentAlertWithTitle:@"Remove App" message:msg confirmAction:delAct];
}
#endif

- (void)confirmAndClearCacheForApp:(KiDockAppEntry *)entry {
    if (!entry || entry.bundleIdentifier.length == 0u) return;
    if ([KiDockShellAppDelegate isAppCurrentlyRunning:entry]) {
        [self presentAlertWithTitle:@"App Currently Running"
                            message:@"Close this app before clearing its container cache."
                      confirmAction:nil];
        return;
    }
    NSString *bid = entry.bundleIdentifier;
    NSString *name = entry.displayName ?: @"this app";
    __weak KiDockLaunchpadViewController *weakSelf = self;
    UIAlertAction *clearAct = [UIAlertAction actionWithTitle:@"Clear Cache"
                                                       style:UIAlertActionStyleDestructive
                                                     handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        KiDockLaunchpadViewController *ss = weakSelf;
        if (!ss) return;
        if ([KiDockShellAppDelegate isAppCurrentlyRunning:entry] ||
            ![KiDockShellAppDelegate beginCacheCleanupForBundleIdentifier:bid]) {
            [ss presentAlertWithTitle:@"App Currently Busy"
                              message:@"Close this app and wait for any active cleanup before clearing its container cache."
                        confirmAction:nil];
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            uint64_t reclaimed = 0u;
            NSError *err = nil;
            BOOL ok = NO;
            @try {
                ok = [KiDockSettings clearContainerCacheForBundleIdentifier:bid
                                                           documentsRootURL:nil
                                                             bytesReclaimed:&reclaimed
                                                                      error:&err];
            } @finally {
                [KiDockShellAppDelegate endCacheCleanupForBundleIdentifier:bid];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                NSString *title = ok ? @"Cache Cleared" : @"Clear Cache Failed";
                NSString *msg = ok
                    ? [NSString stringWithFormat:@"Reclaimed %@ from temporary and cache directories.",
                       launchpad_format_bytes(reclaimed)]
                    : (err.localizedDescription ?: @"Unable to clear cache directory.");
                [weakSelf presentAlertWithTitle:title message:msg confirmAction:nil];
            });
        });
    }];
    NSString *msg = [NSString stringWithFormat:
                     @"Clear temporary and cache files for %@? Documents and saved data will be kept.", name];
    [self presentAlertWithTitle:@"Clear Container Cache" message:msg confirmAction:clearAct];
}

- (void)presentGuestHostForEntry:(KiDockAppEntry *)entry {
    if (!self.view.window || self.presentedViewController != nil) {
        _isPresentingLaunch = NO;
        return;
    }
    [_searchField resignFirstResponder];

    KiDockGuestHostViewController *host =
        [[KiDockGuestHostViewController alloc] initWithAppEntry:entry
                                                runtimeDelegate:self.runtimeDelegate];
    host.dedicatedSceneHost = NO;
    host.modalPresentationStyle = UIModalPresentationFullScreen;
    host.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    host.modalPresentationCapturesStatusBarAppearance = YES;
    __weak KiDockLaunchpadViewController *weakSelf = self;
    [self presentViewController:host animated:YES completion:^{
        KiDockLaunchpadViewController *ss = weakSelf;
        if (ss) ss->_isPresentingLaunch = NO;
    }];
}

- (void)launchInCurrentWindow:(KiDockAppEntry *)entry {
    if (!entry || _isPresentingLaunch) return;
    _isPresentingLaunch = YES;
    [self presentGuestHostForEntry:entry];
}

- (void)launchInNewWindow:(KiDockAppEntry *)entry {
    if (!entry) return;
    NSUserActivity *act = [[NSUserActivity alloc] initWithActivityType:KiDockLaunchGuestActivityType];
    act.title = entry.displayName;
    act.userInfo = @{
        KiDockLaunchGuestCatalogIDKey: entry.catalogIdentifier ?: @"",
        KiDockLaunchGuestBundleIDKey: entry.bundleIdentifier ?: @"",
    };

    UIApplication *app = [UIApplication sharedApplication];
    if (app.supportsMultipleScenes) {
        __weak KiDockLaunchpadViewController *weakSelf = self;
        void (^errHandler)(NSError * _Nonnull) = ^(NSError * _Nonnull err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                UIAlertAction *openHere = [UIAlertAction actionWithTitle:@"Open Here"
                                                                   style:UIAlertActionStyleDefault
                                                                 handler:^(UIAlertAction * _Nonnull a) {
                    (void)a;
                    [weakSelf launchInCurrentWindow:entry];
                }];
                [weakSelf presentAlertWithTitle:@"New Window Unavailable"
                                        message:err.localizedDescription ?: @"Could not open a new scene."
                                  confirmAction:openHere];
            });
        };
        if (@available(iOS 17.0, *)) {
            UISceneSessionActivationRequest *req =
                [UISceneSessionActivationRequest requestWithRole:UIWindowSceneSessionRoleApplication];
            req.userActivity = act;
            [app activateSceneSessionForRequest:req errorHandler:errHandler];
        } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [app requestSceneSessionActivation:nil
                                  userActivity:act
                                       options:nil
                                  errorHandler:errHandler];
#pragma clang diagnostic pop
        }
    } else {
        [self launchInCurrentWindow:entry];
    }
}

/* --- UICollectionViewDataSource & UICollectionViewDelegate --- */

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)section {
    (void)cv; (void)section;
    return (NSInteger)_filteredApps.count;
}

- (CGFloat)activeDisplayScale {
    CGFloat sc = self.traitCollection.displayScale;
    return (sc >= 1.0 && sc <= 4.0) ? sc : 2.0;
}

- (__kindof UICollectionViewCell *)collectionView:(UICollectionView *)cv
                           cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    KiDockLaunchpadCell *cell =
        (KiDockLaunchpadCell *)[cv dequeueReusableCellWithReuseIdentifier:kLaunchpadCellReuseID
                                                             forIndexPath:indexPath];
    if ((NSUInteger)indexPath.item >= _filteredApps.count) return cell;

    KiDockAppEntry *entry = _filteredApps[(NSUInteger)indexPath.item];
    [cell configureWithEntry:entry iconStyle:_currentIconStyle iconSize:_currentIconSize];

    CGFloat displayScale = [self activeDisplayScale];
    KiDockIconLoader *loader = [KiDockIconLoader sharedLoader];
    BOOL cachedFallback = NO;
    UIImage *cached = [loader cachedIconForEntry:entry
                                      targetSize:_currentIconSize
                                    displayScale:displayScale
                                   outIsFallback:&cachedFallback];
    if (cached) {
        [cell setDecodedIconImage:cached isFallback:cachedFallback animated:NO];
    } else {
        /* Zero-cost lightweight monogram placeholder on main thread while decode queue runs. */
        [cell showMonogramPlaceholderForEntry:entry];

        uint64_t expectedToken = cell.requestToken;
        NSString *expectedCatID = [entry.catalogIdentifier copy];
        __weak KiDockLaunchpadCell *weakCell = cell;
        [loader loadIconForEntry:entry
                      targetSize:_currentIconSize
                    displayScale:displayScale
                      completion:^(UIImage *image, BOOL isFallback, uint64_t reqGen) {
            KiDockLaunchpadCell *sc = weakCell;
            if (!sc) return;
            if (!kidock_icon_should_apply_result(reqGen, loader.cacheGeneration,
                                                 expectedToken, sc.requestToken)) {
                return;
            }
            if (![sc.representedCatalogID isEqualToString:expectedCatID]) return;
            [sc setDecodedIconImage:image isFallback:isFallback animated:!isFallback];
        }];
    }
    return cell;
}

- (void)collectionView:(UICollectionView *)cv
       willDisplayCell:(UICollectionViewCell *)cell
    forItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)cv; (void)indexPath;
    if ([cell isKindOfClass:[KiDockLaunchpadCell class]]) {
        KiDockLaunchpadCell *lpCell = (KiDockLaunchpadCell *)cell;
        [lpCell updateIconSize:_currentIconSize];
        if (lpCell.iconStyle != _currentIconStyle) {
            [lpCell applyIconStyle:_currentIconStyle animated:NO];
        }
    }
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if ((NSUInteger)indexPath.item >= _filteredApps.count) return;
    if (_isPresentingLaunch) return;

    KiDockAppEntry *entry = _filteredApps[(NSUInteger)indexPath.item];
    UICollectionViewCell *rawCell = [cv cellForItemAtIndexPath:indexPath];
    if ([rawCell isKindOfClass:[KiDockLaunchpadCell class]]) {
        _isPresentingLaunch = YES;
        __weak KiDockLaunchpadViewController *weakSelf = self;
        [(KiDockLaunchpadCell *)rawCell performLaunchZoomPulseWithCompletion:^{
            KiDockLaunchpadViewController *ss = weakSelf;
            if (!ss) return;
            [ss presentGuestHostForEntry:entry];
        }];
    } else {
        [self launchInCurrentWindow:entry];
    }
}

- (nullable UIContextMenuConfiguration *)collectionView:(UICollectionView *)cv
              contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)indexPath
                                                   point:(CGPoint)point {
    (void)cv; (void)point;
    if ((NSUInteger)indexPath.item >= _filteredApps.count) return nil;
    KiDockAppEntry *entry = _filteredApps[(NSUInteger)indexPath.item];
    NSString *menuID = [entry.catalogIdentifier copy];
    __weak KiDockLaunchpadViewController *weakSelf = self;

    return [UIContextMenuConfiguration configurationWithIdentifier:menuID
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu * _Nullable(NSArray<UIMenuElement *> *suggested) {
        (void)suggested;
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray arrayWithCapacity:5u];

        UIAction *launchAct = [UIAction actionWithTitle:@"Launch"
                                                  image:[UIImage systemImageNamed:@"play.fill"]
                                             identifier:nil
                                                handler:^(__kindof UIAction *a) {
            (void)a;
            [weakSelf launchInCurrentWindow:entry];
        }];
        [actions addObject:launchAct];

        if ([UIApplication sharedApplication].supportsMultipleScenes) {
            UIAction *newWinAct = [UIAction actionWithTitle:@"Launch in New Window"
                                                      image:[UIImage systemImageNamed:@"plus.rectangle.on.rectangle"]
                                                 identifier:nil
                                                    handler:^(__kindof UIAction *a) {
                (void)a;
                [weakSelf launchInNewWindow:entry];
            }];
            [actions addObject:newWinAct];
        }

        UIAction *settingsAct = [UIAction actionWithTitle:@"App Settings..."
                                                    image:[UIImage systemImageNamed:@"slider.horizontal.3"]
                                               identifier:nil
                                                  handler:^(__kindof UIAction *a) {
            (void)a;
            [weakSelf presentSettingsForApp:entry];
        }];
        [actions addObject:settingsAct];

        UIAction *cacheAct = [UIAction actionWithTitle:@"Clear Cache"
                                                 image:[UIImage systemImageNamed:@"arrow.counterclockwise"]
                                            identifier:nil
                                               handler:^(__kindof UIAction *a) {
            (void)a;
            [weakSelf confirmAndClearCacheForApp:entry];
        }];
        [actions addObject:cacheAct];

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
        KiDockLaunchpadViewController *ss = weakSelf;
        if (ss && kidock_launchpad_allows_catalog_mutation(ss->_catalog.isReadOnlyBundledCatalog)) {
            UIAction *removeAct = [UIAction actionWithTitle:@"Remove App"
                                                      image:[UIImage systemImageNamed:@"trash"]
                                                 identifier:nil
                                                    handler:^(__kindof UIAction *a) {
                (void)a;
                [weakSelf confirmAndRemoveApp:entry];
            }];
            removeAct.attributes = UIMenuElementAttributesDestructive;
            [actions addObject:removeAct];
        }
#endif

        return [UIMenu menuWithTitle:(entry.displayName ?: @"App") children:actions];
    }];
}

- (nullable UITargetedPreview *)targetedIconPreviewForContextMenuConfiguration:(UIContextMenuConfiguration *)config {
    id rawID = config.identifier;
    if (![rawID isKindOfClass:[NSString class]]) return nil;
    NSString *catID = (NSString *)rawID;
    NSUInteger idx = NSNotFound;
    for (NSUInteger i = 0u; i < _filteredApps.count; i++) {
        if ([_filteredApps[i].catalogIdentifier isEqualToString:catID]) {
            idx = i;
            break;
        }
    }
    if (idx == NSNotFound) return nil;
    NSIndexPath *ip = [NSIndexPath indexPathForItem:(NSInteger)idx inSection:0];
    UICollectionViewCell *rawCell = [_collectionView cellForItemAtIndexPath:ip];
    if (![rawCell isKindOfClass:[KiDockLaunchpadCell class]]) return nil;
    KiDockLaunchpadCell *cell = (KiDockLaunchpadCell *)rawCell;
    UIView *previewView = cell.iconPreviewView;
    if (!previewView.window) return nil;

    UIPreviewParameters *params = [[UIPreviewParameters alloc] init];
    params.backgroundColor = [UIColor clearColor];
    if (!cell.isFramelessMacOSIcon) {
        CGRect b = previewView.bounds;
        CGFloat radius = (CGFloat)kidock_launchpad_icon_corner_radius((double)MIN(b.size.width, b.size.height),
                                                                      cell.iconStyle);
        params.visiblePath = (cell.iconStyle == KiDockHomeIconStyleVisionOS)
            ? [UIBezierPath bezierPathWithOvalInRect:b]
            : [UIBezierPath bezierPathWithRoundedRect:b cornerRadius:radius];
    }
    return [[UITargetedPreview alloc] initWithView:previewView parameters:params];
}

- (nullable UITargetedPreview *)collectionView:(UICollectionView *)cv
    previewForHighlightingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration {
    (void)cv;
    return [self targetedIconPreviewForContextMenuConfiguration:configuration];
}

- (nullable UITargetedPreview *)collectionView:(UICollectionView *)cv
    previewForDismissingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration {
    (void)cv;
    return [self targetedIconPreviewForContextMenuConfiguration:configuration];
}

@end

#endif /* TARGET_OS_IPHONE */
