/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Native iPadOS KiDock launcher grid, scrollable app detail card, settings
 * entrypoint, profile-gated importer flow, multi-window scene delegate with
 * transient disconnect preservation, and active-scene menu bar routing.
 */
#import "kidock_shell_app.h"
#import "kidock_settings_vc.h"

NSString *const KiDockLaunchGuestActivityType = @"sh.kido.kidock.launch-guest";
NSString *const KiDockLaunchGuestCatalogIDKey = @"catalogIdentifier";
NSString *const KiDockLaunchGuestBundleIDKey = @"bundleIdentifier";
NSString *const KiDockJITStatusDidChangeNotification = @"KiDockJITStatusDidChangeNotification";

/* Locate a hosted guest VC whether mounted as root, pushed on a nav stack, or presented modally. */
static KiDockGuestHostViewController * _Nullable find_guest_host_in_hierarchy(UIViewController * _Nullable root) {
    UIViewController *cur = root;
    NSUInteger depth = 0u;
    while (cur && depth < 16u) {
        if ([cur isKindOfClass:[KiDockGuestHostViewController class]]) {
            return (KiDockGuestHostViewController *)cur;
        }
        if ([cur isKindOfClass:[UINavigationController class]]) {
            UINavigationController *nav = (UINavigationController *)cur;
            UIViewController *top = nav.topViewController;
            if ([top isKindOfClass:[KiDockGuestHostViewController class]]) {
                return (KiDockGuestHostViewController *)top;
            }
            for (UIViewController *vc in nav.viewControllers) {
                if ([vc isKindOfClass:[KiDockGuestHostViewController class]]) {
                    return (KiDockGuestHostViewController *)vc;
                }
            }
            if (top.presentedViewController && top.presentedViewController != cur.presentedViewController) {
                KiDockGuestHostViewController *nested = find_guest_host_in_hierarchy(top.presentedViewController);
                if (nested) return nested;
            }
        }
        cur = cur.presentedViewController;
        depth++;
    }
    return nil;
}

/* --- KiDockNavigationController --- */

@implementation KiDockNavigationController

- (nullable UIViewController *)childViewControllerForStatusBarHidden {
    return self.topViewController;
}

- (nullable UIViewController *)childViewControllerForStatusBarStyle {
    return self.topViewController;
}

- (nullable UIViewController *)childViewControllerForHomeIndicatorAutoHidden {
    return self.topViewController;
}

- (nullable UIViewController *)childViewControllerForPointerLock {
    return self.topViewController;
}

@end

/* --- KiDockLauncherViewController --- */

@implementation KiDockLauncherViewController
@end

/* --- Shared Alert Helper --- */

static void present_alert_on_vc(UIViewController *rootVC,
                                NSString *title,
                                NSString *message,
                                UIAlertAction * _Nullable extraAction,
                                NSUInteger retriesLeft) {
    if (!rootVC) return;
    UIViewController *host = rootVC.navigationController ? rootVC.navigationController.topViewController : rootVC;
    if (!host) host = rootVC;
    while (host.presentedViewController && !host.presentedViewController.isBeingDismissed) {
        host = host.presentedViewController;
    }
    if (!host.view.window || host.isBeingDismissed || host.isBeingPresented ||
        (host.presentedViewController && host.presentedViewController.isBeingDismissed)) {
        if (retriesLeft == 0u) return;
        UIViewController *dismissing = host.presentedViewController;
        if (dismissing && dismissing.isBeingDismissed && dismissing.transitionCoordinator) {
            [dismissing.transitionCoordinator animateAlongsideTransition:nil
                                                              completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                (void)ctx;
                dispatch_async(dispatch_get_main_queue(), ^{
                    present_alert_on_vc(rootVC, title, message, extraAction, retriesLeft - 1u);
                });
            }];
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.20 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            present_alert_on_vc(rootVC, title, message, extraAction, retriesLeft - 1u);
        });
        return;
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:message
                                                         preferredStyle:UIAlertControllerStyleAlert];
    if (extraAction) [ac addAction:extraAction];
    [ac addAction:[UIAlertAction actionWithTitle:(extraAction ? @"Cancel" : @"OK")
                                           style:UIAlertActionStyleCancel
                                         handler:nil]];
    [host presentViewController:ac animated:YES completion:nil];
}

