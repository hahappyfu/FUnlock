// UpdateDownloader/UpdateInstaller 更新链测试(Wave 2 Agent A 填充)
import XCTest
@testable import FUnlock

/// 更新链单元测试:URL/临时目录构造、bundleId 防换装校验、TeamId 解析、
/// 安装脚本结构、semver 比较、delegate 进度/失败回调与 24h 节流。
/// 只测纯逻辑与 delegate 回调,不发真实网络请求、不执行安装脚本。
@MainActor
final class UpdateChainTests: XCTestCase {

    // MARK: - UpdateDownloader.makeDownloadURL

    func testMakeDownloadURLBuildsGitHubReleaseURL() {
        let url = UpdateDownloader.makeDownloadURL(version: "1.2.3")
        XCTAssertEqual(
            url.absoluteString,
            "https://github.com/hahappyfu/FUnlock/releases/download/v1.2.3/FUnlock.zip"
        )
    }

    // MARK: - UpdateDownloader.makeUpdateDirectory

    func testMakeUpdateDirectoryIsUniquePrivateTempPath() {
        let a = UpdateDownloader.makeUpdateDirectory()
        let b = UpdateDownloader.makeUpdateDirectory()
        XCTAssertTrue(a.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        XCTAssertTrue(a.lastPathComponent.hasPrefix("FUnlock-update-"))
        XCTAssertNotEqual(a, b, "每次调用必须是独立 UUID 目录")
    }

    func testMakeUpdateDirectoryIsCreatable() throws {
        let dir = UpdateDownloader.makeUpdateDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }

    // MARK: - UpdateDownloader.bundleIdMatches(防恶意换装校验)

    /// 在临时目录造一个假 app bundle(Contents/Info.plist),返回 app 路径
    private func makeFakeApp(bundleId: String?) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpdateChainTests-\(UUID().uuidString)", isDirectory: true)
        let appDir = root.appendingPathComponent("FUnlock.app", isDirectory: true)
        let contents = appDir.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var plist: [String: Any] = [:]
        if let bundleId { plist["CFBundleIdentifier"] = bundleId }
        try (plist as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return appDir
    }

    func testBundleIdMatchesAcceptsCaseInsensitiveMatch() throws {
        let app = try makeFakeApp(bundleId: "COM.FUHAHAH.FUNLOCK")
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        XCTAssertTrue(UpdateDownloader.bundleIdMatches(expected: "com.fuhahah.Funlock", plistURL: plistURL))
    }

    func testBundleIdMatchesRejectsDifferentBundleId() throws {
        let app = try makeFakeApp(bundleId: "com.evil.hijack")
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        XCTAssertFalse(UpdateDownloader.bundleIdMatches(expected: "com.fuhahah.Funlock", plistURL: plistURL))
    }

    func testBundleIdMatchesRejectsMissingPlist() {
        XCTAssertFalse(UpdateDownloader.bundleIdMatches(
            expected: "com.fuhahah.Funlock",
            plistURL: URL(fileURLWithPath: "/nonexistent/UpdateChainTests/Info.plist")
        ))
    }

    func testBundleIdMatchesRejectsPlistWithoutBundleIdKey() throws {
        let app = try makeFakeApp(bundleId: nil)
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        XCTAssertFalse(UpdateDownloader.bundleIdMatches(expected: "com.fuhahah.Funlock", plistURL: plistURL))
    }

    // MARK: - UpdateDownloader delegate 回调(进度 / 失败)

    func testDidWriteDataReportsProgress() {
        let downloader = UpdateDownloader()
        var states: [UpdateDownloader.State] = []
        let exp = expectation(description: "progress state fires")
        downloader.onStateChange = { state in
            states.append(state)
            if case .downloading = state { exp.fulfill() }
        }
        downloader.urlSession(.shared, downloadTask: makeFakeDownloadTask(),
                              didWriteData: 50, totalBytesWritten: 50, totalBytesExpectedToWrite: 100)
        wait(for: [exp], timeout: 2)
        guard case .downloading(let progress) = states.first else {
            return XCTFail("期望 .downloading,实际 \(states)")
        }
        XCTAssertEqual(progress, 0.5, accuracy: 0.0001)
    }

    func testDidWriteDataIgnoresZeroExpectedBytes() {
        let downloader = UpdateDownloader()
        let exp = expectation(description: "totalBytesExpectedToWrite=0 不应发状态")
        exp.isInverted = true
        downloader.onStateChange = { _ in exp.fulfill() }
        downloader.urlSession(.shared, downloadTask: makeFakeDownloadTask(),
                              didWriteData: 50, totalBytesWritten: 50, totalBytesExpectedToWrite: 0)
        wait(for: [exp], timeout: 0.3)
    }

    func testDidCompleteWithErrorReportsFailure() {
        let downloader = UpdateDownloader()
        var states: [UpdateDownloader.State] = []
        let exp = expectation(description: "failed state fires")
        downloader.onStateChange = { state in
            states.append(state)
            exp.fulfill()
        }
        let error = NSError(domain: "UpdateChainTests", code: 42,
                            userInfo: [NSLocalizedDescriptionKey: "网络中断"])
        downloader.urlSession(.shared, task: makeFakeURLSessionTask(), didCompleteWithError: error)
        wait(for: [exp], timeout: 2)
        XCTAssertEqual(states.first, .failed("网络中断"))
    }

    func testDidCompleteWithoutErrorEmitsNothing() {
        let downloader = UpdateDownloader()
        let exp = expectation(description: "无 error 的完成回调不应发状态")
        exp.isInverted = true
        downloader.onStateChange = { _ in exp.fulfill() }
        downloader.urlSession(.shared, task: makeFakeURLSessionTask(), didCompleteWithError: nil)
        wait(for: [exp], timeout: 0.3)
    }

    // MARK: - UpdateInstaller.parseTeamId

    func testParseTeamIdExtractsFromCodesignOutput() {
        let output = """
        Executable=/tmp/FUnlock.app/Contents/MacOS/FUnlock
        Identifier=com.fuhahah.Funlock
        Format=app bundle with Mach-O thin (arm64)
        CodeDirectory v=20500 size=1234 flags=0x10000(runtime) hashes=10+5 location=embedded
        TeamIdentifier=ABC123XYZ9
        """
        XCTAssertEqual(UpdateInstaller.parseTeamId(fromOutput: output), "ABC123XYZ9")
    }

    func testParseTeamIdReturnsNilWhenLineMissing() {
        XCTAssertNil(UpdateInstaller.parseTeamId(fromOutput: "Identifier=com.foo\nHashes=123"))
    }

    func testParseTeamIdReturnsNilForWhitespaceOnlyValue() {
        // 空值守卫的真实可达路径:纯空白值 trim 后为空 → nil
        XCTAssertNil(UpdateInstaller.parseTeamId(fromOutput: "TeamIdentifier=   "))
    }

    func testParseTeamIdReturnsNilForBareEquals() {
        // 修复(2026-09-28):"TeamIdentifier="(空值)必须返回 nil——此前 split 丢弃末尾空段
        // 使 .last 取到标签串 "TeamIdentifier",两侧都未签名时会双空比较误报匹配
        XCTAssertNil(UpdateInstaller.parseTeamId(fromOutput: "TeamIdentifier="))
    }

    func testParseTeamIdTrimsWhitespace() {
        XCTAssertEqual(UpdateInstaller.parseTeamId(fromOutput: "TeamIdentifier=  ABC123  "), "ABC123")
    }

    // MARK: - UpdateInstaller.makeInstallScript(只断言脚本结构,不执行)

    func testMakeInstallScriptStagesAtomicSwapAndCleansUp() throws {
        let appPath = URL(fileURLWithPath: "/tmp/FUnlock-update-abc/FUnlock.app")
        let script = UpdateInstaller.makeInstallScript(appPath: appPath)

        XCTAssertTrue(script.hasPrefix("#!/bin/bash"))
        XCTAssertTrue(script.contains("APP=\"/Applications/FUnlock.app\""))
        XCTAssertTrue(script.contains("STAGING=\"/Applications/FUnlock.app.staging\""))
        // 路径以单引号安全转义嵌入（防特殊字符截断/注入）
        XCTAssertTrue(script.contains("UPDATE=\(UpdateInstaller.shellQuote(appPath.path))"))
        XCTAssertTrue(script.contains("rm -rf \(UpdateInstaller.shellQuote(appPath.deletingLastPathComponent().path))"))
        // 原子替换顺序:ditto 退出码检查成功后才删除旧版，失败保留旧版（ditto 保留签名扩展属性）
        XCTAssertTrue(script.contains("if ditto \"$UPDATE\" \"$STAGING\"; then"))
        XCTAssertFalse(script.contains("cp -R"), "禁止再使用 cp -R（会丢签名扩展属性）")
        let cpRange = try XCTUnwrap(script.range(of: "ditto \"$UPDATE\" \"$STAGING\""))
        let rmAppRange = try XCTUnwrap(script.range(of: "rm -rf \"$APP\""))
        XCTAssertLessThan(cpRange.lowerBound, rmAppRange.lowerBound, "必须先复制到 staging 再删除旧版")
        XCTAssertTrue(script.contains("mv \"$STAGING\" \"$APP\""))
        XCTAssertTrue(script.contains("open \"$APP\""))
    }

    // MARK: - Task 16：TeamId 拒绝 ad-hoc "not set" 与 shell 转义

    func testParseTeamIdRejectsAdHocNotSet() {
        XCTAssertNil(UpdateInstaller.parseTeamId(fromOutput: "TeamIdentifier=not set\n"))
        XCTAssertNil(UpdateInstaller.parseTeamId(fromOutput: "TeamIdentifier=NOT SET\n"))
        XCTAssertEqual(UpdateInstaller.parseTeamId(fromOutput: "TeamIdentifier=ABC123XYZ9\n"), "ABC123XYZ9")
    }

    func testInstallScriptEscapesMetacharactersAndChecksCpExitStatus() {
        let weirdURL = URL(fileURLWithPath: "/tmp/it's $(rm -rf /)/FUnlock.app")
        let script = UpdateInstaller.makeInstallScript(appPath: weirdURL)
        XCTAssertTrue(script.contains("if ditto \"$UPDATE\" \"$STAGING\"; then"))
        XCTAssertTrue(script.contains(UpdateInstaller.shellQuote("/tmp/it's $(rm -rf /)/FUnlock.app")))
        // 原始未转义路径不得直接出现在 UPDATE= 赋值中（防 shell 展开注入）
        XCTAssertFalse(script.contains("UPDATE=\"/tmp/it's $(rm -rf /)/FUnlock.app\""))
    }

    func testShellQuoteEscapesSingleQuotes() {
        XCTAssertEqual(UpdateInstaller.shellQuote("plain"), "'plain'")
        XCTAssertEqual(UpdateInstaller.shellQuote("it's"), "'it'\\''s'")
        XCTAssertEqual(UpdateInstaller.shellQuote("$(cmd)"), "'$(cmd)'")
    }

    /// 下载完成后必须在 delegate 回调返回前同步移动文件：URLSession 会在回调返回后
    /// 立即删除临时文件，异步 move 会读到已删除的路径。
    func testDownloaderMovesLocationSynchronouslyBeforeCallbackReturns() throws {
        // 造一个假下载文件模拟 URLSession 的临时 location
        let srcDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpdateChainTests-move-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: srcDir) }
        let src = srcDir.appendingPathComponent("download.tmp")
        try Data("zip".utf8).write(to: src)

