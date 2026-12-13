// ProximityRangeRail.swift
// Minimalist Apple HIG dual-knob proximity slider + native Form threshold rows.

import SwiftUI

public struct RangeRailLabels: Equatable, Sendable {
    public let title: String
    public let setLockHere: String
    public let setUnlockHere: String
    public let lock: String
    public let unlock: String
    public let hysteresisBand: String
    public let wakeAdvance: String
    public let preUnlockTrigger: String
    public let disabled: String
    public let enable: String
    public let revert: String
    public let applyThresholds: String
    public let applied: String

    public init(
        title: String,
        setLockHere: String,
        setUnlockHere: String,
        lock: String,
        unlock: String,
        hysteresisBand: String,
        wakeAdvance: String,
        preUnlockTrigger: String,
        disabled: String,
        enable: String,
        revert: String,
        applyThresholds: String,
        applied: String
    ) {
        self.title = title
        self.setLockHere = setLockHere
        self.setUnlockHere = setUnlockHere
        self.lock = lock
        self.unlock = unlock
        self.hysteresisBand = hysteresisBand
        self.wakeAdvance = wakeAdvance
        self.preUnlockTrigger = preUnlockTrigger
        self.disabled = disabled
        self.enable = enable
        self.revert = revert
        self.applyThresholds = applyThresholds
        self.applied = applied
    }
}

public struct RangeRailValues: Equatable, Sendable {
    public let lockRSSI: Int
    public let unlockRSSI: Int
    public let unlockEnabled: Bool
    public let wakeAdvance: Int
    public let preUnlockTrigger: Int
    public let hysteresisGap: Int
    public let isBufferNarrow: Bool
    public let minRSSI: Int
    public let maxRSSI: Int
    public let offsetRange: ClosedRange<Int>
    public let liveRSSI: Int?

    public init(
        lockRSSI: Int,
        unlockRSSI: Int,
        unlockEnabled: Bool,
        wakeAdvance: Int,
        preUnlockTrigger: Int,
        hysteresisGap: Int,
        isBufferNarrow: Bool,
        minRSSI: Int,
        maxRSSI: Int,
        offsetRange: ClosedRange<Int>,
        liveRSSI: Int?
    ) {
        self.lockRSSI = lockRSSI
        self.unlockRSSI = unlockRSSI
        self.unlockEnabled = unlockEnabled
        self.wakeAdvance = wakeAdvance
        self.preUnlockTrigger = preUnlockTrigger
        self.hysteresisGap = hysteresisGap
        self.isBufferNarrow = isBufferNarrow
        self.minRSSI = minRSSI
        self.maxRSSI = maxRSSI
        self.offsetRange = offsetRange
        self.liveRSSI = liveRSSI
    }
}

public struct ProximityThresholdSectionContent: View {
    public let values: RangeRailValues
    public let labels: RangeRailLabels
    public let canQuickSet: Bool
    public let isApplied: Bool

    public let onLockChange: (Int) -> Void
    public let onUnlockChange: (Int) -> Void
    public let onWakeChange: (Int) -> Void
    public let onPreChange: (Int) -> Void
    public let onDragStateChange: (Bool) -> Void
    public let onSetLockHere: () -> Void
    public let onSetUnlockHere: () -> Void
    public let onEnableUnlock: () -> Void
    public let onApply: () -> Void
    public let onRevert: () -> Void

    @FocusState private var focusedHandle: Handle?
    @State private var showKeyboardFocusRing = false
    @State private var isPointerDragging = false

    private enum Handle: Hashable { case lock, unlock }

    private let railHeight: CGFloat = 30
    private let trackHeight: CGFloat = 5
    private let scaleMarks: [Int] = [-95, -80, -65, -50, -30]

