// FUnlockTests/LogRotationTests.swift
// 日志滚动（LogRotator）单元测试 + 四个日志写入模块的集成验证：
// DebugLog(debug.log) / timingLog(timing.log) / TelemetryLogger(shadow_telemetry.csv) / ScriptRunner(events.log)

import XCTest
@testable import FUnlock

// MARK: - LogRotator 核心逻辑

final class LogRotatorTests: XCTestCase {
    private var tempDir: URL!
    private var file: URL!

    private var backup: URL {
        tempDir.appendingPathComponent("test.log.old")
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LogRotatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        file = tempDir.appendingPathComponent("test.log")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    private func writeFile(_ bytes: Int) throws {
        try Data(repeating: 0x41, count: bytes).write(to: file)
    }

    func testNoRotationBelowThreshold() throws {
        try writeFile(100)
        XCTAssertFalse(LogRotator.rotateIfNeeded(url: file, maxBytes: 1024))
        XCTAssertEqual(try Data(contentsOf: file).count, 100, "未超阈值不得改动原文件")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testRotatesAboveThreshold() throws {
        try writeFile(2048)
        XCTAssertTrue(LogRotator.rotateIfNeeded(url: file, maxBytes: 1024))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "轮转后应新建空文件")
        XCTAssertEqual(try Data(contentsOf: file).count, 0)
        XCTAssertEqual(try Data(contentsOf: backup).count, 2048, "原内容应完整归档到 .old")
    }

    func testExistingBackupIsOverwritten() throws {
        try Data("stale-backup".utf8).write(to: backup)
        try writeFile(2048)
        XCTAssertTrue(LogRotator.rotateIfNeeded(url: file, maxBytes: 1024))
        XCTAssertEqual(try Data(contentsOf: backup).count, 2048, "旧备份应被覆盖")
    }

    func testExactlyAtThresholdNotRotated() throws {
        try writeFile(1024)
        XCTAssertFalse(LogRotator.rotateIfNeeded(url: file, maxBytes: 1024), "严格大于阈值才轮转")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testMissingFileIsNoOp() {
        let missing = tempDir.appendingPathComponent("missing.log")
        XCTAssertFalse(LogRotator.rotateIfNeeded(url: missing, maxBytes: 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path), "缺失文件不得被凭空创建")
    }

    func testDirectoryURLIsIgnored() throws {
        let dir = tempDir.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertFalse(LogRotator.rotateIfNeeded(url: dir, maxBytes: 1), "目录不参与轮转")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
    }

    func testRotationFailureDegradesGracefully() throws {
        try XCTSkipIf(getuid() == 0, "root 不受目录权限限制")
        try writeFile(2048)
        // 目录只读 → rename 失败 → 静默返回 false，原文件不受损、不崩溃
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: tempDir.path)
        XCTAssertFalse(LogRotator.rotateIfNeeded(url: file, maxBytes: 1024))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
        XCTAssertEqual(try Data(contentsOf: file).count, 2048, "轮转失败不得破坏原文件")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testMultiArchiveCreatesMillisecondBackupAndResolvesSameMillisecondCollision() throws {
        let file = tempDir.appendingPathComponent("multi.log")
        let fixedNow = Date(timeIntervalSince1970: 1_796_550_000.123)

        // 连续 3 次同毫秒轮转：第 1 次生成 .old，第 2 次归档为 .<ts>.old，第 3 次冲突自动追加 -1
        for round in 1...3 {
            try Data(repeating: UInt8(64 + round), count: 2048).write(to: file)
            XCTAssertTrue(LogRotator.rotateIfNeeded(url: file, maxBytes: 1024, keepBackups: 5, now: fixedNow))
        }

        let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path).sorted()
        let latest = tempDir.appendingPathComponent("multi.log.old")
        XCTAssertTrue(FileManager.default.fileExists(atPath: latest.path), "最新归档应保持 .old 命名")
        XCTAssertEqual(try Data(contentsOf: latest), Data(repeating: 67, count: 2048))

        let timestamped = files.filter { $0 != "multi.log.old" && $0.hasPrefix("multi.log.") && $0.hasSuffix(".old") }
        XCTAssertEqual(timestamped.count, 2, "同毫秒冲突应追加序号，两份历史归档均不得丢失")
        XCTAssertTrue(timestamped.contains { $0.contains("-1.old") }, "冲突档应带 -1 后缀")
    }

    func testMultiArchivePrunesByKeepBackupsAndMaxAge() throws {
        let file = tempDir.appendingPathComponent("prune.log")
        let baseNow = Date(timeIntervalSince1970: 1_796_550_000)

        // 连续 5 次轮转，keepBackups = 3 → 保留 1 份 .old + 2 份历史时间戳档
        for i in 0..<5 {
            try Data(repeating: UInt8(70 + i), count: 2048).write(to: file)
            let t = baseNow.addingTimeInterval(Double(i) * 10.0)
            XCTAssertTrue(LogRotator.rotateIfNeeded(url: file, maxBytes: 1024, keepBackups: 3, maxAge: 3 * 86_400, now: t))
        }

        var timestamped = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            .filter { $0 != "prune.log.old" && $0.hasPrefix("prune.log.") && $0.hasSuffix(".old") }
            .sorted()
        XCTAssertEqual(timestamped.count, 2, "keepBackups=3 时历史时间戳档应裁到 2 份（加 .old 共 3 份）")

        // 把其中 1 份历史档 mtime 设为 4 天前，再触发轮转 → 应按 maxAge=3天清理
        let staleURL = tempDir.appendingPathComponent(timestamped[0])
        let staleDate = baseNow.addingTimeInterval(-4 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: staleDate], ofItemAtPath: staleURL.path)

        try Data(repeating: 80, count: 2048).write(to: file)
        XCTAssertTrue(LogRotator.rotateIfNeeded(
            url: file, maxBytes: 1024, keepBackups: 12, maxAge: 3 * 86_400,
            now: baseNow.addingTimeInterval(60.0)
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleURL.path), "超过 maxAge 的历史归档应被清理")

        timestamped = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            .filter { $0 != "prune.log.old" && $0.hasPrefix("prune.log.") && $0.hasSuffix(".old") }
        XCTAssertEqual(timestamped.count, 2, "未过期历史档 + 本次从 .old 归档的新档共 2 份应保留")
    }
}

