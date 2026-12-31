/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Installed macOS .app catalog with app-private staging, full-tree symlink
 * containment, bounded Info.plist FD I/O, and atomic replacement recovery.
 */
#import "kidock_app_catalog.h"
#import "kidock_build_config.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

NSNotificationName const KiDockCatalogDidChangeNotification = @"KiDockCatalogDidChangeNotification";

static NSString *const kKiDockCatalogErrorDomain = @"sh.kido.kidock.catalog";
static const size_t kKiDockMaxInfoPlistBytes = 4u * 1024u * 1024u;
static const NSUInteger kKiDockMaxSymlinkAuditEntries = 262144u;

@implementation KiDockAppEntry

- (instancetype)initWithCatalogID:(NSString *)catalogID
                         bundleID:(NSString *)bundleID
                      displayName:(NSString *)displayName
                    versionString:(NSString *)versionString
                   executableName:(NSString *)executableName
                        bundleURL:(NSURL *)bundleURL
                    executableURL:(NSURL *)executableURL
                 approximateBytes:(uint64_t)approxBytes
                     modifiedDate:(nullable NSDate *)modifiedDate {
    self = [super init];
    if (!self) return nil;
    _catalogIdentifier = [catalogID copy];
    _bundleIdentifier = [bundleID copy];
    _displayName = [displayName copy];
    _versionString = [versionString copy];
    _executableName = [executableName copy];
    _bundleURL = bundleURL;
    _executableURL = executableURL;
    _approximateBytes = approxBytes;
    _modifiedDate = modifiedDate;
    return self;
}

@end

static BOOL string_has_nul_byte(NSString *s) {
    if (!s) return YES;
    NSData *utf8 = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) return YES;
    return memchr(utf8.bytes, '\0', utf8.length) != NULL;
}

static BOOL is_safe_single_component(NSString *name) {
    if (!name || name.length == 0u || string_has_nul_byte(name)) return NO;
    if ([name containsString:@"/"] || [name isEqualToString:@"."] || [name isEqualToString:@".."]) {
        return NO;
    }
    return YES;
}

static NSString *sanitize_component(NSString *raw) {
    NSString *base = raw.lastPathComponent;
    if (!base || base.length == 0u || [base isEqualToString:@"."] || [base isEqualToString:@".."] ||
        [base isEqualToString:@"/"]) {
        return @"ImportedApp";
    }
    NSMutableString *clean = [NSMutableString stringWithCapacity:base.length];
    for (NSUInteger i = 0u; i < base.length; i++) {
        unichar c = [base characterAtIndex:i];
        if (c == '/' || c == ':' || c == '\0') [clean appendString:@"_"];
        else [clean appendFormat:@"%C", c];
    }
    while ([clean hasPrefix:@"."]) [clean deleteCharactersInRange:NSMakeRange(0u, 1u)];
    return clean.length > 0u ? clean : @"ImportedApp";
}

static BOOL path_is_strictly_inside(const char *candidateReal, const char *rootReal) {
    size_t rootLen = strlen(rootReal);
    if (rootLen == 0u) return NO;
    if (strncmp(candidateReal, rootReal, rootLen) != 0) return NO;
    if (rootReal[rootLen - 1u] == '/') return candidateReal[rootLen] != '\0';
    return candidateReal[rootLen] == '/';
}

static BOOL path_is_same_or_inside(const char *candidateReal, const char *rootReal) {
    return (strcmp(candidateReal, rootReal) == 0) || path_is_strictly_inside(candidateReal, rootReal);
}

static NSData *read_bounded_regular_file_fd(const char *path, size_t maxBytes) {
    if (!path) return nil;
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return nil;

    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 || (uint64_t)st.st_size > maxBytes) {
        close(fd);
        return nil;
    }

    size_t expected = (size_t)st.st_size;
    NSMutableData *buf = [NSMutableData dataWithLength:expected];
    if (expected > 0u && !buf) {
        close(fd);
        return nil;
    }
    uint8_t *dst = (uint8_t *)buf.mutableBytes;
    size_t total = 0u;
    while (total < expected) {
        ssize_t r = read(fd, dst + total, expected - total);
        if (r < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return nil;
        }
        if (r == 0) break;
        total += (size_t)r;
    }
    /* Detect concurrent growth past cap. */
    uint8_t extra = 0u;
    if (total == maxBytes && read(fd, &extra, 1u) > 0) {
        close(fd);
        return nil;
    }
    close(fd);
    buf.length = total;
    return [buf copy];
}

