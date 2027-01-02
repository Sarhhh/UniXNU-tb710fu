/* SPDX-License-Identifier: BSD-2-Clause-Patent
 * SM8650 QMP USB3/DP Combo PHY (0x088e8000) DisplayPort mode + DISP_CC (0x0af00000) DPTX0 clocks.
 * Register offsets and init tables match Linux mainline drivers/phy/qualcomm/phy-qcom-qmp-combo.c
 * (sm8650_usb3dpphy_cfg, qmp_combo_offsets_v3, qmp_v6_dp_*) and drivers/clk/qcom/dispcc-sm8550.c.
 */
#pragma once

namespace DpPhy {

constexpr uint64_t kQmpBase = 0x088e8000ULL;
constexpr uint32_t kQmpBytes = 0x3000u;
constexpr uint64_t kGccUsb = 0x00139000ULL;
constexpr uint64_t kGccPhy = 0x00150000ULL;
constexpr uint64_t kDispCcBase = 0x0af00000ULL;
constexpr uint32_t kDispCcBytes = 0x9000u;

/* qmp_combo_offsets_v3 */
constexpr uint32_t kOffCom = 0x0000u;
constexpr uint32_t kOffSerdes = 0x2000u;
constexpr uint32_t kOffTxa = 0x2200u;
constexpr uint32_t kOffTxb = 0x2600u;
constexpr uint32_t kOffDpPhy = 0x2a00u;

/* DP COM registers (relative to kOffCom) */
constexpr uint32_t kComPhyModeCtrl = 0x00u;
constexpr uint32_t kComSwReset = 0x04u;
constexpr uint32_t kComPowerDownCtrl = 0x08u;
constexpr uint32_t kComSwiCtrl = 0x0cu;
constexpr uint32_t kComTypecCtrl = 0x10u;
constexpr uint32_t kComResetOvrdCtrl = 0x1cu;

/* DP PHY registers (relative to kOffDpPhy) */
constexpr uint32_t kPhyCfg = 0x010u;
constexpr uint32_t kPhyCfg1 = 0x014u;
constexpr uint32_t kPhyPdCtl = 0x018u;
constexpr uint32_t kPhyMode = 0x01cu;
constexpr uint32_t kPhyAuxCfg0 = 0x020u;
constexpr uint32_t kPhyAuxCfg1 = 0x024u;
constexpr uint32_t kPhyAuxCfg2 = 0x028u;
constexpr uint32_t kPhyAuxCfg3 = 0x02cu;
constexpr uint32_t kPhyAuxCfg4 = 0x030u;
constexpr uint32_t kPhyAuxCfg5 = 0x034u;
constexpr uint32_t kPhyAuxCfg6 = 0x038u;
constexpr uint32_t kPhyAuxCfg7 = 0x03cu;
constexpr uint32_t kPhyAuxCfg8 = 0x040u;
constexpr uint32_t kPhyAuxCfg9 = 0x044u;
constexpr uint32_t kPhyAuxIntMask = 0x054u;
constexpr uint32_t kPhyAuxIntClr  = 0x058u; /* QMP v6 dp_catalog_aux_clear_hw_int_v420 */
constexpr uint32_t kPhyVcoDiv = 0x070u;
constexpr uint32_t kPhyTx0Tx1LaneCtl = 0x078u;
constexpr uint32_t kPhyTx2Tx3LaneCtl = 0x09cu;
constexpr uint32_t kPhySpare0 = 0x0c8u; /* dp_catalog_ctrl_phy_lane_cfg_v420 */
constexpr uint32_t kPhyAuxIntStat = 0x0e0u; /* QMP v6 dp_catalog_aux_clear_hw_int_v420 */
constexpr uint32_t kPhyStatus = 0x0e4u;

/* QSERDES V6 COM (relative to kOffSerdes) */
constexpr uint32_t kComBiasEnClkbuf = 0xdcu;
constexpr uint32_t kComResetsmCntrl = 0x118u;
constexpr uint32_t kComCmnStatus = 0x1d0u;
constexpr uint32_t kComCReadyStatus = 0x1f8u;

/* QSERDES V6 TX (relative to kOffTxa / kOffTxb) */
constexpr uint32_t kTxEmpPost1Lvl = 0x0cu;
constexpr uint32_t kTxDrvLvl = 0x14u;
constexpr uint32_t kTxTransceiverBiasEn = 0x54u;
constexpr uint32_t kTxHighzDrvrEn = 0x58u;
constexpr uint32_t kTxPolInv = 0x5cu;

/* DISP_CC DPTX0 registers (relative to kDispCcBase) */
constexpr uint32_t kDispCcAhbCbcr = 0x80a4u;
constexpr uint32_t kDispCcDptx0LinkCbcr = 0x8040u;
constexpr uint32_t kDispCcDptx0LinkIntfCbcr = 0x8048u;
constexpr uint32_t kDispCcDptx0Pixel0Cbcr = 0x8050u;
constexpr uint32_t kDispCcDptx0AuxCbcr = 0x8058u;
constexpr uint32_t kDispCcDptx0LinkCmdRcgr = 0x8170u;
constexpr uint32_t kDispCcDptx0LinkCfgRcgr = 0x8174u;
constexpr uint32_t kDispCcDptx0LinkDiv = 0x8188u;
constexpr uint32_t kDispCcDptx0Pixel0CmdRcgr = 0x818cu;
constexpr uint32_t kDispCcDptx0Pixel0CfgRcgr = 0x8190u;
constexpr uint32_t kDispCcDptx0Pixel0M = 0x8194u;
constexpr uint32_t kDispCcDptx0Pixel0N = 0x8198u;
constexpr uint32_t kDispCcDptx0Pixel0D = 0x819cu;
constexpr uint32_t kDispCcDptx0AuxCmdRcgr = 0x81bcu;
constexpr uint32_t kDispCcDptx0AuxCfgRcgr = 0x81c0u;

struct RegVal {
    uint16_t off;
    uint8_t val;
};

static constexpr RegVal kSerdesCommon[] = {
    {0x17c, 0x15}, {0x110, 0x3b}, {0x0e4, 0x02}, {0x0e0, 0x0c},
    {0x0e8, 0x06}, {0x164, 0x30}, {0x0f4, 0x0f}, {0x078, 0x36},
    {0x074, 0x16}, {0x070, 0x06}, {0x090, 0x00}, {0x174, 0x12},
    {0x0a0, 0x3f}, {0x0a4, 0x00}, {0x140, 0x00}, {0x0bc, 0x0a},
    {0x07c, 0x14}, {0x13c, 0x00}, {0x0dc, 0x17}, {0x170, 0x0f},
};

static constexpr RegVal kSerdesRbr[] = {
    {0x03c, 0x05}, {0x088, 0x34}, {0x094, 0xc0}, {0x098, 0x0b},
    {0x080, 0x37}, {0x084, 0x04}, {0x120, 0x04}, {0x058, 0x71}, {0x05c, 0x0c},
};

static constexpr RegVal kSerdesHbr[] = {
    {0x03c, 0x03}, {0x088, 0x34}, {0x094, 0xc0}, {0x098, 0x0b},
    {0x080, 0x07}, {0x084, 0x07}, {0x120, 0x08}, {0x058, 0x71}, {0x05c, 0x0c},
};

static constexpr RegVal kSerdesHbr2[] = {
    {0x03c, 0x01}, {0x088, 0x46}, {0x094, 0x00}, {0x098, 0x05},
    {0x080, 0x0f}, {0x084, 0x0e}, {0x120, 0x08}, {0x058, 0x97}, {0x05c, 0x10},
};

static constexpr RegVal kSerdesHbr3[] = {
    {0x03c, 0x00}, {0x088, 0x34}, {0x094, 0xc0}, {0x098, 0x0b},
    {0x080, 0x17}, {0x084, 0x15}, {0x120, 0x08}, {0x058, 0x71}, {0x05c, 0x0c},
};

static constexpr RegVal kTxCommon[] = {
    {0x0c8, 0x40}, {0x020, 0x30}, {0x02c, 0x3b}, {0x008, 0x0f},
    {0x01c, 0x03}, {0x0c0, 0x0f}, {0x060, 0x00}, {0x0c4, 0x00},
    {0x03c, 0x0c}, {0x040, 0x0c}, {0x024, 0x04},
};

static constexpr uint8_t kSwingRbrHbr[4][4] = {
    {0x27, 0x2f, 0x36, 0x3f},
    {0x31, 0x3e, 0x3f, 0xff},
    {0x36, 0x3f, 0xff, 0xff},
    {0x3f, 0xff, 0xff, 0xff},
};

static constexpr uint8_t kPreRbrHbr[4][4] = {
    {0x20, 0x2d, 0x34, 0x3a},
    {0x20, 0x2e, 0x35, 0xff},
    {0x20, 0x2e, 0xff, 0xff},
    {0x22, 0xff, 0xff, 0xff},
};

static constexpr uint8_t kSwingHbr23[4][4] = {
    {0x22, 0x32, 0x36, 0x3a},
    {0x29, 0x39, 0x3f, 0xff},
    {0x30, 0x3f, 0xff, 0xff},
    {0x3f, 0xff, 0xff, 0xff},
};

static constexpr uint8_t kPreHbr23[4][4] = {
    {0x20, 0x2c, 0x35, 0x3b},
    {0x22, 0x2e, 0x36, 0xff},
    {0x22, 0x31, 0xff, 0xff},
    {0x24, 0xff, 0xff, 0xff},
};

struct State {
    MmioRegion qmp, gccUsb, gccPhy, dispCc;
    bool mapped;
    bool rail;
    bool auxReady;
    bool pllReady;
    bool linkClkOn;
    bool pixelClkOn;
    bool reverse;
    bool dpOnly4Lane;
    uint32_t linkRateMbps;
    uint32_t lanes;
};

static State gPhy = {};

static inline uint32_t rd(const MmioRegion &r, uint32_t off) {
    return r.va[off / 4u];
}

static inline void wr(const MmioRegion &r, uint32_t off, uint32_t v) {
    r.va[off / 4u] = v;
    barrier();
}

static inline void writeTbl(const MmioRegion &r, uint32_t base, const RegVal *tbl, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        wr(r, base + tbl[i].off, tbl[i].val);
    }
}