/* --- KiDockShellSceneDelegate --- */

@implementation KiDockShellSceneDelegate {
    __weak KiDockLauncherViewController *_launcherVC;
}

static KiDockAppEntry *resolve_entry_from_activity(NSUserActivity *act, KiDockAppCatalog *catalog) {
    if (!act || ![act.activityType isEqualToString:KiDockLaunchGuestActivityType]) return nil;
    NSString *catID = [act.userInfo[KiDockLaunchGuestCatalogIDKey] isKindOfClass:[NSString class]]
                          ? (NSString *)act.userInfo[KiDockLaunchGuestCatalogIDKey] : nil;
    NSString *bid = [act.userInfo[KiDockLaunchGuestBundleIDKey] isKindOfClass:[NSString class]]
                        ? (NSString *)act.userInfo[KiDockLaunchGuestBundleIDKey] : nil;
    if (catID.length > 0u) {
        KiDockAppEntry *e = [catalog appWithCatalogIdentifierFast:catID expectedBundleIdentifier:bid];
        if (e) return e;
    }
    return bid.length > 0u ? [catalog appWithBundleIdentifier:bid] : nil;
}

- (void)scene:(UIScene *)scene
willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *ws = (UIWindowScene *)scene;
    UIWindow *win = [[UIWindow alloc] initWithWindowScene:ws];

    KiDockAppCatalog *catalog = [KiDockAppCatalog defaultCatalog];
    id<KiDockRuntimeHostDelegate> runtime = [KiDockShellAppDelegate sharedRuntimeDelegate];

    /* Reclaim a live guest preserved across transient background scene disconnect. */
    KiDockGuestHostViewController *retained =
        [KiDockShellAppDelegate takeDetachedGuestHostForSceneSessionIdentifier:session.persistentIdentifier];
    if (retained && retained.isGuestSessionLive) {
        if (retained.dedicatedSceneHost) {
            if (retained.presentingViewController) {
                [retained.presentingViewController dismissViewControllerAnimated:NO completion:nil];
            }
            win.rootViewController = retained;
            ws.title = retained.appEntry.displayName;
            ws.activationConditions.canActivateForTargetContentIdentifierPredicate =
                [NSPredicate predicateWithValue:NO];
            [win makeKeyAndVisible];
            self.window = win;
            [retained reattachAfterSceneReconnect];
        } else {
            KiDockLauncherViewController *launcher =
                [[KiDockLauncherViewController alloc] initWithCatalog:catalog runtimeDelegate:runtime];
            _launcherVC = launcher;
            KiDockNavigationController *nav =
                [[KiDockNavigationController alloc] initWithRootViewController:launcher];
            nav.navigationBarHidden = YES;
            win.rootViewController = nav;
            ws.title = @"KiDock";
            [win makeKeyAndVisible];
            self.window = win;
            dispatch_block_t presentRetained = ^{
                retained.modalPresentationStyle = UIModalPresentationFullScreen;
                retained.modalPresentationCapturesStatusBarAppearance = YES;
                [nav presentViewController:retained animated:NO completion:^{
                    [retained reattachAfterSceneReconnect];
                }];
            };
            if (retained.presentingViewController) {
                [retained.presentingViewController dismissViewControllerAnimated:NO completion:presentRetained];
            } else {
                presentRetained();
            }
        }
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER || KIDOCK_ENABLE_JIT_AUTODETECT
        if (connectionOptions.URLContexts.count > 0u) {
            [self handleIncomingURLContexts:connectionOptions.URLContexts];
        }
#endif
        return;
    }

    KiDockAppEntry *directEntry = nil;
    for (NSUserActivity *act in connectionOptions.userActivities) {
        directEntry = resolve_entry_from_activity(act, catalog);
        if (directEntry) break;
    }
    if (!directEntry) {
        const char *autoApp = getenv("KIDOCK_AUTOLAUNCH_APP");
        if (autoApp && autoApp[0] != '\0') {
            NSString *want = [NSString stringWithUTF8String:autoApp];
            for (KiDockAppEntry *cand in [catalog listInstalledApps]) {
                if ([cand.bundleURL.lastPathComponent isEqualToString:want] ||
                    [cand.bundleIdentifier isEqualToString:want] ||
                    [cand.displayName isEqualToString:want]) {
                    directEntry = cand;
                    break;
                }
            }
        }
    }
    if (!directEntry && session.stateRestorationActivity) {
        directEntry = resolve_entry_from_activity(session.stateRestorationActivity, catalog);
    }

    if (directEntry) {
        KiDockGuestHostViewController *host =
            [[KiDockGuestHostViewController alloc] initWithAppEntry:directEntry
                                                    runtimeDelegate:runtime];
        host.dedicatedSceneHost = YES;
        host.attachedSceneSessionID = session.persistentIdentifier;
        win.rootViewController = host;
        ws.title = directEntry.displayName;
        ws.activationConditions.canActivateForTargetContentIdentifierPredicate =
            [NSPredicate predicateWithValue:NO];
    } else {
        KiDockLauncherViewController *launcher =
            [[KiDockLauncherViewController alloc] initWithCatalog:catalog runtimeDelegate:runtime];
        _launcherVC = launcher;
        KiDockNavigationController *nav =
            [[KiDockNavigationController alloc] initWithRootViewController:launcher];
        nav.navigationBarHidden = YES;
        win.rootViewController = nav;
        ws.title = @"KiDock";
    }
    [win makeKeyAndVisible];
    self.window = win;

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER || KIDOCK_ENABLE_JIT_AUTODETECT
    if (connectionOptions.URLContexts.count > 0u) {
        [self handleIncomingURLContexts:connectionOptions.URLContexts];
    }
