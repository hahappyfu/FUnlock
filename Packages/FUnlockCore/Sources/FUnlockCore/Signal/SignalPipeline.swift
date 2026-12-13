import Foundation
import os

// MARK: - 信号轮询与锁屏超时全局常量（自 FUn.swift 迁入纯逻辑包）

/// 接近阈值窗口（dBm）：有效信号进入 [threshold-window, threshold) 时启用快速轮询
public let proximityPollWindow = 15.0
/// 解锁 → 锁定 联动迟滞（dB）：调解解锁阈值时锁定自动设为 unlockRSSI - lockUnlockDelayGap
/// 穿戴设备（手腕遮挡/桌面反射）原地即可产生 15–20 dB 静态衰落，迟滞带至少 15 dB
public let lockUnlockDelayGap = 15
/// 快速锁屏（s）：信号快速下降时的锁屏超时
public let fastLockTimeout = 2.5
/// 判定「快速下降」的斜率阈值（dBm/s），slope ≤ -8 视为快速离开
public let fastSlopeThreshold = 8.0
/// 判定「缓降」的斜率阈值（dBm/s），slope ≥ -1 视为接近平稳
public let mildSlopeThreshold = 1.0

// MARK: - 线程安全锁

public final class UnfairLock: @unchecked Sendable {
    private let _lock: UnsafeMutablePointer<os_unfair_lock>

    public init() {
        _lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        _lock.initialize(to: os_unfair_lock())
    }

    deinit {
        _lock.deinitialize(count: 1)
        _lock.deallocate()
    }

    public func lock() { os_unfair_lock_lock(_lock) }
    public func unlock() { os_unfair_lock_unlock(_lock) }
    public func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

// MARK: - 信号处理管道类型

public struct SignalDecision: Equatable, Sendable {
    public let kalmanEstimate: Double
    public let effectiveRSSI: Double
    public let slope: Double
    public let isAnomalous: Bool
    public let sourceWeight: Double

    public init(kalmanEstimate: Double, effectiveRSSI: Double, slope: Double,
                isAnomalous: Bool, sourceWeight: Double) {
        self.kalmanEstimate = kalmanEstimate
        self.effectiveRSSI = effectiveRSSI
        self.slope = slope
        self.isAnomalous = isAnomalous
        self.sourceWeight = sourceWeight
    }
}

public enum SignalSource: Equatable, Sendable { case scanning, connected }

// MARK: - 管道状态容器

public struct SignalPipeline: Equatable, Sendable {
    public var kalmanEstimate: Double = -60.0
    public var kalmanP: Double = 1.0
    public var kalmanSampleCount: Int = 0
    public var smoothedSlope: Double = 0.0
    public var latestRSSIs: [Double] = []
    public var rssiTimestamps: [Date] = []
    /// 输入活跃时重置衰减基准，防止用户操作期间 effectiveRSSI 因时间衰减跌破阈值
    public var decayBaseline: Date = .distantPast
    /// 最近一次已处理样本的时间戳（独立于 rssiTimestamps，避免 deviceClose 清窗后丢失 >30s 中断上下文）
    public var lastProcessedAt: Date? = nil
    public let windowDuration: TimeInterval = 1.5

    // Kalman 参数
    private let kalmanQ: Double = 0.008
    private let kalmanR: Double = 0.5
    private let kalmanAlpha: Double = 0.02
    private let kalmanQMax: Double = 0.5
    private let kalmanDeadZone: Double = 2.0
    private let betaSlope: Double = 0.1

    // 衰减参数
    private let effectiveRSSIFloor: Double = -100.0

    // IQR 参数
    private let iqrMultiplier: Double = 2.0
    /// IQR 异常检测的固定样本数 N（调用方时间窗裁剪须保底保留该数量）
    public let iqrSampleCount: Int = 8

    // EWLR 参数
    private let ewlrLambda: Double = 0.4
    private let slopeEmaAlpha: Double = 0.3

    /// 信号中断判定阈值（秒）：距上一采样超过该值视为中断恢复，重置 Kalman 状态
    private let interruptionResetThreshold: TimeInterval = 30.0

    public init() {}