static bool pollMask(const MmioRegion &r, uint32_t off, uint32_t mask, uint32_t exp,
                     unsigned tries, unsigned delayUs) {
    for (unsigned i = 0; i < tries; ++i) {
        const uint32_t v = rd(r, off);
        if (v == UINT32_MAX) return false;
        if ((v & mask) == exp) return true;
        IODelay(delayUs);
    }
    return false;
}

static bool enableCbcr(const MmioRegion &r, uint32_t off) {
    uint32_t v = rd(r, off);
    wr(r, off, v | 1u);
    return pollMask(r, off, 1u << 31, 0u, 200, 10);
}

static bool updateRcgr(const MmioRegion &r, uint32_t cmdOff, uint32_t cfgOff, uint32_t cfgVal) {
    wr(r, cfgOff, cfgVal);
    wr(r, cmdOff, rd(r, cmdOff) | 1u);
    return pollMask(r, cmdOff, 1u, 0u, 200, 10);
}

static bool ensureMapped() {
    if (gPhy.mapped) return true;
    if (!mapMmio(gPhy.qmp, kQmpBase, kQmpBytes) ||
        !mapMmio(gPhy.gccUsb, kGccUsb, 0x1000u) ||
        !mapMmio(gPhy.gccPhy, kGccPhy, 0x1000u) ||
        !mapMmio(gPhy.dispCc, kDispCcBase, kDispCcBytes)) {
        unmapMmio(gPhy.qmp);
        unmapMmio(gPhy.gccUsb);
        unmapMmio(gPhy.gccPhy);
        unmapMmio(gPhy.dispCc);
        return false;
    }
    gPhy.mapped = true;
    return true;
}

