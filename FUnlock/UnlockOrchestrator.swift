// UnlockOrchestrator.swift
// 解锁流水线协调器（自 FUnManager.swift 抽离，保持单文件 <300 行）：
// 前置门控后的密码读取（guardFetchPassword）→ 注入与双保险验证（performInjectionAndVerify）
// → 异常频率检测。自动解锁入口 attemptAutoUnlock 与显示器唤醒重试（startWakeRetry）
// 见 UnlockOrchestrator+AutoUnlock.swift。
//
// 线程契约：全类 @MainActor 隔离，与 FUnManager 的状态交互全部在主线程串行执行；
// 延迟/并行 Task 闭包显式标注 @MainActor 且弱捕获 self，不依赖隐式 actor 继承。
// 安全检查严禁削弱：isSecureToInject 注入前校验、钥匙串冷启动错误处理、状态机
// 降级/冷却门控均按原 FUnManager 语义逐条保留。

import Foundation
import Cocoa

@MainActor
final class UnlockOrchestrator {

    // MARK: - 依赖与时间源

    /// 调用方（生命周期 ⊆ FUnManager：仅由其强持有）
    unowned let manager: FUnManager
    /// 时间源（与 FUnlockStateMachine 共用，可测试注入）
    let nowProvider: () -> Date
    var now: Date { nowProvider() }

    // MARK: - 任务与流程状态

    var wakeTask: Task<Void, Never>?
    var unlockTask: Task<Void, Never>?
    /// 延迟/验证解锁任务代次：每次新建/替换递增，任务退出时按代次清理，避免旧任务清掉新任务。
    private(set) var unlockTaskGeneration: UInt64 = 0

    /// 是否有尚未完成的解锁任务（已取消的不算）。
    /// 高频 BLE 回调据此复用现有任务，而不是取消重建造成活锁。
    var hasPendingUnlockTask: Bool {
        unlockTask != nil && !(unlockTask?.isCancelled ?? true)
    }
    /// FUn 是否正在执行自动解锁（用于区分手动解锁入侵）
    private(set) var isAutoUnlocking = false
    /// P1-2: 最近一次自动解锁验证通过的时间。CGSession 快速轮询确认解锁后 unlockTask
    /// 的 defer 先复位 isAutoUnlocking，慢速系统分布式通知（100-500ms）随后到达
    /// onUnlock，只读 isAutoUnlocking 会把合法自动解锁误判入侵；
    /// 4s 完成窗口覆盖通知的最大延迟
    private(set) var lastAutoUnlockSuccessTime: Date?

    /// 正在自动解锁，或 4s 内刚完成自动解锁（P1-2：供 onUnlock 区分解锁来源）
    var isAutoUnlockingOrRecentlyCompleted: Bool {
        if isAutoUnlocking { return true }
        guard let last = lastAutoUnlockSuccessTime else { return false }
        return now.timeIntervalSince(last) < 4.0
    }

    /// 是否已请求显示器唤醒（防止重复启动唤醒重试任务）
    var displayWakeRequested = false
    private(set) var consecutiveUnlockAttempts = 0
    private let maxUnlockAttempts = 3
    private var lastAXRevokedAlertTime: Date = .distantPast
    /// 辅助功能权限探测（测试可注入，避免依赖宿主进程 TCC 状态）
    var axTrustedProvider: () -> Bool = { AXIsProcessTrusted() }

    // MARK: - 异常解锁频率检测（滑动窗口）

    private var unlockAttemptTimestamps: [Date] = []
    private let maxAttemptsInWindow = 10          // 窗口内最多允许 10 次
    private let detectionWindow: TimeInterval = 300  // 5 分钟窗口
    private var lastAbnormalAlertTime: Date = .distantPast

    // MARK: - 决策记录节流

    /// 节流：同一 reason 在窗口内只记录一次（防止诊断时间线刷屏）
    private var lastRecordTime: [DecisionReason: Date] = [:]

