// SPDX-License-Identifier: BSD-2-Clause-Patent
// Exercise the shipping controller and SwiftUI hierarchy on an unshown window.
// Do not start the HID bridge, take focus or submit any settings.
import AppKit
import Carbon
import Combine
import SwiftUI

// Fake only the device boundary. Run the shipping lifecycle against lock,
// wake, temporary device loss, permission and settings changes with no HID IO.
@MainActor
private final class PenSessionFixture: TBPenDriver {
    var changed: (() -> Void)?
    var running = false, trusted = true, desktopReady = true, restorePending = false, hasCompanion = false
    var statusText = "笔压与双击已生效", metricText = "落笔 10 次 · 压力峰值 100.0% · 补双击 3 次 · 分开 2 次"
    var starts = 0, stops = 0, updates = 0, clicks = false, strict = false
    func requestPermission() { preconditionFailure("unexpected permission prompt") }
    func begin(clicks: Bool, strict: Bool) -> Bool {
        precondition(!running && trusted && desktopReady && !hasCompanion && !restorePending)
        starts += 1
        running = true
        configure(clicks: clicks, strict: strict)
        return true
    }
    func configure(clicks: Bool, strict: Bool) {
        precondition(running && (clicks || !strict))
        self.clicks = clicks
        self.strict = strict
        updates += 1
        changed?()
    }
    func stop() {
        guard running else { return }
        stops += 1
        running = false
        changed?()
    }
    func pause() { stop() }
    func showPaper() -> Bool { running }
}

@main
struct ControlWindowHost {
    @MainActor private static func checkSecureWatch() {
        let watch = OPDSecureInputWatch()
        var calls = 0
        @MainActor func apply(_ locked: Bool, deferred: Bool = false, started: Bool = true) {
            watch.reconcile(started: started, locked: locked, deferredUnlock: deferred) { calls += 1 }
        }
        apply(false)
        let first = watch.timer!
        first.fire()
        apply(false)
        precondition(watch.timer === first && calls == 1)
        apply(true)
        apply(true)
        precondition(!first.isValid && watch.timer == nil)
        apply(true, deferred: true)
        let retry = watch.timer!
        retry.fire()
        precondition(calls == 2)
        apply(true) // A late lock supersedes the early unlock.
        precondition(!retry.isValid && watch.timer == nil)
        apply(true, deferred: true)
        let confirmed = watch.timer!
        apply(false)
        precondition(watch.timer === confirmed && confirmed.isValid)
        apply(false, started: false)
        apply(true, deferred: true, started: false)
        precondition(!confirmed.isValid && watch.timer == nil)
        print("PASS secure watch: lock, deferred unlock, duplicate edges and stop")
    }

    @MainActor private static func checkAudio(_ telemetry: OPDTelemetryStore,
                                              _ controller: OPDMainWindowController,
                                              _ window: NSWindow) {
        var reads = 0, entries = 0
        let polling = TBOutputRefresh(onForeground: { entries += 1 }) { reads += 1 }
        telemetry.audioOutput.polling = polling // Count requests without calling CoreAudio.
        @MainActor func checkRead(_ expected: Int) {
            let end = Date().addingTimeInterval(0.8)
            while reads < expected && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            precondition(reads == expected && entries == expected, "missing or duplicate foreground refresh")
        }
        let key = Notification(name: NSWindow.didBecomeKeyNotification, object: window)
        controller.windowDidBecomeKey(key)
        polling.appActive = true
        telemetry.setMainWindowSection(.audio)
        telemetry.setMainWindowCovered(false)
        precondition(polling.task == nil) // Retained but hidden.
        telemetry.setMainWindowVisible(true)
        let active = polling.task!
        telemetry.reconcilePolling()
        checkRead(1)
        precondition(!active.isCancelled)
        telemetry.setMainWindowCovered(true)
        precondition(active.isCancelled && polling.task == nil)
        telemetry.setDesktopPaused("lock", true)
        telemetry.setMainWindowCovered(false)
        polling.systemSleeping = true
        telemetry.setDesktopPaused("lock", false)
        precondition(polling.task == nil)
        polling.systemSleeping = false
        checkRead(2)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        precondition(polling.task == nil)
        polling.appActive = false
        controller.windowDidBecomeKey(key)
        precondition(polling.task == nil)
        polling.appActive = true
        let queued = polling.task!
        telemetry.setMainWindowSection(.touch) // Same telemetry mode, no audio page.
        precondition(queued.isCancelled && polling.task == nil)
        telemetry.setMainWindowSection(.audio)
        checkRead(3)
        telemetry.setMainWindowVisible(false)
        precondition(polling.task == nil)
        print("PASS audio page: foreground refresh, cover, lock, sleep, focus, page change and close")
    }

