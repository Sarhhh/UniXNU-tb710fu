/* SPDX-License-Identifier: BSD-2-Clause-Patent
 * SM8650 DP, synchronous RGB888 SST. Behavioral references: Linux v6.18
 * dp_ctrl.c (_dp_ctrl_calc_tu, _tu_valid_boundary_calc) and drm_fixed.h.
 * No floating point, compiler 128-bit division helpers, or per-frame search.
 */
#pragma once
#include "../Tb710fuDpApi.h"

namespace DpTu {
struct Registers { uint32_t tu, boundary, boundary2; };

// Q32.32. The normalization of intermediate products and quotients matters:
// e.g. exact rational arithmetic picks a different 4-lane 27 MHz schedule.
using Fixed = int64_t;
constexpr Fixed one = 1LL << 32;
static inline Fixed units(unsigned x) { return Fixed(x) * one; }
static inline Fixed fraction(unsigned n, unsigned d) { return (units(n) + d / 2) / d; }
static inline unsigned up(Fixed f) { return unsigned((f + one - 1) >> 32); }
static inline unsigned top(Fixed x) { return x ? 63u - __builtin_clzll(uint64_t(x)) : 0u; }

static inline Fixed product(Fixed a, Fixed b) {
    const unsigned bits = top(a) + top(b);
    const unsigned loss = bits > 61 ? bits - 61 : 0;
    return ((a >> ((loss + 1) / 2)) * (b >> (loss / 2))) >> (32 - loss);
}
static inline Fixed quotient(Fixed n, Fixed d) {
    // All divisors here are at least one. Tiny negative residues from the
    // near-integer TU count are divided separately, never left-shifted.
    const unsigned shift = 62 - top(n);
    return shift < 32 ? (n << shift) / (d >> (32 - shift)) : (n << 32) / d;
}
static inline unsigned wholeTus(Fixed count) {
    return unsigned(count >> 32) + (uint32_t(count) > 0xfffff000u);
}

static bool calculate(const Tb710fuDpTiming &m, unsigned lanes, unsigned mbps, Registers &out) {
    if ((lanes != 1 && lanes != 2 && lanes != 4) ||
        (mbps != 1620 && mbps != 2700 && mbps != 5400 && mbps != 8100) ||
        m.h_active < 640 || m.h_active > 3840 || m.h_blank <= 4 ||
        m.pixel_clock_khz < 1000 || uint64_t(m.pixel_clock_khz) * 3 >= lanes * mbps * 100u)
        return false;

    const Fixed pixel = fraction(m.pixel_clock_khz, 1000), link = units(mbps / 10);
    const Fixed clocks = quotient(link, pixel);
    const Fixed blankTime = quotient(units(m.h_blank - 4), pixel);
    const Fixed bytes = units(m.h_active * 3);
    const Fixed wire = quotient(quotient(product(pixel, units(3)), units(lanes)), link);
    const Fixed ratio = m.h_active % lanes ? product(wire, fraction(1001, 1000)) : wire;
    if (!wire || ratio >= one) return false;

    // First find the best constant boundary. An exact fit can still require
    // moderation if the startup delay won't fit in the horizontal blank.
    Fixed error = one;
    unsigned size = 0, valid = 0;
    for (unsigned z = 32; z <= 64; ++z) {
        const Fixed target = product(ratio, units(z));
        const unsigned v = up(target);
        const Fixed diff = units(v) - target;
        if (diff < error) { size = z; valid = v; error = diff; }
    }
    const unsigned count = wholeTus(quotient(bytes, units(valid)));
    const Fixed excess = product(units(count + 1), units(valid) - product(wire, units(size)));
    const unsigned extra = excess < one ? 0 : up(excess);
    const auto linkCycles = [clocks](unsigned n) {
        const unsigned pixels = up(product(units(n), fraction(1, 3)));
        return up(product(units(pixels), clocks));
    };
    const unsigned delay = size - valid + linkCycles(extra) + up(quotient(link * 4, pixel));
    const Fixed initialTime = quotient(units(delay), link);
    const bool tooLong = delay > 1023 || initialTime > blankTime ||
                         initialTime > quotient(units(m.h_active), pixel);
    if (error <= 0xffff) error = 0;
    // A rounded fixed-point tie is not permission to undersupply the wire.
    const auto sufficient = [&](unsigned sum, unsigned span) {
        return uint64_t(sum) * lanes * mbps * 100 >= uint64_t(span) * m.pixel_clock_khz * 3;
    };
    if (!tooLong && !error && sufficient(valid, size)) {
        out = {size - 1, delay << 16 | valid, 0};
        return true;
    }

    // Score the per-lane schedule INCLUDING the last partial TU. The average
    // alone is insufficient: a line may end partway through a high/low pair.
    for (unsigned guard = 4; guard; --guard) {
        const unsigned margin = up(product(units(guard), clocks));
        Fixed best = units(1000);
        bool found = false, improved = false;
        for (unsigned z = 32; z <= 64; ++z) {
            const Fixed target = product(ratio, units(z));
            const Fixed ideal = product(wire, units(z));
            const unsigned v = up(target);
            if (v <= 1) continue;
            for (unsigned hi = 1; hi <= 15; ++hi) {
                for (unsigned lo = 1; lo <= 15; ++lo) {
                    const unsigned cycle = hi + lo, sum = v * cycle - lo;
                    const Fixed avg = fraction(sum, cycle);
                    const Fixed tus = quotient(bytes, avg);
                    const unsigned whole = wholeTus(tus), perLane = whole / lanes;
                    const unsigned tail = perLane % cycle;
                    const unsigned used = (perLane / cycle) * sum + tail * (v - 1) + (tail < hi ? tail : hi);
                    const Fixed left = (bytes - product(units(whole), avg)) / lanes;
                    const Fixed effective = quotient(units(used) + left, units(perLane) + left / z);
                    const Fixed diff = effective - target;
                    if (diff < error) improved = true;
                    if (avg < target || !sufficient(sum, z * cycle) || diff < 0 || diff >= best ||
                        (!tooLong && diff >= error) ||
                        (whole % lanes && (found || count % lanes == 0))) continue;
                    const unsigned headroom = up(product(units(up(tus)), avg - ideal)) +
                                              up(product(units(hi * lanes), units(v) - ideal));
                    const unsigned wait = linkCycles(headroom) + z - v + 1 + margin;
                    if (wait > 1023 || quotient(units(wait), link) > blankTime) continue;
                    out = {z - 1, wait << 16 | v, lo << 20 | hi << 16 | (v - 1) << 1 | 1u};
                    best = diff;
                    found = true;
                }
            }
        }
        if (found) return true;
        if (!improved) break;
    }
    if (tooLong || !sufficient(valid, size)) return false;
    out = {size - 1, delay << 16 | valid, 0};
    return true;
}
} // namespace DpTu
