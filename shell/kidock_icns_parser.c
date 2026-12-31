/*
 * Copyright (c) 2026 The kido authors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure-C bounds-checked macOS .icns container parser, raster header dimension
 * validator (PNG IHDR, JPEG SOF, JP2 ihdr/jp2c, J2K SIZ), and PackBits RGB/ARGB
 * RLE decoder producing premultiplied RGBA8888 pixels.
 */
#include "kidock_icns_parser.h"

#include <stdlib.h>
#include <string.h>

enum {
    kKiDockMaxIcnsChunks      = 256u,
    kKiDockMaxCandidateSlices = 16u,
    kKiDockMaxJpegMarkers     = 512u,
    kKiDockMaxJp2Boxes        = 64u,
    kKiDockMaxJp2SubBoxes     = 32u,
};

static inline uint16_t read_be16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | (uint16_t)p[1]);
}

static inline uint32_t read_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) |
           ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  |
           (uint32_t)p[3];
}

static inline uint64_t read_be64(const uint8_t *p) {
    return ((uint64_t)read_be32(p) << 32) | (uint64_t)read_be32(p + 4u);
}

static inline uint32_t make_fourcc(char a, char b, char c, char d) {
    return ((uint32_t)(uint8_t)a << 24) |
           ((uint32_t)(uint8_t)b << 16) |
           ((uint32_t)(uint8_t)c << 8)  |
           (uint32_t)(uint8_t)d;
}

static inline uint8_t premul_channel_u8(uint8_t c, uint8_t a) {
    return (uint8_t)(((uint32_t)c * (uint32_t)a + 127u) / 255u);
}

static bool is_classic_rgb_fourcc(uint32_t fourcc) {
    return fourcc == make_fourcc('i', 't', '3', '2') ||
           fourcc == make_fourcc('i', 'h', '3', '2') ||
           fourcc == make_fourcc('i', 'l', '3', '2') ||
           fourcc == make_fourcc('i', 's', '3', '2');
}

static int classic_mask_slot_for_rgb_fourcc(uint32_t fourcc) {
    if (fourcc == make_fourcc('i', 't', '3', '2')) return 0;
    if (fourcc == make_fourcc('i', 'h', '3', '2')) return 1;
    if (fourcc == make_fourcc('i', 'l', '3', '2')) return 2;
    if (fourcc == make_fourcc('i', 's', '3', '2')) return 3;
    return -1;
}

static int classic_mask_slot_for_mask_fourcc(uint32_t fourcc, size_t *out_expected_len) {
    if (fourcc == make_fourcc('t', '8', 'm', 'k')) {
        if (out_expected_len) *out_expected_len = 128u * 128u;
        return 0;
    }
    if (fourcc == make_fourcc('h', '8', 'm', 'k')) {
        if (out_expected_len) *out_expected_len = 48u * 48u;
        return 1;
    }
    if (fourcc == make_fourcc('l', '8', 'm', 'k')) {
        if (out_expected_len) *out_expected_len = 32u * 32u;
        return 2;
    }
    if (fourcc == make_fourcc('s', '8', 'm', 'k')) {
        if (out_expected_len) *out_expected_len = 16u * 16u;
        return 3;
    }
    return -1;
}