static bool enableCoreClocks() {
    if (!ensureMapped()) return false;
    return enableCbcr(gPhy.dispCc, kDispCcAhbCbcr) &&
           updateRcgr(gPhy.dispCc, kDispCcDptx0AuxCmdRcgr, kDispCcDptx0AuxCfgRcgr, 0x00000001u) &&
           enableCbcr(gPhy.dispCc, kDispCcDptx0AuxCbcr);
}

static bool initAux(bool reverse, bool dpOnly4Lane) {
    if (!ensureMapped()) return false;
    if (!gPhy.rail) {
        // LDOG3 is a switch, not a reference-counted regulator. The role
        // manager drains DP before stopping a live SuperSpeed owner.
        if (!Usb3Phy::state.ready && (!tb710fu_cdc_usb3_supply || !tb710fu_cdc_usb3_supply(1))) {
            printf("TB710FU DP: USB3/DP PHY supply enable failed\n");
            return false;
        }
        gPhy.rail = true;
    }

    /* Power on USB3_PHY_GDSC and enable GCC PHY AUX/COM_AUX clocks */
    uint32_t gdsc = rd(gPhy.gccPhy, 0x18u);
    wr(gPhy.gccPhy, 0x18u, (gdsc & ~1u) | (1u << 11));
    if (!pollMask(gPhy.gccPhy, 0x1cu, 1u << 16, 1u << 16, 200, 50)) {
        printf("TB710FU DP: USB3_PHY_GDSC power-on timeout\n");
    }

    /* Enable GCC AUX + COM_AUX clocks (rcg 0x39070 defaults to BI_TCXO 19.2 MHz) */
    (void)enableCbcr(gPhy.gccUsb, 0x60u);
    (void)enableCbcr(gPhy.gccUsb, 0x64u);

    /* Ensure DP PHY reset is released safely without disturbing live USB3 */
    if (!Usb3Phy::state.ready) {
        wr(gPhy.gccPhy, 0x00u, 1u); /* GCC_USB3_PHY_PRIM_BCR */
        wr(gPhy.gccPhy, 0x08u, 1u); /* GCC_USB3_DP_PHY_PRIM_BCR */
        IODelay(20);
        wr(gPhy.gccPhy, 0x08u, 0u);
        wr(gPhy.gccPhy, 0x00u, 0u);
        IODelay(20);
    } else if (rd(gPhy.gccPhy, 0x08u) & 1u) {
        wr(gPhy.gccPhy, 0x08u, 0u); /* release GCC_USB3_DP_PHY_PRIM_BCR if left asserted */
        IODelay(20);
    }

    /* QPHY_V3_DP_COM_RESET_OVRD_CTRL (0x1c) bits from Linux phy-qcom-qmp-combo.c:
     *   BIT(0) SW_DPPHY_RESET   BIT(1) SW_DPPHY_RESET_MUX
     *   BIT(2) SW_USB3PHY_RESET BIT(3) SW_USB3PHY_RESET_MUX
     *   BIT(4) SW_USB4PHY_RESET BIT(5) SW_USB4PHY_RESET_MUX */
    constexpr uint32_t kRstDp   = 0x03u;
    constexpr uint32_t kRstUsb3 = 0x0cu;
    constexpr uint32_t kRstAll  = 0x3fu;

    if (Usb3Phy::state.ready) {
        /* Live USB3 host/combo: NEVER touch USB3 QSERDES RXA or assert SW_USB3PHY_RESET
         * underneath a running DWC3/xHCI (which stalls pipe_clk and hangs Aggre NoC).
         * Only update QMP COM mux/reset-override bits for 2-lane combo vs 4-lane DP-only. */
        wr(gPhy.qmp, kOffCom + kComPowerDownCtrl, rd(gPhy.qmp, kOffCom + kComPowerDownCtrl) | 0x01u);
        wr(gPhy.qmp, kOffCom + kComTypecCtrl, 0x02u | (reverse ? 0x01u : 0x00u));
        wr(gPhy.qmp, kOffCom + kComPhyModeCtrl, dpOnly4Lane ? 0x02u : 0x03u);
        wr(gPhy.qmp, kOffCom + kComSwiCtrl, rd(gPhy.qmp, kOffCom + kComSwiCtrl) & ~0x03u);
        const uint32_t ovrd = rd(gPhy.qmp, kOffCom + kComResetOvrdCtrl);
        wr(gPhy.qmp, kOffCom + kComResetOvrdCtrl, ovrd & (dpOnly4Lane ? ~kRstDp : ~(kRstDp | kRstUsb3)));
        wr(gPhy.qmp, kOffCom + kComSwReset, rd(gPhy.qmp, kOffCom + kComSwReset) & ~0x01u);
        IODelay(10);
    } else {
        /* Override HW resets via *_MUX bits before changing mode/orientation. */
        wr(gPhy.qmp, kOffCom + kComPowerDownCtrl, 0x01u);
        wr(gPhy.qmp, kOffCom + kComResetOvrdCtrl, kRstAll);
        /* TYPEC_CTRL: SW_PORTSELECT (bit 0) | SW_PORTSELECT_MUX (bit 1); bit 0 = reverse */
        wr(gPhy.qmp, kOffCom + kComTypecCtrl, 0x02u | (reverse ? 0x01u : 0x00u));
        /* PHY_MODE_CTRL: 0x02 = DP-only (4-lane), 0x03 = USB3+DP combo (2-lane) */
        wr(gPhy.qmp, kOffCom + kComPhyModeCtrl, dpOnly4Lane ? 0x02u : 0x03u);
        wr(gPhy.qmp, kOffCom + kComSwiCtrl, rd(gPhy.qmp, kOffCom + kComSwiCtrl) & ~0x03u);
        /* Release DP reset (and USB3 if combo); keep USB3 held in reset for DP-only. */
        wr(gPhy.qmp, kOffCom + kComResetOvrdCtrl, dpOnly4Lane ? (kRstAll & ~kRstDp) : (kRstAll & ~(kRstDp | kRstUsb3)));
        wr(gPhy.qmp, kOffCom + kComSwReset, 0x01u);
        IODelay(10);
        wr(gPhy.qmp, kOffCom + kComSwReset, 0x00u);
    }

    /* qmp_v4_dp_aux_init (matches phy-qcom-qmp-dp-phy.h + live.dtb [offset, value] pairs):
     * PD_CTL bits: PWRDN(0x01) | PSR_PWRDN(0x02) | AUX_PWRDN(0x04) | PLL_PWRDN(0x20) | DP_CLAMP_EN(0x40) = 0x67 */
    wr(gPhy.qmp, kOffDpPhy + kPhyPdCtl, 0x67u);
    wr(gPhy.qmp, kOffSerdes + kComBiasEnClkbuf, 0x17u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg0, 0x00u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg1, 0x13u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg2, 0xa4u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg3, 0x00u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg4, 0x0au);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg5, 0x26u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg6, 0x0au);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg7, 0x03u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg8, 0xb7u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg9, 0x03u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxIntMask, 0x1fu);

    /* Recheck AHB + AUX after QMP reset, before any AUX transaction. */
    if (!enableCoreClocks()) {
        gPhy.auxReady = false;
        return false;
    }

    gPhy.reverse = reverse;
    gPhy.dpOnly4Lane = dpOnly4Lane;
    gPhy.auxReady = true;
    return true;
}

