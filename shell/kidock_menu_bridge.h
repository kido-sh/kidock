/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Translates macOS guest NSMenu / NSMenuItem hierarchies into native iPadOS
 * UIMenu / UIKeyCommand / UICommand trees with per-scene generation fencing
 * and NSMethodSignature-validated dynamic ObjC dispatch.
 */
#ifndef KIDOCK_SHELL_MENU_BRIDGE_H
#define KIDOCK_SHELL_MENU_BRIDGE_H

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>
#include <stdint.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, KiDockMenuState) {
    KiDockMenuStateOff   = 0,
    KiDockMenuStateOn    = 1,
    KiDockMenuStateMixed = -1,
};

@class KiDockMenuDescriptor;

@interface KiDockMenuItemDescriptor : NSObject

@property (nonatomic, assign, readonly) NSUInteger token;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *keyEquivalent;
@property (nonatomic, assign, readonly) NSUInteger macModifierMask;
@property (nonatomic, assign, readonly) BOOL enabled;
@property (nonatomic, assign, readonly) BOOL hidden;
@property (nonatomic, assign, readonly) BOOL separator;
@property (nonatomic, assign, readonly) KiDockMenuState state;
@property (nonatomic, copy, readonly, nullable) NSString *actionSelectorName;
@property (nonatomic, weak, readonly, nullable) id targetObject;
@property (nonatomic, weak, readonly, nullable) id guestMenuItem;
@property (nonatomic, strong, readonly, nullable) KiDockMenuDescriptor *submenu;

+ (instancetype)separatorItem;
+ (instancetype)itemWithToken:(NSUInteger)token
                        title:(NSString *)title
                keyEquivalent:(nullable NSString *)keyEquivalent
              macModifierMask:(NSUInteger)macModifierMask
                      enabled:(BOOL)enabled
                       hidden:(BOOL)hidden
                        state:(KiDockMenuState)state
           actionSelectorName:(nullable NSString *)actionSelectorName
                       target:(nullable id)target
                guestMenuItem:(nullable id)guestMenuItem
                      submenu:(nullable KiDockMenuDescriptor *)submenu;

@end

@interface KiDockMenuDescriptor : NSObject

@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSArray<KiDockMenuItemDescriptor *> *items;

+ (instancetype)menuWithTitle:(NSString *)title
                        items:(NSArray<KiDockMenuItemDescriptor *> *)items;

@end

typedef void (^KiDockMenuActionHandler)(KiDockMenuItemDescriptor *item);

@interface KiDockMenuBridge : NSObject

@property (nonatomic, copy, readonly) NSString *sceneIdentifier;
@property (nonatomic, assign, readonly) uint64_t menuGeneration;
@property (nonatomic, assign, readonly) NSUInteger rebuildRequestCount;
@property (nonatomic, strong, readonly, nullable) KiDockMenuDescriptor *activeRootMenu;
@property (nonatomic, copy, nullable) KiDockMenuActionHandler actionHandler;

- (instancetype)initWithSceneIdentifier:(nullable NSString *)sceneIdentifier NS_DESIGNATED_INITIALIZER;

/*
 * Snapshot any macOS NSMenu-compatible object via NSMethodSignature-validated
 * dynamic selector introspection. Guards against cycles, depth > 16, and > 2048 items.
 */
+ (nullable KiDockMenuDescriptor *)snapshotFromGuestMenu:(nullable id)nsMenu
                                         tokenMapStorage:(nullable NSMutableDictionary<NSNumber *, KiDockMenuItemDescriptor *> *)tokenMap;

/* Translate a macOS NSMenuItem keyEquivalent into a UIKit key input string (nil if unsupported). */
+ (nullable NSString *)uiKeyInputFromMacKeyEquivalent:(nullable NSString *)keyEquivalent;

/* Translate macOS NSEventModifierFlags bits into UIKeyModifierFlags bits. */
+ (NSInteger)uiModifierFlagsFromMacModifierMask:(NSUInteger)macMask
                                  keyEquivalent:(nullable NSString *)keyEquivalent;

/* Build propertyList payload embedding (sceneIdentifier, menuGeneration, token). */
- (NSDictionary<NSString *, id> *)propertyListForToken:(NSUInteger)token;

/* Install a pre-built descriptor or live guest NSMenu and bump menuGeneration. */
- (void)setRootMenuDescriptor:(nullable KiDockMenuDescriptor *)descriptor;
- (void)setGuestMainMenu:(nullable id)nsMenu;
- (void)clearMenu;

/* Look up and invoke a menu item by token or fenced propertyList dictionary. */
- (nullable KiDockMenuItemDescriptor *)itemForToken:(NSUInteger)token;
- (BOOL)matchesPropertyList:(nullable id)propertyList;
- (BOOL)dispatchActionForToken:(NSUInteger)token;
- (BOOL)dispatchActionForPropertyList:(nullable id)propertyList;

#if TARGET_OS_IPHONE
/* Populate the native iPadOS main menu bar inside UIResponder -buildMenuWithBuilder:. */
- (void)applyToMenuBuilder:(id<UIMenuBuilder>)builder
             commandAction:(SEL)commandAction;

/* Validate (scene, generation, token) on a triggered UICommand / UIKeyCommand and dispatch. */
- (BOOL)handleTriggeredCommand:(UICommand *)command;
#endif

@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_MENU_BRIDGE_H */