static BOOL validate_contained_regular_file(const char *bundleRootReal,
                                            NSArray<NSString *> *components,
                                            NSString * _Nullable * _Nullable outResolvedPath) {
    if (!bundleRootReal || components.count == 0u) return NO;
    NSString *cur = [NSString stringWithUTF8String:bundleRootReal];
    if (!cur) return NO;

    char *resolved = (char *)malloc((size_t)PATH_MAX);
    if (!resolved) return NO;
    BOOL ok = YES;

    for (NSUInteger i = 0u; i < components.count; i++) {
        NSString *comp = components[i];
        if (!is_safe_single_component(comp)) { ok = NO; break; }
        cur = [cur stringByAppendingPathComponent:comp];
        const char *cpath = cur.fileSystemRepresentation;
        if (!cpath) { ok = NO; break; }

        struct stat lst;
        if (lstat(cpath, &lst) != 0) { ok = NO; break; }
        if (!realpath(cpath, resolved)) { ok = NO; break; }
        if (!path_is_strictly_inside(resolved, bundleRootReal)) { ok = NO; break; }

        struct stat rst;
        if (stat(resolved, &rst) != 0) { ok = NO; break; }
        BOOL isLast = (i + 1u == components.count);
        if (isLast ? !S_ISREG(rst.st_mode) : !S_ISDIR(rst.st_mode)) { ok = NO; break; }
    }

    if (ok && outResolvedPath) {
        *outResolvedPath = [NSString stringWithUTF8String:resolved];
    }
    free(resolved);
    return ok;
}

/* Verify every symlink anywhere inside the staged bundle resolves strictly inside bundleRootReal. */
static BOOL audit_bundle_tree_symlinks(NSURL *bundleURL, const char *bundleRootReal) {
    NSFileManager *fm = [NSFileManager defaultManager];
    __block BOOL enumError = NO;
    NSDirectoryEnumerator<NSURL *> *en =
        [fm enumeratorAtURL:bundleURL
 includingPropertiesForKeys:@[NSURLIsSymbolicLinkKey]
                    options:0
               errorHandler:^BOOL(NSURL *u, NSError *err) {
                   (void)u; (void)err;
                   enumError = YES;
                   return NO;
               }];
    char *resolved = (char *)malloc((size_t)PATH_MAX);
    if (!resolved) return NO;

    NSUInteger count = 0u;
    BOOL ok = YES;
    for (NSURL *u in en) {
        if (++count > kKiDockMaxSymlinkAuditEntries) { ok = NO; break; }
        const char *cpath = u.fileSystemRepresentation;
        if (!cpath) { ok = NO; break; }
        struct stat lst;
        if (lstat(cpath, &lst) != 0) { ok = NO; break; }
        if (S_ISLNK(lst.st_mode)) {
            if (!realpath(cpath, resolved) || !path_is_same_or_inside(resolved, bundleRootReal)) {
                ok = NO;
                break;
            }
        } else if (!S_ISREG(lst.st_mode) && !S_ISDIR(lst.st_mode)) {
            ok = NO;
            break;
        }
    }
    free(resolved);
    return ok && !enumError;
}

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
static BOOL urls_refer_to_same_inode(NSURL *a, NSURL *b) {
    if (!a || !b || !a.isFileURL || !b.isFileURL) return NO;
    struct stat sa, sb;
    if (stat(a.fileSystemRepresentation, &sa) != 0) return NO;
    if (stat(b.fileSystemRepresentation, &sb) != 0) return NO;
    return (sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino);
}
#endif

static uint64_t compute_directory_size_bounded(NSURL *rootURL, NSUInteger maxEntries) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator<NSURL *> *en =
        [fm enumeratorAtURL:rootURL
 includingPropertiesForKeys:@[NSURLFileSizeKey, NSURLIsRegularFileKey]
                    options:0
               errorHandler:nil];
    uint64_t total = 0u;
    NSUInteger count = 0u;
    for (NSURL *u in en) {
        if (++count > maxEntries) break;
        NSNumber *isReg = nil;
        if (![u getResourceValue:&isReg forKey:NSURLIsRegularFileKey error:nil] || !isReg.boolValue) {
            continue;
        }
        NSNumber *sz = nil;
        if ([u getResourceValue:&sz forKey:NSURLFileSizeKey error:nil] && sz) {
            total += sz.unsignedLongLongValue;
        }
    }
    return total;
}

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
static NSString *short_temp_filename(NSString *ext) {
    uint64_t r = ((uint64_t)arc4random() << 32) | (uint64_t)arc4random();
    if (ext.length > 0u) {
        return [NSString stringWithFormat:@"t-%016llx.%@", (unsigned long long)r, ext];
    }
    return [NSString stringWithFormat:@"t-%016llx", (unsigned long long)r];
}

