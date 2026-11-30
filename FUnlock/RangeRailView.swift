// RangeRailView.swift
// 交互式距离标尺：单根 -95…-30 dBm 校准轨道 + 刻度标尺 + 双拖拽手柄 + 2×2 组合步进器 + 应用栏

import SwiftUI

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
    /// 用户是否单独拖动/输入过锁定手柄：true 时解锁联动不再覆盖
    @State private var lockUserModified = false
    @State private var isDragging = false
    @FocusState private var focusedHandle: Handle?

    private enum Handle: Hashable { case lock, unlock }

    private let railHeight: CGFloat = 44
    private let trackHeight: CGFloat = 12
    private let trackTop: CGFloat = 16
    private let scaleMarks: [Int] = [-95, -80, -65, -50, -30]

    init(manager: FUnManager, fun: FUn) {
        self.manager = manager
        self.fun = fun
        let disabled = manager.unlockRSSI == FUn.UNLOCK_DISABLED
        let unlock = disabled ? min(manager.lockRSSI + lockUnlockDelayGap,
                                    SignalHysteresisEngine.rssiRange.upperBound)
                              : manager.unlockRSSI
        _draftLock = State(initialValue: manager.lockRSSI)
        _draftUnlock = State(initialValue: unlock)
        _unlockEnabled = State(initialValue: !disabled)
        _draftWake = State(initialValue: Self.setting("wakeAdvance", default: FUn.defaultWakeAdvance))
        _draftPre = State(initialValue: Self.setting("preUnlockTrigger", default: FUn.defaultPreUnlockTrigger))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FUnlockTheme.Space.md) {
            cardHeader
            VStack(alignment: .leading, spacing: 6) {
                rail
                scaleAxis
            }
            legend
            Hairline()
            steppers
            Hairline()
            actionBar
        }
        .onAppear(perform: syncFromStores)
        .onChange(of: manager.thresholdVersion) { _, _ in
            // 外部（配置档切换 / 校准向导 / 导入）改阈值后同步草稿；拖动中不打断
            if !isDragging { syncFromStores() }
        }
    }

    // MARK: - 标题与快捷采样

    private var cardHeader: some View {
        HStack(spacing: FUnlockTheme.Space.xs) {
            Text(t("distance_threshold"))
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer(minLength: FUnlockTheme.Space.xs)
            Button(t("overview_set_lock_here")) { setCurrentAsLock() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canQuickSet)
            Button(t("overview_set_unlock_here")) { setCurrentAsUnlock() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canQuickSet)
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

    // MARK: - 校准轨道

    private var rail: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .topLeading) {
                track
                zones(width: width)
                offsetTicks(width: width)
                liveSignalMarker(width: width)
                lockHandle(width: width)
                if unlockEnabled {
                    unlockHandle(width: width)
                }
            }
            .coordinateSpace(name: "rail")
        }
        .frame(height: railHeight)
    }

    private var track: some View {
        Capsule()
            .fill(FUnlockTheme.Surface.well.color)
            .frame(height: trackHeight)
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .offset(y: trackTop)
    }

    private func zones(width: CGFloat) -> some View {
        let lockX = RangeRailGeometry.position(forRSSI: draftLock, width: width)
        let unlockX = unlockEnabled
            ? RangeRailGeometry.position(forRSSI: draftUnlock, width: width)
            : width
        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(FUnlockTheme.State.dangerFill.color.opacity(0.18))
                .frame(width: lockX, height: trackHeight)
            Rectangle()
                .fill(FUnlockTheme.State.amberFill.color.opacity(0.20))
                .frame(width: max(unlockX - lockX, 0), height: trackHeight)
                .offset(x: lockX)
            Rectangle()
                .fill(FUnlockTheme.State.safeFill.color.opacity(0.20))
                .frame(width: max(width - unlockX, 0), height: trackHeight)
                .offset(x: unlockX)
        }
        .frame(width: width, height: trackHeight, alignment: .leading)
        .clipShape(Capsule())
        .offset(y: trackTop)
        .allowsHitTesting(false)
    }

    /// 唤醒提前 / 预解锁触发刻度：两条轻细虚线
    private func offsetTicks(width: CGFloat) -> some View {
        Group {
            if unlockEnabled {
                tick(width: width, value: draftUnlock - draftWake, dash: [3, 2])
                tick(width: width, value: draftUnlock - draftPre, dash: [1, 2])
            }
        }
        .allowsHitTesting(false)
    }

    private func tick(width: CGFloat, value: Int, dash: [CGFloat]) -> some View {
        let x = RangeRailGeometry.position(forRSSI: value, width: width)
        return Path { path in
            path.move(to: CGPoint(x: x, y: trackTop - 3))
            path.addLine(to: CGPoint(x: x, y: trackTop + trackHeight + 3))
        }
        .stroke(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: dash))
    }

    /// 统一实时平滑信号标针（替代旧版重叠的黑线+蓝点）
    @ViewBuilder
    private func liveSignalMarker(width: CGFloat) -> some View {
        if manager.rssi != nil {
            let rssi = currentSmoothedRSSI
            let x = RangeRailGeometry.position(forRSSI: rssi, width: width)
            ZStack {
                Capsule()
                    .fill(FUnlockTheme.Accent.base.color)
                    .frame(width: 2.5, height: trackHeight + 10)
                Circle()
                    .fill(FUnlockTheme.Accent.base.color)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(FUnlockTheme.Surface.card.color, lineWidth: 2))
            }
            .position(x: x, y: trackTop + trackHeight / 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// 底部刻度标尺（-95 … -30 dBm）
    private var scaleAxis: some View {
        HStack {
            ForEach(scaleMarks, id: \.self) { mark in
                Text("\(mark)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                if mark != scaleMarks.last {
                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - 拖拽手柄

    private func lockHandle(width: CGFloat) -> some View {
        let x = RangeRailGeometry.position(forRSSI: draftLock, width: width)
        return handle(.lock, x: x, color: FUnlockTheme.State.dangerFill.color, value: draftLock,
                      label: t("lock"), width: width)
    }

    private func unlockHandle(width: CGFloat) -> some View {
        let x = RangeRailGeometry.position(forRSSI: draftUnlock, width: width)
        return handle(.unlock, x: x, color: FUnlockTheme.State.safeFill.color, value: draftUnlock,
                      label: t("unlock"), width: width)
    }

    private func handle(_ id: Handle, x: CGFloat, color: Color, value: Int,
                        label: String, width: CGFloat) -> some View {
        Capsule()
            .fill(color)
            .frame(width: 14, height: 24)
            .overlay(
                Capsule()
                    .fill(Color.white.opacity(0.75))
                    .frame(width: 2, height: 8)
            )
            .overlay(
                Capsule().strokeBorder(FUnlockTheme.Surface.card.color, lineWidth: 2)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 3, x: 0, y: 1)
            .overlay(
                Capsule()
                    .strokeBorder(focusedHandle == id ? FUnlockTheme.Accent.base.color : .clear,
                                  lineWidth: 2)
                    .padding(-3)
            )
            .frame(width: 26, height: 34)
            .contentShape(Rectangle())
            .position(x: x, y: trackTop + trackHeight / 2)
            .gesture(dragGesture(id, width: width))
            .focusable()
            .focused($focusedHandle, equals: id)
            .focusEffectDisabled()
            .onKeyPress { press in keyAdjust(press, handle: id) }
            .accessibilityElement()
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text("\(value) dBm"))
            .accessibilityAdjustableAction { direction in
                adjust(id, by: direction == .increment ? 1 : -1)
            }
    }

    private func dragGesture(_ id: Handle, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("rail"))
            .onChanged { drag in
                isDragging = true
                let rssi = RangeRailGeometry.rssi(forX: drag.location.x, width: width)
                switch id {
                case .lock:
                    draftLock = RangeRailGeometry.clampLock(
                        rssi, unlock: unlockEnabled ? draftUnlock : FUn.UNLOCK_DISABLED)
                    lockUserModified = true
                case .unlock:
                    draftUnlock = min(max(rssi, RangeRailGeometry.minRSSI + 1),
                                      RangeRailGeometry.maxRSSI)
                    draftLock = RangeRailGeometry.linkedLock(forUnlock: draftUnlock,
                                                             currentLock: draftLock,
                                                             userModified: lockUserModified)
                }
            }
            .onEnded { _ in isDragging = false }
    }

    private func keyAdjust(_ press: KeyPress, handle id: Handle) -> KeyPress.Result {
        let step = press.modifiers.contains(.shift) ? 5 : 1
        switch press.key {
        case .leftArrow:
            adjust(id, by: -step)
            return .handled
        case .rightArrow:
            adjust(id, by: step)
            return .handled
        case .home:
            setValue(id, to: id == .lock
                     ? RangeRailGeometry.minRSSI
                     : RangeRailGeometry.minRSSI + 1)
            return .handled
        case .end:
            setValue(id, to: id == .lock
                     ? (unlockEnabled ? draftUnlock - 1 : RangeRailGeometry.maxRSSI)
                     : RangeRailGeometry.maxRSSI)
            return .handled
        default:
            return .ignored
        }
    }

    private func adjust(_ id: Handle, by delta: Int) {
        let target = (id == .lock ? draftLock : draftUnlock) + delta
        setValue(id, to: target)
    }

    private func setValue(_ id: Handle, to value: Int) {
        switch id {
        case .lock:
            draftLock = RangeRailGeometry.clampLock(
                value, unlock: unlockEnabled ? draftUnlock : FUn.UNLOCK_DISABLED)
            lockUserModified = true
        case .unlock:
            let clamped = min(max(value, RangeRailGeometry.minRSSI + 1), RangeRailGeometry.maxRSSI)
            draftUnlock = clamped
            draftLock = RangeRailGeometry.linkedLock(forUnlock: clamped,
                                                     currentLock: draftLock,
                                                     userModified: lockUserModified)
        }
    }

    // MARK: - 图例

    private var legend: some View {
        HStack(spacing: FUnlockTheme.Space.md) {
            legendItem(color: FUnlockTheme.State.dangerFill.color, text: t("lock"))
            legendItem(color: FUnlockTheme.State.amberFill.color, text: t("hysteresis_band"))
            legendItem(color: FUnlockTheme.State.safeFill.color, text: t("unlock"))
            Spacer(minLength: 0)
            if unlockEnabled {
                let gap = RangeRailGeometry.hysteresisGap(lock: draftLock, unlock: draftUnlock)
                let narrow = RangeRailGeometry.isBufferNarrow(lock: draftLock, unlock: draftUnlock)
                HStack(spacing: 4) {
                    if narrow {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(FUnlockTheme.State.dangerText.color)
                    }
                    Text("\(gap) dB")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(narrow ? FUnlockTheme.State.dangerText.color : .secondary)
                }
                .help(t("hysteresis_band"))
            }
        }
        .font(.caption)
    }

    private func legendItem(color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 2×2 组合步进器

    private var steppers: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                            GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading,
                  spacing: FUnlockTheme.Space.md) {
            stepperCell(title: t("lock"), value: draftLock,
                        range: RangeRailGeometry.minRSSI...(-31), unit: "dBm") { next in
                setValue(.lock, to: next)
            }
            if unlockEnabled {
                stepperCell(title: t("unlock"), value: draftUnlock,
                            range: (RangeRailGeometry.minRSSI + 1)...RangeRailGeometry.maxRSSI,
                            unit: "dBm") { next in
                    setValue(.unlock, to: next)
                }
            } else {
                disabledUnlockCell
            }
            stepperCell(title: t("wake_advance"), value: draftWake,
                        range: SignalHysteresisEngine.offsetRange, unit: "dB",
                        detail: unlockEnabled ? "→ \(max(draftUnlock - draftWake, -100)) dBm" : nil) { next in
                draftWake = next
            }
            stepperCell(title: t("pre_unlock_trigger"), value: draftPre,
                        range: SignalHysteresisEngine.offsetRange, unit: "dB",
                        detail: unlockEnabled ? "→ \(max(draftUnlock - draftPre, -100)) dBm" : nil) { next in
                draftPre = next
            }
        }
    }

    private func stepperCell(title: String, value: Int, range: ClosedRange<Int>,
                             unit: String, detail: String? = nil,
                             onSet: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let detail {
                    Text(detail)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    stepButton("minus") { onSet(max(value - 1, range.lowerBound)) }
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 1, height: 16)
                    TextField("", value: Binding(
                        get: { value },
                        set: { onSet(min(max($0, range.lowerBound), range.upperBound)) }
                    ), format: .number)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.center)
                        .font(.callout.monospacedDigit().weight(.medium))
                        .frame(width: 48)
                        .accessibilityLabel(Text(title + " \(unit)"))
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 1, height: 16)
                    stepButton("plus") { onSet(min(value + 1, range.upperBound)) }
                }
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: FUnlockTheme.Radius.sm, style: .continuous)
                        .fill(FUnlockTheme.Surface.well.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: FUnlockTheme.Radius.sm, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(symbol == "plus" ? "+" : "−"))
    }

    private var disabledUnlockCell: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("unlock"))
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(t("disabled"))
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                Button(t("enabled"), action: enableUnlock)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private func enableUnlock() {
        unlockEnabled = true
        draftUnlock = min(max(draftLock + lockUnlockDelayGap, RangeRailGeometry.minRSSI + 1),
                          RangeRailGeometry.maxRSSI)
        draftLock = RangeRailGeometry.clampLock(draftLock, unlock: draftUnlock)
        lockUserModified = false
    }

    // MARK: - 应用栏

    private var actionBar: some View {
        HStack(spacing: FUnlockTheme.Space.xs) {
            Spacer(minLength: 0)
            if !isApplied {
                Button(t("rail_revert"), action: revert)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            }
            Button(action: apply) {
                if isApplied {
                    Label(t("applied"), systemImage: "checkmark")
                } else {
                    Text(t("apply_thresholds"))
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(isApplied)
        }
    }

    private var isApplied: Bool {
        let unlockMatches = unlockEnabled
            ? manager.unlockRSSI == draftUnlock
            : manager.unlockRSSI == FUn.UNLOCK_DISABLED
        return unlockMatches
            && manager.lockRSSI == draftLock
            && Self.setting("wakeAdvance", default: FUn.defaultWakeAdvance) == draftWake
            && Self.setting("preUnlockTrigger", default: FUn.defaultPreUnlockTrigger) == draftPre
    }

    // MARK: - 读写

    private func apply() {
        // 顺序与既有导入路径一致：unlock 先写（内部可能联动 lock），再以用户锁定值覆盖
        manager.setUnlockRSSI(unlockEnabled ? draftUnlock : FUn.UNLOCK_DISABLED)
        manager.setLockRSSI(draftLock)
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
        draftLock = manager.lockRSSI
        draftUnlock = disabled
            ? min(max(draftLock + lockUnlockDelayGap, RangeRailGeometry.minRSSI + 1),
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
