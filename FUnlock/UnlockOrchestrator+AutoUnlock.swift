// UnlockOrchestrator+AutoUnlock.swift
// 自动解锁入口：attemptAutoUnlock 的完整门控链、延迟调度与显示器唤醒重试
// startWakeRetry（自 FUnManager.swift 抽离；两者互相调用：唤醒循环成功后尝试解锁，
// 门控链在显示器休眠时启动唤醒重试）。
// 门控顺序严格保持原语义：presence → 解锁开关 → 信号阈值 → 状态机 →
// 锁屏缓冲 → 解锁冷却 → Wi-Fi 暂停 → 手动锁屏 → （显示器休眠并行唤醒路径）→
// 唤醒不解锁 → 显示器仍休眠 → 屏幕已解锁早退 → 0.3s 延迟 tryUnlock。

import Foundation
import Cocoa

/// pauseOnWiFi 门控的当前 SSID 结果缓存：`WiFiMonitor.currentSSID` 走 CoreWLAN 同步 XPC
/// 查询，在自动解锁的关键时机于主线程直读可能阻塞数十毫秒。缓存 5 秒内的读取结果，
/// 频繁门控（每次 attemptAutoUnlock）复用，避免解锁路径卡顿。
/// 与 FUn.swift 的 bleLogThrottler 同源设计（私有 final class + 自带锁 + 文件级单例，
/// 杜绝裸全局可变竞争）；缓存的是「当前 SSID 读取值」，与目标 SSID 无关，故改目标无需失效。
private final class PauseOnWiFiSSIDCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: (ssid: String?, timestamp: Date)?

    /// 命中且未过期返回 (true, 缓存值)；否则返回 (false, nil)，由调用方重读并回填。
    func value(now: Date, maxAge: TimeInterval) -> (fresh: Bool, ssid: String?) {
        lock.lock()
        defer { lock.unlock() }
        if let c = cached, now.timeIntervalSince(c.timestamp) < maxAge { return (true, c.ssid) }
        return (false, nil)
    }

    func store(_ ssid: String?, now: Date) {
        lock.lock()
        defer { lock.unlock() }
        cached = (ssid, now)
    }
}

private let pauseOnWiFiSSIDCache = PauseOnWiFiSSIDCache()

extension UnlockOrchestrator {

    // MARK: - 核心：自动解锁