static NSString *truncate_utf8_composed(NSString *s, size_t maxBytes) {
    if (!s || maxBytes == 0u) return @"";
    if ([s lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= maxBytes) return s;
    NSMutableString *out = [NSMutableString string];
    size_t used = 0u;
    NSUInteger idx = 0u;
    while (idx < s.length) {
        NSRange seq = [s rangeOfComposedCharacterSequenceAtIndex:idx];
        NSString *piece = [s substringWithRange:seq];
        size_t plen = [piece lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (used + plen > maxBytes) break;
        [out appendString:piece];
        used += plen;
        idx = NSMaxRange(seq);
    }
    return [out copy];
}

static NSString *bounded_disambig_app_name(NSString *stem, NSString *bundleIDSuffix, NSUInteger attempt) {
    NSString *suffix = (attempt == 0u)
        ? [NSString stringWithFormat:@"-%@.app", bundleIDSuffix]
        : [NSString stringWithFormat:@"-%@-%lu.app", bundleIDSuffix, (unsigned long)attempt];
    if ([suffix lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >= 180u) {
        suffix = [NSString stringWithFormat:@"-%lu.app", (unsigned long)(attempt + 1u)];
    }
    size_t sufBytes = [suffix lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    size_t maxStemBytes = (235u > sufBytes) ? (235u - sufBytes) : 16u;
    NSString *trimmedStem = truncate_utf8_composed(stem, maxStemBytes);
    if (trimmedStem.length == 0u) trimmedStem = @"App";
    return [trimmedStem stringByAppendingString:suffix];
}
#endif

static BOOL directory_has_any_entries(const char *path) {
    if (!path || path[0] == '\0') return NO;
    DIR *d = opendir(path);
    if (!d) return NO;
    BOOL found = NO;
    struct dirent *ent = NULL;
    while ((ent = readdir(d)) != NULL) {
        if (strcmp(ent->d_name, ".") != 0 && strcmp(ent->d_name, "..") != 0) {
            found = YES;
            break;
        }
    }
    closedir(d);
    return found;
}

static NSURL *default_bundled_apps_root_url(void) {
    NSURL *res = [NSBundle mainBundle].resourceURL;
    if (res) return [res URLByAppendingPathComponent:@"BundledApps" isDirectory:YES];
    return [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
            URLByAppendingPathComponent:@"KiDockBundledApps" isDirectory:YES];
}

@implementation KiDockAppCatalog

- (instancetype)init {
#if !KIDOCK_ENABLE_EXTERNAL_IMPORTER
    return [self initWithBundledAppsRootURL:default_bundled_apps_root_url()];
#else
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSURL *root = docs ? [NSURL fileURLWithPath:docs isDirectory:YES]
                       : [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    return [self initWithContainerRootURL:root];
#endif
}

- (instancetype)initWithBundledAppsRootURL:(NSURL *)bundledAppsRootURL {
    self = [super init];
    if (!self) return nil;
    dispatch_queue_attr_t ioAttr =
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
    _ioQueue = dispatch_queue_create("sh.kido.kidock.catalog-io", ioAttr);
    _appsRootURL = bundledAppsRootURL ?: default_bundled_apps_root_url();
    NSURL *tmpRoot = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    _importsStagingURL = [tmpRoot URLByAppendingPathComponent:@"KiDockImportsDisabled" isDirectory:YES];
    _privateStagingURL = [tmpRoot URLByAppendingPathComponent:@"KiDockStagingDisabled" isDirectory:YES];
    _readOnlyBundledCatalog = YES;
    return self;
}

- (instancetype)initWithContainerRootURL:(NSURL *)containerRootURL {
    self = [super init];
    if (!self) return nil;
    dispatch_queue_attr_t ioAttr =
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
    _ioQueue = dispatch_queue_create("sh.kido.kidock.catalog-io", ioAttr);
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    _appsRootURL = [containerRootURL URLByAppendingPathComponent:@"Apps" isDirectory:YES];
    _importsStagingURL = [containerRootURL URLByAppendingPathComponent:@"Imports" isDirectory:YES];
    _readOnlyBundledCatalog = NO;
#else
    /* App Store profile restricts app discovery strictly to immutable bundled apps
     * inside the signed host bundle and never discovers arbitrary Documents/Apps items. */
    _appsRootURL = default_bundled_apps_root_url();
    _importsStagingURL = [containerRootURL URLByAppendingPathComponent:@"Imports" isDirectory:YES];
    _readOnlyBundledCatalog = YES;
#endif

    /* Keep private staging on the same volume but outside file-shared Documents/. */
    if ([containerRootURL.lastPathComponent isEqualToString:@"Documents"]) {
        NSURL *container = containerRootURL.URLByDeletingLastPathComponent;
        _privateStagingURL = [[container URLByAppendingPathComponent:@"Library" isDirectory:YES]
                              URLByAppendingPathComponent:@"KiDockStaging" isDirectory:YES];
    } else {
        _privateStagingURL = [containerRootURL URLByAppendingPathComponent:@".kidock-staging" isDirectory:YES];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    [fm createDirectoryAtURL:_appsRootURL withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtURL:_importsStagingURL withIntermediateDirectories:YES attributes:nil error:nil];
#endif

    NSURL *stagingParent = _privateStagingURL.URLByDeletingLastPathComponent;
    NSString *stagingName = _privateStagingURL.lastPathComponent ?: @"KiDockStaging";
    NSString *purgePrefix = [stagingName stringByAppendingString:@".purge-"];
    [fm createDirectoryAtURL:stagingParent withIntermediateDirectories:YES attributes:nil error:nil];

    /*
     * Isolate any stale staging directory in O(1) via atomic rename() so cold
     * launch never blocks the main thread with recursive file deletions, then
     * sweep isolated directories asynchronously on the utility ioQueue.
     */
    NSURL *isolatedPurgeURL = nil;
    NSArray<NSURL *> *fallbackStaleItems = nil;
    const char *stagingPath = _privateStagingURL.fileSystemRepresentation;
    struct stat st;
    if (stagingPath && lstat(stagingPath, &st) == 0) {
        if (!S_ISDIR(st.st_mode)) {
            unlink(stagingPath);
        } else if (directory_has_any_entries(stagingPath)) {
            NSString *purgeName = [purgePrefix stringByAppendingString:NSUUID.UUID.UUIDString];
            NSURL *cand = [stagingParent URLByAppendingPathComponent:purgeName isDirectory:YES];
            if (rename(stagingPath, cand.fileSystemRepresentation) == 0) {
                isolatedPurgeURL = cand;
            } else {
                fallbackStaleItems = [fm contentsOfDirectoryAtURL:_privateStagingURL
                                       includingPropertiesForKeys:nil
                                                          options:0
                                                            error:nil];
            }
        }
    }
    [fm createDirectoryAtURL:_privateStagingURL withIntermediateDirectories:YES attributes:nil error:nil];

    dispatch_async(_ioQueue, ^{
        NSFileManager *bgFM = [NSFileManager defaultManager];
        if (isolatedPurgeURL) {
            [bgFM removeItemAtURL:isolatedPurgeURL error:nil];
        }
        for (NSURL *item in fallbackStaleItems) {
            [bgFM removeItemAtURL:item error:nil];
        }
        NSArray<NSURL *> *siblings = [bgFM contentsOfDirectoryAtURL:stagingParent
                                         includingPropertiesForKeys:nil
                                                            options:0
                                                              error:nil];
        for (NSURL *sib in siblings) {
            if ([sib.lastPathComponent hasPrefix:purgePrefix]) {
                [bgFM removeItemAtURL:sib error:nil];
            }
        }
    });
    return self;
}

+ (instancetype)defaultCatalog {
    static KiDockAppCatalog *sDefault = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sDefault = [[KiDockAppCatalog alloc] init]; });
    return sDefault;
}

+ (KiDockImportKind)classifyImportURL:(NSURL *)url {
    if (!url) return KiDockImportKindUnknown;
    NSString *ext = url.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"app"]) return KiDockImportKindAppBundle;
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    if ([ext isEqualToString:@"zip"]) return KiDockImportKindZipArchive;
    if ([ext isEqualToString:@"dmg"]) return KiDockImportKindDiskImage;
#endif
    return KiDockImportKindUnknown;
}

+ (nullable KiDockAppEntry *)inspectAppBundleAtURL:(NSURL *)appBundleURL
                                 logicalBundleName:(nullable NSString *)logicalName
                                  auditAllSymlinks:(BOOL)auditAllSymlinks
                                       computeSize:(BOOL)computeSize {
    if (!appBundleURL || !appBundleURL.isFileURL) return nil;
    const char *rootCPath = appBundleURL.fileSystemRepresentation;
    if (!rootCPath) return nil;

    struct stat rootSt;
    if (lstat(rootCPath, &rootSt) != 0 || !S_ISDIR(rootSt.st_mode)) return nil;

    char *rootReal = (char *)malloc((size_t)PATH_MAX);
    if (!rootReal) return nil;
    if (!realpath(rootCPath, rootReal)) {
        free(rootReal);
        return nil;
    }

    NSString *plistPath = nil;
    if (!validate_contained_regular_file(rootReal, @[@"Contents", @"Info.plist"], &plistPath)) {
        free(rootReal);
        return nil;
    }

    NSData *plistData = read_bounded_regular_file_fd(plistPath.fileSystemRepresentation, kKiDockMaxInfoPlistBytes);
    if (!plistData) {
        free(rootReal);
        return nil;
    }
    id obj = [NSPropertyListSerialization propertyListWithData:plistData
                                                       options:NSPropertyListImmutable
                                                        format:NULL
                                                         error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        free(rootReal);
        return nil;
    }
    NSDictionary *info = (NSDictionary *)obj;

    NSString *execName = [info[@"CFBundleExecutable"] isKindOfClass:[NSString class]]
                             ? (NSString *)info[@"CFBundleExecutable"] : nil;
    NSString *execResolvedPath = nil;
    if (!validate_contained_regular_file(rootReal, @[@"Contents", @"MacOS", execName ?: @""], &execResolvedPath)) {
        free(rootReal);
        return nil;
    }

    if (auditAllSymlinks && !audit_bundle_tree_symlinks(appBundleURL, rootReal)) {
        free(rootReal);
        return nil;
    }
    free(rootReal);

    NSString *catalogID = appBundleURL.lastPathComponent ?: @"";
    if (!is_safe_single_component(catalogID)) return nil;

    NSString *effectiveLogical = (logicalName.length > 0u) ? logicalName : catalogID;
    NSString *logicalStem = [effectiveLogical stringByDeletingPathExtension];
    if (logicalStem.length == 0u) logicalStem = execName;

    NSString *bundleID = [info[@"CFBundleIdentifier"] isKindOfClass:[NSString class]]
                             ? (NSString *)info[@"CFBundleIdentifier"] : nil;
    if (bundleID.length == 0u || string_has_nul_byte(bundleID)) {
        /* Strip any prior fallback disambiguation suffix so re-imports stabilize on one ID. */
        NSString *baseStem = logicalStem;
        NSRange disambigRange = [baseStem rangeOfString:@"-sh.kido.kidock.app."];
        if (disambigRange.location != NSNotFound && disambigRange.location > 0u) {
            baseStem = [baseStem substringToIndex:disambigRange.location];
        }
        bundleID = [NSString stringWithFormat:@"sh.kido.kidock.app.%@", sanitize_component(baseStem)];
    }

    NSString *dispName = [info[@"CFBundleDisplayName"] isKindOfClass:[NSString class]]
                             ? (NSString *)info[@"CFBundleDisplayName"] : nil;
    if (dispName.length == 0u && [info[@"CFBundleName"] isKindOfClass:[NSString class]]) {
        dispName = (NSString *)info[@"CFBundleName"];
    }
    if (dispName.length == 0u) dispName = logicalStem;

    NSString *ver = [info[@"CFBundleShortVersionString"] isKindOfClass:[NSString class]]
                        ? (NSString *)info[@"CFBundleShortVersionString"] : nil;
    if (ver.length == 0u && [info[@"CFBundleVersion"] isKindOfClass:[NSString class]]) {
        ver = (NSString *)info[@"CFBundleVersion"];
    }
    if (ver.length == 0u) ver = @"1.0";

    NSDate *modDate = nil;
    (void)[appBundleURL getResourceValue:&modDate forKey:NSURLContentModificationDateKey error:nil];
    uint64_t approxBytes = computeSize ? compute_directory_size_bounded(appBundleURL, 4096u) : 0u;

    return [[KiDockAppEntry alloc] initWithCatalogID:catalogID
                                            bundleID:bundleID
                                         displayName:dispName
                                       versionString:ver
                                      executableName:execName
                                           bundleURL:appBundleURL
                                       executableURL:[NSURL fileURLWithPath:execResolvedPath isDirectory:NO]
                                    approximateBytes:approxBytes
                                        modifiedDate:modDate];
}

+ (nullable KiDockAppEntry *)inspectAppBundleAtURL:(NSURL *)appBundleURL {
    return [self inspectAppBundleAtURL:appBundleURL logicalBundleName:nil auditAllSymlinks:YES computeSize:YES];
}

+ (nullable KiDockAppEntry *)verifyBundleAtURL:(NSURL *)appBundleURL
                      expectedBundleIdentifier:(nullable NSString *)expectedBundleID {
    KiDockAppEntry *verified = [self inspectAppBundleAtURL:appBundleURL];
    if (!verified) return nil;
    if (expectedBundleID.length > 0u && ![verified.bundleIdentifier isEqualToString:expectedBundleID]) {
        return nil;
    }
    return verified;
}

+ (nullable KiDockAppEntry *)inspectAppBundleFastAtURL:(NSURL *)appBundleURL {
    return [self inspectAppBundleAtURL:appBundleURL logicalBundleName:nil auditAllSymlinks:NO computeSize:NO];
}

+ (BOOL)recoverOriginalItemFromReplaceError:(nullable NSError *)replaceError
                             destinationURL:(NSURL *)destinationURL {
    if (!replaceError || !destinationURL) return NO;
    static NSString *const kOrigKey = @"NSFileOriginalItemLocationKey";
    NSURL *origBackup = [replaceError.userInfo[kOrigKey] isKindOfClass:[NSURL class]]
                            ? (NSURL *)replaceError.userInfo[kOrigKey] : nil;
    if (!origBackup) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:destinationURL.path] || ![fm fileExistsAtPath:origBackup.path]) return NO;
    return [fm moveItemAtURL:origBackup toURL:destinationURL error:nil];
}

