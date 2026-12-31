/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Zero-telemetry missing-symbol parser, strict path/UUID redactor, bounded
 * 32-entry session miss ring, Markdown/GitHub URL builder, and modal sheet.
 */
#import "kidock_symbol_report.h"
#import "kidock_build_config.h"

#include <ctype.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static NSString *const kKiDockRedactedLibrary = @"<app-library>";
static NSString *const kKiDockGitHubNewIssueBase = @"https://github.com/kido-sh/kidock/issues/new";
static NSString *const kKiDockIssueTemplateName = @"missing-symbols.yml";

/* --- Bounded 32-Entry Session Miss Ring --- */

typedef struct {
    char library[256];
    char symbol[200];
    char source[24];
} kidock_miss_slot_t;

static pthread_mutex_t g_miss_ring_lock = PTHREAD_MUTEX_INITIALIZER;
static kidock_miss_slot_t g_miss_ring[KIDOCK_SYMBOL_MISS_RING_CAP];
static size_t g_miss_ring_count = 0u;
static size_t g_miss_ring_write_idx = 0u;
static uint64_t g_miss_ring_session_id = 1ULL;

static bool is_hex_ch(char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

static bool matches_uuid_at(const char *s, size_t len) {
    /* 8-4-4-4-12 canonical UUID */
    if (len < 36u) return false;
    for (size_t i = 0u; i < 36u; i++) {
        if (i == 8u || i == 13u || i == 18u || i == 23u) {
            if (s[i] != '-') return false;
        } else if (!is_hex_ch(s[i])) {
            return false;
        }
    }
    return true;
}

static bool is_safe_path_token_char(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ||
           (c >= 'a' && c <= 'z') ||
           (c >= '0' && c <= '9') ||
           c == '.' || c == '_' || c == '-' || c == '+' || c == '/' || c == '@';
}

static bool is_safe_basename_char(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ||
           (c >= 'a' && c <= 'z') ||
           (c >= '0' && c <= '9') ||
           c == '.' || c == '_' || c == '-' || c == '+';
}

static void sanitize_library_c(const char *raw, char *out, size_t out_cap) {
    if (!out || out_cap == 0u) return;
    out[0] = '\0';
    if (!raw || raw[0] == '\0') {
        snprintf(out, out_cap, "%s", "<app-library>");
        return;
    }

    const char *p = raw;
    while (*p && isspace((unsigned char)*p)) p++;

    /* Strip leading '<UUID>' or '<no uuid>' token emitted by dyld4. */
    if (*p == '<') {
        const char *gt = strchr(p, '>');
        if (gt) {
            p = gt + 1;
            while (*p && isspace((unsigned char)*p)) p++;
        }
    }

    /* Strip optional leading quote. */
    if (*p == '\'' || *p == '"') p++;

    /* Copy up to first whitespace, quote, newline, or parenthetical suffix. */
    char clean[512];
    size_t clen = 0u;
    while (*p && clen + 1u < sizeof(clean)) {
        unsigned char ch = (unsigned char)*p;
        if (ch == '\r' || ch == '\n' || ch == '\'' || ch == '"' || ch == '(' || ch == ',' || ch == ';') {
            break;
        }
        if (isspace(ch)) break;
        clean[clen++] = (char)ch;
        p++;
    }
    clean[clen] = '\0';
    if (clen == 0u) {
        snprintf(out, out_cap, "%s", "<app-library>");
        return;
    }

    /* Preserve canonical Darwin dlsym() pseudo-handle labels verbatim. */
    if (strcmp(clean, "RTLD_DEFAULT") == 0 ||
        strcmp(clean, "RTLD_NEXT") == 0 ||
        strcmp(clean, "RTLD_MAIN_ONLY") == 0 ||
        strcmp(clean, "RTLD_SELF") == 0) {
        snprintf(out, out_cap, "%s", clean);
        return;
    }

    /* Extract basename for KiDock shim normalization. */
    const char *slash = strrchr(clean, '/');
    const char *base = slash ? (slash + 1) : clean;
    size_t blen = strlen(base);
    bool base_safe = (blen > 0u && blen < 128u);
    for (size_t i = 0u; base_safe && i < blen; i++) {
        if (!is_safe_basename_char((unsigned char)base[i])) base_safe = false;
    }

    if (base_safe &&
        ((strncmp(base, "libKido", 7u) == 0 && blen > 6u && strcmp(base + blen - 6u, ".dylib") == 0) ||
         strcmp(base, "libswiftAppKit.dylib") == 0)) {
        snprintf(out, out_cap, "@rpath/%s", base);
        return;
    }

    /* Reject any path containing UUIDs, traversal, or sensitive local prefixes. */
    bool has_uuid = false;
    for (size_t i = 0u; i + 36u <= clen; i++) {
        if (matches_uuid_at(clean + i, clen - i)) {
            has_uuid = true;
            break;
        }
    }
    bool has_bad_chars = false;
    for (size_t i = 0u; i < clen; i++) {
        if (!is_safe_path_token_char((unsigned char)clean[i])) {
            has_bad_chars = true;
            break;
        }
    }
    if (!has_uuid && !has_bad_chars && strstr(clean, "..") == NULL &&
        strstr(clean, "/var/") == NULL && strstr(clean, "/private/") == NULL &&
        strstr(clean, "/Users/") == NULL && strstr(clean, "/Volumes/") == NULL) {
        if (strncmp(clean, "/System/Library/", 16u) == 0 ||
            strncmp(clean, "/usr/lib/", 9u) == 0) {
            snprintf(out, out_cap, "%s", clean);
            return;
        }
    }

    snprintf(out, out_cap, "%s", "<app-library>");
}

static void sanitize_symbol_c(const char *raw, char *out, size_t out_cap) {
    if (!out || out_cap == 0u) return;
    out[0] = '\0';
    if (!raw || raw[0] == '\0') {
        snprintf(out, out_cap, "%s", "(unknown)");
        return;
    }

    const char *p = raw;
    while (*p && isspace((unsigned char)*p)) p++;

    /* Reject any filesystem path or slash-bearing string passed as a symbol name. */
    if (strchr(p, '/') != NULL ||
        strstr(p, "/var/mobile") != NULL || strstr(p, "/private/var") != NULL ||
        strstr(p, "/var/containers") != NULL || strstr(p, "/var/folders") != NULL ||
        strstr(p, "/Users/") != NULL || strstr(p, "/Volumes/") != NULL) {
        snprintf(out, out_cap, "%s", "(redacted)");
        return;
    }

    size_t max_len = (out_cap - 1u < 192u) ? (out_cap - 1u) : 192u;
    size_t wp = 0u;
    while (*p && wp < max_len) {
        size_t rem = strlen(p);
        if (rem >= 36u && matches_uuid_at(p, rem)) {
            static const char repl[] = "<uuid>";
            size_t rlen = sizeof(repl) - 1u;
            if (wp + rlen <= max_len) {
                memcpy(out + wp, repl, rlen);
                wp += rlen;
            }
            p += 36u;
            continue;
        }
        unsigned char ch = (unsigned char)*p++;
        if (ch == '\r' || ch == '\n') break;
        if (ch < 0x20u || ch > 0x7Eu) continue;
        if (ch == '`' || ch == '|') continue;
        out[wp++] = (char)ch;
    }
    while (wp > 0u && (isspace((unsigned char)out[wp - 1u]) ||
                       out[wp - 1u] == ',' || out[wp - 1u] == ';')) {
        wp--;
    }
    out[wp] = '\0';
    if (wp == 0u) {
        snprintf(out, out_cap, "%s", "(unknown)");
    }
}

uint64_t kidock_symbol_miss_ring_begin_session(void) {
    pthread_mutex_lock(&g_miss_ring_lock);
    g_miss_ring_session_id++;
    if (g_miss_ring_session_id == 0ULL) g_miss_ring_session_id = 1ULL;
    memset(g_miss_ring, 0, sizeof(g_miss_ring));
    g_miss_ring_count = 0u;
    g_miss_ring_write_idx = 0u;
    uint64_t sid = g_miss_ring_session_id;
    pthread_mutex_unlock(&g_miss_ring_lock);
    return sid;
}

void kidock_symbol_miss_ring_reset(void) {
    (void)kidock_symbol_miss_ring_begin_session();
}

bool kidock_symbol_report_is_actionable_dlsym_library(const char * _Nullable library_hint) {
    char sanitized[256];
    sanitize_library_c(library_hint, sanitized, sizeof(sanitized));
    return strcmp(sanitized, "<app-library>") != 0;
}

void kidock_symbol_miss_ring_record_for_session(uint64_t session_id,
                                                const char * _Nullable library_hint,
                                                const char * _Nullable symbol_name,
                                                const char * _Nullable source) {
    if (session_id == 0ULL) return;
    const char *eff_src = (source && source[0] != '\0') ? source : "dlsym";
    char lib[256];
    sanitize_library_c(library_hint, lib, sizeof(lib));
    if (strcmp(eff_src, "dlsym") == 0 && strcmp(lib, "<app-library>") == 0) {
        return;
    }
    char sym[200];
    char src[24];
    sanitize_symbol_c(symbol_name, sym, sizeof(sym));
    snprintf(src, sizeof(src), "%s", eff_src);

    pthread_mutex_lock(&g_miss_ring_lock);
    if (session_id != g_miss_ring_session_id) {
        pthread_mutex_unlock(&g_miss_ring_lock);
        return;
    }
    for (size_t i = 0u; i < g_miss_ring_count; i++) {
        if (strcmp(g_miss_ring[i].library, lib) == 0 &&
            strcmp(g_miss_ring[i].symbol, sym) == 0) {
            pthread_mutex_unlock(&g_miss_ring_lock);
            return;
        }
    }
    size_t idx = (g_miss_ring_count < KIDOCK_SYMBOL_MISS_RING_CAP)
                     ? g_miss_ring_count++
                     : (g_miss_ring_write_idx % KIDOCK_SYMBOL_MISS_RING_CAP);
    g_miss_ring_write_idx = (idx + 1u) % KIDOCK_SYMBOL_MISS_RING_CAP;
    snprintf(g_miss_ring[idx].library, sizeof(g_miss_ring[idx].library), "%s", lib);
    snprintf(g_miss_ring[idx].symbol, sizeof(g_miss_ring[idx].symbol), "%s", sym);
    snprintf(g_miss_ring[idx].source, sizeof(g_miss_ring[idx].source), "%s", src);
    pthread_mutex_unlock(&g_miss_ring_lock);
}

void kidock_symbol_miss_ring_record(const char * _Nullable library_hint,
                                    const char * _Nullable symbol_name,
                                    const char * _Nullable source) {
    pthread_mutex_lock(&g_miss_ring_lock);
    uint64_t sid = g_miss_ring_session_id;
    pthread_mutex_unlock(&g_miss_ring_lock);
    kidock_symbol_miss_ring_record_for_session(sid, library_hint, symbol_name, source);
}

size_t kidock_symbol_miss_ring_count(void) {
    pthread_mutex_lock(&g_miss_ring_lock);
    size_t c = g_miss_ring_count;
    pthread_mutex_unlock(&g_miss_ring_lock);
    return c;
}

size_t kidock_symbol_miss_ring_count_for_session(uint64_t session_id) {
    if (session_id == 0ULL) return 0u;
    pthread_mutex_lock(&g_miss_ring_lock);
    size_t c = (session_id == g_miss_ring_session_id) ? g_miss_ring_count : 0u;
    pthread_mutex_unlock(&g_miss_ring_lock);
    return c;
}

/* --- KiDockSymbolReportEntry --- */

@implementation KiDockSymbolReportEntry

- (instancetype)initWithLibrary:(NSString *)library
                         symbol:(NSString *)symbol
                         source:(NSString *)source {
    self = [super init];
    if (!self) return nil;
    _library = [library copy] ?: kKiDockRedactedLibrary;
    _symbol = [symbol copy] ?: @"(unknown)";
    _source = [source copy] ?: @"dlopen";
    return self;
}

@end

/* --- KiDockSymbolReport --- */

@implementation KiDockSymbolReport

+ (NSString *)sanitizeLibraryPath:(nullable NSString *)rawPath {
    char buf[256];
    sanitize_library_c(rawPath.UTF8String, buf, sizeof(buf));
    return [NSString stringWithUTF8String:buf] ?: kKiDockRedactedLibrary;
}

+ (BOOL)isActionableDlsymLibrary:(nullable NSString *)rawPath {
    return kidock_symbol_report_is_actionable_dlsym_library(rawPath.UTF8String) ? YES : NO;
}

+ (NSString *)sanitizeSymbolName:(nullable NSString *)rawSymbol {
    char buf[200];
    sanitize_symbol_c(rawSymbol.UTF8String, buf, sizeof(buf));
    return [NSString stringWithUTF8String:buf] ?: @"(unknown)";
}

+ (NSString *)redactSensitiveText:(nullable NSString *)rawText {
    if (rawText.length == 0u) return @"";
    NSMutableString *s = [rawText mutableCopy];

    static NSRegularExpression *sUuidRe = nil;
    static NSRegularExpression *sPathRe = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sUuidRe = [NSRegularExpression regularExpressionWithPattern:
                   @"<?[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}>?"
                                                            options:0
                                                              error:nil];
        sPathRe = [NSRegularExpression regularExpressionWithPattern:
                   @"(?:/private/var|/var/mobile|/var/containers|/var/folders|/Users|/Volumes)/[^\\r\\n'\"()\\[\\],;`|]*"
                                                            options:0
                                                              error:nil];
    });
    if (sPathRe) {
        [sPathRe replaceMatchesInString:s options:0 range:NSMakeRange(0u, s.length) withTemplate:@"<redacted-path>"];
    }
    if (sUuidRe) {
        [sUuidRe replaceMatchesInString:s options:0 range:NSMakeRange(0u, s.length) withTemplate:@"<uuid>"];
    }
    return [s copy];
}

