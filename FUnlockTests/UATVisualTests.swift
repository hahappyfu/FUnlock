import XCTest
import SwiftUI
import AppKit
@testable import FUnlock

@MainActor
final class UATVisualTests: XCTestCase {
    func testCaptureAllScreenshots() throws {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        manager.monitoredDeviceName = "Apple Watch Series 7"

        let outputDir = "/tmp/uat_screenshots"
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

        // 1. Capture MenuBarPopoverView
        let popoverView = MenuBarPopoverView(manager: manager, fun: fun, onAction: { _ in })
            .frame(width: MenuBarPopoverView.preferredWidth)
        saveView(view: popoverView, size: NSSize(width: MenuBarPopoverView.preferredWidth, height: 380), to: "\(outputDir)/00_menubar_popover.png")

        // 2. Capture all 4 tabs of MainWindowView
        let tabs: [(MenuTab, String)] = [
            (.overview, "01_overview"),
            (.behavior, "02_behavior"),
            (.scenarios, "03_scenarios"),
            (.diagnostics, "04_diagnostics")
        ]

        for (tab, filename) in tabs {
            let mainView = MainWindowView(manager: manager, fun: fun, initialTab: tab)
                .frame(width: 660, height: 580)
            saveView(view: mainView, size: NSSize(width: 660, height: 580), to: "\(outputDir)/\(filename).png")
        }

        // 3. Dark mode spot checks（Light + Dark 双态实测）
        let dark = NSAppearance(named: .darkAqua)
        let darkOverview = MainWindowView(manager: manager, fun: fun, initialTab: .overview)
            .frame(width: 660, height: 580)
        saveView(view: darkOverview, size: NSSize(width: 660, height: 580),
                 to: "\(outputDir)/05_overview_dark.png", appearance: dark)

        let darkPopover = MenuBarPopoverView(manager: manager, fun: fun, onAction: { _ in })
            .frame(width: MenuBarPopoverView.preferredWidth)
        saveView(view: darkPopover, size: NSSize(width: MenuBarPopoverView.preferredWidth, height: 380),
                 to: "\(outputDir)/06_popover_dark.png", appearance: dark)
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
            onAction: { _ in }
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
        if let rep = targetView.bitmapImageRepForCachingDisplay(in: targetView.bounds) {
            targetView.cacheDisplay(in: targetView.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
                print("[UAT] Successfully wrote: \(path)")
            }
        }
        window.orderOut(nil)
    }
}
