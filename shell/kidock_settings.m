/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Persistent KiDock settings store, scaled surface geometry helpers, host
 * keyboard shortcut matching, and symlink-safe app container cache cleanup.
 */
#import "kidock_settings.h"

#include <CommonCrypto/CommonDigest.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

NSNotificationName const KiDockSettingsDidChangeNotification = @"KiDockSettingsDidChangeNotification";

static NSString *const kSettingsErrorDomain        = @"sh.kido.kidock.settings";
static NSString *const kKeyHomeIconStyle           = @"kidock.settings.homeIconStyle";
static NSString *const kKeyHideStatusBar           = @"kidock.settings.hideStatusBar";
static NSString *const kKeyResolutionScale         = @"kidock.settings.resolutionScale";
static NSString *const kKeyOverlayStyle            = @"kidock.settings.overlayStyle";
static NSString *const kKeyShowPerfHUD             = @"kidock.settings.showPerformanceHUD";
static NSString *const kKeyDefaultPointerMode      = @"kidock.settings.defaultPointerMode";
static NSString *const kKeyDirectTouchFallback     = @"kidock.settings.directTouchFallback";
static NSString *const kKeyNaturalScroll           = @"kidock.settings.naturalScroll";
static NSString *const kKeyPointerSensitivity      = @"kidock.settings.pointerSensitivity";
static NSString *const kKeyScrollSensitivity       = @"kidock.settings.scrollSensitivity";
static NSString *const kKeyDefaultTouchMode        = @"kidock.settings.defaultTouchMode";
static NSString *const kKeyDefaultVirtualPadMode   = @"kidock.settings.defaultVirtualPadMode";
static NSString *const kKeyDefaultVirtualPadKeyset = @"kidock.settings.defaultVirtualPadKeyset";
static NSString *const kKeyDefaultEdgeRail         = @"kidock.settings.defaultEdgeRail";
static NSString *const kKeyDefaultHUDPreset        = @"kidock.settings.defaultHUDPreset";
static NSString *const kKeyPerAppLaunchArgs        = @"kidock.settings.perAppLaunchArgs";
static NSString *const kKeyPerAppResolutionScale   = @"kidock.settings.perAppResolutionScale";
static NSString *const kKeyPerAppFPSCap            = @"kidock.settings.perAppFPSCap";
static NSString *const kKeyPerAppTouchMode         = @"kidock.settings.perAppTouchMode";
static NSString *const kKeyPerAppPointerSens       = @"kidock.settings.perAppPointerSensitivity";
static NSString *const kKeyPerAppScrollSens        = @"kidock.settings.perAppScrollSensitivity";
static NSString *const kKeyPerAppNaturalScroll     = @"kidock.settings.perAppNaturalScroll";
static NSString *const kKeyPerAppTwoFingerDrag     = @"kidock.settings.perAppTwoFingerDrag";
static NSString *const kKeyPerAppPinchAction       = @"kidock.settings.perAppPinchAction";
static NSString *const kKeyPerAppVirtualPadMode    = @"kidock.settings.perAppVirtualPadMode";
static NSString *const kKeyPerAppVirtualPadKeyset  = @"kidock.settings.perAppVirtualPadKeyset";
static NSString *const kKeyPerAppEdgeRail          = @"kidock.settings.perAppEdgeRail";
static NSString *const kKeyPerAppHUDPreset         = @"kidock.settings.perAppHUDPreset";
static NSString *const kKeyPerAppHUDLayout         = @"kidock.settings.perAppHUDLayout";

double kidock_settings_clamp_pointer_sensitivity(double value) {
    if (!isfinite(value)) return 1.0;
    if (value < 0.25) return 0.25;
    if (value > 2.0) return 2.0;
    return value;
}

double kidock_settings_clamp_scroll_sensitivity(double value) {
    if (!isfinite(value)) return 1.0;
    if (value < 0.25) return 0.25;
    if (value > 2.5) return 2.5;
    return value;
}

int kidock_settings_normalize_scale_percent(int raw_percent) {
    if (raw_percent == KiDockResolutionScale50) return KiDockResolutionScale50;
    if (raw_percent == KiDockResolutionScale75) return KiDockResolutionScale75;
    if (raw_percent == KiDockResolutionScaleNative) return KiDockResolutionScaleNative;
    return KiDockResolutionScaleNative;
}

int kidock_settings_normalize_fps_cap(int raw_fps) {
    if (raw_fps == KiDockFrameRateCap30) return KiDockFrameRateCap30;
    if (raw_fps == KiDockFrameRateCap40) return KiDockFrameRateCap40;
    if (raw_fps == KiDockFrameRateCap60) return KiDockFrameRateCap60;
    return KiDockFrameRateCapAuto;
}

int kidock_settings_effective_fps_cap(int raw_fps, int max_display_fps) {
    int norm = kidock_settings_normalize_fps_cap(raw_fps);
    int eff_hz = (max_display_fps > 0) ? max_display_fps : 60;
    if (norm == KiDockFrameRateCap40 && eff_hz < 120) {
        return KiDockFrameRateCap60;
    }
    return norm;
}

size_t kidock_settings_fps_cap_options(int max_display_fps, int * _Nullable out_caps, size_t out_cap) {
    int eff_hz = (max_display_fps > 0) ? max_display_fps : 60;
    const int opts_120[4] = {
        KiDockFrameRateCapAuto,
        KiDockFrameRateCap60,
        KiDockFrameRateCap40,
        KiDockFrameRateCap30,
    };
    const int opts_60[3] = {
        KiDockFrameRateCapAuto,
        KiDockFrameRateCap60,
        KiDockFrameRateCap30,
    };
    const int *src = (eff_hz >= 120) ? opts_120 : opts_60;
    size_t count = (eff_hz >= 120) ? 4u : 3u;
    if (out_caps && out_cap > 0u) {
        size_t n = (count < out_cap) ? count : out_cap;
        for (size_t i = 0u; i < n; i++) {
            out_caps[i] = src[i];
        }
    }
    return count;
}

kidock_scaled_surface_metrics_t kidock_compute_scaled_surface_metrics(
    double container_width,
    double container_height,
    double display_scale,
    int resolution_scale_percent) {
    kidock_scaled_surface_metrics_t out;
    memset(&out, 0, sizeof(out));

    int norm = kidock_settings_normalize_scale_percent(resolution_scale_percent);
    double factor = (double)norm / 100.0;
    double dscale = (isfinite(display_scale) && display_scale > 0.0) ? display_scale : 2.0;

    out.normalized_percent = norm;
    out.scale_factor = factor;
    out.scale_x = 1.0;
    out.scale_y = 1.0;

    if (!isfinite(container_width) || !isfinite(container_height) ||
        container_width <= 0.0 || container_height <= 0.0) {
        return out;
    }

    if (norm == KiDockResolutionScaleNative) {
        out.logical_width = container_width;
        out.logical_height = container_height;
        out.scale_x = 1.0;
        out.scale_y = 1.0;
    } else {
        double lw = floor(container_width * factor);
        double lh = floor(container_height * factor);
        if (lw < 1.0) lw = 1.0;
        if (lh < 1.0) lh = 1.0;
        out.logical_width = lw;
        out.logical_height = lh;
        out.scale_x = container_width / lw;
        out.scale_y = container_height / lh;
    }
    out.pixel_width = out.logical_width * dscale;
    out.pixel_height = out.logical_height * dscale;
    return out;
}

KiDockHostShortcutAction kidock_match_host_shortcut(uint32_t modifier_mask,
                                                    uint32_t hid_usage) {
    const uint32_t relevant = modifier_mask &
        (KIDOCK_SHORTCUT_MOD_SHIFT | KIDOCK_SHORTCUT_MOD_CONTROL |
         KIDOCK_SHORTCUT_MOD_OPTION | KIDOCK_SHORTCUT_MOD_COMMAND);
    const uint32_t wanted = KIDOCK_SHORTCUT_MOD_COMMAND | KIDOCK_SHORTCUT_MOD_OPTION;
    if (relevant != wanted) {
        return KiDockHostShortcutNone;
    }
    switch (hid_usage) {
        case KIDOCK_HID_USAGE_K: return KiDockHostShortcutToggleControlMenu;
        case KIDOCK_HID_USAGE_L: return KiDockHostShortcutTogglePointerLock;
        case KIDOCK_HID_USAGE_W: return KiDockHostShortcutCloseGuest;
        default:                 return KiDockHostShortcutNone;
    }
}

