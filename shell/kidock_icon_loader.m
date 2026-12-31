/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Strict bounds-checked macOS .icns container parser, anchored O_NOFOLLOW
 * bundle resource reader, ImageIO bounded thumbnail decoder, and iPadOS
 * NSOperationQueue off-main-thread icon loader with generation-scoped NSCache.
 */
#import "kidock_icon_loader.h"

#import <ImageIO/ImageIO.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

enum {
    kKiDockMaxIconPlistBytes     = 4u * 1024u * 1024u,
    kKiDockMaxIconFileBytes      = 32u * 1024u * 1024u,
    kKiDockMaxCandidateSlices    = 16u,
    kKiDockMaxIconPathCandidates = 32u,
};

static inline uint32_t clamp_max_pixel_size(uint32_t maxPixelSize) {
    if (maxPixelSize == 0u) return 256u;
    if (maxPixelSize > KIDOCK_ICON_MAX_PACKBITS_DIM) return KIDOCK_ICON_MAX_PACKBITS_DIM;
    return maxPixelSize;
}

CGImageRef _Nullable kidock_icns_create_cgimage_for_slice(
    const uint8_t * _Nullable icns_data,
    size_t icns_len,
    const kidock_icns_image_slice_t * _Nullable slice,
    uint32_t maxPixelSize) {
    if (!icns_data || !slice || slice->length == 0u ||
        slice->offset > icns_len || slice->length > icns_len - slice->offset) {
        return NULL;
    }

    if (slice->format == KIDOCK_ICNS_IMAGE_PNG ||
        slice->format == KIDOCK_ICNS_IMAGE_JPEG ||
        slice->format == KIDOCK_ICNS_IMAGE_JP2) {
        NSData *sliceData = [NSData dataWithBytes:(icns_data + slice->offset)
                                           length:slice->length];
        return kidock_icon_create_bounded_thumbnail(sliceData, maxPixelSize);
    }

    if (slice->format != KIDOCK_ICNS_IMAGE_PACKBITS_RGB &&
        slice->format != KIDOCK_ICNS_IMAGE_PACKBITS_ARGB) {
        return NULL;
    }

    uint32_t dim = slice->pixel_size;
    if (dim == 0u || dim > KIDOCK_ICON_MAX_PACKBITS_DIM) return NULL;
    size_t bpr = (size_t)dim * 4u;
    size_t byteLen = bpr * (size_t)dim;

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    if (!cs) return NULL;

    CGBitmapInfo bi = (CGBitmapInfo)((uint32_t)kCGImageAlphaPremultipliedLast |
                                     (uint32_t)kCGBitmapByteOrder32Big);
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)dim, (size_t)dim, 8u, bpr, cs, bi);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        return NULL;
    }
    uint8_t *dst = (uint8_t *)CGBitmapContextGetData(ctx);
    size_t ctxBpr = CGBitmapContextGetBytesPerRow(ctx);
    if (!dst || ctxBpr < bpr) {
        CGContextRelease(ctx);
        CGColorSpaceRelease(cs);
        return NULL;
    }

    bool ok = false;
    if (ctxBpr == bpr) {
        ok = kidock_icns_decode_packbits_rgba(icns_data, icns_len, slice, dst, byteLen);
    } else {
        uint8_t *tmp = (uint8_t *)malloc(byteLen);
        if (tmp) {
            ok = kidock_icns_decode_packbits_rgba(icns_data, icns_len, slice, tmp, byteLen);
            if (ok) {
                for (size_t y = 0u; y < (size_t)dim; y++) {
                    memcpy(dst + y * ctxBpr, tmp + y * bpr, bpr);
                }
            }
            free(tmp);
        }
    }
    if (!ok) {
        CGContextRelease(ctx);
        CGColorSpaceRelease(cs);
        return NULL;
    }

    CGImageRef fullImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!fullImg) {
        CGColorSpaceRelease(cs);
        return NULL;
    }

    uint32_t clampedMax = clamp_max_pixel_size(maxPixelSize);
    if (dim <= clampedMax) {
        CGColorSpaceRelease(cs);
        return fullImg;
    }

    size_t scaledDim = (size_t)clampedMax;
    CGContextRef scaleCtx = CGBitmapContextCreate(NULL, scaledDim, scaledDim, 8u, scaledDim * 4u, cs, bi);
    CGColorSpaceRelease(cs);
    if (!scaleCtx) {
        CGImageRelease(fullImg);
        return NULL;
    }
    CGContextSetInterpolationQuality(scaleCtx, kCGInterpolationHigh);
    CGContextDrawImage(scaleCtx, CGRectMake(0.0, 0.0, (CGFloat)scaledDim, (CGFloat)scaledDim), fullImg);
    CGImageRelease(fullImg);
    CGImageRef scaledImg = CGBitmapContextCreateImage(scaleCtx);
    CGContextRelease(scaleCtx);
    return scaledImg;
}