    func attemptAutoUnlock() {
        let m = manager
        let snap = m.fun.signalSnapshot()
        let sys = SystemInteractionService.shared
        // 昂贵门控（CGSession + 进程查询）延后到廉价内存门控之后执行
        timingLog("event=attemptAutoUnlock presence=\(snap.presence) screen=\(m.state.screen) system=\(m.state.system) rssi=\(String(format: "%.1f", snap.effectiveRSSI))")
        AppLog.debug(.unlock, "autoUnlockAttempt", [("presence", "\(snap.presence)"), ("screen", "\(m.state.screen)"), ("wakeWO", "\(m.prefs.bool(forKey: "wakeWithoutUnlocking"))")])
        guard snap.presence else { AppLog.info(.unlock, "unlockSkip", [("reason", "noPresence")]); timingLog("event=unlockSkip reason=noPresence"); recordUnlock(reason: .noPresence); return }
        guard m.fun.unlockRSSI != FUn.UNLOCK_DISABLED else { AppLog.info(.unlock, "unlockSkip", [("reason", "unlockDisabled")]); timingLog("event=unlockSkip reason=unlockDisabled"); recordUnlock(reason: .unlockDisabled); return }
        // 睡眠唤醒后必须等到新鲜信号样本再解锁，避免用睡眠前的陈旧 presence 误判
        if m.state.system == .awake && m.fun.isWaitingForPostSleepSample {
            AppLog.info(.unlock, "unlockSkip", [("reason", "signalBelowThreshold"), ("detail", "waitingForPostSleepSample")])
            timingLog("event=unlockSkip reason=waitingForPostSleepSample")
            recordUnlock(reason: .signalBelowThreshold, detail: "等待睡眠后首次新鲜信号样本")
            return
        }
        // 信号门控：使用衰减后的有效 RSSI（presence 可能残留为 true）
        let decayedRSSI = m.fun.getEffectiveRSSI()
        guard decayedRSSI >= Double(m.fun.unlockRSSI) else {
            AppLog.info(.unlock, "unlockSkip", [("reason", "signalBelowThreshold"), ("rssi", String(format: "%.1f", decayedRSSI)), ("threshold", "\(m.fun.unlockRSSI)")])
            timingLog("event=unlockSkip reason=signalBelowThreshold rssi=\(String(format: "%.1f", decayedRSSI)) unlock=\(m.fun.unlockRSSI)")
            recordUnlock(reason: .signalBelowThreshold, detail: "信号 \(String(format: "%.1f", decayedRSSI)) dBm 低于解锁阈值 \(m.fun.unlockRSSI) dBm")
            return
        }
        // 状态机门控：degraded、注入在途或失败冷却期间拒绝解锁
        guard m.stateMachine.canAttemptUnlock else {
            recordStateMachineSkip(source: "attemptAutoUnlock")
            return
        }

        // 锁屏缓冲：刚锁屏后不立即尝试解锁，防止刚离开又回来的抖动
        let sinceLock = now.timeIntervalSince(m.lastLockTime)
        guard sinceLock >= m.lockBufferDuration else {
            AppLog.info(.unlock, "unlockSkip", [("reason", "lockBufferActive"), ("sinceLock", String(format: "%.1fs", sinceLock))])
            timingLog("event=unlockSkip reason=lockBufferActive sinceLock=\(String(format: "%.1f", sinceLock))s")
            recordUnlock(reason: .lockBufferActive, detail: "\(String(format: "%.1f", sinceLock)) 秒前已锁定")
            return
        }

        // 解锁冷却：成功解锁后短时间内不重复尝试，防止密码风暴
        if m.isUnlockCooldownActive() {
            AppLog.info(.unlock, "unlockSkip", [("reason", "unlockCooldownActive"), ("sinceUnlock", String(format: "%.1fs", self.now.timeIntervalSince(m.lastUnlockTime)))])
            timingLog("event=unlockSkip reason=unlockCooldownActive sinceUnlock=\(String(format: "%.1f", now.timeIntervalSince(m.lastUnlockTime)))s")
            recordUnlock(reason: .unlockCooldownActive, detail: "距上次解锁 \(String(format: "%.1f", self.now.timeIntervalSince(m.lastUnlockTime))) 秒")
            return
        }

        // Wi-Fi SSID 暂停：连接指定 Wi-Fi 时跳过自动解锁
        if m.prefs.bool(forKey: "pauseOnWiFi") {
            let targetSSID = m.prefs.string(forKey: "pauseOnWiFiSSID") ?? ""
            if !targetSSID.isEmpty {
                // 复用 5s 内的当前 SSID 缓存，避免解锁关键时机在主线程同步 CoreWLAN XPC 查询阻塞数十毫秒
                let hit = pauseOnWiFiSSIDCache.value(now: now, maxAge: 5)
                let currentSSID: String?
                if hit.fresh {
                    currentSSID = hit.ssid
                } else {
                    currentSSID = WiFiMonitor.shared.currentSSID
                    pauseOnWiFiSSIDCache.store(currentSSID, now: now)
                }
                if let currentSSID, currentSSID == targetSSID {
                    AppLog.info(.unlock, "unlockSkip", [("reason", "wifiPaused"), ("ssid", targetSSID)])
                    recordUnlock(reason: .wifiPaused)
                    return
                }
            }
        }
        // #5: 手动锁屏后不自动解锁（deadline 语义已含 60s/24h 区分，不依赖键是否缺失）
        if m.state.intent.isManualLockActive {
            AppLog.info(.unlock, "unlockSkip", [("reason", "manualLockActive")])
            recordUnlockThrottled(.manualLockActive, throttle: 300)
            return
        }
        // 优化 2: 显示器休眠时，唤醒和解锁并行 — 先唤醒，同时启动延迟解锁任务（受 idleSleepLatched 锁存保护）
        // 注入前奏：系统休眠中不注入密码
        if m.state.screen == .displaySleeping && m.state.system == .awake
            && !m.idleSleepLatched
            && m.prefs.bool(forKey: "wakeOnProximity")
            && isSystemReadyForUnlock() {
            AppLog.info(.unlock, "parallelWakeUnlockStart")
            timingLog("event=parallelWakeUnlockStart rssi=\(String(format: "%.1f", snap.effectiveRSSI))")
            m.selfWakeStartedAt = now
            startWakeRetry()
            // 到位解锁：平滑信号达到解锁阈值 unlockRSSI 时才并行解锁
            if decayedRSSI >= Double(m.fun.unlockRSSI) {
                guard !hasPendingUnlockTask else {
                    AppLog.info(.unlock, "unlockTaskAlreadyPending", [("branch", "parallelWake")])
                    return
                }
                // 并行：等 0.8s 后尝试解锁，不等唤醒完成
                let generation = beginUnlockTaskGeneration()
                unlockTask = Task { @MainActor [weak self] in
                    defer { if let self = self { self.finishUnlockTask(generation: generation) } }
                    try? await Task.sleep(nanoseconds: 800_000_000) // 0.8s
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    guard !self.manager.state.intent.isManualLockActive else { AppLog.info(.unlock, "unlockSkip", [("reason", "manualLockActiveParallel")]); return }
                    // 「只唤醒不解锁」开关同样约束并行解锁任务（与主路径 wakeWithoutUnlocking 门控一致）
                    guard !self.manager.prefs.bool(forKey: "wakeWithoutUnlocking") else { AppLog.info(.unlock, "unlockSkip", [("reason", "wakeWithoutUnlockingParallel")]); timingLog("event=unlockSkip reason=wakeWithoutUnlockingParallel"); self.recordUnlock(reason: .wakeWithoutUnlocking); return }
                    timingLog("event=parallelUnlockTaskFired delay=0.8s")
                    guard self.isSystemReadyForUnlock() else { AppLog.info(.unlock, "unlockSkip", [("reason", "systemNotReadyParallel")]); timingLog("event=unlockSkip reason=systemNotReadyParallel"); self.recordUnlock(reason: .systemNotReady); return }
                    await self.tryUnlock()
                }
            } else {
                AppLog.info(.unlock, "preWakeOnly", [("effectiveRSSI", String(format: "%.1f", snap.effectiveRSSI)), ("unlockRSSI", "\(m.fun.unlockRSSI)")])
            }
            return
        }

        guard !m.prefs.bool(forKey: "wakeWithoutUnlocking") else { AppLog.info(.unlock, "unlockSkip", [("reason", "wakeWithoutUnlocking")]); timingLog("event=unlockSkip reason=wakeWithoutUnlocking"); recordUnlock(reason: .wakeWithoutUnlocking); return }
        guard m.state.screen != .displaySleeping else { AppLog.info(.unlock, "unlockSkip", [("reason", "stillDisplaySleeping")]); timingLog("event=unlockSkip reason=stillDisplaySleeping"); recordUnlockThrottled(.displaySleeping, detail: "显示器仍休眠，跳过自动解锁", throttle: 300); return }

        // 屏幕已解锁：无需尝试解锁，直接早退，避免每轮 RSSI 轮询走到 guardFetchPassword 刷 screenNotLocked 噪音日志
        // （放在所有 SKIP 决策记录之后，保留 noPresence/unlockDisabled 等低频决策的仪表化语义）
        let screenLocked = sys.isScreenLocked(screenState: m.state.screen)
        guard screenLocked else { AppLog.info(.unlock, "unlockSkip", [("reason", "screenAlreadyUnlocked")]); return }

        // 屏幕已锁定等 0.3s；已有在途任务则直接复用，不在高频回调下取消重建
        guard !hasPendingUnlockTask else {
            AppLog.info(.unlock, "unlockTaskAlreadyPending", [("branch", "delayed")])
            return
        }
        let delay: UInt64 = 300_000_000
        let generation = beginUnlockTaskGeneration()
        unlockTask = Task { @MainActor [weak self] in
            defer { if let self = self { self.finishUnlockTask(generation: generation) } }
            AppLog.info(.unlock, "delayedUnlockTaskStart", [("delayMs", "\(delay / 1_000_000)"), ("isScreenLocked", "\(SystemInteractionService.shared.isScreenLocked(screenState: self?.manager.state.screen ?? .unlocked))")])
            timingLog("event=delayedUnlockTaskStart sleep=0.3s")
            try? await Task.sleep(nanoseconds: UInt64(delay))
            guard !Task.isCancelled else { AppLog.info(.unlock, "delayedUnlockTaskCancelled", [("reason", "afterSleep")]); timingLog("event=delayedUnlockTaskCancelled reason=afterSleep"); return }
            guard let self else { return }
            guard !self.manager.state.intent.isManualLockActive else { AppLog.info(.unlock, "unlockSkip", [("reason", "manualLockActiveDelayed")]); return }
            guard self.isSystemReadyForUnlock() else { AppLog.info(.unlock, "unlockSkip", [("reason", "systemNotReadyDelayed")]); timingLog("event=unlockSkip reason=systemNotReadyDelayed"); self.recordUnlock(reason: .systemNotReady); return }
            AppLog.info(.unlock, "delayedUnlockTaskWoke", [("isScreenLocked", "\(SystemInteractionService.shared.isScreenLocked(screenState: self.manager.state.screen))")])
            timingLog("event=delayedUnlockTaskFired")
            await self.tryUnlock()
        }
    }