- (NSArray<KiDockAppEntry *> *)listInstalledAppsInternalComputeSize:(BOOL)computeSize {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSURL *> *children =
        [fm contentsOfDirectoryAtURL:_appsRootURL
          includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLContentModificationDateKey]
                             options:NSDirectoryEnumerationSkipsHiddenFiles
                               error:nil];
    NSMutableArray<KiDockAppEntry *> *entries = [[NSMutableArray alloc] init];
    for (NSURL *child in children) {
        if (![child.pathExtension.lowercaseString isEqualToString:@"app"]) continue;
        KiDockAppEntry *entry = [KiDockAppCatalog inspectAppBundleAtURL:child
                                                      logicalBundleName:nil
                                                       auditAllSymlinks:NO
                                                            computeSize:computeSize];
        if (entry) [entries addObject:entry];
    }
    [entries sortUsingComparator:^NSComparisonResult(KiDockAppEntry *a, KiDockAppEntry *b) {
        NSComparisonResult r = [a.displayName localizedCaseInsensitiveCompare:b.displayName];
        if (r != NSOrderedSame) return r;
        return [a.catalogIdentifier compare:b.catalogIdentifier];
    }];
    return [entries copy];
}

- (NSArray<KiDockAppEntry *> *)listInstalledApps {
    @synchronized(self) {
        return [self listInstalledAppsInternalComputeSize:YES];
    }
}