uint32_t kidock_icns_pixel_size_for_fourcc(uint32_t fourcc) {
    if (fourcc == make_fourcc('i', 'c', '1', '0')) return 1024u;
    if (fourcc == make_fourcc('i', 'c', '0', '9')) return 512u;
    if (fourcc == make_fourcc('i', 'c', '1', '4')) return 512u;
    if (fourcc == make_fourcc('i', 'c', '0', '8')) return 256u;
    if (fourcc == make_fourcc('i', 'c', '1', '3')) return 256u;
    if (fourcc == make_fourcc('i', 'c', '0', '7')) return 128u;
    if (fourcc == make_fourcc('i', 't', '3', '2')) return 128u;
    if (fourcc == make_fourcc('i', 'c', '1', '2')) return 64u;
    if (fourcc == make_fourcc('i', 'c', 'p', '6')) return 64u;
    if (fourcc == make_fourcc('i', 'h', '3', '2')) return 48u;
    if (fourcc == make_fourcc('i', 'c', 's', 'B')) return 36u;
    if (fourcc == make_fourcc('i', 'c', '1', '1')) return 32u;
    if (fourcc == make_fourcc('i', 'c', '0', '5')) return 32u;
    if (fourcc == make_fourcc('i', 'c', 'p', '5')) return 32u;
    if (fourcc == make_fourcc('i', 'l', '3', '2')) return 32u;
    if (fourcc == make_fourcc('i', 'c', 's', 'b')) return 18u;
    if (fourcc == make_fourcc('i', 'c', '0', '4')) return 16u;
    if (fourcc == make_fourcc('i', 'c', 'p', '4')) return 16u;
    if (fourcc == make_fourcc('i', 's', '3', '2')) return 16u;
    return 0u;
}

static bool j2k_has_bounded_siz_dimensions(const uint8_t *p,
                                           size_t len,
                                           uint32_t *out_width,
                                           uint32_t *out_height) {
    /* Raw JPEG 2000 codestream: SOC (FF 4F) + SIZ (FF 51) + Lsiz + >= 38B + 3B*Csiz. */
    if (!p || len < 42u || p[0] != 0xFFu || p[1] != 0x4Fu || p[2] != 0xFFu || p[3] != 0x51u) {
        return false;
    }
    uint16_t lsiz = read_be16(p + 4u);
    if (lsiz < 41u || (size_t)lsiz > len - 4u) return false;
    uint32_t xsiz = read_be32(p + 8u);
    uint32_t ysiz = read_be32(p + 12u);
    uint32_t xosiz = read_be32(p + 16u);
    uint32_t yosiz = read_be32(p + 20u);
    uint16_t csiz = read_be16(p + 40u);
    if (csiz == 0u || csiz > 16u || (size_t)lsiz != 38u + 3u * (size_t)csiz) {
        return false;
    }
    if (xosiz >= xsiz || yosiz >= ysiz) return false;
    uint32_t w = xsiz - xosiz;
    uint32_t h = ysiz - yosiz;
    if (xsiz > KIDOCK_ICON_MAX_PIXEL_DIM || ysiz > KIDOCK_ICON_MAX_PIXEL_DIM ||
        w == 0u || h == 0u ||
        w > KIDOCK_ICON_MAX_PIXEL_DIM || h > KIDOCK_ICON_MAX_PIXEL_DIM) {
        return false;
    }
    if (out_width) *out_width = w;
    if (out_height) *out_height = h;
    return true;
}

static bool jp2_parse_box_header(const uint8_t *p,
                                 size_t len,
                                 size_t pos,
                                 uint32_t *out_type,
                                 size_t *out_hdr_len,
                                 size_t *out_box_len) {
    if (pos >= len || len - pos < 8u) return false;
    uint32_t lbox = read_be32(p + pos);
    uint32_t tbox = read_be32(p + pos + 4u);
    size_t hdr_len = 8u;
    size_t box_len = 0u;
    if (lbox == 0u) {
        box_len = len - pos;
    } else if (lbox == 1u) {
        if (len - pos < 16u) return false;
        uint64_t xlbox = read_be64(p + pos + 8u);
        if (xlbox < 16u || xlbox > (uint64_t)(len - pos)) return false;
        hdr_len = 16u;
        box_len = (size_t)xlbox;
    } else {
        if (lbox < 8u || (size_t)lbox > len - pos) return false;
        box_len = (size_t)lbox;
    }
    *out_type = tbox;
    *out_hdr_len = hdr_len;
    *out_box_len = box_len;
    return true;
}