uint32_t kidock_icon_monogram_palette_index(const char * _Nullable seed) {
    if (!seed || seed[0] == '\0') return 0u;
    uint32_t h = 2166136261u;
    for (const unsigned char *p = (const unsigned char *)seed; *p != '\0'; p++) {
        h ^= (uint32_t)(*p);
        h *= 16777619u;
    }
    return h % 8u;
}

uint32_t kidock_icon_quantized_pixel_size(double target_point_size, double display_scale) {
    double pt = (isfinite(target_point_size) && target_point_size > 0.0) ? target_point_size : 90.0;
    double sc = (isfinite(display_scale) && display_scale > 0.0) ? display_scale : 2.0;
    double px = pt * sc;
    if (!isfinite(px) || px <= 128.0) return 128u;
    if (px <= 192.0) return 192u;
    return 256u;
}

bool kidock_icon_should_apply_result(uint64_t request_gen,
                                     uint64_t current_gen,
                                     uint64_t request_token,
                                     uint64_t current_token) {
    return (request_gen == current_gen) && (request_token != 0u) && (request_token == current_token);
}

CGImageRef _Nullable kidock_icon_create_bounded_thumbnail(NSData * _Nullable imgData,
                                                          uint32_t maxPixelSize) {
    if (!imgData || imgData.length < 4u) return NULL;
    uint32_t clampedMax = clamp_max_pixel_size(maxPixelSize);

    NSDictionary *srcOpts = @{
        (__bridge NSString *)kCGImageSourceShouldCache: @NO,
    };
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)imgData,
                                                       (__bridge CFDictionaryRef)srcOpts);
    if (!src) return NULL;

    /* Inspect declared pixel dimensions via ImageIO BEFORE decoding any pixels. */
    CFDictionaryRef propsRef = CGImageSourceCopyPropertiesAtIndex(src, 0u, NULL);
    if (!propsRef) {
        CFRelease(src);
        return NULL;
    }
    NSDictionary *props = CFBridgingRelease(propsRef);
    id wObj = props[(__bridge NSString *)kCGImagePropertyPixelWidth];
    id hObj = props[(__bridge NSString *)kCGImagePropertyPixelHeight];
    if (![wObj isKindOfClass:[NSNumber class]] || ![hObj isKindOfClass:[NSNumber class]]) {
        CFRelease(src);
        return NULL;
    }
    double pw = [(NSNumber *)wObj doubleValue];
    double ph = [(NSNumber *)hObj doubleValue];
    if (!isfinite(pw) || !isfinite(ph) ||
        pw < 1.0 || ph < 1.0 ||
        pw > (double)KIDOCK_ICON_MAX_PIXEL_DIM || ph > (double)KIDOCK_ICON_MAX_PIXEL_DIM) {
        CFRelease(src);
        return NULL;
    }

    NSDictionary *thumbOpts = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(clampedMax),
    };
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(src, 0u, (__bridge CFDictionaryRef)thumbOpts);
    CFRelease(src);
    if (!thumb) return NULL;

    size_t tw = CGImageGetWidth(thumb);
    size_t th = CGImageGetHeight(thumb);
    if (tw == 0u || th == 0u || tw > 1024u || th > 1024u) {
        CGImageRelease(thumb);
        return NULL;
    }
    return thumb;
}

/* --- Anchored O_NOFOLLOW Bundle File Reader (Zero Intermediate Symlink TOCTOU) --- */

static BOOL icon_string_has_nul(NSString *s) {
    if (!s) return YES;
    NSData *utf8 = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) return YES;
    return memchr(utf8.bytes, '\0', utf8.length) != NULL;
}