    init(manager: FUnManager, nowProvider: @escaping () -> Date) {
        self.manager = manager
        self.nowProvider = nowProvider
    }

    deinit {
        wakeTask?.cancel()
        unlockTask?.cancel()
    }

    // MARK: - 任务生命周期（供 FUnManager 清理路径调用）

    /// 取消唤醒重试与延迟解锁任务（用户干预 / 退出清理）
    func cancelPendingTasks() {
        wakeTask?.cancel()
        wakeTask = nil
        unlockTaskGeneration &+= 1
        unlockTask?.cancel()
        unlockTask = nil
    }

    /// 开始一代新的解锁任务：返回代次；任务体结束时用 finishUnlockTask(generation:) 清理。
    func beginUnlockTaskGeneration() -> UInt64 {
        unlockTaskGeneration &+= 1
        return unlockTaskGeneration
    }

    /// 仅当代次仍为当前代次时清空任务引用（防止旧任务误清新任务）。
    func finishUnlockTask(generation: UInt64) {
        if unlockTaskGeneration == generation { unlockTask = nil }
    }

    /// 取消唤醒重试任务（显示器已唤醒）
    func cancelWakeRetry() {
        wakeTask?.cancel()
        wakeTask = nil
    }

    /// 用户解锁后的流程状态复位：自动解锁尝试计数与异常检测窗口清零
    func resetAfterUserUnlock() {
        consecutiveUnlockAttempts = 0
        unlockAttemptTimestamps.removeAll()
        // 用户已解锁：丢弃尚未开始的延迟任务；正在进行的验证保留，
        // 等它自行完成，避免把状态机留在 .unlocking。
        if !isAutoUnlocking {
            unlockTaskGeneration &+= 1
            unlockTask?.cancel()
            unlockTask = nil
        }
    }

    // MARK: - 密码获取与注入

    /// 注入前奏：检查系统是否处于适合解锁的状态（系统休眠时禁止注入）
    func isSystemReadyForUnlock() -> Bool {
        manager.state.system == .awake
    }

    /// 按状态机实际阻断原因分类记录：
    /// - `.degraded` → 连续失败达上限已暂停（记录 `.stateMachineBlocked`，UI 展示「恢复自动解锁」按钮）
    /// - `.unlocking` → 注入/验证已在途（与 `hasPendingUnlockTask` 一致仅写 AppLog，不向时间线刷误导性降级卡片）
    /// - 失败重试冷却 / 防抖冷却 → 记录 `.unlockCooldownActive`（UI 展示「解锁冷却中」，不误报已暂停）
    func recordStateMachineSkip(source: String) {
        let sm = manager.stateMachine
        if sm.currentState == .degraded {
            AppLog.info(.unlock, "unlockSkip", [("reason", "stateMachineDegraded"), ("source", source)])
            timingLog("event=unlockSkip reason=stateMachineDegraded source=\(source)")
            recordUnlock(reason: .stateMachineBlocked)
        } else if sm.currentState == .unlocking {
            AppLog.info(.unlock, "unlockSkip", [("reason", "unlockInProgress"), ("source", source)])
            timingLog("event=unlockSkip reason=unlockInProgress source=\(source)")
        } else {
            AppLog.info(.unlock, "unlockSkip", [
                ("reason", "failureCooldownActive"),
                ("source", source),
                ("failures", "\(sm.consecutiveFailures)")
            ])
            timingLog("event=unlockSkip reason=failureCooldownActive source=\(source)")
            let detail = sm.consecutiveFailures > 0
                ? "第 \(sm.consecutiveFailures)/3 次失败后等待重试"
                : "状态机冷却中"
            recordUnlock(reason: .unlockCooldownActive, detail: detail)
        }
    }

    enum L1ProbeResult {
        case unlocked
        case fallbackToL2
        case cancelled
    }