static bool jp2_has_bounded_ihdr_dimensions(const uint8_t *p,
                                            size_t len,
                                            uint32_t *out_width,
                                            uint32_t *out_height) {
    static const uint8_t kJp2Sig[12] = {
        0x00u, 0x00u, 0x00u, 0x0Cu, 0x6Au, 0x50u,
        0x20u, 0x20u, 0x0Du, 0x0Au, 0x87u, 0x0Au,
    };
    if (!p || len < sizeof(kJp2Sig) || memcmp(p, kJp2Sig, sizeof(kJp2Sig)) != 0) {
        return false;
    }

    size_t pos = sizeof(kJp2Sig);
    size_t boxes = 0u;
    bool found_ihdr = false;
    bool found_jp2c = false;
    uint32_t ihdr_w = 0u;
    uint32_t ihdr_h = 0u;
    uint32_t jp2c_w = 0u;
    uint32_t jp2c_h = 0u;

    while (pos < len && boxes < kKiDockMaxJp2Boxes) {
        uint32_t tbox = 0u;
        size_t hdr_len = 0u;
        size_t box_len = 0u;
        if (!jp2_parse_box_header(p, len, pos, &tbox, &hdr_len, &box_len)) {
            return false;
        }
        size_t payload_pos = pos + hdr_len;
        size_t payload_len = box_len - hdr_len;

        if (tbox == make_fourcc('j', 'p', '2', 'h')) {
            size_t sub_pos = 0u;
            size_t sub_boxes = 0u;
            while (sub_pos < payload_len && sub_boxes < kKiDockMaxJp2SubBoxes) {
                uint32_t stbox = 0u;
                size_t shdr = 0u;
                size_t sbox = 0u;
                if (!jp2_parse_box_header(p + payload_pos, payload_len, sub_pos, &stbox, &shdr, &sbox)) {
                    return false;
                }
                if (stbox == make_fourcc('i', 'h', 'd', 'r')) {
                    if (sbox - shdr != 14u) return false;
                    const uint8_t *ih = p + payload_pos + sub_pos + shdr;
                    uint32_t h = read_be32(ih);
                    uint32_t w = read_be32(ih + 4u);
                    uint16_t nc = read_be16(ih + 8u);
                    if (w == 0u || h == 0u ||
                        w > KIDOCK_ICON_MAX_PIXEL_DIM || h > KIDOCK_ICON_MAX_PIXEL_DIM ||
                        nc == 0u || nc > 16u) {
                        return false;
                    }
                    if (found_ihdr && (w != ihdr_w || h != ihdr_h)) {
                        return false;
                    }
                    found_ihdr = true;
                    ihdr_w = w;
                    ihdr_h = h;
                }
                sub_pos += sbox;
                sub_boxes++;
            }
            if (sub_pos < payload_len) return false;
        } else if (tbox == make_fourcc('j', 'p', '2', 'c')) {
            uint32_t sw = 0u;
            uint32_t sh = 0u;
            if (!j2k_has_bounded_siz_dimensions(p + payload_pos, payload_len, &sw, &sh)) {
                return false;
            }
            if (found_jp2c && (sw != jp2c_w || sh != jp2c_h)) {
                return false;
            }
            found_jp2c = true;
            jp2c_w = sw;
            jp2c_h = sh;
        }

        pos += box_len;
        boxes++;
    }

    if (pos < len || !found_ihdr || !found_jp2c) return false;
    if (jp2c_w != ihdr_w || jp2c_h != ihdr_h) return false;
    if (out_width) *out_width = ihdr_w;
    if (out_height) *out_height = ihdr_h;
    return true;
}