static NSData * _Nullable icon_read_anchored_file(int bundleRootFD,
                                                  NSArray<NSString *> *components,
                                                  size_t maxBytes) {
    if (bundleRootFD < 0 || components.count == 0u) return nil;

    int curFD = dup(bundleRootFD);
    if (curFD < 0) return nil;

    for (NSUInteger i = 0u; i < components.count; i++) {
        NSString *comp = components[i];
        if (comp.length == 0u || icon_string_has_nul(comp) ||
            [comp containsString:@"/"] || [comp isEqualToString:@"."] || [comp isEqualToString:@".."]) {
            close(curFD);
            return nil;
        }
        const char *cname = comp.fileSystemRepresentation;
        if (!cname || cname[0] == '\0') {
            close(curFD);
            return nil;
        }

        BOOL isLast = (i + 1u == components.count);
        /* Component-wise anchored openat(..., O_NOFOLLOW) prevents intermediate symlink TOCTOU.
         * Note: XNU returns EINVAL if O_NOFOLLOW and O_NOFOLLOW_ANY are combined. */
        int flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC;
        if (isLast) {
            flags |= O_NONBLOCK;
        } else {
            flags |= O_DIRECTORY;
        }

        int nextFD = openat(curFD, cname, flags);
        close(curFD);
        if (nextFD < 0) return nil;
        curFD = nextFD;
    }

    struct stat st;
    if (fstat(curFD, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 ||
        (uint64_t)st.st_size > (uint64_t)maxBytes) {
        close(curFD);
        return nil;
    }

    size_t expected = (size_t)st.st_size;
    NSMutableData *buf = [NSMutableData dataWithLength:expected];
    if (!buf) {
        close(curFD);
        return nil;
    }
    uint8_t *dst = (uint8_t *)buf.mutableBytes;
    size_t total = 0u;
    while (total < expected) {
        ssize_t r = read(curFD, dst + total, expected - total);
        if (r < 0) {
            if (errno == EINTR) continue;
            close(curFD);
            return nil;
        }
        if (r == 0) break;
        total += (size_t)r;
    }
    uint8_t extra = 0u;
    if (total == maxBytes && read(curFD, &extra, 1u) > 0) {
        close(curFD);
        return nil;
    }
    close(curFD);
    buf.length = total;
    return [buf copy];
}

static void append_unique_icon_name(NSMutableOrderedSet<NSString *> *set, id _Nullable value) {
    if (set.count >= KIDOCK_ICON_MAX_PLIST_CANDIDATES) return;
    if (![value isKindOfClass:[NSString class]]) return;
    NSString *trimmed = [(NSString *)value stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0u || [trimmed hasPrefix:@"/"] || icon_string_has_nul(trimmed)) return;
    [set addObject:trimmed];
}

static NSArray<NSString *> * _Nullable resource_components_for_relpath(NSString *relPath) {
    if (relPath.length == 0u || [relPath hasPrefix:@"/"]) return nil;
    NSArray<NSString *> *parts = [relPath componentsSeparatedByString:@"/"];
    if (parts.count > 8u) return nil;
    NSMutableArray<NSString *> *comps = [NSMutableArray arrayWithCapacity:parts.count + 2u];
    [comps addObject:@"Contents"];
    [comps addObject:@"Resources"];
    for (NSString *p in parts) {
        if (p.length == 0u || [p isEqualToString:@"."] || [p isEqualToString:@".."] ||
            icon_string_has_nul(p)) {
            return nil;
        }
        [comps addObject:p];
    }
    return comps;
}

static NSData * _Nullable encode_cgimage_as_png(CGImageRef img) {
    if (!img) return nil;
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef dst = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out,
                                                                 CFSTR("public.png"),
                                                                 1u,
                                                                 NULL);
    if (!dst) return nil;
    CGImageDestinationAddImage(dst, img, NULL);
    bool ok = CGImageDestinationFinalize(dst);
    CFRelease(dst);
    return ok ? [out copy] : nil;
}