    /// 抽取解锁逻辑（被 attemptAutoUnlock 和并行唤醒共用）
    /// P1-4: async 化——注入路径的等待在 @MainActor 上挂起而非阻塞主线程
    func tryUnlock() async {
        timingLog("event=tryUnlockEnter")
        switch await attemptL1NativeWatchProbeIfEligible() {
        case .unlocked, .cancelled:
            return
        case .fallbackToL2:
            break
        }
        // 取消后不得进入状态机 attemptUnlock 或 Keychain 读取
        guard !Task.isCancelled else { return }
        if SystemInteractionService.injectPasswordOverride != nil {
            guard let password = guardFetchPassword() else { return }
            await performInjectionAndVerify(password: password)
            return
        }
        guard let buffer = guardFetchPasswordBuffer() else { return }
        await performInjectionAndVerify(buffer: buffer)
    }

    /// L1 零注入原生手表协同：优先等待 1.2s 让 Apple Watch 完成系统原生解锁，
    /// 成功则零注入收尾；连续 3 次超时自动退化自学习标志并平滑回退 L2。
    private func attemptL1NativeWatchProbeIfEligible() async -> L1ProbeResult {
        let m = manager
        let sys = SystemInteractionService.shared
        guard ConfigStore.shared.bool(forKey: "preferNativeWatchUnlock", default: true),
              m.watchAutoUnlockObserved,
              !m.isKnownIPhoneDevice(m.monitoredDeviceName) else {
            return .fallbackToL2
        }
        guard sys.isScreenLocked(screenState: m.state.screen),
              m.stateMachine.canAttemptUnlock,
              now.timeIntervalSince(m.state.unlockedAt) > 3 else {
            return .fallbackToL2
        }

        let timeout = m.l1WaitDurationForTesting ?? EngineReducer.l1TimeoutDuration
        let pollInterval = max(0.01, m.l1PollIntervalForTesting ?? EngineReducer.l1PollInterval)
        let deadline = Date().addingTimeInterval(timeout)
        AppLog.info(.unlock, "l1WatchProbeStart", [("timeout", String(format: "%.2fs", timeout))])

        while Date() < deadline {
            guard !Task.isCancelled else { return .cancelled }
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
            guard !Task.isCancelled else { return .cancelled }
            if sys.isExplicitlyUnlockedSession() {
                m.l1TimeoutStreak = 0
                m.lastUnlockTime = now
                m.fun.refreshProximityGrace()
                // 先记录完成时间再 finalize，覆盖慢速分布式通知到达 onUnlock 的窗口
                self.lastAutoUnlockSuccessTime = self.now
                m.finalizeAutoUnlockSuccess()
                m.resumeMediaIfNeeded()
                ScriptRunner.shared.runScript("unlocked", rssi: m.rssi, deviceName: m.monitoredDeviceName)
                m.stateMachine.handleUnlockSuccess()
                recordUnlock(.success, reason: .unlockSuccess, detail: "L1 Apple Watch 原生解锁（零密码注入）")
                AppLog.info(.unlock, "l1WatchProbeSucceeded", [("injections", "0")])
                return .unlocked
            }
        }

        m.l1TimeoutStreak += 1
        if m.l1TimeoutStreak >= EngineReducer.maxConsecutiveFailures {
            m.watchAutoUnlockObserved = false
            m.l1TimeoutStreak = 0
            AppLog.info(.unlock, "watchAutoUnlockDecayed", [("reason", "consecutiveTimeouts")])
        }
        AppLog.info(.unlock, "l1WatchProbeTimeout", [("fallback", "L2")])
        return .fallbackToL2
    }

