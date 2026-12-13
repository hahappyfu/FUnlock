import XCTest
import SQLite3
@testable import FUnlock

// MARK: - FUnManager 状态机集成测试

/// 验证 FUnManager 与状态机的集成：属性存在性、系统就绪检查、onUnlock 重置
@MainActor
class FUnManagerStateMachineIntegrationTests: XCTestCase {

    func testFUnManagerHasStateMachineProperty() {
        let manager = FUnManager(fun: FUn())
        XCTAssertNotNil(manager.stateMachine, "FUnManager 应有 stateMachine 属性")
    }

    func testOnUnlockResetsStateMachineToActive() {
        let manager = FUnManager(fun: FUn())
        // 模拟失败触发降级
        manager.stateMachine.handleUnlockFailure()
        manager.stateMachine.handleUnlockFailure()
        manager.stateMachine.handleUnlockFailure()
        XCTAssertEqual(manager.stateMachine.currentState, .degraded, "3 次失败后应为 degraded")

        // 用户手动解锁 → resetToActive
        manager.onUnlock()
        // onUnlock 内部通过 Task 调用 resetToActive，需要短暂等待
        let expectation = XCTestExpectation(description: "state machine reset")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            XCTAssertEqual(manager.stateMachine.currentState, .active,
                           "onUnlock 后状态机应重置为 active")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 1.0)
    }
}

// MARK: - 方案 A/C：解锁/锁屏效率优化测试

class LockUnlockEfficiencyTests: XCTestCase {

    // MARK: 方案 A：接近窗口判定（isNearThreshold）

    func testNearThreshold_windowEntry() {
        // threshold = -60，窗口 15dBm：[-75, -60) 内视为接近
        XCTAssertTrue(FUn.isNearThreshold(-61, threshold: -60))
        XCTAssertTrue(FUn.isNearThreshold(-74.9, threshold: -60))
        XCTAssertFalse(FUn.isNearThreshold(-75.1, threshold: -60))
        XCTAssertFalse(FUn.isNearThreshold(-60, threshold: -60), "已达阈值不算接近窗口")
        XCTAssertFalse(FUn.isNearThreshold(-59, threshold: -60), "已越过阈值不算接近窗口")
    }

    func testNearThreshold_windowEdge() {
        XCTAssertTrue(FUn.isNearThreshold(-75, threshold: -60), "窗口下边界含等号")
        XCTAssertTrue(FUn.isNearThreshold(-60.0001, threshold: -60))
    }

    func testNearThreshold_differentThresholds() {
        // lockRSSI = -80 时窗口为 [-95, -80)
        XCTAssertTrue(FUn.isNearThreshold(-85, threshold: -80))
        XCTAssertFalse(FUn.isNearThreshold(-96, threshold: -80))
        XCTAssertFalse(FUn.isNearThreshold(-80, threshold: -80))
    }

    func testIsNearThresholdUsesStairWindow() {
        // 接近窗口 = [stair - 15, stair)，与轮询加速触发一致
        XCTAssertTrue(FUn.isNearThreshold(-71.0, threshold: -70.0),
                      "-71 落在 [stair-15, stair) 窗口内")
        XCTAssertTrue(FUn.isNearThreshold(-84.9, threshold: -70.0),
                      "窗口下界含 -84.9")
        XCTAssertFalse(FUn.isNearThreshold(-70.0, threshold: -70.0),
                       "达到阈值本身不算接近窗口")
        XCTAssertFalse(FUn.isNearThreshold(-85.1, threshold: -70.0),
                       "窗口外（-85.1，下界 -85 含等号）不算接近")
    }

    // MARK: 方案 C：锁屏超时随斜率自适应（lockTimeout）

    func testLockTimeout_steepSlopeUsesFastTimeout() {
        XCTAssertEqual(FUn.lockTimeout(slope: -20), fastLockTimeout)
        XCTAssertEqual(FUn.lockTimeout(slope: -8.0), fastLockTimeout, "边界值 -8 归入快速档")
        XCTAssertEqual(FUn.lockTimeout(slope: -50), fastLockTimeout)
    }

    func testLockTimeout_mildSlopeUsesBase() {
        XCTAssertEqual(FUn.lockTimeout(slope: 0), 5.0)
        XCTAssertEqual(FUn.lockTimeout(slope: -1.0), 5.0, "边界值 -1 归入缓降档")
        XCTAssertEqual(FUn.lockTimeout(slope: 10), 5.0, "上升斜率按缓降处理")
    }

    func testLockTimeout_linearInterpolation() {
        // 修复 P0-6 插值方向：t 以快速档边界为 0（slope=-8）、缓降边界为 1（slope=-1），
        // -1 ~ -8 线性映射 5s ~ 2.5s，中点 -4.5 应为 3.75
        let mid = FUn.lockTimeout(slope: -4.5)
        XCTAssertEqual(mid, 3.75, accuracy: 0.001)
        // -2.5 处 t = (slope + 8) / 7 = 5.5/7 → fastLockTimeout + 2.5 * 5.5/7 ≈ 4.464
        // （旧实现 t = (-slope - 1) / 7 方向反了：陡降拿长超时、缓降拿短超时）
        let low = FUn.lockTimeout(slope: -2.5)
        let expected = fastLockTimeout + (5.0 - fastLockTimeout) * (5.5 / 7.0)
        XCTAssertEqual(low, expected, accuracy: 0.001)
    }

    func testLockTimeout_customBase() {
        XCTAssertEqual(FUn.lockTimeout(slope: -20, base: 8.0), fastLockTimeout)
        XCTAssertEqual(FUn.lockTimeout(slope: 0, base: 8.0), 8.0)
    }
}

/// 所测静态方法（signalBars / signalLevel / signalText）为 MainActor 隔离，整个测试类需主线程隔离
@MainActor
final class MenuBarPopoverViewTests: XCTestCase {
    func testSignalBars_bounds() {
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -95), 1)
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -100), 1)
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -91), 1)
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -82), 1, "边界 -82 归入 1 格档")
    }

    func testSignalBars_steps() {
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -81), 2)
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -75), 2, "边界 -75 归入较弱档")
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -68), 3)
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -67), 3, "边界 -67 归入 3 格档")
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -66), 4)
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -60), 4, "边界 -60 归入良好档")
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -55), 5)
    }

    func testSignalBars_strongSignalMax() {
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -30), 5)
        XCTAssertEqual(MenuBarPopoverView.signalBars(for: -59), 5, "-59 高于 -60 满格")
    }

    func testSignalLevel_buckets() {
        XCTAssertEqual(MenuBarPopoverView.signalLevel(for: -45), .excellent)
        XCTAssertEqual(MenuBarPopoverView.signalLevel(for: -60), .good)
        XCTAssertEqual(MenuBarPopoverView.signalLevel(for: -74), .good)
        XCTAssertEqual(MenuBarPopoverView.signalLevel(for: -75), .weak, "边界 -75 归入较弱档")
        XCTAssertEqual(MenuBarPopoverView.signalLevel(for: -90), .weak)
    }

    // MARK: - 信号丢失显示（与总览「无信号」判据一致：manager.rssi == nil）

    func testSignalTextWhenLostShowsDash() {
        let s = MenuBarPopoverView.signalText(effectiveRSSI: -75, hasSignal: false)
        XCTAssertEqual(s, "-- dBm", "失联后不得显示冻结的旧信号值 -75")
    }

    func testSignalTextFloorShowsDash() {
        XCTAssertEqual(MenuBarPopoverView.signalText(effectiveRSSI: -100, hasSignal: true), "-- dBm")
    }

    func testSignalTextValidShowsValue() {
        XCTAssertEqual(MenuBarPopoverView.signalText(effectiveRSSI: -75, hasSignal: true), "-75 dBm")
    }
}