static void setSwingPre(uint32_t linkRateMbps, uint32_t vLevel, uint32_t pLevel) {
    if (!gPhy.mapped) return;
    if (vLevel > 3u) vLevel = 3u;
    if (pLevel > 3u) pLevel = 3u;
    if (vLevel + pLevel > 3u) pLevel = 3u - vLevel;
    const uint8_t rawSwing = (linkRateMbps <= 2700u) ? kSwingRbrHbr[vLevel][pLevel] : kSwingHbr23[vLevel][pLevel];
    const uint8_t rawPre = (linkRateMbps <= 2700u) ? kPreRbrHbr[vLevel][pLevel] : kPreHbr23[vLevel][pLevel];
    if (rawSwing == 0xffu || rawPre == 0xffu) return;
    /* Per phy-qcom-qmp-dp-phy.h: DRV_LVL_MUX_EN = 0x20, EMP_POST1_LVL_MUX_EN = 0x20 */
    const uint8_t sVal = (uint8_t)(rawSwing | 0x20u);
    const uint8_t pVal = (uint8_t)(rawPre | 0x20u);
    wr(gPhy.qmp, kOffTxa + kTxDrvLvl, sVal);
    wr(gPhy.qmp, kOffTxa + kTxEmpPost1Lvl, pVal);
    wr(gPhy.qmp, kOffTxb + kTxDrvLvl, sVal);
    wr(gPhy.qmp, kOffTxb + kTxEmpPost1Lvl, pVal);
}