static NSOrderedSet<NSString *> *collect_candidate_icon_relpaths(int bundleRootFD) {
    NSMutableOrderedSet<NSString *> *iconNames =
        [NSMutableOrderedSet orderedSetWithCapacity:KIDOCK_ICON_MAX_PLIST_CANDIDATES];
    NSData *plistData = icon_read_anchored_file(bundleRootFD, @[@"Contents", @"Info.plist"],
                                                kKiDockMaxIconPlistBytes);
    if (plistData.length > 0u) {
        id plistObj = [NSPropertyListSerialization propertyListWithData:plistData
                                                                options:NSPropertyListImmutable
                                                                 format:NULL
                                                                  error:nil];
        if ([plistObj isKindOfClass:[NSDictionary class]]) {
            NSDictionary *pl = (NSDictionary *)plistObj;
            append_unique_icon_name(iconNames, pl[@"CFBundleIconFile"]);
            append_unique_icon_name(iconNames, pl[@"CFBundleIconName"]);
            id iconsDict = pl[@"CFBundleIcons"];
            if ([iconsDict isKindOfClass:[NSDictionary class]]) {
                id primary = ((NSDictionary *)iconsDict)[@"CFBundlePrimaryIcon"];
                if ([primary isKindOfClass:[NSDictionary class]]) {
                    append_unique_icon_name(iconNames, ((NSDictionary *)primary)[@"CFBundleIconName"]);
                    id files = ((NSDictionary *)primary)[@"CFBundleIconFiles"];
                    if ([files isKindOfClass:[NSArray class]]) {
                        NSUInteger scanned = 0u;
                        for (id f in (NSArray *)files) {
                            if (++scanned > 64u || iconNames.count >= KIDOCK_ICON_MAX_PLIST_CANDIDATES) break;
                            append_unique_icon_name(iconNames, f);
                        }
                    }
                }
            }
        }
    }
    /* Standard macOS fallback name if Info.plist omits CFBundleIconFile/Name. */
    append_unique_icon_name(iconNames, @"AppIcon");

    NSMutableOrderedSet<NSString *> *candidateRelPaths =
        [NSMutableOrderedSet orderedSetWithCapacity:kKiDockMaxIconPathCandidates];
    for (NSString *name in iconNames) {
        if (candidateRelPaths.count >= kKiDockMaxIconPathCandidates) break;
        NSString *lower = name.lowercaseString;
        if ([lower hasSuffix:@".icns"] || [lower hasSuffix:@".png"] ||
            [lower hasSuffix:@".jpg"] || [lower hasSuffix:@".jpeg"] ||
            [lower hasSuffix:@".jp2"] || [lower hasSuffix:@".j2k"]) {
            [candidateRelPaths addObject:name];
        } else {
            [candidateRelPaths addObject:[name stringByAppendingString:@".icns"]];
            if (candidateRelPaths.count < kKiDockMaxIconPathCandidates) {
                [candidateRelPaths addObject:name];
            }
            if (candidateRelPaths.count < kKiDockMaxIconPathCandidates) {
                [candidateRelPaths addObject:[name stringByAppendingString:@".png"]];
            }
        }
    }
    return candidateRelPaths;
}

