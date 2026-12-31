/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Installed macOS .app bundle catalog, strict full-tree symlink-contained
 * metadata inspection, and atomic non-destructive .app / .zip / .dmg import.
 */
#ifndef KIDOCK_SHELL_APP_CATALOG_H
#define KIDOCK_SHELL_APP_CATALOG_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const KiDockCatalogDidChangeNotification;

typedef NS_ENUM(NSInteger, KiDockImportKind) {
    KiDockImportKindUnknown = 0,
    KiDockImportKindAppBundle,
    KiDockImportKindZipArchive,
    KiDockImportKindDiskImage,
};

@interface KiDockAppEntry : NSObject

/* Unique direct-child directory basename inside appsRootURL (e.g. "SampleApp.app"). */
@property (nonatomic, copy, readonly) NSString *catalogIdentifier;
@property (nonatomic, copy, readonly) NSString *bundleIdentifier;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, copy, readonly) NSString *versionString;
@property (nonatomic, copy, readonly) NSString *executableName;
@property (nonatomic, strong, readonly) NSURL *bundleURL;
@property (nonatomic, strong, readonly) NSURL *executableURL;
@property (nonatomic, assign, readonly) uint64_t approximateBytes;
@property (nonatomic, strong, readonly, nullable) NSDate *modifiedDate;

@end

@interface KiDockAppCatalog : NSObject

@property (nonatomic, strong, readonly) NSURL *appsRootURL;
@property (nonatomic, strong, readonly) NSURL *importsStagingURL;
@property (nonatomic, strong, readonly) NSURL *privateStagingURL;
@property (nonatomic, strong, readonly) dispatch_queue_t ioQueue;
@property (nonatomic, assign, readonly, getter=isReadOnlyBundledCatalog) BOOL readOnlyBundledCatalog;

- (instancetype)initWithContainerRootURL:(NSURL *)containerRootURL NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithBundledAppsRootURL:(NSURL *)bundledAppsRootURL NS_DESIGNATED_INITIALIZER;
+ (instancetype)defaultCatalog;

/* Classify a picked file URL (.app, .zip, .dmg). */
+ (KiDockImportKind)classifyImportURL:(NSURL *)url;

/*
 * Parse Contents/Info.plist for a macOS .app directory with bounded FD I/O,
 * full-tree symlink containment, regular-file, and NUL-free path validation.
 */
+ (nullable KiDockAppEntry *)inspectAppBundleAtURL:(NSURL *)appBundleURL;

/* Full-tree containment verification requiring an exact CFBundleIdentifier match if provided. */
+ (nullable KiDockAppEntry *)verifyBundleAtURL:(NSURL *)appBundleURL
                      expectedBundleIdentifier:(nullable NSString *)expectedBundleID;

/* Fast inspection skipping bounded directory-size enumeration (for launch/restore). */
+ (nullable KiDockAppEntry *)inspectAppBundleFastAtURL:(NSURL *)appBundleURL;

/* Recover original item from NSFileOriginalItemLocationKey when replaceItemAtURL: fails. */
+ (BOOL)recoverOriginalItemFromReplaceError:(nullable NSError *)replaceError
                             destinationURL:(NSURL *)destinationURL;

/* Enumerate all valid installed .app bundles sorted by displayName. */
- (NSArray<KiDockAppEntry *> *)listInstalledApps;

/* Look up an installed app by its unique catalogIdentifier (directory name). */
- (nullable KiDockAppEntry *)appWithCatalogIdentifier:(NSString *)catalogID;

/* Fast lookup by catalogIdentifier without directory size walk, validating expected bundleID if given. */
- (nullable KiDockAppEntry *)appWithCatalogIdentifierFast:(NSString *)catalogID
                                expectedBundleIdentifier:(nullable NSString *)expectedBundleID;

/* Look up an installed app by CFBundleIdentifier. */
- (nullable KiDockAppEntry *)appWithBundleIdentifier:(NSString *)bundleID;

/*
 * Copy an imported item (.app, .zip, or .dmg) into a unique private staging directory
 * outside Documents/Apps/ and Documents/Imports/, running full-tree symlink containment
 * validation for .app bundles without modifying any live installed app.
 */
- (nullable NSURL *)stageImportedURLToPrivateWorkspace:(NSURL *)sourceURL
                                               outKind:(KiDockImportKind * _Nullable)outKind
                                                 error:(NSError * _Nullable * _Nullable)outError;

/*
 * Copy an imported item into app-private same-volume staging outside Documents/,
 * audit the completed private copy (bounded Info.plist FD + full bundle symlink
 * containment), resolve bundle-ID replacement or unused disambiguated filename,
 * and swap atomically via replaceItemAtURL: with backup-location recovery.
 */
- (nullable NSURL *)stageImportedURL:(NSURL *)sourceURL
                             outKind:(KiDockImportKind * _Nullable)outKind
                               error:(NSError * _Nullable * _Nullable)outError;

/* Remove an installed app bundle by validated direct-child catalogIdentifier (+ optional bundleID check). */
- (BOOL)removeAppWithCatalogIdentifier:(NSString *)catalogID
              expectedBundleIdentifier:(nullable NSString *)expectedBundleID
                                 error:(NSError * _Nullable * _Nullable)outError;

- (BOOL)removeAppWithCatalogIdentifier:(NSString *)catalogID
                                 error:(NSError * _Nullable * _Nullable)outError;

/* Remove an installed app bundle by CFBundleIdentifier. */
- (BOOL)removeAppWithBundleIdentifier:(NSString *)bundleID
                                error:(NSError * _Nullable * _Nullable)outError;

@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_APP_CATALOG_H */
