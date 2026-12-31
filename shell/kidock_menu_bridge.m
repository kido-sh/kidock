/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * macOS NSMenu -> native iPadOS UIMenu / UIKeyCommand / UICommand bridge
 * with NSMethodSignature ABI validation and per-scene generation fencing.
 */
#import "kidock_menu_bridge.h"

#import <objc/message.h>
#include <string.h>

static NSUInteger const kKiDockMenuMaxDepth = 16u;
static NSUInteger const kKiDockMenuMaxItems = 2048u;
static NSString *const kKiDockMenuSceneKey = @"kidockMenuScene";
static NSString *const kKiDockMenuGenKey = @"kidockMenuGen";
static NSString *const kKiDockMenuTokenKey = @"kidockMenuToken";

static NSUInteger const kMacModCapsLock   = 1u << 16;
static NSUInteger const kMacModShift      = 1u << 17;
static NSUInteger const kMacModControl    = 1u << 18;
static NSUInteger const kMacModOption     = 1u << 19;
static NSUInteger const kMacModCommand    = 1u << 20;
static NSUInteger const kMacModNumericPad = 1u << 21;

@implementation KiDockMenuItemDescriptor

+ (instancetype)separatorItem {
    KiDockMenuItemDescriptor *d = [[KiDockMenuItemDescriptor alloc] init];
    d->_token = 0u;
    d->_title = @"";
    d->_keyEquivalent = @"";
    d->_separator = YES;
    return d;
}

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
                      submenu:(nullable KiDockMenuDescriptor *)submenu {
    KiDockMenuItemDescriptor *d = [[KiDockMenuItemDescriptor alloc] init];
    d->_token = token;
    d->_title = [title copy] ?: @"";
    d->_keyEquivalent = [keyEquivalent copy] ?: @"";
    d->_macModifierMask = macModifierMask;
    d->_enabled = enabled;
    d->_hidden = hidden;
    d->_separator = NO;
    d->_state = state;
    d->_actionSelectorName = [actionSelectorName copy];
    d->_targetObject = target;
    d->_guestMenuItem = guestMenuItem;
    d->_submenu = submenu;
    return d;
}

@end

@implementation KiDockMenuDescriptor

+ (instancetype)menuWithTitle:(NSString *)title
                        items:(NSArray<KiDockMenuItemDescriptor *> *)items {
    KiDockMenuDescriptor *m = [[KiDockMenuDescriptor alloc] init];
    m->_title = [title copy] ?: @"";
    m->_items = [items copy] ?: @[];
    return m;
}

@end

/* Strip ObjC type qualifiers (const/in/out/inout/bycopy/byref/oneway) to inspect encoding. */
static const char *strip_type_qualifiers(const char *enc) {
    if (!enc) return "";
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V') {
        enc++;
    }
    return enc;
}

static char base_encoding_char(const char *enc) {
    return *strip_type_qualifiers(enc);
}

static BOOL encoding_is_exact_object(const char *enc) {
    const char *s = strip_type_qualifiers(enc);
    return (s[0] == '@' && s[1] == '\0');
}

static BOOL encoding_is_object_or_class(const char *enc) {
    const char *s = strip_type_qualifiers(enc);
    return (s[0] == '@' && s[1] == '\0') || (s[0] == '#' && s[1] == '\0');
}

static NSMethodSignature *validated_getter_sig(id obj, SEL sel) {
    if (!obj || !sel || ![obj respondsToSelector:sel]) return nil;
    NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
    if (!sig || sig.numberOfArguments != 2u) return nil;
    return sig;
}