static bool jpeg_has_bounded_sof_dimensions(const uint8_t *p,
                                            size_t len,
                                            uint32_t *out_width,
                                            uint32_t *out_height) {
    if (!p || len < 4u || p[0] != 0xFFu || p[1] != 0xD8u || p[2] != 0xFFu) {
        return false;
    }
    size_t pos = 2u;
    size_t markers = 0u;
    while (pos < len && markers < kKiDockMaxJpegMarkers) {
        if (p[pos] != 0xFFu) return false;
        while (pos < len && p[pos] == 0xFFu) {
            pos++;
        }
        if (pos >= len) return false;
        uint8_t marker = p[pos++];
        markers++;

        if (marker == 0x00u || marker == 0xD9u || marker == 0xDAu) {
            return false;
        }
        if (marker == 0x01u || (marker >= 0xD0u && marker <= 0xD7u)) {
            continue;
        }
        if (len - pos < 2u) return false;
        uint16_t seg_len = read_be16(p + pos);
        if (seg_len < 2u || (size_t)seg_len > len - pos) return false;

        bool is_sof =
            (marker >= 0xC0u && marker <= 0xC3u) ||
            (marker >= 0xC5u && marker <= 0xC7u) ||
            (marker >= 0xC9u && marker <= 0xCBu) ||
            (marker >= 0xCDu && marker <= 0xCFu);
        if (is_sof) {
            if (seg_len < 7u) return false;
            uint32_t h = (uint32_t)read_be16(p + pos + 3u);
            uint32_t w = (uint32_t)read_be16(p + pos + 5u);
            if (w == 0u || h == 0u ||
                w > KIDOCK_ICON_MAX_PIXEL_DIM || h > KIDOCK_ICON_MAX_PIXEL_DIM) {
                return false;
            }
            if (out_width) *out_width = w;
            if (out_height) *out_height = h;
            return true;
        }
        pos += (size_t)seg_len;
    }
    return false;
}

kidock_icns_image_format_t kidock_icns_detect_raster_format(const uint8_t *payload,
                                                            size_t payload_len,
                                                            uint32_t *out_width) {
    static const uint8_t kPngSig[8] = {0x89u, 0x50u, 0x4Eu, 0x47u, 0x0Du, 0x0Au, 0x1Au, 0x0Au};
    if (out_width) *out_width = 0u;
    if (!payload) return KIDOCK_ICNS_IMAGE_NONE;

    if (payload_len >= 33u &&
        memcmp(payload, kPngSig, sizeof(kPngSig)) == 0 &&
        read_be32(payload + 8u) == 13u &&
        memcmp(payload + 12u, "IHDR", 4u) == 0) {
        uint32_t w = read_be32(payload + 16u);
        uint32_t h = read_be32(payload + 20u);
        if (w > 0u && h > 0u &&
            w <= KIDOCK_ICON_MAX_PIXEL_DIM && h <= KIDOCK_ICON_MAX_PIXEL_DIM) {
            if (out_width) *out_width = w;
            return KIDOCK_ICNS_IMAGE_PNG;
        }
        return KIDOCK_ICNS_IMAGE_NONE;
    }

    uint32_t w = 0u, h = 0u;
    if (jpeg_has_bounded_sof_dimensions(payload, payload_len, &w, &h)) {
        if (out_width) *out_width = w;
        return KIDOCK_ICNS_IMAGE_JPEG;
    }
    if (jp2_has_bounded_ihdr_dimensions(payload, payload_len, &w, &h) ||
        j2k_has_bounded_siz_dimensions(payload, payload_len, &w, &h)) {
        if (out_width) *out_width = w;
        return KIDOCK_ICNS_IMAGE_JP2;
    }
    return KIDOCK_ICNS_IMAGE_NONE;
}

/*
 * Strict bounds-checked ICNS PackBits RLE decoder/validator.
 * Pass dst == NULL to validate stream integrity and exact output byte count
 * without allocating or writing memory.
 */
static bool icns_rle_decode(const uint8_t *src,
                            size_t src_len,
                            uint8_t *dst,
                            size_t expected_len) {
    if (!src || expected_len == 0u) return false;
    size_t in_pos = 0u;
    size_t out_pos = 0u;
    while (in_pos < src_len) {
        uint8_t ctrl = src[in_pos++];
        if (ctrl < 0x80u) {
            size_t count = (size_t)ctrl + 1u;
            if (count > src_len - in_pos || count > expected_len - out_pos) {
                return false;
            }
            if (dst) {
                memcpy(dst + out_pos, src + in_pos, count);
            }
            in_pos += count;
            out_pos += count;
        } else {
            size_t count = (size_t)ctrl - 125u;
            if (in_pos >= src_len || count > expected_len - out_pos) {
                return false;
            }
            uint8_t val = src[in_pos++];
            if (dst) {
                memset(dst + out_pos, val, count);
            }
            out_pos += count;
        }
    }
    return (in_pos == src_len) && (out_pos == expected_len);
}