// MARK: - P1-1：BLE / LockTick 降噪门控纯函数测试

final class LogThrottleGateTests: XCTestCase {

    func testBLELogChangeGateDeadbandMinIntervalAndHeartbeat() {
        let gate = BLELogChangeGate(rssiDeadband: 2, minInterval: 2.0, heartbeatInterval: 30.0)
        let t0 = Date(timeIntervalSince1970: 1_796_550_000)

        XCTAssertTrue(gate.shouldLog(signature: "connected|true", rssi: -73, now: t0),
                      "首次采样必须放行")
        XCTAssertFalse(gate.shouldLog(signature: "connected|true", rssi: -68, now: t0.addingTimeInterval(1.0)),
                       "即使 RSSI 变化 ≥2dB，未满 minInterval=2s 也应拦截防抖动风暴")
        XCTAssertFalse(gate.shouldLog(signature: "connected|true", rssi: -74, now: t0.addingTimeInterval(2.5)),
                       "仅 1dB 抖动（< 死区 2dB）且签名未变应拦截")
        XCTAssertTrue(gate.shouldLog(signature: "connected|true", rssi: -71, now: t0.addingTimeInterval(2.6)),
                      "满 2s 且 |rssi - lastLoggedRSSI| >= 2dB 应立即放行")
        XCTAssertTrue(gate.shouldLog(signature: "scanning|false", rssi: -71, now: t0.addingTimeInterval(5.0)),
                      "非 RSSI 签名变化且满 2s 应立即放行")
        XCTAssertFalse(gate.shouldLog(signature: "scanning|false", rssi: -71, now: t0.addingTimeInterval(20.0)),
                       "稳态未满 30s 心跳应拦截")
        XCTAssertTrue(gate.shouldLog(signature: "scanning|false", rssi: -71, now: t0.addingTimeInterval(35.0)),
                      "稳态满 30s 应触发心跳放行")
    }

