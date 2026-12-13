// TelemetryLogger.swift
// 形子模式数据采集：记录解锁/锁屏/异常事件，落盘 CSV 供后续智能调参

import Foundation

/// 形子模式遥测事件类型
enum TelemetryEvent: String {
    case autoUnlock = "auto_unlock"
    case autoLock = "auto_lock"
    case abnormalAlert = "abnormal_alert"
}

/// 单条遥测记录
struct TelemetryRecord {
    let timestamp: Date
    let eventType: TelemetryEvent
    let deviceModel: String?
    let rawRSSI: Int
    let kalmanRSSI: Double
    let effectiveRSSI: Double
    let slope: Double
    let isAnomalous: Bool
    let result: String
    let durationMs: Double?
    let injectTime: Date?
    let confirmTime: Date?
}

/// 形子模式遥测日志单例
/// 监听 FUnManager 的真实动作，异步追加写入 CSV 文件
/// @unchecked Sendable 依据：落盘经串行 queue，测试钩子仅 @testable 使用
final class TelemetryLogger: @unchecked Sendable {
    static let shared = TelemetryLogger()
    private init() {
        ensureDirectory()
    }

    // MARK: - 测试支持（仅 @testable import 可见）

    /// 测试用日志目录（nil = 使用真实路径）
    var testLogDirectory: URL?
    /// 测试用日志文件（自动从 testLogDirectory 推导，未设置时回退到真实路径）
    var testLogFile: URL {
        if let testDir = testLogDirectory {
            return testDir.appendingPathComponent("shadow_telemetry.csv")
        }
        // 测试进程自动隔离：绝不写用户生产日志
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("FUnlock-TestLogs", isDirectory: true)
                .appendingPathComponent("shadow_telemetry.csv")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Logs/FUnlock/shadow_telemetry.csv")
    }

    /// 同步写入（测试专用；调度至串行 queue 确保 csvFormatter 与落盘互斥）
    func logSync(event: TelemetryEvent,
                 deviceModel: String?,
                 rawRSSI: Int,
                 kalmanRSSI: Double,
                 effectiveRSSI: Double,
                 slope: Double,
                 isAnomalous: Bool,
                 result: String = "N/A",
                 durationMs: Double? = nil,
                 injectTime: Date? = nil,
                 confirmTime: Date? = nil) {
        let record = makeRecord(event: event, deviceModel: deviceModel, rawRSSI: rawRSSI,
                                kalmanRSSI: kalmanRSSI, effectiveRSSI: effectiveRSSI,
                                slope: slope, isAnomalous: isAnomalous, result: result,
                                durationMs: durationMs, injectTime: injectTime, confirmTime: confirmTime)
        queue.sync {
            self.writeRecord(record)
        }
    }

    // MARK: - 配置

    /// 单文件滚动上限（测试可调小）
    var maxFileSize: UInt64 = LogRotator.defaultMaxBytes
    private let queue = DispatchQueue(label: "com.funlock.telemetry", qos: .utility)

    private static let csvFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    // MARK: - 文件路径

    private var logDirectory: URL {
        if let testDir = testLogDirectory { return testDir }
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("FUnlock-TestLogs", isDirectory: true)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Logs/FUnlock")
    }

    private var logFile: URL {
        testLogFile
    }

    // MARK: - 公开接口

    /// 记录一条遥测事件（线程安全，异步落盘）
    func log(event: TelemetryEvent,
             deviceModel: String?,
             rawRSSI: Int,
             kalmanRSSI: Double,
             effectiveRSSI: Double,
             slope: Double,
             isAnomalous: Bool,
             result: String = "N/A",
             durationMs: Double? = nil,
             injectTime: Date? = nil,
             confirmTime: Date? = nil) {
        let record = makeRecord(event: event, deviceModel: deviceModel, rawRSSI: rawRSSI,
                                kalmanRSSI: kalmanRSSI, effectiveRSSI: effectiveRSSI,
                                slope: slope, isAnomalous: isAnomalous, result: result,
                                durationMs: durationMs, injectTime: injectTime, confirmTime: confirmTime)
        queue.async { [weak self] in
            self?.writeRecord(record)
        }
    }