static void resolve_bundle_icon_asset(
    NSURL *bundleURL,
    BOOL wantCGImage,
    uint32_t maxPixelSize,
    BOOL (^ _Nullable shouldCancel)(void),
    NSData * _Nullable * _Nullable outData,
    CGImageRef _Nullable * _Nullable outImage,
    uint32_t * _Nullable outBestPixelSize,
    kidock_icns_image_format_t * _Nullable outBestFormat) {
    if (outData) *outData = nil;
    if (outImage) *outImage = NULL;
    if (outBestPixelSize) *outBestPixelSize = 0u;
    if (outBestFormat) *outBestFormat = KIDOCK_ICNS_IMAGE_NONE;
    if (!bundleURL || !bundleURL.isFileURL) return;
    if (shouldCancel && shouldCancel()) return;

    const char *rawPath = bundleURL.fileSystemRepresentation;
    if (!rawPath || rawPath[0] == '\0') return;

    /* Anchor bundle root directory FD once with O_NOFOLLOW; every intra-bundle component also uses O_NOFOLLOW. */
    int bundleRootFD = open(rawPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (bundleRootFD < 0) return;

    NSOrderedSet<NSString *> *candidateRelPaths = collect_candidate_icon_relpaths(bundleRootFD);
    NSData *winningData = nil;
    CGImageRef winningImage = NULL;
    uint32_t winningPx = 0u;
    kidock_icns_image_format_t winningFmt = KIDOCK_ICNS_IMAGE_NONE;
    BOOL done = NO;

    for (NSString *relPath in candidateRelPaths) {
        if (done || (shouldCancel && shouldCancel())) break;
        @autoreleasepool {
            NSArray<NSString *> *comps = resource_components_for_relpath(relPath);
            if (!comps) continue;
            NSData *rawFile = icon_read_anchored_file(bundleRootFD, comps, kKiDockMaxIconFileBytes);
            if (rawFile.length == 0u) continue;

            const uint8_t *bytes = (const uint8_t *)rawFile.bytes;
            size_t len = rawFile.length;
            kidock_icns_image_slice_t slices[kKiDockMaxCandidateSlices];
            size_t sliceCount = 0u;

            if (kidock_icns_collect_image_slices(bytes, len, slices, kKiDockMaxCandidateSlices, &sliceCount) &&
                sliceCount > 0u) {
                for (size_t i = 0u; i < sliceCount; i++) {
                    if (shouldCancel && shouldCancel()) break;
                    if (wantCGImage) {
                        CGImageRef img = kidock_icns_create_cgimage_for_slice(bytes, len, &slices[i], maxPixelSize);
                        if (img) {
                            winningImage = img;
                            winningPx = slices[i].pixel_size;
                            winningFmt = slices[i].format;
                            done = YES;
                            break;
                        }
                    } else {
                        NSData *data = nil;
                        if (slices[i].format == KIDOCK_ICNS_IMAGE_PNG ||
                            slices[i].format == KIDOCK_ICNS_IMAGE_JPEG ||
                            slices[i].format == KIDOCK_ICNS_IMAGE_JP2) {
                            data = [NSData dataWithBytes:(bytes + slices[i].offset) length:slices[i].length];
                        } else {
                            CGImageRef img = kidock_icns_create_cgimage_for_slice(bytes, len, &slices[i],
                                                                                  slices[i].pixel_size);
                            if (img) {
                                data = encode_cgimage_as_png(img);
                                CGImageRelease(img);
                            }
                        }
                        if (data.length > 0u) {
                            winningData = data;
                            winningPx = slices[i].pixel_size;
                            winningFmt = slices[i].format;
                            done = YES;
                            break;
                        }
                    }
                }
                if (done || (shouldCancel && shouldCancel())) continue;
            }

            /* Allow direct bounded PNG/JPEG/JP2 icon resource referenced in Info.plist. */
            uint32_t directW = 0u;
            kidock_icns_image_format_t directFmt = kidock_icns_detect_raster_format(bytes, len, &directW);
            if (directFmt != KIDOCK_ICNS_IMAGE_NONE) {
                if (wantCGImage) {
                    CGImageRef img = kidock_icon_create_bounded_thumbnail(rawFile, maxPixelSize);
                    if (img) {
                        winningImage = img;
                        winningPx = directW;
                        winningFmt = directFmt;
                        done = YES;
                    }
                } else {
                    winningData = rawFile;
                    winningPx = directW;
                    winningFmt = directFmt;
                    done = YES;
                }
            }
        }
    }

    close(bundleRootFD);

    if (winningImage) {
        if (outImage) *outImage = winningImage;
        else CGImageRelease(winningImage);
    }
    if (winningData && outData) {
        *outData = winningData;
    }
    if (done) {
        if (outBestPixelSize) *outBestPixelSize = winningPx;
        if (outBestFormat) *outBestFormat = winningFmt;
    }
}

#if TARGET_OS_IPHONE
@interface KiDockCachedIconBox : NSObject
@property (nonatomic, strong, readonly) UIImage *image;
@property (nonatomic, assign, readonly) BOOL isFallback;
- (instancetype)initWithImage:(UIImage *)image isFallback:(BOOL)isFallback;
@end

@implementation KiDockCachedIconBox
- (instancetype)initWithImage:(UIImage *)image isFallback:(BOOL)isFallback {
    self = [super init];
    if (!self) return nil;
    _image = image;
    _isFallback = isFallback;
    return self;
}
@end
#endif

@implementation KiDockIconLoader
#if TARGET_OS_IPHONE
{
    NSCache<NSString *, KiDockCachedIconBox *> *_cache;
    NSOperationQueue *_decodeQueue;
    NSMutableDictionary<NSString *, NSMutableArray<void (^)(UIImage *, BOOL, uint64_t)> *> *_inFlight;
    uint64_t _cacheGeneration;
    id _memWarnObs;
    id _catalogObs;
}
#endif

+ (nullable NSData *)extractBestIconDataForBundleAtURL:(NSURL *)bundleURL
                                          outPixelSize:(uint32_t * _Nullable)outPixelSize
                                             outFormat:(kidock_icns_image_format_t * _Nullable)outFormat {
    NSData *data = nil;
    resolve_bundle_icon_asset(bundleURL, NO, 0u, nil, &data, NULL, outPixelSize, outFormat);
    return data;
}

+ (nullable CGImageRef)createBestIconImageForBundleAtURL:(NSURL *)bundleURL
                                            maxPixelSize:(uint32_t)maxPixelSize
                                            outPixelSize:(uint32_t * _Nullable)outPixelSize
                                               outFormat:(kidock_icns_image_format_t * _Nullable)outFormat {
    CGImageRef img = NULL;
    resolve_bundle_icon_asset(bundleURL, YES, maxPixelSize, nil, NULL, &img, outPixelSize, outFormat);
    return img;
}

static NSString *monogram_initial_for_word(NSString *word) {
    NSRange alnum = [word rangeOfCharacterFromSet:[NSCharacterSet alphanumericCharacterSet]];
    NSUInteger idx = (alnum.location != NSNotFound) ? alnum.location : 0u;
    NSRange seq = [word rangeOfComposedCharacterSequenceAtIndex:idx];
    return [word substringWithRange:seq];
}

+ (NSString *)monogramTextForDisplayName:(nullable NSString *)displayName {
    NSString *trimmed = [displayName stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0u) return @"A";

    NSCharacterSet *alnumSet = [NSCharacterSet alphanumericCharacterSet];
    NSArray<NSString *> *words = [trimmed componentsSeparatedByCharactersInSet:
                                  [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *alnumWords = [NSMutableArray arrayWithCapacity:words.count];
    for (NSString *w in words) {
        if (w.length > 0u && [w rangeOfCharacterFromSet:alnumSet].location != NSNotFound) {
            [alnumWords addObject:w];
        }
    }
    if (alnumWords.count >= 2u) {
        return [[NSString stringWithFormat:@"%@%@",
                 monogram_initial_for_word(alnumWords[0]),
                 monogram_initial_for_word(alnumWords[1])] uppercaseString];
    }
    if (alnumWords.count == 1u) {
        return [monogram_initial_for_word(alnumWords[0]) uppercaseString];
    }
    return [monogram_initial_for_word(trimmed) uppercaseString];
}

#if TARGET_OS_IPHONE

static const CGFloat kStudioTopRGB[8][3] = {
    {0.25, 0.45, 0.78}, /* Slate Blue */
    {0.24, 0.56, 0.62}, /* Studio Teal */
    {0.34, 0.41, 0.76}, /* Indigo */
    {0.26, 0.55, 0.43}, /* Sage Emerald */
    {0.68, 0.44, 0.25}, /* Warm Amber */
    {0.66, 0.33, 0.42}, /* Muted Coral */
    {0.48, 0.36, 0.66}, /* Soft Plum */
    {0.34, 0.38, 0.45}, /* Graphite */
};

static const CGFloat kStudioBotRGB[8][3] = {
    {0.15, 0.27, 0.55},
    {0.14, 0.35, 0.42},
    {0.21, 0.25, 0.54},
    {0.15, 0.35, 0.28},
    {0.47, 0.27, 0.14},
    {0.45, 0.19, 0.27},
    {0.31, 0.22, 0.47},
    {0.20, 0.23, 0.29},
};

+ (void)monogramPaletteColorsForEntry:(KiDockAppEntry *)entry
                             topColor:(UIColor * _Nonnull * _Nonnull)outTop
                          bottomColor:(UIColor * _Nonnull * _Nonnull)outBottom {
    NSString *seed = (entry.bundleIdentifier.length > 0u) ? entry.bundleIdentifier : (entry.displayName ?: @"App");
    uint32_t idx = kidock_icon_monogram_palette_index(seed.UTF8String);
    *outTop = [UIColor colorWithRed:kStudioTopRGB[idx][0]
                              green:kStudioTopRGB[idx][1]
                               blue:kStudioTopRGB[idx][2]
                              alpha:1.0];
    *outBottom = [UIColor colorWithRed:kStudioBotRGB[idx][0]
                                 green:kStudioBotRGB[idx][1]
                                  blue:kStudioBotRGB[idx][2]
                                 alpha:1.0];
}

+ (instancetype)sharedLoader {
    static KiDockIconLoader *sLoader = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sLoader = [[KiDockIconLoader alloc] init]; });
    return sLoader;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _cache = [[NSCache alloc] init];
    _cache.countLimit = 128u;
    _cache.totalCostLimit = 16u * 1024u * 1024u;
    _decodeQueue = [[NSOperationQueue alloc] init];
    _decodeQueue.name = @"sh.kido.kidock.icon.decode";
    _decodeQueue.maxConcurrentOperationCount = 4;
    _decodeQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    _inFlight = [[NSMutableDictionary alloc] init];
    _cacheGeneration = 1u;

    __weak KiDockIconLoader *weakSelf = self;
    _memWarnObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *note) {
        (void)note;
        KiDockIconLoader *ss = weakSelf;
        if (ss) [ss->_cache removeAllObjects];
    }];
    _catalogObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:KiDockCatalogDidChangeNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *note) {
        (void)note;
        [weakSelf invalidateAllCachedIcons];
    }];
    return self;
}