#endif
}

- (nullable NSUserActivity *)stateRestorationActivityForScene:(UIScene *)scene {
    (void)scene;
    KiDockGuestHostViewController *host = find_guest_host_in_hierarchy(self.window.rootViewController);
    /* Only record state restoration for genuinely live guest sessions (never failed or exited hosts). */
    if (!host || !host.appEntry || !host.isGuestSessionLive) return nil;
    NSUserActivity *act = [[NSUserActivity alloc] initWithActivityType:KiDockLaunchGuestActivityType];
    act.title = host.appEntry.displayName;
    act.userInfo = @{
        KiDockLaunchGuestCatalogIDKey: host.appEntry.catalogIdentifier ?: @"",
        KiDockLaunchGuestBundleIDKey: host.appEntry.bundleIdentifier ?: @"",
    };
    return act;
}

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER || KIDOCK_ENABLE_JIT_AUTODETECT
- (void)handleIncomingURLContexts:(NSSet<UIOpenURLContext *> *)urlContexts {
    NSMutableArray<NSURL *> *urls = [NSMutableArray arrayWithCapacity:urlContexts.count];
    for (UIOpenURLContext *ctx in urlContexts) {
        NSURL *url = ctx.URL;
        if (!url) continue;
#if KIDOCK_ENABLE_JIT_AUTODETECT
        if ([[url.scheme lowercaseString] isEqualToString:@"kidock"]) {
            NSString *host = [url.host lowercaseString] ?: @"";
            NSString *path = [url.path lowercaseString] ?: @"";
            if ([host isEqualToString:@"reprobe-jit"] || [path isEqualToString:@"/reprobe-jit"]) {
                id<KiDockRuntimeHostDelegate> del =
                    _launcherVC.runtimeDelegate ?: [KiDockShellAppDelegate sharedRuntimeDelegate];
                if ([del respondsToSelector:@selector(kidockShellReprobeJITStatusWithCSFlags:)]) {
                    (void)[del kidockShellReprobeJITStatusWithCSFlags:NULL];
                }
                [[NSNotificationCenter defaultCenter]
                    postNotificationName:KiDockJITStatusDidChangeNotification object:nil];
                continue;
            }
        }
#endif
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
        if (url.isFileURL) [urls addObject:url];
#endif
    }
#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
    if (urls.count > 0u) {
        UIViewController *presenter = _launcherVC ?: self.window.rootViewController;
        KiDockAppCatalog *catalog = _launcherVC.catalog ?: [KiDockAppCatalog defaultCatalog];
        [KiDockShellAppDelegate importExternalURLs:urls
                             requiresSecurityScope:YES
                                           catalog:catalog
                                   runtimeDelegate:_launcherVC.runtimeDelegate
                                         presenter:presenter];
    }
#endif
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
    (void)scene;
    [self handleIncomingURLContexts:URLContexts];
}
#endif

