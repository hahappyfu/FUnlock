// FUnlockCore/Signal/SignalHysteresisEngine.swift
import Foundation

/// 靠近 / 离开判定结果（双阈值迟滞窗口）。
public struct ProximityDecision: Equatable, Sendable {
    /// 解析后的解锁阈值（unlockRSSI 为禁用哨兵时回退 lockRSSI）
    public let unlockThreshold: Int
    /// 解析后的锁定阈值（lockRSSI 为禁用哨兵时回退 unlockRSSI）
    public let lockThreshold: Int
    /// 靠近：有效信号 ≥ 解锁阈值（进入在场态）
    public let isClose: Bool
    /// 离开：有效信号 < 锁定阈值（低于锁定迟滞下沿）
    public let isAway: Bool

    public init(unlockThreshold: Int, lockThreshold: Int, isClose: Bool, isAway: Bool) {
        self.unlockThreshold = unlockThreshold
        self.lockThreshold = lockThreshold
        self.isClose = isClose
        self.isAway = isAway
    }
}

/// 迟滞与阶梯唤醒纯逻辑引擎：阶梯唤醒偏移、动态锁屏超时、锁冷静期与靠近/离开判定。
/// 全部为无状态判定（`offsetSetting` 因依赖 ConfigStore 保留在主工程 CoreBridge），不依赖 CoreBluetooth，
/// 边界可直接以纯单测验证。
public enum SignalHysteresisEngine {
    // MARK: - 哨兵常量（单一来源；FUn 以同名别名暴露保持向下兼容）

    /// 解锁禁用哨兵值：unlockRSSI 等于此值时解锁功能关闭
    public static let unlockDisabled = 1
    /// 锁定禁用哨兵值：lockRSSI 等于此值时不单独设锁定阈值，回退使用解锁阈值
    public static let lockDisabled = -100

    // MARK: - 阈值范围与钳制（全项目唯一定义）

    /// RSSI 阈值允许范围（dBm）
    public static let rssiRange: ClosedRange<Int> = -95...(-30)

    /// 钳制 RSSI 阈值到允许范围
    public static func clampRSSI(_ value: Int) -> Int {
        min(max(value, rssiRange.lowerBound), rssiRange.upperBound)
    }

    /// 步进调节解锁阈值（供诊断页等调用）：
    /// current 为 UNLOCK_DISABLED 时返回 -95，否则按 delta 步进并钳制在 [lowerBound, upperBound]
    public static func stepUnlockThreshold(current: Int, delta: Int) -> Int {
        if current == unlockDisabled {
            return rssiRange.lowerBound
        }
        return clampRSSI(current + delta)
    }

    // MARK: - 阶梯唤醒偏移

    /// 默认唤醒提前量（dB）
    public static let defaultWakeAdvance = 20
    /// 默认预解锁触发量（dB）
    public static let defaultPreUnlockTrigger = 10
    /// 偏移量允许范围（dB）
    public static let offsetRange = 0...20

    /// 将偏移量钳制到允许范围（UI 可能输入越界值）
    public static func clampOffset(_ value: Int) -> Int {
        min(max(value, offsetRange.lowerBound), offsetRange.upperBound)
    }

    // MARK: - 动态锁屏超时

    /// 方案 C：按下降斜率计算锁屏超时 —— 陡降（slope ≤ -fastSlopeThreshold）→ fastLockTimeout；
    /// 缓降/平稳（slope ≥ -mildSlopeThreshold）→ base；中间线性插值。
    /// 插值 t 以快速档边界为 0（slope=-8）、缓降边界为 1（slope=-1）：
    /// t = (slope + fastSlopeThreshold) / (fastSlopeThreshold - mildSlopeThreshold)，
    /// 陡降拿短超时、缓降拿长超时，且两边界处连续无跳变
    public static func lockTimeout(slope: Double, base: TimeInterval = 5.0) -> TimeInterval {
        if slope <= -fastSlopeThreshold {
            return fastLockTimeout
        } else if slope >= -mildSlopeThreshold {
            return base
        } else {
            let t = (slope + fastSlopeThreshold) / (fastSlopeThreshold - mildSlopeThreshold)
            return fastLockTimeout + (base - fastLockTimeout) * t
        }
    }

    // MARK: - 分层锁定判定（遮挡横盘 / 持续下探 / 深衰落）

    /// 浅衰落与深衰落分界（dB）：低于锁定阈值超过该深度视为真实离场。
    public static let deepFadeDepth = 10.0
    /// 横盘判定斜率（dBm/s）：slope ≥ 此值视为信号不再持续下探。
    public static let plateauSlopeThreshold = -0.8
    /// 浅衰落横盘时的确认窗（s）：连接存活且信号横盘时按遮挡处理。
    public static let plateauLockTimeout: TimeInterval = 35.0
    /// 深衰落时的快锁确认窗（s）。
    public static let deepFadeLockTimeout: TimeInterval = 4.0
    /// 浅衰落（桌前遮挡）的空闲余温保护窗（s）：看文档/思考 3 分钟内浅衰落不误锁，深衰落仍 15s 后快锁。
    public static let shallowIdleWarmWindow: TimeInterval = 180.0