static bool icns_classic_rgb_payload_valid(uint32_t fourcc,
                                           uint32_t pixel_size,
                                           const uint8_t *payload,
                                           size_t payload_len) {
    if (!payload || pixel_size == 0u || pixel_size > KIDOCK_ICON_MAX_PACKBITS_DIM) return false;
    size_t npix = (size_t)pixel_size * (size_t)pixel_size;
    if (payload_len == 4u * npix) {
        return true;
    }
    size_t rgb_len = 3u * npix;
    if (fourcc == make_fourcc('i', 't', '3', '2') &&
        payload_len >= 4u && read_be32(payload) == 0u &&
        icns_rle_decode(payload + 4u, payload_len - 4u, NULL, rgb_len)) {
        return true;
    }
    return icns_rle_decode(payload, payload_len, NULL, rgb_len);
}

static bool icns_argb_payload_valid(uint32_t pixel_size,
                                    const uint8_t *payload,
                                    size_t payload_len) {
    if (!payload || pixel_size == 0u || pixel_size > KIDOCK_ICON_MAX_PACKBITS_DIM) return false;
    if (payload_len <= 4u || memcmp(payload, "ARGB", 4u) != 0) return false;
    size_t argb_len = 4u * (size_t)pixel_size * (size_t)pixel_size;
    return icns_rle_decode(payload + 4u, payload_len - 4u, NULL, argb_len);
}

static int icns_format_priority(kidock_icns_image_format_t fmt) {
    switch (fmt) {
        case KIDOCK_ICNS_IMAGE_PNG:           return 5;
        case KIDOCK_ICNS_IMAGE_JP2:           return 4;
        case KIDOCK_ICNS_IMAGE_JPEG:          return 3;
        case KIDOCK_ICNS_IMAGE_PACKBITS_ARGB: return 2;
        case KIDOCK_ICNS_IMAGE_PACKBITS_RGB:  return 1;
        default:                              return 0;
    }
}

static int compare_icns_slices(const kidock_icns_image_slice_t *a,
                               const kidock_icns_image_slice_t *b) {
    if (a->pixel_size != b->pixel_size) {
        return (a->pixel_size > b->pixel_size) ? -1 : 1;
    }
    int pa = icns_format_priority(a->format);
    int pb = icns_format_priority(b->format);
    if (pa != pb) {
        return (pa > pb) ? -1 : 1;
    }
    if (a->length != b->length) {
        return (a->length > b->length) ? -1 : 1;
    }
    return 0;
}

static void insert_sorted_slice(kidock_icns_image_slice_t *arr,
                                size_t *count,
                                size_t cap,
                                kidock_icns_image_slice_t item) {
    if (!arr || !count || cap == 0u) return;
    size_t n = *count;
    size_t pos = n;
    for (size_t i = 0u; i < n; i++) {
        if (compare_icns_slices(&item, &arr[i]) < 0) {
            pos = i;
            break;
        }
    }
    if (pos >= cap) return;
    size_t end = (n < cap) ? n : (cap - 1u);
    for (size_t j = end; j > pos; j--) {
        arr[j] = arr[j - 1u];
    }
    arr[pos] = item;
    if (n < cap) {
        *count = n + 1u;
    }
}

