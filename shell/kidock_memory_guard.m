/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Proactive iPadOS memory-pressure and Jetsam guard implementation.
 */
#import "kidock_memory_guard.h"

#include <TargetConditionals.h>
#include <mach/mach.h>
#include <mach/task_info.h>
#include <sys/sysctl.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#include <os/proc.h>
#endif

static uint64_t const kMiB = 1024ULL * 1024ULL;
static uint64_t const kGiB = 1024ULL * 1024ULL * 1024ULL;

void kidock_memory_resolve_headroom(uint64_t avail_bytes,
                                    uint64_t phys_footprint_bytes,
                                    bool enforce_ios_jetsam,
                                    uint64_t *out_jetsam_limit_bytes,
                                    double *out_available_ratio,
                                    KiDockMemoryPressureLevel *out_pressure_level) {
    uint64_t lim = 0u;
    double ratio = 1.0;
    KiDockMemoryPressureLevel lvl = KiDockMemoryPressureNormal;

    if (avail_bytes > 0u) {
        lim = (UINT64_MAX - phys_footprint_bytes >= avail_bytes)
                  ? (phys_footprint_bytes + avail_bytes) : UINT64_MAX;
        ratio = (double)avail_bytes / (double)lim;
        lvl = kidock_memory_classify_pressure(avail_bytes, lim);
    } else if (enforce_ios_jetsam) {
        /* On iOS, os_proc_available_memory() == 0 means the process hit or exceeded its Jetsam limit. */
        lim = phys_footprint_bytes;
        ratio = 0.0;
        lvl = KiDockMemoryPressureUrgent;
    }

    if (out_jetsam_limit_bytes) *out_jetsam_limit_bytes = lim;
    if (out_available_ratio) *out_available_ratio = ratio;
    if (out_pressure_level) *out_pressure_level = lvl;
}

void kidock_memory_resolve_effective_headroom(uint64_t avail_bytes,
                                              uint64_t phys_footprint_bytes,
                                              uint64_t physical_memory_bytes,
                                              bool enforce_ios_jetsam,
                                              uint64_t *out_jetsam_limit_bytes,
                                              uint64_t *out_effective_limit_bytes,
                                              uint64_t *out_effective_available_bytes,
                                              double *out_available_ratio,
                                              KiDockMemoryPressureLevel *out_pressure_level) {
    uint64_t raw_lim = 0u;
    double ratio = 1.0;
    KiDockMemoryPressureLevel lvl = KiDockMemoryPressureNormal;
    kidock_memory_resolve_headroom(avail_bytes, phys_footprint_bytes, enforce_ios_jetsam,
                                   &raw_lim, &ratio, &lvl);

    uint64_t eff_lim = raw_lim;
    uint64_t eff_avail = avail_bytes;

    if (enforce_ios_jetsam && physical_memory_bytes > 0u) {
        /* Reserve ~22% of physical RAM for XNU kernel, compositor, and system daemons. */
        uint64_t phys_cap = (physical_memory_bytes / 100ULL) * 78ULL;
        if (phys_cap > 0u && (eff_lim == 0u || eff_lim > phys_cap)) {
            eff_lim = phys_cap;
        }
        if (eff_lim > 0u) {
            uint64_t cap_avail = (eff_lim > phys_footprint_bytes)
                                     ? (eff_lim - phys_footprint_bytes) : 0u;
            if (avail_bytes > 0u && avail_bytes < cap_avail) {
                eff_avail = avail_bytes;
            } else {
                eff_avail = cap_avail;
            }
            ratio = (double)eff_avail / (double)eff_lim;
            lvl = (eff_avail == 0u)
                      ? KiDockMemoryPressureUrgent
                      : kidock_memory_classify_pressure(eff_avail, eff_lim);
        }
    }

    if (out_jetsam_limit_bytes) *out_jetsam_limit_bytes = raw_lim;
    if (out_effective_limit_bytes) *out_effective_limit_bytes = eff_lim;
    if (out_effective_available_bytes) *out_effective_available_bytes = eff_avail;
    if (out_available_ratio) *out_available_ratio = ratio;
    if (out_pressure_level) *out_pressure_level = lvl;
}

static uint64_t read_sysctl_u64(const char *name) {
    uint64_t v = 0u;
    size_t sz = sizeof(v);
    return (sysctlbyname(name, &v, &sz, NULL, 0) == 0 && sz == sizeof(v)) ? v : 0u;
}

KiDockMemoryPressureLevel kidock_memory_classify_pressure(uint64_t available_bytes,
                                                          uint64_t jetsam_limit_bytes) {
    if (jetsam_limit_bytes == 0u) return KiDockMemoryPressureNormal;
    double ratio = (double)available_bytes / (double)jetsam_limit_bytes;
    if (available_bytes <= 128ULL * kMiB || ratio <= 0.08) return KiDockMemoryPressureUrgent;
    if (available_bytes <= 256ULL * kMiB || ratio <= 0.16) return KiDockMemoryPressureCritical;
    if (available_bytes <= 512ULL * kMiB || ratio <= 0.28) return KiDockMemoryPressureWarning;
    return KiDockMemoryPressureNormal;
}

