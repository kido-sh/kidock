/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Native iPadOS Settings UIKit table view controller implementation.
 */
#import "kidock_settings_vc.h"

#if TARGET_OS_IPHONE
#import "kidock_shell_app.h"
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#endif
#include <math.h>
#if KIDOCK_ENABLE_JIT_AUTODETECT && !KIDOCK_ENABLE_EXTERNAL_IMPORTER
#include <unistd.h>
#endif

typedef NS_ENUM(NSInteger, KiDockSettingsSectionKind) {
    KiDockSettingsSectionAppOverrides = 0,
    KiDockSettingsSectionDisplay,
    KiDockSettingsSectionOverlay,
    KiDockSettingsSectionInput,
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    KiDockSettingsSectionSigning,
#endif
    KiDockSettingsSectionBuildInfo,
    KiDockSettingsSectionReset,
};

typedef NS_ENUM(NSInteger, KiDockSettingsControlTag) {
    KiDockControlTagHideStatusBar        = 101,
    KiDockControlTagResolutionScale      = 102,
    KiDockControlTagOverlayStyle         = 103,
    KiDockControlTagShowPerfHUD          = 104,
    KiDockControlTagDefaultPointerMode   = 105,
    KiDockControlTagDirectTouch          = 106,
    KiDockControlTagNaturalScroll        = 107,
    KiDockControlTagAppScaleOverride     = 108,
    KiDockControlTagAppTouchMode         = 109,
    KiDockControlTagAppPointerSens       = 110,
    KiDockControlTagAppScrollSens        = 111,
    KiDockControlTagAppNaturalScroll     = 112,
    KiDockControlTagAppTwoFingerDrag     = 113,
    KiDockControlTagAppPinchAction       = 114,
    KiDockControlTagAppHUDPreset         = 115,
    KiDockControlTagGlobalTouchMode      = 118,
    KiDockControlTagGlobalPointerSens    = 119,
    KiDockControlTagGlobalScrollSens     = 120,
    KiDockControlTagGlobalHUDPreset      = 121,
    KiDockControlTagHomeIconStyle        = 124,
    KiDockControlTagAppFPSCap            = 125,
};

static NSInteger settings_screen_max_fps(UIView * _Nullable view) {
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

static const NSInteger kSliderValueLabelTagBase = 4000;

static NSString *format_reclaimed_bytes(uint64_t bytes) {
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

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
@interface KiDockSettingsViewController () <UIDocumentPickerDelegate>
@end
#endif

@implementation KiDockSettingsViewController {
    NSArray<NSNumber *> *_sections;
    id _settingsObs;
    id _powerStateObs;
    id _sceneActObs;
    NSInteger _lastRenderedMaxDisplayFPS;
    BOOL _draggingSlider;
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    BOOL _signingCertConfigured;
    NSString *_signingCertTeamID;
#endif
#if KIDOCK_ENABLE_JIT_AUTODETECT
    id _jitObs;
    KiDockJITStatus _jitStatus;
    uint32_t _jitCSFlags;
    BOOL _canOpenTrollStore;
    BOOL _canOpenStikDebug;
#endif
}

- (instancetype)initWithSettings:(KiDockSettings *)settings
                        appEntry:(nullable KiDockAppEntry *)appEntry {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (!self) return nil;
    _settings = settings ?: [KiDockSettings sharedSettings];
    _appEntry = appEntry;
    self.title = appEntry ? [NSString stringWithFormat:@"%@ Settings", appEntry.displayName ?: @"App"]
                          : @"Settings";

    NSMutableArray<NSNumber *> *secs = [NSMutableArray array];
    if (appEntry != nil) {
        [secs addObject:@(KiDockSettingsSectionAppOverrides)];
    }
    [secs addObject:@(KiDockSettingsSectionDisplay)];
    [secs addObject:@(KiDockSettingsSectionOverlay)];
    [secs addObject:@(KiDockSettingsSectionInput)];
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    [secs addObject:@(KiDockSettingsSectionSigning)];
#endif
    [secs addObject:@(KiDockSettingsSectionBuildInfo)];
    [secs addObject:@(KiDockSettingsSectionReset)];
    _sections = [secs copy];
    return self;
}

+ (UINavigationController *)wrappedModalWithSettings:(KiDockSettings *)settings
                                            appEntry:(nullable KiDockAppEntry *)appEntry
                                        onDidDismiss:(nullable dispatch_block_t)onDidDismiss {
    KiDockSettingsViewController *vc = [[KiDockSettingsViewController alloc] initWithSettings:settings
                                                                                     appEntry:appEntry];
    vc.onDidDismiss = onDidDismiss;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    return nav;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52.0;

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(onDoneTapped)];

    __weak KiDockSettingsViewController *weakSelf = self;
    _lastRenderedMaxDisplayFPS = settings_screen_max_fps(self.view);
    _settingsObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:KiDockSettingsDidChangeNotification
                    object:_settings
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        KiDockSettingsViewController *ss = weakSelf;
        if (!ss || ss->_draggingSlider) return;
        [ss.tableView reloadData];
    }];
    _powerStateObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:NSProcessInfoPowerStateDidChangeNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf reloadIfDisplayRefreshChanged];
    }];
    _sceneActObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:UISceneDidActivateNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf reloadIfDisplayRefreshChanged];
    }];
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    [self refreshSigningCertificateStatus];
#endif
#if KIDOCK_ENABLE_JIT_AUTODETECT
    [self refreshJITProbeState];
    _jitObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:KiDockJITStatusDidChangeNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        KiDockSettingsViewController *ss = weakSelf;
        if (!ss) return;
        [ss refreshJITProbeState];
        [ss.tableView reloadData];
    }];
#endif
}

