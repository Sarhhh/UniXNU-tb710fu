/* SPDX-License-Identifier: BSD-2-Clause-Patent
 * Included inside DpScanout. CTL0 is never reset, and its VIGs and SMMU
 * mappings are never repurposed. CTL4 borrows LM/PP/DSC0..3 only while
 * both DSI engines are idle. All access serialized by gDp.lock.
 */
namespace Quad {
constexpr uint32_t fetch = 0x3c, pipes = (3u << 24) | (3u << 13);
constexpr uint32_t mixers = 15u << 6, compression = 1u << 22, dscFlush = 0x104u;
constexpr uint32_t commonFlush = mixers | compression | kCtlFlushCtl | kCtlFlushIntf;
constexpr uint32_t banks[] = {0,0x40,0x70,0xa0,0xb8};
constexpr uint32_t base(unsigned i) { return kSsppDma2 + i*0x2000u; }
constexpr uint32_t lm(unsigned i) { return kLm0 + i*0x1000u; }
constexpr uint32_t pp(unsigned i) { return 0x69000u + i*0x1000u; }
struct Snapshot {
    struct Entry { uint32_t offset, value; } saved[256];
    unsigned count;
    bool owned, restoreFailed;
};
static Snapshot panel;

static bool freeToBorrow() {
    if (panel.owned || panel.restoreFailed || !gScanout.mapped || rd(kCtl0+kCtlIntfActive) != 6 ||
        rd(kCtl0+kCtlDscAct) != 15 || (rd(kCtl0+kCtlFetchPipeAct) & fetch) ||
        rd(kCtl0+kCtlWbAct) || rd(kCtl0+kCtlCwbAct)) return false;
    // FETCH alone cannot rule out a stale rect0/rect1 stage in the panel.
    for (unsigned i = 0; i < 6; ++i) {
        if ((rd(kCtl0+0x70+4*i) & 0x00ff00ffu) || (rd(kCtl0+0xb8+4*i) & 0x0000ffffu))
            return false;
    }
    for (unsigned i = 1; i < 6; ++i) {
        const uint32_t c = kCtl0 + i*0x1000;
        if (rd(c+kCtlIntfActive) || rd(c+kCtlWbAct) || rd(c+kCtlCwbAct) ||
            rd(c+kCtlDscAct) || (rd(c+kCtlFetchPipeAct) & fetch)) return false;
    }
    return true;
}

static void restore() {
    if (!panel.owned) return;
    // Reverse the writes, including the temporary encoder-disable around
    // each register image. No W1C, status or FIFO register is replayed.
    while (panel.count) {
        const auto &entry = panel.saved[--panel.count];
        wr(entry.offset, entry.value);
    }
    wr(kCtl0+dscFlush,15); wr(kCtl0+kCtlIntfFlush,6);
    wr(kCtl0+kCtlFlush,commonFlush);
    panel.owned = false;
    panel.restoreFailed = !tb710fu_gop_lend_panel(false);
}

static bool borrow() {
    if (!freeToBorrow() || !tb710fu_gop_lend_panel(true)) return false;
    if (!freeToBorrow() || rd(kCtl0+kCtlFlush) ||
        ((rd(0x35000) | rd(0x36000) | rd(0x3526c) | rd(0x3626c)) & 1u)) {
        panel.restoreFailed = !tb710fu_gop_lend_panel(false);
        return false;
    }
    panel.owned = true;
    panel.restoreFailed = false;
    bool full = false;
    auto replace = [&](uint32_t off, uint32_t value) {
        if (panel.count == sizeof(panel.saved)/sizeof(panel.saved[0])) { full = true; return; }
        panel.saved[panel.count++] = {off,rd(off)};
        wr(off,value);
    };
    replace(kCtl0+kCtlDscAct,0); replace(kCtl0+kCtlFetchPipeAct,0);
    for (unsigned i = 0; i < 4; ++i) {
        for (auto bank : banks) replace(kCtl0+bank+4*i,0);
        replace(lm(i)+kLmOpMode,(i & 1u) << 31);
        replace(lm(i)+kLmOutSize,(DpDsc::height << 16) | DpDsc::slice);
        replace(lm(i)+kLmBorderColor0,0); replace(lm(i)+kLmBorderColor1,0);
        replace(lm(i)+kLmBlend0ConstAlp,0x00ff0000); replace(lm(i)+kLmBlend0Op,0x400);
        replace(pp(i)+kPpDitherEn,0);
        DpDsc::configure(i,replace);
    }
    if (full) { restore(); return false; }
    return true;
}

static void submit(uint32_t addr, uint32_t stride, bool black) {
    for (unsigned i = 0; i < 4; ++i) {
        programPipe(base(i), i*DpDsc::slice, DpDsc::slice, DpDsc::width,
                    DpDsc::height, addr, stride, black);
        // Two independently clipped source-split pairs before the 4HS merger.
        wr(base(i)+kSsppOutXy, (i & 1u)*DpDsc::slice);
    }
}

static void layers(bool on) {
    for (unsigned i = 0; i < 4; ++i) {
        for (auto bank : banks) wr(kCtl4+bank+4*i,0);
        if (on) {
            wr(kCtl4+4*i,kCtlBorderOut);
            wr(kCtl4+(i < 2 ? 0x70 : 0xb8)+4*i,0x22);
        }
    }
    wr(kCtl4+kCtlFetchPipeAct,on ? fetch : 0);
    wr(kCtl4+kCtlDscAct,on ? 15 : 0);
    wr(kCtl4+dscFlush,15);
}

static void commit() {
    wr(kCtl4+kCtlTop,kCtlTopActive);
    wr(kCtl4+kCtlMerge3dAct,0); wr(kCtl4+kCtlIntfActive,1); wr(kCtl4+kCtlIntfMaster,1);
    layers(true);
    wr(kCtl4+kCtlIntfFlush,1); wr(kCtl4+kCtlPeriphFlush,1);
    wr(kCtl4+kCtlFlush,commonFlush | pipes | kCtlFlushPeriph);
    wr(kCtl4+kCtlStart,1);
}

static bool settled() {
    if (!panel.owned || (rd(kIntf0+kIntfMux) & 15) || !(rd(kIntf0+kIntfTimingEn) & 1) ||
        !(rd(kIntf0+kIntfConfig2) & (1u<<12)) || rd(kCtl4+kCtlIntfActive) != 1 ||
        rd(kCtl4+kCtlDscAct) != 15 || rd(kCtl4+kCtlFetchPipeAct) != fetch) return false;
    for (unsigned i = 0; i < 4; ++i) {
        if (rd(DpDsc::control(i)) != i || !(rd(DpDsc::control(i)+0x10) & 1) ||
            rd(kCtl4+(i < 2 ? 0x70 : 0xb8)+4*i) != 0x22 ||
            rd(base(i)+kSsppSrc0Addr) != gScanout.curIova ||
            rd(base(i)+kSsppSrcXy) != i*DpDsc::slice ||
            rd(base(i)+kSsppOutXy) != (i & 1u)*DpDsc::slice ||
            rd(lm(i)+kLmOutSize) != ((DpDsc::height << 16) | DpDsc::slice)) return false;
    }
    return true;
}
} // namespace Quad