// MARK: - StatsCalculator 统计口径

class StatsCalculatorTests: XCTestCase {

    // 固定时区 + 固定时刻构造全部事件与 now：消除午夜翻日 / DST 边界翻动。
    // 生产签名 todayUnlocks(_:now:calendar:) 已支持注入，无需改源码。
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func event(_ cat: DecisionCategory, _ out: DecisionOutcome, dayOffset: Int = 0) -> DecisionEvent {
        DecisionEvent(
            timestamp: calendar.date(byAdding: .day, value: dayOffset, to: now)!,
            category: cat, outcome: out, reason: nil,
            rssi: nil, device: nil, screen: nil, detail: "")
    }

    func testTodayUnlocksCountsOnlySuccess() {
        let events = [event(.unlock, .success), event(.unlock, .skipped),
                      event(.unlock, .failed), event(.lock, .success)]
        XCTAssertEqual(StatsCalculator.todayUnlocks(events, now: now, calendar: calendar), 1,
                       "今日解锁只计解锁成功")
    }

    func testTodayLocksCountsOnlySuccess() {
        let events = [event(.lock, .success), event(.lock, .skipped), event(.unlock, .success)]
        XCTAssertEqual(StatsCalculator.todayLocks(events, now: now, calendar: calendar), 1,
                       "今日锁定只计锁定成功")
    }

    func testYesterdayEventsNotCounted() {
        let events = [event(.unlock, .success, dayOffset: -1), event(.lock, .success, dayOffset: -1)]
        XCTAssertEqual(StatsCalculator.todayUnlocks(events, now: now, calendar: calendar), 0,
                       "昨日解锁不计入今日")
        XCTAssertEqual(StatsCalculator.todayLocks(events, now: now, calendar: calendar), 0,
                       "昨日锁定不计入今日")
    }

    func testThisWeekUnlocksCountsSuccess() {
        let events = [event(.unlock, .success), event(.unlock, .skipped), event(.unlock, .failed)]
        XCTAssertEqual(StatsCalculator.thisWeekUnlocks(events, now: now, calendar: calendar), 1,
                       "本周解锁只计成功")
    }

    func testEstimatedSavedSecondsUsesFixedFiveSecondCaliber() {
        XCTAssertEqual(StatsCalculator.secondsSavedPerUnlock, 5)
        XCTAssertEqual(StatsCalculator.estimatedSavedSeconds(unlocks: 0), 0)
        XCTAssertEqual(StatsCalculator.estimatedSavedSeconds(unlocks: 3), 15)
        XCTAssertEqual(StatsCalculator.estimatedSavedSeconds(unlocks: -4), 0,
                       "负值按 0 计，不得产生负收益")
    }
}

// MARK: - 配置文件导入导出

@MainActor
class ProfileImportExportTests: XCTestCase {
    private var manager: ProfileManager!

    override func setUp() async throws {
        try await super.setUp()
        // 快照生产域 profiles/activeProfileID 原值并注册恢复（ProfileManager 硬编码读写
        // ConfigStore.shared），再清空保证测试从空档位出发；此前 tearDown 直接 removeObject
        // 会永久抹掉用户真实档位数据
        let snapshot = ConfigKeySnapshot(keys: ["profiles", "activeProfileID"])
        addTeardownBlock { snapshot.restore() }
        ConfigStore.shared.defaults.removeObject(forKey: "profiles")
        ConfigStore.shared.defaults.removeObject(forKey: "activeProfileID")
        manager = ProfileManager()
    }

    private func profile(_ id: String, _ name: String, lock: Int) -> Profile {
        Profile(id: id, name: name, lockRSSI: lock, unlockRSSI: -60, enabled: true)
    }

    func testExportImportRoundTrip() {
        manager.addProfile(profile("a", "家", lock: -70))
        manager.addProfile(profile("b", "公司", lock: -75))
        guard let json = manager.exportJSON() else {
            return XCTFail("导出应成功")
        }
        ConfigStore.shared.defaults.removeObject(forKey: "profiles")
        ConfigStore.shared.defaults.removeObject(forKey: "activeProfileID")
        let fresh = ProfileManager()
        guard let stats = fresh.importFrom(json: json) else {
            return XCTFail("导入应成功")
        }
        XCTAssertEqual(stats.added, 2, "往返后新增 2 个配置")
        XCTAssertEqual(stats.updated, 0)
        XCTAssertEqual(stats.skipped, 0)
        XCTAssertTrue(fresh.profiles.contains { $0.id == "a" && $0.name == "家" })
        XCTAssertTrue(fresh.profiles.contains { $0.id == "b" && $0.lockRSSI == -75 })
    }

    func testImportOverwritesSameID() {
        manager.addProfile(profile("a", "家", lock: -70))
        let json = "[{\"id\":\"a\",\"name\":\"家新版\",\"lockRSSI\":-65,\"unlockRSSI\":-60,\"enabled\":true}]"
        guard let stats = manager.importFrom(json: json) else {
            return XCTFail("导入应成功")
        }
        XCTAssertEqual(stats.updated, 1, "同 id 应覆盖")
        XCTAssertEqual(manager.profiles.first { $0.id == "a" }?.lockRSSI, -65)
        XCTAssertEqual(manager.profiles.first { $0.id == "a" }?.name, "家新版")
    }

    func testImportSkipsDefault() {
        let json = "[{\"id\":\"default\",\"name\":\"恶意默认\",\"lockRSSI\":-30,\"unlockRSSI\":-20,\"enabled\":true}]"
        guard let stats = manager.importFrom(json: json) else {
            return XCTFail("导入应成功")
        }
        XCTAssertEqual(stats.skipped, 1, "default 应被跳过保护")
        XCTAssertEqual(manager.profiles.first { $0.id == "default" }?.name, Profile.default.name, "内置默认不得被覆盖")
    }

    func testImportAppendsNew() {
        manager.addProfile(profile("a", "家", lock: -70))
        let json = "[{\"id\":\"a\",\"name\":\"家\",\"lockRSSI\":-70,\"unlockRSSI\":-60,\"enabled\":true},{\"id\":\"c\",\"name\":\"新\",\"lockRSSI\":-78,\"unlockRSSI\":-55,\"enabled\":true}]"
        guard let stats = manager.importFrom(json: json) else {
            return XCTFail("导入应成功")
        }
        XCTAssertEqual(stats.updated, 1)
        XCTAssertEqual(stats.added, 1, "全新 id 应追加")
        XCTAssertTrue(manager.profiles.contains { $0.id == "c" })
    }

    func testImportInvalidJSONReturnsNil() {
        XCTAssertNil(manager.importFrom(json: "not json"))
        XCTAssertNil(manager.importFrom(json: "{\"wrong\":\"shape\"}"), "非数组结构应失败")
    }

    func testExportProducesValidJSONArray() {
        manager.addProfile(profile("a", "家", lock: -70))
        guard let json = manager.exportJSON(), let data = json.data(using: .utf8) else {
            return XCTFail("导出应成功")
        }
        let array = try? JSONSerialization.jsonObject(with: data) as? [Any]
        XCTAssertNotNil(array, "导出内容应为合法 JSON 数组")
    }
}

// MARK: - FUnManager 锁定阈值联动测试

/// 测试 FUnManager 调解解锁阈值时自动联动锁定阈值（解锁-10 迟滞，钳制到滑杆下界）
@MainActor
class FUnManagerThresholdLinkTests: XCTestCase {