- (void)reloadIfDisplayRefreshChanged {
    if (!self.isViewLoaded || _draggingSlider) return;
    NSInteger curFPS = settings_screen_max_fps(self.view);
    if (curFPS != _lastRenderedMaxDisplayFPS) {
        _lastRenderedMaxDisplayFPS = curFPS;
        [self.tableView reloadData];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadIfDisplayRefreshChanged];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self reloadIfDisplayRefreshChanged];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
        dispatch_block_t cb = self.onDidDismiss;
        self.onDidDismiss = nil;
        if (cb) cb();
    }
}

- (void)dealloc {
    if (_settingsObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_settingsObs];
        _settingsObs = nil;
    }
    if (_powerStateObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_powerStateObs];
        _powerStateObs = nil;
    }
    if (_sceneActObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_sceneActObs];
        _sceneActObs = nil;
    }
#if KIDOCK_ENABLE_JIT_AUTODETECT
    if (_jitObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_jitObs];
        _jitObs = nil;
    }
#endif
}

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
- (void)refreshSigningCertificateStatus {
    id<KiDockRuntimeHostDelegate> del = [KiDockShellAppDelegate sharedRuntimeDelegate];
    NSString *teamID = nil;
    if ([del respondsToSelector:@selector(kidockShellHasSigningCertificateWithTeamID:)]) {
        _signingCertConfigured = [del kidockShellHasSigningCertificateWithTeamID:&teamID];
        _signingCertTeamID = [teamID copy];
    } else {
        _signingCertConfigured = NO;
        _signingCertTeamID = nil;
    }
}
#endif

#if KIDOCK_ENABLE_JIT_AUTODETECT
- (void)refreshJITProbeState {
    id<KiDockRuntimeHostDelegate> del = [KiDockShellAppDelegate sharedRuntimeDelegate];
    uint32_t flags = 0u;
    if ([del respondsToSelector:@selector(kidockShellReprobeJITStatusWithCSFlags:)]) {
        _jitStatus = [del kidockShellReprobeJITStatusWithCSFlags:&flags];
        _jitCSFlags = flags;
    } else {
        int iosMaj = 18;
        if (@available(iOS 26.0, *)) {
            iosMaj = 26;
        }
        _jitStatus = kidock_profile_allows_native_jit_on_ios_major(KIDOCK_BUILD_PROFILE, iosMaj)
            ? KiDockJITStatusInactive
            : KiDockJITStatusDisabledByProfile;
        _jitCSFlags = 0u;
    }
    UIApplication *app = [UIApplication sharedApplication];
    NSURL *tsURL = [NSURL URLWithString:@"apple-magnifier://"];
    NSURL *sdURL = [NSURL URLWithString:@"stikdebug://"];
    _canOpenTrollStore = tsURL ? [app canOpenURL:tsURL] : NO;
    _canOpenStikDebug = sdURL ? [app canOpenURL:sdURL] : NO;
}

- (NSArray<NSNumber *> *)jitActionRows {
    if (_jitStatus != KiDockJITStatusInactive) return @[];
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if (_canOpenTrollStore) [rows addObject:@1];
    if (_canOpenStikDebug) [rows addObject:@2];
    return rows;
}
#endif

- (void)onDoneTapped {
    dispatch_block_t cb = self.onDidDismiss;
    self.onDidDismiss = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

- (KiDockSettingsSectionKind)sectionKindAtIndex:(NSInteger)section {
    return (KiDockSettingsSectionKind)_sections[(NSUInteger)section].integerValue;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)_sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKindAtIndex:section]) {
        case KiDockSettingsSectionAppOverrides: return 12;
        case KiDockSettingsSectionDisplay:      return 3;
        case KiDockSettingsSectionOverlay:      return 2;
        case KiDockSettingsSectionInput:        return 7;
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
        case KiDockSettingsSectionSigning:      return _signingCertConfigured ? 3 : 2;
#endif
        case KiDockSettingsSectionBuildInfo:
#if KIDOCK_ENABLE_JIT_AUTODETECT
            return (NSInteger)(5u + [self jitActionRows].count);
#else
            return 3;
#endif
        case KiDockSettingsSectionReset:        return 1;
    }
    return 0;
}

- (nullable NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKindAtIndex:section]) {
        case KiDockSettingsSectionAppOverrides: return @"App Overrides";
        case KiDockSettingsSectionDisplay:      return @"Display";
        case KiDockSettingsSectionOverlay:      return @"Overlay Controls";
        case KiDockSettingsSectionInput:        return @"Global Input Defaults";
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
        case KiDockSettingsSectionSigning:      return @"Code Signing";
#endif
        case KiDockSettingsSectionBuildInfo:    return @"Runtime Profile & Shortcuts";
        case KiDockSettingsSectionReset:        return nil;
    }
    return nil;
}

- (nullable NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKindAtIndex:section]) {
        case KiDockSettingsSectionDisplay:
            return @"Choose macOS squircle or visionOS circular glass home icons. Lower resolution scales reduce guest VRAM and fillrate usage while filling the screen.";
        case KiDockSettingsSectionOverlay:
            return @"Shortcuts Only hides the top-right handle; use Cmd+Opt+K or a 3-finger top-right swipe to open controls.";
        case KiDockSettingsSectionInput:
            return @"Pointer and scroll speeds apply live to physical mice, trackpads, and virtual touch modes. Apple Pencil always uses direct 1:1 input.";
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
        case KiDockSettingsSectionSigning:
            return @"Import a PKCS#12 (.p12) certificate matching this app's Team ID to sign imported macOS apps on device. Stored in local device-only Keychain. TrollStore users with JIT enabled can import without a .p12 certificate.";
#endif
        case KiDockSettingsSectionAppOverrides: {
            KiDockTouchMode rec = [KiDockSettings recommendedTouchModeForBundleAtURL:_appEntry.bundleURL];
            NSString *recName = (rec == KiDockTouchModeDirect) ? @"Direct" : @"Trackpad";
            return [NSString stringWithFormat:
                    @"Touch Mode Auto detects %@ for this bundle. Custom launch arguments apply on next launch; Clear Cache removes tmp and Library/Caches only.",
                    recName];
        }
        default:
            return nil;
    }
}

