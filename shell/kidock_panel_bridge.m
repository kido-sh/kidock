/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * NSOpenPanel / NSSavePanel -> UIDocumentPickerViewController bridge implementation.
 */
#import "kidock_panel_bridge.h"
#import "kidock_build_config.h"

#include <mach/mach_time.h>
#include <math.h>

@implementation KiDockPanelRequest

+ (instancetype)openPanelRequest {
    KiDockPanelRequest *r = [[KiDockPanelRequest alloc] init];
    r.mode = KiDockPanelModeOpen;
    r.canChooseFiles = YES;
    r.canChooseDirectories = NO;
    r.allowsMultipleSelection = NO;
    r.openAsCopy = NO;
    return r;
}

+ (instancetype)savePanelRequestWithFileName:(nullable NSString *)defaultFileName {
    KiDockPanelRequest *r = [[KiDockPanelRequest alloc] init];
    r.mode = KiDockPanelModeSave;
    r.defaultFileName = defaultFileName.length > 0u ? defaultFileName : @"Untitled";
    r.canChooseFiles = YES;
    r.canChooseDirectories = NO;
    return r;
}

@end

@interface KiDockScopedEntry : NSObject
@property (nonatomic, strong) NSURL *url;
@property (nonatomic, assign) NSUInteger refCount;
@end

@implementation KiDockScopedEntry
@end

static BOOL url_is_inside_directory(NSURL *url, NSString *dirPath) {
    if (!url || !url.isFileURL || dirPath.length == 0u) return NO;
    NSString *stdURL = url.URLByResolvingSymlinksInPath.URLByStandardizingPath.path ?: url.path;
    NSString *stdDir = [[NSURL fileURLWithPath:dirPath isDirectory:YES]
                        URLByResolvingSymlinksInPath].URLByStandardizingPath.path ?: dirPath;
    if ([stdURL isEqualToString:stdDir]) return YES;
    NSString *prefix = [stdDir hasSuffix:@"/"] ? stdDir : [stdDir stringByAppendingString:@"/"];
    return [stdURL hasPrefix:prefix];
}

@interface KiDockDerivedParentEntry : NSObject
@property (nonatomic, strong) NSURL *parentURL;
@property (nonatomic, assign) NSUInteger count;
@end

@implementation KiDockDerivedParentEntry
@end

@implementation KiDockSecurityScopedRegistry {
    NSMutableDictionary<NSString *, KiDockScopedEntry *> *_entries;
    NSMutableDictionary<NSString *, KiDockDerivedParentEntry *> *_derivedParentMap;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _entries = [[NSMutableDictionary alloc] init];
    _derivedParentMap = [[NSMutableDictionary alloc] init];
    return self;
}

- (NSUInteger)activeURLCount {
    @synchronized(self) { return _entries.count; }
}

- (NSString *)canonicalKeyForURL:(NSURL *)url {
    NSURL *std = url.URLByStandardizingPath ?: url;
    return std.absoluteString ?: @"";
}

- (BOOL)acquireURL:(NSURL *)url {
    if (!url) return NO;
    NSString *key = [self canonicalKeyForURL:url];
    if (key.length == 0u) return NO;

    @synchronized(self) {
        KiDockScopedEntry *existing = _entries[key];
        if (existing) {
            existing.refCount++;
            return YES;
        }
    }

    if (![url startAccessingSecurityScopedResource]) return NO;

    @synchronized(self) {
        KiDockScopedEntry *existing = _entries[key];
        if (existing) {
            existing.refCount++;
            [url stopAccessingSecurityScopedResource];
            return YES;
        }
        KiDockScopedEntry *entry = [[KiDockScopedEntry alloc] init];
        entry.url = url;
        entry.refCount = 1u;
        _entries[key] = entry;
    }
    return YES;
}

- (void)associateDerivedURL:(NSURL *)derivedURL withScopedParentURL:(NSURL *)parentURL {
    if (!derivedURL || !parentURL) return;
    NSString *dKey = [self canonicalKeyForURL:derivedURL];
    if (dKey.length == 0u) return;
    @synchronized(self) {
        KiDockDerivedParentEntry *cur = _derivedParentMap[dKey];
        if (cur && [[self canonicalKeyForURL:cur.parentURL] isEqualToString:[self canonicalKeyForURL:parentURL]]) {
            cur.count++;
        } else {
            KiDockDerivedParentEntry *e = [[KiDockDerivedParentEntry alloc] init];
            e.parentURL = parentURL;
            e.count = 1u;
            _derivedParentMap[dKey] = e;
        }
    }
}