    func testLockTickLogGateSignatureNearAndFarFromThreshold() {
        // 远离阈值（eff >= threshold + 5）：签名不含 eff
        XCTAssertEqual(
            LockTickLogGate.makeSignature(presence: true, hasTimer: false, threshold: -73, effectiveRSSI: -68.0),
            "true|false|-73"
        )
        XCTAssertEqual(
            LockTickLogGate.makeSignature(presence: true, hasTimer: false, threshold: -73, effectiveRSSI: -60.0),
            "true|false|-73"
        )
        // 近阈值（eff < threshold + 5）：签名含整数 eff
        XCTAssertEqual(
            LockTickLogGate.makeSignature(presence: true, hasTimer: false, threshold: -73, effectiveRSSI: -68.1),
            "true|false|-73|-68"
        )

        let gate = LockTickLogGate(heartbeatInterval: 60.0)
        let t0 = Date(timeIntervalSince1970: 1_796_550_000)

        XCTAssertTrue(gate.shouldLog(presence: true, hasTimer: false, threshold: -73, effectiveRSSI: -65.0, now: t0))
        XCTAssertFalse(gate.shouldLog(presence: true, hasTimer: false, threshold: -73, effectiveRSSI: -60.0, now: t0.addingTimeInterval(10.0)),
                       "远离阈值时 eff 变化不触发重打")
        XCTAssertTrue(gate.shouldLog(presence: true, hasTimer: false, threshold: -73, effectiveRSSI: -60.0, now: t0.addingTimeInterval(60.0)),
                      "满 60s 应放行心跳")
        XCTAssertTrue(gate.shouldLog(presence: true, hasTimer: false, threshold: -73, effectiveRSSI: -70.0, now: t0.addingTimeInterval(65.0)),
                      "进入近阈值区间签名含 eff 应立即放行")
        XCTAssertTrue(gate.shouldLog(presence: true, hasTimer: false, threshold: -73, effectiveRSSI: -71.0, now: t0.addingTimeInterval(66.0)),
                      "近阈值整数 eff 变化应立即放行")
        XCTAssertFalse(gate.shouldLog(presence: true, hasTimer: false, threshold: -73, effectiveRSSI: -71.2, now: t0.addingTimeInterval(67.0)),
                       "近阈值同整数 eff 重复调用应抑制")
    }
}

// MARK: - DebugLog（debug.log）

final class DebugLogRotationTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DebugLogRotationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        DebugLog.testLogDirectory = tempDir
        DebugLog.maxFileSize = 1024
    }

    override func tearDownWithError() throws {
        DebugLog.flush()
        DebugLog.testLogDirectory = nil
        DebugLog.maxFileSize = LogRotator.defaultMaxBytes
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    func testRotatesAndKeepsWriting() throws {
        let big = String(repeating: "x", count: 1500)
        DebugLog.log(component: "rotation-test", "big-one-\(big)")
        DebugLog.flush()
        DebugLog.log(component: "rotation-test", "after-rotation-marker")
        DebugLog.flush()

        let log = DebugLog.logFileURL
        let backup = tempDir.appendingPathComponent("debug.log.old")
        XCTAssertEqual(log.path, tempDir.appendingPathComponent("debug.log").path,
                       "测试路径不得落到真实日志目录")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path), "超限后应生成 .old 归档")

        let backupContent = try String(contentsOf: backup, encoding: .utf8)
        let currentContent = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(backupContent.contains("big-one-"), "旧内容应归档到 .old")
        XCTAssertTrue(currentContent.contains("after-rotation-marker"), "轮转后应继续写入新文件")
        XCTAssertFalse(currentContent.contains("big-one-"), "当前文件不应残留已归档内容")
    }
}