- (nullable KiDockAppEntry *)appWithCatalogIdentifier:(NSString *)catalogID {
    if (!is_safe_single_component(catalogID)) return nil;
    @synchronized(self) {
        NSURL *cand = [_appsRootURL URLByAppendingPathComponent:catalogID isDirectory:YES];
        return [KiDockAppCatalog inspectAppBundleAtURL:cand];
    }
}

- (nullable KiDockAppEntry *)appWithCatalogIdentifierFast:(NSString *)catalogID
                                expectedBundleIdentifier:(nullable NSString *)expectedBundleID {
    if (!is_safe_single_component(catalogID)) return nil;
    @synchronized(self) {
        NSURL *cand = [_appsRootURL URLByAppendingPathComponent:catalogID isDirectory:YES];
        KiDockAppEntry *e = [KiDockAppCatalog inspectAppBundleFastAtURL:cand];
        if (!e) return nil;
        if (expectedBundleID.length > 0u && ![e.bundleIdentifier isEqualToString:expectedBundleID]) {
            return nil;
        }
        return e;
    }
}

- (nullable KiDockAppEntry *)appWithBundleIdentifier:(NSString *)bundleID {
    if (bundleID.length == 0u) return nil;
    @synchronized(self) {
        for (KiDockAppEntry *entry in [self listInstalledAppsInternalComputeSize:NO]) {
            if ([entry.bundleIdentifier isEqualToString:bundleID]) return entry;
        }
        return nil;
    }
}