- (BOOL)releaseURL:(NSURL *)url {
    if (!url) return NO;
    NSString *key = [self canonicalKeyForURL:url];
    if (key.length == 0u) return NO;

    NSURL *toStop = nil;
    @synchronized(self) {
        KiDockScopedEntry *entry = _entries[key];
        if (!entry) {
            KiDockDerivedParentEntry *dEntry = _derivedParentMap[key];
            if (dEntry) {
                NSURL *parent = dEntry.parentURL;
                if (dEntry.count > 1u) dEntry.count--;
                else [_derivedParentMap removeObjectForKey:key];
                NSString *pKey = [self canonicalKeyForURL:parent];
                entry = (pKey.length > 0u) ? _entries[pKey] : nil;
                if (entry) key = pKey;
            }
        }
        if (!entry) return NO;
        if (entry.refCount > 1u) {
            entry.refCount--;
            return YES;
        }
        toStop = entry.url;
        [_entries removeObjectForKey:key];
    }
    [toStop stopAccessingSecurityScopedResource];
    return YES;
}

- (void)releaseURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *u in urls) (void)[self releaseURL:u];
}

- (BOOL)acquireBatchURLs:(NSArray<NSURL *> *)urls
             sandboxRoot:(nullable NSString *)sandboxRootPath
        outAcquiredBatch:(NSArray<NSURL *> * _Nullable * _Nullable)outAcquiredBatch {
    NSMutableArray<NSURL *> *acquired = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *u in urls) {
        BOOL inSandbox = (sandboxRootPath.length > 0u && url_is_inside_directory(u, sandboxRootPath)) ||
                         url_is_inside_directory(u, NSTemporaryDirectory());
        if ([self acquireURL:u]) {
            [acquired addObject:u];
            continue;
        }
        if (inSandbox) {
            continue;
        }
        /* External URL failed security-scoped acquisition: roll back entire batch. */
        [self releaseURLs:acquired];
        if (outAcquiredBatch) *outAcquiredBatch = @[];
        return NO;
    }
    if (outAcquiredBatch) *outAcquiredBatch = [acquired copy];
    return YES;
}

- (void)releaseAll {
    NSArray<KiDockScopedEntry *> *all = nil;
    @synchronized(self) {
        all = [_entries.allValues copy];
        [_entries removeAllObjects];
        [_derivedParentMap removeAllObjects];
    }
    for (KiDockScopedEntry *entry in all) {
        [entry.url stopAccessingSecurityScopedResource];
    }
}

- (NSArray<NSURL *> *)activeURLsSnapshot {
    @synchronized(self) {
        NSMutableArray<NSURL *> *out = [NSMutableArray arrayWithCapacity:_entries.count];
        for (KiDockScopedEntry *e in _entries.allValues) {
            if (e.url) [out addObject:e.url];
        }
        return [out copy];
    }
}

- (void)dealloc { [self releaseAll]; }

@end

static NSString *sanitize_save_filename(NSString *rawName) {
    NSString *base = rawName.lastPathComponent;
    if (base.length == 0u || [base isEqualToString:@"."] || [base isEqualToString:@".."] ||
        [base isEqualToString:@"/"]) {
        return @"Untitled";
    }
    return base;
}

#if TARGET_OS_IPHONE

static void panel_perform_on_main_runloop(dispatch_block_t block) {
    if (!block) return;
    dispatch_block_t copied = [block copy];
    CFRunLoopRef rl = CFRunLoopGetMain();
    CFRunLoopPerformBlock(rl, kCFRunLoopCommonModes, ^{ copied(); });
    CFRunLoopWakeUp(rl);
}

static void panel_perform_after_on_main_runloop(double delaySec, dispatch_block_t block) {
    if (!block) return;
    if (delaySec <= 0.0) {
        panel_perform_on_main_runloop(block);
        return;
    }
    dispatch_block_t copied = [block copy];
    CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(
        kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + delaySec, 0.0, 0, 0,
        ^(CFRunLoopTimerRef t) { (void)t; copied(); });
    if (!timer) {
        panel_perform_on_main_runloop(copied);
        return;
    }
    CFRunLoopRef rl = CFRunLoopGetMain();
    CFRunLoopAddTimer(rl, timer, kCFRunLoopCommonModes);
    CFRelease(timer);
    CFRunLoopWakeUp(rl);
}