static bool configureLink(uint32_t linkRateMbps, uint32_t lanes, bool reverse) {
    if (!gPhy.auxReady && !initAux(reverse, lanes == 4u)) return false;

    const RegVal *rateTbl = nullptr;
    size_t rateLen = 0;
    uint32_t vcoDiv = 1u;
    switch (linkRateMbps) {
    case 1620u: rateTbl = kSerdesRbr; rateLen = sizeof(kSerdesRbr) / sizeof(kSerdesRbr[0]); vcoDiv = 1u; break;
    case 2700u: rateTbl = kSerdesHbr; rateLen = sizeof(kSerdesHbr) / sizeof(kSerdesHbr[0]); vcoDiv = 1u; break;
    case 5400u: rateTbl = kSerdesHbr2; rateLen = sizeof(kSerdesHbr2) / sizeof(kSerdesHbr2[0]); vcoDiv = 2u; break;
    case 8100u: rateTbl = kSerdesHbr3; rateLen = sizeof(kSerdesHbr3) / sizeof(kSerdesHbr3[0]); vcoDiv = 0u; break;
    default: return false;
    }

    /* Disable pixel & link clocks before reprogramming PLL on rate-downshift retries */
    gPhy.pixelClkOn = false;
    gPhy.linkClkOn = false;
    wr(gPhy.dispCc, kDispCcDptx0Pixel0Cbcr, rd(gPhy.dispCc, kDispCcDptx0Pixel0Cbcr) & ~1u);
    wr(gPhy.dispCc, kDispCcDptx0LinkCbcr, rd(gPhy.dispCc, kDispCcDptx0LinkCbcr) & ~1u);
    wr(gPhy.dispCc, kDispCcDptx0LinkIntfCbcr, rd(gPhy.dispCc, kDispCcDptx0LinkIntfCbcr) & ~1u);
    wr(gPhy.qmp, kOffDpPhy + kPhyCfg, 0x00u);

    /* dp_catalog_ctrl_phy_lane_cfg_v420: required on SM8650 QMP v6 for 4-lane & orientation muxing */
    wr(gPhy.qmp, kOffDpPhy + kPhySpare0, (reverse ? 0x20u : 0x10u) | (lanes & 0x0fu));

    /* Configure DP PHY lane power first (exact SM8650 4nm-v1.1 order):
     * PWRDN(0x01) | AUX(0x04) | PLL(0x20) | CLAMP(0x40) = 0x65; LANE_0_1=0x08, LANE_2_3=0x10 */
    wr(gPhy.qmp, kOffDpPhy + kPhyCfg1, 0x0fu);
    uint32_t pdCtl = 0x01u | 0x04u | 0x20u | 0x40u;
    if (lanes == 4u || reverse) pdCtl |= 0x08u; /* DP_PHY_PD_CTL_LANE_0_1_PWRDN */
    if (lanes == 4u || !reverse) pdCtl |= 0x10u; /* DP_PHY_PD_CTL_LANE_2_3_PWRDN */
    wr(gPhy.qmp, kOffDpPhy + kPhyPdCtl, pdCtl);

    writeTbl(gPhy.qmp, kOffSerdes, kSerdesCommon, sizeof(kSerdesCommon) / sizeof(kSerdesCommon[0]));
    writeTbl(gPhy.qmp, kOffSerdes, rateTbl, rateLen);

    wr(gPhy.qmp, kOffDpPhy + kPhyVcoDiv, vcoDiv);
    wr(gPhy.qmp, kOffDpPhy + kPhyMode, reverse ? 0x4cu : 0x5cu);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg1, 0x13u);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxCfg2, 0xa4u);
    wr(gPhy.qmp, kOffDpPhy + kPhyTx0Tx1LaneCtl, 0x05u);
    writeTbl(gPhy.qmp, kOffTxa, kTxCommon, sizeof(kTxCommon) / sizeof(kTxCommon[0]));
    wr(gPhy.qmp, kOffDpPhy + kPhyTx2Tx3LaneCtl, 0x05u);
    writeTbl(gPhy.qmp, kOffTxb, kTxCommon, sizeof(kTxCommon) / sizeof(kTxCommon[0]));
    wr(gPhy.qmp, kOffDpPhy + kPhyVcoDiv, vcoDiv);

    /* Default swing/pre-emphasis before PLL lock */
    wr(gPhy.qmp, kOffTxa + kTxDrvLvl, 0x2au);
    wr(gPhy.qmp, kOffTxb + kTxDrvLvl, 0x2au);
    wr(gPhy.qmp, kOffTxa + kTxEmpPost1Lvl, 0x20u);
    wr(gPhy.qmp, kOffTxb + kTxEmpPost1Lvl, 0x20u);

    wr(gPhy.qmp, kOffDpPhy + kPhyCfg, 0x01u);
    wr(gPhy.qmp, kOffDpPhy + kPhyCfg, 0x05u);
    wr(gPhy.qmp, kOffDpPhy + kPhyCfg, 0x01u);
    wr(gPhy.qmp, kOffDpPhy + kPhyCfg, 0x09u);
    wr(gPhy.qmp, kOffSerdes + kComResetsmCntrl, 0x20u);

    /* Wait for link PLL and check DISP_CC_MDSS_DPTX0 clocks */
    const uint32_t cReady = rd(gPhy.qmp, kOffSerdes + kComCReadyStatus);
    const uint32_t cmnSt = rd(gPhy.qmp, kOffSerdes + kComCmnStatus);
    if (!pollMask(gPhy.qmp, kOffSerdes + kComCReadyStatus, 0x01u, 0x01u, 40, 500) ||
        !pollMask(gPhy.qmp, kOffSerdes + kComCmnStatus, 0x03u, 0x03u, 40, 500)) {
        printf("TB710FU DP: PHY PLL lock timeout (c_ready=%02x->%02x cmn=%02x->%02x)\n",
               cReady, rd(gPhy.qmp, kOffSerdes + kComCReadyStatus),
               cmnSt, rd(gPhy.qmp, kOffSerdes + kComCmnStatus));
        return false;
    }

    wr(gPhy.qmp, kOffDpPhy + kPhyCfg, 0x19u);
    if (!pollMask(gPhy.qmp, kOffDpPhy + kPhyStatus, 0x03u, 0x03u, 40, 500)) {
        printf("TB710FU DP: PHY_STATUS ready timeout (status=%02x)\n",
               rd(gPhy.qmp, kOffDpPhy + kPhyStatus));
        return false;
    }

    /* Enable DISP_CC DPTX0 link clocks (parent 1 = DP0_PHY_PLL_LINK_CLK, src_sel = 1 << 8).
     * Do NOT overwrite kDispCcDptx0LinkDiv (0x8188): in Linux dispcc-sm8550.c it is
     * clk_regmap_div_ro_ops (hardware-configured read-only divider). */
    if (!updateRcgr(gPhy.dispCc, kDispCcDptx0LinkCmdRcgr, kDispCcDptx0LinkCfgRcgr, (1u << 8) | 1u) ||
        !enableCbcr(gPhy.dispCc, kDispCcDptx0LinkCbcr) ||
        !enableCbcr(gPhy.dispCc, kDispCcDptx0LinkIntfCbcr)) {
        printf("TB710FU DP: DPTX0 link clock did not start\n");
        return false;
    }
    gPhy.linkClkOn = true;

    /* Lane bias & driver enable after link clock */
    uint32_t bias0, bias1, drvr0, drvr1;
    if (lanes == 1u) {
        bias0 = reverse ? 0x3eu : 0x15u;
        bias1 = reverse ? 0x15u : 0x3eu;
        drvr0 = reverse ? 0x13u : 0x10u;
        drvr1 = reverse ? 0x10u : 0x13u;
    } else if (lanes == 2u) {
        bias0 = reverse ? 0x3fu : 0x15u;
        bias1 = reverse ? 0x15u : 0x3fu;
        drvr0 = 0x10u;
        drvr1 = 0x10u;
    } else {
        bias0 = 0x3fu;
        bias1 = 0x3fu;
        drvr0 = 0x10u;
        drvr1 = 0x10u;
    }
    wr(gPhy.qmp, kOffTxa + kTxHighzDrvrEn, drvr0);
    wr(gPhy.qmp, kOffTxa + kTxTransceiverBiasEn, bias0);
    wr(gPhy.qmp, kOffTxb + kTxHighzDrvrEn, drvr1);
    wr(gPhy.qmp, kOffTxb + kTxTransceiverBiasEn, bias1);

    wr(gPhy.qmp, kOffDpPhy + kPhyCfg, 0x18u);
    IODelay(2000);
    wr(gPhy.qmp, kOffDpPhy + kPhyCfg, 0x19u);
    if (!pollMask(gPhy.qmp, kOffDpPhy + kPhyStatus, 0x02u, 0x02u, 40, 500)) {
        printf("TB710FU DP: PHY_STATUS post-lane timeout\n");
        return false;
    }

    wr(gPhy.qmp, kOffTxa + kTxPolInv, 0x0au);
    wr(gPhy.qmp, kOffTxb + kTxPolInv, 0x0au);
    setSwingPre(linkRateMbps, 0u, 0u);

    gPhy.linkRateMbps = linkRateMbps;
    gPhy.lanes = lanes;
    gPhy.pllReady = true;
    return true;
}