kidock_hud_point_t kidock_clamp_hud_center(double raw_x,
                                           double raw_y,
                                           double safe_min_x,
                                           double safe_min_y,
                                           double safe_width,
                                           double safe_height,
                                           double pill_width,
                                           double pill_height,
                                           double margin) {
    kidock_hud_point_t pt = {0.0, 0.0};
    if (!isfinite(safe_min_x)) safe_min_x = 0.0;
    if (!isfinite(safe_min_y)) safe_min_y = 0.0;
    if (!isfinite(safe_width) || safe_width < 0.0) safe_width = 0.0;
    if (!isfinite(safe_height) || safe_height < 0.0) safe_height = 0.0;
    if (!isfinite(pill_width) || pill_width < 0.0) pill_width = 0.0;
    if (!isfinite(pill_height) || pill_height < 0.0) pill_height = 0.0;
    if (!isfinite(margin) || margin < 0.0) margin = 0.0;

    double half_w = pill_width * 0.5 + margin;
    double half_h = pill_height * 0.5 + margin;

    double min_x = safe_min_x + half_w;
    double max_x = safe_min_x + safe_width - half_w;
    if (min_x > max_x) {
        double mid = safe_min_x + safe_width * 0.5;
        min_x = mid;
        max_x = mid;
    }

    double min_y = safe_min_y + half_h;
    double max_y = safe_min_y + safe_height - half_h;
    if (min_y > max_y) {
        double mid = safe_min_y + safe_height * 0.5;
        min_y = mid;
        max_y = mid;
    }

    double cx = isfinite(raw_x) ? raw_x : min_x;
    double cy = isfinite(raw_y) ? raw_y : min_y;
    if (cx < min_x) cx = min_x;
    if (cx > max_x) cx = max_x;
    if (cy < min_y) cy = min_y;
    if (cy > max_y) cy = max_y;

    pt.x = cx;
    pt.y = cy;
    return pt;
}

void kidock_settings_sanitize_container_id(const char * _Nullable raw_id,
                                           char *out_buf,
                                           size_t out_cap) {
    if (!out_buf || out_cap == 0u) return;
    out_buf[0] = '\0';
    if (out_cap < 2u) return;

    if (!raw_id || raw_id[0] == '\0') {
        snprintf(out_buf, out_cap, "guest");
        return;
    }

    size_t raw_len = strlen(raw_id);
    size_t max_len = out_cap - 1u;
    if (max_len > 128u) max_len = 128u;

    bool mutated = (raw_len > max_len) || (raw_len >= 2u && raw_id[0] == 'h' && raw_id[1] == '-');
    size_t w = 0u;
    for (size_t i = 0u; raw_id[i] != '\0' && w < max_len; i++) {
        unsigned char c = (unsigned char)raw_id[i];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
            (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-') {
            out_buf[w++] = (char)c;
        } else {
            out_buf[w++] = '_';
            mutated = true;
        }
    }
    out_buf[w] = '\0';

    for (size_t i = 0u; i + 1u < w; i++) {
        if (out_buf[i] == '.' && out_buf[i + 1u] == '.') {
            out_buf[i] = '_';
            out_buf[i + 1u] = '_';
            mutated = true;
        }
    }
    if (out_buf[0] == '.') {
        out_buf[0] = '_';
        mutated = true;
    }

    bool has_alnum = false;
    for (size_t i = 0u; i < w; i++) {
        unsigned char c = (unsigned char)out_buf[i];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            has_alnum = true;
            break;
        }
    }
    if (!has_alnum) {
        snprintf(out_buf, out_cap, "guest");
        w = strlen(out_buf);
        mutated = true;
    }

    if (mutated && max_len >= 12u) {
        uint8_t digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(raw_id, (CC_LONG)raw_len, digest);
        char suffix[20];
        if (max_len >= 22u) {
            snprintf(suffix, sizeof(suffix), "-%02x%02x%02x%02x%02x%02x%02x%02x",
                     digest[0], digest[1], digest[2], digest[3],
                     digest[4], digest[5], digest[6], digest[7]);
        } else {
            snprintf(suffix, sizeof(suffix), "-%02x%02x%02x%02x",
                     digest[0], digest[1], digest[2], digest[3]);
        }
        size_t slen = strlen(suffix);
        const char *prefix = "h-";
        size_t plen = 2u;
        size_t avail = (max_len > plen + slen) ? (max_len - plen - slen) : 0u;
        size_t keep = (w > avail) ? avail : w;
        char base_copy[130];
        if (keep > sizeof(base_copy) - 1u) keep = sizeof(base_copy) - 1u;
        if (keep == 0u && avail >= 1u) {
            base_copy[0] = 'g';
            keep = 1u;
        } else if (keep > 0u) {
            memcpy(base_copy, out_buf, keep);
        }
        base_copy[keep] = '\0';
        snprintf(out_buf, out_cap, "%s%s%s", prefix, base_copy, suffix);
    }
}