+ (NSArray<KiDockSymbolReportEntry *> *)parseEntriesFromDLErrorString:(nullable NSString *)dlerrorString {
    if (dlerrorString.length == 0u) return @[];

    NSMutableArray<KiDockSymbolReportEntry *> *entries = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    void (^appendEntry)(NSString *, NSString *, NSString *) = ^(NSString *rawLib, NSString *rawSym, NSString *src) {
        NSString *lib = [self sanitizeLibraryPath:rawLib];
        NSString *sym = [self sanitizeSymbolName:rawSym];
        NSString *key = [NSString stringWithFormat:@"%@\t%@", lib, sym];
        if ([seen containsObject:key]) return;
        [seen addObject:key];
        [entries addObject:[[KiDockSymbolReportEntry alloc] initWithLibrary:lib symbol:sym source:src]];
    };

    NSArray<NSString *> *lines = [dlerrorString componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSString *pendingSymbol = nil;

    for (NSString *rawLine in lines) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (line.length == 0u) continue;

        NSRange symRange = [line rangeOfString:@"Symbol not found:"];
        if (symRange.location != NSNotFound) {
            if (pendingSymbol.length > 0u) {
                appendEntry(nil, pendingSymbol, @"dlopen");
                pendingSymbol = nil;
            }
            NSString *after = [[line substringFromIndex:NSMaxRange(symRange)]
                               stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            /* Trim optional trailing " Referenced from:" on single-line formats. */
            NSRange refR = [after rangeOfString:@"Referenced from:"];
            if (refR.location != NSNotFound) {
                after = [[after substringToIndex:refR.location]
                         stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            }
            if (after.length > 0u) pendingSymbol = after;
            continue;
        }

        NSRange expRange = [line rangeOfString:@"Expected in:"];
        if (expRange.location != NSNotFound) {
            NSString *after = [[line substringFromIndex:NSMaxRange(expRange)]
                               stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (pendingSymbol.length > 0u) {
                appendEntry(after, pendingSymbol, @"dlopen");
                pendingSymbol = nil;
            }
            continue;
        }

        NSRange libRange = [line rangeOfString:@"Library not loaded:"];
        if (libRange.location != NSNotFound) {
            if (pendingSymbol.length > 0u) {
                appendEntry(nil, pendingSymbol, @"dlopen");
                pendingSymbol = nil;
            }
            NSString *after = [[line substringFromIndex:NSMaxRange(libRange)]
                               stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            NSRange refR = [after rangeOfString:@"Referenced from:"];
            if (refR.location != NSNotFound) {
                after = [[after substringToIndex:refR.location]
                         stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            }
            appendEntry(after, @"(library not loaded)", @"dlopen");
            continue;
        }

        /* dyld4 flat-namespace diagnostic: symbol not found in flat namespace '_foo' */
        NSRange flatRange = [line rangeOfString:@"symbol not found in flat namespace"
                                        options:NSCaseInsensitiveSearch];
        if (flatRange.location != NSNotFound) {
            if (pendingSymbol.length > 0u) {
                appendEntry(nil, pendingSymbol, @"dlopen");
                pendingSymbol = nil;
            }
            NSString *after = [[line substringFromIndex:NSMaxRange(flatRange)]
                               stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if ([after hasPrefix:@":"]) {
                after = [[after substringFromIndex:1u]
                         stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            }
            NSString *sym = nil;
            if ([after hasPrefix:@"'"] || [after hasPrefix:@"\""]) {
                NSString *quote = [after substringToIndex:1u];
                NSString *rest = [after substringFromIndex:1u];
                NSRange endQ = [rest rangeOfString:quote];
                sym = (endQ.location != NSNotFound) ? [rest substringToIndex:endQ.location] : rest;
            } else {
                NSRange sp = [after rangeOfCharacterFromSet:[NSCharacterSet whitespaceCharacterSet]];
                sym = (sp.location != NSNotFound) ? [after substringToIndex:sp.location] : after;
            }
            if (sym.length > 0u) {
                pendingSymbol = sym;
            }
            continue;
        }

        /* Fallback: dlsym(<handle>, <symbol>): symbol not found */
        NSRange dlsymStart = [line rangeOfString:@"dlsym("];
        if (dlsymStart.location != NSNotFound &&
            [line rangeOfString:@"symbol not found" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            NSString *tail = [line substringFromIndex:NSMaxRange(dlsymStart)];
            NSRange closeParen = [tail rangeOfString:@")"];
            if (closeParen.location != NSNotFound) {
                NSString *inside = [tail substringToIndex:closeParen.location];
                NSRange comma = [inside rangeOfString:@","];
                if (comma.location != NSNotFound) {
                    NSString *sym = [[inside substringFromIndex:NSMaxRange(comma)]
                                     stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                    if (sym.length > 0u) {
                        appendEntry(nil, sym, @"dlsym");
                    }
                }
            }
        }
    }

    if (pendingSymbol.length > 0u) {
        appendEntry(nil, pendingSymbol, @"dlopen");
    }

    return [entries copy];
}

+ (NSArray<KiDockSymbolReportEntry *> *)sessionMissSnapshotForSession:(uint64_t)sessionID {
    if (sessionID == 0ULL) return @[];
    NSMutableArray<KiDockSymbolReportEntry *> *out = [NSMutableArray array];
    pthread_mutex_lock(&g_miss_ring_lock);
    if (sessionID == g_miss_ring_session_id) {
        for (size_t i = 0u; i < g_miss_ring_count; i++) {
            NSString *lib = [NSString stringWithUTF8String:g_miss_ring[i].library] ?: kKiDockRedactedLibrary;
            NSString *sym = [NSString stringWithUTF8String:g_miss_ring[i].symbol] ?: @"(unknown)";
            NSString *src = [NSString stringWithUTF8String:g_miss_ring[i].source] ?: @"dlsym";
            [out addObject:[[KiDockSymbolReportEntry alloc] initWithLibrary:lib symbol:sym source:src]];
        }
    }
    pthread_mutex_unlock(&g_miss_ring_lock);
    return [out copy];
}

+ (NSArray<KiDockSymbolReportEntry *> *)sessionMissSnapshot {
    pthread_mutex_lock(&g_miss_ring_lock);
    uint64_t sid = g_miss_ring_session_id;
    pthread_mutex_unlock(&g_miss_ring_lock);
    return [self sessionMissSnapshotForSession:sid];
}

static NSURL *build_github_issue_url(void) {
    /* Strictly payload-free URL: never transmit symbol lists or device metadata in query strings. */
    NSURLComponents *comps = [NSURLComponents componentsWithString:kKiDockGitHubNewIssueBase];
    comps.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"template" value:kKiDockIssueTemplateName],
    ];
    return comps.URL ?: [NSURL URLWithString:kKiDockGitHubNewIssueBase];
}

+ (instancetype)reportFromDLErrorString:(nullable NSString *)dlerrorString
                          sessionMisses:(nullable NSArray<KiDockSymbolReportEntry *> *)sessionMisses
                             appVersion:(nullable NSString *)appVersion
                           buildProfile:(nullable NSString *)buildProfile
                              osVersion:(nullable NSString *)osVersion {
    NSMutableArray<KiDockSymbolReportEntry *> *merged = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    void (^addSafe)(KiDockSymbolReportEntry *) = ^(KiDockSymbolReportEntry *e) {
        NSString *lib = [self sanitizeLibraryPath:e.library];
        NSString *sym = [self sanitizeSymbolName:e.symbol];
        NSString *src = [self sanitizeSymbolName:e.source];
        NSString *key = [NSString stringWithFormat:@"%@\t%@", lib, sym];
        if ([seen containsObject:key]) return;
        [seen addObject:key];
        [merged addObject:[[KiDockSymbolReportEntry alloc] initWithLibrary:lib symbol:sym source:src]];
    };

    for (KiDockSymbolReportEntry *e in [self parseEntriesFromDLErrorString:dlerrorString]) {
        addSafe(e);
    }
    for (KiDockSymbolReportEntry *e in sessionMisses) {
        if ([e isKindOfClass:[KiDockSymbolReportEntry class]]) {
            addSafe(e);
        }
    }

    NSString *cleanVer = [self redactSensitiveText:(appVersion.length > 0u ? appVersion : @"0.1.0")];
    NSString *cleanProf = [self redactSensitiveText:(buildProfile.length > 0u ? buildProfile : @"unknown")];
    NSString *cleanOS = [self redactSensitiveText:(osVersion.length > 0u ? osVersion : @"iPadOS")];

    NSMutableString *md = [NSMutableString string];
    [md appendString:@"## KiDock Missing Symbols Report\n\n"];
    [md appendFormat:@"- KiDock Version: %@\n", cleanVer];
    [md appendFormat:@"- Build Profile: %@\n", cleanProf];
    [md appendFormat:@"- OS Version: %@\n\n", cleanOS];

    if (merged.count == 0u) {
        [md appendString:@"No missing symbols or libraries were recorded in this session.\n"];
    } else {
        [md appendString:@"### Missing Symbols / Libraries\n\n"];
        [md appendString:@"| Library | Symbol | Source |\n"];
        [md appendString:@"| --- | --- | --- |\n"];
        for (KiDockSymbolReportEntry *e in merged) {
            [md appendFormat:@"| `%@` | `%@` | `%@` |\n", e.library, e.symbol, e.source];
        }
    }

    NSString *finalMD = [self redactSensitiveText:md];
    NSURL *issueURL = build_github_issue_url();

    KiDockSymbolReport *rep = [[KiDockSymbolReport alloc] init];
    rep->_entries = [merged copy];
    rep->_appVersion = [cleanVer copy];
    rep->_buildProfile = [cleanProf copy];
    rep->_osVersion = [cleanOS copy];
    rep->_markdownReport = [finalMD copy];
    rep->_gitHubIssueURL = issueURL;
    return rep;
}

+ (instancetype)reportForCurrentEnvironmentWithDLErrorString:(nullable NSString *)dlerrorString
                                                   sessionID:(uint64_t)sessionID {
    NSDictionary *info = [NSBundle mainBundle].infoDictionary;
    NSString *shortVer = [info[@"CFBundleShortVersionString"] isKindOfClass:[NSString class]]
                             ? (NSString *)info[@"CFBundleShortVersionString"] : @"0.1.0";
    NSString *buildVer = [info[@"CFBundleVersion"] isKindOfClass:[NSString class]]
                             ? (NSString *)info[@"CFBundleVersion"] : @"1";
    NSString *appVer = [NSString stringWithFormat:@"%@ (%@)", shortVer, buildVer];
    NSString *profile = [NSString stringWithUTF8String:KIDOCK_PROFILE_NAME] ?: @"unknown";

    NSOperatingSystemVersion osV = [NSProcessInfo processInfo].operatingSystemVersion;
#if TARGET_OS_IPHONE
    NSString *osStr = [NSString stringWithFormat:@"iPadOS %ld.%ld.%ld",
                       (long)osV.majorVersion, (long)osV.minorVersion, (long)osV.patchVersion];
#else
    NSString *osStr = [NSString stringWithFormat:@"macOS %ld.%ld.%ld",
                       (long)osV.majorVersion, (long)osV.minorVersion, (long)osV.patchVersion];
#endif
    NSArray<KiDockSymbolReportEntry *> *misses =
        (sessionID != 0ULL) ? [self sessionMissSnapshotForSession:sessionID] : @[];
    return [self reportFromDLErrorString:dlerrorString
                           sessionMisses:misses
                              appVersion:appVer
                            buildProfile:profile
                               osVersion:osStr];
}

+ (instancetype)reportForCurrentEnvironmentWithDLErrorString:(nullable NSString *)dlerrorString
                                          includeSessionRing:(BOOL)includeSessionRing {
    uint64_t sid = 0ULL;
    if (includeSessionRing) {
        pthread_mutex_lock(&g_miss_ring_lock);
        sid = g_miss_ring_session_id;
        pthread_mutex_unlock(&g_miss_ring_lock);
    }
    return [self reportForCurrentEnvironmentWithDLErrorString:dlerrorString sessionID:sid];
}

@end

#if TARGET_OS_IPHONE
/* --- KiDockSymbolReportViewController --- */

@implementation KiDockSymbolReportViewController {
    UITextView *_previewTextView;
    UIButton *_copyButton;
    UIButton *_openGitHubButton;
}

- (instancetype)initWithReport:(KiDockSymbolReport *)report {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _report = report;
    self.title = @"Missing Symbols Report";
    return self;
}

+ (UINavigationController *)wrappedModalWithReport:(KiDockSymbolReport *)report
                                      onDidDismiss:(nullable dispatch_block_t)onDidDismiss {
    KiDockSymbolReportViewController *vc = [[KiDockSymbolReportViewController alloc] initWithReport:report];
    vc.onDidDismiss = onDidDismiss;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    return nav;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(onDoneTapped)];

    UILabel *noteLabel = [[UILabel alloc] init];
    noteLabel.translatesAutoresizingMaskIntoConstraints = NO;
    noteLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular];
    noteLabel.textColor = [UIColor secondaryLabelColor];
    noteLabel.numberOfLines = 0;
    noteLabel.text = @"Review the verbatim Markdown below. Personal paths, UUIDs, and app names are stripped automatically. Tap Copy Markdown (local clipboard only) and paste into GitHub if you choose to submit. Opening GitHub sends no report data.";

    _previewTextView = [[UITextView alloc] init];
    _previewTextView.translatesAutoresizingMaskIntoConstraints = NO;
    _previewTextView.editable = NO;
    _previewTextView.selectable = YES;
    _previewTextView.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    _previewTextView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    _previewTextView.textColor = [UIColor labelColor];
    _previewTextView.layer.cornerRadius = 10.0;
    _previewTextView.textContainerInset = UIEdgeInsetsMake(12.0, 10.0, 12.0, 10.0);
    _previewTextView.text = _report.markdownReport;

    UIButtonConfiguration *copyCfg = [UIButtonConfiguration tintedButtonConfiguration];
    copyCfg.title = @"Copy Markdown";
    copyCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    _copyButton = [UIButton buttonWithConfiguration:copyCfg primaryAction:nil];
    _copyButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_copyButton addTarget:self action:@selector(onCopyTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButtonConfiguration *ghCfg = [UIButtonConfiguration filledButtonConfiguration];
    ghCfg.title = @"Open GitHub Issue";
    ghCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    _openGitHubButton = [UIButton buttonWithConfiguration:ghCfg primaryAction:nil];
    _openGitHubButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_openGitHubButton addTarget:self action:@selector(onOpenGitHubTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *btnRow = [[UIStackView alloc] initWithArrangedSubviews:@[_copyButton, _openGitHubButton]];
    btnRow.translatesAutoresizingMaskIntoConstraints = NO;
    btnRow.axis = UILayoutConstraintAxisHorizontal;
    btnRow.distribution = UIStackViewDistributionFillEqually;
    btnRow.spacing = 12.0;

    [self.view addSubview:noteLabel];
    [self.view addSubview:_previewTextView];
    [self.view addSubview:btnRow];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [noteLabel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:14.0],
        [noteLabel.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [noteLabel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],

        [_previewTextView.topAnchor constraintEqualToAnchor:noteLabel.bottomAnchor constant:12.0],
        [_previewTextView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [_previewTextView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
        [_previewTextView.bottomAnchor constraintEqualToAnchor:btnRow.topAnchor constant:-14.0],

        [btnRow.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [btnRow.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
        [btnRow.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16.0],
        [btnRow.heightAnchor constraintEqualToConstant:44.0],
    ]];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
        dispatch_block_t cb = self.onDidDismiss;
        self.onDidDismiss = nil;
        if (cb) cb();
    }
}

- (void)onDoneTapped {
    dispatch_block_t cb = self.onDidDismiss;
    self.onDidDismiss = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

- (void)onCopyTapped {
    NSString *md = _report.markdownReport ?: @"";
    [[UIPasteboard generalPasteboard] setItems:@[@{@"public.utf8-plain-text": md}]
                                       options:@{UIPasteboardOptionLocalOnly: @YES}];
    UIButtonConfiguration *cfg = _copyButton.configuration;
    if (cfg) {
        cfg.title = @"Copied";
        _copyButton.configuration = cfg;
    }
    __weak KiDockSymbolReportViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        KiDockSymbolReportViewController *ss = weakSelf;
        if (!ss) return;
        UIButtonConfiguration *reset = ss->_copyButton.configuration;
        if (reset) {
            reset.title = @"Copy Markdown";
            ss->_copyButton.configuration = reset;
        }
    });
}

- (void)onOpenGitHubTapped {
    NSURL *url = _report.gitHubIssueURL;
    if (!url) return;
    [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
}

@end
#endif /* TARGET_OS_IPHONE */
