// SPDX-License-Identifier: BSD-2-Clause-Patent
#include "../package/Tb710fuInput/Tb710fuStandby.h"
#include "../package/GopPanelPower.h"
#include <cassert>
#include <cstdio>

static void panelPower()
{
    Tb710fuPanelPower panel{};
    bool masked = false;
    unsigned off = 0, on = 0, starts = 0;
    auto mask = [&](bool quiet) { assert(masked != quiet); masked = quiet; };
    auto start = [&] { assert(masked && !panel.canSwitch()); ++starts; return true; };
    auto send = [&](unsigned cmd) {
        assert(masked && !panel.canSwitch());
        if (cmd == 0x28) {
            ++off;
            return 5u; // Display Off might have latched despite a timeout.
        }
        assert(cmd == 0x29);
        return ++on < 2 ? 5u : 1u;
    };
    assert(panel.canSwitch() && panel.resume(send, mask, start) == 0 && !starts);
    assert(panel.suspend(send, mask) == 5 && masked && !panel.canSwitch());
    assert(panel.suspend(send, mask) == 0 && off == 1 && !panel.needsWakeRetry());
    assert(panel.resume(send, mask, start) == 5 && on == 1 && !masked && !panel.canSwitch());
    assert(panel.needsWakeRetry());
    assert(panel.resume(send, mask, start) == 1 && on == 2 && !masked && panel.canSwitch());
    assert(panel.resume(send, mask, start) == 0 && on == 2 && !masked && starts == 2);
    auto ok = [](unsigned) { return 1u; };
    assert(panel.suspend(ok, mask) == 1 && !panel.canSwitch());
    assert(panel.resume(ok, mask, [] { return false; }) == 1 && panel.needsWakeRetry());
    assert(!panel.canSwitch() && !masked);
    assert(panel.suspend(ok, mask) == 1 && !panel.needsWakeRetry());
    starts = 0;
    assert(panel.resume(ok, mask, [&] { return ++starts == 2; }) == 1);
    assert(panel.canSwitch() && !masked && starts == 2);
}

int main()
{
    Tb710fuTouchResume touch{};
    touch.park(false);
    const auto entered = touch.ticket();
    touch.park(true);
    const auto restored = touch.ticket();
    assert(!touch.ready(entered) && touch.ready(restored));
    const auto settling = touch.ticket();
    assert(!touch.ready(restored) && !touch.ready(settling));
    touch.park(false);
    assert(touch.ready(touch.ticket()) && !touch.consume(settling));
    assert(touch.consume(touch.ticket()) && !touch.consume(touch.ticket()));
    Tb710fuWakeCycle cycle{};
    assert(!cycle.restored(9));
    cycle.begin(9);
    cycle.begin(9);
    assert(!cycle.restored(9));
    assert(cycle.restored(10)); // actual restore, both power-on messages
    assert(cycle.restored(10));
    cycle.finish();
    cycle.begin(10);
    assert(!cycle.restored(10)); // automatic return from dark, previous PON is stale
    cycle.finish();
    assert(!cycle.restored(11)); // WillNotSleep or duplicate HasPoweredOn
    cycle.begin(UINT32_MAX);
    assert(cycle.restored(0));
    panelPower();
    Tb710fuWakeFilter key{};
    for (int n = 0; n != 50; ++n) assert(!key.sample(true, true));
    assert(!key.sample(false, false));
    assert(!key.sample(true, true));
    assert(!key.sample(true, false));
    assert(!key.sample(true, true));
    assert(!key.sample(false, true));
    assert(!key.sample(true, true));
    assert(!key.sample(true, false));
    assert(!key.sample(true, true));
    assert(key.sample(true, true));
    key = {};
    assert(!key.sample(true, true));
    assert(!key.sample(true, true));
    std::puts("PASS standby PON, debounce, bus errors and dual-DSI sleep recovery");
}