- (nullable NSURL *)stageImportedURLToPrivateWorkspace:(NSURL *)sourceURL
                                               outKind:(KiDockImportKind * _Nullable)outKind
                                                 error:(NSError * _Nullable * _Nullable)outError {
#if !KIDOCK_ENABLE_EXTERNAL_IMPORTER
    (void)sourceURL;
    if (outKind) *outKind = KiDockImportKindUnknown;
    if (outError) {
        *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:5
                                    userInfo:@{NSLocalizedDescriptionKey: @"External app import is disabled in this build profile"}];
    }
    return nil;
#else
    if (_readOnlyBundledCatalog) {
        if (outKind) *outKind = KiDockImportKindUnknown;
        if (outError) {
            *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:5
                                        userInfo:@{NSLocalizedDescriptionKey: @"External app import is disabled in this build profile"}];
        }
        return nil;
    }
    KiDockImportKind kind = [KiDockAppCatalog classifyImportURL:sourceURL];
    if (outKind) *outKind = kind;
    if (kind == KiDockImportKindUnknown) {
        if (outError) {
            *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:1
                                        userInfo:@{NSLocalizedDescriptionKey: @"Unsupported file type (expected .app, .zip, or .dmg)"}];
        }
        return nil;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *safeName = sanitize_component(sourceURL.lastPathComponent);
    BOOL isApp = (kind == KiDockImportKindAppBundle);
    NSURL *workDir = [_privateStagingURL URLByAppendingPathComponent:[NSUUID UUID].UUIDString
                                                         isDirectory:YES];
    if (![fm createDirectoryAtURL:workDir withIntermediateDirectories:YES attributes:nil error:outError]) {
        return nil;
    }
    NSURL *destURL = [workDir URLByAppendingPathComponent:safeName isDirectory:isApp];
    if (![fm copyItemAtURL:sourceURL toURL:destURL error:outError]) {
        [fm removeItemAtURL:workDir error:nil];
        return nil;
    }
    if (isApp) {
        KiDockAppEntry *entry = [KiDockAppCatalog inspectAppBundleAtURL:destURL
                                                      logicalBundleName:safeName
                                                       auditAllSymlinks:YES
                                                            computeSize:NO];
        if (!entry) {
            [fm removeItemAtURL:workDir error:nil];
            if (outError) {
                *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:2
                                            userInfo:@{NSLocalizedDescriptionKey: @"Imported .app bundle failed containment or manifest validation"}];
            }
            return nil;
        }
    }
    return destURL;