static void rationalBestApprox(uint64_t num, uint64_t den, uint64_t maxNum, uint64_t maxDen,
                               uint64_t *bestNum, uint64_t *bestDen) {
    uint64_t n0 = 0, d0 = 1, n1 = 1, d1 = 0;
    uint64_t n = num, d = den;
    while (d != 0) {
        const uint64_t a = n / d;
        const uint64_t r = n % d;
        const uint64_t n2 = n0 + a * n1;
        const uint64_t d2 = d0 + a * d1;
        if (n2 > maxNum || d2 > maxDen) {
            uint64_t k = 0;
            if (n1 && d1) {
                const uint64_t kn = (maxNum - n0) / n1;
                const uint64_t kd = (maxDen - d0) / d1;
                k = kn < kd ? kn : kd;
            }
            if (k > 0) {
                const uint64_t nc = n0 + k * n1;
                const uint64_t dc = d0 + k * d1;
                if (2 * k > a || (2 * k == a && d0 * num > n0 * den)) {
                    n1 = nc;
                    d1 = dc;
                }
            }
            break;
        }
        n0 = n1; d0 = d1;
        n1 = n2; d1 = d2;
        n = d; d = r;
    }
    *bestNum = n1 ? n1 : 1;
    *bestDen = d1 ? d1 : 1;
}

