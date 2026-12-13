// FUnlock/FUnlockStateMachine.swift
import Foundation
import UserNotifications

@MainActor
final class FUnlockStateMachine {

    // MARK: - 状态定义

    enum State: Equatable, Hashable {
        case active              // 正常使用中
        case unlocking           // 正在注入密码
        case cooldown            // 冷却防抖中
        case degraded            // 连续失败降级中
    }

    // MARK: - 核心属性

    private(set) var currentState: State = .active
    private var lastUnlockAttempt: Date = .distantPast
    private(set) var consecutiveFailures: Int = 0
    private var failureCooldownDeadline: Date = .distantPast

    /// 可测试时间源（默认使用系统时间）
    private let nowProvider: () -> Date
    private var now: Date { nowProvider() }

    // MARK: - Init

    init(nowProvider: @escaping () -> Date = { Date() }) {
        self.nowProvider = nowProvider
    }

    // MARK: - 防抖配置

    private let failureCooldown: TimeInterval = 10.0
    private let maxConsecutiveFailures: Int = 3

    /// 解锁防抖冷却（秒）单一来源：FUnManager.unlockCooldownDuration 默认引用本常量，
    /// 两侧冷却窗口不会因各自硬编码而漂移
    static let unlockCooldownDuration: TimeInterval = 5.0
    private let unlockCooldown = FUnlockStateMachine.unlockCooldownDuration

    /// 降级通知标识符（供 AppDelegate 响应处理使用）
    nonisolated static let degradedNotificationID = "funlock-degraded"

    /// 调用方可通过此属性查询当前是否处于失败冷却期
    var isInCooldown: Bool {
        now < failureCooldownDeadline
    }

    /// 是否处于可接受解锁尝试的状态（非 degraded、非注入中、非冷却中）。
    /// 排除 .unlocking：注入在途（2s 双保险验证）时 0.5s 快轮询重入会触发
    /// attemptAutoUnlock 取消在途解锁任务，误判失败连续 3 次即进入 degraded 永久停摆（P0-4）
    var canAttemptUnlock: Bool {
        currentState != .degraded && currentState != .unlocking && !isInCooldown
    }

    // MARK: - 状态转换

    /// 执行状态转移：非法转移被拒绝并返回 false（可观测），合法则更新状态并返回 true
    @discardableResult
    func transition(to newState: State) -> Bool {
        guard canTransition(from: currentState, to: newState) else {
            return false
        }
        currentState = newState
        return true
    }

    private func canTransition(from: State, to: State) -> Bool {
        // preWaking/readyToUnlock 已删除：生产代码从未触发过这两个状态的转移
        //（预备唤醒由 orchestrator.displayWakeRequested 承载，解锁直接从 active 进入 unlocking）
        switch (from, to) {
        case (.active, .unlocking),
             (.cooldown, .unlocking),  // 失败冷却结束后可直接发起下一次解锁尝试
             (.unlocking, .active),
             (.unlocking, .cooldown),
             (.cooldown, .active),
             (_, .degraded),
             (_, .active),    // 任意状态可以切回 active（用户干预）
             (_, .cooldown):  // 任意状态可以进入 cooldown（失败处理）
            return true
        default:
            return false
        }
    }

    // MARK: - 解锁尝试

    func attemptUnlock() -> Bool {
        let currentNow = now

        // 降级短路：已进入降级状态，拒绝任何解锁尝试
        guard currentState != .degraded else {
            return false
        }

        // 失败冷却：与 canAttemptUnlock 判定内聚，任何调用点都无法绕过冷却
        guard !isInCooldown else {
            return false
        }

        // 防抖检查
        guard currentNow.timeIntervalSince(lastUnlockAttempt) > unlockCooldown else {
            return false
        }

        // 降级检查
        guard consecutiveFailures < maxConsecutiveFailures else {
            transition(to: .degraded)
            return false
        }

        // 转移被拒绝时本次尝试不生效（不记录尝试时间）
        guard transition(to: .unlocking) else {
            return false
        }
        lastUnlockAttempt = currentNow
        return true
    }

    // MARK: - 失败处理

    func handleUnlockFailure() {
        consecutiveFailures += 1
        failureCooldownDeadline = now.addingTimeInterval(failureCooldown)

        if consecutiveFailures >= maxConsecutiveFailures {
            transition(to: .degraded)
            sendLocalNotification()
        } else {
            transition(to: .cooldown)
        }
    }

    // MARK: - 成功处理

    func handleUnlockSuccess() {
        consecutiveFailures = 0
        lastUnlockAttempt = now
        failureCooldownDeadline = .distantPast  // 清除失败冷却
        transition(to: .active)
    }

    // MARK: - 重置状态

    func resetToActive(clearFailures: Bool = true) {
        // 不清失败计数时保留 .degraded：防止屏幕唤醒被用作绕过暴力破解保护的途径
        if currentState == .degraded && !clearFailures { return }
        currentState = .active
        if clearFailures {
            consecutiveFailures = 0
            failureCooldownDeadline = .distantPast  // 清除失败冷却
        }
    }

    /// 用户显式干预：退出 degraded/cooldown，但保留失败计数与冷却（防绕过）
    func forceActivePreservingFailures() {
        currentState = .active
    }

    // MARK: - 降级通知

    /// 发送本地通知，提醒用户连续解锁失败已达上限
    func sendLocalNotification() {
        let content = UNMutableNotificationContent()
        content.title = "FUnlock"
        content.body = "连续自动解锁失败已达上限，已暂停自动解锁。点击此通知恢复。"
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: FUnlockStateMachine.degradedNotificationID,
            content: content,
            trigger: nil  // 立即投递
        )
        UNUserNotificationCenter.current().add(request)
    }
}