    func evaluateUnlockPreconditions(source: String) -> Bool {
        let m = manager
        let sys = SystemInteractionService.shared
        let locked = sys.isScreenLocked(screenState: m.state.screen)
        timingLog("event=guardFetchPassword locked=\(locked) frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")")
        AppLog.info(.unlock, "unlockStart", [("screen", "\(m.state.screen)"), ("locked", "\(locked)")])
        AppLog.debug(.unlock, "screenLockedCheck", [("locked", "\(locked)")])
        guard locked else {
            AppLog.info(.unlock, "unlockSkip", [("reason", "screenNotLocked")])
            recordUnlock(.info, reason: .screenNotLocked, detail: "屏幕已解锁")
            return false
        }
        // 启动早期 CGSession 可能暂为 nil 漏网：真实会话已锁但本地屏态仍为 .unlocked 时自愈，
        // 避免后续注入阶段被 m.state.screen != .unlocked 拦截形成空转。
        if m.state.screen == .unlocked {
            m.state.screen = .locked(reason: .away)
            AppLog.info(.sm, "reconcileLockedSessionAtPrecondition", [("source", source)])
        }

        // 状态机门控：通过状态机确认解锁冷却和降级状态
        let smAllowed = m.stateMachine.attemptUnlock()
        guard smAllowed else { recordStateMachineSkip(source: source); return false }

        let sinceUnlock = now.timeIntervalSince(m.state.unlockedAt)
        guard sinceUnlock > 3 else {
            AppLog.info(.unlock, "unlockSkip", [("reason", "recentlyUnlocked"), ("sinceUnlock", String(format: "%.1fs", sinceUnlock))])
            recordUnlock(reason: .recentlyUnlocked, detail: "\(String(format: "%.1f", sinceUnlock)) 秒前解锁过")
            // attemptUnlock 已置 .unlocking，SKIP 出口回落 active，避免状态卡死
            m.stateMachine.transition(to: .active)
            return false
        }
        return true
    }

    private func finalizeFetchedCredential<T>(_ fetchResult: Result<T?, KeychainError>) -> T? {
        let m = manager
        let sys = SystemInteractionService.shared
        guard case .success(let value) = fetchResult, let value = value else {
            if case .failure(let error) = fetchResult {
                AppLog.info(.unlock, "unlockSkip", [("reason", "keychainError"), ("error", "\(error)")])
                recordUnlock(reason: .keychainColdBoot, detail: "\(error)")
            } else {
                AppLog.info(.unlock, "unlockSkip", [("reason", "noPassword")])
                recordUnlock(reason: .noPassword)
            }
            m.stateMachine.transition(to: .active)
            return nil
        }
        AppLog.info(.unlock, "passwordFetched")

        // #6: 最后一次检查，防止等待期间指纹/Apple Watch 解锁
        let secure = sys.isSecureToInject(screenState: m.state.screen)
        AppLog.debug(.unlock, "secureToInjectCheck", [("secure", "\(secure)"), ("screen", "\(m.state.screen)")])
        guard secure else {
            AppLog.info(.unlock, "unlockSkip", [("reason", "notSecureForInjection")])
            recordUnlock(reason: .notSecureForInjection)
            m.stateMachine.transition(to: .active)
            return nil
        }
        return value
    }

    /// 前置门控 + 托管 UTF-16 缓冲密码获取（生产主路径：无 Swift String 驻留）
    func guardFetchPasswordBuffer() -> SecretUTF16Buffer? {
        guard evaluateUnlockPreconditions(source: "guardFetchPasswordBuffer") else { return nil }
        let fetchResult = SecurityService.shared.fetchPasswordBuffer(warn: true)
        guard let buffer = finalizeFetchedCredential(fetchResult) else {
            if case .success(let fetched?) = fetchResult {
                fetched.wipe()
            }
            return nil
        }
        return buffer
    }

    /// 前置门控 + 密码获取（保留给测试 override 路径）：任一检查失败即记录原因并返回 nil
    func guardFetchPassword() -> String? {
        guard evaluateUnlockPreconditions(source: "guardFetchPassword") else { return nil }
        return finalizeFetchedCredential(SecurityService.shared.fetchPassword(warn: true))
    }