@interface KiDockPanelSession : NSObject <UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>
@property (nonatomic, weak) KiDockPanelBridge *bridge;
@property (nonatomic, weak) UIViewController *presenter;
@property (nonatomic, weak) UIDocumentPickerViewController *picker;
@property (nonatomic, weak) UIAlertController *collisionAlert;
@property (nonatomic, copy) NSArray<NSURL *> *pendingScopedURLs;
@property (nonatomic, copy, nullable) KiDockPanelCompletionBlock completion;
@property (nonatomic, copy, nullable) NSString *saveDestinationFileName;
@property (nonatomic, assign) BOOL openAsCopy;
@property (nonatomic, assign) BOOL saveFolderPickMode;
@property (nonatomic, assign) BOOL completed;
@end

@implementation KiDockPanelSession

- (void)finishWithResult:(KiDockPanelResult)result urls:(NSArray<NSURL *> *)urls {
    if (_completed) return;
    _completed = YES;
    _collisionAlert = nil;
    if (result == KiDockPanelResultCancel && _pendingScopedURLs.count > 0u) {
        [_bridge.securityScopedRegistry releaseURLs:_pendingScopedURLs];
        _pendingScopedURLs = @[];
    } else if (result == KiDockPanelResultOK) {
        _pendingScopedURLs = @[];
    }
    KiDockPanelCompletionBlock cb = _completion;
    _completion = nil;
    if (cb) cb(result, urls ?: @[]);
}

- (void)presentCollisionAlertOnPresenterForFolder:(NSURL *)folder
                                      initialName:(NSString *)fname
                                    acquiredScope:(NSArray<NSURL *> *)acquiredScope
                                         registry:(KiDockSecurityScopedRegistry *)reg
                                      retriesLeft:(NSUInteger)retriesLeft {
    if (_completed) return;
    /* Present directly on _presenter so any unrelated or dismissing modal is waited on cleanly. */
    UIViewController *host = _presenter;
    if (!host || !host.view.window || host.isBeingDismissed) {
        [self finishWithResult:KiDockPanelResultCancel urls:@[]];
        return;
    }
    if (host.presentedViewController != nil) {
        if (retriesLeft == 0u) {
            [self finishWithResult:KiDockPanelResultCancel urls:@[]];
            return;
        }
        __weak KiDockPanelSession *weakSelf = self;
        panel_perform_after_on_main_runloop(0.05, ^{
            [weakSelf presentCollisionAlertOnPresenterForFolder:folder
                                                    initialName:fname
                                                  acquiredScope:acquiredScope
                                                       registry:reg
                                                    retriesLeft:retriesLeft - 1u];
        });
        return;
    }

    UIAlertController *ac = [UIAlertController
        alertControllerWithTitle:@"File Already Exists"
                         message:[NSString stringWithFormat:@"\"%@\" already exists in the chosen folder.", fname]
                  preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = fname;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];

    __weak UIAlertController *weakAC = ac;
    __weak KiDockPanelSession *weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Replace"
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction *a) {
        (void)a;
        KiDockPanelSession *ss = weakSelf;
        if (!ss || ss.completed) return;
        NSString *edited = weakAC.textFields.firstObject.text;
        NSString *chosen = sanitize_save_filename(edited ?: fname);
        NSURL *destFile = [folder URLByAppendingPathComponent:chosen isDirectory:NO];
        /* If user edited the name to a different existing file, re-confirm overwrite after this alert dismisses! */
        if (![chosen isEqualToString:fname] &&
            [[NSFileManager defaultManager] fileExistsAtPath:destFile.path]) {
            ss.collisionAlert = nil;
            panel_perform_on_main_runloop(^{
                [ss presentCollisionAlertOnPresenterForFolder:folder
                                                  initialName:chosen
                                                acquiredScope:acquiredScope
                                                     registry:reg
                                                  retriesLeft:20u];
            });
            return;
        }
        if (acquiredScope.count > 0u) [reg associateDerivedURL:destFile withScopedParentURL:folder];
        [ss finishWithResult:KiDockPanelResultOK urls:@[destFile]];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Keep Both"
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        (void)a;
        KiDockPanelSession *ss = weakSelf;
        if (!ss || ss.completed) return;
        NSString *edited = weakAC.textFields.firstObject.text;
        NSString *chosen = sanitize_save_filename(edited ?: fname);
        NSURL *uniqueURL = [KiDockPanelBridge uniqueSaveURLInFolder:folder fileName:chosen];
        if (acquiredScope.count > 0u) [reg associateDerivedURL:uniqueURL withScopedParentURL:folder];
        [ss finishWithResult:KiDockPanelResultOK urls:@[uniqueURL]];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                           style:UIAlertActionStyleCancel
                                         handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf finishWithResult:KiDockPanelResultCancel urls:@[]];
    }]];

    self.collisionAlert = ac;
    [host presentViewController:ac animated:YES completion:nil];
    if (!ac.presentingViewController) {
        [self finishWithResult:KiDockPanelResultCancel urls:@[]];
    }
}

