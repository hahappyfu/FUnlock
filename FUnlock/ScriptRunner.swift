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
        var line = "\(ts) | \(event) | RSSI: \(rssiStr)"
        let sorted = extraFields.sorted { $0.key < $1.key }
        for (key, value) in sorted {
            line += " | \(key)=\(value)"
        }
        return line + "\n"
    }

    private func writeLine(_ line: String) {
        lock.lock()
        defer { lock.unlock() }

        guard let logFile = eventsLogURL else { return }
        try? FileManager.default.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)

        // 滚动：在锁内执行，保证轮转与写入互斥
        LogRotator.rotateIfNeeded(url: logFile, maxBytes: maxFileSize)

        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logFile.path) {
                if let handle = try? FileHandle(forWritingTo: logFile) {
                    handle.seekToEndOfFile()
                    handle.write(data)
                    handle.closeFile()
                }
            } else {
                try? data.write(to: logFile)
            }
        }
    }

    // MARK: - Event Logging (Legacy)

    /// Append an event to ~/Library/Application Support/FUnlock/events.log
    func logEvent(_ event: String, rssi: Int? = nil) {
        let line = buildEventLine(event, rssi: rssi, extraFields: [:])
        writeLine(line)
    }

    // MARK: - User Script Execution

    /// Run the user's ~/Library/Application Scripts/FUnlock/event script with context args
    func runScript(_ arg: String, rssi: Int? = nil, deviceName: String? = nil, uuid: UUID? = nil) {
        // 测试进程禁止执行真实用户脚本：单测绝不产生副作用
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard let directory = try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return }
        let file = directory.appendingPathComponent("event")
        // 缺失/不可执行时直接返回，避免 Process 启动失败与日志噪声
        guard FileManager.default.isExecutableFile(atPath: file.path) else { return }
        let process = Process()
        process.executableURL = file
        var args = [arg]
        if let r = rssi { args.append(String(r)) }
        if let name = deviceName { args.append(name) }
        args.append(makeFormatter("yyyy-MM-dd'T'HH:mm:ss").string(from: Date()))
        process.arguments = args
        try? process.run()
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

    func runShortcut(named name: String) {
        guard !isTesting else { return }
        queue.async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", name]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            do {
                try process.run()
            } catch {
                AppLog.error(.app, "shortcutRunFailed", [("name", name), ("error", "\(error)")])
                return
            }
            if done.wait(timeout: .now() + 10) == .timedOut {
                process.terminate()
                AppLog.error(.app, "shortcutTimeout", [("name", name)])
                return
            }
            if process.terminationStatus != 0 {
                let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(),
                                    encoding: .utf8) ?? ""
                AppLog.error(.app, "shortcutRunExit", [
                    ("name", name),
                    ("status", "\(process.terminationStatus)"),
                    ("output", output)
                ])
            }
        }
    }

    /// 校验快捷指令是否存在（`shortcuts list` 精确匹配），结果回主线程。
    func validateShortcut(named name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isTesting else { return false }
        return await withCheckedContinuation { continuation in
            queue.async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                process.arguments = ["list"]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = Pipe()
                let done = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in done.signal() }
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: false)
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if done.wait(timeout: .now() + 10) == .timedOut { process.terminate() }
                let names = String(data: data, encoding: .utf8)?
                    .components(separatedBy: .newlines) ?? []
                let found = names.contains { $0.trimmingCharacters(in: .whitespaces) == trimmed }
                continuation.resume(returning: found)
            }
        }
    }
}
