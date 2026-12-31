/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Centralized compile-time build profile configuration for KiDock.
 * Controls capability gating across appstore, sideload (default), and dev-jit
 * targets without scattering ad-hoc preprocessor checks across subsystems.
 */
#ifndef KIDOCK_CORE_BUILD_CONFIG_H
#define KIDOCK_CORE_BUILD_CONFIG_H

#include <stdbool.h>
#include <stdint.h>

/* Supported compile-time KiDock distribution profiles. */
#define KIDOCK_PROFILE_APPSTORE   1
#define KIDOCK_PROFILE_SIDELOAD   2
#define KIDOCK_PROFILE_DEV_JIT    3
#define KIDOCK_PROFILE_TROLLSTORE 4

#ifndef KIDOCK_BUILD_PROFILE
#define KIDOCK_BUILD_PROFILE KIDOCK_PROFILE_SIDELOAD
#endif

#if KIDOCK_BUILD_PROFILE == KIDOCK_PROFILE_APPSTORE
#define KIDOCK_PROFILE_NAME             "appstore"
#define KIDOCK_ENABLE_EXTERNAL_IMPORTER 0
#define KIDOCK_ENABLE_RUNTIME_GOT_PATCH 0
#define KIDOCK_ENABLE_JIT_AUTODETECT    0
#elif KIDOCK_BUILD_PROFILE == KIDOCK_PROFILE_SIDELOAD
#define KIDOCK_PROFILE_NAME             "sideload"
#define KIDOCK_ENABLE_EXTERNAL_IMPORTER 1
#define KIDOCK_ENABLE_RUNTIME_GOT_PATCH 1
#define KIDOCK_ENABLE_JIT_AUTODETECT    1
#elif KIDOCK_BUILD_PROFILE == KIDOCK_PROFILE_DEV_JIT
#define KIDOCK_PROFILE_NAME             "dev-jit"
#define KIDOCK_ENABLE_EXTERNAL_IMPORTER 1
#define KIDOCK_ENABLE_RUNTIME_GOT_PATCH 1
#define KIDOCK_ENABLE_JIT_AUTODETECT    1
#elif KIDOCK_BUILD_PROFILE == KIDOCK_PROFILE_TROLLSTORE
#define KIDOCK_PROFILE_NAME             "trollstore"
#define KIDOCK_ENABLE_EXTERNAL_IMPORTER 1
#define KIDOCK_ENABLE_RUNTIME_GOT_PATCH 1
#define KIDOCK_ENABLE_JIT_AUTODETECT    1
#else
#error "Invalid KIDOCK_BUILD_PROFILE; expected KIDOCK_PROFILE_APPSTORE (1), KIDOCK_PROFILE_SIDELOAD (2), KIDOCK_PROFILE_DEV_JIT (3), or KIDOCK_PROFILE_TROLLSTORE (4)"
#endif

/* XNU CS_DEBUGGED flag bit returned by csops(CS_OPS_STATUS). */
#ifndef KIDOCK_CS_FLAG_DEBUGGED
#define KIDOCK_CS_FLAG_DEBUGGED 0x10000000u
#endif

/* Runtime JIT probe state shared across shell and host runtime. */
typedef enum {
    KIDOCK_JIT_STATUS_DISABLED_BY_PROFILE = 0,
    KIDOCK_JIT_STATUS_INACTIVE = 1,
    KIDOCK_JIT_STATUS_ACTIVE = 2,
    KIDOCK_JIT_STATUS_ACTIVE_PENDING_RESTART = 3,
} kidock_jit_status_t;

typedef struct {
    bool native_jit_active;
    kidock_jit_status_t status;
    bool status_changed;
} kidock_jit_transition_t;

static inline const char *kidock_profile_name_for(int profile) {
    switch (profile) {
        case KIDOCK_PROFILE_APPSTORE:   return "appstore";
        case KIDOCK_PROFILE_SIDELOAD:   return "sideload";
        case KIDOCK_PROFILE_DEV_JIT:    return "dev-jit";
        case KIDOCK_PROFILE_TROLLSTORE: return "trollstore";
        default:                        return "unknown";
    }
}

static inline bool kidock_profile_enables_external_importer(int profile) {
    return (profile == KIDOCK_PROFILE_SIDELOAD) ||
           (profile == KIDOCK_PROFILE_DEV_JIT) ||
           (profile == KIDOCK_PROFILE_TROLLSTORE);
}

