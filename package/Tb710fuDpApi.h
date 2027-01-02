/* SPDX-License-Identifier: BSD-2-Clause-Patent
 * Public C interface between TB710FU DisplayPort controller (Tb710fuOtg) and
 * native macOS external framebuffer driver (Tb710fuExternalDisplay).
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define TB710FU_DP_MAX_MODES 16u

typedef struct Tb710fuDpTiming {
    uint32_t pixel_clock_khz;
    uint16_t h_active;
    uint16_t h_blank;
    uint16_t h_front_porch;
    uint16_t h_sync_width;
    uint16_t v_active;
    uint16_t v_blank;
    uint16_t v_front_porch;
    uint16_t v_sync_width;
    uint16_t refresh_hz;
    uint8_t  h_sync_neg;
    uint8_t  v_sync_neg;
    uint8_t  preferred;
    uint8_t  timing_key; /* CTA VIC 1..127, DTD slots 128..181, panel timing 192 */
} Tb710fuDpTiming;

typedef void (*Tb710fuDpHotplugCb)(bool plug, void *ctx);
typedef void (*Tb710fuDpRefFn)(void *ctx);

#ifdef __cplusplus
extern "C" {
#endif

void     tb710fu_dp_set_hotplug_cb(Tb710fuDpHotplugCb cb, void *ctx,
                                   Tb710fuDpRefFn retain_fn, Tb710fuDpRefFn release_fn);
void     tb710fu_dp_clear_hotplug_cb(void *ctx);
uint64_t tb710fu_dp_hotplug_token(void *ctx, bool plug);
bool     tb710fu_dp_hotplug_token_current(void *ctx, uint64_t token);
bool     tb710fu_dp_is_connected(void);
uint32_t tb710fu_dp_max_pclk_khz(void);
unsigned tb710fu_dp_get_modes(Tb710fuDpTiming *out, unsigned cap, Tb710fuDpTiming *native);
bool     tb710fu_dp_get_active_mode(Tb710fuDpTiming *out);
unsigned tb710fu_dp_get_edid(uint8_t *out, unsigned cap);
void     tb710fu_dp_get_identity(char mfg[4], uint16_t *product_id,
                                 uint8_t *width_cm, uint8_t *height_cm, char name[16]);

/* Defer OUT to the DP worker: the caller can already own the IOMFB command gate. */
void     tb710fu_dp_stream_fault(int error);
bool     tb710fu_dp_dpu_start(const Tb710fuDpTiming *mode, uint32_t iova,
                              uint32_t stride, bool solid_black);
bool     tb710fu_dp_dpu_flip(uint32_t iova, uint32_t stride, uint32_t width, uint32_t height,
                             bool solid_black, uint32_t *submitted_frame, bool surface);
bool     tb710fu_dp_dpu_stop(void);
/* Timings may be usable before WindowServer has submitted any pixels. */
bool     tb710fu_dp_dpu_confirm(const Tb710fuDpTiming *mode, bool *scanning);
/* Stream-local first-surface watchdog. Ticket 0 means no action. */
uint32_t tb710fu_dp_dpu_waiting(const Tb710fuDpTiming *mode);
bool     tb710fu_dp_dpu_reannounce(const Tb710fuDpTiming *mode, uint32_t ticket);
bool     tb710fu_dp_dpu_is_active(void);
/* A polled frame cannot release a pin until INTF advanced AND CTL settled. */
bool     tb710fu_dp_dpu_latched_after(uint32_t submitted_frame, bool check_stall);
bool     tb710fu_dp_set_sink_power(bool on);
/* Non-blocking observation from display power workers; event must be a literal. */
void     tb710fu_dp_note_power(const char *event);

void     tb710fu_ext_vblank_register(void (*cb)(uint64_t absTime, uint64_t contTime, void *ctx), void *ctx);
void     tb710fu_ext_vblank_enable(bool on);
uint32_t tb710fu_ext_vblank_count(void);
uint32_t tb710fu_ext_underruns(bool *armed);
void     tb710fu_ext_display_stats(uint32_t out[23]);
void     tb710fu_ext_display_publish_dt(void);
bool     tb710fu_ext_display_connected(void);
void     tb710fu_gop_note_ext_hotplug(void);
/* DP lock -> panel lock. An owner must release only after CTL4 is idle. */
bool     tb710fu_gop_lend_panel(bool acquire);
void     tb710fu_dp_exit_exclusive(void);

#ifdef __cplusplus
}