- (void)sceneDidDisconnect:(UIScene *)scene {
    NSString *sessionID = scene.session.persistentIdentifier;
    KiDockGuestHostViewController *host = find_guest_host_in_hierarchy(self.window.rootViewController);
    if (!host) return;

    if (host.isGuestSessionLive && !host.isExplicitCloseRequested && sessionID.length > 0u) {
        /* Transient OS background scene reclamation: preserve live runtime until reconnect or discard. */
        [host detachForTransientSceneDisconnect];
        if (!host.dedicatedSceneHost && host.presentingViewController) {
            [host.presentingViewController dismissViewControllerAnimated:NO completion:nil];
        }
        [KiDockShellAppDelegate retainDetachedGuestHost:host forSceneSessionIdentifier:sessionID];
    } else {
        if (sessionID.length > 0u) {
            [KiDockShellAppDelegate discardDetachedGuestHostForSceneSessionIdentifier:sessionID];
        }
        [host teardownGuestIfNeeded];
    }
}

@end

/* --- KiDockShellAppDelegate --- */

static __weak id<KiDockRuntimeHostDelegate> gSharedRuntimeDelegate = nil;
static __weak KiDockMenuBridge *gActiveMenuBridge = nil;
static NSHashTable<KiDockGuestHostViewController *> *gActiveGuestHosts = nil;
static NSMutableDictionary<NSString *, KiDockGuestHostViewController *> *gDetachedGuestHosts = nil;
static NSMutableSet<NSString *> *gActiveCacheCleanups = nil;

static NSHashTable<KiDockGuestHostViewController *> *active_guest_hosts(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gActiveGuestHosts = [NSHashTable weakObjectsHashTable]; });
    return gActiveGuestHosts;
}

static NSMutableDictionary<NSString *, KiDockGuestHostViewController *> *detached_guest_hosts(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gDetachedGuestHosts = [[NSMutableDictionary alloc] init]; });
    return gDetachedGuestHosts;
}

static NSMutableSet<NSString *> *active_cache_cleanups(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gActiveCacheCleanups = [[NSMutableSet alloc] init]; });
    return gActiveCacheCleanups;
}

@implementation KiDockShellAppDelegate

+ (void)setSharedRuntimeDelegate:(nullable id<KiDockRuntimeHostDelegate>)d { gSharedRuntimeDelegate = d; }
+ (nullable id<KiDockRuntimeHostDelegate>)sharedRuntimeDelegate { return gSharedRuntimeDelegate; }
+ (nullable KiDockMenuBridge *)activeMenuBridge { return gActiveMenuBridge; }

+ (void)setActiveMenuBridge:(nullable KiDockMenuBridge *)bridge {
    if (gActiveMenuBridge == bridge) return;
    gActiveMenuBridge = bridge;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[UIMenuSystem mainSystem] setNeedsRebuild];
    });
}

+ (void)clearActiveMenuBridgeIfMatching:(KiDockMenuBridge *)bridge {
    if (!bridge || gActiveMenuBridge != bridge) return;
    gActiveMenuBridge = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[UIMenuSystem mainSystem] setNeedsRebuild];
    });
}

+ (void)registerActiveGuestHost:(KiDockGuestHostViewController *)host {
    if (!host) return;
    @synchronized(active_guest_hosts()) { [active_guest_hosts() addObject:host]; }
}

+ (void)unregisterActiveGuestHost:(KiDockGuestHostViewController *)host {
    if (!host) return;
    @synchronized(active_guest_hosts()) { [active_guest_hosts() removeObject:host]; }
}

+ (void)retainDetachedGuestHost:(KiDockGuestHostViewController *)host
      forSceneSessionIdentifier:(NSString *)sessionID {
    if (!host || sessionID.length == 0u) return;
    @synchronized(detached_guest_hosts()) {
        detached_guest_hosts()[sessionID] = host;
    }
}