static inline bool kidock_profile_enables_runtime_got_patch(int profile) {
    return (profile == KIDOCK_PROFILE_SIDELOAD) ||
           (profile == KIDOCK_PROFILE_DEV_JIT) ||
           (profile == KIDOCK_PROFILE_TROLLSTORE);
}

static inline bool kidock_profile_enables_jit_autodetect(int profile) {
    return (profile == KIDOCK_PROFILE_SIDELOAD) ||
           (profile == KIDOCK_PROFILE_DEV_JIT) ||
           (profile == KIDOCK_PROFILE_TROLLSTORE);
}

/*
 * Native JIT auto-detection on iPadOS 26+ TXM/SPTM devices requires an explicit
 * region-prepare handshake; keep sideload and trollstore on Zero-JIT on iPadOS 26+
 * so Mono/Unity guests do not regress when attached via Xcode/LLDB/StikDebug,
 * while preserving native JIT auto-detect on iPadOS 16.0-18.x and dev-jit builds.
 */
static inline bool kidock_profile_allows_native_jit_on_ios_major(int profile, int ios_major) {
    if (!kidock_profile_enables_jit_autodetect(profile)) {
        return false;
    }
    if (profile == KIDOCK_PROFILE_DEV_JIT) {
        return true;
    }
    return (ios_major > 0) && (ios_major < 26);
}

static inline bool kidock_profile_should_use_native_jit(int profile, uint32_t cs_flags) {
    return kidock_profile_enables_jit_autodetect(profile) &&
           ((cs_flags & KIDOCK_CS_FLAG_DEBUGGED) != 0u);
}

/*
 * Evaluate a dynamic CS_DEBUGGED JIT re-probe for a given host iOS major version
 * without mutating native JIT mode while a guest session is actively running.
 */
static inline kidock_jit_transition_t kidock_eval_jit_reprobe_for_os(
    int profile,
    int ios_major,
    bool cs_ok,
    uint32_t cs_flags,
    bool guest_session_active,
    bool prev_native_jit_active,
    kidock_jit_status_t prev_status) {
    kidock_jit_transition_t out;
    out.native_jit_active = prev_native_jit_active;
    if (!kidock_profile_allows_native_jit_on_ios_major(profile, ios_major)) {
        out.native_jit_active = false;
        out.status = KIDOCK_JIT_STATUS_DISABLED_BY_PROFILE;
    } else {
        bool debugged = cs_ok && ((cs_flags & KIDOCK_CS_FLAG_DEBUGGED) != 0u);
        if (!guest_session_active) {
            out.native_jit_active = debugged;
            out.status = debugged ? KIDOCK_JIT_STATUS_ACTIVE : KIDOCK_JIT_STATUS_INACTIVE;
        } else if (prev_native_jit_active) {
            out.native_jit_active = true;
            out.status = KIDOCK_JIT_STATUS_ACTIVE;
        } else if (debugged) {
            out.native_jit_active = false;
            out.status = KIDOCK_JIT_STATUS_ACTIVE_PENDING_RESTART;
        } else {
            out.native_jit_active = false;
            out.status = KIDOCK_JIT_STATUS_INACTIVE;
        }
    }
    out.status_changed = (out.status != prev_status);
    return out;
}

static inline kidock_jit_transition_t kidock_eval_jit_reprobe(
    int profile,
    bool cs_ok,
    uint32_t cs_flags,
    bool guest_session_active,
    bool prev_native_jit_active,
    kidock_jit_status_t prev_status) {
    return kidock_eval_jit_reprobe_for_os(profile, 18, cs_ok, cs_flags,
                                          guest_session_active, prev_native_jit_active,
                                          prev_status);
}

/*
 * Returns true iff this build enables runtime JIT auto-detection AND the
 * current process has CS_DEBUGGED set. Otherwise returns false so runtimes
 * fall back automatically to Zero-JIT interpreter execution.
 */
static inline bool kidock_build_should_use_native_jit(uint32_t cs_flags) {
#if KIDOCK_ENABLE_JIT_AUTODETECT
    return (cs_flags & KIDOCK_CS_FLAG_DEBUGGED) != 0u;
#else
    (void)cs_flags;
    return false;
#endif
}

#endif /* KIDOCK_CORE_BUILD_CONFIG_H */
