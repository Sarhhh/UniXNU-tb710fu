/* SPDX-License-Identifier: BSD-2-Clause-Patent
 * TB710FU, one UCSI connector and its two xHCI root ports. */
#pragma once

namespace OtgDetach {

// Only update from a valid GET_CONNECTOR_STATUS. Repeated reports are not
// new detachments. An intervening attach invalidates even a second unplug.
struct Cable {
    bool detached;
    unsigned epoch;

    bool update(bool connected) {
        if (detached == !connected) return false;
        detached = !connected;
        ++epoch;
        return true;
    }

    bool stillOut(unsigned ticket) const { return detached && epoch == ticket; }
};

static bool quiet(uint32_t p1, uint32_t p2, bool unplug) {
    constexpr uint32_t reset = 1u << 4;
    constexpr uint32_t busy = 3u | (1u << 31); // CCS, PED, WPR
    if ((p1 & (busy | reset)) || (p2 & busy)) return false;
    const unsigned state = (p2 >> 5) & 15u;
    // v8/v9 leave PR latched in RxDetect (0x0e0002b0). Do NOT extend
    // that board exception to the empty Polling state observed on v25.15.
    if (state == 5u) return true;
    if (p2 & reset) return false;
    // An explicit DFP handoff also works with the USB2-only controller.
    // An inferred release in Polling requires both ports powered.
    return !unplug || (state == 7u && (p1 & p2 & (1u << 9)));
}

// A 100 ms quiet window at 10 ms spacing. No PORTSC writes. A cable/role
// change or a busy port at commit is independently checked by the caller.
struct Window {
    unsigned samples;
    bool observe(uint32_t p1, uint32_t p2, bool unplug) {
        if (!quiet(p1, p2, unplug)) samples = 0;
        else ++samples;
        return samples >= 11;
    }
};

} // namespace OtgDetach
