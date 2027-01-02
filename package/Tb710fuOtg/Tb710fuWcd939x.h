/* SPDX-License-Identifier: BSD-2-Clause-Patent
 * TB710FU (SM8650) WCD939x USBSS Type-C SBU/DP-AUX switch driver.
 *
 * Bus & address from live.dtb:
 *   i2c@a8c000 (qup1_se3, 0x00a8c000, size 0x4000, gpio44=SDA/gpio45=SCL func=1)
 *   wcd939x_i2c@e (0x0e, paged 8-bit register map via page selector reg 0x00)
 * Clocks from Linux mainline drivers/clk/qcom/gcc-sm8650.c:
 *   GCC_APCS_CLOCK_BRANCH_ENA_VOTE_1 (0x00152008):
 *     BIT(19) wrap1_core (halt 0x23144), BIT(20) wrap_1_m_ahb (halt 0x2313c, hwcg b1),
 *     BIT(21) wrap_1_s_ahb (halt 0x23140, hwcg b1), BIT(25) wrap1_s3 (halt 0x18284)
 *   wrap1_s3_clk_src cmd_rcgr=0x18290, cfg_rcgr=0x18294 (BI_TCXO 19.2 MHz = 0).
 * Switch sequence matches Linux mainline drivers/usb/typec/mux/wcd939x-usbss.c.
 */
#pragma once

#include "../Tb710fuAudio/Tb710fuGeniI2c.h"

#if defined(__APPLE__)
extern "C" uint32_t tb710fu_qup1_vote_update(uint32_t mask, uint32_t value) __attribute__((weak_import));
#else
extern "C" uint32_t tb710fu_qup1_vote_update(uint32_t mask, uint32_t value) __attribute__((weak));
#endif

