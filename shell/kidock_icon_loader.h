/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * macOS .app bundle icon resolver with ImageIO bounded thumbnail decoding,
 * CoreGraphics PackBits slice rendering, anchored O_NOFOLLOW file reads,
 * NSOperationQueue off-main-thread execution, generation-scoped NSCache,
 * and deterministic studio monogram fallback.
 */
#ifndef KIDOCK_SHELL_ICON_LOADER_H
#define KIDOCK_SHELL_ICON_LOADER_H

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <TargetConditionals.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

#import "kidock_app_catalog.h"
#include "kidock_icns_parser.h"

NS_ASSUME_NONNULL_BEGIN

enum {
    KIDOCK_ICON_MAX_PLIST_CANDIDATES = 16u,
};

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Create a bounded CoreGraphics image for any supported .icns slice format
 * (PNG, JPEG, JP2/J2K via ImageIO pre-decode dimension check and thumbnail
 * decoding; PackBits RGB/ARGB via bounds-checked RLE decode and optional
 * high-quality downscale). Caller owns the returned CGImageRef (CFRelease).
 */
CGImageRef _Nullable kidock_icns_create_cgimage_for_slice(
    const uint8_t * _Nullable icns_data,
    size_t icns_len,
    const kidock_icns_image_slice_t * _Nullable slice,
    uint32_t maxPixelSize) CF_RETURNS_RETAINED;

/* Return deterministic studio palette index [0..7] for monogram fallback icons. */
uint32_t kidock_icon_monogram_palette_index(const char * _Nullable seed);

/* Quantize requested point size and display scale into a cache pixel target (128, 192, or 256). */
uint32_t kidock_icon_quantized_pixel_size(double target_point_size, double display_scale);

/* Return true iff an async icon decode result matches both active loader generation and cell token. */
bool kidock_icon_should_apply_result(uint64_t request_gen,
                                     uint64_t current_gen,
                                     uint64_t request_token,
                                     uint64_t current_token);

/*
 * Validate image dimensions via ImageIO properties before decoding any pixels
 * (rejecting 0 or > KIDOCK_ICON_MAX_PIXEL_DIM) and decode a downsampled
 * thumbnail directly via CGImageSourceCreateThumbnailAtIndex.
 * Caller owns the returned CGImageRef (CFRelease).
 */
CGImageRef _Nullable kidock_icon_create_bounded_thumbnail(NSData * _Nullable imgData,
                                                          uint32_t maxPixelSize) CF_RETURNS_RETAINED;

#ifdef __cplusplus
}
#endif

/*
 * Resolve and read the highest-resolution raster icon for a macOS .app bundle
 * by inspecting Contents/Info.plist (CFBundleIconFile / CFBundleIconName) and
 * Contents/Resources/<name>.icns via anchored O_NOFOLLOW component traversal.
 * PNG, JPEG, and JP2/J2K slices return their raw encoded bytes; PackBits RGB
 * and ARGB slices are returned PNG-encoded while *outFormat reports the source
 * .icns slice format.
 */
@interface KiDockIconLoader : NSObject

+ (nullable NSData *)extractBestIconDataForBundleAtURL:(NSURL *)bundleURL
                                          outPixelSize:(uint32_t * _Nullable)outPixelSize
                                             outFormat:(kidock_icns_image_format_t * _Nullable)outFormat;

/*
 * Resolve and directly decode the highest-resolution bounded icon CGImage for
 * a macOS .app bundle (zero PNG re-encode overhead for PackBits RGB/ARGB).
 * Caller owns the returned CGImageRef (CFRelease).
 */
+ (nullable CGImageRef)createBestIconImageForBundleAtURL:(NSURL *)bundleURL
                                            maxPixelSize:(uint32_t)maxPixelSize
                                            outPixelSize:(uint32_t * _Nullable)outPixelSize
                                               outFormat:(kidock_icns_image_format_t * _Nullable)outFormat
    CF_RETURNS_RETAINED;

/* Extract 1-2 uppercase display initials for fallback monogram icons. */
+ (NSString *)monogramTextForDisplayName:(nullable NSString *)displayName;

#if TARGET_OS_IPHONE
+ (instancetype)sharedLoader;

/* Current monotonic invalidation generation (incremented on catalog change). */
@property (nonatomic, readonly) uint64_t cacheGeneration;

/* Synchronous cache lookup for a quantized pixel size target (nil on cache miss). */
- (nullable UIImage *)cachedIconForEntry:(KiDockAppEntry *)entry
                              targetSize:(CGFloat)targetPointSize
                            displayScale:(CGFloat)displayScale
                           outIsFallback:(BOOL * _Nullable)outIsFallback;

/*
 * Load and decode the app's real macOS icon off the main thread via ImageIO
 * bounded thumbnail decoding or PackBits decoding, falling back to a studio
 * monogram UIImage if the bundle has no supported raster icon.
 */
- (void)loadIconForEntry:(KiDockAppEntry *)entry
              targetSize:(CGFloat)targetPointSize
            displayScale:(CGFloat)displayScale
              completion:(void (^)(UIImage *image, BOOL isFallback, uint64_t generation))completion;

/* Render a deterministic studio-tinted monogram icon (intended for background queue use). */
- (UIImage *)fallbackMonogramImageForEntry:(KiDockAppEntry *)entry
                                targetSize:(CGFloat)targetPointSize
                              displayScale:(CGFloat)displayScale;

/* Return top and bottom studio RGB colors for lightweight main-thread placeholder styling. */
+ (void)monogramPaletteColorsForEntry:(KiDockAppEntry *)entry
                             topColor:(UIColor * _Nonnull * _Nonnull)outTop
                          bottomColor:(UIColor * _Nonnull * _Nonnull)outBottom;

/* Invalidate cached icons and cancel obsolete in-flight decodes on catalog change. */
- (void)invalidateAllCachedIcons;
#endif

@end

NS_ASSUME_NONNULL_END

#endif /* KIDOCK_SHELL_ICON_LOADER_H */