    public init(
        values: RangeRailValues,
        labels: RangeRailLabels,
        canQuickSet: Bool,
        isApplied: Bool,
        onLockChange: @escaping (Int) -> Void,
        onUnlockChange: @escaping (Int) -> Void,
        onWakeChange: @escaping (Int) -> Void,
        onPreChange: @escaping (Int) -> Void,
        onDragStateChange: @escaping (Bool) -> Void,
        onSetLockHere: @escaping () -> Void,
        onSetUnlockHere: @escaping () -> Void,
        onEnableUnlock: @escaping () -> Void,
        onApply: @escaping () -> Void,
        onRevert: @escaping () -> Void
    ) {
        self.values = values
        self.labels = labels
        self.canQuickSet = canQuickSet
        self.isApplied = isApplied
        self.onLockChange = onLockChange
        self.onUnlockChange = onUnlockChange
        self.onWakeChange = onWakeChange
        self.onPreChange = onPreChange
        self.onDragStateChange = onDragStateChange
        self.onSetLockHere = onSetLockHere
        self.onSetUnlockHere = onSetUnlockHere
        self.onEnableUnlock = onEnableUnlock
        self.onApply = onApply
        self.onRevert = onRevert
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: FUnlockDesign.Space.sm) {
            headerRow
            VStack(alignment: .leading, spacing: 4) {
                railTrack
                scaleAxis
            }
        }
        .padding(.vertical, 2)

        ThresholdStepperRow(
            title: labels.lock,
            value: values.lockRSSI,
            range: values.minRSSI ... (
                values.unlockEnabled
                    ? max(values.minRSSI, min(values.maxRSSI - 1, values.unlockRSSI - 1))
                    : values.maxRSSI - 1
            ),
            unit: "dBm",
            onChange: onLockChange
        )