    // MARK: - 内部实现

    private func makeRecord(event: TelemetryEvent, deviceModel: String?, rawRSSI: Int,
                            kalmanRSSI: Double, effectiveRSSI: Double, slope: Double,
                            isAnomalous: Bool, result: String, durationMs: Double?,
                            injectTime: Date?, confirmTime: Date?) -> TelemetryRecord {
        TelemetryRecord(timestamp: Date(), eventType: event, deviceModel: deviceModel,
                        rawRSSI: rawRSSI, kalmanRSSI: kalmanRSSI, effectiveRSSI: effectiveRSSI,
                        slope: slope, isAnomalous: isAnomalous, result: result,
                        durationMs: durationMs, injectTime: injectTime, confirmTime: confirmTime)
    }

    static func escapeCSV(_ field: String) -> String {
        // 防 CSV 公式注入（= / + / - / @ / \t / \r 前置单引号）并剥离控制回车避免破坏行结构
        let cleaned = field.replacingOccurrences(of: "[\r\n]", with: " ", options: .regularExpression)
        let formulaSafe: String
        if let first = cleaned.first, ["=", "+", "-", "@", "\t"].contains(first) {
            formulaSafe = "'" + cleaned
        } else {
            formulaSafe = cleaned
        }
        guard formulaSafe.contains(",") || formulaSafe.contains("\"") else { return formulaSafe }
        return "\"\(formulaSafe.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private func ensureDirectory() {
        try? FileManager.default.createDirectory(
            at: logDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    /// 同步写入单条记录（在 utility 队列上调用）
    private func writeRecord(_ record: TelemetryRecord) {
        ensureDirectory()
        // 容量滚动：超过 5MB 时把当前 CSV 归档为 .old（覆盖旧备份），新文件重写表头
        LogRotator.rotateIfNeeded(url: logFile, maxBytes: maxFileSize)

        // 首次写入：创建文件并写 CSV 表头
        writeHeaderIfNeeded()

        // 格式化数据行
        let formatter = Self.csvFormatter
        let ts = formatter.string(from: record.timestamp)
        let model = Self.escapeCSV(record.deviceModel ?? "unknown")
        let safeResult = Self.escapeCSV(record.result)
        let durationStr: String
        if let d = record.durationMs {
            durationStr = String(format: "%.2f", d)
        } else {
            durationStr = "N/A"
        }
        let injectStr = record.injectTime.map { formatter.string(from: $0) } ?? "N/A"
        let confirmStr = record.confirmTime.map { formatter.string(from: $0) } ?? "N/A"
        let line = "\(ts),\(record.eventType.rawValue),\(model),\(record.rawRSSI),\(String(format: "%.2f", record.kalmanRSSI)),\(String(format: "%.2f", record.effectiveRSSI)),\(String(format: "%.4f", record.slope)),\(record.isAnomalous),\(safeResult),\(durationStr),\(injectStr),\(confirmStr)\n"

        guard let data = line.data(using: .utf8) else { return }

        do {
            if FileManager.default.fileExists(atPath: logFile.path) {
                let handle = try FileHandle(forWritingTo: logFile)
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: logFile, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logFile.path)
            }
        } catch {
            AppLog.error(.app, "telemetryWriteFailed", [("error", error.localizedDescription)])
        }
    }

    /// 写入 CSV 表头（文件不存在或为空时，含滚动后的新文件）
    private func writeHeaderIfNeeded() {
        let size = (try? FileManager.default.attributesOfItem(atPath: logFile.path))?[.size] as? UInt64 ?? 0
        guard size == 0 else { return }
        let header = "Timestamp,Event_Type,Device_Model,Raw_RSSI,Kalman_RSSI,Effective_RSSI,Slope,Is_Anomalous,Result,Duration_ms,InjectTime,ConfirmTime\n"
        if let data = header.data(using: .utf8) {
            try? data.write(to: logFile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logFile.path)
        }
    }
}