static BOOL remove_dir_contents_at_fd(int dirFD,
                                      uint64_t *inoutReclaimed,
                                      NSUInteger *inoutVisited,
                                      int depth,
                                      NSError * _Nullable * _Nullable outError) {
    if (depth > 64) {
        if (outError) {
            *outError = [NSError errorWithDomain:kSettingsErrorDomain code:4
                                        userInfo:@{NSLocalizedDescriptionKey: @"Cache directory nesting depth exceeded limit"}];
        }
        return NO;
    }
    int dupFD = dup(dirFD);
    if (dupFD < 0) {
        if (outError) {
            *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        }
        return NO;
    }
    DIR *dir = fdopendir(dupFD);
    if (!dir) {
        int e = errno;
        close(dupFD);
        if (outError) {
            *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        }
        return NO;
    }

    BOOL ok = YES;
    struct dirent *ent = NULL;
    while ((ent = readdir(dir)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
        if (inoutVisited && (++(*inoutVisited) > 500000u)) {
            ok = NO;
            if (outError) {
                *outError = [NSError errorWithDomain:kSettingsErrorDomain code:5
                                            userInfo:@{NSLocalizedDescriptionKey: @"Cache directory exceeded entry cleanup limit"}];
            }
            break;
        }

        struct stat st;
        if (fstatat(dirFD, ent->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) {
            if (errno == ENOENT) continue;
            ok = NO;
            if (outError) *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
            break;
        }
        if (S_ISDIR(st.st_mode)) {
            int childFD = openat(dirFD, ent->d_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (childFD < 0) {
                if (errno == ENOENT) continue;
                ok = NO;
                if (outError) *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
                break;
            }
            ok = remove_dir_contents_at_fd(childFD, inoutReclaimed, inoutVisited, depth + 1, outError);
            close(childFD);
            if (!ok) break;
            if (unlinkat(dirFD, ent->d_name, AT_REMOVEDIR) != 0 && errno != ENOENT) {
                ok = NO;
                if (outError) *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
                break;
            }
        } else {
            if (S_ISREG(st.st_mode) && inoutReclaimed && st.st_size > 0) {
                *inoutReclaimed += (uint64_t)st.st_size;
            }
            if (unlinkat(dirFD, ent->d_name, 0) != 0 && errno != ENOENT) {
                ok = NO;
                if (outError) *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
                break;
            }
        }
    }
    closedir(dir);
    return ok;
}

/*
 * Traverse every intermediate component strictly with O_DIRECTORY | O_NOFOLLOW
 * relative to the anchored container FD so a guest symlink such as
 * Library -> Documents cannot redirect cache deletion into protected data.
 */
static BOOL clear_anchored_subdir(int containerFD,
                                  const char *const *components,
                                  size_t compCount,
                                  BOOL recreateItemReplacement,
                                  uint64_t *inoutReclaimed,
                                  NSError * _Nullable * _Nullable outError) {
    int curFD = dup(containerFD);
    if (curFD < 0) {
        if (outError) *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }

    for (size_t i = 0u; i < compCount; i++) {
        int nextFD = openat(curFD, components[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (nextFD < 0) {
            int e = errno;
            close(curFD);
            if (e == ENOENT) {
                return YES; /* Subdirectory does not exist yet: nothing to clear. */
            }
            if (outError) {
                NSString *msg = (e == ELOOP || e == ENOTDIR)
                    ? @"Refusing to clear non-directory or symlinked cache path"
                    : [NSString stringWithFormat:@"Unable to open cache directory (%s)", strerror(e)];
                *outError = [NSError errorWithDomain:kSettingsErrorDomain code:2
                                            userInfo:@{NSLocalizedDescriptionKey: msg}];
            }
            return NO;
        }
        close(curFD);
        curFD = nextFD;
    }

    NSUInteger visited = 0u;
    BOOL ok = remove_dir_contents_at_fd(curFD, inoutReclaimed, &visited, 0, outError);
    if (ok && recreateItemReplacement) {
        (void)mkdirat(curFD, "ItemReplacement", 0755);
    }
    close(curFD);
    return ok;
}

@implementation KiDockSettings {
    NSUserDefaults *_defaults;
}

+ (instancetype)sharedSettings {
    static KiDockSettings *sShared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sShared = [[KiDockSettings alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
    });
    return sShared;
}

- (instancetype)init {
    return [self initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
}

- (instancetype)initWithUserDefaults:(NSUserDefaults *)defaults {
    self = [super init];
    if (!self) return nil;
    _defaults = defaults ?: [NSUserDefaults standardUserDefaults];
    return self;
}

- (void)postDidChangeNotification {
    [[NSNotificationCenter defaultCenter] postNotificationName:KiDockSettingsDidChangeNotification
                                                        object:self];
}

- (BOOL)boolForKey:(NSString *)key defaultValue:(BOOL)defaultVal {
    @synchronized(self) {
        id obj = [_defaults objectForKey:key];
        if ([obj respondsToSelector:@selector(boolValue)]) {
            return [obj boolValue];
        }
        return defaultVal;
    }
}

- (KiDockHomeIconStyle)homeIconStyle {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyHomeIconStyle];
        if ([obj respondsToSelector:@selector(integerValue)]) {
            NSInteger raw = [obj integerValue];
            if (raw == KiDockHomeIconStyleMacOS || raw == KiDockHomeIconStyleVisionOS) {
                return (KiDockHomeIconStyle)raw;
            }
        }
        return KiDockHomeIconStyleMacOS;
    }
}

- (void)setHomeIconStyle:(KiDockHomeIconStyle)style {
    KiDockHomeIconStyle clean = (style == KiDockHomeIconStyleVisionOS)
                                    ? KiDockHomeIconStyleVisionOS
                                    : KiDockHomeIconStyleMacOS;
    @synchronized(self) {
        [_defaults setInteger:clean forKey:kKeyHomeIconStyle];
    }
    [self postDidChangeNotification];
}

- (BOOL)hideStatusBarInFullscreen {
    return [self boolForKey:kKeyHideStatusBar defaultValue:YES];
}

- (void)setHideStatusBarInFullscreen:(BOOL)hide {
    @synchronized(self) {
        [_defaults setBool:hide forKey:kKeyHideStatusBar];
    }
    [self postDidChangeNotification];
}

- (KiDockResolutionScale)resolutionScale {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyResolutionScale];
        if ([obj respondsToSelector:@selector(integerValue)]) {
            return (KiDockResolutionScale)kidock_settings_normalize_scale_percent((int)[obj integerValue]);
        }
        return KiDockResolutionScaleNative;
    }
}

- (void)setResolutionScale:(KiDockResolutionScale)scale {
    int norm = kidock_settings_normalize_scale_percent((int)scale);
    @synchronized(self) {
        [_defaults setInteger:norm forKey:kKeyResolutionScale];
    }
    [self postDidChangeNotification];
}

- (KiDockOverlayStyle)overlayStyle {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyOverlayStyle];
        if ([obj respondsToSelector:@selector(integerValue)]) {
            NSInteger raw = [obj integerValue];
            if (raw >= KiDockOverlayStyleAutoHideHandle && raw <= KiDockOverlayStylePerformanceHUD) {
                return (KiDockOverlayStyle)raw;
            }
        }
        return KiDockOverlayStyleAutoHideHandle;
    }
}

- (void)setOverlayStyle:(KiDockOverlayStyle)style {
    KiDockOverlayStyle clean = (style >= KiDockOverlayStyleAutoHideHandle &&
                                style <= KiDockOverlayStylePerformanceHUD)
                                   ? style
                                   : KiDockOverlayStyleAutoHideHandle;
    @synchronized(self) {
        id prevObj = [_defaults objectForKey:kKeyOverlayStyle];
        NSInteger prevRaw = [prevObj respondsToSelector:@selector(integerValue)] ? [prevObj integerValue] : KiDockOverlayStyleAutoHideHandle;
        [_defaults setInteger:clean forKey:kKeyOverlayStyle];
        if (clean == KiDockOverlayStylePerformanceHUD) {
            [_defaults setBool:YES forKey:kKeyShowPerfHUD];
        } else if (prevRaw == KiDockOverlayStylePerformanceHUD) {
            [_defaults setBool:NO forKey:kKeyShowPerfHUD];
        }
    }
    [self postDidChangeNotification];
}

- (BOOL)showPerformanceHUD {
    return [self boolForKey:kKeyShowPerfHUD defaultValue:NO];
}

- (void)setShowPerformanceHUD:(BOOL)show {
    @synchronized(self) {
        [_defaults setBool:show forKey:kKeyShowPerfHUD];
        if (!show) {
            id obj = [_defaults objectForKey:kKeyOverlayStyle];
            if ([obj respondsToSelector:@selector(integerValue)] &&
                [obj integerValue] == KiDockOverlayStylePerformanceHUD) {
                [_defaults setInteger:KiDockOverlayStyleAutoHideHandle forKey:kKeyOverlayStyle];
            }
        }
    }
    [self postDidChangeNotification];
}

- (BOOL)effectiveShowPerformanceHUD {
    return self.showPerformanceHUD || (self.overlayStyle == KiDockOverlayStylePerformanceHUD);
}

- (BOOL)showsCornerHandle {
    return (self.overlayStyle != KiDockOverlayStyleShortcutsOnly);
}

- (KiDockDefaultPointerMode)defaultPointerMode {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyDefaultPointerMode];
        if ([obj respondsToSelector:@selector(integerValue)]) {
            NSInteger raw = [obj integerValue];
            if (raw == KiDockDefaultPointerModeFree || raw == KiDockDefaultPointerModeLocked) {
                return (KiDockDefaultPointerMode)raw;
            }
        }
        return KiDockDefaultPointerModeFree;
    }
}

- (void)setDefaultPointerMode:(KiDockDefaultPointerMode)mode {
    KiDockDefaultPointerMode clean = (mode == KiDockDefaultPointerModeLocked)
                                         ? KiDockDefaultPointerModeLocked
                                         : KiDockDefaultPointerModeFree;
    @synchronized(self) {
        [_defaults setInteger:clean forKey:kKeyDefaultPointerMode];
    }
    [self postDidChangeNotification];
}

- (BOOL)directTouchFallbackEnabled {
    return [self boolForKey:kKeyDirectTouchFallback defaultValue:YES];
}

- (void)setDirectTouchFallbackEnabled:(BOOL)enabled {
    @synchronized(self) {
        [_defaults setBool:enabled forKey:kKeyDirectTouchFallback];
    }
    [self postDidChangeNotification];
}