namespace Wcd939x {

constexpr uint64_t kI2cBase      = 0x00a8c000ULL;
constexpr uint32_t kI2cBytes     = 0x4000u;
constexpr uint8_t  kI2cAddr      = 0x0eu;
constexpr uint64_t kGccBase      = 0x00100000ULL;
constexpr uint32_t kGccBytes     = 0x24000u;
constexpr uint64_t kTlmmBase     = 0x0f100000ULL;
constexpr uint32_t kTlmmStride   = 0x1000u;

constexpr uint32_t kVoteMask     = (1u << 19) | (1u << 20) | (1u << 21) | (1u << 25);
constexpr uint32_t kHaltCore     = 0x23144u;
constexpr uint32_t kHaltMAhb     = 0x2313cu;
constexpr uint32_t kHaltSAhb     = 0x23140u;
constexpr uint32_t kHaltS3       = 0x18284u;
constexpr uint32_t kS3CmdRcgr    = 0x18290u;
constexpr uint32_t kS3CfgRcgr    = 0x18294u;
constexpr uint32_t kClkOffBit    = 1u << 31;

/* WCD939x USBSS register offsets (page = addr >> 8, reg = addr & 0xff) */
constexpr uint16_t kRegDpDnMisc1 = 0x020u;
constexpr uint16_t kRegMg1Bias   = 0x025u;
constexpr uint16_t kRegMg1Misc   = 0x027u;
constexpr uint16_t kRegMg2Bias   = 0x029u;
constexpr uint16_t kRegMg2Misc   = 0x030u;
constexpr uint16_t kRegAuxpThresh = 0x080u;
constexpr uint16_t kRegAuxpCtl   = 0x081u;
constexpr uint16_t kRegCpldoCtl2 = 0x0a1u;
constexpr uint16_t kRegSwEnable  = 0x403u;
constexpr uint16_t kRegSwSelect0 = 0x404u;
constexpr uint16_t kRegSwSelect1 = 0x405u;
constexpr uint16_t kRegFuncEnable = 0x413u;
constexpr uint16_t kRegEq1       = 0x415u;
constexpr uint16_t kRegUsbSsCntl = 0x419u;
constexpr uint16_t kRegFsmStart  = 0x433u;

/* Bit definitions from wcd939x-usbss.c */
constexpr uint8_t kSwEnDevice    = 1u << 7;
constexpr uint8_t kSwEnAuxP      = 1u << 6;
constexpr uint8_t kSwEnAuxM      = 1u << 5;
constexpr uint8_t kSwEnDnl       = 1u << 4;
constexpr uint8_t kSwEnDpr       = 1u << 3;
constexpr uint8_t kSwEnSense     = 1u << 2;
constexpr uint8_t kSwEnMic       = 1u << 1;
constexpr uint8_t kSwEnAgnd      = 1u << 0;
constexpr uint8_t kSwEnAllMux    = kSwEnAuxP | kSwEnAuxM | kSwEnDnl | kSwEnDpr |
                                   kSwEnSense | kSwEnMic | kSwEnAgnd;

constexpr uint8_t kSel0AuxP      = 1u << 7; /* 1 -> MG2 */
constexpr uint8_t kSel0AuxM      = 1u << 6; /* 1 -> MG2 */
constexpr uint8_t kSel0DnlMask   = 3u << 4;
constexpr uint8_t kSel0DprMask   = 3u << 2;
constexpr uint8_t kSel0DnlDn     = 1u << 4;
constexpr uint8_t kSel0DprDp     = 1u << 2;
constexpr uint8_t kSel0Sense     = 1u << 1;
constexpr uint8_t kSel0Mic       = 1u << 0;
constexpr uint8_t kSel0AllClear  = kSel0AuxP | kSel0AuxM | kSel0DnlMask | kSel0DprMask |
                                   kSel0Sense | kSel0Mic;

constexpr uint8_t kDpDnMisc1Bst  = (1u << 3) | (1u << 0);
constexpr uint8_t kMgMiscDynBst  = 1u << 5;
constexpr uint8_t kFuncSrcMask   = 0x03u;
constexpr uint8_t kFuncSrcManual = 0x01u;
constexpr uint8_t kBiasDynBst    = 1u << 3;
constexpr uint8_t kEqEn          = 1u << 7;
constexpr uint8_t kUsbSsStandby  = 1u << 4;
constexpr uint8_t kUsbSsRcoEn    = 1u << 3;
constexpr uint8_t kUsbSsModeMask = 0x07u;
constexpr uint8_t kUsbSsModeUsb  = 0x05u;
constexpr uint8_t kAuxpThreshMask = 0xe0u; /* GENMASK(7, 5) */
constexpr uint8_t kAuxpCtlMask   = 0x07u;  /* GENMASK(2, 0) */
constexpr uint8_t kFsmAudioTrig  = 1u << 0;

struct State {
    MmioRegion i2c;
    bool mapped;
    bool prepared;
    bool probeDone;
    bool pageValid;
    uint8_t curPage;
    int lastRc;
    uint32_t lastErrStatus;
    uint32_t proto;
    bool auxEnabled;
    bool usbEnabled;
    bool reverse;
    uint8_t dbgEn;
    uint8_t dbgSel0;
    uint8_t dbgFunc;
    uint8_t dbgCntl;
    Tb710fuGeni geni;
};

static State gWcd = {};

static uint32_t geniRead(void *ctx, uint32_t off) {
    State *s = reinterpret_cast<State *>(ctx);
    return s->i2c.va[off / 4u];
}

static void geniWrite(void *ctx, uint32_t off, uint32_t val) {
    State *s = reinterpret_cast<State *>(ctx);
    s->i2c.va[off / 4u] = val;
    barrier();
}

static bool enableClocksAndPins() {
    if (!tb710fu_qup1_vote_update) {
        gWcd.lastRc = -20;
        return false;
    }
    const uint32_t before = tb710fu_qup1_vote_update(kVoteMask, kVoteMask);
    if (before == UINT32_MAX) {
        gWcd.lastRc = -21;
        return false;
    }

    MmioRegion gcc = {}, tlmm = {};
    if (!mapMmio(gcc, kGccBase, kGccBytes)) {
        gWcd.lastRc = -22;
        return false;
    }
    /* Ensure wrap1_s3 root clock runs if firmware left it parked */
    const uint32_t s3Before = gcc.va[kHaltS3 / 4u];
    if (s3Before & kClkOffBit) {
        const uint32_t cfg = gcc.va[kS3CfgRcgr / 4u];
        if ((cfg & 0x7ffu) == 0u || (gcc.va[kS3CmdRcgr / 4u] & kClkOffBit)) {
            gcc.va[kS3CfgRcgr / 4u] = 0u; /* BI_TCXO 19.2 MHz, div=1 */
            barrier();
            gcc.va[kS3CmdRcgr / 4u] = gcc.va[kS3CmdRcgr / 4u] | 1u;
            barrier();
            for (unsigned i = 0; i < 200u; ++i) {
                if ((gcc.va[kS3CmdRcgr / 4u] & 1u) == 0u) break;
                IODelay(10);
            }
        }
    }
    bool ready = false;
    for (unsigned i = 0; i < 200u; ++i) {
        const uint32_t core = gcc.va[kHaltCore / 4u];
        const uint32_t mahb = gcc.va[kHaltMAhb / 4u];
        const uint32_t sahb = gcc.va[kHaltSAhb / 4u];
        const uint32_t s3   = gcc.va[kHaltS3 / 4u];
        const bool okCore = core != UINT32_MAX && !(core & kClkOffBit);
        const bool okMAhb = mahb != UINT32_MAX && (!(mahb & kClkOffBit) || (mahb & 2u));
        const bool okSAhb = sahb != UINT32_MAX && (!(sahb & kClkOffBit) || (sahb & 2u));
        const bool okS3   = s3 != UINT32_MAX && !(s3 & kClkOffBit);
        if (okCore && okMAhb && okSAhb && okS3) {
            ready = true;
            break;
        }
        IODelay(50);
    }
    unmapMmio(gcc);
    if (!ready) {
        gWcd.lastRc = -23;
        return false;
    }

    /* Confirm gpio44 (SDA) & gpio45 (SCL) mux = func 1 (qup1_se3); only touch if unconfigured */
    if (mapMmio(tlmm, kTlmmBase + 44u * kTlmmStride, 2u * kTlmmStride)) {
        const uint32_t sda = tlmm.va[0];
        const uint32_t scl = tlmm.va[kTlmmStride / 4u];
        if ((sda & 0x3cu) != 0x04u) tlmm.va[0] = 0x00000007u;
        if ((scl & 0x3cu) != 0x04u) tlmm.va[kTlmmStride / 4u] = 0x00000007u;
        barrier();
        unmapMmio(tlmm);
    }
    return true;
}

static bool ensureReady() {
    if (gWcd.prepared) return true;
    if (!enableClocksAndPins()) return false;
    if (!gWcd.mapped) {
        if (!mapMmio(gWcd.i2c, kI2cBase, kI2cBytes)) {
            gWcd.lastRc = -24;
            return false;
        }
        gWcd.mapped = true;
    }
    const Tb710fuGeniIo io = {geniRead, geniWrite, &gWcd};
    /* i2c@a8c000 (qup1_se3) is a classic GENI SE whose CLK_CFG / SCL_COUNTERS may be 0
     * after cold boot (ABL/UEFI never drives WCD939x). Pass master_hub=1 so
     * tb710fu_geni_prepare() programs standard 19.2 MHz -> 100 kHz timing when unset. */
    const int rc = tb710fu_geni_prepare(&gWcd.geni, &io, kI2cAddr, 1);
    gWcd.proto = gWcd.geni.proto;
    if (rc != Tb710fuGeniOk) {
        gWcd.lastRc = -30 - rc;
        printf("TB710FU WCD939x: GENI prepare failed rc=%d proto=%u clk=%x tim=%x\n",
               rc, gWcd.geni.proto, gWcd.geni.clock_config, gWcd.geni.timing_counters);
        return false;
    }
    gWcd.prepared = true;
    return true;
}

static int waitGeniDone() {
    for (unsigned i = 0; i < 500u; ++i) {
        const int st = tb710fu_geni_poll(&gWcd.geni);
        if (st == Tb710fuGeniDone) return 0;
        if (st == Tb710fuGeniFailed) {
            gWcd.lastErrStatus = gWcd.geni.error_status;
            return -1;
        }
        IODelay(20);
    }
    (void)tb710fu_geni_timeout(&gWcd.geni);
    for (unsigned i = 0; i < 100u; ++i) {
        const int st = tb710fu_geni_poll(&gWcd.geni);
        if (st != Tb710fuGeniPending) break;
        IODelay(20);
    }
    gWcd.lastErrStatus = gWcd.geni.error_status;
    return -2;
}

static int rawWrite(uint8_t reg, uint8_t val) {
    const uint8_t buf[2] = {reg, val};
    if (tb710fu_geni_write(&gWcd.geni, buf, 2u) != Tb710fuGeniOk) return -3;
    return waitGeniDone();
}

static int selectPage(uint8_t page) {
    if (gWcd.pageValid && gWcd.curPage == page) return 0;
    const int rc = rawWrite(0x00u, page);
    if (rc == 0) {
        gWcd.curPage = page;
        gWcd.pageValid = true;
    }
    return rc;
}

static int readReg(uint16_t addr, uint8_t *out) {
    int rc = selectPage((uint8_t)(addr >> 8));
    if (rc != 0) return rc;
    const uint8_t cmd = (uint8_t)(addr & 0xffu);
    if (tb710fu_geni_read(&gWcd.geni, &cmd, 1u, 1u) != Tb710fuGeniOk) return -3;
    rc = waitGeniDone();
    if (rc != 0) return rc;
    *out = gWcd.geni.rx[0];
    return 0;
}

static int writeReg(uint16_t addr, uint8_t val) {
    const int rc = selectPage((uint8_t)(addr >> 8));
    if (rc != 0) return rc;
    return rawWrite((uint8_t)(addr & 0xffu), val);
}

static int updateBits(uint16_t addr, uint8_t mask, uint8_t val) {
    uint8_t cur = 0u;
    const int rc = readReg(addr, &cur);
    if (rc != 0) return rc;
    const uint8_t next = (uint8_t)((cur & ~mask) | (val & mask));
    if (next == cur) return 0;
    return writeReg(addr, next);
}

static int probeInit() {
    if (gWcd.probeDone) return 0;
    gWcd.pageValid = false;
    int rc = 0;
    /* Match mainline wcd939x_usbss_probe() cold-boot sequence verbatim */
    if ((rc = updateBits(kRegUsbSsCntl, kUsbSsStandby, 0u)) != 0 ||
        (rc = updateBits(kRegFuncEnable, kFuncSrcMask, kFuncSrcManual)) != 0 ||
        (rc = updateBits(kRegDpDnMisc1, kDpDnMisc1Bst, kDpDnMisc1Bst)) != 0 ||
        (rc = updateBits(kRegMg1Misc, kMgMiscDynBst, kMgMiscDynBst)) != 0 ||
        (rc = updateBits(kRegMg2Misc, kMgMiscDynBst, kMgMiscDynBst)) != 0 ||
        (rc = updateBits(kRegCpldoCtl2, 0xffu, 0xffu)) != 0 ||
        (rc = updateBits(kRegUsbSsCntl, kUsbSsRcoEn, 0u)) != 0 ||
        (rc = updateBits(kRegUsbSsCntl, kUsbSsRcoEn, kUsbSsRcoEn)) != 0 ||
        (rc = writeReg(kRegSwEnable, kSwEnDevice)) != 0) {
        return rc;
    }
    gWcd.probeDone = true;
    return 0;
}

static bool configure(bool reverse, bool enableDp, bool enableUsb) {
    if (!ensureReady()) return false;
    gWcd.pageValid = false; /* Always sync page selector before a switch transaction */

    int rc = probeInit();
    if (rc != 0) {
        gWcd.lastRc = -40 + rc;
        printf("TB710FU WCD939x: probe init failed rc=%d err=%x\n", rc, gWcd.lastErrStatus);
        return false;
    }

    /* Match mainline wcd939x_usbss_set(): disable all mux switches, clear selects */
    if ((rc = updateBits(kRegSwEnable, kSwEnAllMux, 0u)) != 0 ||
        (rc = updateBits(kRegSwSelect0, kSel0AllClear, 0u)) != 0 ||
        (rc = updateBits(kRegSwSelect1, 0x01u, 0u)) != 0 ||
        (rc = updateBits(kRegMg1Bias, kBiasDynBst, kBiasDynBst)) != 0 ||
        (rc = updateBits(kRegMg2Bias, kBiasDynBst, kBiasDynBst)) != 0 ||
        (rc = updateBits(kRegEq1, kEqEn, 0u)) != 0 ||
        (rc = updateBits(kRegFsmStart, kFsmAudioTrig, kFsmAudioTrig)) != 0) {
        gWcd.lastRc = rc;
        printf("TB710FU WCD939x: reset mux failed rc=%d err=%x\n", rc, gWcd.lastErrStatus);
        return false;
    }
    IODelay(50);

    if ((rc = updateBits(kRegUsbSsCntl, kUsbSsModeMask, kUsbSsModeUsb)) != 0) {
        gWcd.lastRc = rc;
        return false;
    }

    if (enableUsb) {
        if ((rc = updateBits(kRegEq1, kEqEn, kEqEn)) != 0 ||
            (rc = updateBits(kRegSwSelect0, kSel0DnlMask | kSel0DprMask,
                             kSel0DnlDn | kSel0DprDp)) != 0 ||
            (rc = updateBits(kRegSwEnable, kSwEnDevice | kSwEnDpr | kSwEnDnl,
                             kSwEnDevice | kSwEnDpr | kSwEnDnl)) != 0) {
            gWcd.lastRc = rc;
            printf("TB710FU WCD939x: enable USB mux failed rc=%d err=%x\n", rc, gWcd.lastErrStatus);
            return false;
        }
    }

    if (enableDp) {
        const uint8_t auxSel = reverse ? kSel0AuxP : kSel0AuxM;
        if ((rc = updateBits(kRegAuxpCtl, kAuxpCtlMask, 5u)) != 0 ||
            (rc = updateBits(kRegAuxpThresh, kAuxpThreshMask, kAuxpThreshMask)) != 0 ||
            (rc = updateBits(kRegSwSelect0, kSel0AuxP | kSel0AuxM, auxSel)) != 0 ||
            (rc = updateBits(kRegSwEnable, kSwEnDevice | kSwEnAuxP | kSwEnAuxM,
                             kSwEnDevice | kSwEnAuxP | kSwEnAuxM)) != 0) {
            gWcd.lastRc = rc;
            printf("TB710FU WCD939x: enable DP AUX mux failed rc=%d err=%x\n", rc, gWcd.lastErrStatus);
            return false;
        }
        IODelay(50);
    }

    (void)readReg(kRegSwEnable, &gWcd.dbgEn);
    (void)readReg(kRegSwSelect0, &gWcd.dbgSel0);
    (void)readReg(kRegFuncEnable, &gWcd.dbgFunc);
    (void)readReg(kRegUsbSsCntl, &gWcd.dbgCntl);
    gWcd.lastRc = 0;
    gWcd.auxEnabled = enableDp;
    gWcd.usbEnabled = enableUsb;
    gWcd.reverse = reverse;
    printf("TB710FU WCD939x: SBU switch ok (dp=%d usb=%d rev=%d regs=%02x/%02x/%02x/%02x)\n",
           enableDp ? 1 : 0, enableUsb ? 1 : 0, reverse ? 1 : 0,
           gWcd.dbgEn, gWcd.dbgSel0, gWcd.dbgFunc, gWcd.dbgCntl);
    return true;
}

} // namespace Wcd939x
