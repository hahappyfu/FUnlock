import XCTest
import SwiftUI
import AppKit
@testable import FUnlock

@MainActor
final class UATVisualTests: XCTestCase {
    func testCaptureAllScreenshots() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["FUNLOCK_CAPTURE_UAT"] == "1",
            "截图用例仅手动执行：设置 FUNLOCK_CAPTURE_UAT=1 后运行"
        )
        let snapshot = ConfigKeySnapshot(keys: ["enabled", "pauseMode", "pauseUntil", "hasCompletedOnboarding"])
        defer { snapshot.restore() }
        ConfigStore.shared.set(true, forKey: "enabled")
        ConfigStore.shared.set(true, forKey: "hasCompletedOnboarding")
        ConfigStore.shared.defaults.removeObject(forKey: "pauseMode")
        ConfigStore.shared.defaults.removeObject(forKey: "pauseUntil")

        let fun = FUn()
        let manager = FUnManager(fun: fun)
        manager.monitoredDeviceName = "Apple Watch Series 7"

        let outputDir = "/tmp/uat_screenshots"
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

        // 1. Capture MenuBarPopoverView (no signal & dark mode)
        let popoverView = MenuBarPopoverView(manager: manager, fun: fun, onAction: { _ in }, visibility: PopoverVisibilityModel())
            .frame(width: MenuBarPopoverView.preferredWidth)
            .background(Color(nsColor: .windowBackgroundColor))
        saveView(view: popoverView, size: NSSize(width: MenuBarPopoverView.preferredWidth, height: 380), to: "\(outputDir)/00_menubar_popover.png")

        let dark = NSAppearance(named: .darkAqua)
        let darkPopover = MenuBarPopoverView(manager: manager, fun: fun, onAction: { _ in }, visibility: PopoverVisibilityModel())
            .frame(width: MenuBarPopoverView.preferredWidth)
            .background(Color(nsColor: .windowBackgroundColor))
        saveView(view: darkPopover, size: NSSize(width: MenuBarPopoverView.preferredWidth, height: 380),
                 to: "\(outputDir)/06_popover_dark.png", appearance: dark)

        // 2. Capture all 4 tabs of MainWindowView at native window dimensions (no-signal baseline)
        let tabs: [(MenuTab, String)] = [
            (.overview, "01_overview"),
            (.behavior, "02_behavior"),
            (.scenarios, "03_scenarios"),
            (.diagnostics, "04_diagnostics")
        ]

        for (tab, filename) in tabs {
            let mainView = MainWindowView(manager: manager, fun: fun, initialTab: tab)
                .frame(width: 780, height: 620)
            saveView(view: mainView, size: NSSize(width: 780, height: 620), to: "\(outputDir)/\(filename).png")
        }

        let darkOverview = MainWindowView(manager: manager, fun: fun, initialTab: .overview)
            .frame(width: 780, height: 620)
        saveView(view: darkOverview, size: NSSize(width: 780, height: 620),
                 to: "\(outputDir)/05_overview_dark.png", appearance: dark)

        // 3. Connected + active RSSI captures (Light + Dark + Paused)
        let connectedFun = FUn()
        let connectedManager = FUnManager(fun: connectedFun)
        connectedManager.monitoredDeviceName = "Apple Watch Series 7"
        connectedManager.updateConnected(true)
        connectedManager.rssi = -56
        connectedFun.updateSmoothedRSSIForTesting(-56)

        let connectedPopover = MenuBarPopoverView(manager: connectedManager, fun: connectedFun, onAction: { _ in }, visibility: PopoverVisibilityModel())
            .frame(width: MenuBarPopoverView.preferredWidth)
            .background(Color(nsColor: .windowBackgroundColor))
        saveView(view: connectedPopover, size: NSSize(width: MenuBarPopoverView.preferredWidth, height: 380), to: "\(outputDir)/00b_menubar_popover_connected.png")

        let connectedOverview = MainWindowView(manager: connectedManager, fun: connectedFun, initialTab: .overview)
            .frame(width: 780, height: 620)
        saveView(view: connectedOverview, size: NSSize(width: 780, height: 620), to: "\(outputDir)/01b_overview_connected.png")

        let darkConnectedOverview = MainWindowView(manager: connectedManager, fun: connectedFun, initialTab: .overview)
            .frame(width: 780, height: 620)
        saveView(view: darkConnectedOverview, size: NSSize(width: 780, height: 620), to: "\(outputDir)/05b_overview_dark_connected.png", appearance: dark)

        connectedManager.pauseTemporarily(.hour)
        let pausedOverview = MainWindowView(manager: connectedManager, fun: connectedFun, initialTab: .overview)
            .frame(width: 780, height: 620)
        saveView(view: pausedOverview, size: NSSize(width: 780, height: 620), to: "\(outputDir)/01c_overview_paused.png")
        connectedManager.resumeFromPause()
    }

    func testMenuBarPopoverWidthConsistentAt304AndPauseChangesHeightOnly() {
        let snapshot = ConfigKeySnapshot(keys: ["enabled", "pauseMode", "pauseUntil"])
        defer { snapshot.restore() }

        ConfigStore.shared.set(true, forKey: "enabled")
        ConfigStore.shared.defaults.removeObject(forKey: "pauseMode")
        ConfigStore.shared.defaults.removeObject(forKey: "pauseUntil")

        let fun = FUn()
        let manager = FUnManager(fun: fun)
        manager.monitoredDeviceName = "Apple Watch Series 7"

        let hosting = NSHostingController(rootView: MenuBarPopoverView(
            manager: manager,
            fun: fun,
            onAction: { _ in },
            visibility: PopoverVisibilityModel()
        ))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 304, height: 380)),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        hosting.view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let initialFit = hosting.view.fittingSize

        let expectedWidth = MenuBarPopoverView.preferredWidth
        XCTAssertEqual(expectedWidth, 304, accuracy: 0.5)
        XCTAssertEqual(initialFit.width, expectedWidth, accuracy: 0.5, "MenuBarPopoverView 固定宽度应为 304 pt")
        let initialTarget = AppDelegate.popoverContentSize(for: initialFit)
        XCTAssertEqual(initialTarget.width, expectedWidth, accuracy: 0.5, "初次显示与 resize 目标宽度必须与视图固定宽度一致为 304 pt")
        XCTAssertEqual(initialTarget.height, initialFit.height > 100 ? initialFit.height : 360, accuracy: 0.5)

        // 瞬时 fittingSize.width 波动不得改写目标宽度，且过小高度保持 360 兜底
        let fallbackTarget = AppDelegate.popoverContentSize(for: NSSize(width: 282, height: 80))
        XCTAssertEqual(fallbackTarget.width, expectedWidth, accuracy: 0.5)
        XCTAssertEqual(fallbackTarget.height, 360, accuracy: 0.5)

        // 暂停态展开横幅：高度增加，宽度保持 304 pt 不变
        manager.pauseTemporarily(.hour)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        hosting.view.layoutSubtreeIfNeeded()
        let pausedFit = hosting.view.fittingSize
        let pausedTarget = AppDelegate.popoverContentSize(for: pausedFit)
        XCTAssertEqual(pausedFit.width, expectedWidth, accuracy: 0.5)
        XCTAssertEqual(pausedTarget.width, expectedWidth, accuracy: 0.5)
        XCTAssertGreaterThan(pausedFit.height, initialFit.height, "临时暂停横幅出现后高度应增加")
        XCTAssertEqual(pausedTarget.height, pausedFit.height, accuracy: 0.5)

        // 恢复后高度回落，宽度仍保持 304 pt
        manager.resumeFromPause()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        hosting.view.layoutSubtreeIfNeeded()
        let resumedFit = hosting.view.fittingSize
        let resumedTarget = AppDelegate.popoverContentSize(for: resumedFit)
        XCTAssertEqual(resumedFit.width, expectedWidth, accuracy: 0.5)
        XCTAssertEqual(resumedTarget.width, expectedWidth, accuracy: 0.5)
        XCTAssertLessThan(resumedFit.height, pausedFit.height, "恢复暂停后高度应收回")
    }

    private func saveView<V: View>(view: V, size: NSSize, to path: String,
                                   appearance: NSAppearance? = nil) {
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentViewController = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.view.frame = NSRect(origin: .zero, size: size)
        hosting.view.layoutSubtreeIfNeeded()

        // Allow SwiftUI layout pass to settle
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))

        let targetView = hosting.view
        guard let rep = targetView.bitmapImageRepForCachingDisplay(in: targetView.bounds) else {
            XCTFail("bitmap rep unavailable for \(path)")
            window.orderOut(nil)
            return
        }
        targetView.cacheDisplay(in: targetView.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            XCTFail("PNG encoding failed for \(path)")
            window.orderOut(nil)
            return
        }
        XCTAssertFalse(png.isEmpty, "\(path) 渲染结果不得为空")
        do {
            try png.write(to: URL(fileURLWithPath: path))
            let written = try Data(contentsOf: URL(fileURLWithPath: path))
            XCTAssertFalse(written.isEmpty, "\(path) 落盘文件不得为空")
            print("[UAT] Successfully wrote: \(path) (\(written.count) bytes)")
        } catch {
            XCTFail("Failed to write \(path): \(error)")
        }
        window.orderOut(nil)
    }
}