// SM8650 TOP0: ownership, W1C and accounting are independent of callbacks.
// Serialize service with enable/disable, then dispatch only the vblank bit.
struct Tb710fuDpIrq {
    static constexpr uint32_t underrun = 1u << 24, vsync = 1u << 25, mask = underrun | vsync;
    uint32_t blanks, underruns;
    uint32_t service(uint32_t enabled, uint32_t pending) {
        const uint32_t fired = pending & enabled & mask;
        if (fired & underrun) __atomic_fetch_add(&underruns, 1u, __ATOMIC_RELAXED);
        if (fired & vsync) __atomic_fetch_add(&blanks, 1u, __ATOMIC_RELAXED);
        return fired;
    }
};

/* IOAV uses Q16.16 Hz; IOMFB uses Q32.32 seconds. Always derive both
 * from the wire timing, never from the rounded menu label (e.g. 59.94). */
struct Tb710fuDpCadence {
    uint32_t hzQ16;
    uint64_t periodQ32;
    uint64_t periodNs;
};

static inline Tb710fuDpCadence tb710fuDpCadence(const Tb710fuDpTiming &m) {
    const uint64_t clocks = (uint64_t)(m.h_active + m.h_blank) * (m.v_active + m.v_blank);
    const uint64_t rate = (uint64_t)m.pixel_clock_khz * 1000u;
    if (!clocks || !rate) return {60u << 16, (1ull << 32) / 60u, 1000000000ull / 60u};
    return {(uint32_t)(((rate << 16) + clocks / 2u) / clocks),
            ((clocks << 32) + rate / 2u) / rate,
            (clocks * 1000000000ull + rate / 2u) / rate};
}

// getRefreshAttributes(fixed=false) describes the range for this physical
// size. Never borrow the fastest rate from a smaller raster or report that
// rate to the actual vsync/flip scheduler. The IOAV elements stay discrete.
struct Tb710fuDpIntervals {
    Tb710fuDpCadence shortest, longest;
};

static inline Tb710fuDpIntervals tb710fuDpIntervals(const Tb710fuDpTiming &active,
                                                    const Tb710fuDpTiming *modes, unsigned count) {
    const auto current = tb710fuDpCadence(active);
    Tb710fuDpIntervals r = {current, current};
    for (unsigned i = 0; i < count; ++i) {
        const auto &m = modes[i];
        if (m.h_active != active.h_active || m.v_active != active.v_active) continue;
        const auto c = tb710fuDpCadence(m);
        if (c.periodQ32 < r.shortest.periodQ32) r.shortest = c;
        if (c.periodQ32 > r.longest.periodQ32) r.longest = c;
    }
    return r;
}

/* An index into the bandwidth-filtered list is not a persistent mode ID.
 * Keep the same ID across retrains, even when e.g. 4K is filtered out. */
static inline uint32_t tb710fuDpTimingID(const Tb710fuDpTiming &m) {
    return 0x2100u + m.timing_key;
}

/* 26C5035r reuses the layer-disable bits for completion after validateSwap.
 * Remember the accepted source instead of decoding those mutable bits twice.
 * The IOMFB queue owns both pointers through completion; never retain them here. */
template <class Request, class Surface>
struct Tb710fuDpValidatedSwaps {
    enum class Source { Invalid, Layer, Fill };
    struct Entry {
        const Request *request;
        const Surface *surface;
        uint32_t fillArgb;

        Source sourceFor(const Surface *current) const {
            if (!request || current != surface) return Source::Invalid;
            return surface ? Source::Layer : Source::Fill;
        }
    };
    Entry entries[16];