    override func setUp() {
        super.setUp()
        // setUnlockRSSI/setLockRSSI 在组件内硬编码写 ConfigStore.shared（生产域）；
        // 快照用户真实阈值（unlockRSSI/lockRSSI）并注册恢复，测试后原样还原
        let snapshot = ConfigKeySnapshot(keys: ["unlockRSSI", "lockRSSI"])
        addTeardownBlock { snapshot.restore() }
    }

    func testSetUnlockRSSIAutoAdjustsLock() {
        // Task 17 语义：仅当现有 lock 违反序关系（lock >= 新 unlock）时才联动。
        // FUn 默认 lockRSSI=-80 对 -55 合法（-80 < -55）→ 不覆写，保持 -80。
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        manager.setUnlockRSSI(-55)
        XCTAssertEqual(manager.lockRSSI, -80, "已自定义的合法锁定阈值（-80 < -55）不得被联动覆写")
        XCTAssertEqual(fun.lockRSSI, -80)

        // 真实触发场景：用户把解锁阈值下调到低于现有 lock（-56 >= -60）→ 违反序关系，
        // 联动修正到 unlock-15 = -75（lockUnlockDelayGap = 15）
        manager.setUnlockRSSI(-55)
        manager.setLockRSSI(-56)  // 合法：-56 < -55
        manager.setUnlockRSSI(-60)
        XCTAssertEqual(manager.lockRSSI, -75, "lock >= 新 unlock 时应联动到 unlock-15")
        XCTAssertEqual(fun.lockRSSI, -75)
        XCTAssertEqual(ConfigStore.shared.defaults.integer(forKey: "lockRSSI"), -75)
    }

    func testSetUnlockRSSIDisabledDoesNotAdjustLock() {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        manager.setLockRSSI(-80)
        manager.setUnlockRSSI(FUn.UNLOCK_DISABLED)  // = 1
        XCTAssertEqual(manager.lockRSSI, -80, "解锁禁用时不联动锁定")
    }

    func testSetUnlockRSSIClampToRangeMin() {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        // 先让 lock 违反序关系，再设解锁到下界触发联动钳制
        manager.setLockRSSI(-50)
        manager.setUnlockRSSI(-95)
        // 审计修复：联动值钳制时必须保证 lock < unlock（-96 < -95），防止两阈值重合导致迟滞死循环
        XCTAssertEqual(manager.lockRSSI, -96, "联动值在下界时必须严格小于解锁阈值（-96 < -95），防止反向迟滞/死锁循环")
    }
}

// MARK: - FUn 锁冷静期（解锁后 5 秒禁止锁定）测试

/// 测试 FUn.refreshProximityGrace / isWithinLockGracePeriod 与 onUnlock 刷新联动
@MainActor
class FUnProximityGraceTests: XCTestCase {

    func testRefreshProximityGraceWindow() {
        let fun = FUn()
        XCTAssertFalse(fun.isWithinLockGracePeriod(now: Date()),
                       "默认（从未解锁）不应在冷静期")
        fun.refreshProximityGrace()
        XCTAssertTrue(fun.isWithinLockGracePeriod(now: Date()),
                      "刷新后应进入 5 秒冷静期")
        XCTAssertFalse(fun.isWithinLockGracePeriod(now: Date().addingTimeInterval(6)),
                       "超过 5 秒冷静期后应允许锁定")
    }

    func testOnUnlockRefreshesProximityGrace() {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        manager.onUnlock()
        XCTAssertTrue(fun.isWithinLockGracePeriod(now: Date()),
                      "任何解锁成功路径应刷新锁冷静基准")
    }
}

// MARK: - manualLockActive 节流测试

/// 诊断时间线 manualLockActive 事件 30 秒节流：同一 reason 30s 内只记录一次
@MainActor
final class ManualLockThrottleTests: XCTestCase {
    private var logger: DecisionLogger!
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThrottleTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        logger = DecisionLogger(testLogDirectory: tempDir)
    }

    override func tearDown() async throws {
        logger.clear()
        logger = nil
        try? FileManager.default.removeItem(at: tempDir)
        tempDir = nil
        try await super.tearDown()
    }

    func testManualLockActiveThrottled30s() {
        setSessionLockedForTesting(true)
        defer { resetSessionProvidersForTesting() }
        let fun = FUn()
        let manager = FUnManager(fun: fun, nowProvider: { Date() }, decisionLogger: logger)

        // 通过系统锁屏通知进入手动锁屏状态（state.intent = .manualLock）
        manager.isSelfLocking = false
        manager.onSystemScreenLocked()
        // onSystemScreenLocked 设置了 lastLockTime = now，会先命中 lockBufferActive 分支；
        // 手动拨回过去，确保走到 manualLockActive 分支
        manager.lastLockTime = .distantPast
        fun.presence = true

        // 关闭 DecisionLogger 自身的 3s 同因合并，隔离验证本任务的 30s 节流层
        // （否则两次毫秒级连续调用会被 3s 合并吞掉，测试无法区分 3s 合并与 30s 节流）
        logger.coalescingWindow = 0

        // 两次 attemptAutoUnlock：第一次记录，第二次（30s 内）应被节流
        manager.attemptAutoUnlock()
        manager.attemptAutoUnlock()

        let count = logger.events.filter { $0.reason == .manualLockActive }.count
        XCTAssertEqual(count, 1, "30 秒内 manualLockActive 只记录一次")
    }
}

// MARK: - resetScanTimer 超时移除派发测试

/// 回归验证：resetScanTimer 的 Timer 超时回调必须先把 device 从 devices 原子取出，
/// 并在锁内转成不可变 DeviceSnapshot 快照后经主线程派发 removeDevice。
/// （修复背景：曾因回调内同步 removeValue 抢在 Task { @MainActor } 之前执行，
/// 导致闭包内按 uuid 取快照恒为 nil，delegate.removeDevice 永不触发）
@MainActor
final class FUnResetScanTimerTests: XCTestCase {

    /// 捕获 removeDevice 调用的 delegate spy
    private final class DelegateSpy: FUnDelegate {
        var removedDevices: [DeviceSnapshot] = []
        var onRemove: (() -> Void)?

        func newDevice(device: DeviceSnapshot) {}
        func updateDevice(device: DeviceSnapshot) {}
        func removeDevice(device: DeviceSnapshot) {
            removedDevices.append(device)
            onRemove?()
        }
        func updateRSSI(rssi: Int?, active: Bool) {}
        func updatePresence(presence: Bool, reason: String) {}
        func bluetoothPowerWarn() {}
        func onDeviceApproached() {}
    }

    func testScanTimerTimeoutDispatchesRemoveDevice() {
        let fun = FUn()
        fun.signalTimeout = 0.05  // 50ms 加速超时
        let device = Device(uuid: UUID())
        let spy = DelegateSpy()
        fun.delegate = spy
        fun.devices[device.uuid] = device

        let removed = expectation(description: "removeDevice 派发")
        spy.onRemove = { removed.fulfill() }

        fun.resetScanTimer(device: device)
        wait(for: [removed], timeout: 2.0)

        XCTAssertEqual(spy.removedDevices.count, 1, "超时应派发一次 removeDevice")
        XCTAssertEqual(spy.removedDevices.first?.uuid, device.uuid, "派发的快照应对应原设备 uuid（DeviceSnapshot 为纯值类型，不再持有堆引用）")
        XCTAssertNil(fun.devices[device.uuid], "device 应已从 devices 移除")
    }
}