static bool configurePixelClock(uint32_t pixelKhz, uint32_t linkRateMbps,
                                uint32_t *outM = nullptr, uint32_t *outN = nullptr,
                                bool singlePixel = false) {
    if (!gPhy.mapped || !gPhy.pllReady || !pixelKhz) return false;
    /* VCO_DIV output frequency in kHz:
     * RBR 1620 -> /2 = 810000 kHz, HBR/HBR2/HBR3 -> 1350000 kHz.
     * Keep wire kHz intact: halving an odd clock here truncates 500 Hz. */
    const uint32_t parentKhz = (linkRateMbps == 1620u) ? 810000u : 1350000u;
    uint64_t m = 1, n = 1;
    rationalBestApprox(pixelKhz, parentKhz * (singlePixel ? 1u : 2u), 0xffffu, 0xffffu, &m, &n);
    if (m > n) m = n;
    /* Match the single-pixel dock capture (HID=1, unity); widebus used bypass. */
    uint32_t cfg = (2u << 8) | (singlePixel ? 1u : 0u);
    if (m != n) {
        cfg |= (2u << 12); /* DUAL_EDGE MND mode */
        wr(gPhy.dispCc, kDispCcDptx0Pixel0M, (uint32_t)(m & 0xffffu));
        wr(gPhy.dispCc, kDispCcDptx0Pixel0N, (uint32_t)((~(n - m)) & 0xffffu));
        wr(gPhy.dispCc, kDispCcDptx0Pixel0D, (uint32_t)((~n) & 0xffffu));
    } else {
        wr(gPhy.dispCc, kDispCcDptx0Pixel0M, 0u);
        wr(gPhy.dispCc, kDispCcDptx0Pixel0N, 0u);
        wr(gPhy.dispCc, kDispCcDptx0Pixel0D, 0u);
    }
    if (!updateRcgr(gPhy.dispCc, kDispCcDptx0Pixel0CmdRcgr, kDispCcDptx0Pixel0CfgRcgr, cfg)) {
        gPhy.pixelClkOn = false;
        return false;
    }
    if (!enableCbcr(gPhy.dispCc, kDispCcDptx0Pixel0Cbcr)) {
        gPhy.pixelClkOn = false;
        return false;
    }
    gPhy.pixelClkOn = true;
    if (outM) *outM = (uint32_t)m;
    if (outN) *outN = (uint32_t)n;
    return true;
}

static uint32_t clearAuxPhyIrq() {
    if (!gPhy.mapped) return 0u;
    const uint32_t st = rd(gPhy.qmp, kOffDpPhy + kPhyAuxIntStat);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxIntClr, 0x1fu);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxIntClr, 0x9fu);
    wr(gPhy.qmp, kOffDpPhy + kPhyAuxIntClr, 0x00u);
    return st;
}