- (BOOL)naturalScrollEnabled {
    return [self boolForKey:kKeyNaturalScroll defaultValue:YES];
}

- (void)setNaturalScrollEnabled:(BOOL)enabled {
    @synchronized(self) {
        [_defaults setBool:enabled forKey:kKeyNaturalScroll];
    }
    [self postDidChangeNotification];
}

- (double)pointerSensitivity {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyPointerSensitivity];
        if ([obj respondsToSelector:@selector(doubleValue)]) {
            return kidock_settings_clamp_pointer_sensitivity([obj doubleValue]);
        }
        return 1.0;
    }
}

- (void)setPointerSensitivity:(double)sensitivity {
    double clean = kidock_settings_clamp_pointer_sensitivity(sensitivity);
    BOOL changed = NO;
    @synchronized(self) {
        id cur = [_defaults objectForKey:kKeyPointerSensitivity];
        if (![cur respondsToSelector:@selector(doubleValue)] || fabs([cur doubleValue] - clean) >= 1e-6) {
            [_defaults setDouble:clean forKey:kKeyPointerSensitivity];
            changed = YES;
        }
    }
    if (changed) [self postDidChangeNotification];
}

- (double)scrollSensitivity {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyScrollSensitivity];
        if ([obj respondsToSelector:@selector(doubleValue)]) {
            return kidock_settings_clamp_scroll_sensitivity([obj doubleValue]);
        }
        return 1.0;
    }
}

- (void)setScrollSensitivity:(double)sensitivity {
    double clean = kidock_settings_clamp_scroll_sensitivity(sensitivity);
    BOOL changed = NO;
    @synchronized(self) {
        id cur = [_defaults objectForKey:kKeyScrollSensitivity];
        if (![cur respondsToSelector:@selector(doubleValue)] || fabs([cur doubleValue] - clean) >= 1e-6) {
            [_defaults setDouble:clean forKey:kKeyScrollSensitivity];
            changed = YES;
        }
    }
    if (changed) [self postDidChangeNotification];
}

- (KiDockTouchMode)defaultTouchMode {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyDefaultTouchMode];
        if ([obj respondsToSelector:@selector(integerValue)]) {
            NSInteger raw = [obj integerValue];
            if (raw >= KiDockTouchModeAuto && raw <= KiDockTouchModeDirect) {
                return (KiDockTouchMode)raw;
            }
        }
        return KiDockTouchModeAuto;
    }
}

- (void)setDefaultTouchMode:(KiDockTouchMode)mode {
    KiDockTouchMode clean = (mode >= KiDockTouchModeAuto && mode <= KiDockTouchModeDirect)
                                ? mode
                                : KiDockTouchModeAuto;
    @synchronized(self) {
        [_defaults setInteger:clean forKey:kKeyDefaultTouchMode];
    }
    [self postDidChangeNotification];
}

- (KiDockVirtualPadMode)defaultVirtualPadMode {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyDefaultVirtualPadMode];
        if ([obj respondsToSelector:@selector(integerValue)]) {
            NSInteger raw = [obj integerValue];
            if (raw >= KiDockVirtualPadOff && raw <= KiDockVirtualPadDPad) {
                return (KiDockVirtualPadMode)raw;
            }
        }
        return KiDockVirtualPadOff;
    }
}

- (void)setDefaultVirtualPadMode:(KiDockVirtualPadMode)mode {
    KiDockVirtualPadMode clean = (mode >= KiDockVirtualPadOff && mode <= KiDockVirtualPadDPad)
                                     ? mode
                                     : KiDockVirtualPadOff;
    @synchronized(self) {
        [_defaults setInteger:clean forKey:kKeyDefaultVirtualPadMode];
    }
    [self postDidChangeNotification];
}

- (KiDockVirtualPadKeyset)defaultVirtualPadKeyset {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyDefaultVirtualPadKeyset];
        if ([obj respondsToSelector:@selector(integerValue)]) {
            NSInteger raw = [obj integerValue];
            if (raw == KiDockVirtualPadKeysWASD || raw == KiDockVirtualPadKeysArrows) {
                return (KiDockVirtualPadKeyset)raw;
            }
        }
        return KiDockVirtualPadKeysWASD;
    }
}

- (void)setDefaultVirtualPadKeyset:(KiDockVirtualPadKeyset)keyset {
    KiDockVirtualPadKeyset clean = (keyset == KiDockVirtualPadKeysArrows)
                                       ? KiDockVirtualPadKeysArrows
                                       : KiDockVirtualPadKeysWASD;
    @synchronized(self) {
        [_defaults setInteger:clean forKey:kKeyDefaultVirtualPadKeyset];
    }
    [self postDidChangeNotification];
}

- (BOOL)defaultEdgeRailEnabled {
    return [self boolForKey:kKeyDefaultEdgeRail defaultValue:NO];
}

- (void)setDefaultEdgeRailEnabled:(BOOL)enabled {
    @synchronized(self) {
        [_defaults setBool:enabled forKey:kKeyDefaultEdgeRail];
    }
    [self postDidChangeNotification];
}

- (KiDockHUDPreset)defaultHudPreset {
    @synchronized(self) {
        id obj = [_defaults objectForKey:kKeyDefaultHUDPreset];
        if ([obj respondsToSelector:@selector(integerValue)]) {
            NSInteger raw = [obj integerValue];
            if (raw >= KiDockHUDPresetOff && raw <= KiDockHUDPresetGamepad) {
                return (KiDockHUDPreset)raw;
            }
        }
        /* One-time fallback migration from legacy global virtual pad or edge rail defaults. */
        id vpadObj = [_defaults objectForKey:kKeyDefaultVirtualPadMode];
        id railObj = [_defaults objectForKey:kKeyDefaultEdgeRail];
        BOOL legacyVPad = [vpadObj respondsToSelector:@selector(integerValue)] && [vpadObj integerValue] != KiDockVirtualPadOff;
        BOOL legacyRail = [railObj respondsToSelector:@selector(boolValue)] && [railObj boolValue];
        if (legacyVPad || legacyRail) {
            [_defaults setInteger:KiDockHUDPresetDesktopGame forKey:kKeyDefaultHUDPreset];
            return KiDockHUDPresetDesktopGame;
        }
        return KiDockHUDPresetOff;
    }
}

- (void)setDefaultHudPreset:(KiDockHUDPreset)preset {
    KiDockHUDPreset clean = (preset >= KiDockHUDPresetOff && preset <= KiDockHUDPresetGamepad)
                                ? preset
                                : KiDockHUDPresetOff;
    @synchronized(self) {
        [_defaults setInteger:clean forKey:kKeyDefaultHUDPreset];
    }
    [self postDidChangeNotification];
}

static BOOL entry_name_matches_game_runtime(NSString *name) {
    if (name.length == 0u) return NO;
    NSString *low = name.lowercaseString;
    return [low isEqualToString:@"unityplayer.dylib"] ||
           [low isEqualToString:@"gameassembly.dylib"] ||
           [low hasPrefix:@"libmonobdwgc"] ||
           [low hasPrefix:@"libsdl2"] ||
           [low hasPrefix:@"libsdl3"] ||
           [low isEqualToString:@"sdl2.framework"] ||
           [low isEqualToString:@"sdl3.framework"] ||
           [low hasPrefix:@"libfmod"] ||
           [low hasPrefix:@"libgodot"];
}

static BOOL dir_contains_game_runtime_shallow(NSURL *dirURL) {
    const char *cpath = dirURL.fileSystemRepresentation;
    if (!cpath) return NO;
    struct stat st;
    if (lstat(cpath, &st) != 0 || S_ISLNK(st.st_mode) || !S_ISDIR(st.st_mode)) return NO;
    NSArray<NSURL *> *items = [[NSFileManager defaultManager]
        contentsOfDirectoryAtURL:dirURL
      includingPropertiesForKeys:nil
                         options:NSDirectoryEnumerationSkipsHiddenFiles
                           error:nil];
    NSUInteger checked = 0u;
    for (NSURL *u in items) {
        if (++checked > 512u) break;
        if (entry_name_matches_game_runtime(u.lastPathComponent)) {
            return YES;
        }
    }
    return NO;
}