- (UISwitch *)makeSwitchWithTag:(KiDockSettingsControlTag)tag isOn:(BOOL)isOn {
    UISwitch *sw = [[UISwitch alloc] init];
    sw.tag = tag;
    sw.on = isOn;
    [sw addTarget:self action:@selector(onSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    return sw;
}

- (UISegmentedControl *)makeSegmentWithTag:(KiDockSettingsControlTag)tag
                                     items:(NSArray<NSString *> *)items
                             selectedIndex:(NSInteger)idx {
    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:items];
    seg.tag = tag;
    seg.selectedSegmentIndex = idx;
    [seg addTarget:self action:@selector(onSegmentChanged:) forControlEvents:UIControlEventValueChanged];
    return seg;
}

- (UIView *)makeSliderAccessoryWithTag:(KiDockSettingsControlTag)tag
                                   min:(float)minVal
                                   max:(float)maxVal
                                 value:(double)currentVal {
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 210.0, 34.0)];
    UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(0.0, 2.0, 154.0, 30.0)];
    sl.tag = tag;
    sl.minimumValue = minVal;
    sl.maximumValue = maxVal;
    sl.value = (float)currentVal;
    sl.continuous = YES;
    [sl addTarget:self action:@selector(onSliderTouchDown:) forControlEvents:UIControlEventTouchDown];
    [sl addTarget:self action:@selector(onSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [sl addTarget:self action:@selector(onSliderTouchEnd:)
 forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel)];

    UILabel *valLbl = [[UILabel alloc] initWithFrame:CGRectMake(160.0, 2.0, 50.0, 30.0)];
    valLbl.tag = kSliderValueLabelTagBase + tag;
    valLbl.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    valLbl.textColor = [UIColor secondaryLabelColor];
    valLbl.textAlignment = NSTextAlignmentRight;
    valLbl.text = [NSString stringWithFormat:@"%.2fx", currentVal];

    [container addSubview:sl];
    [container addSubview:valLbl];
    return container;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                                   reuseIdentifier:nil];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    cell.textLabel.textColor = [UIColor labelColor];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    KiDockSettingsSectionKind kind = [self sectionKindAtIndex:indexPath.section];
    switch (kind) {
        case KiDockSettingsSectionAppOverrides: {
            NSString *bid = _appEntry.bundleIdentifier ?: @"";
            switch (indexPath.row) {
                case 0: {
                    cell.textLabel.text = @"Resolution";
                    KiDockResolutionScale ov = [_settings resolutionScaleOverrideForApp:bid];
                    NSInteger idx = 0;
                    if (ov == KiDockResolutionScaleNative) idx = 1;
                    else if (ov == KiDockResolutionScale75) idx = 2;
                    else if (ov == KiDockResolutionScale50) idx = 3;
                    cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagAppScaleOverride
                                                            items:@[@"Global", @"100%", @"75%", @"50%"]
                                                    selectedIndex:idx];
                    break;
                }
                case 1: {
                    cell.textLabel.text = @"Frame Rate";
                    NSInteger maxFPS = settings_screen_max_fps(self.view);
                    _lastRenderedMaxDisplayFPS = maxFPS;
                    int caps[4] = {0, 0, 0, 0};
                    size_t cnt = kidock_settings_fps_cap_options((int)maxFPS, caps, 4u);
                    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:cnt];
                    KiDockFrameRateCap effCap = [_settings effectiveFPSCapForApp:bid maxDisplayFPS:maxFPS];
                    NSInteger idx = 0;
                    for (size_t i = 0u; i < cnt; i++) {
                        [titles addObject:(caps[i] == KiDockFrameRateCapAuto)
                                              ? @"Auto"
                                              : [NSString stringWithFormat:@"%d", caps[i]]];
                        if (caps[i] == (int)effCap) idx = (NSInteger)i;
                    }
                    cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagAppFPSCap
                                                            items:titles
                                                    selectedIndex:idx];
                    break;
                }
                case 2: {
                    cell.textLabel.text = @"Touch Mode";
                    KiDockTouchMode ov = [_settings touchModeOverrideForApp:bid];
                    cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagAppTouchMode
                                                            items:@[@"Auto", @"Trackpad", @"Direct"]
                                                    selectedIndex:(NSInteger)ov];
                    break;
                }
                case 3:
                    cell.textLabel.text = @"Pointer Speed";
                    cell.accessoryView = [self makeSliderAccessoryWithTag:KiDockControlTagAppPointerSens
                                                                      min:0.25f max:2.00f
                                                                    value:[_settings pointerSensitivityForApp:bid]];
                    break;
                case 4:
                    cell.textLabel.text = @"Scroll Speed";
                    cell.accessoryView = [self makeSliderAccessoryWithTag:KiDockControlTagAppScrollSens
                                                                      min:0.25f max:2.50f
                                                                    value:[_settings scrollSensitivityForApp:bid]];
                    break;
                case 5:
                    cell.textLabel.text = @"Natural Scrolling";
                    cell.accessoryView = [self makeSwitchWithTag:KiDockControlTagAppNaturalScroll
                                                            isOn:[_settings naturalScrollForApp:bid]];
                    break;
                case 6: {
                    cell.textLabel.text = @"2-Finger Drag";
                    KiDockTwoFingerDragAction act = [_settings twoFingerDragActionForApp:bid];
                    cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagAppTwoFingerDrag
                                                            items:@[@"Right", @"Middle"]
                                                    selectedIndex:(act == KiDockTwoFingerDragMiddle) ? 1 : 0];
                    break;
                }
                case 7: {
                    cell.textLabel.text = @"Pinch Zoom";
                    KiDockPinchGestureAction act = [_settings pinchGestureActionForApp:bid];
                    cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagAppPinchAction
                                                            items:@[@"Auto", @"Magnify", @"Scroll"]
                                                    selectedIndex:(NSInteger)act];
                    break;
                }
                case 8: {
                    cell.textLabel.text = @"HUD Preset";
                    KiDockHUDPreset hp = [_settings hudPresetForApp:bid];
                    cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagAppHUDPreset
                                                            items:@[@"Off", @"Desktop", @"Gamepad"]
                                                    selectedIndex:(NSInteger)hp];
                    break;
                }
                case 9: {
                    cell.textLabel.text = @"Reset Custom HUD Layout";
                    cell.textLabel.textColor = [UIColor systemBlueColor];
                    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
                    break;
                }
                case 10: {
                    cell.textLabel.text = @"Custom Launch Args";
                    NSString *args = [_settings customLaunchArgumentsForApp:bid];
                    cell.detailTextLabel.text = args.length > 0u ? args : @"None";
                    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
                    break;
                }
                default:
                    cell.textLabel.text = @"Clear App Container Cache";
                    cell.textLabel.textColor = [UIColor systemOrangeColor];
                    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
                    break;
            }
            break;
        }
        case KiDockSettingsSectionDisplay: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"Home Icons";
                NSInteger styleIdx = (_settings.homeIconStyle == KiDockHomeIconStyleVisionOS) ? 1 : 0;
                cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagHomeIconStyle
                                                        items:@[@"macOS", @"visionOS"]
                                                selectedIndex:styleIdx];
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"Hide iPadOS Status Bar";
                cell.accessoryView = [self makeSwitchWithTag:KiDockControlTagHideStatusBar
                                                        isOn:_settings.hideStatusBarInFullscreen];
            } else {
                cell.textLabel.text = @"Resolution Scale";
                KiDockResolutionScale sc = _settings.resolutionScale;
                NSInteger idx = (sc == KiDockResolutionScale50) ? 2 : ((sc == KiDockResolutionScale75) ? 1 : 0);
                cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagResolutionScale
                                                        items:@[@"100%", @"75%", @"50%"]
                                                selectedIndex:idx];
            }
            break;
        }
        case KiDockSettingsSectionOverlay: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"Control Bar Style";
                cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagOverlayStyle
                                                        items:@[@"Auto-Hide", @"Shortcuts", @"Perf HUD"]
                                                selectedIndex:(NSInteger)_settings.overlayStyle];
            } else {
                cell.textLabel.text = @"Show Performance HUD";
                cell.accessoryView = [self makeSwitchWithTag:KiDockControlTagShowPerfHUD
                                                        isOn:_settings.effectiveShowPerformanceHUD];
            }
            break;
        }
        case KiDockSettingsSectionInput: {
            switch (indexPath.row) {
                case 0:
                    cell.textLabel.text = @"Default Pointer Mode";
                    cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagDefaultPointerMode
                                                            items:@[@"Free", @"Locked"]
                                                    selectedIndex:(NSInteger)_settings.defaultPointerMode];
                    break;
                case 1:
                    cell.textLabel.text = @"Default Touch Mode";
                    cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagGlobalTouchMode
                                                            items:@[@"Auto", @"Trackpad", @"Direct"]
                                                    selectedIndex:(NSInteger)_settings.defaultTouchMode];
                    break;
                case 2:
                    cell.textLabel.text = @"Pointer Speed";
                    cell.accessoryView = [self makeSliderAccessoryWithTag:KiDockControlTagGlobalPointerSens
                                                                      min:0.25f max:2.00f
                                                                    value:_settings.pointerSensitivity];
                    break;
                case 3:
                    cell.textLabel.text = @"Scroll Speed";
                    cell.accessoryView = [self makeSliderAccessoryWithTag:KiDockControlTagGlobalScrollSens
                                                                      min:0.25f max:2.50f
                                                                    value:_settings.scrollSensitivity];
                    break;
                case 4:
                    cell.textLabel.text = @"Natural Scroll";
                    cell.accessoryView = [self makeSwitchWithTag:KiDockControlTagNaturalScroll
                                                            isOn:_settings.naturalScrollEnabled];
                    break;
                case 5:
                    cell.textLabel.text = @"Touch Input Enabled";
                    cell.accessoryView = [self makeSwitchWithTag:KiDockControlTagDirectTouch
                                                            isOn:_settings.directTouchFallbackEnabled];
                    break;
                default:
                    cell.textLabel.text = @"Default HUD Preset";
                    cell.accessoryView = [self makeSegmentWithTag:KiDockControlTagGlobalHUDPreset
                                                            items:@[@"Off", @"Desktop", @"Gamepad"]
                                                    selectedIndex:(NSInteger)_settings.defaultHudPreset];
                    break;
            }
            break;
        }
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
        case KiDockSettingsSectionSigning: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"Signing Certificate";
                if (_signingCertConfigured) {
                    cell.detailTextLabel.text = _signingCertTeamID.length > 0u
                        ? [NSString stringWithFormat:@"Configured (%@)", _signingCertTeamID]
                        : @"Configured";
                    cell.detailTextLabel.textColor = [UIColor systemGreenColor];
                } else {
                    cell.detailTextLabel.text = @"Not Configured";
                }
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"Import Signing Certificate (.p12)";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else {
                cell.textLabel.text = @"Remove Signing Certificate";
                cell.textLabel.textColor = [UIColor systemRedColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            }
            break;
        }
