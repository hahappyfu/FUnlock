// PrecisionThemeTests.swift
// 语义契约测试：无论视觉如何迁移，状态映射必须保持稳定。
// 原硬编码 hex / spacing / radius 断言已随主题原生化移除。

import XCTest
@testable import FUnlock

final class PrecisionThemeTests: XCTestCase {

    // MARK: - StatusPresentation.resolve（6 种组合）

    func testUnlockedResolvesToSafe() {
        let p = StatusPresentation.resolve(screen: .unlocked, connected: true, hasDevice: true)
        XCTAssertEqual(p.tone, .safe)
        XCTAssertEqual(p.titleKey, "mb_unlocked")
        XCTAssertEqual(p.icon, "lock.open.fill")
        XCTAssertNil(p.detailKey)
    }

    func testLockedConnectedResolvesToAmber() {
        let p = StatusPresentation.resolve(screen: .locked(reason: .manual), connected: true, hasDevice: true)
        XCTAssertEqual(p.tone, .amber)
        XCTAssertEqual(p.titleKey, "mb_locked")
        XCTAssertEqual(p.icon, "lock.fill")
    }

    func testLockedDisconnectedResolvesToDanger() {
        let p = StatusPresentation.resolve(screen: .locked(reason: .lost), connected: false, hasDevice: true)
        XCTAssertEqual(p.tone, .danger)
        XCTAssertEqual(p.titleKey, "mb_disconnected")
    }

    func testScreensaverIsStandbyNeutral() {
        let p = StatusPresentation.resolve(screen: .screensaver, connected: true, hasDevice: true)
        XCTAssertEqual(p.tone, .neutral)
        XCTAssertEqual(p.titleKey, "status_standby")
        XCTAssertEqual(p.detailKey, "status_screensaver")
        XCTAssertEqual(p.icon, "moon.zzz.fill")
    }

    func testDisplaySleepingIsStandbyNeutral() {
        let p = StatusPresentation.resolve(screen: .displaySleeping, connected: true, hasDevice: true)
        XCTAssertEqual(p.tone, .neutral)
        XCTAssertEqual(p.titleKey, "status_standby")
        XCTAssertEqual(p.detailKey, "status_display_sleeping")
        XCTAssertEqual(p.icon, "moon.zzz.fill")
    }

    func testNoDeviceIsNeutral() {
        let p = StatusPresentation.resolve(screen: .unlocked, connected: false, hasDevice: false)
        XCTAssertEqual(p.tone, .neutral)
        XCTAssertEqual(p.titleKey, "no_device")
    }

    func testStandbyParityBetweenScreensaverAndDisplaySleeping() {
        let a = StatusPresentation.resolve(screen: .screensaver, connected: true, hasDevice: true)
        let b = StatusPresentation.resolve(screen: .displaySleeping, connected: true, hasDevice: true)
        XCTAssertEqual(a.tone, b.tone, "屏保与息屏必须同色，不得一个灰一个橙")
        XCTAssertEqual(a.icon, b.icon)
        XCTAssertEqual(a.titleKey, b.titleKey)
        XCTAssertNotEqual(a.detailKey, b.detailKey, "详情文案仍应能区分两种待机原因")
    }
}