// SPDX-License-Identifier: BSD-2-Clause-Patent
#ifndef TB710FU_GOP_PANEL_POWER_H
#define TB710FU_GOP_PANEL_POWER_H

// All operations are serialized with the refresh-rate path by the DSI lock.
// A timeout may follow a successful transfer. Always send Display On after
// attempting Display Off and only commit a resume after acknowledgement.
struct Tb710fuPanelPower {
    bool sleeping;
    bool pendingOn;

    bool canSwitch() const { return !sleeping && !pendingOn; }
    bool needsWakeRetry() const { return !sleeping && pendingOn; }

    template <typename Send, typename Quiet>
    unsigned suspend(Send send, Quiet quiet) {
        if (sleeping) return 0u;
        sleeping = pendingOn = true;
        quiet(true);
        return send(0x28u);
    }

    template <typename Send, typename Quiet, typename Start>
    unsigned resume(Send send, Quiet quiet, Start start) {
        if (!pendingOn) return 0u;
        // The DSI sender bounds its own retries. If the timing engines
        // needed Display On to start, verify them once more afterwards.
        if (!sleeping) quiet(true);
        bool running = start();
        const unsigned rc = send(0x29u);
        if (!running && rc == 1u) running = start();
        pendingOn = !running || rc != 1u;
        sleeping = false;
        quiet(false);
        return rc;
    }
};

#endif