#endif
        case KiDockSettingsSectionBuildInfo: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"Build Profile";
                cell.detailTextLabel.text = [NSString stringWithUTF8String:KIDOCK_PROFILE_NAME];
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"Capabilities";
#if KIDOCK_ENABLE_JIT_AUTODETECT
                NSString *jitCap = (_jitStatus == KiDockJITStatusDisabledByProfile) ? @"Off (TXM)" : @"Auto";
#else
                NSString *jitCap = @"Off";
#endif
                cell.detailTextLabel.text = [NSString stringWithFormat:@"Import:%@ | JIT:%@",
                                             KIDOCK_ENABLE_EXTERNAL_IMPORTER ? @"On" : @"Off",
                                             jitCap];
            } else if (indexPath.row == 2) {
                cell.textLabel.text = @"Shortcuts";
                cell.detailTextLabel.text = @"Cmd+Opt+K / L / W";
            }
#if KIDOCK_ENABLE_JIT_AUTODETECT
            else if (indexPath.row == 3) {
                cell.textLabel.text = @"JIT Status";
                if (_jitStatus == KiDockJITStatusActive) {
                    cell.detailTextLabel.text = @"Active (CS_DEBUGGED)";
                    cell.detailTextLabel.textColor = [UIColor systemGreenColor];
                } else if (_jitStatus == KiDockJITStatusActivePendingRestart) {
                    cell.detailTextLabel.text = @"Active (Close App to Apply)";
                    cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
                } else if (_jitStatus == KiDockJITStatusDisabledByProfile) {
                    if (@available(iOS 26.0, *)) {
                        cell.detailTextLabel.text = @"Zero-JIT (iPadOS 26+ TXM)";
                    } else {
                        cell.detailTextLabel.text = @"Disabled (Zero-JIT)";
                    }
                } else {
                    cell.detailTextLabel.text = @"Inactive (Zero-JIT)";
                }
            } else if (indexPath.row == 4) {
                cell.textLabel.text = @"Re-probe JIT";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.detailTextLabel.text = (_jitCSFlags != 0u)
                    ? [NSString stringWithFormat:@"0x%08x", _jitCSFlags]
                    : @"Tap to check";
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else {
                NSArray<NSNumber *> *acts = [self jitActionRows];
                NSUInteger idx = (NSUInteger)(indexPath.row - 5);
                NSInteger kindTag = (idx < acts.count) ? acts[idx].integerValue : 0;
                cell.textLabel.text = (kindTag == 1)
                    ? @"Enable JIT via TrollStore"
                    : @"Enable JIT via StikDebug";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            }
#endif
            break;
        }
        case KiDockSettingsSectionReset: {
            cell.textLabel.text = @"Reset Settings to Defaults";
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.textLabel.textAlignment = NSTextAlignmentCenter;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            break;
        }
    }
    return cell;
}