#endif
}

- (nullable NSURL *)stageImportedURL:(NSURL *)sourceURL
                             outKind:(KiDockImportKind * _Nullable)outKind
                               error:(NSError * _Nullable * _Nullable)outError {
#if !KIDOCK_ENABLE_EXTERNAL_IMPORTER
    (void)sourceURL;
    if (outKind) *outKind = KiDockImportKindUnknown;
    if (outError) {
        *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:5
                                    userInfo:@{NSLocalizedDescriptionKey: @"External app import is disabled in this build profile"}];
    }
    return nil;
#else
    if (_readOnlyBundledCatalog) {
        if (outKind) *outKind = KiDockImportKindUnknown;
        if (outError) {
            *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:5
                                        userInfo:@{NSLocalizedDescriptionKey: @"External app import is disabled in this build profile"}];
        }
        return nil;
    }
    KiDockImportKind kind = [KiDockAppCatalog classifyImportURL:sourceURL];
    if (outKind) *outKind = kind;
    if (kind == KiDockImportKindUnknown) {
        if (outError) {
            *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:1
                                        userInfo:@{NSLocalizedDescriptionKey: @"Unsupported file type (expected .app, .zip, or .dmg)"}];
        }
        return nil;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *safeName = sanitize_component(sourceURL.lastPathComponent);
    BOOL isApp = (kind == KiDockImportKindAppBundle);
    NSURL *destRoot = isApp ? _appsRootURL : _importsStagingURL;
    NSURL *initialDestURL = [destRoot URLByAppendingPathComponent:safeName isDirectory:isApp];

    /* Non-destructive self-import check outside the catalog lock. */
    if (urls_refer_to_same_inode(sourceURL, initialDestURL)) {
        if (isApp && ![KiDockAppCatalog inspectAppBundleAtURL:initialDestURL]) {
            if (outError) {
                *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:2
                                            userInfo:@{NSLocalizedDescriptionKey: @"Installed .app bundle is invalid"}];
            }
            return nil;
        }
        return initialDestURL;
    }

    /*
     * Copy into app-private same-volume staging and run full-tree symlink containment
     * OUTSIDE @synchronized(self) so slow I/O never blocks main-thread catalog reads.
     */
    NSString *tmpName = short_temp_filename(isApp ? @"app" : sourceURL.pathExtension.lowercaseString);
    NSURL *tmpURL = [_privateStagingURL URLByAppendingPathComponent:tmpName isDirectory:isApp];
    [fm removeItemAtURL:tmpURL error:nil];
    if (![fm copyItemAtURL:sourceURL toURL:tmpURL error:outError]) {
        [fm removeItemAtURL:tmpURL error:nil];
        return nil;
    }

    KiDockAppEntry *stagedEntry = nil;
    if (isApp) {
        stagedEntry = [KiDockAppCatalog inspectAppBundleAtURL:tmpURL
                                            logicalBundleName:safeName
                                             auditAllSymlinks:YES
                                                  computeSize:NO];
        if (!stagedEntry) {
            [fm removeItemAtURL:tmpURL error:nil];
            if (outError) {
                *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:2
                                            userInfo:@{NSLocalizedDescriptionKey: @"Imported .app bundle failed containment or manifest validation"}];
            }
            return nil;
        }
    }

    /* Hold @synchronized(self) ONLY for fast destination reservation and atomic swap. */
    @synchronized(self) {
        NSURL *destURL = initialDestURL;
        BOOL allowReplaceExisting = !isApp;
        NSString *expectedReplaceBundleID = nil;

        if (isApp && stagedEntry) {
            /* 1. Always check existing bundle with the same CFBundleIdentifier FIRST. */
            KiDockAppEntry *sameBundleID = [self appWithBundleIdentifier:stagedEntry.bundleIdentifier];
            if (sameBundleID) {
                destURL = sameBundleID.bundleURL;
                allowReplaceExisting = YES;
                expectedReplaceBundleID = stagedEntry.bundleIdentifier;
            } else if ([fm fileExistsAtPath:destURL.path]) {
                /* 2. Filename occupied by another app: reserve a guaranteed-unused disambiguated name. */
                NSString *stem = [safeName stringByDeletingPathExtension];
                NSString *bidSuffix = sanitize_component(stagedEntry.bundleIdentifier);
                NSURL *chosen = nil;
                for (NSUInteger attempt = 0u; attempt < 256u; attempt++) {
                    NSString *candName = bounded_disambig_app_name(stem, bidSuffix, attempt);
                    NSURL *candURL = [_appsRootURL URLByAppendingPathComponent:candName isDirectory:YES];
                    if (![fm fileExistsAtPath:candURL.path]) {
                        chosen = candURL;
                        break;
                    }
                }
                if (!chosen) {
                    [fm removeItemAtURL:tmpURL error:nil];
                    if (outError) {
                        *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:4
                                                    userInfo:@{NSLocalizedDescriptionKey: @"Could not allocate unique bundle destination"}];
                    }
                    return nil;
                }
                destURL = chosen;
                allowReplaceExisting = NO;
            }
        }

        NSURL *finalURL = destURL;
        if ([fm fileExistsAtPath:destURL.path]) {
            if (!allowReplaceExisting) {
                [fm removeItemAtURL:tmpURL error:nil];
                if (outError) {
                    *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:4
                                                userInfo:@{NSLocalizedDescriptionKey: @"Destination already occupied by another item"}];
                }
                return nil;
            }
            if (expectedReplaceBundleID.length > 0u) {
                KiDockAppEntry *currentDest = [KiDockAppCatalog inspectAppBundleFastAtURL:destURL];
                if (!currentDest || ![currentDest.bundleIdentifier isEqualToString:expectedReplaceBundleID]) {
                    [fm removeItemAtURL:tmpURL error:nil];
                    if (outError) {
                        *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:4
                                                    userInfo:@{NSLocalizedDescriptionKey: @"Destination bundle identity changed during import"}];
                    }
                    return nil;
                }
            }
            NSURL *replaced = nil;
            NSError *repErr = nil;
            if (![fm replaceItemAtURL:destURL
                        withItemAtURL:tmpURL
                       backupItemName:nil
                              options:0
                     resultingItemURL:&replaced
                                error:&repErr]) {
                [KiDockAppCatalog recoverOriginalItemFromReplaceError:repErr destinationURL:destURL];
                [fm removeItemAtURL:tmpURL error:nil];
                if (outError) *outError = repErr;
                return nil;
            }
            finalURL = replaced ?: destURL;
        } else {
            if (![fm moveItemAtURL:tmpURL toURL:destURL error:outError]) {
                [fm removeItemAtURL:tmpURL error:nil];
                return nil;
            }
        }
        return finalURL;
    }