    // MARK: - 显示器唤醒重试 (async/await 替代 Timer)

    func startWakeRetry() {
        manager.orchestrator.displayWakeRequested = true
        manager.state.wake = .pending
        let lockReason: ScreenState.LockReason = (manager.state.intent.isManualLockActive || manager.state.screen == .locked(reason: .manual))
            ? .manual
            : .away
        manager.state.screen = .locked(reason: lockReason)
        timingLog("event=startWakeRetryBegin")

        wakeTask?.cancel()
        wakeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // defer 兜底：无论取消/成功/失败，都释放 wake assertion 并复位唤醒请求标记，
            // 防止 assertion 泄漏（显示器无法自动熄屏）与 displayWakeRequested 卡死（唤醒功能失效）
            defer {
                funlock_releaseWakeAssertion()
                self.displayWakeRequested = false
            }
            for attempt in 0..<10 {
                guard !Task.isCancelled else { return }
                funlock_wakeDisplay()
                try? await Task.sleep(nanoseconds: 500_000_000) // 0.5s（优化：从 1s 降到 0.5s）
                // 取消后 sleep 会立即返回；必须先检查再访问 unowned manager，
                // 否则测试/退出清理释放 manager 后会读悬空引用。
                guard !Task.isCancelled else { return }
                let displayReady = SystemInteractionService.shared.isDisplayPoweredOn()
                timingLog("event=wakeAttemptDone attempt=\(attempt) displayReady=\(displayReady)")
                // 唤醒成功：收到唤醒通知或检测到显示器已通电亮起
                if self.manager.state.wake == .succeeded || displayReady {
                    self.manager.state.wake = .succeeded
                    timingLog("event=wakeSucceeded")
                    self.attemptAutoUnlock()
                    return
                }
            }
            self.manager.state.wake = .failed
            // 10 次重试仍未点亮：回退屏幕态，避免永久停在 .locked 阻挡后续唤醒路径
            if !SystemInteractionService.shared.isDisplayPoweredOn() {
                self.manager.state.screen = .displaySleeping
            }
            timingLog("event=wakeFailed retries=10")
            // 唤醒失败时不发起自动解锁，防止对黑屏盲打密码并消耗失败配额
        }
    }
}