static void disableLinkClocks() {
    gPhy.pixelClkOn = false;
    gPhy.linkClkOn = false;
    if (!gPhy.mapped) return;
    wr(gPhy.dispCc, kDispCcDptx0Pixel0Cbcr, rd(gPhy.dispCc, kDispCcDptx0Pixel0Cbcr) & ~1u);
    (void)updateRcgr(gPhy.dispCc, kDispCcDptx0Pixel0CmdRcgr, kDispCcDptx0Pixel0CfgRcgr, 0u);
    wr(gPhy.dispCc, kDispCcDptx0LinkIntfCbcr, rd(gPhy.dispCc, kDispCcDptx0LinkIntfCbcr) & ~1u);
    wr(gPhy.dispCc, kDispCcDptx0LinkCbcr, rd(gPhy.dispCc, kDispCcDptx0LinkCbcr) & ~1u);
    (void)updateRcgr(gPhy.dispCc, kDispCcDptx0LinkCmdRcgr, kDispCcDptx0LinkCfgRcgr, 0u);
}

static void readAuxDbg(uint32_t *pd, uint32_t *ov, uint32_t *md,
                       uint32_t *tc, uint32_t *ac, uint32_t *ld = nullptr) {
    if (!gPhy.mapped) {
        if (pd) *pd = 0u;
        if (ov) *ov = 0u;
        if (md) *md = 0u;
        if (tc) *tc = 0u;
        if (ac) *ac = 0u;
        if (ld) *ld = 0u;
        return;
    }
    if (pd) *pd = rd(gPhy.qmp, kOffDpPhy + kPhyPdCtl);
    if (ov) *ov = rd(gPhy.qmp, kOffCom + kComResetOvrdCtrl);
    if (md) *md = rd(gPhy.qmp, kOffCom + kComPhyModeCtrl);
    if (tc) *tc = rd(gPhy.qmp, kOffCom + kComTypecCtrl);
    if (ac) *ac = rd(gPhy.dispCc, kDispCcDptx0AuxCbcr);
    if (ld) *ld = rd(gPhy.dispCc, kDispCcDptx0LinkDiv);
}

static void readClockDbg(uint32_t out[12]) {
    for (int i = 0; i < 12; ++i) out[i] = 0u;
    if (!gPhy.mapped) return;
    out[0] = rd(gPhy.dispCc, kDispCcDptx0Pixel0CmdRcgr);
    out[1] = rd(gPhy.dispCc, kDispCcDptx0Pixel0CfgRcgr);
    out[2] = rd(gPhy.dispCc, kDispCcDptx0Pixel0M);
    out[3] = rd(gPhy.dispCc, kDispCcDptx0Pixel0N);
    out[4] = rd(gPhy.dispCc, kDispCcDptx0Pixel0D);
    out[5] = rd(gPhy.dispCc, kDispCcDptx0Pixel0Cbcr);
    out[6] = rd(gPhy.dispCc, kDispCcDptx0LinkCmdRcgr);
    out[7] = rd(gPhy.dispCc, kDispCcDptx0LinkCfgRcgr);
    out[8] = rd(gPhy.dispCc, kDispCcDptx0LinkDiv);
    out[9] = rd(gPhy.dispCc, kDispCcDptx0LinkCbcr);
    out[10] = rd(gPhy.dispCc, kDispCcDptx0LinkIntfCbcr);
    out[11] = rd(gPhy.dispCc, kDispCcDptx0AuxCbcr);
}

static void pulseStreamMisr() {
    if (!gPhy.mapped) return;
    /* Upstream msm_dp_catalog_ctrl_config_misc / qmp_v6 DP_PHY_MISR_CTRL (0xc0): 0x3 -> 0x1 */
    wr(gPhy.qmp, kOffDpPhy + 0x0c0u, 0x03u);
    wr(gPhy.qmp, kOffDpPhy + 0x0c0u, 0x01u);
}

static void powerOff(bool keepAux = false) {
    if (gPhy.mapped && gPhy.rail) {
        disableLinkClocks();
        wr(gPhy.qmp, kOffDpPhy + kPhyCfg, 0x00u);
        IODelay(100);
        wr(gPhy.qmp, kOffDpPhy + kPhyPdCtl, keepAux ? 0x67u : 0x02u);
        if (!keepAux) {
            if (!Usb3Phy::state.ready) {
                wr(gPhy.qmp, kOffCom + kComPhyModeCtrl, 0x01u); /* back to USB3-only default */
            } else {
                wr(gPhy.qmp, kOffCom + kComResetOvrdCtrl,
                   rd(gPhy.qmp, kOffCom + kComResetOvrdCtrl) | 0x03u); /* hold DP in reset, keep USB3 live */
            }
        }
    }
    gPhy.pllReady = false;
    if (!keepAux) {
        gPhy.auxReady = false;
        gPhy.dpOnly4Lane = false;
        if (gPhy.rail && !Usb3Phy::state.ready && !tb710fu_cdc_usb3_supply(0))
            printf("TB710FU DP: LDOG3 release failed\n");
        // USB3 may power the rail down during the next role handoff.
        // Never reuse this session's vote on another cable.
        gPhy.rail = false;
    }
    gPhy.linkRateMbps = 0;
    gPhy.lanes = 0;
}

} // namespace DpPhy