+ (KiDockTouchMode)recommendedTouchModeForBundleAtURL:(nullable NSURL *)bundleURL {
    if (!bundleURL || !bundleURL.isFileURL) return KiDockTouchModeTrackpad;
    NSString *path = bundleURL.path;
    if (path.length == 0u) return KiDockTouchModeTrackpad;

    /* Cache recommendation by bundle path + Contents/Info.plist mtime so live UI/slider updates do zero disk I/O. */
    static NSMutableDictionary<NSString *, NSDictionary *> *sCache = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sCache = [[NSMutableDictionary alloc] init]; });

    NSURL *contentsURL = [bundleURL URLByAppendingPathComponent:@"Contents" isDirectory:YES];
    NSURL *plistURL = [contentsURL URLByAppendingPathComponent:@"Info.plist" isDirectory:NO];
    NSURL *frameworksURL = [contentsURL URLByAppendingPathComponent:@"Frameworks" isDirectory:YES];
    NSURL *macosURL = [contentsURL URLByAppendingPathComponent:@"MacOS" isDirectory:YES];

    struct stat bSt, pSt, fwSt, mSt;
    int64_t sig = 0;
    if (lstat(bundleURL.fileSystemRepresentation, &bSt) == 0) sig ^= (int64_t)bSt.st_mtimespec.tv_sec ^ ((int64_t)bSt.st_mtimespec.tv_nsec << 1);
    if (lstat(plistURL.fileSystemRepresentation, &pSt) == 0) sig ^= (int64_t)pSt.st_mtimespec.tv_sec * 31 ^ (int64_t)pSt.st_size;
    if (lstat(frameworksURL.fileSystemRepresentation, &fwSt) == 0) sig ^= (int64_t)fwSt.st_mtimespec.tv_sec * 131;
    if (lstat(macosURL.fileSystemRepresentation, &mSt) == 0) sig ^= (int64_t)mSt.st_mtimespec.tv_sec * 257;

    @synchronized(sCache) {
        NSDictionary *entry = sCache[path];
        if (entry && [entry[@"sig"] longLongValue] == sig) {
            return (KiDockTouchMode)[entry[@"mode"] integerValue];
        }
    }

    KiDockTouchMode detected = KiDockTouchModeTrackpad;
    const char *plistPath = plistURL.fileSystemRepresentation;
    if (plistPath) {
        int fd = open(plistPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
        if (fd >= 0) {
            struct stat st;
            if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size <= (off_t)(4 * 1024 * 1024)) {
                NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
                ssize_t got = read(fd, data.mutableBytes, (size_t)st.st_size);
                if (got > 0) {
                    data.length = (NSUInteger)got;
                    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                                         options:NSPropertyListImmutable
                                                                          format:NULL
                                                                           error:nil];
                    if ([plist isKindOfClass:[NSDictionary class]]) {
                        id cat = ((NSDictionary *)plist)[@"LSApplicationCategoryType"];
                        if ([cat isKindOfClass:[NSString class]]) {
                            NSString *low = ((NSString *)cat).lowercaseString;
                            if ([low containsString:@"games"]) {
                                detected = KiDockTouchModeDirect;
                            }
                        }
                    }
                }
            }
            close(fd);
        }
    }

    if (detected != KiDockTouchModeDirect &&
        (dir_contains_game_runtime_shallow(frameworksURL) || dir_contains_game_runtime_shallow(macosURL))) {
        detected = KiDockTouchModeDirect;
    }

    @synchronized(sCache) {
        if (sCache.count >= 256u) [sCache removeAllObjects];
        sCache[path] = @{ @"sig": @(sig), @"mode": @(detected) };
    }
    return detected;
}

- (nullable id)perAppObjectForKey:(NSString *)dictKey app:(nullable NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return nil;
    @synchronized(self) {
        id dict = [_defaults objectForKey:dictKey];
        if (![dict isKindOfClass:[NSDictionary class]]) return nil;
        return ((NSDictionary *)dict)[appIdentifier];
    }
}

- (void)setPerAppObject:(nullable id)val forKey:(NSString *)dictKey app:(NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return;
    @synchronized(self) {
        id existing = [_defaults objectForKey:dictKey];
        NSMutableDictionary *mut = [existing isKindOfClass:[NSDictionary class]]
                                       ? [(NSDictionary *)existing mutableCopy]
                                       : [NSMutableDictionary dictionary];
        if (val != nil) {
            mut[appIdentifier] = val;
        } else {
            [mut removeObjectForKey:appIdentifier];
        }
        [_defaults setObject:[mut copy] forKey:dictKey];
    }
    [self postDidChangeNotification];
}

- (KiDockTouchMode)touchModeOverrideForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppTouchMode app:appIdentifier];
    if ([val respondsToSelector:@selector(integerValue)]) {
        NSInteger raw = [val integerValue];
        if (raw == KiDockTouchModeTrackpad || raw == KiDockTouchModeDirect) {
            return (KiDockTouchMode)raw;
        }
    }
    return KiDockTouchModeAuto;
}

- (void)setTouchModeOverride:(KiDockTouchMode)mode forApp:(NSString *)appIdentifier {
    if (mode == KiDockTouchModeTrackpad || mode == KiDockTouchModeDirect) {
        [self setPerAppObject:@(mode) forKey:kKeyPerAppTouchMode app:appIdentifier];
    } else {
        [self setPerAppObject:nil forKey:kKeyPerAppTouchMode app:appIdentifier];
    }
}

- (KiDockTouchMode)effectiveTouchModeForApp:(nullable NSString *)appIdentifier
                                  bundleURL:(nullable NSURL *)bundleURL {
    KiDockTouchMode ov = [self touchModeOverrideForApp:appIdentifier];
    if (ov == KiDockTouchModeTrackpad || ov == KiDockTouchModeDirect) return ov;
    KiDockTouchMode def = self.defaultTouchMode;
    if (def == KiDockTouchModeTrackpad || def == KiDockTouchModeDirect) return def;
    return [KiDockSettings recommendedTouchModeForBundleAtURL:bundleURL];
}

- (double)pointerSensitivityForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppPointerSens app:appIdentifier];
    if ([val respondsToSelector:@selector(doubleValue)]) {
        return kidock_settings_clamp_pointer_sensitivity([val doubleValue]);
    }
    return self.pointerSensitivity;
}

- (void)setPointerSensitivity:(double)sensitivity forApp:(NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return;
    double clean = kidock_settings_clamp_pointer_sensitivity(sensitivity);
    id cur = [self perAppObjectForKey:kKeyPerAppPointerSens app:appIdentifier];
    if ([cur respondsToSelector:@selector(doubleValue)] && fabs([cur doubleValue] - clean) < 1e-6) return;
    [self setPerAppObject:@(clean) forKey:kKeyPerAppPointerSens app:appIdentifier];
}

- (double)scrollSensitivityForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppScrollSens app:appIdentifier];
    if ([val respondsToSelector:@selector(doubleValue)]) {
        return kidock_settings_clamp_scroll_sensitivity([val doubleValue]);
    }
    return self.scrollSensitivity;
}

- (void)setScrollSensitivity:(double)sensitivity forApp:(NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return;
    double clean = kidock_settings_clamp_scroll_sensitivity(sensitivity);
    id cur = [self perAppObjectForKey:kKeyPerAppScrollSens app:appIdentifier];
    if ([cur respondsToSelector:@selector(doubleValue)] && fabs([cur doubleValue] - clean) < 1e-6) return;
    [self setPerAppObject:@(clean) forKey:kKeyPerAppScrollSens app:appIdentifier];
}

- (BOOL)naturalScrollForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppNaturalScroll app:appIdentifier];
    if ([val respondsToSelector:@selector(boolValue)]) {
        return [val boolValue];
    }
    return self.naturalScrollEnabled;
}