    /// 斜率/裁剪时间窗：max(1.5s, 2×最近两样本间隔)。
    /// 固定 1.5s 窗口在 2s/8s 慢采样档只剩 1 个样本导致斜率恒 0，窗口须随采样间隔自适应
    /// （调用方在摄入当前样本后调用，rssiTimestamps 倒数两个即最近样本间隔）
    public func effectiveWindowDuration() -> TimeInterval {
        guard rssiTimestamps.count >= 2 else { return windowDuration }
        let lastInterval = rssiTimestamps[rssiTimestamps.count - 1]
            .timeIntervalSince(rssiTimestamps[rssiTimestamps.count - 2])
        return max(windowDuration, 2 * max(lastInterval, 0))
    }

    public mutating func process(rssi: Int, source: SignalSource, now: Date) -> SignalDecision {
        // S-1: 信号中断恢复（距上一采样 >30s）先重置 Kalman 状态再摄入当前样本，
        // 避免恢复后首样本被当「紧邻采样」（陈旧估计 + 稳态小增益缓慢爬向真实值）。
        // 优先使用 lastProcessedAt（即使 deviceClose 清空了窗口，仍可识别 >30s 中断）
        let lastSampleTime: Date? = lastProcessedAt ?? (
            rssiTimestamps.count >= 2
                ? rssiTimestamps[rssiTimestamps.count - 2]
                : rssiTimestamps.last
        )
        let didResetAfterInterruption: Bool
        if let lastSampleTime = lastSampleTime,
           now.timeIntervalSince(lastSampleTime) > interruptionResetThreshold {
            // 中断恢复：估计与斜率都对齐当前样本，并清空陈旧窗口，
            // 避免 30s 前的离场斜率/陈旧估计污染恢复首包
            kalmanEstimate = Double(rssi)
            kalmanP = 1.0
            kalmanSampleCount = 0
            smoothedSlope = 0.0
            latestRSSIs = [Double(rssi)]
            rssiTimestamps = [now]
            didResetAfterInterruption = true
        } else {
            didResetAfterInterruption = false
        }

        // S0: 源标记
        let sourceWeight: Double = source == .connected ? 1.0 : 0.7

        // S1: IQR 异常检测（按最近固定 N 个样本计算，不受时间窗裁剪影响）
        let isAnomalous = applyIQR(window: latestRSSIs, rssi: Double(rssi))

        // S2: EWLR 斜率
        let rawSlope = computeSlopeEWLR(rssis: latestRSSIs, timestamps: rssiTimestamps, now: now)
        let slope = slopeEmaAlpha * rawSlope + (1 - slopeEmaAlpha) * smoothedSlope
        smoothedSlope = slope

        // S3: Kalman（优先取上一样本间隔；刚从 >30s 中断复位或首包时 dt = 1s）
        let dt: TimeInterval
        if didResetAfterInterruption {
            dt = 1.0
        } else if let prev = lastSampleTime {
            dt = max(now.timeIntervalSince(prev), 0)
        } else {
            dt = 1.0
        }
        let estimate = computeKalman(rssi: rssi, slope: slope, isAnomalous: isAnomalous, dt: dt)
        lastProcessedAt = now

        // S4: 采样到达即视为新鲜样本，不做采样间隔内的静态扣分。
        // 旧实现按「距上一样本的时间」无条件扣 0.5–1.0 dB，正常 2s 采样也会产生常驻负偏置：
        // 16:22:19 日志 kalman=-64.6 被扣到 effective=-65.5，提前跨过锁定阈值。
        // 时间衰减统一由 FUn.decayedEffectiveRSSI 在无新样本/心跳路径承担。
        let effective = max(estimate, effectiveRSSIFloor)

        return SignalDecision(
            kalmanEstimate: estimate,
            effectiveRSSI: effective,
            slope: slope,
            isAnomalous: isAnomalous,
            sourceWeight: sourceWeight
        )
    }