// MARK: - 解锁禁用时 presence 翻转不产生假解锁事件（审计 B5 #13）

/// 回归验证：unlockRSSI == UNLOCK_DISABLED 时 checkProximity 仍按 lockRSSI 维持
/// presence 翻转语义，但不记 unlocked 事件、不派发 onDeviceApproached
/// （此前会记假 unlocked 事件并触发假解锁/假唤醒链）。
/// 经由公开入口 updateMonitoredPeripheral 驱动（checkProximity 为私有方法）。
@MainActor
final class FUnUnlockDisabledPresenceTests: XCTestCase {

    /// 捕获 presence 与 approach 派发的 delegate spy
    private final class DelegateSpy: FUnDelegate {
        var approachedCount = 0
        var presenceUpdates: [(Bool, String)] = []
        var onUpdate: (() -> Void)?

        func newDevice(device: DeviceSnapshot) {}
        func updateDevice(device: DeviceSnapshot) {}
        func removeDevice(device: DeviceSnapshot) {}
        func updateRSSI(rssi: Int?, active: Bool) {}
        func updatePresence(presence: Bool, reason: String) {
            presenceUpdates.append((presence, reason))
            onUpdate?()
        }
        func bluetoothPowerWarn() {}
        func onDeviceApproached() {
            approachedCount += 1
            onUpdate?()
        }
    }

    func testUnlockDisabledPresenceFlipDoesNotRecordUnlockedOrDispatchApproach() {
        let fun = FUn()
        fun.unlockRSSI = FUn.UNLOCK_DISABLED  // = 1，解锁禁用
        fun.lockRSSI = -80
        let spy = DelegateSpy()
        fun.delegate = spy
        let unlockedBefore = SignalDataStore.shared.samples.filter { $0.isUnlockEvent }.count

        let flipped = expectation(description: "presence 翻转派发")
        spy.onUpdate = { [weak fun] in
            if fun?.presence == true { flipped.fulfill() }
        }
        fun.updateMonitoredPeripheral(-50)  // effectiveRSSI 必然 >= -80

        wait(for: [flipped], timeout: 2.0)

        XCTAssertTrue(fun.presence, "解锁禁用时 presence 仍应按 lockRSSI 判定翻转")
        XCTAssertTrue(spy.presenceUpdates.contains { $0.0 && $0.1 == "close" },
                      "presence UI 仍应派发 close 更新")
        XCTAssertEqual(SignalDataStore.shared.samples.filter { $0.isUnlockEvent }.count,
                       unlockedBefore, "解锁禁用时不应记录 unlocked 事件（假解锁）")

        // 让可能排队的 approach 派发落定后再断言（Task { @MainActor } 派发在 runloop 上串行排空）
        let settle = expectation(description: "排空待派发 Task")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settle.fulfill() }
        wait(for: [settle], timeout: 2.0)
        XCTAssertEqual(spy.approachedCount, 0, "解锁禁用时不应派发 onDeviceApproached（假解锁）")
    }
}

// MARK: - Task 15：SQLite 只读打开 + SQLITE_TRANSIENT 绑定

final class LEDeviceSQLiteTests: XCTestCase {

    /// 动态构造 UUID 字符串查询：只读打开 + TRANSIENT 绑定 + MAC 解析全链路
    func testLEDeviceSQLiteQueryReadsTempDBReadOnlyAndBindsTransientSafely() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ledevice-sqlite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("paired.db").path

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }
        var errMsg: UnsafeMutablePointer<CChar>?
        sqlite3_exec(db, "CREATE TABLE PairedDevices (Uuid TEXT, Name TEXT, Address TEXT, ResolvedAddress TEXT)", nil, nil, &errMsg)
        sqlite3_exec(db, "INSERT INTO PairedDevices VALUES ('9110EB8B-C17C-44A5-9B18-D092B0CD9E00', '傅苹果的Watch', 'Public AA:BB:CC:DD:EE:FF', 'Random 11:22:33:44:55:66')", nil, nil, &errMsg)
        sqlite3_exec(db, "INSERT INTO PairedDevices VALUES ('00000000-0000-0000-0000-000000000000', 'Other', 'Public ZZ:ZZ:ZZ:ZZ:ZZ:ZZ', NULL)", nil, nil, &errMsg)
        if let errMsg { sqlite3_free(errMsg) }
        sqlite3_close(db)
        db = nil

        // 动态拼接 UUID（确保绑定走 TRANSIENT 而非常量字符串静态生命周期）
        let uuid = String("9110EB8B-C17C-44A5-9B18-D0" + "92B0CD9E00")
        let info = openReadOnlyAndQueryPairedDevice(dbPath: dbPath, uuid: uuid)
        XCTAssertEqual(info?.name, "傅苹果的Watch")
        XCTAssertEqual(info?.macAddr, "11:22:33:44:55:66", "MAC 应优先取 ResolvedAddress 的第二段")

        // 查无此行
        XCTAssertNil(openReadOnlyAndQueryPairedDevice(dbPath: dbPath, uuid: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF"))
        // 文件不存在
        XCTAssertNil(openReadOnlyAndQueryPairedDevice(dbPath: dir.appendingPathComponent("missing.db").path, uuid: uuid))
    }
}

// MARK: - BLE RSSI 清洗与发现过滤（P0-1 / P0-2）

final class BLEScannerSignalSanitizeTests: XCTestCase {

    func testSanitizeRSSIRejectsSentinelsAndInvalidValues() {
        XCTAssertNil(BLEScanner.sanitizeRSSI(127), "CoreBluetooth 不可用哨兵必须丢弃")
        XCTAssertNil(BLEScanner.sanitizeRSSI(5), "正值非法")
        XCTAssertNil(BLEScanner.sanitizeRSSI(0), "0 dBm 不可能，必须丢弃")
        XCTAssertNil(BLEScanner.sanitizeRSSI(-128), "低于 -127 非法")
    }

    func testSanitizeRSSIAcceptsValidValues() {
        XCTAssertEqual(BLEScanner.sanitizeRSSI(-55), -55)
        XCTAssertEqual(BLEScanner.sanitizeRSSI(-127), -127, "-127 是合法下限")
        XCTAssertEqual(BLEScanner.sanitizeRSSI(-1), -1)
    }

    func testShouldDropDiscoveryHonorsScanMode() {
        let bound = UUID()
        XCTAssertTrue(BLEScanner.shouldDropDiscovery(monitoredUUID: bound, isInList: false, scanMode: false),
                      "非扫描模式：已绑定时应过滤其他设备")
        XCTAssertFalse(BLEScanner.shouldDropDiscovery(monitoredUUID: bound, isInList: false, scanMode: true),
                       "扫描模式（更换设备）必须放行其他设备")
        XCTAssertFalse(BLEScanner.shouldDropDiscovery(monitoredUUID: nil, isInList: false, scanMode: false),
                       "未绑定设备时不得过滤")
        XCTAssertFalse(BLEScanner.shouldDropDiscovery(monitoredUUID: bound, isInList: true, scanMode: false),
                       "目标设备永远放行")
    }

    // MARK: - 绑定设备长期无信号（配对失效）检测与安全提示门卫