- (void)setNaturalScroll:(BOOL)enabled forApp:(NSString *)appIdentifier {
    [self setPerAppObject:@(enabled) forKey:kKeyPerAppNaturalScroll app:appIdentifier];
}

- (KiDockTwoFingerDragAction)twoFingerDragActionForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppTwoFingerDrag app:appIdentifier];
    if ([val respondsToSelector:@selector(integerValue)]) {
        NSInteger raw = [val integerValue];
        if (raw == KiDockTwoFingerDragRight || raw == KiDockTwoFingerDragMiddle) {
            return (KiDockTwoFingerDragAction)raw;
        }
    }
    return KiDockTwoFingerDragRight;
}

- (void)setTwoFingerDragAction:(KiDockTwoFingerDragAction)action forApp:(NSString *)appIdentifier {
    KiDockTwoFingerDragAction clean = (action == KiDockTwoFingerDragMiddle)
                                          ? KiDockTwoFingerDragMiddle
                                          : KiDockTwoFingerDragRight;
    [self setPerAppObject:@(clean) forKey:kKeyPerAppTwoFingerDrag app:appIdentifier];
}

- (KiDockPinchGestureAction)pinchGestureActionForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppPinchAction app:appIdentifier];
    if ([val respondsToSelector:@selector(integerValue)]) {
        NSInteger raw = [val integerValue];
        if (raw >= KiDockPinchGestureAuto && raw <= KiDockPinchGestureScroll) {
            return (KiDockPinchGestureAction)raw;
        }
    }
    return KiDockPinchGestureAuto;
}

- (void)setPinchGestureAction:(KiDockPinchGestureAction)action forApp:(NSString *)appIdentifier {
    if (action == KiDockPinchGestureMagnify || action == KiDockPinchGestureScroll) {
        [self setPerAppObject:@(action) forKey:kKeyPerAppPinchAction app:appIdentifier];
    } else {
        [self setPerAppObject:nil forKey:kKeyPerAppPinchAction app:appIdentifier];
    }
}

- (BOOL)effectivePinchToScrollForApp:(nullable NSString *)appIdentifier
                           bundleURL:(nullable NSURL *)bundleURL {
    KiDockPinchGestureAction act = [self pinchGestureActionForApp:appIdentifier];
    if (act == KiDockPinchGestureScroll) return YES;
    if (act == KiDockPinchGestureMagnify) return NO;
    return ([self effectiveTouchModeForApp:appIdentifier bundleURL:bundleURL] == KiDockTouchModeDirect);
}

- (KiDockVirtualPadMode)virtualPadModeForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppVirtualPadMode app:appIdentifier];
    if ([val respondsToSelector:@selector(integerValue)]) {
        NSInteger raw = [val integerValue];
        if (raw >= KiDockVirtualPadOff && raw <= KiDockVirtualPadDPad) {
            return (KiDockVirtualPadMode)raw;
        }
    }
    return self.defaultVirtualPadMode;
}

- (void)setVirtualPadMode:(KiDockVirtualPadMode)mode forApp:(NSString *)appIdentifier {
    KiDockVirtualPadMode clean = (mode >= KiDockVirtualPadOff && mode <= KiDockVirtualPadDPad)
                                     ? mode
                                     : KiDockVirtualPadOff;
    [self setPerAppObject:@(clean) forKey:kKeyPerAppVirtualPadMode app:appIdentifier];
}

- (KiDockVirtualPadKeyset)virtualPadKeysetForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppVirtualPadKeyset app:appIdentifier];
    if ([val respondsToSelector:@selector(integerValue)]) {
        NSInteger raw = [val integerValue];
        if (raw == KiDockVirtualPadKeysWASD || raw == KiDockVirtualPadKeysArrows) {
            return (KiDockVirtualPadKeyset)raw;
        }
    }
    return self.defaultVirtualPadKeyset;
}

- (void)setVirtualPadKeyset:(KiDockVirtualPadKeyset)keyset forApp:(NSString *)appIdentifier {
    KiDockVirtualPadKeyset clean = (keyset == KiDockVirtualPadKeysArrows)
                                       ? KiDockVirtualPadKeysArrows
                                       : KiDockVirtualPadKeysWASD;
    [self setPerAppObject:@(clean) forKey:kKeyPerAppVirtualPadKeyset app:appIdentifier];
}

- (BOOL)edgeRailEnabledForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppEdgeRail app:appIdentifier];
    if ([val respondsToSelector:@selector(boolValue)]) {
        return [val boolValue];
    }
    return self.defaultEdgeRailEnabled;
}

- (void)setEdgeRailEnabled:(BOOL)enabled forApp:(NSString *)appIdentifier {
    [self setPerAppObject:@(enabled) forKey:kKeyPerAppEdgeRail app:appIdentifier];
}

- (KiDockHUDPreset)hudPresetForApp:(nullable NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return self.defaultHudPreset;
    @synchronized(self) {
        id dict = [_defaults objectForKey:kKeyPerAppHUDPreset];
        if ([dict isKindOfClass:[NSDictionary class]]) {
            id val = ((NSDictionary *)dict)[appIdentifier];
            if ([val respondsToSelector:@selector(integerValue)]) {
                NSInteger raw = [val integerValue];
                if (raw >= KiDockHUDPresetOff && raw <= KiDockHUDPresetGamepad) {
                    return (KiDockHUDPreset)raw;
                }
            }
        }
        /* One-time migration from legacy per-app virtual pad / edge rail preference. */
        id vpadDict = [_defaults objectForKey:kKeyPerAppVirtualPadMode];
        id railDict = [_defaults objectForKey:kKeyPerAppEdgeRail];
        id vpadVal = [vpadDict isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)vpadDict)[appIdentifier] : nil;
        id railVal = [railDict isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)railDict)[appIdentifier] : nil;
        BOOL hasLegacyKey = (vpadVal != nil || railVal != nil);
        BOOL hasLegacyVPad = [vpadVal respondsToSelector:@selector(integerValue)] && [vpadVal integerValue] != KiDockVirtualPadOff;
        BOOL hasLegacyRail = [railVal respondsToSelector:@selector(boolValue)] && [railVal boolValue];
        if (hasLegacyKey) {
            KiDockHUDPreset migrated = (hasLegacyVPad || hasLegacyRail)
                ? KiDockHUDPresetDesktopGame : KiDockHUDPresetOff;
            NSMutableDictionary *mut = [dict isKindOfClass:[NSDictionary class]]
                                           ? [(NSDictionary *)dict mutableCopy]
                                           : [NSMutableDictionary dictionary];
            mut[appIdentifier] = @(migrated);
            [_defaults setObject:[mut copy] forKey:kKeyPerAppHUDPreset];
            return migrated;
        }
    }
    return self.defaultHudPreset;
}

- (void)setHudPreset:(KiDockHUDPreset)preset forApp:(NSString *)appIdentifier {
    KiDockHUDPreset clean = (preset >= KiDockHUDPresetOff && preset <= KiDockHUDPresetGamepad)
                                ? preset
                                : KiDockHUDPresetOff;
    [self setPerAppObject:@(clean) forKey:kKeyPerAppHUDPreset app:appIdentifier];
}

static NSString *hud_layout_preset_key(KiDockHUDPreset preset) {
    return [NSString stringWithFormat:@"%ld", (long)preset];
}

- (nullable NSString *)hudLayoutSerializedForApp:(nullable NSString *)appIdentifier
                                          preset:(KiDockHUDPreset)preset {
    if (preset == KiDockHUDPresetOff) return nil;
    id obj = [self perAppObjectForKey:kKeyPerAppHUDLayout app:appIdentifier];
    if ([obj isKindOfClass:[NSDictionary class]]) {
        id s = ((NSDictionary *)obj)[hud_layout_preset_key(preset)];
        return [s isKindOfClass:[NSString class]] ? (NSString *)s : nil;
    }
    return nil;
}