+ (nullable KiDockGuestHostViewController *)takeDetachedGuestHostForSceneSessionIdentifier:(NSString *)sessionID {
    if (sessionID.length == 0u) return nil;
    @synchronized(detached_guest_hosts()) {
        KiDockGuestHostViewController *host = detached_guest_hosts()[sessionID];
        if (host) [detached_guest_hosts() removeObjectForKey:sessionID];
        return host;
    }
}

+ (void)discardDetachedGuestHostForSceneSessionIdentifier:(NSString *)sessionID {
    if (sessionID.length == 0u) return;
    KiDockGuestHostViewController *host = [self takeDetachedGuestHostForSceneSessionIdentifier:sessionID];
    if (host) {
        [host teardownGuestIfNeeded];
    }
}

+ (BOOL)isAppCurrentlyRunning:(KiDockAppEntry *)entry {
    if (!entry) return NO;
    @synchronized(active_guest_hosts()) {
        for (KiDockGuestHostViewController *h in active_guest_hosts()) {
            if (!h.isLaunchInFlightOrLive) continue;
            if ([h.appEntry.catalogIdentifier isEqualToString:entry.catalogIdentifier] ||
                [h.appEntry.bundleIdentifier isEqualToString:entry.bundleIdentifier]) {
                return YES;
            }
        }
    }
    @synchronized(detached_guest_hosts()) {
        for (KiDockGuestHostViewController *h in detached_guest_hosts().allValues) {
            if (!h.isLaunchInFlightOrLive) continue;
            if ([h.appEntry.catalogIdentifier isEqualToString:entry.catalogIdentifier] ||
                [h.appEntry.bundleIdentifier isEqualToString:entry.bundleIdentifier]) {
                return YES;
            }
        }
    }
    return NO;
}

+ (BOOL)beginCacheCleanupForBundleIdentifier:(NSString *)bundleIdentifier {
    if (bundleIdentifier.length == 0u) return NO;
    @synchronized(active_cache_cleanups()) {
        /* Reject cleanup if already cleaning or if any active/verifying host matches this bundle. */
        if ([active_cache_cleanups() containsObject:bundleIdentifier]) return NO;
        @synchronized(active_guest_hosts()) {
            for (KiDockGuestHostViewController *h in active_guest_hosts()) {
                if (h.isLaunchInFlightOrLive &&
                    [h.appEntry.bundleIdentifier isEqualToString:bundleIdentifier]) {
                    return NO;
                }
            }
        }
        @synchronized(detached_guest_hosts()) {
            for (KiDockGuestHostViewController *h in detached_guest_hosts().allValues) {
                if (h.isLaunchInFlightOrLive &&
                    [h.appEntry.bundleIdentifier isEqualToString:bundleIdentifier]) {
                    return NO;
                }
            }
        }
        [active_cache_cleanups() addObject:bundleIdentifier];
        return YES;
    }
}

+ (void)endCacheCleanupForBundleIdentifier:(NSString *)bundleIdentifier {
    if (bundleIdentifier.length == 0u) return;
    @synchronized(active_cache_cleanups()) {
        [active_cache_cleanups() removeObject:bundleIdentifier];
    }
}

+ (BOOL)isCacheCleanupActiveForBundleIdentifier:(nullable NSString *)bundleIdentifier {
    if (bundleIdentifier.length == 0u) return NO;
    @synchronized(active_cache_cleanups()) {
        return [active_cache_cleanups() containsObject:bundleIdentifier];
    }
}

+ (BOOL)tryBeginGuestLaunchForHost:(KiDockGuestHostViewController *)host {
    if (!host) return NO;
    NSString *bid = host.appEntry.bundleIdentifier;
    @synchronized(active_cache_cleanups()) {
        if (bid.length > 0u && [active_cache_cleanups() containsObject:bid]) {
            return NO;
        }
        @synchronized(active_guest_hosts()) {
            [active_guest_hosts() addObject:host];
        }
        return YES;
    }
}

