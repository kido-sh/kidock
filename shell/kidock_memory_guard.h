/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Proactive iPadOS memory-pressure and Jetsam guard combining
 * UIApplicationDidReceiveMemoryWarningNotification,
 * DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, os_proc_available_memory(), and
 * runtime memory-limit telemetry.
 */
#ifndef KIDOCK_SHELL_MEMORY_GUARD_H
#define KIDOCK_SHELL_MEMORY_GUARD_H

#import <Foundation/Foundation.h>
#include <stdbool.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(uint32_t, KiDockMemoryPressureLevel) {
    KiDockMemoryPressureNormal   = 0,
    KiDockMemoryPressureWarning  = 1,
    KiDockMemoryPressureCritical = 2,
    KiDockMemoryPressureUrgent   = 3,
};

typedef struct {
    uint64_t phys_footprint_bytes;
    uint64_t internal_bytes;
    uint64_t compressed_bytes;
    uint64_t limit_remaining_bytes;
    uint64_t jetsam_limit_bytes;
    uint64_t effective_limit_bytes;
    uint64_t effective_available_bytes;
    uint64_t os_available_bytes;
    uint64_t physical_memory_bytes;
    uint64_t max_va_address;
    uint64_t recommended_guest_budget_bytes;
    uint64_t recommended_metal_budget_bytes;
    double available_ratio;
    KiDockMemoryPressureLevel pressure_level;
    bool increased_memory_limit_active;
    bool extended_va_active;
} kidock_memory_telemetry_t;

typedef void (^KiDockMemorySheddingBlock)(KiDockMemoryPressureLevel level,
                                          kidock_memory_telemetry_t telemetry);

#ifdef __cplusplus
extern "C" {
#endif

/* Pure classification & monotonic budget helpers (deterministic and host-testable). */
KiDockMemoryPressureLevel kidock_memory_classify_pressure(uint64_t available_bytes,
                                                          uint64_t jetsam_limit_bytes);

void kidock_memory_compute_budgets(uint64_t jetsam_limit_bytes,
                                   uint64_t physical_memory_bytes,
                                   uint64_t max_va_address,
                                   bool entitlement_increased_mem,
                                   bool entitlement_extended_va,
                                   kidock_memory_telemetry_t *inout_telemetry);

void kidock_memory_resolve_headroom(uint64_t avail_bytes,
                                    uint64_t phys_footprint_bytes,
                                    bool enforce_ios_jetsam,
                                    uint64_t *out_jetsam_limit_bytes,
                                    double *out_available_ratio,
                                    KiDockMemoryPressureLevel *out_pressure_level);

/* Physical-RAM-aware headroom resolver capping effective limit below total device RAM
 * so increased-memory-limit ledgers (e.g. 8 GiB nominal on 7.28 GiB RAM) still fire
 * Warning/Critical/Urgent shedding before system-wide Jetsam terminates the process. */
void kidock_memory_resolve_effective_headroom(uint64_t avail_bytes,
                                              uint64_t phys_footprint_bytes,
                                              uint64_t physical_memory_bytes,
                                              bool enforce_ios_jetsam,
                                              uint64_t *out_jetsam_limit_bytes,
                                              uint64_t *out_effective_limit_bytes,
                                              uint64_t *out_effective_available_bytes,
                                              double *out_available_ratio,
                                              KiDockMemoryPressureLevel *out_pressure_level);

#ifdef __cplusplus
}
#endif

@interface KiDockMemoryGuard : NSObject

@property (nonatomic, assign, readonly) BOOL monitoring;
@property (nonatomic, assign, readonly) KiDockMemoryPressureLevel lastPressureLevel;
@property (nonatomic, assign, readonly) BOOL increasedMemoryLimitInferred;
@property (nonatomic, assign, readonly) BOOL extendedVAInferred;

+ (instancetype)sharedGuard;

/* Capture a live snapshot of footprint, Jetsam headroom, and capability profile. */
- (kidock_memory_telemetry_t)captureTelemetry;

/* Concise status label suitable for UI pills and diagnostics. */
- (NSString *)formattedStatusSummary;

/* Start/stop system memory warning and dispatch pressure monitoring (fully serialized). */
- (void)startMonitoring;
- (void)stopMonitoring;

/* Register/unregister cache-shedding callbacks invoked on main queue before Jetsam. */
- (NSUInteger)addSheddingObserver:(KiDockMemorySheddingBlock)block;
- (void)removeObserverWithToken:(NSUInteger)token;

/* Notify registered observers with effective = MAX(level, live pressure). */
- (void)notifyObserversForPressureLevel:(KiDockMemoryPressureLevel)level;

@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_MEMORY_GUARD_H */