void kidock_memory_compute_budgets(uint64_t jetsam_limit_bytes,
                                   uint64_t physical_memory_bytes,
                                   uint64_t max_va_address,
                                   bool entitlement_increased_mem,
                                   bool entitlement_extended_va,
                                   kidock_memory_telemetry_t *inout_telemetry) {
    if (!inout_telemetry) return;

    bool inferred_increased = (physical_memory_bytes >= 6ULL * kGiB &&
                               jetsam_limit_bytes > (physical_memory_bytes * 45ULL) / 100ULL);
    bool inferred_ext_va = (max_va_address > 64ULL * kGiB);

    inout_telemetry->increased_memory_limit_active = entitlement_increased_mem || inferred_increased;
    inout_telemetry->extended_va_active = entitlement_extended_va || inferred_ext_va;

    uint64_t fixed = (128ULL + 192ULL) * kMiB; /* 320 MiB host + safety margin */
    if (jetsam_limit_bytes <= fixed) {
        inout_telemetry->recommended_guest_budget_bytes = 0u;
        inout_telemetry->recommended_metal_budget_bytes = 0u;
        return;
    }

    /* Piecewise-linear monotonic split:
     * usable <= 512 MiB: 50% Metal / 50% guest
     * 512..768 MiB:      256 MiB Metal / (usable - 256 MiB) guest
     * usable > 768 MiB:  33% Metal / 67% guest
     */
    uint64_t usable = jetsam_limit_bytes - fixed;
    uint64_t metal_share = 0u;
    if (usable <= 512ULL * kMiB) {
        metal_share = usable / 2ULL;
    } else if (usable <= 768ULL * kMiB) {
        metal_share = 256ULL * kMiB;
    } else {
        metal_share = usable / 3ULL;
    }
    inout_telemetry->recommended_metal_budget_bytes = metal_share;
    inout_telemetry->recommended_guest_budget_bytes = usable - metal_share;
}

@implementation KiDockMemoryGuard {
    dispatch_queue_t _monitorSerial;
    dispatch_source_t _pressureSource;
    id _uiMemWarningObs;
    NSMutableDictionary<NSNumber *, KiDockMemorySheddingBlock> *_observers;
    NSUInteger _nextToken;
    uint64_t _monitorGen;
    BOOL _monitoring;
    KiDockMemoryPressureLevel _lastPressureLevel;
}

+ (instancetype)sharedGuard {
    static KiDockMemoryGuard *sShared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sShared = [[KiDockMemoryGuard alloc] init]; });
    return sShared;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _observers = [[NSMutableDictionary alloc] init];
    _monitorSerial = dispatch_queue_create("sh.kido.kidock.memory-guard", DISPATCH_QUEUE_SERIAL);
    return self;
}

- (BOOL)monitoring { @synchronized(self) { return _monitoring; } }
- (KiDockMemoryPressureLevel)lastPressureLevel { @synchronized(self) { return _lastPressureLevel; } }
- (BOOL)increasedMemoryLimitInferred { return [self captureTelemetry].increased_memory_limit_active ? YES : NO; }
- (BOOL)extendedVAInferred { return [self captureTelemetry].extended_va_active ? YES : NO; }

- (kidock_memory_telemetry_t)captureTelemetry {
    kidock_memory_telemetry_t t;
    memset(&t, 0, sizeof(t));

    task_vm_info_data_t info;
    memset(&info, 0, sizeof(info));
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        t.phys_footprint_bytes = (uint64_t)info.phys_footprint;
        t.internal_bytes = (uint64_t)info.internal;
        t.compressed_bytes = (uint64_t)info.compressed;
        t.limit_remaining_bytes = (uint64_t)info.limit_bytes_remaining;
        t.max_va_address = (uint64_t)info.max_address;
    }

#if TARGET_OS_IPHONE
    t.os_available_bytes = (uint64_t)os_proc_available_memory();
    uint64_t avail = t.os_available_bytes;
    bool enforce_ios = true;
#else
    t.os_available_bytes = t.limit_remaining_bytes;
    uint64_t avail = (t.os_available_bytes > 0u) ? t.os_available_bytes : t.limit_remaining_bytes;
    bool enforce_ios = false;
#endif
    t.physical_memory_bytes = read_sysctl_u64("hw.memsize");
    kidock_memory_resolve_effective_headroom(avail, t.phys_footprint_bytes, t.physical_memory_bytes,
                                             enforce_ios, &t.jetsam_limit_bytes,
                                             &t.effective_limit_bytes, &t.effective_available_bytes,
                                             &t.available_ratio, &t.pressure_level);

    uint64_t budget_lim = (t.effective_limit_bytes > 0u) ? t.effective_limit_bytes : t.jetsam_limit_bytes;
    kidock_memory_compute_budgets(budget_lim, t.physical_memory_bytes,
                                  t.max_va_address, false, false, &t);
    return t;
}