        if values.unlockEnabled {
            ThresholdStepperRow(
                title: labels.unlock,
                value: values.unlockRSSI,
                range: (values.minRSSI + 1) ... values.maxRSSI,
                unit: "dBm",
                onChange: onUnlockChange
            )
        } else {
            LabeledContent(labels.unlock) {
                HStack(spacing: FUnlockDesign.Space.xs) {
                    Text(labels.disabled)
                        .font(.callout)
                        .foregroundStyle(FUnlockDesign.Text.tertiary)
                    Button(labels.enable, action: onEnableUnlock)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }

        ThresholdStepperRow(
            title: labels.wakeAdvance,
            subtitle: values.unlockEnabled ? "→ \(max(values.unlockRSSI - values.wakeAdvance, -100)) dBm" : nil,
            value: values.wakeAdvance,
            range: values.offsetRange,
            unit: "dB",
            onChange: onWakeChange
        )
        .disabled(!values.unlockEnabled)

        ThresholdStepperRow(
            title: labels.preUnlockTrigger,
            subtitle: values.unlockEnabled ? "→ \(max(values.unlockRSSI - values.preUnlockTrigger, -100)) dBm" : nil,
            value: values.preUnlockTrigger,
            range: values.offsetRange,
            unit: "dB",
            onChange: onPreChange
        )
        .disabled(!values.unlockEnabled)

        if !isApplied {
            HStack(spacing: FUnlockDesign.Space.xs) {
                Spacer(minLength: 0)
                Button(labels.revert, action: onRevert)
                    .buttonStyle(.bordered)
                Button(labels.applyThresholds, action: onApply)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: FUnlockDesign.Space.xs) {
            if values.unlockEnabled {
                HStack(spacing: 4) {
                    if values.isBufferNarrow {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.caption2)
                            .foregroundStyle(UITone.amber.textColor)
                            .accessibilityHidden(true)
                    }
                    Text("\(labels.hysteresisBand) \(values.hysteresisGap) dB")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(values.isBufferNarrow ? UITone.amber.textColor : FUnlockDesign.Text.secondary)
                }
            }

            Spacer(minLength: FUnlockDesign.Space.xs)

            Button(labels.setLockHere, action: onSetLockHere)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canQuickSet)
            Button(labels.setUnlockHere, action: onSetUnlockHere)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canQuickSet)
        }
    }

    // MARK: - Minimal Apple Dual-Knob Track

    private var railTrack: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let centerY = railHeight / 2
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.11))
                    .frame(height: trackHeight)

                activeRangeBand(width: width)
                offsetTicks(width: width, centerY: centerY)
                liveSignalMarker(width: width, centerY: centerY)
                knobView(.lock, x: xPosition(for: values.lockRSSI, width: width), centerY: centerY, value: values.lockRSSI, label: labels.lock, width: width)
                if values.unlockEnabled {
                    knobView(.unlock, x: xPosition(for: values.unlockRSSI, width: width), centerY: centerY, value: values.unlockRSSI, label: labels.unlock, width: width)
                }
            }
            .coordinateSpace(name: "proximityRail")
        }
        .frame(height: railHeight)
    }

    private func activeRangeBand(width: CGFloat) -> some View {
        let lockX = xPosition(for: values.lockRSSI, width: width)
        let unlockX = values.unlockEnabled ? xPosition(for: values.unlockRSSI, width: width) : width
        return Capsule()
            .fill(Color.accentColor.opacity(0.28))
            .frame(width: max(unlockX - lockX, 0), height: trackHeight)
            .offset(x: lockX)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func offsetTicks(width: CGFloat, centerY: CGFloat) -> some View {
        if values.unlockEnabled {
            tickLine(x: xPosition(for: values.unlockRSSI - values.wakeAdvance, width: width), centerY: centerY, dash: [2.5, 2])
            tickLine(x: xPosition(for: values.unlockRSSI - values.preUnlockTrigger, width: width), centerY: centerY, dash: [1.5, 2])
        }
    }

    private func tickLine(x: CGFloat, centerY: CGFloat, dash: [CGFloat]) -> some View {
        Path { path in
            path.move(to: CGPoint(x: x, y: centerY - 6))
            path.addLine(to: CGPoint(x: x, y: centerY + 6))
        }
        .stroke(Color.primary.opacity(0.24), style: StrokeStyle(lineWidth: 1, dash: dash))
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func liveSignalMarker(width: CGFloat, centerY: CGFloat) -> some View {
        if let rssi = values.liveRSSI {
            let x = xPosition(for: rssi, width: width)
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 2.5, height: 14)
                .position(x: x, y: centerY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func knobView(
        _ id: Handle,
        x: CGFloat,
        centerY: CGFloat,
        value: Int,
        label: String,
        width: CGFloat
    ) -> some View {
        let focusVisible = focusedHandle == id && !isPointerDragging
        return Circle()
            .fill(Color.white)
            .frame(width: 16, height: 16)
            .overlay(
                Circle()
                    .strokeBorder(Color.black.opacity(0.16), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 2, x: 0, y: 1)
            .overlay(
                Circle()
                    .strokeBorder(focusVisible ? Color.accentColor : .clear, lineWidth: 2)
                    .padding(-3)
            )
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .position(x: x, y: centerY)
            .gesture(dragGesture(id, width: width))
            .focusable(interactions: .edit)
            .focused($focusedHandle, equals: id)
            .focusEffectDisabled()
            .onKeyPress { press in
                showKeyboardFocusRing = true
                return keyAdjust(press, handle: id)
            }
            .onChange(of: focusedHandle) { _, newFocus in
                if newFocus == nil { showKeyboardFocusRing = false }
            }
            .accessibilityElement()
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text("\(value) dBm"))
            .accessibilityAdjustableAction { direction in
                adjust(id, by: direction == .increment ? 1 : -1)
            }
    }

    private func dragGesture(_ id: Handle, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("proximityRail"))
            .onChanged { drag in
                showKeyboardFocusRing = false
                isPointerDragging = true
                onDragStateChange(true)
                let rssi = rssiForX(drag.location.x, width: width)
                switch id {
                case .lock: onLockChange(rssi)
                case .unlock: onUnlockChange(rssi)
                }
            }
            .onEnded { _ in
                isPointerDragging = false
                onDragStateChange(false)
            }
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
            let target = (id == .lock) ? values.minRSSI : values.minRSSI + 1
            if id == .lock { onLockChange(target) } else { onUnlockChange(target) }
            return .handled
        case .end:
            let target = (id == .lock)
                ? (values.unlockEnabled ? values.unlockRSSI - 1 : values.maxRSSI)
                : values.maxRSSI
            if id == .lock { onLockChange(target) } else { onUnlockChange(target) }
            return .handled
        default:
            return .ignored
        }
    }

    private func adjust(_ id: Handle, by delta: Int) {
        switch id {
        case .lock: onLockChange(values.lockRSSI + delta)
        case .unlock: onUnlockChange(values.unlockRSSI + delta)
        }
    }

    /// 轨道两端各留 8pt（旋钮半径），极端手柄不会越出可视区域
    private let knobRadius: CGFloat = 8
    private func xPosition(for rssi: Int, width: CGFloat) -> CGFloat {
        guard width > 0 else { return knobRadius }
        let span = Double(max(values.maxRSSI - values.minRSSI, 1))
        let clamped = min(max(rssi, values.minRSSI), values.maxRSSI)
        let usableWidth = max(width - knobRadius * 2, 1)
        return knobRadius + CGFloat(Double(clamped - values.minRSSI) / span) * usableWidth
    }
    private func rssiForX(_ x: CGFloat, width: CGFloat) -> Int {
        guard width > 0 else { return values.minRSSI }
        let span = Double(max(values.maxRSSI - values.minRSSI, 1))
        let usableWidth = max(width - knobRadius * 2, 1)
        let ratio = Double(min(max(x - knobRadius, 0), usableWidth)) / Double(usableWidth)
        let raw = Int((Double(values.minRSSI) + ratio * span).rounded())
        return min(max(raw, values.minRSSI), values.maxRSSI)
    }
    private var scaleAxis: some View {
        GeometryReader { geo in
            ForEach(scaleMarks, id: \.self) { mark in
                Text("\(mark)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(FUnlockDesign.Text.tertiary)
                    .position(x: xPosition(for: mark, width: geo.size.width), y: 8)
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }
}

#Preview("ProximityThresholdSectionContent") {
    Form {
        Section("距离阈值") {
            ProximityThresholdSectionContent(
                values: RangeRailValues(
                    lockRSSI: -80,
                    unlockRSSI: -60,
                    unlockEnabled: true,
                    wakeAdvance: 20,
                    preUnlockTrigger: 10,
                    hysteresisGap: 20,
                    isBufferNarrow: false,
                    minRSSI: -95,
                    maxRSSI: -30,
                    offsetRange: 0 ... 20,
                    liveRSSI: -56
                ),
                labels: RangeRailLabels(
                    title: "距离阈值",
                    setLockHere: "当前位置设为锁屏",
                    setUnlockHere: "当前位置设为解锁",
                    lock: "锁定",
                    unlock: "解锁",
                    hysteresisBand: "防误锁缓冲带",
                    wakeAdvance: "唤醒提前量",
                    preUnlockTrigger: "预解锁触发量",
                    disabled: "已禁用",
                    enable: "启用",
                    revert: "还原",
                    applyThresholds: "应用阈值",
                    applied: "已应用"
                ),
                canQuickSet: true,
                isApplied: true,
                onLockChange: { _ in },
                onUnlockChange: { _ in },
                onWakeChange: { _ in },
                onPreChange: { _ in },
                onDragStateChange: { _ in },
                onSetLockHere: {},
                onSetUnlockHere: {},
                onEnableUnlock: {},
                onApply: {},
                onRevert: {}
            )
        }
    }
    .formStyle(.grouped)
    .frame(width: 540, height: 340)
}