    @MainActor private static func checkPen() {
        let io = PenSessionFixture()
        let model = TBPenAssistModel(driver: io, defaults: nil)
        model.refresh()
        precondition(io.starts == 0)
        io.trusted = false
        model.follow(pen: true, paused: false)
        precondition(!io.running && !model.allowed)
        io.trusted = true
        io.hasCompanion = true
        model.refresh()
        precondition(!io.running && model.companion)
        io.hasCompanion = false
        io.desktopReady = false
        model.refresh()
        precondition(!io.running)
        io.desktopReady = true
        model.refresh()
        model.refresh()
        precondition(io.starts == 1 && io.clicks && io.strict)
        model.split = false
        precondition(!io.strict && io.clicks)
        model.clicks = false
        model.split = true
        precondition(!io.clicks && !io.strict && io.starts == 1 && io.stops == 0)
        model.clicks = true
        precondition(io.clicks && io.strict)
        model.follow(pen: true, paused: true)
        model.refresh()
        precondition(!io.running && io.stops == 1)
        model.follow(pen: true, paused: false)
        precondition(io.running && io.starts == 2)
        io.stop()
        model.refresh()
        precondition(io.running && io.starts == 3)
        io.trusted = false
        model.refresh()
        precondition(!io.running && io.stops == 3)
        model.follow(pen: false, paused: false)
        io.trusted = true
        model.refresh()
        precondition(!io.running && io.starts == 3)

        model.follow(pen: true, paused: false)
        precondition(io.running && io.starts == 4)
        io.stop() // Driver saw WillSleep first. Its completion scheduled retry.
        model.systemSleepChanged(true)
        model.systemSleepChanged(true)
        io.changed?()
        model.follow(pen: true, paused: false) // A late activation cannot undo sleep.
        model.refresh()
        precondition(!io.running && io.starts == 4)
        model.follow(pen: true, paused: true)
        model.systemSleepChanged(false) // System awake, display still dark.
        precondition(!io.running && io.starts == 4)
        model.follow(pen: true, paused: false)
        model.systemSleepChanged(false)
        precondition(io.running && io.starts == 5 && io.clicks && io.strict)
        model.systemSleepChanged(true) // Power observer arrived before the driver.
        precondition(!io.running)
        model.follow(pen: false, paused: false)
        model.systemSleepChanged(false)
        precondition(!io.running && io.starts == 5)
        print("PASS pen sleep: independent desktop and system pauses, late retry, wake and disabled pen")
        print("PASS OPD pen: signed-in switch, authorization, companion exclusion, pause, recovery and live options")
    }