- (void)dealloc {
    if (_memWarnObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_memWarnObs];
        _memWarnObs = nil;
    }
    if (_catalogObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_catalogObs];
        _catalogObs = nil;
    }
    [_decodeQueue cancelAllOperations];
}

- (uint64_t)cacheGeneration {
    @synchronized(_inFlight) {
        return _cacheGeneration;
    }
}

static NSString *cache_key_for_entry(KiDockAppEntry *entry, uint32_t pxBucket) {
    NSString *path = entry.bundleURL.path ?: entry.catalogIdentifier ?: @"";
    double ti = entry.modifiedDate ? [entry.modifiedDate timeIntervalSince1970] : 0.0;
    long long mtimeMs = (isfinite(ti) && fabs(ti) < 1e12) ? (long long)llround(ti * 1000.0) : 0LL;
    return [NSString stringWithFormat:@"%@|%@|%lld|px%u",
            path, entry.bundleIdentifier ?: @"", mtimeMs, pxBucket];
}

static NSUInteger cgimage_bitmap_cost(UIImage *img) {
    CGImageRef cg = img.CGImage;
    if (cg) {
        size_t bpr = CGImageGetBytesPerRow(cg);
        size_t h = CGImageGetHeight(cg);
        if (bpr > 0u && h > 0u && bpr <= (SIZE_MAX / h)) {
            return (NSUInteger)(bpr * h);
        }
    }
    return 256u * 256u * 4u;
}

