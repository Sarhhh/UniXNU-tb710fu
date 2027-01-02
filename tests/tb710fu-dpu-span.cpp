// SPDX-License-Identifier: BSD-2-Clause-Patent
// The storage builder extracts the declarations and mapper from staged NativeUfs.cpp.
#include <algorithm>
#include <cassert>
#include <cstddef>
#include <cstdint>
#include <vector>

struct IOLock { bool held; };
static IOLock bank{};
static unsigned flushes, cleans;
static const void *cleanStart;
static size_t cleanBytes;
static bool syncOK = true;
static void IOLockLock(IOLock *p) { assert(p == &bank && !p->held); p->held = true; }
static void IOLockUnlock(IOLock *p) { assert(p == &bank && p->held); p->held = false; }
static void dpuClean(const void *p, size_t n) {
    assert(bank.held && n);
    cleanStart = p;
    cleanBytes = n;
    ++cleans;
}
static bool dpuTlbFlush(uintptr_t cb) {
    assert(bank.held && cb == 9);
    ++flushes;
    return syncOK;
}
#include "DpuSpanImpl.h"

int main() {
    constexpr unsigned capacity = kDpuSlotBytes / 4096;
    constexpr unsigned guard = kDpuSlots == 16 ? 64 : 0;
    static_assert((kDpuSlots == 8 || kDpuSlots == 16) && capacity == 8192);
    constexpr uint64_t sentinel = 0xfeed0123456789abULL;
    std::vector<uint64_t> table(1024 + kDpuSlots * capacity + 1);
    std::fill_n(table.begin(), 1024, sentinel);
    table.back() = sentinel;
    auto expected = table;
    std::vector<uint64_t> pages(capacity);
    for (unsigned i = 0; i < capacity; ++i) pages[i] = (0x900000ull + i) << 12;
    assert(!native_ufs_dpu_map(0, pages.data(), 1));
    gDpuTables = table.data();
    gDpuLock = &bank;
    gDpuCb = 9;
    unsigned old[kDpuSlots]{};
    auto map = [&](unsigned slot, unsigned count, bool ok = true) {
        const auto begin = 1024 + slot * capacity;
        const unsigned live = count ? std::min(count + guard, capacity) : 0;
        const auto span = std::max(old[slot], live);
        flushes = cleans = 0;
        syncOK = ok;
        const auto result = native_ufs_dpu_map(slot, count ? pages.data() : nullptr, count);
        assert(!bank.held && flushes == 1 && cleans == unsigned(span != 0));
        assert(result == (ok ? kDpuWindow + slot * kDpuSlotBytes : 0));
        if (span) assert(cleanStart == &table[begin] && cleanBytes == span * sizeof(uint64_t));
        for (unsigned i = 0; i < capacity; ++i) {
            expected[begin + i] = i < live ? (pages[std::min(i, count - 1)] | 0x443) : 0;
        }
        assert(table == expected);
        old[slot] = live;
    };
    for (unsigned slot = 0; slot < kDpuSlots; ++slot) {
        map(slot, 6250);
        pages[6249] ^= 0x800000;
        map(slot, 6250);
        map(slot, capacity - 1);
        map(slot, 1);
        map(slot, capacity, false);
        map(slot, 17);
        map(slot, 0);
        map(slot, 0);
    }
    map(0, 6250);
    flushes = cleans = 0;
    pages[0] += 4096;
    for (uint64_t bad : {0ULL, 0x1001ULL}) {
        pages[6249] = bad;
        assert(!native_ufs_dpu_map(0, pages.data(), 6250));
    }
    assert(!native_ufs_dpu_map(kDpuSlots, pages.data(), 1));
    assert(!native_ufs_dpu_map(0, pages.data(), capacity + 1));
    assert(!native_ufs_dpu_map(0, nullptr, 1));
    assert(!bank.held && !cleans && !flushes && table == expected);
    map(0, 0);
}
