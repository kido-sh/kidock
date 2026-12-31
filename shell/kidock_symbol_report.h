/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Privacy-first, zero-telemetry missing-symbol parser, bounded session dlsym
 * miss ring, strict path/UUID sanitizer, Markdown and GitHub issue URL builder,
 * and verbatim preview sheet.
 */
#ifndef KIDOCK_SHELL_SYMBOL_REPORT_H
#define KIDOCK_SHELL_SYMBOL_REPORT_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>
#include <stdbool.h>
#include <stddef.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define KIDOCK_SYMBOL_MISS_RING_CAP 32u

/* Begin a new monotonic guest launch/session scope, clearing prior misses. Returns session ID >= 1. */
uint64_t kidock_symbol_miss_ring_begin_session(void);

/* Reset the bounded 32-entry session dlsym/dlopen miss ring (starts a fresh session scope). */
void kidock_symbol_miss_ring_reset(void);

/*
 * Return true iff library_hint identifies an actionable dlsym target:
 *   - Darwin pseudo-handles (RTLD_DEFAULT, RTLD_NEXT, RTLD_MAIN_ONLY, RTLD_SELF),
 *   - macOS system libraries (/System/Library/..., /usr/lib/...), or
 *   - KiDock shims (@rpath/libKido*.dylib, @rpath/libswiftAppKit.dylib, or bundle Frameworks/).
 * Guest app-bundled libraries (<app-library>) return false.
 */
bool kidock_symbol_report_is_actionable_dlsym_library(const char * _Nullable library_hint);

/*
 * Record a sanitized missing symbol or library into the bounded 32-entry ring only if
 * session_id matches the currently active session (prevents cross-guest pollution).
 * dlsym misses against guest app-bundled libraries (<app-library>) are filtered out;
 * all dlopen failures are always recorded regardless of library path.
 */
void kidock_symbol_miss_ring_record_for_session(uint64_t session_id,
                                                const char * _Nullable library_hint,
                                                const char * _Nullable symbol_name,
                                                const char * _Nullable source);

/* Convenience wrapper recording into the current active session scope. */
void kidock_symbol_miss_ring_record(const char * _Nullable library_hint,
                                    const char * _Nullable symbol_name,
                                    const char * _Nullable source);

/* Current number of deduplicated entries in the active session ring (0..32). */
size_t kidock_symbol_miss_ring_count(void);

/* Number of entries recorded for the specific session_id (0 if session_id is stale or 0). */
size_t kidock_symbol_miss_ring_count_for_session(uint64_t session_id);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_BEGIN

@interface KiDockSymbolReportEntry : NSObject
@property (nonatomic, copy, readonly) NSString *library;
@property (nonatomic, copy, readonly) NSString *symbol;
@property (nonatomic, copy, readonly) NSString *source;

- (instancetype)initWithLibrary:(NSString *)library
                         symbol:(NSString *)symbol
                         source:(NSString *)source NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface KiDockSymbolReport : NSObject
@property (nonatomic, copy, readonly) NSArray<KiDockSymbolReportEntry *> *entries;
@property (nonatomic, copy, readonly) NSString *appVersion;
@property (nonatomic, copy, readonly) NSString *buildProfile;
@property (nonatomic, copy, readonly) NSString *osVersion;
@property (nonatomic, copy, readonly) NSString *markdownReport;
/* Clean, payload-free GitHub issue template URL (zero symbol or device data in query params). */
@property (nonatomic, strong, readonly) NSURL *gitHubIssueURL;

/* Sanitize a raw library path down to RTLD_*, @rpath/libKido*.dylib, /System/Library/..., /usr/lib/..., or <app-library>. */
+ (NSString *)sanitizeLibraryPath:(nullable NSString *)rawPath;

/* Return YES iff rawPath identifies an actionable dlsym target (pseudo-handle, system lib, or KiDock shim). */
+ (BOOL)isActionableDlsymLibrary:(nullable NSString *)rawPath;

/* Sanitize a symbol name, removing paths, UUIDs, control chars, and Markdown delimiters. */
+ (NSString *)sanitizeSymbolName:(nullable NSString *)rawSymbol;

/* Scrub any residual /var/mobile, /private/var, /Users, /Volumes paths and UUIDs from text. */
+ (NSString *)redactSensitiveText:(nullable NSString *)rawText;

/* Parse deduplicated sanitized {library, symbol} pairs from a dyld4 dlerror() string. */
+ (NSArray<KiDockSymbolReportEntry *> *)parseEntriesFromDLErrorString:(nullable NSString *)dlerrorString;

/* Snapshot the current bounded 32-entry session miss ring as immutable sanitized entries. */
+ (NSArray<KiDockSymbolReportEntry *> *)sessionMissSnapshot;

/* Snapshot miss ring entries strictly for sessionID (returns @[] if sessionID == 0 or stale). */
+ (NSArray<KiDockSymbolReportEntry *> *)sessionMissSnapshotForSession:(uint64_t)sessionID;

/* Build a complete sanitized report from an optional dlerror() string plus optional session misses. */
+ (instancetype)reportFromDLErrorString:(nullable NSString *)dlerrorString
                          sessionMisses:(nullable NSArray<KiDockSymbolReportEntry *> *)sessionMisses
                             appVersion:(nullable NSString *)appVersion
                           buildProfile:(nullable NSString *)buildProfile
                              osVersion:(nullable NSString *)osVersion;

/* Convenience builder reading host bundle version, active build profile, OS version, and scoped ring. */
+ (instancetype)reportForCurrentEnvironmentWithDLErrorString:(nullable NSString *)dlerrorString
                                                   sessionID:(uint64_t)sessionID;

+ (instancetype)reportForCurrentEnvironmentWithDLErrorString:(nullable NSString *)dlerrorString
                                          includeSessionRing:(BOOL)includeSessionRing;
@end

#if TARGET_OS_IPHONE
@interface KiDockSymbolReportViewController : UIViewController
@property (nonatomic, strong, readonly) KiDockSymbolReport *report;
@property (nonatomic, copy, nullable) dispatch_block_t onDidDismiss;

- (instancetype)initWithReport:(KiDockSymbolReport *)report NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

+ (UINavigationController *)wrappedModalWithReport:(KiDockSymbolReport *)report
                                      onDidDismiss:(nullable dispatch_block_t)onDidDismiss;
@end
#endif

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_SYMBOL_REPORT_H */