+ (void)presentAlertOnController:(nullable UIViewController *)rootVC
                           title:(NSString *)title
                         message:(NSString *)message
                   confirmAction:(nullable UIAlertAction *)extraAction {
    if (!rootVC) return;
    dispatch_block_t show = ^{ present_alert_on_vc(rootVC, title, message, extraAction, 6u); };
    if ([NSThread isMainThread]) show();
    else dispatch_async(dispatch_get_main_queue(), show);
}

#if KIDOCK_ENABLE_EXTERNAL_IMPORTER
+ (void)importExternalURLs:(NSArray<NSURL *> *)urls
     requiresSecurityScope:(BOOL)requiresScope
                   catalog:(KiDockAppCatalog *)catalog
           runtimeDelegate:(nullable id<KiDockRuntimeHostDelegate>)runtimeDelegate
                 presenter:(nullable UIViewController *)presenter {
    if (urls.count == 0u || !catalog) return;
    __weak UIViewController *weakPresenter = presenter;
    id<KiDockRuntimeHostDelegate> activeDel = runtimeDelegate ?: gSharedRuntimeDelegate;
    BOOL useRuntimePipeline =
        [activeDel respondsToSelector:@selector(kidockShellImportStagedPackageAtURL:kind:completion:)];
    __weak id<KiDockRuntimeHostDelegate> weakDelegate = activeDel;

    dispatch_async(catalog.ioQueue, ^{
        for (NSURL *url in urls) {
            BOOL scoped = requiresScope ? [url startAccessingSecurityScopedResource] : NO;
            KiDockImportKind kind = KiDockImportKindUnknown;
            NSError *err = nil;
            NSURL *staged = useRuntimePipeline
                                ? [catalog stageImportedURLToPrivateWorkspace:url outKind:&kind error:&err]
                                : [catalog stageImportedURL:url outKind:&kind error:&err];
            if (scoped) [url stopAccessingSecurityScopedResource];

            if (!staged) {
                NSString *msg = err.localizedDescription ?: @"Invalid package";
                dispatch_async(dispatch_get_main_queue(), ^{
                    present_alert_on_vc(weakPresenter, @"Import Failed", msg, nil, 6u);
                });
                continue;
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                id<KiDockRuntimeHostDelegate> del = weakDelegate ?: gSharedRuntimeDelegate;
                if (useRuntimePipeline &&
                    [del respondsToSelector:@selector(kidockShellImportStagedPackageAtURL:kind:completion:)]) {
                    [del kidockShellImportStagedPackageAtURL:staged kind:kind
                                                  completion:^(BOOL ok, NSString * _Nullable msg) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [[NSNotificationCenter defaultCenter]
                                postNotificationName:KiDockCatalogDidChangeNotification object:catalog];
                            if (!ok) {
                                present_alert_on_vc(weakPresenter, @"Import Failed",
                                                    msg ?: @"Package conversion failed", nil, 6u);
                            }
                        });
                    }];
                } else {
                    if (useRuntimePipeline) {
                        [[NSFileManager defaultManager] removeItemAtURL:staged.URLByDeletingLastPathComponent
                                                                  error:nil];
                        present_alert_on_vc(weakPresenter, @"Import Failed",
                                            @"Runtime import pipeline is unavailable.", nil, 6u);
                        return;
                    }
                    [[NSNotificationCenter defaultCenter]
                        postNotificationName:KiDockCatalogDidChangeNotification object:catalog];
                    if (kind != KiDockImportKindAppBundle) {
                        present_alert_on_vc(weakPresenter, @"Archive Copied",
                                            @"Package copied to Imports; attach runtime importer to unpack.",
                                            nil, 6u);
                    }
                }
            });
        }
    });
}

+ (void)importExternalURLs:(NSArray<NSURL *> *)urls
     requiresSecurityScope:(BOOL)requiresScope
                   catalog:(KiDockAppCatalog *)catalog
                 presenter:(nullable UIViewController *)presenter {
    [self importExternalURLs:urls
       requiresSecurityScope:requiresScope
                     catalog:catalog
             runtimeDelegate:nil
                   presenter:presenter];
}
#endif