- (void)onSliderTouchDown:(UISlider *)sl {
    (void)sl;
    _draggingSlider = YES;
}

- (void)onSliderTouchEnd:(UISlider *)sl {
    (void)sl;
    _draggingSlider = NO;
    [self.tableView reloadData];
}

- (void)onSliderChanged:(UISlider *)sl {
    _draggingSlider = YES;
    double snapped = round((double)sl.value * 20.0) / 20.0;
    UIView *container = sl.superview;
    UILabel *lbl = (UILabel *)[container viewWithTag:(kSliderValueLabelTagBase + sl.tag)];
    if ([lbl isKindOfClass:[UILabel class]]) {
        lbl.text = [NSString stringWithFormat:@"%.2fx", snapped];
    }
    NSString *bid = _appEntry.bundleIdentifier;
    switch ((KiDockSettingsControlTag)sl.tag) {
        case KiDockControlTagAppPointerSens:
            if (bid.length > 0u) [_settings setPointerSensitivity:snapped forApp:bid];
            break;
        case KiDockControlTagAppScrollSens:
            if (bid.length > 0u) [_settings setScrollSensitivity:snapped forApp:bid];
            break;
        case KiDockControlTagGlobalPointerSens:
            _settings.pointerSensitivity = snapped;
            break;
        case KiDockControlTagGlobalScrollSens:
            _settings.scrollSensitivity = snapped;
            break;
        default:
            break;
    }
}

- (void)onSwitchChanged:(UISwitch *)sw {
    NSString *bid = _appEntry.bundleIdentifier;
    switch ((KiDockSettingsControlTag)sw.tag) {
        case KiDockControlTagHideStatusBar:
            _settings.hideStatusBarInFullscreen = sw.isOn;
            break;
        case KiDockControlTagShowPerfHUD:
            _settings.showPerformanceHUD = sw.isOn;
            break;
        case KiDockControlTagDirectTouch:
            _settings.directTouchFallbackEnabled = sw.isOn;
            break;
        case KiDockControlTagNaturalScroll:
            _settings.naturalScrollEnabled = sw.isOn;
            break;
        case KiDockControlTagAppNaturalScroll:
            if (bid.length > 0u) [_settings setNaturalScroll:sw.isOn forApp:bid];
            break;
        default:
            break;
    }
}