    func testIsPairingLikelyExpiredTracksRealSampleTime() {
        let bound = UUID()
        let start = Date(timeIntervalSince1970: 1_000)

        XCTAssertFalse(
            FUn.isPairingLikelyExpired(
                monitoredUUID: nil,
                lastRealSampleTime: nil,
                monitorStartedAt: start,
                now: start.addingTimeInterval(300)
            ),
            "未绑定设备不应触发配对失效提示"
        )
        XCTAssertFalse(
            FUn.isPairingLikelyExpired(
                monitoredUUID: bound,
                lastRealSampleTime: nil,
                monitorStartedAt: start,
                now: start.addingTimeInterval(179)
            ),
            "未满 180 秒不应触发"
        )
        XCTAssertTrue(
            FUn.isPairingLikelyExpired(
                monitoredUUID: bound,
                lastRealSampleTime: nil,
                monitorStartedAt: start,
                now: start.addingTimeInterval(180)
            ),
            "绑定后持续 180 秒无真实样本应触发提示"
        )
        let recentSample = start.addingTimeInterval(150)
        XCTAssertFalse(
            FUn.isPairingLikelyExpired(
                monitoredUUID: bound,
                lastRealSampleTime: recentSample,
                monitorStartedAt: start,
                now: start.addingTimeInterval(250)
            ),
            "距最近一次真实 BLE 样本不足 180 秒不应触发"
        )
        XCTAssertTrue(
            FUn.isPairingLikelyExpired(
                monitoredUUID: bound,
                lastRealSampleTime: recentSample,
                monitorStartedAt: start,
                now: start.addingTimeInterval(330)
            ),
            "距最近一次真实 BLE 样本满 180 秒应触发提示"
        )
    }

    func testShouldWarnPairingExpiredRequiresUnlockedAwakePoweredOn() {
        XCTAssertTrue(
            AppDelegate.shouldWarnPairingExpired(
                systemState: .awake,
                screenState: .unlocked,
                bluetoothState: .poweredOn,
                hasMonitoredDevice: true,
                alreadyNotified: false
            )
        )
        XCTAssertFalse(
            AppDelegate.shouldWarnPairingExpired(
                systemState: .awake,
                screenState: .locked(reason: .manual),
                bluetoothState: .poweredOn,
                hasMonitoredDevice: true,
                alreadyNotified: false
            ),
            "锁屏态不得推送配对失效提示"
        )
        XCTAssertFalse(
            AppDelegate.shouldWarnPairingExpired(
                systemState: .sleeping,
                screenState: .unlocked,
                bluetoothState: .poweredOn,
                hasMonitoredDevice: true,
                alreadyNotified: false
            ),
            "休眠态不得误报"
        )
        XCTAssertFalse(
            AppDelegate.shouldWarnPairingExpired(
                systemState: .awake,
                screenState: .unlocked,
                bluetoothState: .poweredOff,
                hasMonitoredDevice: true,
                alreadyNotified: false
            ),
            "蓝牙关闭时由蓝牙关闭告警负责，不应重复提示配对失效"
        )
        XCTAssertFalse(
            AppDelegate.shouldWarnPairingExpired(
                systemState: .awake,
                screenState: .unlocked,
                bluetoothState: .poweredOn,
                hasMonitoredDevice: true,
                alreadyNotified: true
            ),
            "同一失联周期内只提示一次，避免打扰"
        )
    }
}

// MARK: - P1：阈值版本 / 窗口生命周期 / 引导 / 场景哨兵 / 图表刻度 / 脚本隔离 / 密码校验

@MainActor
final class FUnManagerThresholdVersionTests: XCTestCase {

    func testSetUnlockRSSIAlwaysIncrementsThresholdVersion() {
        let manager = FUnManager(fun: FUn())
        let v0 = manager.thresholdVersion
        manager.setUnlockRSSI(-55)
        let v1 = manager.thresholdVersion
        XCTAssertGreaterThan(v1, v0, "设置解锁阈值必须递增版本")

        manager.setUnlockRSSI(-65)  // 锁定阈值 -80 仍合法，不触发 setLockRSSI
        XCTAssertGreaterThan(manager.thresholdVersion, v1, "未触发联动时也必须递增版本")
    }
}

@MainActor
final class SettingsWindowLifecycleTests: XCTestCase {

    func testStopDiscoveryNotificationName() {
        XCTAssertEqual(AppDelegate.stopDeviceDiscoveryNotification.rawValue,
                       "com.funlock.stopDeviceDiscovery")
    }

    func testAutoStartDiscoveryOnlyWhenUnbound() {
        XCTAssertTrue(AppDelegate.shouldStartDiscoveryOnOpen(monitoredUUID: nil))
        XCTAssertFalse(AppDelegate.shouldStartDiscoveryOnOpen(monitoredUUID: UUID()))
    }
}

@MainActor
final class OnboardingCompletionTests: XCTestCase {

    func testMarkCompletedWritesFlag() {
        let suite = "OnboardingCompletionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(defaults.bool(forKey: "hasCompletedOnboarding"))
        OnboardingView.markCompleted(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: "hasCompletedOnboarding"))
    }
}

@MainActor
final class OverviewScenarioSentinelTests: XCTestCase {

    func testNoSignal() {
        XCTAssertEqual(OverviewView.scenarioLevel(lockRSSI: -65, unlockRSSI: -55, rssi: nil), .noSignal)
    }

    func testNormalThresholds() {
        XCTAssertEqual(OverviewView.scenarioLevel(lockRSSI: -65, unlockRSSI: -55, rssi: -50), .inRange)
        XCTAssertEqual(OverviewView.scenarioLevel(lockRSSI: -65, unlockRSSI: -55, rssi: -60), .approaching)
        XCTAssertEqual(OverviewView.scenarioLevel(lockRSSI: -65, unlockRSSI: -55, rssi: -74), .weakening)
        XCTAssertEqual(OverviewView.scenarioLevel(lockRSSI: -65, unlockRSSI: -55, rssi: -90), .far)
    }

    func testUnlockDisabledNeverReportsInRange() {
        let level = OverviewView.scenarioLevel(lockRSSI: -65, unlockRSSI: FUn.UNLOCK_DISABLED, rssi: -60)
        XCTAssertEqual(level, .approaching, "解锁禁用时不得显示「在范围内 — 已解锁」")
        XCTAssertNotEqual(OverviewView.scenarioLevel(lockRSSI: -65, unlockRSSI: FUn.UNLOCK_DISABLED, rssi: -30),
                          .inRange)
    }

    func testLockDisabledFallsBackToUnlockThreshold() {
        XCTAssertEqual(OverviewView.scenarioLevel(lockRSSI: FUn.LOCK_DISABLED, unlockRSSI: -55, rssi: -60), .weakening)
        XCTAssertEqual(OverviewView.scenarioLevel(lockRSSI: FUn.LOCK_DISABLED, unlockRSSI: -55, rssi: -90), .far)
    }
}

final class ChartXStrideTests: XCTestCase {

    private func sample(_ offset: TimeInterval) -> SignalSample {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        return SignalSample(timestamp: t0.addingTimeInterval(offset),
                            rawRSSI: -60, kalmanEstimate: -60, effectiveRSSI: -60,
                            slope: 0, isAnomalous: false, event: nil)
    }

    func testEmptyUsesFiveMinuteDefault() {
        let stride = chartXStride(for: [])
        XCTAssertEqual(stride.unit, .minute)
        XCTAssertEqual(stride.count, 5)
    }

    func testShortWindowUsesSeconds() {
        let stride = chartXStride(for: [sample(0), sample(100)])
        XCTAssertEqual(stride.unit, .second)
        XCTAssertEqual(stride.count, 30)
    }

    func testMediumWindowUsesFiveMinutes() {
        let stride = chartXStride(for: [sample(0), sample(1000)])
        XCTAssertEqual(stride.unit, .minute)
        XCTAssertEqual(stride.count, 5)
    }