    /// 密码注入 + 乐观确认 + 双保险验证（生产主路径：持 SecretUTF16Buffer 并在退出前立即清零）
    func performInjectionAndVerify(buffer: SecretUTF16Buffer) async {
        defer { buffer.wipe() }
        await performInjectionAndVerifyCore {
            let m = manager
            let sys = SystemInteractionService.shared
            return await sys.injectPasswordBufferWithPrelude(
                buffer,
                isSecureCheck: {
                    m.state.screen != .unlocked
                    && sys.isSecureToInject(screenState: m.state.screen)
                },
                keystrokeSecureCheck: {
                    m.state.screen != .unlocked
                    && sys.isSecureToInject(screenState: m.state.screen, allowScreensaver: false)
                }
            )
        }
    }

    /// 密码注入 + 乐观确认 + 双保险验证（保留旧签名供既有单元测试调用）
    /// P1-4: async 化——await injectPasswordWithPrelude 期间主线程不被阻塞
    func performInjectionAndVerify(password: String) async {
        if let override = SystemInteractionService.injectPasswordOverride {
            await performInjectionAndVerifyCore { await override(password) }
            return
        }
        var data = Data(password.utf8)
        guard let buffer = SecretUTF16Buffer(utf8Data: &data) else {
            manager.stateMachine.transition(to: .active)
            return
        }
        await performInjectionAndVerify(buffer: buffer)
    }