        let downloader = UpdateDownloader()
        // 直接调用 didFinishDownloadingTo 并在返回后检查 zip 是否已被同步移动
        downloader.urlSession(.shared, downloadTask: makeFakeDownloadTask(),
                              didFinishDownloadingTo: src)
        let fm = FileManager.default
        let candidates = (try? fm.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        let updateDirs = candidates.filter { $0.hasPrefix("FUnlock-update-") }
        // 移动成功（同步）：下载源文件应已不在原地
        let moved = !fm.fileExists(atPath: src.path)
        XCTAssertTrue(moved, "didFinishDownloadingTo 返回前必须同步移动下载文件")
        // 清理 downloader 创建的临时目录
        for dir in updateDirs {
            try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent(dir))
        }
    }

    // MARK: - UpdateChecker.compareVersions(semver 新版本判定)

    func testCompareVersionsSameVersionIsOrderedSame() {
        XCTAssertEqual(UpdateChecker.compareVersions("1.2.3", "1.2.3"), .orderedSame)
    }

    func testCompareVersionsHigherPatchIsDescending() {
        XCTAssertEqual(UpdateChecker.compareVersions("1.2.4", "1.2.3"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compareVersions("1.2.3", "1.2.4"), .orderedAscending)
    }

    func testCompareVersionsIsNumericNotLexicographic() {
        XCTAssertEqual(UpdateChecker.compareVersions("1.10.0", "1.9.0"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compareVersions("0.9", "0.10"), .orderedAscending)
    }

    func testCompareVersionsPadsMissingComponentsWithZero() {
        XCTAssertEqual(UpdateChecker.compareVersions("1.2", "1.2.0"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compareVersions("1.2.1", "1.2"), .orderedDescending)
    }

    func testCompareVersionsDropsNonNumericComponents() {
        // 行为锚定:非数字段被整段丢弃("3-beta" 不是 Int),"1.2.3-beta" 只剩 [1,2],
        // 少一段按 0 补齐,故比 "1.2.3" 小(带 prerelease 后缀的 tag 视为旧版)
        XCTAssertEqual(UpdateChecker.compareVersions("1.2.3-beta", "1.2.3"), .orderedAscending)
    }

    // MARK: - UpdateChecker.check() 24h 节流

    func testCheckThrottledWithin24hDoesNotNotify() throws {
        let suiteName = "UpdateChainTests.checkThrottle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")

        let checker = UpdateChecker(defaults: defaults)
        let exp = expectation(description: "24h 内不应触发新版本回调")
        exp.isInverted = true
        checker.onNewVersion = { _ in exp.fulfill() }
        checker.check()
        wait(for: [exp], timeout: 0.5)
    }

    // MARK: - UpdateChecker 三态结果与并发等待

    @MainActor
    func testForceCheckResultDistinguishesFailureUpToDateAndAvailable() async {
        let suiteName = "UpdateChainTests.result.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let checker = UpdateChecker(defaults: defaults)

        checker.fetchLatestTagOverride = { nil }
        var result = await withCheckedContinuation { (cont: CheckedContinuation<UpdateChecker.CheckResult, Never>) in
            checker.forceCheckResult { cont.resume(returning: $0) }
        }
        XCTAssertEqual(result, .failed, "网络/解析失败不得误报为已是最新")

        checker.fetchLatestTagOverride = { "v0.0.1" }
        result = await withCheckedContinuation { (cont: CheckedContinuation<UpdateChecker.CheckResult, Never>) in
            checker.forceCheckResult { cont.resume(returning: $0) }
        }
        XCTAssertEqual(result, .upToDate)

        checker.fetchLatestTagOverride = { "v99.0.0" }
        result = await withCheckedContinuation { (cont: CheckedContinuation<UpdateChecker.CheckResult, Never>) in
            checker.forceCheckResult { cont.resume(returning: $0) }
        }
        XCTAssertEqual(result, .available("99.0.0"))
    }

    @MainActor
    func testConcurrentForceChecksBothReceiveResult() async {
        let suiteName = "UpdateChainTests.concurrent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let checker = UpdateChecker(defaults: defaults)
        checker.fetchLatestTagOverride = {
            try? await Task.sleep(nanoseconds: 120_000_000)
            return "v0.0.1"
        }

        var results: [UpdateChecker.CheckResult] = []
        let e1 = expectation(description: "first")
        let e2 = expectation(description: "second")
        checker.forceCheckResult { r in results.append(r); e1.fulfill() }
        checker.forceCheckResult { r in results.append(r); e2.fulfill() }

        await fulfillment(of: [e1, e2], timeout: 2)
        XCTAssertEqual(results.count, 2, "并发检查不得丢弃第二个回调")
        XCTAssertEqual(results, [.upToDate, .upToDate])
    }
}

/// 构造未启动的 URLSession 任务，用于直接调用 URLSession delegate 回调（不触发网络）。
/// 旧 `URLSessionDownloadTask()` / `URLSessionTask()` 初始化器自 macOS 10.15 起已废弃。
private func makeFakeDownloadTask() -> URLSessionDownloadTask {
    URLSession(configuration: .ephemeral)
        .downloadTask(with: URL(string: "https://example.invalid/fake.zip")!)
}

private func makeFakeURLSessionTask() -> URLSessionTask {
    URLSession(configuration: .ephemeral)
        .dataTask(with: URL(string: "https://example.invalid/")!)
}

// MARK: - 审计回归：版本号校验与 TeamIdentifier 注入拒绝
final class UpdateValidationRegressionTests: XCTestCase {
    func testParseTeamIdRejectsNewlineInjectionByExecutablePath() {
        // Executable 路径注入伪造 TeamIdentifier 行 + 真实签名行 => 多行匹配必须拒绝
        let output = """
        Executable=/tmp/evil
        TeamIdentifier=EVIL12345
        Identifier=com.fuhahah.Funlock
        TeamIdentifier=ABC123XYZ9
        """
        XCTAssertNil(UpdateInstaller.parseTeamId(fromOutput: output),
                     "出现两条 TeamIdentifier 行说明输出被注入，必须拒绝")
    }

    func testIsValidVersionAcceptsSemverOnly() {
        XCTAssertTrue(UpdateDownloader.isValidVersion("1.2"))
        XCTAssertTrue(UpdateDownloader.isValidVersion("1.2.3"))
        XCTAssertTrue(UpdateDownloader.isValidVersion("1.2.3.4"))
        XCTAssertFalse(UpdateDownloader.isValidVersion("v1.2.3"))
        XCTAssertFalse(UpdateDownloader.isValidVersion("1"))
        XCTAssertFalse(UpdateDownloader.isValidVersion("1.2.3.4.5"))
        XCTAssertFalse(UpdateDownloader.isValidVersion("1..2"))
        XCTAssertFalse(UpdateDownloader.isValidVersion("1.2/../../evil"))
        XCTAssertFalse(UpdateDownloader.isValidVersion("1.2\nTeamIdentifier=x"))
    }
}