    func testLongWindowUsesFifteenMinutes() {
        let stride = chartXStride(for: [sample(0), sample(3600)])
        XCTAssertEqual(stride.unit, .minute)
        XCTAssertEqual(stride.count, 15)
    }
}

final class ScriptRunnerIsolationTests: XCTestCase {

    func testRunScriptIsNoOpUnderXCTest() {
        // 守卫条件本身：测试进程必须识别为 XCTestCase
        XCTAssertNotNil(NSClassFromString("XCTestCase"))
        // 调用不得启动真实脚本、不得崩溃
        ScriptRunner.shared.runScript("away", rssi: -60, deviceName: "Test")
    }
}

final class SecurityServicePasswordValidationTests: XCTestCase {

    func testEmptyPasswordRejected() {
        XCTAssertFalse(SecurityService.shouldAcceptPassword(""))
        XCTAssertTrue(SecurityService.shouldAcceptPassword("x"))
        XCTAssertTrue(SecurityService.shouldAcceptPassword("  "))
    }
}

// MARK: - Phase 3：临时暂停

@MainActor
final class TemporaryPauseTests: XCTestCase {
    private var manager: FUnManager!
    private var now = Date(timeIntervalSince1970: 1_700_000_000)
    private var snapshot: ConfigKeySnapshot!

    override func setUp() async throws {
        try await super.setUp()
        snapshot = ConfigKeySnapshot(keys: ["enabled", "pauseMode", "pauseUntil"])
        ConfigStore.shared.set(true, forKey: "enabled")
        ConfigStore.shared.defaults.removeObject(forKey: "pauseMode")
        ConfigStore.shared.defaults.removeObject(forKey: "pauseUntil")
        manager = FUnManager(fun: FUn(), nowProvider: { [weak self] in self?.now ?? Date() })
    }

    override func tearDown() async throws {
        manager?.resumeFromPause()
        manager = nil
        snapshot?.restore()
        try await super.tearDown()
    }

    func testPauseHourDisablesAndSchedulesOneHour() {
        manager.pauseTemporarily(.hour)
        XCTAssertTrue(manager.isTemporarilyPaused)
        XCTAssertEqual(manager.temporaryPauseMode, .hour)
        XCTAssertEqual(manager.temporaryPauseUntil, now.addingTimeInterval(3600))
        XCTAssertFalse(ConfigStore.shared.bool(forKey: "enabled", default: true))
    }

    func testPauseTodayRunsUntilNextMidnight() {
        manager.pauseTemporarily(.today)
        let expected = Calendar.current.nextDate(
            after: now,
            matching: DateComponents(hour: 0, minute: 0, second: 0),
            matchingPolicy: .nextTime)
        XCTAssertEqual(manager.temporaryPauseUntil, expected)
    }

    func testReconcileExpiresTimedPause() {
        manager.pauseTemporarily(.hour)
        now = now.addingTimeInterval(3601)
        manager.reconcilePauseState()
        XCTAssertFalse(manager.isTemporarilyPaused)
        XCTAssertTrue(ConfigStore.shared.bool(forKey: "enabled", default: true))
    }

    func testUntilLockClearsOnLockTransition() {
        manager.pauseTemporarily(.untilLock)
        XCTAssertTrue(manager.isTemporarilyPaused)
        manager.handlePauseOnLockTransition()
        XCTAssertFalse(manager.isTemporarilyPaused)
        XCTAssertTrue(ConfigStore.shared.bool(forKey: "enabled", default: true))
    }

    func testMasterSwitchEnabledClearsPause() {
        manager.pauseTemporarily(.hour)
        ConfigStore.shared.set(true, forKey: "enabled")
        manager.reconcilePauseState()
        XCTAssertFalse(manager.isTemporarilyPaused)
        XCTAssertTrue(ConfigStore.shared.bool(forKey: "enabled", default: true))
    }
}

// MARK: - Phase 3：档位 Wi-Fi 绑定

@MainActor
final class ProfileSSIDBindingTests: XCTestCase {
    private var profileManager: ProfileManager!
    private var snapshot: ConfigKeySnapshot!

    override func setUp() async throws {
        try await super.setUp()
        snapshot = ConfigKeySnapshot(keys: ["profiles", "activeProfileID"])
        ConfigStore.shared.defaults.removeObject(forKey: "profiles")
        ConfigStore.shared.defaults.removeObject(forKey: "activeProfileID")
        profileManager = ProfileManager()
    }

    override func tearDown() async throws {
        profileManager = nil
        snapshot?.restore()
        try await super.tearDown()
    }

    private func profile(_ id: String, _ name: String, lock: Int) -> Profile {
        Profile(id: id, name: name, lockRSSI: lock, unlockRSSI: -60, enabled: true)
    }

    func testOldJSONWithoutNewFieldsDecodesWithDefaults() {
        let json = "[{\"id\":\"a\",\"name\":\"家\",\"lockRSSI\":-70,\"unlockRSSI\":-60,\"enabled\":true}]"
        guard let stats = profileManager.importFrom(json: json) else {
            return XCTFail("旧 JSON 应可导入")
        }
        XCTAssertEqual(stats.added, 1)
        let imported = profileManager.profiles.first { $0.id == "a" }
        XCTAssertNil(imported?.ssid, "缺失 ssid 字段应解码为 nil")
        XCTAssertEqual(imported?.pauseWhenMatched, false, "缺失 pauseWhenMatched 应默认 false")
    }

    func testSSIDBindingIsUniqueAcrossProfiles() {
        profileManager.addProfile(profile("a", "A", lock: -70))
        profileManager.addProfile(profile("b", "B", lock: -75))
        profileManager.setSSIDBinding(profileID: "a", ssid: "Home-5G", pauseWhenMatched: false)
        profileManager.setSSIDBinding(profileID: "b", ssid: "Home-5G", pauseWhenMatched: true)
        XCTAssertNil(profileManager.profiles.first { $0.id == "a" }?.ssid,
                     "同一 SSID 只允许一个档位绑定")
        XCTAssertEqual(profileManager.profiles.first { $0.id == "b" }?.ssid, "Home-5G")
        XCTAssertEqual(profileManager.profiles.first { $0.id == "b" }?.pauseWhenMatched, true)
        XCTAssertEqual(profileManager.profile(boundToSSID: "Home-5G")?.id, "b")
    }

    func testBindingRoundTripsThroughExportImport() {
        profileManager.addProfile(profile("a", "A", lock: -70))
        profileManager.setSSIDBinding(profileID: "a", ssid: "Office", pauseWhenMatched: false)
        guard let json = profileManager.exportJSON() else { return XCTFail("导出应成功") }
        ConfigStore.shared.defaults.removeObject(forKey: "profiles")
        let fresh = ProfileManager()
        XCTAssertNotNil(fresh.importFrom(json: json))
        let imported = fresh.profiles.first { $0.id == "a" }
        XCTAssertEqual(imported?.ssid, "Office")
        XCTAssertEqual(imported?.pauseWhenMatched, false)
    }
}

// MARK: - Phase 3：SSID 自动切换与手动覆盖

@MainActor
final class ProfileAutoSwitcherTests: XCTestCase {
    private var switcher: ProfileAutoSwitcher!
    private var manager: FUnManager!
    private var snapshot: ConfigKeySnapshot!

