import Foundation

/// Event logging (events.log) and user script execution (event script)
/// @unchecked Sendable 依据：lastLogTime 与文件写入由 NSLock 保护（testLogDirectory 等钩子仅测试使用）
final class ScriptRunner: @unchecked Sendable {
    static let shared = ScriptRunner()
    private init() { nowProvider = { Date() } }

    // MARK: - Dedup & Extension Fields

    private var dedupWindow: TimeInterval = 3.0
    private var nowProvider: () -> Date
    private var lastLogTime: [String: Date] = [:]
    private let lock = NSLock()
    private let execQueue = DispatchQueue(label: "com.funlock.scriptrunner.exec", qos: .utility)

    /// 测试覆盖：非 nil 时写该目录下的 events.log，避免污染真实日志
    var testLogDirectory: URL?
    /// 事件日志单文件滚动上限（测试可调小）
    var maxFileSize: UInt64 = LogRotator.defaultMaxBytes

    /// events.log 完整路径（诊断导出引用单源；测试目录重定向时自动跟随），无法定位时为 nil
    var eventsLogURL: URL? {
        if let testDir = testLogDirectory {
            return testDir.appendingPathComponent("events.log")
        }
        // 测试进程自动隔离：绝不写用户生产日志
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("FUnlock-TestLogs", isDirectory: true)
                .appendingPathComponent("events.log")
        }
        guard let dir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
        return dir.appendingPathComponent("FUnlock", isDirectory: true).appendingPathComponent("events.log")
    }

    /// 局部构造 DateFormatter：DateFormatter 非线程安全，避免共享静态实例跨线程使用
    private func makeFormatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    /// 便利初始化器，用于测试或自定义去重窗口
    init(dedupWindow: TimeInterval, nowProvider: @escaping () -> Date, testLogDirectory: URL? = ScriptRunner.shared.testLogDirectory) {
        self.dedupWindow = dedupWindow
        self.nowProvider = nowProvider
        self.testLogDirectory = testLogDirectory
    }

    private var now: Date { nowProvider() }

    /// 记录事件（带去重），返回 true 表示实际写入，false 表示在窗口内被跳过
    @discardableResult
    func logEventIfNeeded(_ event: String, rssi: Int? = nil, extraFields: [String: String] = [:]) -> Bool {
        let currentTime = now
        lock.lock()
        if let last = lastLogTime[event], currentTime.timeIntervalSince(last) < dedupWindow {
            lock.unlock()
            return false
        }
        lastLogTime[event] = currentTime
        lock.unlock()
        let line = buildEventLine(event, rssi: rssi, extraFields: extraFields)
        writeLine(line)
        return true
    }

    /// 构建日志行，格式：timestamp | event | RSSI: value [| key=value ...]
    func buildEventLine(_ event: String, rssi: Int?, extraFields: [String: String]) -> String {
        let rssiStr = rssi.map { String($0) } ?? "N/A"
        let ts = makeFormatter("yyyy-MM-dd HH:mm:ss.SSS").string(from: now)
        let safeEvent = Self.sanitizeLogValue(event)
        var line = "\(ts) | \(safeEvent) | RSSI: \(rssiStr)"
        let sorted = extraFields.sorted { $0.key < $1.key }
        for (key, value) in sorted {
            line += " | \(Self.sanitizeLogValue(key))=\(Self.sanitizeLogValue(value))"
        }
        return line + "\n"
    }

    private static func sanitizeLogValue(_ value: String) -> String {
        String(value.replacingOccurrences(of: "[\r\n\u{0000}-\u{001f}]", with: " ", options: .regularExpression).prefix(4096))
    }

    private func writeLine(_ line: String) {
        guard let logFile = eventsLogURL else { return }
        let fileSizeLimit = maxFileSize
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        LogRotator.rotateIfNeeded(url: logFile, maxBytes: fileSizeLimit)
        guard let data = line.data(using: .utf8) else { return }
        do {
            if fm.fileExists(atPath: logFile.path) {
                let handle = try FileHandle(forWritingTo: logFile)
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: logFile, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logFile.path)
            }
        } catch {
            AppLog.error(.app, "eventsLogWriteFailed", [("error", error.localizedDescription)])
        }
    }

    // MARK: - Event Logging (Legacy)

    /// Append an event to ~/Library/Application Support/FUnlock/events.log
    func logEvent(_ event: String, rssi: Int? = nil) {
        let line = buildEventLine(event, rssi: rssi, extraFields: [:])
        writeLine(line)
    }

    // MARK: - User Script Execution

    /// 安全校验用户脚本：必须为普通文件（非符号链接）、当前用户属主、无组/全局写权限，且可执行。
    static func isSafeUserScript(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        let isRegular = (st.st_mode & S_IFMT) == S_IFREG
        let ownedByCurrentUser = st.st_uid == getuid()
        let noGroupOrWorldWrite = (st.st_mode & (S_IWGRP | S_IWOTH)) == 0
        let userExecutable = (st.st_mode & S_IXUSR) != 0
        return isRegular && ownedByCurrentUser && noGroupOrWorldWrite && userExecutable
    }

    /// Run the user's ~/Library/Application Scripts/FUnlock/event script with fixed positional context args
    func runScript(_ arg: String, rssi: Int? = nil, deviceName: String? = nil, uuid: UUID? = nil) {
        // 测试进程禁止执行真实用户脚本：单测绝不产生副作用
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard let directory = try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return }
        let file = directory.appendingPathComponent("event")
        guard Self.isSafeUserScript(at: file) else { return }
        let ts = makeFormatter("yyyy-MM-dd'T'HH:mm:ss").string(from: Date())
        let args = [
            Self.sanitizeLogValue(arg),
            rssi.map(String.init) ?? "N/A",
            Self.sanitizeLogValue(deviceName ?? ""),
            ts,
        ]
        execQueue.async {
            let process = Process()
            process.executableURL = file
            process.arguments = args
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            do {
                try process.run()
            } catch {
                AppLog.error(.app, "userScriptRunFailed", [("error", error.localizedDescription)])
                return
            }
            if done.wait(timeout: .now() + 10) == .timedOut {
                process.terminate()
                AppLog.error(.app, "userScriptTimeout", [("event", args.first ?? "")])
            }
        }
    }
}