    private func applyIQR(window rawWindow: [Double], rssi: Double) -> Bool {
        // 历史窗口排除当前点，避免当前样本污染自身的异常判定；
        // 固定取最近 N 个历史样本，不受调用方时间窗裁剪影响
        let history = rawWindow.count > 1
            ? Array(rawWindow.dropLast().suffix(iqrSampleCount))
            : []
        guard history.count >= 5 else { return false }
        let sorted = history.sorted()
        let n = sorted.count
        let q1 = sorted[n / 4]
        let q3 = sorted[3 * n / 4]
        let iqr = q3 - q1
        // 连续相同读数时 IQR=0：给 2dBm 物理底噪门槛，避免正常量化跳变被误标异常
        let effectiveIQR = max(iqr, 2.0)
        let center = (q1 + q3) / 2.0
        // 射频非对称性：近场视距恢复（手腕抬回桌面）可瞬间暴涨 20dB，属于真实在场证据，
        // 绝不按异常降权；IQR 仅抑制向下尖峰（瞬时多径深坑/干扰）
        return rssi < center && (center - rssi) > iqrMultiplier * effectiveIQR
    }

    private func computeSlopeEWLR(rssis: [Double], timestamps: [Date], now: Date) -> Double {
        let cutoff = now.addingTimeInterval(-effectiveWindowDuration())
        var sumW: Double = 0
        var sumWT: Double = 0
        var sumWR: Double = 0
        var sumWTR: Double = 0
        var sumWT2: Double = 0
        for i in rssis.indices {
            let t = timestamps[i]
            guard t >= cutoff else { continue }
            let dt = now.timeIntervalSince(t)
            let w = exp(-ewlrLambda * dt)
            let r = rssis[i]
            sumW += w
            sumWT += w * dt
            sumWR += w * r
            sumWTR += w * dt * r
            sumWT2 += w * dt * dt
        }
        guard sumW > 1 else { return 0 }
        let denom = sumW * sumWT2 - sumWT * sumWT
        guard abs(denom) > 1e-6 else { return 0 }
        let slope = -(sumW * sumWTR - sumWT * sumWR) / denom
        return max(min(slope, 30), -30)
    }

    private mutating func computeKalman(rssi: Int, slope: Double, isAnomalous: Bool, dt: TimeInterval) -> Double {
        let measurement = Double(rssi)
        if kalmanSampleCount == 0 {
            kalmanEstimate = measurement
        }
        let delta = measurement - kalmanEstimate
        // Q 按采样间隔缩放：0.5/2/8s 三档等效过程噪声一致，8s 档对真实移动不再「失聪」
        let dtScale = min(max(dt, 0.5), 5.0)
        var q = kalmanQ * dtScale
        kalmanSampleCount += 1
        if kalmanSampleCount > 5 && abs(delta) > kalmanDeadZone {
            // 非对称收敛：正向视距恢复（delta > 0）加速 Q 让抬手秒恢复；向下阴影跌落保持稳态抗抖
            let alpha = delta > 0 ? kalmanAlpha * 2.5 : kalmanAlpha
            let baseTerm = 1.0 + alpha * pow(abs(delta), 1.5)
            // 正负向对称：只有斜率与 delta 同向（真实移动而非噪声尖峰）才加速 Q，
            // 离场方向（delta<0 且 slope<0）同样加速，避免走远时估计严重滞后
            let slopeTerm: Double
            if delta > 0 && slope > 0 {
                slopeTerm = betaSlope * slope
            } else if delta < 0 && slope < 0 {
                slopeTerm = betaSlope * abs(slope)
            } else {
                slopeTerm = 0.0
            }
            // 异常样本只降低增益（下方 kalmanGain *= 0.5），不再同时放大过程噪声
            q = kalmanQ * dtScale * (baseTerm + slopeTerm)
            q = min(q, kalmanQMax)
        }
        let predictedP = kalmanP + q
        var kalmanGain = predictedP / (predictedP + kalmanR)
        if isAnomalous {
            // 异常样本降权：增益减半仅轻微牵引估计（isAnomalous 仍照常标记供遥测）
            kalmanGain *= 0.5
        }
        kalmanEstimate = kalmanEstimate + kalmanGain * (measurement - kalmanEstimate)
        kalmanP = (1 - kalmanGain) * predictedP
        return kalmanEstimate
    }

    public mutating func reset() {
        kalmanEstimate = -60.0
        kalmanP = 1.0
        kalmanSampleCount = 0
        smoothedSlope = 0.0
        latestRSSIs.removeAll()
        rssiTimestamps.removeAll()
        decayBaseline = .distantPast
        lastProcessedAt = nil
    }
}