    const Entry *find(const Request *request) const {
        if (!request) return nullptr;
        for (const auto &entry : entries) if (entry.request == request) return &entry;
        return nullptr;
    }
    bool accept(const Request *request, const Surface *surface, uint32_t background) {
        if (!request) return false;
        const uint32_t fill = surface ? 0u : (background | 0xff000000u);
        if (const auto *entry = find(request))
            return entry->surface == surface && entry->fillArgb == fill;
        for (auto &entry : entries) {
            if (!entry.request) {
                entry = {request, surface, fill};
                return true;
            }
        }
        return false;
    }
    void forget(const Request *request) {
        for (auto &entry : entries) if (entry.request == request) entry = {};
    }
    void clear() {
        for (auto &entry : entries) entry = {};
    }
};

// SSPP_DMA has no scaler. For a scaled WindowServer desktop the memory
// geometry can differ from the selected wire mode. As in the native GOP
// scaled blit, use integer pixel coordinates and never crop to min(src,dst).
// Fit non-matching aspects centrally; a 1920x1080 desktop on UHD is exact 2x.
struct Tb710fuDpImage {
    uint32_t width, height, stride;
    uint64_t length;
    static constexpr uint32_t maxWidth = 3840u;

    bool fits(uint32_t bpp) const {
        const uint64_t row = uint64_t(width) * bpp;
        return width && height && width <= maxWidth && height <= 2160u &&
               stride >= row && stride <= 0xffffu && uint64_t(height - 1u) * stride + row <= length;
    }
};

// Lazily allocated off-stack. Index the complete FP16 word so signed inputs
// do not introduce three unpredictable branches for each sampled pixel.
struct Tb710fuDpHalfTable {
    uint8_t code[1u << 16];

    void build(const uint16_t (&thresholds)[255]) {
        unsigned value = 0;
        for (unsigned bits = 0; bits < 0x7c00u; ++bits) {
            while (value < 255u && bits >= thresholds[value]) ++value;
            code[bits] = static_cast<uint8_t>(value);
        }
        code[0x7c00u] = 255u;  // +infinity
        // Positive NaNs and all values with the sign bit set map to zero.
        __builtin_memset(code + 0x7c01u, 0, sizeof(code) - 0x7c01u);
    }
};