- (void)writeHudLayoutSerializedLocked:(nullable NSString *)serialized
                                forApp:(NSString *)appIdentifier
                                preset:(KiDockHUDPreset)preset {
    if (preset == KiDockHUDPresetOff) return;
    NSString *pk = hud_layout_preset_key(preset);
    id rootObj = [_defaults objectForKey:kKeyPerAppHUDLayout];
    NSMutableDictionary *rootMut = [rootObj isKindOfClass:[NSDictionary class]]
                                       ? [(NSDictionary *)rootObj mutableCopy]
                                       : [NSMutableDictionary dictionary];
    id appObj = rootMut[appIdentifier];
    NSMutableDictionary *appMut = [appObj isKindOfClass:[NSDictionary class]]
                                      ? [(NSDictionary *)appObj mutableCopy]
                                      : [NSMutableDictionary dictionary];
    if (serialized.length > 0u && serialized.length <= 8192u) {
        appMut[pk] = [serialized copy];
    } else {
        [appMut removeObjectForKey:pk];
    }
    if (appMut.count > 0u) rootMut[appIdentifier] = [appMut copy];
    else [rootMut removeObjectForKey:appIdentifier];
    [_defaults setObject:[rootMut copy] forKey:kKeyPerAppHUDLayout];
}

- (void)setHudLayoutSerialized:(nullable NSString *)serialized
                        forApp:(NSString *)appIdentifier
                        preset:(KiDockHUDPreset)preset {
    if (appIdentifier.length == 0u || preset == KiDockHUDPresetOff) return;
    @synchronized(self) {
        [self writeHudLayoutSerializedLocked:serialized forApp:appIdentifier preset:preset];
    }
    [self postDidChangeNotification];
}

- (void)setHudPreset:(KiDockHUDPreset)preset
    serializedLayout:(nullable NSString *)serialized
              forApp:(NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return;
    KiDockHUDPreset clean = (preset >= KiDockHUDPresetOff && preset <= KiDockHUDPresetGamepad)
                                ? preset
                                : KiDockHUDPresetOff;
    @synchronized(self) {
        id pObj = [_defaults objectForKey:kKeyPerAppHUDPreset];
        NSMutableDictionary *pMut = [pObj isKindOfClass:[NSDictionary class]]
                                        ? [(NSDictionary *)pObj mutableCopy]
                                        : [NSMutableDictionary dictionary];
        pMut[appIdentifier] = @(clean);
        [_defaults setObject:[pMut copy] forKey:kKeyPerAppHUDPreset];
        if (clean != KiDockHUDPresetOff) {
            [self writeHudLayoutSerializedLocked:serialized forApp:appIdentifier preset:clean];
        }
    }
    [self postDidChangeNotification];
}

- (void)resetCustomHudLayoutsForApp:(NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return;
    [self setPerAppObject:nil forKey:kKeyPerAppHUDLayout app:appIdentifier];
}

- (nullable NSString *)hudLayoutSerializedForApp:(nullable NSString *)appIdentifier {
    return [self hudLayoutSerializedForApp:appIdentifier preset:[self hudPresetForApp:appIdentifier]];
}

- (void)setHudLayoutSerialized:(nullable NSString *)serialized
                        forApp:(NSString *)appIdentifier {
    [self setHudLayoutSerialized:serialized
                          forApp:appIdentifier
                          preset:[self hudPresetForApp:appIdentifier]];
}

