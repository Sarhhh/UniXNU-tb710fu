/* SPDX-License-Identifier: BSD-2-Clause-Patent
 * Single SST profile, CTA-118 RGB888 -> DSC 1.2 at 8 bpp, four slices.
 * Behavioral references: VESA DSC PPS, SM8650 sde_dsc_helper,
 * sde_hw_dsc_1_2, sde_encoder_dce and dp_{panel,catalog}.
 */
#pragma once
#include "Tb710fuDpTu.h"

namespace DpDsc {
constexpr unsigned width = 3840, height = 2160, slices = 4;
constexpr unsigned slice = width / slices, rows = 108, dto = width / 6 - 1;
constexpr unsigned groups = slice / 3, initial = 6144, model = 8192, transmit = 512;
constexpr unsigned first = 15, extra = 240; // 246 mux bits rounded to a 48-bit boundary
constexpr unsigned finalOffset = model - transmit * 8 + extra;
constexpr unsigned finalScale = 8 * model / (model - finalOffset);
constexpr unsigned decode = (model - initial + groups * first) / 8;
constexpr unsigned nfl = (2048 * first + rows - 2) / (rows - 1);
constexpr unsigned sliceBpg = (2048 * (model - initial + extra) + groups * rows - 1) / (groups * rows);
constexpr unsigned increment = 2048 * finalOffset / ((finalScale - 9) * (nfl + sliceBpg));
constexpr unsigned decrement = groups / (32 - 8);
constexpr unsigned initialLines = (transmit + 28 + 3 * 93 + 79 + slice + slice - 1) / slice;
static_assert(slice == 960 && height % rows == 0 && dto == 639 && initialLines == 2, "fixed 4HS profile");
constexpr uint8_t threshold[] = {14,28,42,56,70,84,98,105,112,119,121,123,125,126};
constexpr uint8_t low[] = {0,0,1,1,3,3,3,3,3,3,5,5,5,9,12};
constexpr uint8_t high[] = {4,4,5,6,7,7,7,8,9,10,10,11,11,12,13};
constexpr int8_t delta[] = {2,0,0,-2,-4,-6,-8,-8,-8,-10,-10,-12,-12,-12,-12};

static bool supported(const uint8_t *d) {
    const unsigned bpp16 = d[7] | ((d[8] & 3u) << 8);
    const unsigned buf = d[5] & 15u, peak = d[11] & 15u;
    // Throughput mode 0: 340..1000 Mpix/s or 170 (code 15); need 297.
    return (d[0] & 1) && d[1] == 0x21 && (d[4] & 8) && buf <= 7 &&
           (d[6] & 1) && (!bpp16 || bpp16 >= 128) && (d[9] & 1) && (d[10] & 2) &&
           peak >= 1 && peak <= 14 && d[12] >= 3 && d[12] != 255;
}

// Exact _dp_panel_calc_tu results (4 x 960 bytes plus EOC, FEC 976/1000).
// Not interchangeable with RGB888 at a fictitious 396 MHz pixel clock.
static bool transfer(uint32_t rate, DpTu::Registers &out) {
    if (rate != 5400 && rate != 8100) return false;
    out = {52u, rate == 5400 ? 0x001f001eu : 0x002b0014u, 0u};
    return true;
}

// DP SDP header/data parity, two nibbles for a single-byte symbol.
static uint8_t parity(uint32_t word) {
    unsigned a = 0, b = 0;
    for (unsigned i = word > 255 ? 8 : 2; i; --i, word >>= 4) {
        const unsigned x = b ^ (word & 15);
        const unsigned next = ((x << 1) & 15) ^ ((x & 8) ? 3 : 0);
        b = a ^ next ^ x;
        a = next;
    }
    return uint8_t((a << 4) | b);
}

// This DP block exposes only PPS0..87; +0x200 is AUDIO_CFG, not PPS88.
// Native 422/420, second-line parameters and the reserved tail are zero.
static void packet(uint32_t (&words)[22], uint32_t (&ecc)[6]) {
    uint8_t p[88] = {0x12,0,0,0x89,0x30,128};
    auto be = [&](unsigned i, unsigned v) { p[i] = uint8_t(v >> 8); p[i+1] = uint8_t(v); };
    be(6,height); be(8,width); be(10,rows); be(12,slice); be(14,slice);
    be(16,transmit); be(18,decode); p[21] = 32; be(22,increment); be(24,decrement);
    p[27] = first; be(28,nfl); be(30,sliceBpg); be(32,initial); be(34,finalOffset);
    p[36] = 3; p[37] = 12; be(38,model); p[40] = 6; p[41] = p[42] = 11; p[43] = 0x33;
    for (unsigned i = 0; i < 14; ++i) p[44+i] = threshold[i];
    for (unsigned i = 0; i < 15; ++i)
        be(58+2*i, (low[i] << 11) | (high[i] << 6) | (delta[i] & 63));
    for (auto &v : ecc) v = 0;
    for (unsigned i = 0; i < 22; ++i) {
        words[i] = 0;
        for (unsigned j = 0; j < 4; ++j) words[i] |= uint32_t(p[4*i+j]) << (8*j);
        ecc[i/4] |= uint32_t(parity(words[i])) << (8*(i%4));
    }
}

// Offsets relative to DPU, not MDSS. Two logical DSCs share a common register.
constexpr uint32_t common(unsigned n) { return 0x80000u + (n/2)*0x1000u; }
constexpr uint32_t encoder(unsigned n) { return common(n) + 0x100 + (n%2)*0x100; }
constexpr uint32_t control(unsigned n) { return common(n) + 0xf00 + (n%2)*0x80; }

template<class Write> static void configure(unsigned n, Write put) {
    const uint32_t enc = encoder(n), ctl = control(n);
    put(ctl + 4, 0u);
    if (!(n & 1)) put(common(n), 0x83u); // one slice/engine, split + multiplex
    put(enc, (1199u << 18) | (1u << 9) | initialLines);
    put(enc+0x30, (2u << 28) | (1u << 20) | (128u << 10) | (9u << 6) | 0x18u);
    // Each hardware PAIR processes half the picture. PPS describes the whole sink.
    put(enc+0x34, (height << 16) | (width / 2));
    put(enc+0x38, (rows << 16) | slice); put(enc+0x3c, slice);
    put(enc+0x40, (decode << 16) | transmit); put(enc+0x44, 32);
    put(enc+0x48, (decrement << 16) | increment); put(enc+0x4c, first);
    put(enc+0x50, (sliceBpg << 16) | nfl); put(enc+0x54, (finalOffset << 16) | initial);
    put(enc+0x58, 0u); put(enc+0x5c, 3u | (12u << 5) | (2u << 10));
    put(enc+0x60, model); put(enc+0x64, (0x33u << 20) | (11u << 13) | (11u << 8) | 6u);
    for (unsigned i = 0; i < 14; i += 4) {
        uint32_t v = 0;
        for (unsigned j = 0; j < 4 && i+j < 14; ++j) v |= uint32_t(threshold[i+j]) << (8*j);
        put(enc+0x68+i, v);
    }
    for (unsigned i = 0; i < 3; ++i) {
        uint32_t lo = 0, hi = 0, offsets = 0;
        for (unsigned j = 0; j < 5; ++j) {
            const unsigned k = i*5+j;
            lo |= uint32_t(low[k]) << (5*j); hi |= uint32_t(high[k]) << (5*j);
            offsets |= uint32_t(delta[k] & 63) << (6*j);
        }
        put(enc+0x78+4*i, lo); put(enc+0x84+4*i, hi); put(enc+0x90+4*i, offsets);
    }
    put(ctl,n); put(ctl+0x14,1); put(ctl+0x10,1); put(ctl+4,0x3801);
}
} // namespace DpDsc