// MARK: - 快捷指令执行器

/// 零代码自动化：`/usr/bin/shortcuts run`。串行 utility queue、10s 超时、XCTest 下 no-op，
/// 绝不阻塞解锁主路径。
/// @unchecked Sendable 依据：全部进程操作在串行 queue 内执行，无可变共享状态
final class AutomationActionRunner: @unchecked Sendable {
    static let shared = AutomationActionRunner()
    private init() {}

    private let queue = DispatchQueue(label: "com.funlock.shortcuts", qos: .utility)
    private var isTesting: Bool { NSClassFromString("XCTestCase") != nil }

    /// 按事件名执行已配置的快捷指令
    func run(event: String) {
        let key: String
        switch event {
        case "unlocked": key = "shortcutOnUnlocked"
        case "away": key = "shortcutOnAway"
        case "lost": key = "shortcutOnLost"
        case "intruded": key = "shortcutOnIntruded"
        default: return
        }
        let name = (ConfigStore.shared.string(forKey: key) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        runShortcut(named: name)
    }

    static func isValidShortcutName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("-") && !trimmed.contains("\n") && !trimmed.contains("\r")
    }

    private func runProcessWithTimeout(executable: String, arguments: [String], timeout: TimeInterval = 10) -> (status: Int32, output: Data, timedOut: Bool)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }

        // 并发排空 pipe 避免 >64KB 死锁，同时不阻塞 timeout 判定
        var outputData = Data()
        let drainGroup = DispatchGroup()
        drainGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outputData = pipe.fileHandleForReading.readDataToEndOfFile()
            drainGroup.leave()
        }

        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            process.terminate()
        }
        _ = drainGroup.wait(timeout: .now() + 2)
        return (process.terminationStatus, outputData, timedOut)
    }

    func runShortcut(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isTesting, Self.isValidShortcutName(trimmed) else { return }
        queue.async {
            guard let result = self.runProcessWithTimeout(
                executable: "/usr/bin/shortcuts",
                arguments: ["run", trimmed]
            ) else {
                AppLog.error(.app, "shortcutRunFailed", [("name", trimmed)])
                return
            }
            if result.timedOut {
                AppLog.error(.app, "shortcutTimeout", [("name", trimmed)])
                return
            }
            if result.status != 0 {
                let output = String(data: result.output, encoding: .utf8) ?? ""
                AppLog.error(.app, "shortcutRunExit", [
                    ("name", trimmed),
                    ("status", "\(result.status)"),
                    ("outputPrefix", String(output.prefix(200)))
                ])
            }
        }
    }

    /// 校验快捷指令是否存在（`shortcuts list` 精确匹配），结果回主线程。
    func validateShortcut(named name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidShortcutName(trimmed), !isTesting else { return false }
        return await withCheckedContinuation { continuation in
            queue.async {
                guard let result = self.runProcessWithTimeout(
                    executable: "/usr/bin/shortcuts",
                    arguments: ["list"]
                ), !result.timedOut, result.status == 0 else {
                    continuation.resume(returning: false)
                    return
                }
                let names = String(data: result.output, encoding: .utf8)?
                    .components(separatedBy: .newlines) ?? []
                let found = names.contains { $0.trimmingCharacters(in: .whitespaces) == trimmed }
                continuation.resume(returning: found)
            }
        }
    }
}