    @MainActor private static func checkPanel(_ store: TouchControlStore, _ telemetry: OPDTelemetryStore) {
        store.onLockScreen = { preconditionFailure("layout invoked a lock action") }
        store.onPowerAction = { _ in preconditionFailure("layout invoked a power action") }
        precondition(OPDPanelPower.allCases.map(\.label) == ["锁屏", "睡眠", "重启", "关机"])
        for action in OPDPanelPower.allCases {
            precondition(NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) != nil)
            let event = action.confirmationEvent() // Construct only. Never send a power event in tests.
            if action == .restart || action == .shutdown {
                precondition(event?.eventClass == AEEventClass(kCoreEventClass))
                precondition(event?.eventID == (action == .restart ? 0x72727374 : 0x7273646e))
                let address = event?.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr))
                precondition(address?.descriptorType == DescType(typeProcessSerialNumber))
            } else {
                precondition(event == nil)
            }
        }
        // Deterministic preview only. Do not call any of the device setters.
        let saved = (telemetry.alsEnable, store.autoRotateEnable, store.rotationLocked,
                     telemetry.torch, telemetry.doubleTap, telemetry.pen, telemetry.hallEnable)
        defer {
            (telemetry.alsEnable, store.autoRotateEnable, store.rotationLocked,
             telemetry.torch, telemetry.doubleTap, telemetry.pen, telemetry.hallEnable) = saved
        }
        telemetry.alsEnable = true
        store.autoRotateEnable = true
        store.rotationLocked = false
        telemetry.torch = false
        telemetry.doubleTap = false
        telemetry.pen = true
        telemetry.hallEnable = true
        var count = 0
        for mode in 0...3 {
            let sample = OPDCoreTelemetrySample()
            sample.kernelAvailable = mode != 0
            sample.tbPower = mode >= 2
            sample.dpuRefreshHz = 120
            sample.tbModeText = "均衡模式"
            sample.batValid = true
            sample.socPct = 78
            sample.dischg = mode != 3
            sample.batteryPowerValid = true
            sample.powerMw = mode == 3 ? 11800 : -4200
            sample.vbatMv = 4100
            sample.ibatMa = mode == 3 ? 2878 : -1024
            sample.tbBatTempValid = true
            sample.batTempC = 31.5
            sample.cpuTotalUsage = 0.18
            sample.gpuUp = true
            sample.gpuBusyPct = 12
            sample.wifiRxBps = 265000
            sample.wifiTxBps = 42000
            sample.usbOnline = mode == 3
            sample.usbInputPowerValid = mode == 3
            sample.batteryCharging = mode == 3
            sample.tbUsbType = "USB PD"
            sample.vbusMv = 9000
            sample.ibusMa = 1980
            sample.tbContractValid = mode == 3
            sample.tbRequestMv = 9000
            sample.tbRequestMa = 3000
            sample.tbRequestMw = 27000
            telemetry.sample = sample
            var menu = OPDPopoverView(store: store, telemetry: telemetry, onDismiss: {},
                                      onOpenMainWindow: { _ in })
            let row = NSHostingView(rootView: menu.healthAndEntryRow.fixedSize()).fittingSize
            let power = NSHostingView(rootView: menu.powerActions.frame(width: 440)).fittingSize
            let tiles = NSHostingView(rootView: menu.boardControls.frame(width: 440)).fittingSize
            let size = NSHostingView(rootView: menu).fittingSize
            print("panel mode=\(mode) row=\(row) actions=\(power) tiles=\(tiles) size=\(size)")
            fflush(stdout)
            precondition(size.width == 464 && row.width <= size.width - 24 && row.height == 44)
            precondition(power.height == 48 && tiles.height == 104 && size.height == 472)
            for (width, height) in [(1600, 1000), (1000, 1600), (1024, 640), (960, 600), (430, 350)] {
                let vf = CGRect(x: -width, y: -80, width: width, height: height)
                let frame = OPDPanelLayout.frame(in: vf)
                menu.availableSize = frame.size
                let fit = NSHostingView(rootView: menu).fittingSize
                precondition(vf.contains(frame) && fit == frame.size && fit.height <= CGFloat(height) - 16,
                             "fit \(fit) / \(frame) overflows \(vf)")
                precondition(fit.height >= min(size.height, CGFloat(height) - 16) - 1, "collapsed \(fit) / \(size)")
                if mode >= 2 && (height == 1000 || height == 350) {
                    let name = (mode == 3 ? "plugged" : "battery") + (height == 350 ? "-short" : "")
                    renderPanel(menu, size: frame.size, name: name)
                }
                count += 1
            }
        }
        print("PASS panel: \(count) layouts and two confirmation-only Apple events")
    }

    @MainActor private static func renderPanel(_ menu: OPDPopoverView, size: CGSize, name: String) {
        guard let path = ProcessInfo.processInfo.environment["OPD_PANEL_RENDER_DIR"] else { return }
        // Offscreen NSGlassEffectView snapshots omit the composited layer.
        // Render only this SwiftUI tree, on a synthetic background.
        let backdrop = LinearGradient(colors: [Color(red: 0.25, green: 0.30, blue: 0.35),
                                                Color(red: 0.12, green: 0.13, blue: 0.17)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        let renderer = ImageRenderer(content: menu.background(backdrop))
        renderer.proposedSize = ProposedViewSize(size)
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              png.count > 8000 else { fatalError("missing panel image") }
        precondition(image.width == Int(size.width) && image.height == Int(size.height))
        try! png.write(to: URL(fileURLWithPath: path).appendingPathComponent("panel-\(name).png"))
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        OPDUnlockDaemonClient.verifyIdleObserver()
        checkSecureWatch()
        checkPen()
        let store = TouchControlStore()
        let keyboard = OPDKeyboardController(bridge: store.bridge)
        let telemetry = OPDTelemetryStore()
        let controller = OPDMainWindowController(store: store, kbd: keyboard, telemetry: telemetry) { visible in
            precondition(!visible, "offscreen window became visible")
        }
        store.syncFromBridge()
        var invalidations = 0
        let token = store.objectWillChange.sink { invalidations += 1 }
        for _ in 0..<100 { store.syncFromBridge() }
        precondition(invalidations == 0, "identical samples invalidated the view hierarchy")
        token.cancel()

        let sections = OPDControlCenterSection.allCases
        precondition(sections.contains(.pen) && OPDControlCenterSection(rawValue: "pen")?.title == "手写笔")
        let assist = telemetry.penAssist
        precondition(!assist.session.running && !assist.session.restorePending)
        precondition(!assist.session.showPaper(), "paper must not start a filter on its own")
        let window = controller.prepareWindow(section: .overview)
        let count = sections.count * 16
        var worst = 0.0
        for i in 0..<count {
            autoreleasepool {
                let begin = ProcessInfo.processInfo.systemUptime
                let win = controller.prepareWindow(section: sections[i % sections.count])
                precondition(win === window && !win.isVisible)
                let cycle = i / sections.count
                win.appearance = NSAppearance(named: cycle.isMultiple(of: 2) ? .aqua : .darkAqua)
                win.setContentSize(i.isMultiple(of: 3) || cycle.isMultiple(of: 3)
                    ? NSSize(width: 600, height: 480) : NSSize(width: 920, height: 660))
                guard let view = win.contentView else { fatalError("missing window content") }
                view.needsLayout = true
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.008))
                view.layoutSubtreeIfNeeded()
                precondition(view.bounds.width >= 590 && view.bounds.height >= 440)
                worst = max(worst, ProcessInfo.processInfo.systemUptime - begin)
            }
        }
        precondition(!window.isVisible)
        precondition(telemetry.audioOutput.polling.task == nil)
        precondition(!assist.session.running, "browsing settings must not attach to input")
        checkPanel(store, telemetry)

        checkAudio(telemetry, controller, window)
        // A covered window may retain the independent menu bar / torch timer.
        // Resuming one reason must never override another pause.
        telemetry.setMainWindowSection(.power)
        telemetry.setMainWindowCovered(false)
        telemetry.setMainWindowVisible(true)
        precondition(telemetry.bridge.isPolling)
        telemetry.setMainWindowSection(.pen)
        precondition(telemetry.bridge.isPolling)
        telemetry.setMainWindowCovered(true)
        precondition(telemetry.bridge.isPolling == (telemetry.showMenuBarMetrics || telemetry.torch))
        telemetry.setDesktopPaused("lock", true)
        telemetry.setMainWindowCovered(false)
        precondition(!telemetry.bridge.isPolling)
        telemetry.setDesktopPaused("session", true)
        telemetry.setDesktopPaused("lock", false)
        precondition(!telemetry.bridge.isPolling)
        telemetry.setDesktopPaused("display", true)
        telemetry.setDesktopPaused("session", false)
        precondition(!telemetry.bridge.isPolling)
        telemetry.setDesktopPaused("display", false)
        precondition(telemetry.bridge.isPolling)
        telemetry.setMainWindowVisible(false)
        telemetry.stop()
        precondition(!telemetry.bridge.isPolling)
        print("menu: pause=ok")
        print("control window: sections=\(sections.count) layouts=\(count) unchanged_publishes=\(invalidations) max_ms=\(Int(worst * 1000))")
    }
}