bool kidock_icns_collect_image_slices(const uint8_t *data,
                                      size_t len,
                                      kidock_icns_image_slice_t *out_slices,
                                      size_t max_slices,
                                      size_t *out_count) {
    if (out_count) *out_count = 0u;
    if (!data || len < 8u) return false;
    if (read_be32(data) != make_fourcc('i', 'c', 'n', 's')) return false;

    uint32_t declared_total = read_be32(data + 4u);
    if (declared_total < 8u || (size_t)declared_total > len) {
        return false;
    }

    size_t total_len = (size_t)declared_total;
    size_t offset = 8u;
    size_t chunks_seen = 0u;
    size_t collected = 0u;
    kidock_icns_image_slice_t local_buf[kKiDockMaxCandidateSlices];
    kidock_icns_image_slice_t *target_buf = out_slices ? out_slices : local_buf;
    size_t target_cap = out_slices ? max_slices : kKiDockMaxCandidateSlices;

    size_t mask_offsets[4] = {0u, 0u, 0u, 0u};
    size_t mask_lengths[4] = {0u, 0u, 0u, 0u};

    while (offset < total_len) {
        if (chunks_seen >= kKiDockMaxIcnsChunks) {
            return false;
        }
        if (total_len - offset < 8u) {
            return false;
        }
        uint32_t fourcc = read_be32(data + offset);
        uint32_t chunk_len = read_be32(data + offset + 4u);
        if (chunk_len < 8u || (size_t)chunk_len > total_len - offset) {
            return false;
        }

        size_t payload_offset = offset + 8u;
        size_t payload_len = (size_t)chunk_len - 8u;

        size_t expected_mask_len = 0u;
        int mask_slot = classic_mask_slot_for_mask_fourcc(fourcc, &expected_mask_len);
        if (mask_slot >= 0 && payload_len == expected_mask_len) {
            mask_offsets[mask_slot] = payload_offset;
            mask_lengths[mask_slot] = payload_len;
        } else {
            uint32_t px = kidock_icns_pixel_size_for_fourcc(fourcc);
            if (px > 0u && payload_len > 0u) {
                kidock_icns_image_format_t fmt = KIDOCK_ICNS_IMAGE_NONE;
                if (is_classic_rgb_fourcc(fourcc)) {
                    if (icns_classic_rgb_payload_valid(fourcc, px, data + payload_offset, payload_len)) {
                        fmt = KIDOCK_ICNS_IMAGE_PACKBITS_RGB;
                    }
                } else {
                    fmt = kidock_icns_detect_raster_format(data + payload_offset, payload_len, NULL);
                    if (fmt == KIDOCK_ICNS_IMAGE_NONE &&
                        icns_argb_payload_valid(px, data + payload_offset, payload_len)) {
                        fmt = KIDOCK_ICNS_IMAGE_PACKBITS_ARGB;
                    }
                }
                if (fmt != KIDOCK_ICNS_IMAGE_NONE) {
                    kidock_icns_image_slice_t slice;
                    memset(&slice, 0, sizeof(slice));
                    slice.offset = payload_offset;
                    slice.length = payload_len;
                    slice.pixel_size = px;
                    slice.fourcc = fourcc;
                    slice.format = fmt;
                    insert_sorted_slice(target_buf, &collected, target_cap, slice);
                }
            }
        }

        offset += (size_t)chunk_len;
        chunks_seen++;
    }

    for (size_t i = 0u; i < collected; i++) {
        if (target_buf[i].format == KIDOCK_ICNS_IMAGE_PACKBITS_RGB) {
            int slot = classic_mask_slot_for_rgb_fourcc(target_buf[i].fourcc);
            if (slot >= 0 && mask_lengths[slot] > 0u) {
                target_buf[i].mask_offset = mask_offsets[slot];
                target_buf[i].mask_length = mask_lengths[slot];
            }
        }
    }

    if (out_count) *out_count = collected;
    return true;
}

bool kidock_icns_extract_best_image(const uint8_t *data,
                                    size_t len,
                                    kidock_icns_image_slice_t *out_slice) {
    kidock_icns_image_slice_t best;
    memset(&best, 0, sizeof(best));
    size_t count = 0u;
    if (!kidock_icns_collect_image_slices(data, len, &best, 1u, &count) || count == 0u) {
        return false;
    }
    if (out_slice) *out_slice = best;
    return true;
}

