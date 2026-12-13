// RangeRailView.swift
// 距离阈值分节适配层：保留 RangeRailGeometry 纯几何契约，渲染原生 Form Section

import SwiftUI
import FUnlockUI

// MARK: - 纯几何（可单测，不依赖视图）

enum RangeRailGeometry {
    static var minRSSI: Int { SignalHysteresisEngine.rssiRange.lowerBound }
    static var maxRSSI: Int { SignalHysteresisEngine.rssiRange.upperBound }
    private static var span: Double { Double(maxRSSI - minRSSI) }

    /// 左端 = 远（-95），右端 = 近（-30）
    static func position(forRSSI rssi: Int, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let clamped = min(max(rssi, minRSSI), maxRSSI)
        return CGFloat(Double(clamped - minRSSI) / span) * width
    }

    static func rssi(forX x: CGFloat, width: CGFloat) -> Int {
        guard width > 0 else { return minRSSI }
        let ratio = Double(min(max(x, 0), width)) / Double(width)
        let value = Double(minRSSI) + ratio * span
        return min(max(Int(value.rounded()), minRSSI), maxRSSI)
    }

    /// 锁定阈值必须先钳范围，再强制 lock < unlock；unlock 为禁用哨兵时不施加序关系
    static func clampLock(_ lock: Int, unlock: Int) -> Int {
        var value = min(max(lock, minRSSI), maxRSSI)
        if unlock != SignalHysteresisEngine.unlockDisabled {
            value = min(value, unlock - 1)
        }
        return min(max(value, minRSSI), maxRSSI)
    }

    /// 解锁阈值变化后的锁定联动：
    /// - 用户手动改过锁定 → 只修正越界，不覆盖用户选择
    /// - 否则按 lockUnlockDelayGap 拉开
    static func linkedLock(forUnlock unlock: Int, currentLock: Int, userModified: Bool) -> Int {
        if unlock == SignalHysteresisEngine.unlockDisabled {
            return clampLock(currentLock, unlock: unlock)
        }
        if userModified {
            return clampLock(currentLock, unlock: unlock)
        }
        return clampLock(unlock - lockUnlockDelayGap, unlock: unlock)
    }

    static func hysteresisGap(lock: Int, unlock: Int) -> Int {
        max(unlock - lock, 0)
    }

    static func isBufferNarrow(lock: Int, unlock: Int) -> Bool {
        hysteresisGap(lock: lock, unlock: unlock) < lockUnlockDelayGap
    }
}

// MARK: - 视图

struct RangeRailView: View {
    var manager: FUnManager
    var fun: FUn

    @State private var draftLock: Int
    @State private var draftUnlock: Int
    @State private var draftWake: Int
    @State private var draftPre: Int
    @State private var unlockEnabled: Bool
    /// 自动锁屏被禁用时 lockRSSI 是 -100 哨兵，不能直接塞进 -95...-30 的步进器
    @State private var lockDisabled: Bool
    /// 用户是否单独拖动/输入过锁定手柄：true 时解锁联动不再覆盖
    @State private var lockUserModified = false
    @State private var isDragging = false

    init(manager: FUnManager, fun: FUn) {
        self.manager = manager
        self.fun = fun
        let disabled = manager.unlockRSSI == FUn.UNLOCK_DISABLED
        let lockIsDisabled = manager.lockRSSI == FUn.LOCK_DISABLED
        let lockBase = lockIsDisabled ? RangeRailGeometry.maxRSSI - lockUnlockDelayGap : manager.lockRSSI
        let unlock = disabled ? min(lockBase + lockUnlockDelayGap,
                                    SignalHysteresisEngine.rssiRange.upperBound)
                              : manager.unlockRSSI
        _draftLock = State(initialValue: lockIsDisabled ? RangeRailGeometry.minRSSI : manager.lockRSSI)
        _draftUnlock = State(initialValue: unlock)
        _unlockEnabled = State(initialValue: !disabled)
        _lockDisabled = State(initialValue: lockIsDisabled)
        _draftWake = State(initialValue: Self.setting("wakeAdvance", default: FUn.defaultWakeAdvance))
        _draftPre = State(initialValue: Self.setting("preUnlockTrigger", default: FUn.defaultPreUnlockTrigger))
    }