// MARK: - timingLog（timing.log）

final class TimingLogRotationTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TimingLogRotationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        configureTimingLogForTesting(directory: tempDir, maxBytes: 1024)
    }

    override func tearDownWithError() throws {
        configureTimingLogForTesting(directory: nil)   // 关闭缓存句柄并恢复真实路径
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    func testRotatesAndKeepsHandleUsable() throws {
        let big = String(repeating: "y", count: 1500)
        timingLog("big-timing-\(big)")
        timingLog("after-rotation-timing")   // 写入前检测到超限 → 先轮转再写入新文件
        flushTimingLogForTesting()

        let log = tempDir.appendingPathComponent("timing.log")
        let backup = tempDir.appendingPathComponent("timing.log.old")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path), "超限后应生成 .old 归档")

        let backupContent = try String(contentsOf: backup, encoding: .utf8)
        let currentContent = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(backupContent.contains("big-timing-"))
        XCTAssertTrue(currentContent.contains("after-rotation-timing"), "轮转后缓存句柄应恢复可写")
        XCTAssertFalse(currentContent.contains("big-timing-"))
    }

    /// Task 18：限流按事件名而非完整消息，动态 RSSI 不得绕过 1 秒窗口
    func testTimingLogThrottlesByEventNameIgnoringDynamicRSSI() throws {
        XCTAssertEqual(timingLogEventKey("event=attemptAutoUnlock rssi=-60.1"), "attemptAutoUnlock")
        XCTAssertEqual(timingLogEventKey("event=unlockSkip reason=x"), "unlockSkip")
        XCTAssertEqual(timingLogEventKey("plain-message rest"), "plain-message")

        timingLog("event=attemptAutoUnlock rssi=-60.1")
        timingLog("event=attemptAutoUnlock rssi=-61.2")
        flushTimingLogForTesting()

        let log = tempDir.appendingPathComponent("timing.log")
        let content = try String(contentsOf: log, encoding: .utf8)
        let count = content.components(separatedBy: "event=attemptAutoUnlock").count - 1
        XCTAssertEqual(count, 1, "同一事件名 1 秒内最多写 1 条，动态 RSSI 不参与限流 key")
    }

    /// P1-2：level=1 与 level=2 使用独立限流 key，避免 L1 失败 1ms 后吞掉 L2 失败日志
    func testTimingLogEventKeyDistinguishesKeystrokeLevels() throws {
        XCTAssertEqual(timingLogEventKey("event=keystrokeLevelFailed level=1"), "keystrokeLevelFailed:1")
        XCTAssertEqual(timingLogEventKey("event=keystrokeLevelFailed level=2"), "keystrokeLevelFailed:2")
        XCTAssertEqual(timingLogEventKey("event=keystrokeLevelSuccess level=2"), "keystrokeLevelSuccess:2")

        timingLog("event=keystrokeLevelFailed level=1")
        timingLog("event=keystrokeLevelFailed level=2")
        flushTimingLogForTesting()

        let log = tempDir.appendingPathComponent("timing.log")
        let content = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(content.contains("event=keystrokeLevelFailed level=1"), "L1 失败日志应落盘")
        XCTAssertTrue(content.contains("event=keystrokeLevelFailed level=2"), "同秒内 L2 失败日志不得被 L1 节流吞掉")
    }
}

// MARK: - TelemetryLogger（shadow_telemetry.csv）

