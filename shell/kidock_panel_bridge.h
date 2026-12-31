/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Bridges macOS NSOpenPanel / NSSavePanel requests onto iPadOS
 * UIDocumentPickerViewController with security-scoped URL lifecycle tracking,
 * UTType extension mapping, non-destructive save folder selection, async
 * completion, and capped nested-runloop modal support.
 */
#ifndef KIDOCK_SHELL_PANEL_BRIDGE_H
#define KIDOCK_SHELL_PANEL_BRIDGE_H

#import <Foundation/Foundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <TargetConditionals.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, KiDockPanelMode) {
    KiDockPanelModeOpen = 0,
    KiDockPanelModeSave = 1,
};

typedef NS_ENUM(NSInteger, KiDockPanelResult) {
    KiDockPanelResultCancel = 0,
    KiDockPanelResultOK     = 1,
};

@interface KiDockPanelRequest : NSObject

@property (nonatomic, assign) KiDockPanelMode mode;
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic, copy, nullable) NSString *defaultFileName;
@property (nonatomic, copy, nullable) NSArray<NSString *> *allowedExtensions;
@property (nonatomic, copy, nullable) NSArray<NSString *> *allowedUTIs;
@property (nonatomic, strong, nullable) NSURL *initialDirectoryURL;
@property (nonatomic, strong, nullable) NSURL *exportSourceURL;
@property (nonatomic, assign) BOOL allowsMultipleSelection;
@property (nonatomic, assign) BOOL canChooseFiles;
@property (nonatomic, assign) BOOL canChooseDirectories;
@property (nonatomic, assign) BOOL openAsCopy;

+ (instancetype)openPanelRequest;
+ (instancetype)savePanelRequestWithFileName:(nullable NSString *)defaultFileName;

@end

/*
 * Thread-safe ref-counted security-scoped URL registry guaranteeing that every
 * startAccessingSecurityScopedResource call is matched by stopAccessingSecurityScopedResource.
 */
@interface KiDockSecurityScopedRegistry : NSObject

@property (nonatomic, assign, readonly) NSUInteger activeURLCount;

- (BOOL)acquireURL:(NSURL *)url;
- (void)associateDerivedURL:(NSURL *)derivedURL withScopedParentURL:(NSURL *)parentURL;
- (BOOL)releaseURL:(NSURL *)url;
- (void)releaseURLs:(NSArray<NSURL *> *)urls;
- (void)releaseAll;
- (NSArray<NSURL *> *)activeURLsSnapshot;

/* Acquire all external URLs atomically, rolling back prior acquisitions on any failure. */
- (BOOL)acquireBatchURLs:(NSArray<NSURL *> *)urls
             sandboxRoot:(nullable NSString *)sandboxRootPath
        outAcquiredBatch:(NSArray<NSURL *> * _Nullable * _Nullable)outAcquiredBatch;

@end

typedef void (^KiDockPanelCompletionBlock)(KiDockPanelResult result, NSArray<NSURL *> *urls);

@interface KiDockPanelBridge : NSObject

@property (nonatomic, strong, readonly) KiDockSecurityScopedRegistry *securityScopedRegistry;

+ (instancetype)sharedBridge;

/* Normalize modal timeout seconds (rejecting NaN/Inf and clamping to [1, 300]). */
+ (NSTimeInterval)normalizedModalTimeoutSeconds:(NSTimeInterval)timeoutSeconds;

/* Generate a non-colliding sibling filename ("name (2).ext", ...) inside folderURL. */
+ (NSURL *)uniqueSaveURLInFolder:(NSURL *)folderURL fileName:(NSString *)fileName;

/* Map file extensions and UTI identifiers respecting canChooseFiles and allowDirectories. */
+ (NSArray<UTType *> *)contentTypesForExtensions:(nullable NSArray<NSString *> *)extensions
                                      utiStrings:(nullable NSArray<NSString *> *)utiStrings
                                  canChooseFiles:(BOOL)canChooseFiles
                                allowDirectories:(BOOL)allowDirectories;

+ (NSArray<UTType *> *)contentTypesForExtensions:(nullable NSArray<NSString *> *)extensions
                                      utiStrings:(nullable NSArray<NSString *> *)utiStrings
                                allowDirectories:(BOOL)allowDirectories;

/* Release previously acquired security-scoped URLs when guest documents close. */
- (void)releaseSecurityScopedURLs:(NSArray<NSURL *> *)urls;

#if TARGET_OS_IPHONE
/* Present an Open or Save UIDocumentPickerViewController asynchronously. */
- (void)presentPanelWithRequest:(KiDockPanelRequest *)request
             fromViewController:(UIViewController *)presenter
                     completion:(KiDockPanelCompletionBlock)completion;

/* Cancel and dismiss any active document pickers or overwrite alerts immediately. */
- (void)cancelAllActiveSessions;

/*
 * Capped nested-runloop modal helper for synchronous NSOpenPanel/NSSavePanel runModal callers.
 * Pumps CFRunLoopDefaultMode in <= 16 ms slices up to normalized timeoutSeconds ([1, 300]).
 */
- (KiDockPanelResult)runModalPanelWithRequest:(KiDockPanelRequest *)request
                           fromViewController:(UIViewController *)presenter
                               timeoutSeconds:(NSTimeInterval)timeoutSeconds
                                      outURLs:(NSArray<NSURL *> * _Nullable * _Nullable)outURLs;
#endif

@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_PANEL_BRIDGE_H */