    private func performInjectionAndVerifyCore(_ injectAction: () async -> Bool) async {
        let m = manager
        let sys = SystemInteractionService.shared
        let snap = m.fun.signalSnapshot()
        let injectStart = now
        timingLog("event=injectPasswordStart")
        AppLog.debug(.unlock, "typePasswordPrelude")
        // 标记 FUn 正在自动解锁，onUnlock 据此区分手动解锁（入侵）
        isAutoUnlocking = true
        AppLog.info(.unlock, "injectPasswordStart")
        let posted = await injectAction()
        AppLog.info(.unlock, "injectPasswordResult", [("posted", "\(posted)")])
        AppLog.debug(.unlock, "fakeKeyStrokesDone", [("posted", "\(posted)")])
        guard posted else {
            // 注入失败，本次不算自动解锁，立即复位标记；状态回落 active，允许下次尝试
            isAutoUnlocking = false
            m.stateMachine.transition(to: .active)
            if !sys.isDisplayPoweredOn() {
                // 显示器未处于就绪状态，安全早退防止盲打
                AppLog.info(.unlock, "unlockInjectionAborted", [("reason", "displayAsleep"), ("detail", "避免盲打")])
                recordUnlock(.skipped, reason: .displaySleeping, detail: "注入中止（显示器休眠未点亮，已拦截盲打）")
                // 密码事件从未投递，本次失败与密码是否正确无关，不计入连续失败次数
                // （2026-10-16 误报根因：熄灭屏幕上的注入口必然失败，累加 3 次即弹出「密码可能已更改」）
                consecutiveUnlockAttempts = 0
            } else if axTrustedProvider() {
                // 辅助功能权限依然有效：本次失败仅为瞬态竞态（如用户已手动解锁使屏幕脱离锁定态）
                AppLog.info(.unlock, "injectionAborted", [("reason", "screenStateChangedOrUserUnlocked"), ("axIntact", "true")])
                recordUnlockThrottled(.screenNotLocked, detail: "注入中止（用户手动解锁或屏幕已脱离锁定态）", throttle: 60)
            } else {
                // 辅助功能权限真实被撤销
                AppLog.error(.unlock, "cgEventPostFail", [("reason", "axRevoked")])
                recordUnlock(.blocked, reason: .axRevoked, detail: "事件注入失败")
                sys.showAXRevokedAlertIfNeeded(lastAlertTime: &lastAXRevokedAlertTime)
            }
            return
        }
        AppLog.info(.unlock, "waitingDualVerification")
        // 取消后不得再生成验证任务（避免取消的注入仍触发后置副作用）
        guard !Task.isCancelled else {
            isAutoUnlocking = false
            m.stateMachine.transition(to: .active)
            return
        }
        // 双保险验证：通知 + CGSession 竞速（withTaskGroup）
        // iMessage / unlock_success / 遥测 / 自定义脚本 必须等验证通过后再执行，避免密码还在输入框就误报解锁
        // 验证任务挂入 unlockTask，cancelPendingTasks 可取消在途验证
        let verificationGeneration = beginUnlockTaskGeneration()
        unlockTask = Task { @MainActor [weak self] in
            let sys = SystemInteractionService.shared
            let verification: SystemInteractionService.UnlockNotification
            if let override = SystemInteractionService.verifyUnlockOverride {
                verification = await override(2.0, 1.0)
            } else {
                verification = await sys.verifyUnlock(timeout: 2.0, notificationTimeout: 1.0)
            }
            guard let self else { return }
            timingLog("event=verifyUnlockDone unlock=\(verification.unlock)")
            // 验证完成（无论成败）后恢复自动解锁标记并清理任务代次，defer 覆盖所有出口
            defer {
                self.finishUnlockTask(generation: verificationGeneration)
                self.isAutoUnlocking = false
            }
            // 取消不是密码失败：回落到 active，不累加失败计数、不进入 degraded/改密弹窗
            if Task.isCancelled {
                AppLog.info(.unlock, "verifyCancelledIgnored")
                self.manager.stateMachine.transition(to: .active)
                return
            }
            if verification.unlock {
                // 通知或 CGSession 确认解锁成功
                AppLog.info(.unlock, "dualVerifyConfirmed")
                // P1-2: 记录完成时间，供 isAutoUnlockingOrRecentlyCompleted 覆盖
                // 慢速分布式通知先于 defer 复位到达的窗口
                self.lastAutoUnlockSuccessTime = self.now
                // 乐观时间戳移到验证通过后：注入失败不再误触发 3s 防抖与 5s 冷却
                self.manager.finalizeAutoUnlockSuccess()
                self.manager.lastUnlockTime = self.now
                self.manager.fun.refreshProximityGrace()
                self.consecutiveUnlockAttempts = 0
                AppLog.info(.unlock, "dualVerifyPassed", [("action", "counterReset")])
                self.recordUnlock(.success, reason: .unlockSuccess)
                iMessageNotifier.shared.send(.unlocked(rssi: snap.effectiveRSSI, deviceName: self.manager.monitoredDeviceName))
                BarkNotifier.shared.send(.unlocked(rssi: snap.effectiveRSSI, deviceName: self.manager.monitoredDeviceName))
                self.manager.resumeMediaIfNeeded()
                ScriptRunner.shared.logEventIfNeeded("unlock_confirmed", rssi: self.manager.rssi, extraFields: self.unlockEventExtras(result: "success"))
                ScriptRunner.shared.runScript("unlocked", rssi: self.manager.rssi, deviceName: self.manager.monitoredDeviceName)
                ScriptRunner.shared.logEvent("unlocked", rssi: self.manager.rssi)
                TelemetryLogger.shared.log(
                    event: .autoUnlock, deviceModel: self.manager.monitoredDeviceName,
                    rawRSSI: self.manager.rssi ?? -100, kalmanRSSI: snap.kalmanEstimate,
                    effectiveRSSI: snap.effectiveRSSI, slope: snap.smoothedSlope,
                    isAnomalous: snap.lastSignalAnomalous,
                    result: "success",
                    durationMs: self.now.timeIntervalSince(injectStart) * 1000,
                    injectTime: injectStart,
                    confirmTime: self.now
                )
                AppLog.info(.unlock, "unlockComplete")
                // 状态机在 @MainActor 上串行更新（本 Task 已标注 @MainActor），无需再包 Task
                self.manager.stateMachine.handleUnlockSuccess()
            } else {
                // 通知和 CGSession 都未确认解锁
                if sys.isScreenLocked(screenState: self.manager.state.screen) {
                    guard sys.isDisplayPoweredOn() else {
                        // 显示器非点亮状态，解锁未成功属硬件/显示休眠问题，不可归咎为密码错误
                        AppLog.info(.unlock, "unlockVerifySkipped", [("reason", "displayAsleep"), ("detail", "不计入密码失败")])
                        self.recordUnlock(.skipped, reason: .displaySleeping, detail: "解锁验证未通过（显示器未处于唤醒状态，不计入密码失败）")
                        self.manager.stateMachine.transition(to: .active)
                        return
                    }
                    self.consecutiveUnlockAttempts += 1
                    self.recordUnlockAttempt()
                    AppLog.info(.unlock, "dualVerifyStillLocked", [("attempts", "\(self.consecutiveUnlockAttempts)"), ("maxAttempts", "\(self.maxUnlockAttempts)")])
                    TelemetryLogger.shared.log(
                        event: .autoUnlock, deviceModel: self.manager.monitoredDeviceName,
                        rawRSSI: self.manager.rssi ?? -100, kalmanRSSI: snap.kalmanEstimate,
                        effectiveRSSI: snap.effectiveRSSI, slope: snap.smoothedSlope,
                        isAnomalous: snap.lastSignalAnomalous,
                        result: "fail",
                        durationMs: self.now.timeIntervalSince(injectStart) * 1000,
                        injectTime: injectStart,
                        confirmTime: nil
                    )
                    self.recordUnlock(.failed, reason: .unlockFailed, detail: "第 \(self.consecutiveUnlockAttempts)/\(self.maxUnlockAttempts) 次尝试")
                    AppLog.info(.unlock, "dualVerifyFailed", [("attempts", "\(self.consecutiveUnlockAttempts)"), ("maxAttempts", "\(self.maxUnlockAttempts)")])
                    self.manager.stateMachine.handleUnlockFailure()
                    ScriptRunner.shared.logEventIfNeeded("unlock_failed", rssi: self.manager.rssi, extraFields: self.unlockEventExtras(result: "fail"))
                    AppLog.debug(.unlock, "unlockFailedRecorded", [("attempts", "\(self.consecutiveUnlockAttempts)"), ("maxAttempts", "\(self.maxUnlockAttempts)")])
                    if self.consecutiveUnlockAttempts >= self.maxUnlockAttempts {
                        self.recordUnlock(.blocked, reason: .passwordMismatch, detail: "失败次数过多")
                        sys.showPasswordMismatchAlert()
                        self.consecutiveUnlockAttempts = 0
                    }
                } else {
                    // CGSession 也显示已解锁（竞态下可能延迟发现）
                    AppLog.info(.unlock, "dualVerifyTimeoutCGSessionUnlocked")
                    self.lastAutoUnlockSuccessTime = self.now
                    self.manager.finalizeAutoUnlockSuccess()
                    self.manager.lastUnlockTime = self.now
                    self.manager.fun.refreshProximityGrace()
                    self.consecutiveUnlockAttempts = 0
                    AppLog.info(.unlock, "dualVerifyTimeoutScreenUnlocked", [("action", "counterReset")])
                    self.recordUnlock(.success, reason: .unlockSuccess)
                    iMessageNotifier.shared.send(.unlocked(rssi: snap.effectiveRSSI, deviceName: self.manager.monitoredDeviceName))
                    BarkNotifier.shared.send(.unlocked(rssi: snap.effectiveRSSI, deviceName: self.manager.monitoredDeviceName))
                    self.manager.resumeMediaIfNeeded()
                    ScriptRunner.shared.logEventIfNeeded("unlock_confirmed", rssi: self.manager.rssi, extraFields: self.unlockEventExtras(result: "success"))
                    ScriptRunner.shared.runScript("unlocked", rssi: self.manager.rssi, deviceName: self.manager.monitoredDeviceName)
                    ScriptRunner.shared.logEvent("unlocked", rssi: self.manager.rssi)
                    TelemetryLogger.shared.log(
                        event: .autoUnlock, deviceModel: self.manager.monitoredDeviceName,
                        rawRSSI: self.manager.rssi ?? -100, kalmanRSSI: snap.kalmanEstimate,
                        effectiveRSSI: snap.effectiveRSSI, slope: snap.smoothedSlope,
                        isAnomalous: snap.lastSignalAnomalous,
                        result: "success",
                        durationMs: self.now.timeIntervalSince(injectStart) * 1000,
                        injectTime: injectStart,
                        confirmTime: self.now
                    )
                    self.manager.stateMachine.handleUnlockSuccess()
                }
            }
        }
    }

