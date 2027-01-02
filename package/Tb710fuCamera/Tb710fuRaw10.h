// SPDX-License-Identifier: BSD-2-Clause-Patent
// TB710FU RAW10 (OV13B10 / GC13A2) to UVC YUY2, no SIMD or floating point.
// Bilinear Bayer interpolation with sub-pixel sampling plus mild luma unsharp.
#pragma once

#include "Tb710fuCamera.h"
#include <string.h>

namespace tb710fu_raw {
static const uint8_t kGammaLut[256] = {
      0,  21,  28,  34,  39,  43,  46,  50,  53,  56,  59,  61,  64,  66,  68,  70,
     72,  74,  76,  78,  80,  82,  84,  85,  87,  89,  90,  92,  93,  95,  96,  98,
     99, 100, 102, 103, 104, 106, 107, 108, 109, 111, 112, 113, 114, 115, 116, 118,
    119, 120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 134,
    135, 136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 145, 146, 147, 148, 149,
    150, 151, 151, 152, 153, 154, 155, 156, 156, 157, 158, 159, 160, 160, 161, 162,
    163, 164, 164, 165, 166, 167, 167, 168, 169, 170, 170, 171, 172, 172, 173, 174,
    175, 175, 176, 177, 177, 178, 179, 179, 180, 181, 181, 182, 183, 183, 184, 185,
    185, 186, 187, 187, 188, 189, 189, 190, 191, 191, 192, 192, 193, 194, 194, 195,
    196, 196, 197, 197, 198, 199, 199, 200, 200, 201, 202, 202, 203, 203, 204, 205,
    205, 206, 206, 207, 207, 208, 209, 209, 210, 210, 211, 211, 212, 212, 213, 214,
    214, 215, 215, 216, 216, 217, 217, 218, 218, 219, 219, 220, 221, 221, 222, 222,
    223, 223, 224, 224, 225, 225, 226, 226, 227, 227, 228, 228, 229, 229, 230, 230,
    231, 231, 232, 232, 233, 233, 234, 234, 235, 235, 236, 236, 237, 237, 238, 238,
    239, 239, 240, 240, 241, 241, 242, 242, 243, 243, 244, 244, 245, 245, 245, 246,
    246, 247, 247, 248, 248, 249, 249, 250, 250, 251, 251, 252, 252, 253, 253, 255
};

// One instance belongs to the active IFE stream, under the camera lock.
// Keeping the maps here avoids per-frame allocation and a large kernel stack.
struct Plan {
    uint16_t rx0[kTbCamOutWidth], rx1[kTbCamOutWidth];
    uint16_t bx0[kTbCamOutWidth], bx1[kTbCamOutWidth];
    uint16_t g1x0[kTbCamOutWidth], g1x1[kTbCamOutWidth];
    uint16_t g2x0[kTbCamOutWidth], g2x1[kTbCamOutWidth];
    uint16_t rwx[kTbCamOutWidth], bwx[kTbCamOutWidth];
    uint16_t g1wx[kTbCamOutWidth], g2wx[kTbCamOutWidth];
    uint8_t red[256], green[511], blue[256];
};

struct Stats {
    uint32_t sumR, sumG, sumB, count, yMin, yMax;
};

static inline uint32_t level(uint32_t raw) { return raw > 16u ? raw - 16u : 0; }

static inline uint8_t correct(uint32_t raw, uint32_t gain)
{
    const uint32_t value = (level(raw) * gain) >> 8;
    return kGammaLut[value < 256u ? value : 255u];
}

// Packed RAW10: 4 pixels in 5 bytes. Byte offset of pixel x inside a row.
static inline uint32_t rawByte(uint32_t x) { return x + (x >> 2); }

// Horizontal tap pair for a channel lattice with parity px (0 or 1) and
// 8-bit sub-pixel position fx256 (1/256 source pixels).
static inline void taps(uint32_t fx256, uint32_t px, uint32_t width,
                        uint16_t &o0, uint16_t &o1, uint16_t &w)
{
    int32_t u = int32_t(fx256) - int32_t(px * 256u);
    uint32_t i = 0, t = 0;
    if (u <= 0) {
        i = 0; t = 0;
    } else {
        i = uint32_t(u) / 512u;
        t = uint32_t(u) - i * 512u;
    }
    uint32_t x0 = px + 2u * i;
    uint32_t x1 = x0 + 2u;
    if (x0 >= width) x0 = (width - 1u) & ~1u;
    if (x1 >= width) { x1 = x0; t = 0; }
    o0 = uint16_t(rawByte(x0));
    o1 = uint16_t(rawByte(x1));
    w = uint16_t(t);
}

static inline void prepare(Plan &plan, uint32_t width, bool mirror, unsigned bayer,
                           uint32_t r, uint32_t g, uint32_t b)
{
    // Bayer code: 0=GRBG, 1=RGGB, 2=BGGR, 3=GBRG (top-left 2x2 arrangement).
    static const uint8_t rxp[4]  = { 1, 0, 1, 0 };
    static const uint8_t bxp[4]  = { 0, 1, 0, 1 };
    static const uint8_t g1xp[4] = { 0, 1, 1, 0 };
    static const uint8_t g2xp[4] = { 1, 0, 0, 1 };
    const uint32_t rp = rxp[bayer & 3u], bp = bxp[bayer & 3u];
    const uint32_t g1p = g1xp[bayer & 3u], g2p = g2xp[bayer & 3u];
    for (unsigned i = 0; i < kTbCamOutWidth; ++i) {
        const unsigned dx = mirror ? kTbCamOutWidth - 1u - i : i;
        // Centre of the output pixel in 1/256 source pixels.
        const uint32_t fx256 = uint32_t((uint64_t(2u * dx + 1u) * width * 128u) /
                                        kTbCamOutWidth);
        taps(fx256, rp, width, plan.rx0[i], plan.rx1[i], plan.rwx[i]);
        taps(fx256, bp, width, plan.bx0[i], plan.bx1[i], plan.bwx[i]);
        taps(fx256, g1p, width, plan.g1x0[i], plan.g1x1[i], plan.g1wx[i]);
        taps(fx256, g2p, width, plan.g2x0[i], plan.g2x1[i], plan.g2wx[i]);
    }
    for (unsigned i = 0; i < 256; ++i) {
        plan.red[i] = correct(i, r);
        plan.blue[i] = correct(i, b);
    }
    for (unsigned i = 0; i < 511; ++i) plan.green[i] = correct(i >> 1, g);
}

// RAW10 conversion reads both rows of each Bayer pair. The capture worker
// can synchronize just this span after DMA. Initialization and full-sensor
// diagnostics still maintain the entire buffer.
struct Rows {
    uint32_t top, count;
    uint32_t offset(uint32_t stride) const { return top * stride; }
    uint32_t bytes(uint32_t stride) const { return count * stride; }
};

static inline Rows visibleRows(uint32_t width, uint32_t height) {
    const uint32_t target = (width * 9u) / 16u;
    const uint32_t rows = (target < height ? target : height) & ~1u;
    return {((height - rows) / 2u) & ~1u, rows};
}

static inline uint32_t bilerp(uint32_t a0, uint32_t a1, uint32_t b0, uint32_t b1,
                              uint32_t wx, uint32_t wy)
{
    const uint32_t top = a0 * (512u - wx) + a1 * wx;
    const uint32_t bot = b0 * (512u - wx) + b1 * wx;
    return (top * (512u - wy) + bot * wy) >> 18;
}

static inline bool convert(Plan &plan, Stats &stats, const uint8_t *raw,
                           uint32_t width, uint32_t height, uint32_t stride,
                           unsigned bayer, bool mirror, bool flip, uint32_t rGain,
                           uint32_t gGain, uint32_t bGain, uint8_t *dst)
{
    if (!raw || !dst || bayer >= 4 || width < 4 || (width & 3) || width > 4096 ||
        height < 2 || height > 4096 || stride < (width / 4) * 5 || stride > 8192 ||
        rGain > 65535 || gGain > 65535 || bGain > 65535) return false;
    prepare(plan, width, mirror, bayer, rGain, gGain, bGain);
    const Rows crop = visibleRows(width, height);
    constexpr unsigned rowBytes = kTbCamOutWidth * 2u;
    static const uint8_t ryp[4]  = { 0, 0, 1, 1 };
    static const uint8_t byp[4]  = { 1, 1, 0, 0 };
    static const uint8_t g1yp[4] = { 0, 0, 0, 0 };
    static const uint8_t g2yp[4] = { 1, 1, 1, 1 };
    const uint32_t rp = ryp[bayer & 3u], bp = byp[bayer & 3u];
    const uint32_t g1p = g1yp[bayer & 3u], g2p = g2yp[bayer & 3u];
    stats = {0, 0, 0, 0, 255, 0};

    for (unsigned oy = 0; oy < kTbCamOutHeight; ++oy) {
        const unsigned dy = flip ? kTbCamOutHeight - 1u - oy : oy;
        const uint32_t sy256 = crop.top * 256u +
            uint32_t((uint64_t(2u * dy + 1u) * crop.count * 128u) / kTbCamOutHeight);
        uint8_t *out = dst + oy * rowBytes;
        // Vertical tap pairs for each channel lattice.
        uint32_t vr0 = 0, vr1 = 0, vrw = 0, vb0 = 0, vb1 = 0, vbw = 0;
        uint32_t vg10 = 0, vg11 = 0, vg1w = 0, vg20 = 0, vg21 = 0, vg2w = 0;
        {
            auto vtaps = [&](uint32_t py, uint32_t &o0, uint32_t &o1, uint32_t &w) {
                int32_t v = int32_t(sy256) - int32_t(py * 256u);
                uint32_t j = 0, t = 0;
                if (v <= 0) { j = 0; t = 0; }
                else { j = uint32_t(v) / 512u; t = uint32_t(v) - j * 512u; }
                uint32_t y0 = py + 2u * j;
                uint32_t y1 = y0 + 2u;
                if (y0 >= height) y0 = (height - 1u) & ~1u;
                if (y1 >= height) { y1 = y0; t = 0; }
                o0 = y0 * stride; o1 = y1 * stride; w = t;
            };
            vtaps(rp, vr0, vr1, vrw);
            vtaps(bp, vb0, vb1, vbw);
            vtaps(g1p, vg10, vg11, vg1w);
            vtaps(g2p, vg20, vg21, vg2w);
        }
        const uint8_t *r0p = raw + vr0, *r1p = raw + vr1;
        const uint8_t *b0p = raw + vb0, *b1p = raw + vb1;
        const uint8_t *g10p = raw + vg10, *g11p = raw + vg11;
        const uint8_t *g20p = raw + vg20, *g21p = raw + vg21;

        for (unsigned i = 0; i < kTbCamOutWidth; i += 2) {
            uint32_t rr[2], gg[2], bb[2];
            for (unsigned k = 0; k < 2; ++k) {
                const unsigned idx = i + k;
                const uint32_t rwx = plan.rwx[idx], bwx = plan.bwx[idx];
                const uint32_t g1wx = plan.g1wx[idx], g2wx = plan.g2wx[idx];
                const uint32_t rv = bilerp(r0p[plan.rx0[idx]], r0p[plan.rx1[idx]],
                                           r1p[plan.rx0[idx]], r1p[plan.rx1[idx]], rwx, vrw);
                const uint32_t bv = bilerp(b0p[plan.bx0[idx]], b0p[plan.bx1[idx]],
                                           b1p[plan.bx0[idx]], b1p[plan.bx1[idx]], bwx, vbw);
                const uint32_t g1v = bilerp(g10p[plan.g1x0[idx]], g10p[plan.g1x1[idx]],
                                            g11p[plan.g1x0[idx]], g11p[plan.g1x1[idx]], g1wx, vg1w);
                const uint32_t g2v = bilerp(g20p[plan.g2x0[idx]], g20p[plan.g2x1[idx]],
                                            g21p[plan.g2x0[idx]], g21p[plan.g2x1[idx]], g2wx, vg2w);
                const uint32_t gsum = g1v + g2v;
                rr[k] = plan.red[rv < 256u ? rv : 255u];
                gg[k] = plan.green[gsum < 511u ? gsum : 510u];
                bb[k] = plan.blue[bv < 256u ? bv : 255u];
                if ((oy & 15u) == 0u && (idx & 31u) == 0u) {
                    stats.sumR += level(rv);
                    stats.sumG += level(gsum >> 1);
                    stats.sumB += level(bv);
                    ++stats.count;
                }
            }
            const uint32_t r0 = rr[0], r1 = rr[1], g0 = gg[0], g1 = gg[1], b0 = bb[0], b1 = bb[1];
            const uint32_t rm = (r0 + r1) >> 1, gm = (g0 + g1) >> 1, bm = (b0 + b1) >> 1;
            const uint32_t y = (((r0 | (r1 << 16)) * 77u + (g0 | (g1 << 16)) * 150u +
                (b0 | (b1 << 16)) * 29u) >> 8) & 0x00ff00ffu;
            const uint32_t uv = 0x80008000u + ((128u << 16) - 43u) * rm -
                ((107u << 16) + 85u) * gm + (128u - (21u << 16)) * bm;
            const uint32_t pair = y | (uv & 0xff00ff00u);
            __builtin_memcpy(out + i * 2, &pair, sizeof(pair));
            if ((oy & 15u) == 0u && (i & 31u) == 0u) {
                const uint32_t yy = pair & 0xffu;
                if (yy < stats.yMin) stats.yMin = yy;
                if (yy > stats.yMax) stats.yMax = yy;
            }
        }
    }

    // Mild luma unsharp mask: Y + 3/8 * (Y - mean of 4 neighbours).
    for (unsigned oy = 0; oy < kTbCamOutHeight; ++oy) {
        uint8_t *row = dst + oy * rowBytes;
        const uint8_t *up = oy ? dst + (oy - 1u) * rowBytes : row;
        const uint8_t *dn = oy + 1u < kTbCamOutHeight ? dst + (oy + 1u) * rowBytes : row;
        for (unsigned x = 0; x < kTbCamOutWidth; ++x) {
            const uint32_t c = row[2u * x];
            const uint32_t l = row[2u * (x ? x - 1u : 0u)];
            const uint32_t r = row[2u * (x + 1u < kTbCamOutWidth ? x + 1u : x)];
            const uint32_t u = up[2u * x];
            const uint32_t d = dn[2u * x];
            const int32_t blur = int32_t((l + r + u + d + 2u) >> 2);
            const int32_t delta = (int32_t(c) - blur) * 3;
            int32_t s = int32_t(c) + (delta >> 3);
            if (s < 0) s = 0;
            if (s > 255) s = 255;
            row[2u * x] = uint8_t(s);
        }
    }
    return true;
}

} // namespace tb710fu_raw
