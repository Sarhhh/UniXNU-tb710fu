// SPDX-License-Identifier: BSD-2-Clause-Patent
import AppKit
import Carbon
import IOKit.pwr_mgt

// Only the local menu buttons dispatch these actions. They are deliberately
// absent from the widget, distributed notifications and keyboard IPC.
enum OPDPanelPower: CaseIterable, Hashable {
    case lock, sleep, restart, shutdown

    var label: String {
        switch self {
        case .lock: return "锁屏"
        case .sleep: return "睡眠"
        case .restart: return "重启"
        case .shutdown: return "关机"
        }
    }

    var symbol: String {
        switch self {
        case .lock: return "lock.fill"
        case .sleep: return "moon.fill"
        case .restart: return "arrow.clockwise"
        case .shutdown: return "power"
        }
    }

    var hint: String {
        switch self {
        case .lock: return "立即锁定屏幕"
        case .sleep: return "使平板睡眠，按系统设置锁屏"
        case .restart, .shutdown: return "显示 macOS \(label)确认窗口"
        }
    }

    // Send only the two Show…Dialog events. Never send a direct power
    // command, even when the event manager refuses the request.
    func confirmationEvent() -> NSAppleEventDescriptor? {
        let id: AEEventID
        switch self {
        case .restart: id = AEEventID(kAEShowRestartDialog)
        case .shutdown: id = AEEventID(kAEShowShutdownDialog)
        case .lock, .sleep: return nil
        }
        var system = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(kSystemProcess))
        let target = withUnsafeBytes(of: &system) {
            NSAppleEventDescriptor(descriptorType: DescType(typeProcessSerialNumber),
                                   bytes: $0.baseAddress, length: $0.count)
        }
        guard let target else { return nil }
        return NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: id,
                                      targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                      transactionID: AETransactionID(kAnyTransactionID))
    }

    @MainActor func showSystemDialog() {
        guard let event = confirmationEvent() else { return }
        do {
            _ = try event.sendEvent(options: [.noReply, .canInteract], timeout: 5)
        } catch {
            NSLog("OPD power dialog error=%ld", (error as NSError).code)
            let alert = NSAlert()
            alert.messageText = "无法打开\(label)确认窗口"
            alert.informativeText = "请从苹果菜单选择「\(label)」。"
            alert.runModal()
        }
    }

    // The active user can request normal system sleep without launching a
    // privileged helper. Success means accepted, not that the board parked.
    static func requestSleep() -> Bool {
        let link = IOPMFindPowerManagement(kIOMainPortDefault)
        guard link != IO_OBJECT_NULL else {
            NSLog("OPD panel sleep connection unavailable")
            return false
        }
        defer { IOServiceClose(link) }
        let result = IOPMSleepSystem(link)
        NSLog("OPD panel sleep request result=%d", result)
        return result == kIOReturnSuccess
    }
}