static inline bool tb710fuDpFitImage(void *dst, Tb710fuDpImage out, const void *src,
                                     Tb710fuDpImage in, const Tb710fuDpHalfTable *halfTable) {
    const uint32_t bpp = halfTable ? 8u : 4u;
    if (!src || !dst || !out.fits(4u) || !in.fits(bpp) ||
        (reinterpret_cast<uintptr_t>(dst) & 3u) || (out.stride & 3u)) return false;
    uint32_t w = out.width, h = out.height;
    if (in.width * h > in.height * w) h = in.height * w / in.width;
    else w = in.width * h / in.height;
    if (!w || !h) return false;
    const uint32_t left = (out.width - w) / 2u, top = (out.height - h) / 2u;
    // Round the half-step UP, preserving exact floor((2*x+1)*src/(2*w)).
    // Its accumulated error is < 2*w/2^26, less than the minimum distance
    // 1/(2*w) to the next column. Ties stay on the right, including at 4K.
    constexpr uint64_t unit = 1ull << 26;
    static_assert(4ull * Tb710fuDpImage::maxWidth * Tb710fuDpImage::maxWidth < unit);
    const uint64_t step = (in.width * unit + 2u * w - 1u) / (2u * w);
    // RGhA is interleaved, potentially unaligned. Reading one whole pixel
    // is safe after fits(8), including the last pixel of a short final row.
    auto readPixel = [halfTable](const uint8_t *p) -> uint32_t {
        if (!halfTable) {
            uint32_t bgra;
            __builtin_memcpy(&bgra, p, sizeof(bgra));
            return bgra;
        }
        uint16_t rgba[4];
        __builtin_memcpy(rgba, p, sizeof(rgba));
        const auto &code = halfTable->code;
        return 0xff000000u | (uint32_t(code[rgba[0]]) << 16) |
               (uint32_t(code[rgba[1]]) << 8) | code[rgba[2]];
    };
    uint32_t lastY = ~0u;
    for (uint32_t y = 0; y < out.height; ++y) {
        auto *row = reinterpret_cast<uint32_t *>(static_cast<uint8_t *>(dst) + y * out.stride);
        if (y < top || y - top >= h) {
            for (uint32_t x = 0; x < out.width; ++x) row[x] = 0xff000000u;
            continue;
        }
        const uint32_t sy = ((2u * (y - top) + 1u) * in.height) / (2u * h);
        if (sy == lastY) {
            __builtin_memcpy(row, reinterpret_cast<uint8_t *>(row) - out.stride, out.width * 4u);
            continue;
        }
        lastY = sy;
        const auto *line = static_cast<const uint8_t *>(src) + sy * in.stride;
        for (uint32_t x = 0; x < left; ++x) row[x] = 0xff000000u;
        for (uint32_t x = left + w; x < out.width; ++x) row[x] = 0xff000000u;
        if (!halfTable && w == in.width) {
            __builtin_memcpy(row + left, line, w * 4u);
            continue;
        }
        if (w == 2u * in.width) {
            // 1080p on a 4K timing: convert once, duplicate the packed pixel.
#if defined(__clang__)
#pragma clang loop unroll_count(4)
#endif
            for (uint32_t x = 0; x < in.width; ++x) {
                const auto pixel = readPixel(line + bpp * x);
                row[left + 2u * x] = row[left + 2u * x + 1u] = pixel;
            }
            continue;
        }
        if (w == in.width) {
            for (uint32_t x = 0; x < w; ++x) row[left + x] = readPixel(line + bpp * x);
            continue;
        }
        // Pixel-centre expansion: 2 -> 3 reads [0,1,1] and 3 -> 4 reads
        // [0,1,1,2]. Cover QHD/UHD and HD/QHD without re-reading a half pixel.
        if (2u * w == 3u * in.width || 3u * w == 4u * in.width) {
            const bool thirds = 3u * w == 4u * in.width;
            auto *d = row + left;
            for (uint32_t x = 0; x < in.width; x += thirds ? 3u : 2u) {
                const auto *p = line + bpp * x;
                *d++ = readPixel(p);
                const auto middle = readPixel(p + bpp);
                *d++ = middle;
                *d++ = middle;
                if (thirds) *d++ = readPixel(p + 2u * bpp);
            }
            continue;
        }
        uint64_t pos = step;
#if defined(__clang__)
#pragma clang loop unroll_count(4)
#endif
        for (uint32_t x = 0; x < w; ++x, pos += 2u * step)
            row[left + x] = readPixel(line + (pos / unit) * bpp);
    }
    return true;
}

/* One outstanding flip on the IOMFB workloop. A returned swap is not evidence
 * that CTL_4 has latched it. Pin both slots until latch or a confirmed stop. */
struct Tb710fuDpPresentation {
    int shown, pending;
    uint32_t frame;
    uint64_t startAbs;

    void reset() { shown = pending = -1; }
    bool pins(unsigned slot) const { return shown == int(slot) || pending == int(slot); }
    bool submit(int slot, uint32_t iova, uint32_t stride, uint32_t w, uint32_t h,
                bool black, uint64_t now, bool surface) {
        if (!tb710fu_dp_dpu_flip(iova, stride, w, h, black, &frame, surface)) return false;
        pending = slot;
        startAbs = now;
        return true;
    }
    bool latch(bool checkStall) {
        if (!tb710fu_dp_dpu_latched_after(frame, checkStall)) return false;
        shown = pending;
        pending = -1;
        return true;
    }
};

// IOMFB owns the cache on its command gate. A failed unmap must keep the
// references alive, but the IOVA is no longer eligible for a cache hit.
template <class Surface, class Memory>
struct Tb710fuDpDirectSlot {
    Surface *surface;
    Memory *memory;
    uint32_t iova;
    uint64_t used;
    bool uncached;

    bool matches(const Surface *s, const Memory *m) const {
        return iova && surface == s && memory == m;
    }

    template <class Map>
    bool retire(const Tb710fuDpPresentation &display, unsigned index, unsigned base, Map map) {
        if (!surface) return true;
        if (display.pins(index)) return false;
        iova = 0;
        if (!map(base + index, nullptr, 0u)) return false;
        memory->complete();
        memory->release();
        surface->release();
        *this = {};
        return true;
    }
};
#endif
