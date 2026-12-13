import Foundation

enum DebugLog {
    static var path: String { logFileURL.path }

    /// 测试覆盖：非 nil 时写该目录，避免污染用户真实日志
    nonisolated(unsafe) static var testLogDirectory: URL?
    /// 单文件滚动上限（测试可调小）
    nonisolated(unsafe) static var maxFileSize: UInt64 = LogRotator.defaultMaxBytes
    /// 多档保留策略：最新 `.old` + 历史时间戳档，默认最多 12 份 / 保留 3 天
    nonisolated(unsafe) static var keepBackups: Int = 12
    nonisolated(unsafe) static var maxBackupAge: TimeInterval = 3 * 24 * 60 * 60

    static var logDirectory: URL {
        if let testDir = testLogDirectory { return testDir }
        // 测试进程自动隔离：绝不写用户生产日志
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("FUnlock-TestLogs", isDirectory: true)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Logs/FUnlock")
    }

    static var logFileURL: URL {
        logDirectory.appendingPathComponent("debug.log")
    }

    private static let queue = DispatchQueue(label: "com.funlock.debugLog", qos: .utility)
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func log(component: String, _ message: String) {
        // 入队前捕获路径与阈值，避免后续配置变更影响已排队的写入
        let url = logFileURL
        let maxSize = maxFileSize
        let backups = keepBackups
        let maxAge = maxBackupAge
        queue.async {
            let ts = dateFormatter.string(from: Date())
            let line = "[\(ts)] [\(component)] \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )

            // 滚动：在串行队列内执行，天然与写入互斥；仅 DebugLog 启用多档保留
            LogRotator.rotateIfNeeded(url: url, maxBytes: maxSize, keepBackups: backups, maxAge: maxAge)

            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(
                    atPath: url.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                // 用 Swift throwing API：ObjC 异常（磁盘满/句柄失效）不再可能崩溃进程
                do {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                    try handle.close()
                } catch {
                    try? handle.close()
                }
            }
        }
    }

    /// 同步刷盘（关键路径崩溃前调用）
    static func flush() {
        queue.sync {}
    }
}
