"""Replay the A750 driver's actual wait paths with ordered device events."""
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


PACKAGE = Path(__file__).resolve().parents[1] / "package"
GPU = PACKAGE / "Tb710fuA750"
DRIVER = (GPU / "Tb710fuA750Driver.cpp").read_text(encoding="utf-8")


def section(start, end):
    i = DRIVER.index(start)
    return DRIVER[i:DRIVER.index(end, i)]


def run(*parts):
    with tempfile.TemporaryDirectory() as tmp:
        cpp = Path(tmp) / "a750.cpp"
        cpp.write_text("\n".join(parts), encoding="utf-8")
        exe = cpp.with_suffix(".exe")
        compiler = shlex.split(os.environ.get("CXX", "c++"))
        flags = shlex.split(os.environ.get("CXXFLAGS", ""))
        subprocess.run([*compiler, *flags, "-UNDEBUG", "-std=c++17", "-I", str(PACKAGE),
                        str(cpp), "-o", str(exe)], check=True)
        subprocess.run([str(exe)], check=True)


class A750WaitTests(unittest.TestCase):
    def test_hfi_and_oob_interrupt_snapshot(self):
        registers = (GPU / "ShengGmuSource.h").read_text(encoding="utf-8")
        run(r"""
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <initializer_list>
""", "\n".join(line for line in registers.splitlines()
               if line.startswith(("#define REG_GMU_", "#define SHENG_GMU_CM3_FATAL_MASK",
                                   "#define SHENG_GMU_AO_FATAL_MASK"))), r"""
enum AdrenoHfiStatus { AdrenoHfiSuccess, AdrenoHfiWaitError, AdrenoHfiEmpty,
                       AdrenoHfiTimeout, AdrenoHfiCorrupt };
using IOReturn = unsigned;
enum { kIOReturnSuccess, kIOReturnIOError, kIOReturnTimeout, kIOReturnNotReady,
       kGpuCcBase, kGpuCcBytes, kGxCfgGdsc, NSEC_PER_MSEC };
struct Map { uintptr_t getVirtualAddress() { return 0; } void release() {} };
using IOMemoryMap = Map;
Map map;
Map *mapMmio(unsigned, unsigned) { return &map; }
#define OSSafeReleaseNULL(p) ((p) = nullptr)
char gRepGx[128];
struct { int hfi; } gGmuDevice;
uint32_t gSmmuGlobalFault, gSmmuGmuFault;
constexpr uint32_t oob = 1u << 31, fatal = SHENG_GMU_CM3_FATAL_MASK;
struct Bus {
    uint32_t irq[16], ao, reset, gx, fail;
    unsigned reads, infos, clears, polls, requests, sends, waits;
    bool empty;
} b;
uint64_t mach_absolute_time() { return 1; }
void clock_interval_to_deadline(int, int, uint64_t *d) { *d = 2; }
void IOSleep(unsigned) { ++b.waits; }
void IODelay(unsigned) { ++b.waits; }
int hfiCoreRead32(uint32_t reg, uint32_t &v) {
    if (++b.reads == b.fail) return 1;
    switch (reg) {
    case REG_GMU_CM3_SYSRESET: v = b.reset; break;
    case REG_GMU_HFI_CTRL_STATUS: v = 1; break;
    case REG_GMU_AO_HOST_INTERRUPT_STATUS: v = b.ao; break;
    case REG_GMU_GMU2HOST_INTR_INFO:
        v = b.infos < 16 ? b.irq[b.infos] : 0; ++b.infos; break;
    case REG_GMU_AO_AHB_FENCE_CTRL: v = 0; break;
    default: assert(false);
    }
    return 0;
}
int hfiCoreWrite32(uint32_t reg, uint32_t v) {
    if (reg == REG_GMU_GMU2HOST_INTR_CLR) b.clears |= v;
    else { assert(reg == REG_GMU_HOST2GMU_INTR_SET); ++b.requests; }
    return 0;
}
uint32_t mmioRead32(uintptr_t, int) { return b.gx; }
unsigned ShengGmuPerfVote(unsigned, unsigned *) { return 0; }
AdrenoHfiStatus AdrenoHfiSend(int *, unsigned, const uint32_t *, size_t, uint32_t *) {
    ++b.sends; return AdrenoHfiSuccess;
}
AdrenoHfiStatus AdrenoHfiPoll(int *, uint32_t *, size_t, size_t *, uint32_t *) {
    ++b.polls;
    if (b.empty) { b.empty = false; return AdrenoHfiEmpty; }
    return AdrenoHfiSuccess;
}
""", section("bool hfiHealthy(", "const NativeAdrenoRingClock kRingClock"),
            section("AdrenoHfiStatus hfiExchange(", "int stageGmuFirmwareAndHfi("),
            section("IOReturn stageGxPowerUp()", "// ---- Stage 8:"), r"""
AdrenoHfiStatus send() {
    uint32_t hdr = 0, err = 0;
    return hfiExchange(30, nullptr, 0, hdr, err);
}
int main() {
    b = {}; b.irq[1] = 1;
    assert(send() == AdrenoHfiSuccess && b.reads == 8 && b.infos == 2);
    assert(b.polls == 1 && b.clears == 1 && !b.waits);
    b = {}; b.irq[1] = 4; b.irq[2] = 1; b.irq[3] = 1; b.empty = true;
    assert(send() == AdrenoHfiSuccess && b.polls == 2 && b.waits == 2 && b.reads == 16);
    for (unsigned i = 1; i <= 8; ++i) {
        b = {}; b.irq[1] = 1; b.fail = i;
        assert(send() == AdrenoHfiWaitError && !b.polls && !b.clears);
    }
    b = {}; b.irq[1] = fatal | 1u;
    assert(send() == AdrenoHfiWaitError && !b.polls && !b.clears);
    b = {}; b.ao = SHENG_GMU_AO_FATAL_MASK;
    assert(send() == AdrenoHfiWaitError && !b.sends);
    b = {}; b.reset = 1;
    assert(send() == AdrenoHfiWaitError && !b.sends);
    b = {}; gSmmuGmuFault = 1;
    assert(send() == AdrenoHfiWaitError && !b.reads);
    gSmmuGmuFault = 0;
    assert(send() == AdrenoHfiTimeout && b.waits == 1005 && b.infos == 1006);

    // GX preflight, HFI preflight + ACK, stale OOB check, then OOB response.
    for (uint32_t invalid : {oob, fatal, oob | fatal}) {
        b = {}; b.irq[2] = 1; b.irq[3] = invalid;
        assert(stageGxPowerUp() == kIOReturnIOError && !b.requests);
    }
    b = {}; b.irq[2] = 1; b.irq[4] = oob | fatal; b.gx = 1u << 16;
    assert(stageGxPowerUp() == kIOReturnIOError && b.requests == 1);
    b = {}; b.irq[2] = 1; b.irq[4] = oob;
    assert(stageGxPowerUp() == kIOReturnTimeout && b.waits == 200);
    b = {}; b.irq[2] = 1; b.irq[5] = oob; b.gx = 1u << 16;
    assert(stageGxPowerUp() == kIOReturnSuccess && b.infos == 6 && b.waits == 1);
    assert(b.clears == (oob | 1u));
}
""")


if __name__ == "__main__":
    unittest.main()