    /// 解锁事件扩展字段（乐观确认 / 双保险验证共用）
    private func unlockEventExtras(result: String) -> [String: String] {
        let snap = manager.fun.signalSnapshot()
        return [
            "result": result,
            "latencyMs": "0",
            "source": "proximity",
            "effectiveRSSI": String(format: "%.1f", snap.effectiveRSSI),
            "device": manager.monitoredDeviceName ?? "unknown"
        ]
    }

    // MARK: - 决策记录（解锁类；锁/系统/用户记录见 FUnManager）

    func recordUnlock(_ outcome: DecisionOutcome = .skipped, reason: DecisionReason?, detail: String = "") {
        let snap = manager.fun.signalSnapshot()
        let effDetail = "信号 \(String(format: "%.1f", snap.effectiveRSSI)) dBm（解锁阈值 \(manager.fun.unlockRSSI) dBm）"
        let combinedDetail = detail.isEmpty ? effDetail : "\(detail)（\(effDetail)）"
        manager.decisionLogger.record(category: .unlock, outcome: outcome, reason: reason,
                                      rssi: manager.rssi, device: manager.monitoredDeviceName,
                                      screen: manager.state.screen.description, detail: combinedDetail)
    }

    /// 节流版记录：同一 reason 在 throttle 秒内只记录一次，超时或首次记录
    func recordUnlockThrottled(_ reason: DecisionReason, detail: String = "", throttle: TimeInterval = 30) {
        let now = nowProvider()
        if let last = lastRecordTime[reason], now.timeIntervalSince(last) < throttle {
            return
        }
        lastRecordTime[reason] = now
        recordUnlock(reason: reason, detail: detail)
    }