    public enum LockFadeKind: String, Equatable, Sendable {
        case plateau
        case falling
        case deep
    }

    /// 按「跌落深度 + 斜率」分类锁屏场景：
    /// - deep：低于锁定阈值 ≥ deepFadeDepth，视为真实离场；
    /// - plateau：浅衰落且斜率平缓，视为手腕遮挡/身体阻挡；
    /// - falling：浅衰落但仍在持续下探，视为正在走远。
    public static func lockFadeKind(effectiveRSSI: Double, lockThreshold: Int, slope: Double) -> LockFadeKind {
        let depth = Double(lockThreshold) - effectiveRSSI
        if depth >= deepFadeDepth { return .deep }
        if slope >= plateauSlopeThreshold { return .plateau }
        return .falling
    }

    /// 分层锁屏超时：横盘慢锁、下探标准锁、深衰落快锁。
    /// base 来自用户配置（默认 15s）；横盘至少 20s，下探最多 10s，深衰落 4s。
    public static func lockTimeout(effectiveRSSI: Double, lockThreshold: Int,
                                   slope: Double, base: TimeInterval) -> TimeInterval {
        switch lockFadeKind(effectiveRSSI: effectiveRSSI, lockThreshold: lockThreshold, slope: slope) {
        case .plateau:
            return max(base, plateauLockTimeout)
        case .falling:
            return min(base, 10.0)
        case .deep:
            return min(base, deepFadeLockTimeout)
        }
    }

    /// 输入活跃余温：15s 内全保护；15s–shallowIdleWarmWindow（180s）只保护浅衰落，深衰落仍允许快锁。
    public static func shouldSuppressLockForUserActivity(
        idleSeconds: TimeInterval, effectiveRSSI: Double, lockThreshold: Int
    ) -> Bool {
        if idleSeconds < 15.0 { return true }
        if idleSeconds < shallowIdleWarmWindow {
            return Double(lockThreshold) - effectiveRSSI < deepFadeDepth
        }
        return false
    }

    /// 断连确认窗：断连前已在弱信号区（低于解锁阈值 5dB）→ 5s 快锁；近场闪断 → 10s 宽限。
    public static func disconnectLockTimeout(preDisconnectRSSI: Double, unlockRSSI: Int) -> TimeInterval {
        preDisconnectRSSI < Double(unlockRSSI) - 5.0 ? 5.0 : 10.0
    }

    /// 断连时是否应启动快速锁定：只有断连前有效信号已跌破锁定阈值（迟滞离场区）才可作为
    /// 离场证据。近场强信号下的 BLE 闪断（用户仍在场）不得触发快锁，交给心跳衰减路径。
    public static func shouldStartDisconnectLock(preDisconnectRSSI: Double, lockThreshold: Int) -> Bool {
        preDisconnectRSSI < Double(lockThreshold)
    }

    /// 方案 A：信号是否处于接近窗口（有效信号进入 [threshold-window, threshold)）
    public static func isNearThreshold(_ effectiveRSSI: Double, threshold: Double) -> Bool {
        effectiveRSSI >= threshold - proximityPollWindow && effectiveRSSI < threshold
    }

    // MARK: - 锁冷静期

    /// 是否处于锁冷静期（距最近解锁/靠近 < gracePeriod）
    public static func isWithinLockGracePeriod(lastUnlockTime: Date, gracePeriod: TimeInterval, now: Date) -> Bool {
        now.timeIntervalSince(lastUnlockTime) < gracePeriod
    }

    // MARK: - 靠近 / 离开判定

    /// 解析实际生效的锁定阈值（当 lockRSSI 处于禁用哨兵时回退到 unlockRSSI）
    public static func resolvedLockThreshold(unlockRSSI: Int, lockRSSI: Int) -> Int {
        lockRSSI == lockDisabled ? unlockRSSI : lockRSSI
    }

    /// 双阈值迟滞判定：靠近（有效信号 ≥ 解锁阈值）与离开（有效信号 < 锁定阈值）之间为保持区。
    /// 判定统一基于 effectiveRSSI（与锁计时器同源），避免原始 RSSI 尖峰导致振荡。
    /// `lockRSSI == lockDisabled` 表示禁用自动锁屏：isAway 恒为 false，任何信号都不触发离场锁屏。
    public static func checkProximity(effectiveRSSI: Double, unlockRSSI: Int, lockRSSI: Int) -> ProximityDecision {
        let unlockThreshold = unlockRSSI == unlockDisabled ? lockRSSI : unlockRSSI
        let lockThreshold = resolvedLockThreshold(unlockRSSI: unlockRSSI, lockRSSI: lockRSSI)
        let isAway = lockRSSI == lockDisabled ? false : effectiveRSSI < Double(lockThreshold)
        return ProximityDecision(
            unlockThreshold: unlockThreshold,
            lockThreshold: lockThreshold,
            isClose: effectiveRSSI >= Double(unlockThreshold),
            isAway: isAway
        )
    }

    @discardableResult
    public static func checkProximity(rssi: Double, effectiveRSSI: Double, unlockRSSI: Int, lockRSSI: Int) -> ProximityDecision {
        checkProximity(effectiveRSSI: effectiveRSSI, unlockRSSI: unlockRSSI, lockRSSI: lockRSSI)
    }
}