    var body: some View {
        Section {
            ProximityThresholdSectionContent(
                values: RangeRailValues(
                    lockRSSI: draftLock,
                    unlockRSSI: draftUnlock,
                    unlockEnabled: unlockEnabled,
                    wakeAdvance: draftWake,
                    preUnlockTrigger: draftPre,
                    hysteresisGap: RangeRailGeometry.hysteresisGap(lock: draftLock, unlock: draftUnlock),
                    isBufferNarrow: RangeRailGeometry.isBufferNarrow(lock: draftLock, unlock: draftUnlock),
                    minRSSI: RangeRailGeometry.minRSSI,
                    maxRSSI: RangeRailGeometry.maxRSSI,
                    offsetRange: SignalHysteresisEngine.offsetRange,
                    liveRSSI: manager.rssi != nil ? currentSmoothedRSSI : nil
                ),
                labels: RangeRailLabels(
                    title: t("distance_threshold"),
                    setLockHere: t("overview_set_lock_here"),
                    setUnlockHere: t("overview_set_unlock_here"),
                    lock: t("lock"),
                    unlock: t("unlock"),
                    hysteresisBand: t("hysteresis_band"),
                    wakeAdvance: t("wake_advance"),
                    preUnlockTrigger: t("pre_unlock_trigger"),
                    disabled: t("status_disabled"),
                    enable: t("enable"),
                    revert: t("rail_revert"),
                    applyThresholds: t("apply_thresholds"),
                    applied: t("applied")
                ),
                canQuickSet: canQuickSet,
                isApplied: isApplied,
                onLockChange: { next in
                    lockDisabled = false
                    draftLock = RangeRailGeometry.clampLock(
                        next,
                        unlock: unlockEnabled ? draftUnlock : FUn.UNLOCK_DISABLED
                    )
                    lockUserModified = true
                },
                onUnlockChange: { next in
                    let clamped = min(max(next, RangeRailGeometry.minRSSI + 1), RangeRailGeometry.maxRSSI)
                    draftUnlock = clamped
                    draftLock = RangeRailGeometry.linkedLock(
                        forUnlock: clamped,
                        currentLock: draftLock,
                        userModified: lockUserModified
                    )
                },
                onWakeChange: { draftWake = $0 },
                onPreChange: { draftPre = $0 },
                onDragStateChange: { isDragging = $0 },
                onSetLockHere: setCurrentAsLock,
                onSetUnlockHere: setCurrentAsUnlock,
                onEnableUnlock: enableUnlock,
                onApply: apply,
                onRevert: revert
            )
        } header: {
            Text(t("distance_threshold"))
        }
        .onAppear(perform: syncFromStores)
        .onChange(of: manager.thresholdVersion) { _, _ in
            // 外部（配置档切换 / 校准向导 / 导入）改阈值后同步草稿；拖动中不打断
            if !isDragging { syncFromStores() }
        }
    }

    private var canQuickSet: Bool {
        manager.rssi != nil && !manager.isCalibrating
    }

    private var currentSmoothedRSSI: Int {
        Int(fun.signalSnapshot().effectiveRSSI.rounded())
    }

    private func setCurrentAsUnlock() {
        guard canQuickSet else { return }
        let value = min(max(currentSmoothedRSSI, RangeRailGeometry.minRSSI + 1),
                        RangeRailGeometry.maxRSSI)
        manager.setUnlockRSSI(value)
        syncFromStores()
    }

    private func setCurrentAsLock() {
        guard canQuickSet else { return }
        let value = min(max(currentSmoothedRSSI, RangeRailGeometry.minRSSI),
                        RangeRailGeometry.maxRSSI - 1)
        manager.setLockRSSI(value)
        syncFromStores()
    }

    private func enableUnlock() {
        unlockEnabled = true
        draftUnlock = min(max(draftLock + lockUnlockDelayGap, RangeRailGeometry.minRSSI + 1),
                          RangeRailGeometry.maxRSSI)
        draftLock = RangeRailGeometry.clampLock(draftLock, unlock: draftUnlock)
        lockUserModified = false
    }

    private var isApplied: Bool {
        let unlockMatches = unlockEnabled
            ? manager.unlockRSSI == draftUnlock
            : manager.unlockRSSI == FUn.UNLOCK_DISABLED
        let lockMatches = lockDisabled
            ? manager.lockRSSI == FUn.LOCK_DISABLED
            : manager.lockRSSI == draftLock
        return unlockMatches
            && lockMatches
            && Self.setting("wakeAdvance", default: FUn.defaultWakeAdvance) == draftWake
            && Self.setting("preUnlockTrigger", default: FUn.defaultPreUnlockTrigger) == draftPre
    }

    private func apply() {
        // 顺序与既有导入路径一致：unlock 先写（内部可能联动 lock），再以用户锁定值覆盖
        manager.setUnlockRSSI(unlockEnabled ? draftUnlock : FUn.UNLOCK_DISABLED)
        manager.setLockRSSI(lockDisabled ? FUn.LOCK_DISABLED : draftLock)
        manager.setWakeAdvance(draftWake)
        manager.setPreUnlockTrigger(draftPre)
        lockUserModified = false
        syncFromStores()
    }

    private func revert() {
        syncFromStores()
    }

    private func syncFromStores() {
        let disabled = manager.unlockRSSI == FUn.UNLOCK_DISABLED
        unlockEnabled = !disabled
        lockDisabled = manager.lockRSSI == FUn.LOCK_DISABLED
        draftLock = lockDisabled ? RangeRailGeometry.minRSSI : manager.lockRSSI
        let lockBase = lockDisabled ? RangeRailGeometry.maxRSSI - lockUnlockDelayGap : draftLock
        draftUnlock = disabled
            ? min(max(lockBase + lockUnlockDelayGap, RangeRailGeometry.minRSSI + 1),
                  RangeRailGeometry.maxRSSI)
            : manager.unlockRSSI
        draftWake = Self.setting("wakeAdvance", default: FUn.defaultWakeAdvance)
        draftPre = Self.setting("preUnlockTrigger", default: FUn.defaultPreUnlockTrigger)
        lockUserModified = false
    }

    private static func setting(_ key: String, default fallback: Int) -> Int {
        SignalHysteresisEngine.clampOffset(ConfigStore.shared.object(forKey: key) as? Int ?? fallback)
    }
}