- (void)promptSaveCollisionForFolder:(NSURL *)folder
                         initialName:(NSString *)fname
                       acquiredScope:(NSArray<NSURL *> *)acquiredScope
                            registry:(KiDockSecurityScopedRegistry *)reg
                 afterDismissingPicker:(nullable UIDocumentPickerViewController *)pickerVC {
    _pendingScopedURLs = acquiredScope ?: @[];
    __weak KiDockPanelSession *weakSelf = self;
    dispatch_block_t show = ^{
        [weakSelf presentCollisionAlertOnPresenterForFolder:folder
                                                initialName:fname
                                              acquiredScope:acquiredScope
                                                   registry:reg
                                                retriesLeft:20u];
    };

    if (pickerVC && pickerVC.presentingViewController) {
        if (pickerVC.isBeingDismissed && pickerVC.transitionCoordinator) {
            __block BOOL fired = NO;
            dispatch_block_t once = ^{ if (!fired) { fired = YES; show(); } };
            [pickerVC.transitionCoordinator animateAlongsideTransition:nil
                                                            completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                (void)ctx;
                panel_perform_on_main_runloop(once);
            }];
            panel_perform_after_on_main_runloop(0.6, once);
            return;
        }
        if (!pickerVC.isBeingDismissed) {
            [pickerVC.presentingViewController dismissViewControllerAnimated:YES completion:show];
            return;
        }
    }
    panel_perform_on_main_runloop(show);
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    /* Guard BEFORE acquiring any security scopes so late callbacks after timeout never leak. */
    if (_completed) return;
    if (urls.count == 0u) {
        [self finishWithResult:KiDockPanelResultCancel urls:@[]];
        return;
    }

    KiDockSecurityScopedRegistry *reg = _bridge.securityScopedRegistry;
    NSArray<NSURL *> *acquired = @[];
    if (!_openAsCopy && reg) {
        if (![reg acquireBatchURLs:urls sandboxRoot:NSHomeDirectory() outAcquiredBatch:&acquired]) {
            [self finishWithResult:KiDockPanelResultCancel urls:@[]];
            return;
        }
    }

    if (_saveFolderPickMode) {
        NSURL *folder = urls.firstObject;
        NSString *fname = sanitize_save_filename(_saveDestinationFileName);
        NSURL *destFile = [folder URLByAppendingPathComponent:fname isDirectory:NO];
        if ([[NSFileManager defaultManager] fileExistsAtPath:destFile.path]) {
            [self promptSaveCollisionForFolder:folder
                                   initialName:fname
                                 acquiredScope:acquired
                                      registry:reg
                         afterDismissingPicker:controller];
            return;
        }
        if (acquired.count > 0u && reg) {
            [reg associateDerivedURL:destFile withScopedParentURL:folder];
        }
        [self finishWithResult:KiDockPanelResultOK urls:@[destFile]];
        return;
    }

    [self finishWithResult:KiDockPanelResultOK urls:urls];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
    [self finishWithResult:KiDockPanelResultCancel urls:@[]];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;
    [self finishWithResult:KiDockPanelResultCancel urls:@[]];
}

@end

static double panel_monotonic_sec(void) {
    static mach_timebase_info_data_t tb;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_timebase_info(&tb);
        if (tb.denom == 0u) { tb.numer = 1u; tb.denom = 1u; }
    });
    return ((double)mach_absolute_time() * (double)tb.numer / (double)tb.denom) / 1e9;
}