    override func setUp() async throws {
        try await super.setUp()
        snapshot = ConfigKeySnapshot(keys: ["profiles", "activeProfileID", "pauseOnWiFi", "pauseOnWiFiSSID",
                                         "unlockRSSI", "lockRSSI"])
        ConfigStore.shared.defaults.removeObject(forKey: "profiles")
        ConfigStore.shared.defaults.removeObject(forKey: "activeProfileID")
        ConfigStore.shared.set(false, forKey: "pauseOnWiFi")
        ConfigStore.shared.set("", forKey: "pauseOnWiFiSSID")

        let pm = ProfileManager.shared
        pm.profiles = [.default]
        pm.activeProfileID = "default"
        pm.addProfile(Profile(id: "home", name: "Home", lockRSSI: -70, unlockRSSI: -60, enabled: true))
        pm.setSSIDBinding(profileID: "home", ssid: "Home-5G", pauseWhenMatched: false)
        pm.addProfile(Profile(id: "pause", name: "Pause", lockRSSI: -80, unlockRSSI: -60, enabled: true))
        pm.setSSIDBinding(profileID: "pause", ssid: "Office", pauseWhenMatched: true)

        manager = FUnManager(fun: FUn())
        switcher = ProfileAutoSwitcher()
        switcher.attachForTesting(manager: manager)
    }

    override func tearDown() async throws {
        switcher?.resetForTesting()
        switcher = nil
        manager = nil
        snapshot?.restore()
        ProfileManager.shared.profiles = [.default]
        ProfileManager.shared.activeProfileID = "default"
        try await super.tearDown()
    }

    func testMatchingSSIDSwitchesProfile() {
        switcher.handleSSIDChange("Home-5G")
        XCTAssertEqual(ProfileManager.shared.activeProfileID, "home")
        XCTAssertEqual(manager.lockRSSI, -70)
        XCTAssertEqual(manager.unlockRSSI, -60)
    }

    func testPauseBindingEngagesAndReleasesLegacyWiFiGate() {
        switcher.handleSSIDChange("Office")
        XCTAssertTrue(ConfigStore.shared.bool(forKey: "pauseOnWiFi"))
        XCTAssertEqual(ConfigStore.shared.string(forKey: "pauseOnWiFiSSID"), "Office")
        switcher.handleSSIDChange("Home-5G")
        XCTAssertFalse(ConfigStore.shared.bool(forKey: "pauseOnWiFi"),
                       "离开暂停 SSID 后应恢复原暂停键")
    }

    func testNilSSIDClearsLastSSIDAndReleasesNetworkPause() {
        switcher.handleSSIDChange("Office")
        XCTAssertTrue(ConfigStore.shared.bool(forKey: "pauseOnWiFi"))
        switcher.handleSSIDChange(nil)
        XCTAssertFalse(ConfigStore.shared.bool(forKey: "pauseOnWiFi"),
                       "断网/无 SSID 必须释放网络自动暂停，防止粘滞")
        XCTAssertEqual(ConfigStore.shared.string(forKey: "pauseOnWiFiSSID"), "")
        // lastSSID 已清空：重新连回同一 SSID 应重新按绑定生效
        switcher.handleSSIDChange("Office")
        XCTAssertTrue(ConfigStore.shared.bool(forKey: "pauseOnWiFi"))
    }

    func testManualSelectionHoldsUntilSSIDChanges() {
        switcher.handleSSIDChange("Home-5G")
        XCTAssertEqual(ProfileManager.shared.activeProfileID, "home")

        ProfileManager.shared.setActive("default")
        switcher.noteManualSelection()
        switcher.handleSSIDChange("Home-5G")
        XCTAssertEqual(ProfileManager.shared.activeProfileID, "default",
                       "同一 SSID 下手动覆盖不得被自动切回")

        switcher.handleSSIDChange("Other-Net")
        switcher.handleSSIDChange("Home-5G")
        XCTAssertEqual(ProfileManager.shared.activeProfileID, "home",
                       "SSID 真正变化后手动覆盖失效")
    }

    func testCalibrationSkipsAutoSwitch() {
        manager.isCalibrating = true
        switcher.handleSSIDChange("Home-5G")
        XCTAssertEqual(ProfileManager.shared.activeProfileID, "default")
    }
}

// MARK: - 设备绑定选择策略

final class DeviceBindingSelectionTests: XCTestCase {
    func testLikelyWatchDetection() {
        XCTAssertTrue(DeviceSnapshot(uuid: UUID(), name: "Apple Watch", rssi: -40).isLikelyWatch)
        XCTAssertTrue(DeviceSnapshot(uuid: UUID(), name: "傅苹果的 Apple Watch", rssi: -40).isLikelyWatch)
        XCTAssertFalse(DeviceSnapshot(uuid: UUID(), name: "iPhone", rssi: -40).isLikelyWatch)
    }

    @MainActor
    func testSelectAppleWatchPersistsAdvertisementOnlyBinding() {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        let id = UUID()
        let device = DeviceSnapshot(uuid: id, name: "Apple Watch", rssi: -40, wasAdvertisedWithName: true)
        let snapshot = ConfigKeySnapshot(keys: ["deviceBinding", "device", "deviceName"])
        addTeardownBlock { snapshot.restore() }

        manager.selectDevice(device)

        let binding = ConfigStore.shared.deviceBinding
        XCTAssertEqual(binding?.advertisementUUID, id)
        XCTAssertEqual(binding?.transport, .advertisementOnly)
        XCTAssertNil(binding?.connectionUUID)
        XCTAssertEqual(manager.monitoredDeviceName, "Apple Watch")
    }
}

// MARK: - 设备绑定连接策略

final class DeviceBindingConnectPolicyTests: XCTestCase {
    func testDowngradeThreshold() {
        XCTAssertFalse(BLEPeripheralHandler.shouldDowngradeAfterConnectFailures(1))
        XCTAssertTrue(BLEPeripheralHandler.shouldDowngradeAfterConnectFailures(2))
    }

    @MainActor
    func testConnectFailuresTriggerRuntimePassiveFallback() {
        let fun = FUn()
        let handler = fun.scanner.handler!
        handler.resetConnectionPolicy()

        handler.recordConnectFailure()
        XCTAssertFalse(handler.isPassiveFallbackActive, "一次失败不应降级")

        handler.recordConnectFailure()
        XCTAssertTrue(handler.isPassiveFallbackActive, "连续两次失败应降级为广播采样")
    }
}

// MARK: - 设备绑定候选与切换 UI

final class DeviceBindingCandidateTests: XCTestCase {
    func testGATTDerivedWatchIsNotBindableAdvertisementCandidate() {
        let gattWatch = DeviceSnapshot(
            uuid: UUID(), name: "Apple Watch Series 7", rssi: -40, model: "Watch6,7")
        XCTAssertFalse(gattWatch.isBindableAdvertisementCandidate)
        XCTAssertTrue(DeviceSnapshot(
            uuid: UUID(), name: "Apple Watch", rssi: -40, wasAdvertisedWithName: true).isBindableAdvertisementCandidate)
        XCTAssertTrue(DeviceSnapshot(
            uuid: UUID(), name: "iPhone", rssi: -40, model: "iPhone16,1").isBindableAdvertisementCandidate)
    }

    func testGATTFillDoesNotClearAdvertisementSourceMarker() {
        let device = Device(uuid: UUID())
        device.wasAdvertisedWithName = true
        device.model = "Watch6,7"
        XCTAssertTrue(device.toSnapshot(isMonitored: false).isBindableAdvertisementCandidate)
    }

    func testAdvertisedNameMarkerCanBeFilledAfterUnknownFirstSighting() {
        XCTAssertFalse(BLEScanner.shouldMarkAdvertisedWithName(
            peripheralName: nil, localName: nil, leName: nil))
        XCTAssertTrue(BLEScanner.shouldMarkAdvertisedWithName(
            peripheralName: "Apple Watch", localName: nil, leName: nil))
        XCTAssertTrue(BLEScanner.shouldMarkAdvertisedWithName(
            peripheralName: nil, localName: nil, leName: "Apple Watch"))
    }