- (UIImage *)fallbackMonogramImageForEntry:(KiDockAppEntry *)entry
                                targetSize:(CGFloat)targetPointSize
                              displayScale:(CGFloat)displayScale {
    uint32_t pxTarget = kidock_icon_quantized_pixel_size((double)targetPointSize, (double)displayScale);
    CGFloat px = (CGFloat)pxTarget;

    UIColor *topColor = nil;
    UIColor *botColor = nil;
    [KiDockIconLoader monogramPaletteColorsForEntry:entry topColor:&topColor bottomColor:&botColor];

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = 1.0;
    fmt.opaque = YES;
    fmt.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(px, px) format:fmt];

    NSString *mono = [KiDockIconLoader monogramTextForDisplayName:entry.displayName];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef gc = ctx.CGContext;
        CGRect rect = CGRectMake(0.0, 0.0, px, px);

        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        NSArray *colors = @[(__bridge id)topColor.CGColor, (__bridge id)botColor.CGColor];
        CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, NULL);
        if (grad) {
            CGContextDrawLinearGradient(gc, grad, CGPointMake(0.0, 0.0), CGPointMake(0.0, px), 0);
            CGGradientRelease(grad);
        }

        UIColor *glowA = [UIColor colorWithWhite:1.0 alpha:0.20];
        UIColor *glowB = [UIColor colorWithWhite:1.0 alpha:0.0];
        NSArray *glowColors = @[(__bridge id)glowA.CGColor, (__bridge id)glowB.CGColor];
        CGGradientRef radial = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)glowColors, NULL);
        if (radial) {
            CGPoint c = CGPointMake(px * 0.30, px * 0.22);
            CGContextDrawRadialGradient(gc, radial, c, 0.0, c, px * 0.72, 0);
            CGGradientRelease(radial);
        }
        if (cs) CGColorSpaceRelease(cs);

        CGFloat fontSize = (mono.length > 1u) ? (px * 0.38) : (px * 0.46);
        UIFont *font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightSemibold];
        NSDictionary *attrs = @{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.96],
        };
        CGSize textSize = [mono sizeWithAttributes:attrs];
        CGRect textRect = CGRectMake(floor((rect.size.width - textSize.width) * 0.5),
                                     floor((rect.size.height - textSize.height) * 0.5),
                                     textSize.width, textSize.height);
        [mono drawInRect:textRect withAttributes:attrs];
    }];
}

- (nullable UIImage *)cachedIconForEntry:(KiDockAppEntry *)entry
                              targetSize:(CGFloat)targetPointSize
                            displayScale:(CGFloat)displayScale
                           outIsFallback:(BOOL * _Nullable)outIsFallback {
    if (!entry) return nil;
    uint32_t pxTarget = kidock_icon_quantized_pixel_size((double)targetPointSize, (double)displayScale);
    KiDockCachedIconBox *box = [_cache objectForKey:cache_key_for_entry(entry, pxTarget)];
    if (outIsFallback) *outIsFallback = box ? box.isFallback : NO;
    return box.image;
}