#endif /* TARGET_OS_IPHONE */

@implementation KiDockPanelBridge {
#if TARGET_OS_IPHONE
    NSMutableSet<KiDockPanelSession *> *_activeSessions;
    NSUInteger _cancelGeneration;
#endif
}

+ (instancetype)sharedBridge {
    static KiDockPanelBridge *sShared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sShared = [[KiDockPanelBridge alloc] init]; });
    return sShared;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _securityScopedRegistry = [[KiDockSecurityScopedRegistry alloc] init];
#if TARGET_OS_IPHONE
    _activeSessions = [[NSMutableSet alloc] init];
#endif
    return self;
}

+ (NSTimeInterval)normalizedModalTimeoutSeconds:(NSTimeInterval)timeoutSeconds {
    if (!isfinite(timeoutSeconds)) return 30.0;
    if (timeoutSeconds < 1.0) return 1.0;
    if (timeoutSeconds > 300.0) return 300.0;
    return timeoutSeconds;
}

+ (NSURL *)uniqueSaveURLInFolder:(NSURL *)folderURL fileName:(NSString *)fileName {
    NSString *clean = sanitize_save_filename(fileName);
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *direct = [folderURL URLByAppendingPathComponent:clean isDirectory:NO];
    if (![fm fileExistsAtPath:direct.path]) return direct;

    NSString *ext = clean.pathExtension;
    NSString *stem = (ext.length > 0u) ? clean.stringByDeletingPathExtension : clean;
    for (NSUInteger i = 2u; i < 10000u; i++) {
        NSString *candName = (ext.length > 0u)
            ? [NSString stringWithFormat:@"%@ (%lu).%@", stem, (unsigned long)i, ext]
            : [NSString stringWithFormat:@"%@ (%lu)", stem, (unsigned long)i];
        NSURL *cand = [folderURL URLByAppendingPathComponent:candName isDirectory:NO];
        if (![fm fileExistsAtPath:cand.path]) return cand;
    }
    NSString *fallback = (ext.length > 0u)
        ? [NSString stringWithFormat:@"%@-%@.%@", stem, NSUUID.UUID.UUIDString, ext]
        : [NSString stringWithFormat:@"%@-%@", stem, NSUUID.UUID.UUIDString];
    return [folderURL URLByAppendingPathComponent:fallback isDirectory:NO];
}