static id safe_id_prop(id obj, SEL sel) {
    NSMethodSignature *sig = validated_getter_sig(obj, sel);
    if (!sig || !encoding_is_object_or_class(sig.methodReturnType)) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static NSString *safe_string_prop(id obj, SEL sel) {
    id v = safe_id_prop(obj, sel);
    return [v isKindOfClass:[NSString class]] ? (NSString *)v : @"";
}

static BOOL safe_bool_prop(id obj, SEL sel, BOOL fallback) {
    NSMethodSignature *sig = validated_getter_sig(obj, sel);
    if (!sig) return fallback;
    switch (base_encoding_char(sig.methodReturnType)) {
        case 'B': return ((bool (*)(id, SEL))objc_msgSend)(obj, sel) ? YES : NO;
        case 'c': return ((signed char (*)(id, SEL))objc_msgSend)(obj, sel) != 0 ? YES : NO;
        case 'C': return ((unsigned char (*)(id, SEL))objc_msgSend)(obj, sel) != 0u ? YES : NO;
        case 'i': return ((int (*)(id, SEL))objc_msgSend)(obj, sel) != 0 ? YES : NO;
        case 'I': return ((unsigned int (*)(id, SEL))objc_msgSend)(obj, sel) != 0u ? YES : NO;
        case 'l': return ((long (*)(id, SEL))objc_msgSend)(obj, sel) != 0L ? YES : NO;
        case 'q': return ((long long (*)(id, SEL))objc_msgSend)(obj, sel) != 0LL ? YES : NO;
        default:  return fallback;
    }
}

static NSInteger safe_int_prop(id obj, SEL sel, NSInteger fallback) {
    NSMethodSignature *sig = validated_getter_sig(obj, sel);
    if (!sig) return fallback;
    switch (base_encoding_char(sig.methodReturnType)) {
        case 'B': return ((bool (*)(id, SEL))objc_msgSend)(obj, sel) ? 1 : 0;
        case 'c': return (NSInteger)((signed char (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'C': return (NSInteger)((unsigned char (*)(id, SEL))objc_msgSend)(obj, sel);
        case 's': return (NSInteger)((short (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'S': return (NSInteger)((unsigned short (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'i': return (NSInteger)((int (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'I': return (NSInteger)((unsigned int (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'l': return (NSInteger)((long (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'q': return (NSInteger)((long long (*)(id, SEL))objc_msgSend)(obj, sel);
        default:  return fallback;
    }
}

static NSUInteger safe_uint_prop(id obj, SEL sel, NSUInteger fallback) {
    NSMethodSignature *sig = validated_getter_sig(obj, sel);
    if (!sig) return fallback;
    switch (base_encoding_char(sig.methodReturnType)) {
        case 'B': return ((bool (*)(id, SEL))objc_msgSend)(obj, sel) ? 1u : 0u;
        case 'C': return (NSUInteger)((unsigned char (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'S': return (NSUInteger)((unsigned short (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'I': return (NSUInteger)((unsigned int (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'L': return (NSUInteger)((unsigned long (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'Q': return (NSUInteger)((unsigned long long (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'i': return (NSUInteger)((int (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'l': return (NSUInteger)((long (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'q': return (NSUInteger)((long long (*)(id, SEL))objc_msgSend)(obj, sel);
        default:  return fallback;
    }
}

static SEL safe_sel_prop(id obj, SEL sel) {
    NSMethodSignature *sig = validated_getter_sig(obj, sel);
    if (!sig || base_encoding_char(sig.methodReturnType) != ':') return NULL;
    return ((SEL (*)(id, SEL))objc_msgSend)(obj, sel);
}

typedef struct {
    NSUInteger next_token;
    NSUInteger total_items;
} kidock_menu_walk_ctx_t;

static KiDockMenuDescriptor *snapshot_menu_recursive(
    id nsMenu, NSUInteger depth, BOOL parentEnabled, NSHashTable *visited,
    NSMutableDictionary<NSNumber *, KiDockMenuItemDescriptor *> *tokenMap,
    kidock_menu_walk_ctx_t *ctx
) {
    if (!nsMenu || depth > kKiDockMenuMaxDepth || ctx->total_items >= kKiDockMenuMaxItems) return nil;
    if ([visited containsObject:nsMenu]) return nil;
    [visited addObject:nsMenu];

    NSString *menuTitle = safe_string_prop(nsMenu, @selector(title));
    id rawItems = safe_id_prop(nsMenu, @selector(itemArray));
    NSArray *itemArray = [rawItems isKindOfClass:[NSArray class]] ? (NSArray *)rawItems : @[];
    NSMutableArray<KiDockMenuItemDescriptor *> *items = [NSMutableArray arrayWithCapacity:itemArray.count];

    for (id rawItem in itemArray) {
        if (ctx->total_items >= kKiDockMenuMaxItems) break;
        ctx->total_items++;
        if (safe_bool_prop(rawItem, @selector(isSeparatorItem), NO)) {
            [items addObject:[KiDockMenuItemDescriptor separatorItem]];
            continue;
        }

        NSString *title = safe_string_prop(rawItem, @selector(title));
        NSString *keyEq = safe_string_prop(rawItem, @selector(keyEquivalent));
        NSUInteger modMask = safe_uint_prop(rawItem, @selector(keyEquivalentModifierMask), kMacModCommand);
        BOOL enabled = parentEnabled && safe_bool_prop(rawItem, @selector(isEnabled), YES);
        BOOL hidden = safe_bool_prop(rawItem, @selector(isHidden), NO);
        NSInteger rawState = safe_int_prop(rawItem, @selector(state), 0);
        KiDockMenuState st = (rawState > 0) ? KiDockMenuStateOn : ((rawState < 0) ? KiDockMenuStateMixed : KiDockMenuStateOff);

        SEL actSel = safe_sel_prop(rawItem, @selector(action));
        NSString *actName = actSel ? NSStringFromSelector(actSel) : nil;
        id target = safe_id_prop(rawItem, @selector(target));

        id rawSub = safe_id_prop(rawItem, @selector(submenu));
        KiDockMenuDescriptor *sub = rawSub
            ? snapshot_menu_recursive(rawSub, depth + 1u, enabled, visited, tokenMap, ctx)
            : nil;

        NSUInteger tok = ++ctx->next_token;
        KiDockMenuItemDescriptor *desc = [KiDockMenuItemDescriptor itemWithToken:tok
                                                                           title:title
                                                                   keyEquivalent:keyEq
                                                                 macModifierMask:modMask
                                                                         enabled:enabled
                                                                          hidden:hidden
                                                                           state:st
                                                              actionSelectorName:actName
                                                                          target:target
                                                                   guestMenuItem:rawItem
                                                                         submenu:sub];
        [items addObject:desc];
        if (tokenMap) tokenMap[@(tok)] = desc;
    }

    [visited removeObject:nsMenu];
    return [KiDockMenuDescriptor menuWithTitle:menuTitle items:items];
}

static KiDockMenuDescriptor *sanitize_descriptor_recursive(
    KiDockMenuDescriptor *menu, NSUInteger depth, NSUInteger *ioCount,
    NSMutableDictionary<NSNumber *, KiDockMenuItemDescriptor *> *tokenMap
) {
    if (!menu || depth > kKiDockMenuMaxDepth || *ioCount >= kKiDockMenuMaxItems) return nil;
    NSMutableArray<KiDockMenuItemDescriptor *> *kept = [NSMutableArray arrayWithCapacity:menu.items.count];
    for (KiDockMenuItemDescriptor *item in menu.items) {
        if (*ioCount >= kKiDockMenuMaxItems) break;
        if (item.separator) {
            (*ioCount)++;
            [kept addObject:item];
            continue;
        }
        if (item.token != 0u && tokenMap[@(item.token)] != nil) {
            /* Drop duplicate token from both rendered descriptor and token map. */
            continue;
        }
        (*ioCount)++;
        /* Reserve parent token BEFORE descending so no child submenu item can reuse it. */
        if (item.token != 0u) tokenMap[@(item.token)] = item;
        KiDockMenuDescriptor *sub = item.submenu
            ? sanitize_descriptor_recursive(item.submenu, depth + 1u, ioCount, tokenMap)
            : nil;
        KiDockMenuItemDescriptor *sanitized = item;
        if (sub != item.submenu) {
            sanitized = [KiDockMenuItemDescriptor itemWithToken:item.token
                                                          title:item.title
                                                  keyEquivalent:item.keyEquivalent
                                                macModifierMask:item.macModifierMask
                                                        enabled:item.enabled
                                                         hidden:item.hidden
                                                          state:item.state
                                             actionSelectorName:item.actionSelectorName
                                                         target:item.targetObject
                                                  guestMenuItem:item.guestMenuItem
                                                        submenu:sub];
            if (sanitized.token != 0u) tokenMap[@(sanitized.token)] = sanitized;
        }
        [kept addObject:sanitized];
    }
    return [KiDockMenuDescriptor menuWithTitle:menu.title items:kept];
}

/* Immutable atomic snapshot pairing (root, generation, tokenMap) under a single pointer swap. */
@interface KiDockMenuSnapshot : NSObject
@property (nonatomic, strong, readonly, nullable) KiDockMenuDescriptor *root;
@property (nonatomic, assign, readonly) uint64_t generation;
@property (nonatomic, copy, readonly) NSDictionary<NSNumber *, KiDockMenuItemDescriptor *> *tokenMap;
@end

@implementation KiDockMenuSnapshot
- (instancetype)initWithRoot:(nullable KiDockMenuDescriptor *)root
                  generation:(uint64_t)generation
                    tokenMap:(NSDictionary<NSNumber *, KiDockMenuItemDescriptor *> *)tokenMap {
    self = [super init];
    if (!self) return nil;
    _root = root;
    _generation = generation;
    _tokenMap = [tokenMap copy] ?: @{};
    return self;
}
@end

static BOOL nullable_strings_equal(NSString * _Nullable a, NSString * _Nullable b) {
    if (a == b) return YES;
    if (!a || !b) return NO;
    return [a isEqualToString:b];
}

static BOOL menu_descriptors_equal(KiDockMenuDescriptor * _Nullable a,
                                   KiDockMenuDescriptor * _Nullable b);

static BOOL menu_items_equal(KiDockMenuItemDescriptor *a, KiDockMenuItemDescriptor *b) {
    if (a == b) return YES;
    if (!a || !b) return NO;
    if (a.separator != b.separator) return NO;
    if (a.separator) return YES;
    if (a.token != b.token ||
        a.macModifierMask != b.macModifierMask ||
        a.enabled != b.enabled ||
        a.hidden != b.hidden ||
        a.state != b.state) {
        return NO;
    }
    if (a.targetObject != b.targetObject || a.guestMenuItem != b.guestMenuItem) return NO;
    if (!nullable_strings_equal(a.title, b.title) ||
        !nullable_strings_equal(a.keyEquivalent, b.keyEquivalent) ||
        !nullable_strings_equal(a.actionSelectorName, b.actionSelectorName)) {
        return NO;
    }
    return menu_descriptors_equal(a.submenu, b.submenu);
}

static BOOL menu_descriptors_equal(KiDockMenuDescriptor * _Nullable a,
                                   KiDockMenuDescriptor * _Nullable b) {
    if (a == b) return YES;
    if (!a || !b) return NO;
    if (!nullable_strings_equal(a.title, b.title)) return NO;
    NSArray<KiDockMenuItemDescriptor *> *ia = a.items;
    NSArray<KiDockMenuItemDescriptor *> *ib = b.items;
    if (ia.count != ib.count) return NO;
    for (NSUInteger i = 0u; i < ia.count; i++) {
        if (!menu_items_equal(ia[i], ib[i])) return NO;
    }
    return YES;
}

@implementation KiDockMenuBridge {
    KiDockMenuSnapshot *_snapshot;
    NSUInteger _rebuildRequestCount;
}

- (instancetype)init {
    return [self initWithSceneIdentifier:nil];
}

- (instancetype)initWithSceneIdentifier:(nullable NSString *)sceneIdentifier {
    self = [super init];
    if (!self) return nil;
    _sceneIdentifier = (sceneIdentifier.length > 0u) ? [sceneIdentifier copy] : NSUUID.UUID.UUIDString;
    _snapshot = [[KiDockMenuSnapshot alloc] initWithRoot:nil generation:1ull tokenMap:@{}];
    return self;
}

- (KiDockMenuSnapshot *)currentSnapshot {
    @synchronized(self) { return _snapshot; }
}

- (uint64_t)menuGeneration {
    return self.currentSnapshot.generation;
}

- (NSUInteger)rebuildRequestCount {
    @synchronized(self) { return _rebuildRequestCount; }
}

- (nullable KiDockMenuDescriptor *)activeRootMenu {
    return self.currentSnapshot.root;
}

+ (nullable KiDockMenuDescriptor *)snapshotFromGuestMenu:(nullable id)nsMenu
                                         tokenMapStorage:(nullable NSMutableDictionary<NSNumber *, KiDockMenuItemDescriptor *> *)tokenMap {
    if (!nsMenu) return nil;
    NSHashTable *visited = [NSHashTable hashTableWithOptions:NSPointerFunctionsOpaqueMemory |
                                                             NSPointerFunctionsObjectPointerPersonality];
    kidock_menu_walk_ctx_t ctx = {0u, 0u};
    return snapshot_menu_recursive(nsMenu, 0u, YES, visited, tokenMap, &ctx);
}

+ (nullable NSString *)uiKeyInputFromMacKeyEquivalent:(nullable NSString *)keyEquivalent {
    if (!keyEquivalent || keyEquivalent.length == 0u) return nil;
    unichar ch = [keyEquivalent characterAtIndex:0u];
    switch (ch) {
        case 0x001Bu: return @"UIKeyInputEscape";
        case 0xF700u: return @"UIKeyInputUpArrow";
        case 0xF701u: return @"UIKeyInputDownArrow";
        case 0xF702u: return @"UIKeyInputLeftArrow";
        case 0xF703u: return @"UIKeyInputRightArrow";
        case 0xF728u: return @"UIKeyInputDelete";
        case 0xF729u: return @"UIKeyInputHome";
        case 0xF72Bu: return @"UIKeyInputEnd";
        case 0xF72Cu: return @"UIKeyInputPageUp";
        case 0xF72Du: return @"UIKeyInputPageDown";
        case 0x007Fu:
        case 0x0008u: return @"\b";
        case 0x000Du:
        case 0x000Au: return @"\r";
        case 0x0009u: return @"\t";
        default: break;
    }
    /* UIKit defines UIKeyInputF1..UIKeyInputF12; F13+ cannot be bound as UIKeyCommand inputs. */
    if (ch >= 0xF704u && ch <= 0xF70Fu) {
        return [NSString stringWithFormat:@"UIKeyInputF%lu", (unsigned long)(ch - 0xF704u) + 1u];
    }
    if (ch >= 0xF700u && ch <= 0xF8FFu) return nil;
    return [keyEquivalent lowercaseString];
}

+ (NSInteger)uiModifierFlagsFromMacModifierMask:(NSUInteger)macMask
                                  keyEquivalent:(nullable NSString *)keyEquivalent {
    NSInteger out = 0;
    if ((macMask & kMacModCapsLock) != 0u)   out |= (1 << 16);
    if ((macMask & kMacModShift) != 0u)      out |= (1 << 17);
    if ((macMask & kMacModControl) != 0u)    out |= (1 << 18);
    if ((macMask & kMacModOption) != 0u)     out |= (1 << 19);
    if ((macMask & kMacModCommand) != 0u)    out |= (1 << 20);
    if ((macMask & kMacModNumericPad) != 0u) out |= (1 << 21);
    if (keyEquivalent.length == 1u) {
        unichar ch = [keyEquivalent characterAtIndex:0u];
        if (ch >= 'A' && ch <= 'Z') out |= (1 << 17);
    }
    return out;
}

- (NSDictionary<NSString *, id> *)propertyListForToken:(NSUInteger)token
                                            generation:(uint64_t)gen {
    return @{
        kKiDockMenuSceneKey: _sceneIdentifier,
        kKiDockMenuGenKey: @(gen),
        kKiDockMenuTokenKey: @(token),
    };
}

- (NSDictionary<NSString *, id> *)propertyListForToken:(NSUInteger)token {
    return [self propertyListForToken:token generation:self.currentSnapshot.generation];
}

- (void)bumpGenerationAndRequestRebuild {
    @synchronized(self) { _rebuildRequestCount++; }
#if TARGET_OS_IPHONE
    dispatch_async(dispatch_get_main_queue(), ^{
        [[UIMenuSystem mainSystem] setNeedsRebuild];
    });
#endif
}

- (void)setRootMenuDescriptor:(nullable KiDockMenuDescriptor *)descriptor {
    NSMutableDictionary<NSNumber *, KiDockMenuItemDescriptor *> *map = [[NSMutableDictionary alloc] init];
    NSUInteger count = 0u;
    KiDockMenuDescriptor *clean = descriptor
        ? sanitize_descriptor_recursive(descriptor, 0u, &count, map)
        : nil;
    BOOL changed = NO;
    @synchronized(self) {
        if (!menu_descriptors_equal(_snapshot.root, clean)) {
            uint64_t nextGen = _snapshot.generation + 1ull;
            _snapshot = [[KiDockMenuSnapshot alloc] initWithRoot:clean generation:nextGen tokenMap:map];
            changed = YES;
        }
    }
    if (changed) [self bumpGenerationAndRequestRebuild];
}

- (void)setGuestMainMenu:(nullable id)nsMenu {
    NSMutableDictionary<NSNumber *, KiDockMenuItemDescriptor *> *map = [[NSMutableDictionary alloc] init];
    KiDockMenuDescriptor *snap = [KiDockMenuBridge snapshotFromGuestMenu:nsMenu tokenMapStorage:map];
    BOOL changed = NO;
    @synchronized(self) {
        if (!menu_descriptors_equal(_snapshot.root, snap)) {
            uint64_t nextGen = _snapshot.generation + 1ull;
            _snapshot = [[KiDockMenuSnapshot alloc] initWithRoot:snap generation:nextGen tokenMap:map];
            changed = YES;
        }
    }
    if (changed) [self bumpGenerationAndRequestRebuild];
}

- (void)clearMenu {
    [self setRootMenuDescriptor:nil];
}

- (nullable KiDockMenuItemDescriptor *)itemForToken:(NSUInteger)token {
    if (token == 0u) return nil;
    return self.currentSnapshot.tokenMap[@(token)];
}

static BOOL invoke_validated_action(id target, SEL actionSel, id sender) {
    if (!target || !actionSel || ![target respondsToSelector:actionSel]) return NO;
    NSMethodSignature *sig = [target methodSignatureForSelector:actionSel];
    if (!sig || strcmp(strip_type_qualifiers(sig.methodReturnType), "v") != 0) return NO;
    if (sig.numberOfArguments == 2u) {
        ((void (*)(id, SEL))objc_msgSend)(target, actionSel);
        return YES;
    }
    if (sig.numberOfArguments == 3u) {
        /* Strictly require exact ObjC object parameter '@' (rejects '@?' blocks and '#' Class). */
        if (!encoding_is_exact_object([sig getArgumentTypeAtIndex:2u])) return NO;
        ((void (*)(id, SEL, id))objc_msgSend)(target, actionSel, sender);
        return YES;
    }
    return NO;
}

- (BOOL)dispatchResolvedItem:(nullable KiDockMenuItemDescriptor *)item {
    if (!item || !item.enabled) return NO;

    KiDockMenuActionHandler handler = self.actionHandler;
    if (handler) {
        handler(item);
        return YES;
    }
    if (item.actionSelectorName.length == 0u) return NO;
    SEL actionSel = NSSelectorFromString(item.actionSelectorName);
    if (!actionSel) return NO;

    id sender = item.guestMenuItem ?: item;
    id target = item.targetObject;
    if (target) {
        return invoke_validated_action(target, actionSel, sender);
    }

    Class nsAppClass = NSClassFromString(@"NSApplication");
    if (nsAppClass && [nsAppClass respondsToSelector:@selector(sharedApplication)]) {
        NSMethodSignature *shSig = [nsAppClass methodSignatureForSelector:@selector(sharedApplication)];
        if (shSig && shSig.numberOfArguments == 2u && encoding_is_exact_object(shSig.methodReturnType)) {
            id app = ((id (*)(id, SEL))objc_msgSend)(nsAppClass, @selector(sharedApplication));
            SEL sendSel = @selector(sendAction:to:from:);
            if (app && [app respondsToSelector:sendSel]) {
                NSMethodSignature *sSig = [app methodSignatureForSelector:sendSel];
                if (sSig && sSig.numberOfArguments == 5u &&
                    (base_encoding_char(sSig.methodReturnType) == 'B' || base_encoding_char(sSig.methodReturnType) == 'c') &&
                    strcmp(strip_type_qualifiers([sSig getArgumentTypeAtIndex:2u]), ":") == 0 &&
                    encoding_is_exact_object([sSig getArgumentTypeAtIndex:3u]) &&
                    encoding_is_exact_object([sSig getArgumentTypeAtIndex:4u])) {
                    return ((BOOL (*)(id, SEL, SEL, id, id))objc_msgSend)(app, sendSel, actionSel, nil, sender);
                }
            }
        }
    }
    return NO;
}

- (BOOL)dispatchActionForToken:(NSUInteger)token {
    return [self dispatchResolvedItem:[self itemForToken:token]];
}

- (BOOL)matchesPropertyList:(nullable id)propertyList {
    if (![propertyList isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *plist = (NSDictionary *)propertyList;
    NSString *scene = [plist[kKiDockMenuSceneKey] isKindOfClass:[NSString class]] ? plist[kKiDockMenuSceneKey] : nil;
    NSNumber *genNum = [plist[kKiDockMenuGenKey] isKindOfClass:[NSNumber class]] ? plist[kKiDockMenuGenKey] : nil;
    NSNumber *tokNum = [plist[kKiDockMenuTokenKey] isKindOfClass:[NSNumber class]] ? plist[kKiDockMenuTokenKey] : nil;
    if (!scene || !genNum || !tokNum) return NO;
    KiDockMenuSnapshot *snap = self.currentSnapshot;
    return [scene isEqualToString:_sceneIdentifier] &&
           genNum.unsignedLongLongValue == snap.generation &&
           snap.tokenMap[tokNum] != nil;
}

- (BOOL)dispatchActionForPropertyList:(nullable id)propertyList {
    if (![propertyList isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *plist = (NSDictionary *)propertyList;
    NSString *scene = [plist[kKiDockMenuSceneKey] isKindOfClass:[NSString class]] ? plist[kKiDockMenuSceneKey] : nil;
    NSNumber *genNum = [plist[kKiDockMenuGenKey] isKindOfClass:[NSNumber class]] ? plist[kKiDockMenuGenKey] : nil;
    NSNumber *tokNum = [plist[kKiDockMenuTokenKey] isKindOfClass:[NSNumber class]] ? plist[kKiDockMenuTokenKey] : nil;
    if (!scene || !genNum || !tokNum) return NO;
    if (![scene isEqualToString:_sceneIdentifier]) return NO;

    /* Validate generation and resolve token atomically against one immutable snapshot. */
    KiDockMenuSnapshot *snap = self.currentSnapshot;
    if (genNum.unsignedLongLongValue != snap.generation) return NO;
    return [self dispatchResolvedItem:snap.tokenMap[tokNum]];
}

#if TARGET_OS_IPHONE

static NSString *resolve_uikit_key_input(NSString *mapped) {
    if (!mapped || mapped.length == 0u) return nil;
    if ([mapped isEqualToString:@"UIKeyInputEscape"])     return UIKeyInputEscape;
    if ([mapped isEqualToString:@"UIKeyInputUpArrow"])    return UIKeyInputUpArrow;
    if ([mapped isEqualToString:@"UIKeyInputDownArrow"])  return UIKeyInputDownArrow;
    if ([mapped isEqualToString:@"UIKeyInputLeftArrow"])  return UIKeyInputLeftArrow;
    if ([mapped isEqualToString:@"UIKeyInputRightArrow"]) return UIKeyInputRightArrow;
    if ([mapped isEqualToString:@"UIKeyInputDelete"])     return UIKeyInputDelete;
    if ([mapped isEqualToString:@"UIKeyInputHome"])       return UIKeyInputHome;
    if ([mapped isEqualToString:@"UIKeyInputEnd"])        return UIKeyInputEnd;
    if ([mapped isEqualToString:@"UIKeyInputPageUp"])     return UIKeyInputPageUp;
    if ([mapped isEqualToString:@"UIKeyInputPageDown"])   return UIKeyInputPageDown;
    if ([mapped isEqualToString:@"UIKeyInputF1"])         return UIKeyInputF1;
    if ([mapped isEqualToString:@"UIKeyInputF2"])         return UIKeyInputF2;
    if ([mapped isEqualToString:@"UIKeyInputF3"])         return UIKeyInputF3;
    if ([mapped isEqualToString:@"UIKeyInputF4"])         return UIKeyInputF4;
    if ([mapped isEqualToString:@"UIKeyInputF5"])         return UIKeyInputF5;
    if ([mapped isEqualToString:@"UIKeyInputF6"])         return UIKeyInputF6;
    if ([mapped isEqualToString:@"UIKeyInputF7"])         return UIKeyInputF7;
    if ([mapped isEqualToString:@"UIKeyInputF8"])         return UIKeyInputF8;
    if ([mapped isEqualToString:@"UIKeyInputF9"])         return UIKeyInputF9;
    if ([mapped isEqualToString:@"UIKeyInputF10"])        return UIKeyInputF10;
    if ([mapped isEqualToString:@"UIKeyInputF11"])        return UIKeyInputF11;
    if ([mapped isEqualToString:@"UIKeyInputF12"])        return UIKeyInputF12;
    return mapped;
}

static UIMenuElementState map_menu_state(KiDockMenuState st) {
    if (st == KiDockMenuStateOn) return UIMenuElementStateOn;
    if (st == KiDockMenuStateMixed) return UIMenuElementStateMixed;
    return UIMenuElementStateOff;
}

static UIMenu *build_uimenu_from_descriptor(KiDockMenuBridge *bridge,
                                            uint64_t snapshotGeneration,
                                            KiDockMenuDescriptor *desc,
                                            UIMenuIdentifier identifier,
                                            SEL commandAction,
                                            BOOL parentEnabled,
                                            NSUInteger depth) {
    NSMutableArray<UIMenuElement *> *topElements = [[NSMutableArray alloc] init];
    NSMutableArray<UIMenuElement *> *currentGroup = [[NSMutableArray alloc] init];

    void (^flushGroup)(void) = ^{
        if (currentGroup.count == 0u) return;
        [topElements addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil
                                             options:UIMenuOptionsDisplayInline
                                            children:[currentGroup copy]]];
        [currentGroup removeAllObjects];
    };

    for (KiDockMenuItemDescriptor *item in desc.items) {
        if (item.hidden) continue;
        if (item.separator) { flushGroup(); continue; }
        BOOL effEnabled = parentEnabled && item.enabled;
        if (item.submenu && depth < kKiDockMenuMaxDepth) {
            UIMenu *sub = build_uimenu_from_descriptor(bridge, snapshotGeneration, item.submenu, nil,
                                                       commandAction, effEnabled, depth + 1u);
            if (item.title.length > 0u && sub.title.length == 0u) {
                sub = [UIMenu menuWithTitle:item.title children:sub.children];
            }
            [currentGroup addObject:sub];
            continue;
        }

        NSDictionary *plist = [bridge propertyListForToken:item.token generation:snapshotGeneration];
        NSString *uiInput = resolve_uikit_key_input([KiDockMenuBridge uiKeyInputFromMacKeyEquivalent:item.keyEquivalent]);
        UICommand *cmd = nil;
        if (uiInput.length > 0u) {
            UIKeyModifierFlags mods = (UIKeyModifierFlags)
                [KiDockMenuBridge uiModifierFlagsFromMacModifierMask:item.macModifierMask
                                                       keyEquivalent:item.keyEquivalent];
            UIKeyCommand *kc = [UIKeyCommand commandWithTitle:item.title image:nil action:commandAction
                                                        input:uiInput modifierFlags:mods propertyList:plist];
            kc.wantsPriorityOverSystemBehavior = YES;
            cmd = kc;
        } else {
            cmd = [UICommand commandWithTitle:item.title image:nil action:commandAction propertyList:plist];
        }
        cmd.attributes = effEnabled ? 0 : UIMenuElementAttributesDisabled;
        cmd.state = map_menu_state(item.state);
        [currentGroup addObject:cmd];
    }

    if (topElements.count > 0u) {
        flushGroup();
        return [UIMenu menuWithTitle:desc.title image:nil identifier:identifier options:0 children:topElements];
    }
    return [UIMenu menuWithTitle:desc.title image:nil identifier:identifier options:0 children:currentGroup];
}

static UIMenuIdentifier standard_menu_identifier_for_title(NSString *title) {
    NSString *lower = title.lowercaseString;
    if ([lower isEqualToString:@"file"])   return UIMenuFile;
    if ([lower isEqualToString:@"edit"])   return UIMenuEdit;
    if ([lower isEqualToString:@"format"]) return UIMenuFormat;
    if ([lower isEqualToString:@"view"])   return UIMenuView;
    if ([lower isEqualToString:@"window"]) return UIMenuWindow;
    if ([lower isEqualToString:@"help"])   return UIMenuHelp;
    return nil;
}

static BOOL menu_looks_like_application_menu(KiDockMenuItemDescriptor *topItem, NSString *title) {
    if (title.length == 0u || [title isEqualToString:@"Apple"]) return YES;
    for (KiDockMenuItemDescriptor *child in topItem.submenu.items) {
        NSString *act = child.actionSelectorName;
        if ([act isEqualToString:@"terminate:"] ||
            [act isEqualToString:@"orderFrontStandardAboutPanel:"] ||
            [act isEqualToString:@"hide:"]) {
            return YES;
        }
    }
    return NO;
}

- (void)applyToMenuBuilder:(id<UIMenuBuilder>)builder commandAction:(SEL)commandAction {
    if (!builder || builder.system != [UIMenuSystem mainSystem] || !commandAction) return;
    KiDockMenuSnapshot *snap = self.currentSnapshot;
    KiDockMenuDescriptor *root = snap.root;
    uint64_t snapGen = snap.generation;
    if (!root || root.items.count == 0u) return;

    UIMenuIdentifier lastAnchor = UIMenuView;
    NSMutableSet<UIMenuIdentifier> *usedStdIDs = [[NSMutableSet alloc] init];
    NSUInteger customIndex = 0u;

    for (NSUInteger i = 0u; i < root.items.count; i++) {
        KiDockMenuItemDescriptor *topItem = root.items[i];
        if (topItem.hidden || topItem.separator || !topItem.submenu) continue;

        NSString *title = (topItem.title.length > 0u) ? topItem.title : topItem.submenu.title;
        UIMenuIdentifier stdID = standard_menu_identifier_for_title(title);

        if (i == 0u && stdID == nil && menu_looks_like_application_menu(topItem, title)) {
            UIMenu *appSec = build_uimenu_from_descriptor(
                self, snapGen, [KiDockMenuDescriptor menuWithTitle:@"" items:topItem.submenu.items],
                @"sh.kido.kidock.menu.app", commandAction, topItem.enabled, 1u);
            UIMenu *inlineApp = [UIMenu menuWithTitle:@"" image:nil
                                           identifier:@"sh.kido.kidock.menu.app.inline"
                                              options:UIMenuOptionsDisplayInline
                                             children:appSec.children];
            [builder insertChildMenu:inlineApp atStartOfMenuForIdentifier:UIMenuApplication];
            continue;
        }

        if (stdID && ![usedStdIDs containsObject:stdID]) {
            [usedStdIDs addObject:stdID];
            UIMenu *built = build_uimenu_from_descriptor(
                self, snapGen, [KiDockMenuDescriptor menuWithTitle:title items:topItem.submenu.items],
                stdID, commandAction, topItem.enabled, 1u);
            [builder replaceMenuForIdentifier:stdID withMenu:built];
            lastAnchor = stdID;
        } else {
            NSString *customID = [NSString stringWithFormat:@"sh.kido.kidock.menu.custom.%lu",
                                  (unsigned long)customIndex++];
            UIMenu *built = build_uimenu_from_descriptor(
                self, snapGen, [KiDockMenuDescriptor menuWithTitle:title items:topItem.submenu.items],
                customID, commandAction, topItem.enabled, 1u);
            if ([builder menuForIdentifier:lastAnchor]) {
                [builder insertSiblingMenu:built afterMenuForIdentifier:lastAnchor];
            } else {
                [builder insertSiblingMenu:built beforeMenuForIdentifier:UIMenuWindow];
            }
            lastAnchor = customID;
        }
    }
}

- (BOOL)handleTriggeredCommand:(UICommand *)command {
    return command ? [self dispatchActionForPropertyList:command.propertyList] : NO;
}

#endif /* TARGET_OS_IPHONE */

@end