bool kidock_icns_decode_packbits_rgba(const uint8_t *icns_data,
                                      size_t icns_len,
                                      const kidock_icns_image_slice_t *slice,
                                      uint8_t *out_rgba,
                                      size_t out_rgba_len) {
    if (!icns_data || !slice || !out_rgba) return false;
    if (slice->pixel_size == 0u || slice->pixel_size > KIDOCK_ICON_MAX_PACKBITS_DIM) return false;
    if (slice->offset > icns_len || slice->length == 0u || slice->length > icns_len - slice->offset) {
        return false;
    }

    size_t npix = (size_t)slice->pixel_size * (size_t)slice->pixel_size;
    size_t needed_rgba = npix * 4u;
    if (out_rgba_len < needed_rgba) return false;

    const uint8_t *payload = icns_data + slice->offset;
    size_t payload_len = slice->length;

    if (slice->format == KIDOCK_ICNS_IMAGE_PACKBITS_RGB) {
        const uint8_t *mask = NULL;
        if (slice->mask_length > 0u) {
            if (slice->mask_length != npix ||
                slice->mask_offset > icns_len ||
                slice->mask_length > icns_len - slice->mask_offset) {
                return false;
            }
            mask = icns_data + slice->mask_offset;
        }

        if (payload_len == 4u * npix) {
            for (size_t i = 0u; i < npix; i++) {
                uint8_t r = payload[i * 4u + 1u];
                uint8_t g = payload[i * 4u + 2u];
                uint8_t b = payload[i * 4u + 3u];
                uint8_t a = mask ? mask[i] : 0xFFu;
                out_rgba[i * 4u + 0u] = premul_channel_u8(r, a);
                out_rgba[i * 4u + 1u] = premul_channel_u8(g, a);
                out_rgba[i * 4u + 2u] = premul_channel_u8(b, a);
                out_rgba[i * 4u + 3u] = a;
            }
            return true;
        }

        size_t rgb_len = npix * 3u;
        uint8_t *planar = (uint8_t *)malloc(rgb_len);
        if (!planar) return false;

        bool decoded = false;
        if (slice->fourcc == make_fourcc('i', 't', '3', '2') &&
            payload_len >= 4u && read_be32(payload) == 0u) {
            decoded = icns_rle_decode(payload + 4u, payload_len - 4u, planar, rgb_len);
        }
        if (!decoded) {
            decoded = icns_rle_decode(payload, payload_len, planar, rgb_len);
        }
        if (!decoded) {
            free(planar);
            return false;
        }

        const uint8_t *r_plane = planar;
        const uint8_t *g_plane = planar + npix;
        const uint8_t *b_plane = planar + 2u * npix;
        for (size_t i = 0u; i < npix; i++) {
            uint8_t a = mask ? mask[i] : 0xFFu;
            out_rgba[i * 4u + 0u] = premul_channel_u8(r_plane[i], a);
            out_rgba[i * 4u + 1u] = premul_channel_u8(g_plane[i], a);
            out_rgba[i * 4u + 2u] = premul_channel_u8(b_plane[i], a);
            out_rgba[i * 4u + 3u] = a;
        }
        free(planar);
        return true;
    }

    if (slice->format == KIDOCK_ICNS_IMAGE_PACKBITS_ARGB) {
        if (payload_len <= 4u || memcmp(payload, "ARGB", 4u) != 0) return false;
        size_t argb_len = npix * 4u;
        uint8_t *planar = (uint8_t *)malloc(argb_len);
        if (!planar) return false;

        bool decoded = icns_rle_decode(payload + 4u, payload_len - 4u, planar, argb_len);
        if (!decoded) {
            free(planar);
            return false;
        }

        const uint8_t *a_plane = planar;
        const uint8_t *r_plane = planar + npix;
        const uint8_t *g_plane = planar + 2u * npix;
        const uint8_t *b_plane = planar + 3u * npix;
        for (size_t i = 0u; i < npix; i++) {
            uint8_t a = a_plane[i];
            out_rgba[i * 4u + 0u] = premul_channel_u8(r_plane[i], a);
            out_rgba[i * 4u + 1u] = premul_channel_u8(g_plane[i], a);
            out_rgba[i * 4u + 2u] = premul_channel_u8(b_plane[i], a);
            out_rgba[i * 4u + 3u] = a;
        }
        free(planar);
        return true;
    }

    return false;
}