- (void)onSegmentChanged:(UISegmentedControl *)seg {
    NSInteger idx = seg.selectedSegmentIndex;
    NSString *bid = _appEntry.bundleIdentifier;
    switch ((KiDockSettingsControlTag)seg.tag) {
        case KiDockControlTagHomeIconStyle:
            _settings.homeIconStyle = (idx == 1)
                ? KiDockHomeIconStyleVisionOS
                : KiDockHomeIconStyleMacOS;
            break;
        case KiDockControlTagResolutionScale: {
            KiDockResolutionScale sc = KiDockResolutionScaleNative;
            if (idx == 1) sc = KiDockResolutionScale75;
            else if (idx == 2) sc = KiDockResolutionScale50;
            _settings.resolutionScale = sc;
            break;
        }
        case KiDockControlTagOverlayStyle: {
            KiDockOverlayStyle st = KiDockOverlayStyleAutoHideHandle;
            if (idx == 1) st = KiDockOverlayStyleShortcutsOnly;
            else if (idx == 2) st = KiDockOverlayStylePerformanceHUD;
            _settings.overlayStyle = st;
            break;
        }
        case KiDockControlTagDefaultPointerMode:
            _settings.defaultPointerMode = (idx == 1)
                ? KiDockDefaultPointerModeLocked
                : KiDockDefaultPointerModeFree;
            break;
        case KiDockControlTagAppScaleOverride: {
            if (bid.length == 0u) break;
            KiDockResolutionScale ov = KiDockResolutionScaleInherit;
            if (idx == 1) ov = KiDockResolutionScaleNative;
            else if (idx == 2) ov = KiDockResolutionScale75;
            else if (idx == 3) ov = KiDockResolutionScale50;
            [_settings setResolutionScaleOverride:ov forApp:bid];
            break;
        }
        case KiDockControlTagAppFPSCap: {
            if (bid.length == 0u || idx < 0 || idx >= (NSInteger)seg.numberOfSegments) break;
            /* Bind tap directly to the rendered segment title so display refresh changes cannot mismatch indices. */
            NSString *title = [seg titleForSegmentAtIndex:(NSUInteger)idx];
            int parsed = (title && ![title isEqualToString:@"Auto"]) ? (int)title.integerValue : 0;
            KiDockFrameRateCap cap = (KiDockFrameRateCap)kidock_settings_normalize_fps_cap(parsed);
            [_settings setPreferredFPSCap:cap forApp:bid];
            break;
        }
        case KiDockControlTagAppTouchMode:
            if (bid.length > 0u) [_settings setTouchModeOverride:(KiDockTouchMode)idx forApp:bid];
            break;
        case KiDockControlTagAppTwoFingerDrag:
            if (bid.length > 0u) {
                [_settings setTwoFingerDragAction:(idx == 1 ? KiDockTwoFingerDragMiddle : KiDockTwoFingerDragRight)
                                           forApp:bid];
            }
            break;
        case KiDockControlTagAppPinchAction:
            if (bid.length > 0u) [_settings setPinchGestureAction:(KiDockPinchGestureAction)idx forApp:bid];
            break;
        case KiDockControlTagAppHUDPreset:
            if (bid.length > 0u) [_settings setHudPreset:(KiDockHUDPreset)idx forApp:bid];
            break;
        case KiDockControlTagGlobalTouchMode:
            _settings.defaultTouchMode = (KiDockTouchMode)idx;
            break;
        case KiDockControlTagGlobalHUDPreset:
            _settings.defaultHudPreset = (KiDockHUDPreset)idx;
            break;
        default:
            break;
    }
}