final class TelemetryLogRotationTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TelemetryLogRotationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        TelemetryLogger.shared.testLogDirectory = tempDir
        TelemetryLogger.shared.maxFileSize = 256
    }

    override func tearDownWithError() throws {
        TelemetryLogger.shared.testLogDirectory = nil
        TelemetryLogger.shared.maxFileSize = LogRotator.defaultMaxBytes
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    private func logOne(_ model: String) {
        TelemetryLogger.shared.logSync(
            event: .autoUnlock, deviceModel: model,
            rawRSSI: -60, kalmanRSSI: -60, effectiveRSSI: -60,
            slope: 0, isAnomalous: false)
    }

    func testRotatesToOldAndRewritesHeader() throws {
        for i in 0..<4 { logOne("pad-\(i)") }

        let log = TelemetryLogger.shared.testLogFile
        let backup = tempDir.appendingPathComponent("shadow_telemetry.csv.old")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path), "超限后应生成 .old 归档")

        let backupContent = try String(contentsOf: backup, encoding: .utf8)
        let currentContent = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(backupContent.contains("pad-0"), "最早记录应进入 .old")
        XCTAssertTrue(currentContent.hasPrefix("Timestamp,"), "轮转后的新文件应重写 CSV 表头")
        XCTAssertTrue(currentContent.contains("pad-3"), "轮转后应继续写入新文件")
        XCTAssertFalse(currentContent.contains("pad-0"), "当前文件不应残留已归档记录")
    }
}

// MARK: - ScriptRunner（events.log）

final class ScriptRunnerLogRotationTests: XCTestCase {
    private var tempDir: URL!
    private var runner: ScriptRunner!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScriptRunnerLogRotationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        runner = ScriptRunner(dedupWindow: 0, nowProvider: { Date() })
        runner.testLogDirectory = tempDir
        runner.maxFileSize = 1024
    }

    override func tearDownWithError() throws {
        runner = nil
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    func testEventsLogRotatesToOld() throws {
        let big = String(repeating: "z", count: 1500)
        _ = runner.logEventIfNeeded("big-event", rssi: -50, extraFields: ["pad": big])
        _ = runner.logEventIfNeeded("after-rotation-event", rssi: -60)

        let log = tempDir.appendingPathComponent("events.log")
        let backup = tempDir.appendingPathComponent("events.log.old")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path), "超限后应生成 .old 归档")

        let backupContent = try String(contentsOf: backup, encoding: .utf8)
        let currentContent = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(backupContent.contains("big-event"))
        XCTAssertTrue(currentContent.contains("after-rotation-event"), "轮转后应继续写入新文件")
        XCTAssertFalse(currentContent.contains("big-event"))
    }
}

// MARK: - Task 21：全部日志写入器在 XCTest 下自动隔离

final class TestLogIsolationTests: XCTestCase {

    func testAllLogWritersAutoIsolateFromProductionLogsUnderXCTest() {
        DebugLog.testLogDirectory = nil
        configureTimingLogForTesting(directory: nil)
        TelemetryLogger.shared.testLogDirectory = nil
        ScriptRunner.shared.testLogDirectory = nil

        let prodLogs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/FUnlock").path
        XCTAssertFalse(DebugLog.logDirectory.path.hasPrefix(prodLogs),
                       "DebugLog 测试期不得写生产目录")
        XCTAssertFalse(timingLogDirectory.path.hasPrefix(prodLogs),
                       "timingLog 测试期不得写生产目录")
        XCTAssertFalse(TelemetryLogger.shared.testLogFile.path.hasPrefix(prodLogs),
                       "TelemetryLogger 测试期不得写生产目录")
        XCTAssertTrue(ScriptRunner.shared.eventsLogURL?.path.contains(FileManager.default.temporaryDirectory.path) == true,
                      "ScriptRunner 测试期应写临时目录")
    }

    func testBundleGuardInstallsLockActionOverrideBeforeEachCase() {
        // TestBundleGuard 在每个用例开始前确保锁屏动作已被 no-op 拦截
        XCTAssertNotNil(SystemInteractionService.lockActionOverride,
                        "测试用例开始前必须已安装 lockActionOverride 防止真实锁屏")
    }
}
