// SignalHysteresisEngine 迟滞核心测试(Wave 2 Agent B 填充)
import XCTest
@testable import FUnlock

/// checkProximity 双阈值迟滞判定矩阵。
/// 引擎无状态："迟滞带维持上一状态"在引擎侧表现为 isClose/isAway 双否，
/// presence 的保持由 FUnSignalProcessor 依据双否结果实现。
final class SignalHysteresisProximityTests: XCTestCase {
    // 标准配置：unlock=-60, lock=unlock-gap=-70（lockUnlockDelayGap=10）
    private let unlock = -60
    private let lock = -70

    func testFarFieldIsAway() {
        let d = SignalHysteresisEngine.checkProximity(effectiveRSSI: -75, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertFalse(d.isClose)
        XCTAssertTrue(d.isAway)
    }

    func testNearFieldIsClose() {
        let d = SignalHysteresisEngine.checkProximity(effectiveRSSI: -55, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertTrue(d.isClose)
        XCTAssertFalse(d.isAway)
    }

    func testHysteresisBandHoldsPreviousState() {
        // 中间带（-70 < eff < -60）：双否 = 调用方保持 presence 不翻转
        let d = SignalHysteresisEngine.checkProximity(effectiveRSSI: -65, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertFalse(d.isClose, "迟滞带内不应触发靠近")
        XCTAssertFalse(d.isAway, "迟滞带内不应触发离开（否则反复锁屏）")
    }

    func testUnlockBoundaryIsInclusive() {
        // 从 away 越过解锁阈值：eff == unlockThreshold 即算靠近（>= 语义）
        let d = SignalHysteresisEngine.checkProximity(effectiveRSSI: -60, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertTrue(d.isClose)
        XCTAssertFalse(d.isAway)
    }

    func testLockBoundaryIsExclusive() {
        // 从 near 跌落：eff == lockThreshold 时既不靠近也不离开（< 语义），再低才离开
        let atBoundary = SignalHysteresisEngine.checkProximity(effectiveRSSI: -70, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertFalse(atBoundary.isClose)
        XCTAssertFalse(atBoundary.isAway, "eff == lockThreshold 处于迟滞下沿内侧，不应立即判离")

        let below = SignalHysteresisEngine.checkProximity(effectiveRSSI: -70.5, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertTrue(below.isAway)
    }

    func testHysteresisGapWidthMatchesLockUnlockDelayGap() {
        // gap=10 标准联动：迟滞带两侧边界——紧贴解锁阈值下沿保持，跌破锁定阈值离开
        let belowUnlock = SignalHysteresisEngine.checkProximity(effectiveRSSI: -60.1, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertFalse(belowUnlock.isClose)
        XCTAssertFalse(belowUnlock.isAway)

        let belowLock = SignalHysteresisEngine.checkProximity(effectiveRSSI: -70.1, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertFalse(belowLock.isClose)
        XCTAssertTrue(belowLock.isAway)
        XCTAssertEqual(belowLock.unlockThreshold, unlock)
        XCTAssertEqual(belowLock.lockThreshold, lock)
    }

    func testAwayCrossingUnlockThresholdFlipsToClose() {
        var d = SignalHysteresisEngine.checkProximity(effectiveRSSI: -75, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertTrue(d.isAway, "前置：处于 away")
        d = SignalHysteresisEngine.checkProximity(effectiveRSSI: -59, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertTrue(d.isClose, "从 away 越过解锁阈值应翻转为靠近")
    }

    func testNearDroppingBelowLockThresholdFlipsToAway() {
        var d = SignalHysteresisEngine.checkProximity(effectiveRSSI: -55, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertTrue(d.isClose, "前置：处于 near")
        d = SignalHysteresisEngine.checkProximity(effectiveRSSI: -71, unlockRSSI: unlock, lockRSSI: lock)
        XCTAssertTrue(d.isAway, "从 near 跌破锁定阈值应翻转为离开")
    }

    func testUnlockDisabledSentinelFallsBackToLockThreshold() {
        // 解锁禁用哨兵：解锁阈值回退 lockRSSI（是否解锁由调用方 unlockEnabled 门控）
        let d = SignalHysteresisEngine.checkProximity(
            effectiveRSSI: -75, unlockRSSI: FUn.UNLOCK_DISABLED, lockRSSI: lock)
        XCTAssertEqual(d.unlockThreshold, lock, "禁用哨兵下解锁阈值应回退锁定阈值")
        XCTAssertFalse(d.isClose)
        XCTAssertTrue(d.isAway)
    }

    func testLockDisabledSentinelDisablesAwayDetection() {
        // 锁定禁用哨兵：自动锁屏关闭；isClose 仍按解锁阈值，isAway 恒 false
        let near = SignalHysteresisEngine.checkProximity(
            effectiveRSSI: -59.9, unlockRSSI: unlock, lockRSSI: FUn.LOCK_DISABLED)
        XCTAssertTrue(near.isClose)
        XCTAssertFalse(near.isAway)

        let away = SignalHysteresisEngine.checkProximity(
            effectiveRSSI: -60.1, unlockRSSI: unlock, lockRSSI: FUn.LOCK_DISABLED)
        XCTAssertFalse(away.isClose)
        XCTAssertFalse(away.isAway, "锁定禁用后，任何信号都不得报告离开")
        XCTAssertEqual(away.lockThreshold, unlock, "解析阈值仍可回退用于展示/衰减封顶")
    }

    /// LOCK_DISABLED = 禁用自动锁屏：不得再报告 isAway（否则心跳/计时器仍会误锁）
    func testLockDisabledSentinelNeverReportsAway() {
        let d = SignalHysteresisEngine.checkProximity(
            effectiveRSSI: -95, unlockRSSI: -60, lockRSSI: SignalHysteresisEngine.lockDisabled)
        XCTAssertFalse(d.isAway, "LOCK_DISABLED 表示禁用自动锁屏，必须恒 isAway == false")
        XCTAssertFalse(d.isClose)
    }
}

/// 阈值解析与钳制、动态锁屏超时的边界测试
final class SignalHysteresisThresholdTests: XCTestCase {

    func testClampRSSIBoundaryValues() {
        XCTAssertEqual(SignalHysteresisEngine.clampRSSI(SignalHysteresisEngine.rssiRange.lowerBound), -95)
        XCTAssertEqual(SignalHysteresisEngine.clampRSSI(SignalHysteresisEngine.rssiRange.upperBound), -30)
    }

    func testClampRSSIOutOfRangeValues() {
        XCTAssertEqual(SignalHysteresisEngine.clampRSSI(-120), -95, "越下界钳到 -95")
        XCTAssertEqual(SignalHysteresisEngine.clampRSSI(-100), -95)
        XCTAssertEqual(SignalHysteresisEngine.clampRSSI(0), -30, "越上界钳到 -30")
        XCTAssertEqual(SignalHysteresisEngine.clampRSSI(1), -30)
    }

    func testClampRSSINormalValuePassesThrough() {
        XCTAssertEqual(SignalHysteresisEngine.clampRSSI(-60), -60)
    }

    func testResolvedLockThresholdNormalPair() {
        XCTAssertEqual(SignalHysteresisEngine.resolvedLockThreshold(unlockRSSI: -60, lockRSSI: -70), -70)
    }

    func testResolvedLockThresholdLockDisabledFallsBackToUnlock() {
        XCTAssertEqual(
            SignalHysteresisEngine.resolvedLockThreshold(unlockRSSI: -60, lockRSSI: FUn.LOCK_DISABLED),
            -60, "锁定禁用哨兵下锁定阈值回退解锁阈值（迟滞窗口关闭）")
    }

    func testResolvedLockThresholdIgnoresUnlockDisabledSentinel() {
        // lock 侧解析只认 lockDisabled 哨兵；unlock 侧哨兵不影响 lock 阈值
        XCTAssertEqual(
            SignalHysteresisEngine.resolvedLockThreshold(unlockRSSI: FUn.UNLOCK_DISABLED, lockRSSI: -70),
            -70)
    }

    func testResolvedLockThresholdBothDisabledPassesUnlockThrough() {
        // 双哨兵成对输入：lockDisabled 命中 → 透传 unlockRSSI（纯透传语义，不二次判哨兵）
        XCTAssertEqual(
            SignalHysteresisEngine.resolvedLockThreshold(unlockRSSI: FUn.UNLOCK_DISABLED, lockRSSI: FUn.LOCK_DISABLED),
            FUn.UNLOCK_DISABLED)
    }

    func testLockTimeoutMonotonicAcrossInterpolationBandAndContinuousAtEdges() {
        // 陡降/缓降/精确插值已在 UIAndUtilityTests 覆盖（经 FUn 转发同一实现）；
        // 此处补中间带单调性与两边界连续无跳变（引擎入口直测）
        let slopes = stride(from: -8.0, through: -1.0, by: 0.5).map { $0 }
        var previous = SignalHysteresisEngine.lockTimeout(slope: slopes[0])
        XCTAssertEqual(previous, 2.5, "快速档边界应取 fastLockTimeout")
        for slope in slopes.dropFirst() {
            let t = SignalHysteresisEngine.lockTimeout(slope: slope)
            XCTAssertGreaterThanOrEqual(t, previous, "下降斜率放缓（slope 上升）超时应单调不减")
            previous = t
        }
        XCTAssertEqual(previous, 5.0, "缓降档边界应取 base")
        XCTAssertEqual(SignalHysteresisEngine.lockTimeout(slope: -8.001), 2.5, accuracy: 0.01, "快速档边界外连续无跳变")
        XCTAssertEqual(SignalHysteresisEngine.lockTimeout(slope: -1.001), 5.0, accuracy: 0.001, "缓降档边界外连续无跳变")
    }

    // MARK: - 分层锁定判定

    func testLockFadeKindDistinguishesPlateauFallingDeep() {
        XCTAssertEqual(
            SignalHysteresisEngine.lockFadeKind(effectiveRSSI: -67, lockThreshold: -65, slope: 0),
            .plateau, "浅衰落且横盘应为遮挡")
        XCTAssertEqual(
            SignalHysteresisEngine.lockFadeKind(effectiveRSSI: -70, lockThreshold: -65, slope: -2),
            .falling, "浅衰落但持续下探应为离场趋势")
        XCTAssertEqual(
            SignalHysteresisEngine.lockFadeKind(effectiveRSSI: -78, lockThreshold: -65, slope: 0),
            .deep, "低于锁定阈值 12dB 以上应为深衰落")
    }

    func testTieredLockTimeoutUsesPlateauFallingDeepWindows() {
        XCTAssertEqual(lockUnlockDelayGap, 15, "穿戴设备默认迟滞带应至少 15 dB 以吸收手腕姿态阴影")
        XCTAssertEqual(
            SignalHysteresisEngine.lockTimeout(effectiveRSSI: -70, lockThreshold: -75, slope: 0, base: 15),
            35, "浅衰落横盘至少 35s")
        XCTAssertEqual(
            SignalHysteresisEngine.lockTimeout(effectiveRSSI: -80, lockThreshold: -75, slope: -2, base: 15),
            10, "持续下探标准窗 10s")
        XCTAssertEqual(
            SignalHysteresisEngine.lockTimeout(effectiveRSSI: -90, lockThreshold: -75, slope: 0, base: 15),
            4, "深衰落快锁 4s")
    }

    func testUserActivityWarmWindowProtectsShallowButNotDeepFade() {
        XCTAssertTrue(SignalHysteresisEngine.shouldSuppressLockForUserActivity(
            idleSeconds: 10, effectiveRSSI: -90, lockThreshold: -75), "15s 内任何衰落都保护")
        XCTAssertTrue(SignalHysteresisEngine.shouldSuppressLockForUserActivity(
            idleSeconds: 20, effectiveRSSI: -80, lockThreshold: -75), "180s 内浅衰落保护")
        XCTAssertTrue(SignalHysteresisEngine.shouldSuppressLockForUserActivity(
            idleSeconds: 90, effectiveRSSI: -80, lockThreshold: -75), "90s 看屏静止期浅衰落仍应保护")
        XCTAssertFalse(SignalHysteresisEngine.shouldSuppressLockForUserActivity(
            idleSeconds: 20, effectiveRSSI: -90, lockThreshold: -75), "15s 后深衰落不保护，确保真实离开快锁")
        XCTAssertFalse(SignalHysteresisEngine.shouldSuppressLockForUserActivity(
            idleSeconds: 185, effectiveRSSI: -80, lockThreshold: -75), "超过 180s 不再保护")
    }

    func testDisconnectLockTimeoutUsesWeakFastAndNearFieldGrace() {
        XCTAssertEqual(
            SignalHysteresisEngine.disconnectLockTimeout(preDisconnectRSSI: -70, unlockRSSI: -55),
            5, "弱信号断连 5s 快锁")
        XCTAssertEqual(
            SignalHysteresisEngine.disconnectLockTimeout(preDisconnectRSSI: -50, unlockRSSI: -55),
            10, "近场闪断 10s 宽限")
    }

    func testShouldStartDisconnectLockOnlyWhenAlreadyBelowLockThreshold() {
        XCTAssertTrue(
            SignalHysteresisEngine.shouldStartDisconnectLock(preDisconnectRSSI: -70, lockThreshold: -65),
            "已跌破锁定阈值的断连可作为离场证据")
        XCTAssertFalse(
            SignalHysteresisEngine.shouldStartDisconnectLock(preDisconnectRSSI: -55, lockThreshold: -65),
            "近场强信号断连不得快锁")
        XCTAssertFalse(
            SignalHysteresisEngine.shouldStartDisconnectLock(preDisconnectRSSI: -65, lockThreshold: -65),
            "恰好等于阈值不算离场")
    }
}