- (nullable NSString *)customLaunchArgumentsForApp:(nullable NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return nil;
    @synchronized(self) {
        id dict = [_defaults objectForKey:kKeyPerAppLaunchArgs];
        if (![dict isKindOfClass:[NSDictionary class]]) return nil;
        id val = ((NSDictionary *)dict)[appIdentifier];
        if (![val isKindOfClass:[NSString class]]) return nil;
        NSString *trimmed = [(NSString *)val stringByTrimmingCharactersInSet:
                             [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return trimmed.length > 0u ? trimmed : nil;
    }
}

- (void)setCustomLaunchArguments:(nullable NSString *)arguments
                          forApp:(NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return;
    NSString *trimmed = [arguments stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    @synchronized(self) {
        id existing = [_defaults objectForKey:kKeyPerAppLaunchArgs];
        NSMutableDictionary *mut = [existing isKindOfClass:[NSDictionary class]]
                                       ? [(NSDictionary *)existing mutableCopy]
                                       : [NSMutableDictionary dictionary];
        if (trimmed.length > 0u) {
            mut[appIdentifier] = trimmed;
        } else {
            [mut removeObjectForKey:appIdentifier];
        }
        [_defaults setObject:[mut copy] forKey:kKeyPerAppLaunchArgs];
    }
    [self postDidChangeNotification];
}

- (KiDockResolutionScale)resolutionScaleOverrideForApp:(nullable NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return KiDockResolutionScaleInherit;
    @synchronized(self) {
        id dict = [_defaults objectForKey:kKeyPerAppResolutionScale];
        if (![dict isKindOfClass:[NSDictionary class]]) return KiDockResolutionScaleInherit;
        id val = ((NSDictionary *)dict)[appIdentifier];
        if (![val respondsToSelector:@selector(integerValue)]) return KiDockResolutionScaleInherit;
        NSInteger raw = [val integerValue];
        if (raw == KiDockResolutionScale50 || raw == KiDockResolutionScale75 ||
            raw == KiDockResolutionScaleNative) {
            return (KiDockResolutionScale)raw;
        }
        return KiDockResolutionScaleInherit;
    }
}

- (void)setResolutionScaleOverride:(KiDockResolutionScale)scale
                            forApp:(NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return;
    @synchronized(self) {
        id existing = [_defaults objectForKey:kKeyPerAppResolutionScale];
        NSMutableDictionary *mut = [existing isKindOfClass:[NSDictionary class]]
                                       ? [(NSDictionary *)existing mutableCopy]
                                       : [NSMutableDictionary dictionary];
        if (scale == KiDockResolutionScale50 || scale == KiDockResolutionScale75 ||
            scale == KiDockResolutionScaleNative) {
            mut[appIdentifier] = @(scale);
        } else {
            [mut removeObjectForKey:appIdentifier];
        }
        [_defaults setObject:[mut copy] forKey:kKeyPerAppResolutionScale];
    }
    [self postDidChangeNotification];
}

- (KiDockResolutionScale)effectiveResolutionScaleForApp:(nullable NSString *)appIdentifier {
    KiDockResolutionScale ov = [self resolutionScaleOverrideForApp:appIdentifier];
    return (ov != KiDockResolutionScaleInherit) ? ov : self.resolutionScale;
}

- (KiDockFrameRateCap)preferredFPSCapForApp:(nullable NSString *)appIdentifier {
    id val = [self perAppObjectForKey:kKeyPerAppFPSCap app:appIdentifier];
    if ([val respondsToSelector:@selector(integerValue)]) {
        return (KiDockFrameRateCap)kidock_settings_normalize_fps_cap((int)[val integerValue]);
    }
    return KiDockFrameRateCapAuto;
}

- (void)setPreferredFPSCap:(KiDockFrameRateCap)fpsCap forApp:(NSString *)appIdentifier {
    int norm = kidock_settings_normalize_fps_cap((int)fpsCap);
    if (norm != KiDockFrameRateCapAuto) {
        [self setPerAppObject:@(norm) forKey:kKeyPerAppFPSCap app:appIdentifier];
    } else {
        [self setPerAppObject:nil forKey:kKeyPerAppFPSCap app:appIdentifier];
    }
}

- (KiDockFrameRateCap)effectiveFPSCapForApp:(nullable NSString *)appIdentifier
                              maxDisplayFPS:(NSInteger)maxDisplayFPS {
    KiDockFrameRateCap pref = [self preferredFPSCapForApp:appIdentifier];
    int hz = (maxDisplayFPS > 0 && maxDisplayFPS <= INT_MAX) ? (int)maxDisplayFPS : 60;
    return (KiDockFrameRateCap)kidock_settings_effective_fps_cap((int)pref, hz);
}

- (void)clearOverridesForApp:(NSString *)appIdentifier {
    if (appIdentifier.length == 0u) return;
    NSArray<NSString *> *perAppKeys = @[
        kKeyPerAppLaunchArgs, kKeyPerAppResolutionScale, kKeyPerAppFPSCap, kKeyPerAppTouchMode,
        kKeyPerAppPointerSens, kKeyPerAppScrollSens, kKeyPerAppNaturalScroll,
        kKeyPerAppTwoFingerDrag, kKeyPerAppPinchAction, kKeyPerAppVirtualPadMode,
        kKeyPerAppVirtualPadKeyset, kKeyPerAppEdgeRail, kKeyPerAppHUDPreset,
        kKeyPerAppHUDLayout
    ];
    @synchronized(self) {
        for (NSString *k in perAppKeys) {
            id dict = [_defaults objectForKey:k];
            if ([dict isKindOfClass:[NSDictionary class]]) {
                NSMutableDictionary *mut = [(NSDictionary *)dict mutableCopy];
                [mut removeObjectForKey:appIdentifier];
                [_defaults setObject:[mut copy] forKey:k];
            }
        }
    }
    [self postDidChangeNotification];
}

- (void)resetToDefaults {
    @synchronized(self) {
        [_defaults removeObjectForKey:kKeyHomeIconStyle];
        [_defaults removeObjectForKey:kKeyHideStatusBar];
        [_defaults removeObjectForKey:kKeyResolutionScale];
        [_defaults removeObjectForKey:kKeyOverlayStyle];
        [_defaults removeObjectForKey:kKeyShowPerfHUD];
        [_defaults removeObjectForKey:kKeyDefaultPointerMode];
        [_defaults removeObjectForKey:kKeyDirectTouchFallback];
        [_defaults removeObjectForKey:kKeyNaturalScroll];
        [_defaults removeObjectForKey:kKeyPointerSensitivity];
        [_defaults removeObjectForKey:kKeyScrollSensitivity];
        [_defaults removeObjectForKey:kKeyDefaultTouchMode];
        [_defaults removeObjectForKey:kKeyDefaultVirtualPadMode];
        [_defaults removeObjectForKey:kKeyDefaultVirtualPadKeyset];
        [_defaults removeObjectForKey:kKeyDefaultEdgeRail];
        [_defaults removeObjectForKey:kKeyDefaultHUDPreset];
        [_defaults removeObjectForKey:kKeyPerAppLaunchArgs];
        [_defaults removeObjectForKey:kKeyPerAppResolutionScale];
        [_defaults removeObjectForKey:kKeyPerAppFPSCap];
        [_defaults removeObjectForKey:kKeyPerAppTouchMode];
        [_defaults removeObjectForKey:kKeyPerAppPointerSens];
        [_defaults removeObjectForKey:kKeyPerAppScrollSens];
        [_defaults removeObjectForKey:kKeyPerAppNaturalScroll];
        [_defaults removeObjectForKey:kKeyPerAppTwoFingerDrag];
        [_defaults removeObjectForKey:kKeyPerAppPinchAction];
        [_defaults removeObjectForKey:kKeyPerAppVirtualPadMode];
        [_defaults removeObjectForKey:kKeyPerAppVirtualPadKeyset];
        [_defaults removeObjectForKey:kKeyPerAppEdgeRail];
        [_defaults removeObjectForKey:kKeyPerAppHUDPreset];
        [_defaults removeObjectForKey:kKeyPerAppHUDLayout];
    }
    [self postDidChangeNotification];
}

+ (nullable NSURL *)containerURLForBundleIdentifier:(NSString *)bundleIdentifier
                                   documentsRootURL:(nullable NSURL *)documentsRootURL {
    if (bundleIdentifier.length == 0u) return nil;
    NSURL *docs = documentsRootURL;
    if (!docs) {
        NSString *p = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (p.length == 0u) return nil;
        docs = [NSURL fileURLWithPath:p isDirectory:YES];
    }
    char safeIDBuf[140];
    kidock_settings_sanitize_container_id(bundleIdentifier.UTF8String, safeIDBuf, sizeof(safeIDBuf));
    NSString *safeID = [NSString stringWithUTF8String:safeIDBuf];
    if (safeID.length == 0u) return nil;
    return [[docs URLByAppendingPathComponent:@"Containers" isDirectory:YES]
            URLByAppendingPathComponent:safeID isDirectory:YES];
}

+ (BOOL)clearContainerCacheForBundleIdentifier:(NSString *)bundleIdentifier
                              documentsRootURL:(nullable NSURL *)documentsRootURL
                                bytesReclaimed:(uint64_t * _Nullable)outBytesReclaimed
                                         error:(NSError * _Nullable * _Nullable)outError {
    if (outBytesReclaimed) *outBytesReclaimed = 0u;
    if (bundleIdentifier.length == 0u) {
        if (outError) {
            *outError = [NSError errorWithDomain:kSettingsErrorDomain code:1
                                        userInfo:@{NSLocalizedDescriptionKey: @"Invalid bundle identifier for cache cleanup"}];
        }
        return NO;
    }

    NSURL *docs = documentsRootURL;
    if (!docs) {
        NSString *p = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (p.length == 0u) {
            if (outError) {
                *outError = [NSError errorWithDomain:kSettingsErrorDomain code:1
                                            userInfo:@{NSLocalizedDescriptionKey: @"Documents root unavailable for cache cleanup"}];
            }
            return NO;
        }
        docs = [NSURL fileURLWithPath:p isDirectory:YES];
    }

    char safeIDBuf[140];
    kidock_settings_sanitize_container_id(bundleIdentifier.UTF8String, safeIDBuf, sizeof(safeIDBuf));
    if (safeIDBuf[0] == '\0' || strchr(safeIDBuf, '/') != NULL ||
        strcmp(safeIDBuf, ".") == 0 || strcmp(safeIDBuf, "..") == 0) {
        if (outError) {
            *outError = [NSError errorWithDomain:kSettingsErrorDomain code:1
                                        userInfo:@{NSLocalizedDescriptionKey: @"Invalid container identifier for cache cleanup"}];
        }
        return NO;
    }

    /* Anchor strictly from documentsRootURL FD stepping every component via openat(..., O_NOFOLLOW). */
    const char *docsPath = docs.fileSystemRepresentation;
    if (!docsPath) return NO;
    int docsFD = open(docsPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (docsFD < 0) {
        if (errno == ENOENT) return YES;
        if (outError) *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }

    int containersFD = openat(docsFD, "Containers", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    close(docsFD);
    if (containersFD < 0) {
        if (errno == ENOENT) return YES; /* No containers created yet. */
        if (outError) {
            *outError = [NSError errorWithDomain:kSettingsErrorDomain code:3
                                        userInfo:@{NSLocalizedDescriptionKey: @"Refusing to traverse symlinked or non-directory Containers root"}];
        }
        return NO;
    }

    int containerFD = openat(containersFD, safeIDBuf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    close(containersFD);
    if (containerFD < 0) {
        if (errno == ENOENT) return YES; /* App container has not been created yet. */
        if (outError) {
            *outError = [NSError errorWithDomain:kSettingsErrorDomain code:2
                                        userInfo:@{NSLocalizedDescriptionKey: @"Refusing to open symlinked or non-directory app container"}];
        }
        return NO;
    }

    uint64_t reclaimed = 0u;
    const char *tmpComps[1] = { "tmp" };
    const char *cachesComps[2] = { "Library", "Caches" };
    BOOL ok = clear_anchored_subdir(containerFD, tmpComps, 1u, YES, &reclaimed, outError);
    if (ok) {
        ok = clear_anchored_subdir(containerFD, cachesComps, 2u, NO, &reclaimed, outError);
    }
    close(containerFD);

    if (ok && outBytesReclaimed) {
        *outBytesReclaimed = reclaimed;
    }
    return ok;
}

@end