- (BOOL)application:(UIApplication *)application
didFinishLaunchingWithOptions:(nullable NSDictionary<UIApplicationLaunchOptionsKey, id> *)launchOptions {
    (void)application; (void)launchOptions;
    [[KiDockMemoryGuard sharedGuard] startMonitoring];
    return YES;
}

- (void)application:(UIApplication *)application
didDiscardSceneSessions:(NSSet<UISceneSession *> *)sceneSessions {
    (void)application;
    for (UISceneSession *session in sceneSessions) {
        NSString *sid = session.persistentIdentifier;
        if (sid.length == 0u) continue;
        [KiDockShellAppDelegate discardDetachedGuestHostForSceneSessionIdentifier:sid];
        NSArray<KiDockGuestHostViewController *> *matching = nil;
        @synchronized(active_guest_hosts()) {
            NSMutableArray<KiDockGuestHostViewController *> *tmp = [NSMutableArray array];
            for (KiDockGuestHostViewController *h in active_guest_hosts()) {
                if ([h.attachedSceneSessionID isEqualToString:sid]) {
                    [tmp addObject:h];
                }
            }
            matching = [tmp copy];
        }
        for (KiDockGuestHostViewController *h in matching) {
            [h teardownGuestIfNeeded];
        }
    }
}

- (void)applicationWillTerminate:(UIApplication *)application {
    (void)application;
    NSArray<KiDockGuestHostViewController *> *detached = nil;
    @synchronized(detached_guest_hosts()) {
        detached = [detached_guest_hosts().allValues copy];
        [detached_guest_hosts() removeAllObjects];
    }
    for (KiDockGuestHostViewController *h in detached) {
        [h teardownGuestIfNeeded];
    }
    [[KiDockMemoryGuard sharedGuard] stopMonitoring];
    [[KiDockPanelBridge sharedBridge].securityScopedRegistry releaseAll];
}

- (UISceneConfiguration *)application:(UIApplication *)application
configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                              options:(UISceneConnectionOptions *)options {
    (void)application; (void)options;
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                                               sessionRole:connectingSceneSession.role];
    cfg.delegateClass = [KiDockShellSceneDelegate class];
    return cfg;
}

- (void)buildMenuWithBuilder:(id<UIMenuBuilder>)builder {
    [super buildMenuWithBuilder:builder];
    if (builder.system == [UIMenuSystem mainSystem]) {
        UIKeyCommand *menuCmd = [UIKeyCommand commandWithTitle:@"Toggle Controls"
                                                         image:nil
                                                        action:@selector(kidockToggleControlPopover:)
                                                         input:@"k"
                                                 modifierFlags:(UIKeyModifierCommand | UIKeyModifierAlternate)
                                                  propertyList:nil];
        UIKeyCommand *lockCmd = [UIKeyCommand commandWithTitle:@"Toggle Pointer Lock"
                                                         image:nil
                                                        action:@selector(kidockTogglePointerLockCommand:)
                                                         input:@"l"
                                                 modifierFlags:(UIKeyModifierCommand | UIKeyModifierAlternate)
                                                  propertyList:nil];
        UIKeyCommand *closeCmd = [UIKeyCommand commandWithTitle:@"Close Guest App"
                                                          image:nil
                                                         action:@selector(kidockCloseGuestCommand:)
                                                          input:@"w"
                                                  modifierFlags:(UIKeyModifierCommand | UIKeyModifierAlternate)
                                                   propertyList:nil];
        UIMenu *controlsMenu = [UIMenu menuWithTitle:@"KiDock Controls"
                                               image:nil
                                          identifier:@"sh.kido.kidock.controls-menu"
                                             options:UIMenuOptionsDisplayInline
                                            children:@[menuCmd, lockCmd, closeCmd]];
        [builder insertChildMenu:controlsMenu atStartOfMenuForIdentifier:UIMenuApplication];
    }
    KiDockMenuBridge *active = gActiveMenuBridge;
    if (active) {
        [active applyToMenuBuilder:builder commandAction:@selector(kidockHandleGuestMenuCommand:)];
    }
}

/*
 * Commands route strictly via the focused scene's KiDockGuestHostViewController
 * responder chain (never via an AppDelegate fallback that could cross Split View scenes).
 */
@end
