/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure-C bounds-checked macOS .icns container parser, raster format header
 * validator (PNG, JPEG, JPEG 2000 JP2/J2K), and PackBits RGB/ARGB RLE decoder.
 */
#ifndef KIDOCK_SHELL_ICNS_PARSER_H
#define KIDOCK_SHELL_ICNS_PARSER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    KIDOCK_ICON_MAX_PIXEL_DIM       = 2048u,
    KIDOCK_ICON_MAX_PACKBITS_DIM    = 1024u,
};

typedef enum {
    KIDOCK_ICNS_IMAGE_NONE          = 0,
    KIDOCK_ICNS_IMAGE_PNG           = 1,
    KIDOCK_ICNS_IMAGE_JPEG          = 2,
    KIDOCK_ICNS_IMAGE_JP2           = 3,
    KIDOCK_ICNS_IMAGE_PACKBITS_RGB  = 4,
    KIDOCK_ICNS_IMAGE_PACKBITS_ARGB = 5,
} kidock_icns_image_format_t;

typedef struct {
    size_t offset;
    size_t length;
    size_t mask_offset;
    size_t mask_length;
    uint32_t pixel_size;
    uint32_t fourcc;
    kidock_icns_image_format_t format;
} kidock_icns_image_slice_t;

#ifdef __cplusplus
extern "C" {
#endif

/* Return nominal pixel dimension for a known .icns 4CC, or 0 if unknown/metadata. */
uint32_t kidock_icns_pixel_size_for_fourcc(uint32_t fourcc);

/* Detect a standalone bounded PNG, JPEG, or JPEG 2000 (JP2/J2K) raster buffer. */
kidock_icns_image_format_t kidock_icns_detect_raster_format(const uint8_t *payload,
                                                            size_t payload_len,
                                                            uint32_t *out_width);

/*
 * Parse a macOS .icns container in memory and collect all valid bounded raster
 * chunks (PNG, JPEG, JPEG 2000, PackBits ARGB, and classic 24-bit PackBits or
 * uncompressed xRGB paired with 8-bit alpha masks) sorted from highest
 * resolution to lowest resolution.
 */
bool kidock_icns_collect_image_slices(const uint8_t *data,
                                      size_t len,
                                      kidock_icns_image_slice_t *out_slices,
                                      size_t max_slices,
                                      size_t *out_count);

/* Extract the single highest-resolution bounded image slice from an .icns buffer. */
bool kidock_icns_extract_best_image(const uint8_t *data,
                                    size_t len,
                                    kidock_icns_image_slice_t *out_slice);

/*
 * Decode a validated KIDOCK_ICNS_IMAGE_PACKBITS_RGB or
 * KIDOCK_ICNS_IMAGE_PACKBITS_ARGB slice from an .icns buffer into premultiplied
 * RGBA8888 pixels (exact pixel_size * pixel_size * 4 bytes).
 */
bool kidock_icns_decode_packbits_rgba(const uint8_t *icns_data,
                                      size_t icns_len,
                                      const kidock_icns_image_slice_t *slice,
                                      uint8_t *out_rgba,
                                      size_t out_rgba_len);

#ifdef __cplusplus
}
#endif

#endif /* KIDOCK_SHELL_ICNS_PARSER_H */