- (NSString *)formattedStatusSummary {
    kidock_memory_telemetry_t t = [self captureTelemetry];
    double fpMiB = (double)t.phys_footprint_bytes / (double)kMiB;
    uint64_t lim = (t.effective_limit_bytes > 0u) ? t.effective_limit_bytes : t.jetsam_limit_bytes;
    uint64_t avail = (t.effective_limit_bytes > 0u)
                         ? t.effective_available_bytes
                         : ((t.os_available_bytes > 0u) ? t.os_available_bytes : t.limit_remaining_bytes);
    NSString *profileMode = t.increased_memory_limit_active ? @"Extended" : @"Standard";
    if (lim == 0u) {
        return [NSString stringWithFormat:@"%.0f MiB used | %@", fpMiB, profileMode];
    }
    return [NSString stringWithFormat:@"%.0f MiB used | %.0f MiB free | %@",
            fpMiB, (double)avail / (double)kMiB, profileMode];
}

- (NSUInteger)addSheddingObserver:(KiDockMemorySheddingBlock)block {
    if (!block) return 0u;
    @synchronized(self) {
        NSUInteger tok = ++_nextToken;
        _observers[@(tok)] = [block copy];
        return tok;
    }
}

- (void)removeObserverWithToken:(NSUInteger)token {
    if (token == 0u) return;
    @synchronized(self) { [_observers removeObjectForKey:@(token)]; }
}

- (void)deliverObserversForLevel:(KiDockMemoryPressureLevel)level
                 expectedGenOpt:(uint64_t)expectedGen {
    /* OS NORMAL transitions clear tracked pressure state without promoting or
     * running shedding observers when pressure is subsiding. */
    if (level <= KiDockMemoryPressureNormal) {
        @synchronized(self) {
            if (expectedGen != 0ull && (!_monitoring || _monitorGen != expectedGen)) return;
            _lastPressureLevel = KiDockMemoryPressureNormal;
        }
        return;
    }

    kidock_memory_telemetry_t snap = [self captureTelemetry];
    KiDockMemoryPressureLevel effective = (snap.pressure_level > level) ? snap.pressure_level : level;
    snap.pressure_level = effective;

    NSArray<KiDockMemorySheddingBlock> *blocks = nil;
    @synchronized(self) {
        if (expectedGen != 0ull && (!_monitoring || _monitorGen != expectedGen)) return;
        _lastPressureLevel = effective;
        blocks = [_observers.allValues copy];
    }
    for (KiDockMemorySheddingBlock cb in blocks) {
        cb(effective, snap);
    }
}

- (void)notifyObserversForPressureLevel:(KiDockMemoryPressureLevel)level {
    if ([NSThread isMainThread]) {
        [self deliverObserversForLevel:level expectedGenOpt:0ull];
    } else {
        __weak KiDockMemoryGuard *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf deliverObserversForLevel:level expectedGenOpt:0ull];
        });
    }
}

- (void)startMonitoring {
    @synchronized(self) {
        if (_monitoring) return;
        _monitoring = YES;
        uint64_t gen = ++_monitorGen;

        __weak KiDockMemoryGuard *weakSelf = self;
        dispatch_source_t src = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
            DISPATCH_MEMORYPRESSURE_NORMAL | DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL,
            _monitorSerial);
        if (src) {
            dispatch_source_set_event_handler(src, ^{
                KiDockMemoryGuard *ss = weakSelf;
                if (!ss) return;
                unsigned long data = dispatch_source_get_data(src);
                KiDockMemoryPressureLevel lvl = KiDockMemoryPressureNormal;
                if ((data & DISPATCH_MEMORYPRESSURE_CRITICAL) != 0ul) lvl = KiDockMemoryPressureCritical;
                else if ((data & DISPATCH_MEMORYPRESSURE_WARN) != 0ul) lvl = KiDockMemoryPressureWarning;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [ss deliverObserversForLevel:lvl expectedGenOpt:gen];
                });
            });
            dispatch_resume(src);
            _pressureSource = src;
        }

#if TARGET_OS_IPHONE
        _uiMemWarningObs = [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
            (void)note;
            [weakSelf deliverObserversForLevel:KiDockMemoryPressureUrgent expectedGenOpt:gen];
        }];
#endif
    }
}

- (void)stopMonitoring {
    dispatch_source_t src = nil;
    id obs = nil;
    @synchronized(self) {
        if (!_monitoring) return;
        _monitoring = NO;
        _monitorGen++;
        src = _pressureSource;
        _pressureSource = nil;
        obs = _uiMemWarningObs;
        _uiMemWarningObs = nil;
    }
    if (src) dispatch_source_cancel(src);
    if (obs) [[NSNotificationCenter defaultCenter] removeObserver:obs];
}

- (void)dealloc { [self stopMonitoring]; }

@end