#endif
}

- (BOOL)removeAppWithCatalogIdentifier:(NSString *)catalogID
              expectedBundleIdentifier:(nullable NSString *)expectedBundleID
                                 error:(NSError * _Nullable * _Nullable)outError {
    if (_readOnlyBundledCatalog || !KIDOCK_ENABLE_EXTERNAL_IMPORTER) {
        if (outError) {
            *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:5
                                        userInfo:@{NSLocalizedDescriptionKey: @"Removing bundled apps is disabled in this build profile"}];
        }
        return NO;
    }
    if (!is_safe_single_component(catalogID)) {
        if (outError) {
            *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:3
                                        userInfo:@{NSLocalizedDescriptionKey: @"Invalid catalog identifier"}];
        }
        return NO;
    }
    @synchronized(self) {
        NSURL *target = [_appsRootURL URLByAppendingPathComponent:catalogID isDirectory:YES];
        if (![[NSFileManager defaultManager] fileExistsAtPath:target.path]) {
            if (outError) {
                *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:3
                                            userInfo:@{NSLocalizedDescriptionKey: @"Installed app not found"}];
            }
            return NO;
        }
        if (expectedBundleID.length > 0u) {
            KiDockAppEntry *cur = [KiDockAppCatalog inspectAppBundleFastAtURL:target];
            if (!cur || ![cur.bundleIdentifier isEqualToString:expectedBundleID]) {
                if (outError) {
                    *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:4
                                                userInfo:@{NSLocalizedDescriptionKey: @"Installed bundle identifier does not match removal target"}];
                }
                return NO;
            }
        }
        return [[NSFileManager defaultManager] removeItemAtURL:target error:outError];
    }
}

- (BOOL)removeAppWithCatalogIdentifier:(NSString *)catalogID
                                 error:(NSError * _Nullable * _Nullable)outError {
    return [self removeAppWithCatalogIdentifier:catalogID expectedBundleIdentifier:nil error:outError];
}

- (BOOL)removeAppWithBundleIdentifier:(NSString *)bundleID
                                error:(NSError * _Nullable * _Nullable)outError {
    @synchronized(self) {
        KiDockAppEntry *entry = [self appWithBundleIdentifier:bundleID];
        if (!entry) {
            if (outError) {
                *outError = [NSError errorWithDomain:kKiDockCatalogErrorDomain code:3
                                            userInfo:@{NSLocalizedDescriptionKey: @"Installed app not found"}];
            }
            return NO;
        }
        return [self removeAppWithCatalogIdentifier:entry.catalogIdentifier
                           expectedBundleIdentifier:bundleID
                                              error:outError];
    }
}

@end