- (void)presentEditLaunchArgsPrompt {
    if (!_appEntry || _appEntry.bundleIdentifier.length == 0u) return;
    NSString *bid = _appEntry.bundleIdentifier;
    NSString *current = [_settings customLaunchArgumentsForApp:bid] ?: @"";

    UIAlertController *ac =
        [UIAlertController alertControllerWithTitle:@"Custom Launch Arguments"
                                            message:@"Space-separated arguments passed to the guest executable on launch."
                                     preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField * _Nonnull tf) {
        tf.text = current;
        tf.placeholder = @"e.g. --windowed --fps 60";
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];

    __weak KiDockSettingsViewController *weakSelf = self;
    __weak UIAlertController *weakAC = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"Save"
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        KiDockSettingsViewController *ss = weakSelf;
        UIAlertController *alert = weakAC;
        if (!ss || !alert) return;
        NSString *val = alert.textFields.firstObject.text;
        [ss->_settings setCustomLaunchArguments:val forApp:bid];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Clear"
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        KiDockSettingsViewController *ss = weakSelf;
        if (!ss) return;
        [ss->_settings setCustomLaunchArguments:nil forApp:bid];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                           style:UIAlertActionStyleCancel
                                         handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentClearCachePrompt {
    if (!_appEntry || _appEntry.bundleIdentifier.length == 0u) return;
    if ([KiDockShellAppDelegate isAppCurrentlyRunning:_appEntry]) {
        UIAlertController *busy =
            [UIAlertController alertControllerWithTitle:@"App Currently Running"
                                                message:@"Close this app before clearing its container cache."
                                         preferredStyle:UIAlertControllerStyleAlert];
        [busy addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:busy animated:YES completion:nil];
        return;
    }

    NSString *bid = _appEntry.bundleIdentifier;
    NSString *name = _appEntry.displayName ?: @"this app";
    UIAlertController *confirm =
        [UIAlertController alertControllerWithTitle:@"Clear Container Cache"
                                            message:[NSString stringWithFormat:@"Clear temporary and cache files for %@? Documents and saved data will be kept.", name]
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak KiDockSettingsViewController *weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:@"Clear Cache"
                                                style:UIAlertActionStyleDestructive
                                              handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        KiDockSettingsViewController *ssPre = weakSelf;
        if (ssPre && ([KiDockShellAppDelegate isAppCurrentlyRunning:ssPre->_appEntry] ||
                      ![KiDockShellAppDelegate beginCacheCleanupForBundleIdentifier:bid])) {
            UIAlertController *busy =
                [UIAlertController alertControllerWithTitle:@"App Currently Busy"
                                                    message:@"Close this app and wait for any active cleanup before clearing its container cache."
                                             preferredStyle:UIAlertControllerStyleAlert];
            [busy addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [ssPre presentViewController:busy animated:YES completion:nil];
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
                KiDockSettingsViewController *ss = weakSelf;
                if (!ss || !ss.view.window) return;
                NSString *title = ok ? @"Cache Cleared" : @"Clear Cache Failed";
                NSString *msg = ok
                    ? [NSString stringWithFormat:@"Reclaimed %@ from temporary and cache directories.",
                       format_reclaimed_bytes(reclaimed)]
                    : (err.localizedDescription ?: @"Unable to clear cache directory.");
                UIAlertController *done =
                    [UIAlertController alertControllerWithTitle:title
                                                        message:msg
                                                 preferredStyle:UIAlertControllerStyleAlert];
                [done addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                [ss presentViewController:done animated:YES completion:nil];
            });
        });
    }]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)presentResetConfirm {
    UIAlertController *ac =
        [UIAlertController alertControllerWithTitle:@"Reset Settings"
                                            message:@"Restore all KiDock display, overlay, input, and per-app settings to defaults?"
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak KiDockSettingsViewController *weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Reset"
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        [weakSelf.settings resetToDefaults];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
- (void)presentSigningCertificatePicker {
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    UTType *p12Type = [UTType typeWithIdentifier:@"com.rsa.pkcs-12"] ?: [UTType typeWithFilenameExtension:@"p12"];
    UTType *pfxType = [UTType typeWithFilenameExtension:@"pfx"];
    if (p12Type) [types addObject:p12Type];
    if (pfxType && ![types containsObject:pfxType]) [types addObject:pfxType];
    if (types.count == 0u) [types addObject:UTTypeData];

    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

static void wipe_mutable_data(NSMutableData * _Nullable data) {
    if (data && data.length > 0u) {
        memset_s(data.mutableBytes, data.length, 0, data.length);
        data.length = 0u;
    }
}

static NSMutableData * _Nullable read_bounded_regular_file_data(NSURL *url,
                                                                size_t maxBytes,
                                                                NSString * _Nullable * _Nullable outError) {
    if (!url || !url.isFileURL) {
        if (outError) *outError = @"Selected item is not a local file.";
        return nil;
    }
    const char *path = url.fileSystemRepresentation;
    if (!path || path[0] == '\0') {
        if (outError) *outError = @"Selected file path is empty.";
        return nil;
    }
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        if (outError) {
            *outError = [NSString stringWithFormat:@"Could not open file (%s).", strerror(errno)];
        }
        return nil;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        if (outError) *outError = @"Selected item must be a regular file.";
        return nil;
    }
    if (st.st_size <= 0 || (uint64_t)st.st_size > (uint64_t)maxBytes) {
        close(fd);
        if (outError) *outError = @"Selected file is empty or exceeds the 4 MiB limit.";
        return nil;
    }

    NSMutableData *buf = [NSMutableData dataWithCapacity:(NSUInteger)st.st_size];
    uint8_t chunk[4096];
    for (;;) {
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n < 0) {
            if (errno == EINTR) continue;
            int err = errno;
            memset_s(chunk, sizeof(chunk), 0, sizeof(chunk));
            wipe_mutable_data(buf);
            close(fd);
            if (outError) {
                *outError = [NSString stringWithFormat:@"Could not read file (%s).", strerror(err)];
            }
            return nil;
        }
        if (n == 0) break;
        if (buf.length + (NSUInteger)n > maxBytes) {
            memset_s(chunk, sizeof(chunk), 0, sizeof(chunk));
            wipe_mutable_data(buf);
            close(fd);
            if (outError) *outError = @"Selected file exceeds the 4 MiB limit.";
            return nil;
        }
        [buf appendBytes:chunk length:(NSUInteger)n];
    }
    memset_s(chunk, sizeof(chunk), 0, sizeof(chunk));
    close(fd);
    if (buf.length == 0u) {
        if (outError) *outError = @"Selected file is empty.";
        return nil;
    }
    return buf;
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *pickedURL = urls.firstObject;
    if (!pickedURL) return;

    NSString *readErrMsg = nil;
    NSMutableData *p12Data = read_bounded_regular_file_data(pickedURL, 4u * 1024u * 1024u, &readErrMsg);
    [[NSFileManager defaultManager] removeItemAtURL:pickedURL error:nil];

    if (!p12Data) {
        NSString *msg = readErrMsg ?: @"Selected file is empty or exceeds the 4 MiB limit.";
        UIAlertController *errAC = [UIAlertController alertControllerWithTitle:@"Certificate Import Failed"
                                                                       message:msg
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [errAC addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:errAC animated:YES completion:nil];
        return;
    }

    UIAlertController *passAC =
        [UIAlertController alertControllerWithTitle:@"Certificate Passphrase"
                                            message:@"Enter the passphrase for this .p12 certificate (leave blank if none)."
                                     preferredStyle:UIAlertControllerStyleAlert];
    [passAC addTextFieldWithConfigurationHandler:^(UITextField * _Nonnull tf) {
        tf.secureTextEntry = YES;
        tf.placeholder = @"Passphrase (optional)";
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];

    __weak KiDockSettingsViewController *weakSelf = self;
    __weak UIAlertController *weakPassAC = passAC;
    [passAC addAction:[UIAlertAction actionWithTitle:@"Import"
                                               style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        KiDockSettingsViewController *ss = weakSelf;
        UIAlertController *alert = weakPassAC;
        if (!ss || !alert) {
            wipe_mutable_data(p12Data);
            return;
        }
        NSString *pass = alert.textFields.firstObject.text ?: @"";
        alert.textFields.firstObject.text = @"";
        id<KiDockRuntimeHostDelegate> del = [KiDockShellAppDelegate sharedRuntimeDelegate];
        if (![del respondsToSelector:@selector(kidockShellStoreSigningCertificateData:passphrase:outTeamID:error:)]) {
            wipe_mutable_data(p12Data);
            UIAlertController *unavail = [UIAlertController alertControllerWithTitle:@"Unavailable"
                                                                             message:@"Runtime signing store is unavailable."
                                                                      preferredStyle:UIAlertControllerStyleAlert];
            [unavail addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [ss presentViewController:unavail animated:YES completion:nil];
            return;
        }
        NSString *teamID = nil;
        NSError *storeErr = nil;
        BOOL ok = [del kidockShellStoreSigningCertificateData:p12Data
                                                   passphrase:pass
                                                    outTeamID:&teamID
                                                        error:&storeErr];
        wipe_mutable_data(p12Data);
        [ss refreshSigningCertificateStatus];
        [ss.tableView reloadData];

        NSString *title = ok ? @"Certificate Imported" : @"Certificate Import Failed";
        NSString *msg = ok
            ? (teamID.length > 0u
                   ? [NSString stringWithFormat:@"Saved signing certificate for Team %@ to local Keychain.", teamID]
                   : @"Saved signing certificate to local Keychain.")
            : (storeErr.localizedDescription ?: @"Invalid certificate or passphrase.");
        UIAlertController *done = [UIAlertController alertControllerWithTitle:title
                                                                      message:msg
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [done addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [ss presentViewController:done animated:YES completion:nil];
    }]];
    [passAC addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                               style:UIAlertActionStyleCancel
                                             handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        wipe_mutable_data(p12Data);
    }]];
    [self presentViewController:passAC animated:YES completion:nil];
}

- (void)presentRemoveSigningCertificateConfirm {
    UIAlertController *ac =
        [UIAlertController alertControllerWithTitle:@"Remove Signing Certificate"
                                            message:@"Delete the saved .p12 signing certificate from local Keychain?"
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak KiDockSettingsViewController *weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Remove"
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        KiDockSettingsViewController *ss = weakSelf;
        if (!ss) return;
        id<KiDockRuntimeHostDelegate> del = [KiDockShellAppDelegate sharedRuntimeDelegate];
        NSError *err = nil;
        BOOL ok = NO;
        if ([del respondsToSelector:@selector(kidockShellRemoveSigningCertificateWithError:)]) {
            ok = [del kidockShellRemoveSigningCertificateWithError:&err];
        } else {
            err = [NSError errorWithDomain:@"KiDockSettings" code:1
                                  userInfo:@{NSLocalizedDescriptionKey: @"Runtime signing store is unavailable."}];
        }
        [ss refreshSigningCertificateStatus];
        [ss.tableView reloadData];
        if (!ok) {
            UIAlertController *failAC =
                [UIAlertController alertControllerWithTitle:@"Certificate Removal Failed"
                                                    message:(err.localizedDescription ?: @"Could not remove the saved signing certificate.")
                                             preferredStyle:UIAlertControllerStyleAlert];
            [failAC addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [ss presentViewController:failAC animated:YES completion:nil];
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}
#endif

#if KIDOCK_ENABLE_JIT_AUTODETECT
- (void)openExternalJITHelperKind:(NSInteger)kindTag {
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"sh.kido.kidock";
    NSCharacterSet *allowed = [NSCharacterSet URLQueryAllowedCharacterSet];
    NSString *encBid = [bid stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: bid;
    NSString *urlStr = nil;
    if (kindTag == 1) {
        urlStr = [NSString stringWithFormat:@"apple-magnifier://enable-jit?bundle-id=%@", encBid];
    } else if (kindTag == 2) {
        urlStr = [NSString stringWithFormat:@"stikdebug://enable-jit?bundle-id=%@&pid=%d",
                  encBid, (int)getpid()];
    }
    NSURL *url = urlStr ? [NSURL URLWithString:urlStr] : nil;
    if (url) {
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    }
}
#endif

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    KiDockSettingsSectionKind kind = [self sectionKindAtIndex:indexPath.section];
    if (kind == KiDockSettingsSectionAppOverrides) {
        if (indexPath.row == 9) {
            NSString *bid = _appEntry.bundleIdentifier ?: @"";
            if (bid.length > 0u) [_settings resetCustomHudLayoutsForApp:bid];
        } else if (indexPath.row == 10) {
            [self presentEditLaunchArgsPrompt];
        } else if (indexPath.row == 11) {
            [self presentClearCachePrompt];
        }
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    } else if (kind == KiDockSettingsSectionSigning) {
        if (indexPath.row == 1) {
            [self presentSigningCertificatePicker];
        } else if (indexPath.row == 2 && _signingCertConfigured) {
            [self presentRemoveSigningCertificateConfirm];
        }
#endif
#if KIDOCK_ENABLE_JIT_AUTODETECT
    } else if (kind == KiDockSettingsSectionBuildInfo) {
        if (indexPath.row == 4) {
            [self refreshJITProbeState];
            [self.tableView reloadData];
        } else if (indexPath.row >= 5) {
            NSArray<NSNumber *> *acts = [self jitActionRows];
            NSUInteger idx = (NSUInteger)(indexPath.row - 5);
            if (idx < acts.count) {
                [self openExternalJITHelperKind:acts[idx].integerValue];
            }
        }
#endif
    } else if (kind == KiDockSettingsSectionReset && indexPath.row == 0) {
        [self presentResetConfirm];
    }
}

@end
#endif /* TARGET_OS_IPHONE */