    // MARK: - 异常解锁频率检测

    /// 记录一次解锁尝试（失败时调用），滑动窗口检测异常频率
    func recordUnlockAttempt() {
        let now = nowProvider()
        let snap = manager.fun.signalSnapshot()
        unlockAttemptTimestamps.append(now)
        // 清理窗口外的记录
        unlockAttemptTimestamps = unlockAttemptTimestamps.filter {
            now.timeIntervalSince($0) < detectionWindow
        }
        // 检测异常：窗口内失败次数达到阈值
        if unlockAttemptTimestamps.count >= maxAttemptsInWindow {
            let timeSinceLastAlert = now.timeIntervalSince(lastAbnormalAlertTime)
            if timeSinceLastAlert > 3600 {  // 1小时内最多告警一次
                SystemInteractionService.shared.showAbnormalUnlockAlert(
                    count: unlockAttemptTimestamps.count, window: Int(detectionWindow))
                // P3: 形子模式遥测 — 记录异常解锁告警
                TelemetryLogger.shared.log(
                    event: .abnormalAlert, deviceModel: manager.monitoredDeviceName,
                    rawRSSI: manager.rssi ?? -100, kalmanRSSI: snap.kalmanEstimate,
                    effectiveRSSI: snap.effectiveRSSI, slope: snap.smoothedSlope, isAnomalous: true
                )
                lastAbnormalAlertTime = now
            }
        }
    }
}
