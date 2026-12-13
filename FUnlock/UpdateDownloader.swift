import Foundation

/// @unchecked Sendable 依据：任务与状态回调仅在主队列访问（delegateQueue = .main）
final class UpdateDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum State: Equatable {
        case idle
        case downloading(progress: Double)
        case completed(URL)   // 解压后的 FUnlock.app 路径
        case failed(String)   // 错误描述
    }

    var onStateChange: ((State) -> Void)?

    private var downloadTask: URLSessionDownloadTask?
    private var session: URLSession?
    private var tempDir: URL = UpdateDownloader.makeUpdateDirectory()
    private var targetVersion: String = ""
    static let maxZipSizeBytes: Int64 = 100 * 1024 * 1024

    enum DownloadError: LocalizedError {
        case invalidVersion
        case httpStatusError(Int)
        case archiveTooLarge
        case unzipFailed
        case bundleIdMismatch
        case versionDowngrade
        case appNotFound

        var errorDescription: String? {
            switch self {
            case .invalidVersion: return t("update_err_invalid_version")
            case .httpStatusError(let code): return String(format: t("update_err_http_status"), code)
            case .archiveTooLarge: return t("update_err_archive_too_large")
            case .unzipFailed: return t("update_err_unzip_failed")
            case .bundleIdMismatch: return t("update_err_bundle_mismatch")
            case .versionDowngrade: return t("update_err_version_downgrade")
            case .appNotFound: return t("update_err_app_not_found")
            }
        }
    }

    // MARK: - 纯函数（供单元测试）

    /// 严格校验语义版本号（防止 tag_name 含路径穿越/URL 注入或非数字导致异常）
    static func isValidVersion(_ version: String) -> Bool {
        version.range(of: #"^\d+(\.\d+){1,3}$"#, options: .regularExpression) != nil
    }

    static func makeSafeDownloadURL(version: String) -> URL? {
        guard isValidVersion(version) else { return nil }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "github.com"
        comps.path = "/hahappyfu/FUnlock/releases/download/v\(version)/FUnlock.zip"
        return comps.url
    }

    static func makeDownloadURL(version: String) -> URL {
        makeSafeDownloadURL(version: version)
            ?? URL(string: "https://github.com/hahappyfu/FUnlock/releases")!
    }

    /// 私有临时目录：每次调用独立 UUID，避免固定路径竞态与多用户权限漏洞
    static func makeUpdateDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("FUnlock-update-\(UUID().uuidString)")
    }

    /// 校验解压后 app 的 Bundle ID 与当前运行实例一致（防恶意换装）
    static func bundleIdMatches(expected: String, plistURL: URL) -> Bool {
        guard let plist = NSDictionary(contentsOf: plistURL),
              let bundleId = plist["CFBundleIdentifier"] as? String else {
            return false
        }
        return bundleId.caseInsensitiveCompare(expected) == .orderedSame
    }

    /// 校验解压后 app 的版本号严格高于当前版本（防降级回滚攻击）
    static func isVersionUpgrade(
        plistURL: URL,
        currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    ) -> Bool {
        guard let plist = NSDictionary(contentsOf: plistURL),
              let downloaded = plist["CFBundleShortVersionString"] as? String,
              isValidVersion(downloaded) else {
            return false
        }
        guard let currentVersion, isValidVersion(currentVersion) else {
            return false
        }
        return UpdateChecker.compareVersions(downloaded, currentVersion) == .orderedDescending
    }

    func download(version: String) {
        cancel()
        guard Self.isValidVersion(version), let url = Self.makeSafeDownloadURL(version: version) else {
            onStateChange?(.failed(DownloadError.invalidVersion.localizedDescription))
            return
        }
        targetVersion = version

        // 每次下载使用独立的私有临时目录，杜绝 /tmp 固定路径竞态与多用户权限漏洞
        tempDir = UpdateDownloader.makeUpdateDirectory()
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        downloadTask = session?.downloadTask(with: url)
        downloadTask?.resume()

        onStateChange?(.downloading(progress: 0))
    }

    func cancel() {
        downloadTask?.cancel()
        downloadTask = nil
        session?.invalidateAndCancel()
        session = nil
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// 下载结束（成功/失败）后释放 URLSession，避免 session 与 delegate 循环持有
    private func finishSession() {
        session?.finishTasksAndInvalidate()
        session = nil
        downloadTask = nil
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finishSession()
            try? FileManager.default.removeItem(at: tempDir)
            DispatchQueue.main.async {
                self.onStateChange?(.failed(DownloadError.httpStatusError(http.statusCode).localizedDescription))
            }
            return
        }
        // URLSession 会在本回调返回后立即删除临时文件：必须在返回前同步移动。
        let zipPath = tempDir.appendingPathComponent("FUnlock.zip")
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: zipPath)
        } catch {
            finishSession()
            try? FileManager.default.removeItem(at: tempDir)
            DispatchQueue.main.async {
                self.onStateChange?(.failed(error.localizedDescription))
            }
            return
        }
        // 文件已落盘，后续不再需要网络会话
        finishSession()
        let activeTempDir = tempDir
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: zipPath.path)
                let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard fileSize > 0, fileSize <= Self.maxZipSizeBytes else {
                    throw DownloadError.archiveTooLarge
                }

                // 解压
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                process.arguments = ["-o", zipPath.path, "-d", activeTempDir.path]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()

                guard process.terminationStatus == 0 else {
                    throw DownloadError.unzipFailed
                }

                // 校验 FUnlock.app 存在、Bundle ID 一致且禁止版本降级
                let appPath = activeTempDir.appendingPathComponent("FUnlock.app")
                guard FileManager.default.fileExists(atPath: appPath.path) else {
                    throw DownloadError.appNotFound
                }

                let plistPath = appPath.appendingPathComponent("Contents/Info.plist")
                let expectedBundleId = Bundle.main.bundleIdentifier ?? "com.fuhahah.Funlock"
                guard UpdateDownloader.bundleIdMatches(expected: expectedBundleId, plistURL: plistPath) else {
                    throw DownloadError.bundleIdMismatch
                }
                guard UpdateDownloader.isVersionUpgrade(plistURL: plistPath) else {
                    throw DownloadError.versionDowngrade
                }

                // 清理 zip 文件
                try? FileManager.default.removeItem(at: zipPath)

                DispatchQueue.main.async {
                    self.onStateChange?(.completed(appPath))
                }
            } catch {
                try? FileManager.default.removeItem(at: activeTempDir)
                DispatchQueue.main.async {
                    self.onStateChange?(.failed(error.localizedDescription))
                }
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > Self.maxZipSizeBytes ||
            (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > Self.maxZipSizeBytes) {
            cancel()
            DispatchQueue.main.async { [weak self] in
                self?.onStateChange?(.failed(DownloadError.archiveTooLarge.localizedDescription))
            }
            return
        }
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(.downloading(progress: progress))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finishSession()
        guard let error = error else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(.failed(error.localizedDescription))
        }
    }
}