+ (NSArray<UTType *> *)contentTypesForExtensions:(nullable NSArray<NSString *> *)extensions
                                      utiStrings:(nullable NSArray<NSString *> *)utiStrings
                                  canChooseFiles:(BOOL)canChooseFiles
                                allowDirectories:(BOOL)allowDirectories {
    if (!canChooseFiles && !allowDirectories) return @[];
    NSMutableArray<UTType *> *types = [[NSMutableArray alloc] init];
    NSMutableSet<NSString *> *seen = [[NSMutableSet alloc] init];

    void (^addType)(UTType *) = ^(UTType *t) {
        if (!t || t.identifier.length == 0u || [seen containsObject:t.identifier]) return;
        [seen addObject:t.identifier];
        [types addObject:t];
    };

    if (!canChooseFiles && allowDirectories) {
        addType(UTTypeFolder);
        return [types copy];
    }

    if (canChooseFiles) {
        for (NSString *rawExt in extensions) {
            NSString *ext = [rawExt stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            while ([ext hasPrefix:@"."]) ext = [ext substringFromIndex:1u];
            if (ext.length == 0u) continue;
            if ([ext.lowercaseString isEqualToString:@"app"]) {
                addType(UTTypeApplicationBundle);
                addType(UTTypePackage);
                continue;
            }
            if ([ext.lowercaseString isEqualToString:@"dmg"]) {
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
                UTType *dmg = [UTType typeWithIdentifier:@"com.apple.disk-image-udif"]
                           ?: [UTType typeWithFilenameExtension:@"dmg"];
                addType(dmg ?: UTTypeData);
#endif
                continue;
            }
            UTType *t = [UTType typeWithFilenameExtension:ext];
            addType(t ?: UTTypeData);
        }

        for (NSString *rawUti in utiStrings) {
            NSString *uti = [rawUti stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (uti.length == 0u) continue;
            UTType *t = [UTType typeWithIdentifier:uti];
            if (t) addType(t);
        }

        if (types.count == 0u) {
            addType(UTTypeItem);
        }
    }

    if (allowDirectories) {
        addType(UTTypeFolder);
    }
    return [types copy];
}

+ (NSArray<UTType *> *)contentTypesForExtensions:(nullable NSArray<NSString *> *)extensions
                                      utiStrings:(nullable NSArray<NSString *> *)utiStrings
                                allowDirectories:(BOOL)allowDirectories {
    return [self contentTypesForExtensions:extensions
                                utiStrings:utiStrings
                            canChooseFiles:YES
                          allowDirectories:allowDirectories];
}

- (void)releaseSecurityScopedURLs:(NSArray<NSURL *> *)urls {
    [_securityScopedRegistry releaseURLs:urls];
}

#if TARGET_OS_IPHONE

- (nullable KiDockPanelSession *)beginPanelSessionWithRequest:(KiDockPanelRequest *)request
                                           fromViewController:(UIViewController *)presenter
                                                   completion:(KiDockPanelCompletionBlock)completion {
    if (!request || !presenter || !presenter.view.window || presenter.isBeingDismissed) {
        if (completion) completion(KiDockPanelResultCancel, @[]);
        return nil;
    }

    UIViewController *topPresenter = presenter;
    while (topPresenter.presentedViewController && !topPresenter.presentedViewController.isBeingDismissed) {
        topPresenter = topPresenter.presentedViewController;
    }
    if (topPresenter.isBeingDismissed || topPresenter.isBeingPresented ||
        (topPresenter.presentedViewController && topPresenter.presentedViewController.isBeingDismissed)) {
        if (completion) completion(KiDockPanelResultCancel, @[]);
        return nil;
    }

    KiDockPanelSession *session = [[KiDockPanelSession alloc] init];
    session.bridge = self;
    session.presenter = topPresenter;
    session.openAsCopy = request.openAsCopy;
    __weak KiDockPanelBridge *weakBridge = self;
    __weak KiDockPanelSession *weakSession = session;
    session.completion = ^(KiDockPanelResult res, NSArray<NSURL *> *urls) {
        KiDockPanelBridge *sb = weakBridge;
        KiDockPanelSession *ss = weakSession;
        if (sb && ss) [sb->_activeSessions removeObject:ss];
        if (completion) completion(res, urls);
    };

    UIDocumentPickerViewController *picker = nil;
    if (request.mode == KiDockPanelModeSave) {
        if (request.exportSourceURL) {
            session.openAsCopy = YES;
            picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[request.exportSourceURL]
                                                                           asCopy:YES];
        } else {
            session.openAsCopy = NO;
            session.saveFolderPickMode = YES;
            session.saveDestinationFileName = request.defaultFileName;
            picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder]
                                                                                 asCopy:NO];
            picker.allowsMultipleSelection = NO;
        }
    } else {
        NSArray<UTType *> *types = [KiDockPanelBridge contentTypesForExtensions:request.allowedExtensions
                                                                     utiStrings:request.allowedUTIs
                                                                 canChooseFiles:request.canChooseFiles
                                                               allowDirectories:request.canChooseDirectories];
        if (types.count == 0u) {
            [session finishWithResult:KiDockPanelResultCancel urls:@[]];
            return nil;
        }
        picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types
                                                                             asCopy:request.openAsCopy];
        picker.allowsMultipleSelection = request.allowsMultipleSelection;
    }

    picker.delegate = session;
    picker.shouldShowFileExtensions = YES;
    if (request.initialDirectoryURL) picker.directoryURL = request.initialDirectoryURL;
    picker.presentationController.delegate = session;
    session.picker = picker;
    [_activeSessions addObject:session];

    [topPresenter presentViewController:picker animated:YES completion:nil];
    if (!picker.presentingViewController) {
        [session finishWithResult:KiDockPanelResultCancel urls:@[]];
        return nil;
    }
    return session;
}