    @MainActor
    func testSelectGATTWatchDoesNotPersistBinding() {
        let manager = FUnManager(fun: FUn())
        let snapshot = ConfigKeySnapshot(keys: ["deviceBinding", "device", "deviceName"])
        addTeardownBlock { snapshot.restore() }
        ConfigStore.shared.clearDeviceBinding()

        manager.selectDevice(DeviceSnapshot(
            uuid: UUID(), name: "Apple Watch Series 7", rssi: -40, model: "Watch6,7"))

        XCTAssertNil(ConfigStore.shared.deviceBinding)
    }

    @MainActor
    func testSelectDeviceClearsOldRSSIAndSchedulesStaleDeadline() {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        let snapshot = ConfigKeySnapshot(keys: ["deviceBinding", "device", "deviceName"])
        addTeardownBlock { snapshot.restore() }
        manager.rssi = -40
        manager.connected = true

        manager.selectDevice(DeviceSnapshot(
            uuid: UUID(), name: "Apple Watch", rssi: -40, wasAdvertisedWithName: true))

        XCTAssertNil(manager.rssi)
        XCTAssertFalse(manager.connected)
        XCTAssertTrue(fun.scheduler.isScheduled(.signalStale))
    }
}

// MARK: - 连接失败过滤

final class DeviceBindingFailureFilterTests: XCTestCase {
    func testMonitoredPeripheralIDMatchesOnlyCurrentBinding() {
        let monitored = UUID()
        let connection = UUID()
        let other = UUID()
        XCTAssertTrue(BLEPeripheralHandler.isMonitoredPeripheralID(
            monitored, monitoredUUID: monitored, connectionUUID: connection, monitoredPeripheralID: nil))
        XCTAssertTrue(BLEPeripheralHandler.isMonitoredPeripheralID(
            connection, monitoredUUID: monitored, connectionUUID: connection, monitoredPeripheralID: nil))
        XCTAssertFalse(BLEPeripheralHandler.isMonitoredPeripheralID(
            other, monitoredUUID: monitored, connectionUUID: connection, monitoredPeripheralID: nil))
    }

    @MainActor
    func testUnrelatedScanFailureDoesNotDowngradeCurrentBinding() {
        let fun = FUn()
        let handler = fun.scanner.handler!
        let monitored = UUID()
        fun.lock.withLock {
            fun.scanner.monitoredUUID = monitored
            fun.scanner.monitoredBinding = DeviceBinding(
                advertisementUUID: monitored, displayName: "Apple Watch", transport: .advertisementOnly)
        }
        handler.resetConnectionPolicy()

        handler.recordConnectFailureIfMonitored(UUID())
        XCTAssertFalse(handler.isPassiveFallbackActive)
    }
}

// MARK: - 广播身份变化提示

@MainActor
final class DeviceAdvertisementStaleTests: XCTestCase {
    private final class DelegateSpy: FUnDelegate {
        var staleCount = 0
        var onStale: (() -> Void)?
        func newDevice(device: DeviceSnapshot) {}
        func updateDevice(device: DeviceSnapshot) {}
        func removeDevice(device: DeviceSnapshot) {}
        func updateRSSI(rssi: Int?, active: Bool) {}
        func updatePresence(presence: Bool, reason: String) {}
        func bluetoothPowerWarn() {}
        func onDeviceApproached() {}
        func deviceAdvertisementStale() {
            staleCount += 1
            onStale?()
        }
    }

    func testAdvertisementOnlyStaleNotifiesOnceAndResetsOnSample() {
        let fun = FUn()
        fun.startMonitor(binding: DeviceBinding(
            advertisementUUID: UUID(), displayName: "Apple Watch", transport: .advertisementOnly))
        let spy = DelegateSpy()
        fun.delegate = spy

        // 第一次 stale tick 尚未到 15s：不应通知，且必须继续排下一次 stale tick
        fun.lock.withLock { fun.lastRealSampleTime = Date().addingTimeInterval(-10) }
        fun.handleSignalStaleTick()
        let early = expectation(description: "early tick settles")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { early.fulfill() }
        wait(for: [early], timeout: 1.0)
        XCTAssertEqual(spy.staleCount, 0, "未到 stale 阈值不应提示")
        XCTAssertTrue(fun.scheduler.isScheduled(.signalStale), "stale tick 必须自我续排")

        // 连续 stale tick 到超过 180s：只提示一次
        fun.lock.withLock { fun.lastRealSampleTime = Date().addingTimeInterval(-200) }
        let first = expectation(description: "stale notification")
        spy.onStale = { first.fulfill() }
        fun.handleSignalStaleTick()
        wait(for: [first], timeout: 2.0)
        XCTAssertEqual(spy.staleCount, 1)

        fun.handleSignalStaleTick()
        let settle = expectation(description: "second stale dispatch settles")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { settle.fulfill() }
        wait(for: [settle], timeout: 1.0)
        XCTAssertEqual(spy.staleCount, 1, "同一段失联只提示一次")

        fun.updateMonitoredPeripheral(-40)
        fun.lock.withLock { fun.lastRealSampleTime = Date().addingTimeInterval(-200) }
        let second = expectation(description: "stale notification after recovery")
        spy.onStale = { second.fulfill() }
        fun.handleSignalStaleTick()
        wait(for: [second], timeout: 2.0)
        XCTAssertEqual(spy.staleCount, 2, "真实样本后再次失联可再次提示")
    }
}

// MARK: - 审计回归：本地化回退与设备图标
final class LocalizationAndDeviceIconRegressionTests: XCTestCase {
    func testTranslationNeverReturnsRawKeyForKnownBaseKey() {
        let raw = NSLocalizedString("ok", comment: "")
        guard let path = Bundle.main.path(forResource: "Base", ofType: "lproj"),
              let baseBundle = Bundle(path: path) else {
            return XCTFail("测试宿主缺少 Base.lproj")
        }
        let baseValue = baseBundle.localizedString(forKey: "ok", value: "ok", table: nil)
        XCTAssertNotEqual(baseValue, "ok")
        // 当前语言有译文时用译文；缺失时 t() 必须回退 Base 而非裸 key
        let expected = raw == "ok" ? baseValue : raw
        XCTAssertEqual(t("ok"), expected)
        XCTAssertEqual(t("__definitely_missing_key__"), "__definitely_missing_key__")
    }

    func testDeviceIconNameIsCaseInsensitiveAndWatchBeatsMac() {
        XCTAssertEqual(deviceIconName(for: "Apple Watch Series 7"), "applewatch")
        XCTAssertEqual(deviceIconName(for: "APPLE WATCH"), "applewatch")
        XCTAssertEqual(deviceIconName(for: "Mac-compatible Watch"), "applewatch",
                       "同时含 Watch/Mac 时必须优先 Watch")
        XCTAssertEqual(deviceIconName(for: "MacBook Pro"), "laptopcomputer")
        XCTAssertEqual(deviceIconName(for: "AirPods Pro"), "airpods")
        XCTAssertEqual(deviceIconName(for: "iPhone 15"), "iphone")
        XCTAssertEqual(deviceIconName(for: "iPad Air"), "ipad")
        XCTAssertEqual(deviceIconName(for: "No Device"), "questionmark.circle")
        XCTAssertEqual(deviceIconName(for: nil), "questionmark.circle")
    }
}