- (void)loadIconForEntry:(KiDockAppEntry *)entry
              targetSize:(CGFloat)targetPointSize
            displayScale:(CGFloat)displayScale
              completion:(void (^)(UIImage *image, BOOL isFallback, uint64_t generation))completion {
    if (!entry || !completion) return;
    uint32_t pxTarget = kidock_icon_quantized_pixel_size((double)targetPointSize, (double)displayScale);
    NSString *cacheKey = cache_key_for_entry(entry, pxTarget);

    uint64_t startGen = 0u;
    NSString *flightKey = nil;
    KiDockCachedIconBox *cached = nil;
    NSBlockOperation *op = nil;

    NSURL *bundleURL = entry.bundleURL;
    CGFloat safeScale = (isfinite((double)displayScale) && displayScale >= 1.0 && displayScale <= 4.0)
                            ? displayScale
                            : 2.0;

    @synchronized(_inFlight) {
        startGen = _cacheGeneration;
        cached = [_cache objectForKey:cacheKey];
        if (!cached) {
            flightKey = [NSString stringWithFormat:@"g%llu|%@", (unsigned long long)startGen, cacheKey];
            NSMutableArray<void (^)(UIImage *, BOOL, uint64_t)> *waiters = _inFlight[flightKey];
            if (waiters) {
                [waiters addObject:[completion copy]];
            } else {
                _inFlight[flightKey] = [NSMutableArray arrayWithObject:[completion copy]];
                __weak KiDockIconLoader *weakSelf = self;
                op = [[NSBlockOperation alloc] init];
                __weak NSBlockOperation *weakOp = op;
                [op addExecutionBlock:^{
                    KiDockIconLoader *ss = weakSelf;
                    if (!ss || weakOp.isCancelled) return;
                    if (ss.cacheGeneration != startGen) return;

                    UIImage *decoded = nil;
                    BOOL isFallback = NO;
                    @autoreleasepool {
                        CGImageRef cgImg = NULL;
                        resolve_bundle_icon_asset(
                            bundleURL,
                            YES,
                            pxTarget,
                            ^BOOL {
                                return weakOp.isCancelled || ss.cacheGeneration != startGen;
                            },
                            NULL,
                            &cgImg,
                            NULL,
                            NULL);
                        if (cgImg) {
                            decoded = [UIImage imageWithCGImage:cgImg
                                                          scale:safeScale
                                                    orientation:UIImageOrientationUp];
                            CGImageRelease(cgImg);
                        }
                        if (!decoded && !weakOp.isCancelled && ss.cacheGeneration == startGen) {
                            decoded = [ss fallbackMonogramImageForEntry:entry
                                                             targetSize:targetPointSize
                                                           displayScale:safeScale];
                            isFallback = YES;
                        }
                    }

                    NSArray<void (^)(UIImage *, BOOL, uint64_t)> *callbacks = nil;
                    BOOL stillValid = NO;
                    @synchronized(ss->_inFlight) {
                        stillValid = (ss->_cacheGeneration == startGen);
                        callbacks = [ss->_inFlight[flightKey] copy];
                        [ss->_inFlight removeObjectForKey:flightKey];
                        if (stillValid && decoded) {
                            NSUInteger cost = cgimage_bitmap_cost(decoded);
                            KiDockCachedIconBox *box = [[KiDockCachedIconBox alloc] initWithImage:decoded isFallback:isFallback];
                            [ss->_cache setObject:box forKey:cacheKey cost:cost];
                        }
                    }
                    if (stillValid && callbacks.count > 0u && decoded) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (ss.cacheGeneration != startGen) return;
                            for (void (^cb)(UIImage *, BOOL, uint64_t) in callbacks) {
                                cb(decoded, isFallback, startGen);
                            }
                        });
                    }
                }];
                [_decodeQueue addOperation:op];
            }
        }
    }

    if (cached) {
        if ([NSThread isMainThread]) {
            completion(cached.image, cached.isFallback, startGen);
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(cached.image, cached.isFallback, startGen);
            });
        }
    }
}

- (void)invalidateAllCachedIcons {
    @synchronized(_inFlight) {
        _cacheGeneration++;
        [_inFlight removeAllObjects];
        [_decodeQueue cancelAllOperations];
        [_cache removeAllObjects];
    }
}

#endif /* TARGET_OS_IPHONE */

@end