- (void)cancelAllActiveSessions {
    dispatch_block_t cancel = ^{
        self->_cancelGeneration++;
        NSArray<KiDockPanelSession *> *sessions = [self->_activeSessions allObjects];
        for (KiDockPanelSession *session in sessions) {
            UIAlertController *ownedAlert = session.collisionAlert;
            if (ownedAlert && ownedAlert.presentingViewController) {
                [ownedAlert.presentingViewController dismissViewControllerAnimated:NO completion:nil];
            }
            UIDocumentPickerViewController *ownedPicker = session.picker;
            if (ownedPicker && ownedPicker.presentingViewController) {
                [ownedPicker.presentingViewController dismissViewControllerAnimated:NO completion:nil];
            }
            [session finishWithResult:KiDockPanelResultCancel urls:@[]];
        }
    };
    if ([NSThread isMainThread]) cancel();
    else panel_perform_on_main_runloop(cancel);
}

- (void)presentPanelWithRequest:(KiDockPanelRequest *)request
             fromViewController:(UIViewController *)presenter
                     completion:(KiDockPanelCompletionBlock)completion {
    dispatch_block_t run = ^{
        NSUInteger startGen = self->_cancelGeneration;
        UIViewController *top = presenter;
        while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) {
            top = top.presentedViewController;
        }
        UIViewController *dismissing = top.presentedViewController;
        if (dismissing && dismissing.isBeingDismissed && dismissing.transitionCoordinator) {
            __block BOOL fired = NO;
            dispatch_block_t resume = ^{
                if (fired) return;
                fired = YES;
                if (self->_cancelGeneration != startGen) {
                    if (completion) completion(KiDockPanelResultCancel, @[]);
                    return;
                }
                (void)[self beginPanelSessionWithRequest:request fromViewController:presenter completion:completion];
            };
            [dismissing.transitionCoordinator animateAlongsideTransition:nil
                                                              completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                (void)ctx;
                panel_perform_on_main_runloop(resume);
            }];
            panel_perform_after_on_main_runloop(1.0, resume);
            return;
        }
        (void)[self beginPanelSessionWithRequest:request fromViewController:presenter completion:completion];
    };
    if ([NSThread isMainThread]) run();
    else panel_perform_on_main_runloop(run);
}

- (KiDockPanelResult)runModalPanelWithRequest:(KiDockPanelRequest *)request
                           fromViewController:(UIViewController *)presenter
                               timeoutSeconds:(NSTimeInterval)timeoutSeconds
                                      outURLs:(NSArray<NSURL *> * _Nullable * _Nullable)outURLs {
    if (outURLs) *outURLs = @[];
    if (!request || !presenter || ![NSThread isMainThread]) return KiDockPanelResultCancel;

    NSTimeInterval clampedTimeout = [KiDockPanelBridge normalizedModalTimeoutSeconds:timeoutSeconds];
    double deadline = panel_monotonic_sec() + clampedTimeout;

    /* Bounded wait if a prior panel is mid-dismissal before presenting the back-to-back panel. */
    double dismissWaitEnd = fmin(deadline, panel_monotonic_sec() + 1.0);
    while (panel_monotonic_sec() < dismissWaitEnd) {
        UIViewController *top = presenter;
        while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) {
            top = top.presentedViewController;
        }
        if (!top.isBeingDismissed && !top.isBeingPresented &&
            !(top.presentedViewController && top.presentedViewController.isBeingDismissed)) {
            break;
        }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.016, true);
    }

    __block BOOL done = NO;
    __block KiDockPanelResult modalResult = KiDockPanelResultCancel;
    __block NSArray<NSURL *> *modalURLs = @[];

    KiDockPanelSession *session =
        [self beginPanelSessionWithRequest:request
                        fromViewController:presenter
                                completion:^(KiDockPanelResult res, NSArray<NSURL *> *urls) {
            modalResult = res;
            modalURLs = [urls copy] ?: @[];
            done = YES;
        }];
    if (!session) return KiDockPanelResultCancel;

    while (!done) {
        if (panel_monotonic_sec() >= deadline) {
            UIAlertController *ownedAlert = session.collisionAlert;
            if (ownedAlert && ownedAlert.presentingViewController) {
                [ownedAlert.presentingViewController dismissViewControllerAnimated:NO completion:nil];
            }
            UIDocumentPickerViewController *ownedPicker = session.picker;
            if (ownedPicker && ownedPicker.presentingViewController) {
                [ownedPicker.presentingViewController dismissViewControllerAnimated:NO completion:nil];
            }
            [session finishWithResult:KiDockPanelResultCancel urls:@[]];
            break;
        }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.016, true);
    }

    if (outURLs) *outURLs = modalURLs;
    return modalResult;
}

#endif /* TARGET_OS_IPHONE */

@end
