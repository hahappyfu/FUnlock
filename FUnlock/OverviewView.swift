// OverviewView.swift
// 总览：精密空间感知仪 + 交互式距离标尺（单屏完整呈现）

import SwiftUI

struct OverviewView: View {
    var manager: FUnManager
    var fun: FUn
    @Binding var showCalibration: Bool

    @AppStorage("enabled", store: ConfigStore.shared.defaults) private var enabled = true

    // 扫描状态
    @State private var isScanning = false
    @State private var frozenDevices: [DeviceSnapshot] = []
    @State private var scanTask: Task<Void, Never>?
    @State private var showUnbindConfirm = false
    @State private var isDeviceListExpanded = false

    /// Apple Watch 只展示稳定广播候选；GATT 派生行不作为绑定入口。
    private var bindableDevices: [DeviceSnapshot] {
        frozenDevices.filter(\.isBindableAdvertisementCandidate)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FUnlockTheme.Space.md) {
                if manager.monitoredDeviceName == nil {
                    noDeviceCard
                } else {
                    spatialCard
                    railCard
                }
            }
            .padding(.horizontal, FUnlockTheme.Space.lg)
            .padding(.top, FUnlockTheme.Space.md)
            .padding(.bottom, FUnlockTheme.Space.xl)
        }
        .onDisappear { stopScan() }
        .onReceive(NotificationCenter.default.publisher(for: AppDelegate.stopDeviceDiscoveryNotification)) { _ in
            // 设置窗口关闭/隐藏：停掉 UI 扫描任务并收起发现列表
            stopScan()
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                isDeviceListExpanded = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showDeviceRebind)) { _ in
            // 配对失效通知点击后：展开设备列表并开始扫描，用户可直接选择新 UUID。
            if !isDeviceListExpanded {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isDeviceListExpanded = true
                }
            }
            startScan()
        }
        .alert(t("unbind_confirm_title"), isPresented: $showUnbindConfirm) {
            Button(t("ok"), role: .destructive) {
                manager.unbindDevice()
                isDeviceListExpanded = false
                stopScan()
            }
            Button(t("cancel"), role: .cancel) {}
        } message: {
            Text(t("unbind_confirm_message"))
        }
    }

    // MARK: - 精密空间感知仪（紧凑水平布局）

    private var spatialCard: some View {
        FUnlockCard(padding: FUnlockTheme.Space.md, cornerRadius: FUnlockTheme.Radius.lg) {
            VStack(alignment: .leading, spacing: FUnlockTheme.Space.sm) {
                HStack(alignment: .center, spacing: FUnlockTheme.Space.md) {
                    radarEmblem

                    VStack(alignment: .leading, spacing: 4) {
                        Text(manager.monitoredDeviceName ?? "")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Circle()
                                .fill(presentationTone.fillColor)
                                .frame(width: 7, height: 7)
                            Text(scenarioText)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(presentationTone.textColor)
                        }
                    }

                    Spacer(minLength: FUnlockTheme.Space.sm)

                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(signalText)
                                .font(.title3.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.primary)
                            signalBars
                        }
                        HStack(spacing: 6) {
                            Button(t("calibration_wizard"), systemImage: "wand.and.stars") {
                                showCalibration = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            deviceMenu
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("\(manager.monitoredDeviceName ?? ""), \(scenarioText), \(signalText)"))

                if isDeviceListExpanded {
                    Hairline()
                    scanSection
                }
                if manager.isTemporarilyPaused {
                    pausedRow
                }
            }
        }
    }

    /// 几何同心雷达徽标：克制精细的测距环，替代模糊光晕
    private var radarEmblem: some View {
        ZStack {
            Circle()
                .strokeBorder(presentationTone.fillColor.opacity(0.14), lineWidth: 1)
                .frame(width: 58, height: 58)
            Circle()
                .strokeBorder(presentationTone.fillColor.opacity(0.26), lineWidth: 1)
                .frame(width: 44, height: 44)
            Circle()
                .fill(presentationTone.fillColor.opacity(0.12))
                .frame(width: 34, height: 34)
            Image(systemName: deviceIconName(for: manager.monitoredDeviceName ?? ""))
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(presentationTone.textColor)
        }
        .frame(width: 58, height: 58)
        .accessibilityHidden(true)
    }

    private var signalBars: some View {
        let hasSignal = manager.rssi != nil
        let count = hasSignal ? MenuBarPopoverView.signalBars(for: Double(manager.rssi ?? -100)) : 0
        return HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i < count ? presentationTone.fillColor : Color.primary.opacity(0.12))
                    .frame(width: 3.5, height: 5 + CGFloat(i) * 2.2)
            }
        }
        .frame(height: 15, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private var presentationTone: StatusTone {
        StatusPresentation.resolve(screen: manager.state.screen,
                                   connected: manager.connected,
                                   hasDevice: manager.monitoredDeviceName != nil).tone
    }

    // MARK: - 暂停提示条

    private var pausedRow: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            HStack(spacing: FUnlockTheme.Space.xs) {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(FUnlockTheme.State.amberText.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("pause_active"))
                        .font(.callout.weight(.medium))
                    Text(pauseDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: FUnlockTheme.Space.xs)
                Button(t("resume_now")) { manager.resumeFromPause() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: FUnlockTheme.Radius.md, style: .continuous)
                    .fill(FUnlockTheme.State.amberFill.color.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: FUnlockTheme.Radius.md, style: .continuous)
                    .strokeBorder(FUnlockTheme.State.amberFill.color.opacity(0.22), lineWidth: 1)
            )
        }
    }

    private var pauseDescription: String {
        if manager.temporaryPauseMode == .untilLock { return t("pause_until_lock") }
        guard let remaining = manager.pauseRemainingSeconds else { return t("pause_active") }
        let duration = Duration.seconds(Int(remaining))
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        return "\(t("pause_remaining")) \(duration)"
    }

    private var signalText: String {
        manager.rssi.map { "\($0) dBm" } ?? "-- dBm"
    }

    /// 设备更多操作菜单：切换设备 / 取消配对
    private var deviceMenu: some View {
        Menu {
            Button(t("change_device"), systemImage: "arrow.triangle.2.circlepath") {
                toggleDeviceList()
            }
            Divider()
            Button(t("unbind"), role: .destructive) {
                showUnbindConfirm = true
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: FUnlockTheme.Radius.sm, style: .continuous)
                        .fill(FUnlockTheme.Surface.well.color)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text(t("more_actions")))
    }

    private var railCard: some View {
        FUnlockCard(padding: FUnlockTheme.Space.md, cornerRadius: FUnlockTheme.Radius.lg) {
            RangeRailView(manager: manager, fun: fun)
        }
    }

    @ViewBuilder
    private var scanSection: some View {
        HStack(spacing: FUnlockTheme.Space.xs) {
            Text(t("select_device"))
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if isScanning {
                ProgressView().controlSize(.small)
            } else {
                Button(t("start_search")) { startScan() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        if !bindableDevices.isEmpty {
            VStack(spacing: 2) {
                ForEach(bindableDevices, id: \.uuid) { device in
                    DeviceRowView(device: device) {
                        manager.selectDevice(device)
                        stopScan()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            isDeviceListExpanded = false
                        }
                    }
                }
            }
        }
    }

    // MARK: - 未绑定设备引导

    private var noDeviceCard: some View {
        FUnlockCard(padding: FUnlockTheme.Space.lg, cornerRadius: FUnlockTheme.Radius.lg) {
            VStack(spacing: FUnlockTheme.Space.md) {
                VStack(spacing: FUnlockTheme.Space.xs) {
                    ZStack {
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                            .frame(width: 64, height: 64)
                        Circle()
                            .fill(FUnlockTheme.Surface.well.color)
                            .frame(width: 44, height: 44)
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    Text(t("select_device"))
                        .font(.headline)
                        .padding(.top, 4)
                    Text(t("scan_hint"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if isScanning {
                        ProgressView().controlSize(.small)
                            .padding(.top, 4)
                    } else {
                        Button(t("start_search")) { startScan() }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, FUnlockTheme.Space.sm)

                if !bindableDevices.isEmpty {
                    Hairline()
                    VStack(spacing: 2) {
                        ForEach(bindableDevices, id: \.uuid) { device in
                            DeviceRowView(device: device) {
                                manager.selectDevice(device)
                                stopScan()
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 扫描

    private func toggleDeviceList() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            isDeviceListExpanded.toggle()
        }
        if isDeviceListExpanded {
            startScan()
        } else {
            stopScan()
        }
    }

    private func startScan() {
        stopScan()
        isScanning = true
        frozenDevices = []
        manager.startScanning()
        scanTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { break }
                let boundUUID = fun.monitoredUUID
                let sorted = manager.discoveredDevices
                    .filter { boundUUID == nil || $0.uuid != boundUUID }
                    .sorted { $0.rssi > $1.rssi }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    frozenDevices = sorted
                }
            }
        }
    }

    private func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        manager.stopScanning()
    }

    // MARK: - 计算属性

    /// 距离场景（兼容 UNLOCK_DISABLED / LOCK_DISABLED 哨兵，供单测）
    enum ScenarioLevel: Equatable {
        case noSignal, veryClose, inRange, approaching, weakening, far

        var textKey: String {
            switch self {
            case .noSignal: "scenario_no_signal"
            case .veryClose: "scenario_very_close"
            case .inRange: "scenario_in_range"
            case .approaching: "scenario_approaching"
            case .weakening: "scenario_weakening"
            case .far: "scenario_far"
            }
        }

        var color: Color {
            switch self {
            case .veryClose, .inRange: FUnlockTheme.State.safeFill.color
            case .approaching, .weakening: FUnlockTheme.State.amberFill.color
            case .far: FUnlockTheme.State.dangerFill.color
            case .noSignal: FUnlockTheme.Text.secondary.color
            }
        }
    }

    static func scenarioLevel(lockRSSI: Int, unlockRSSI: Int, rssi: Int?) -> ScenarioLevel {
        guard let rssi else { return .noSignal }
        if rssi >= -45 { return .veryClose }
        let unlockDisabled = unlockRSSI == FUn.UNLOCK_DISABLED
        if !unlockDisabled && rssi >= unlockRSSI { return .inRange }
        // 锁定阈值解析：禁用哨兵时回退到解锁阈值（引擎 resolvedLockThreshold 同语义）
        let effectiveLock: Int
        if lockRSSI == FUn.LOCK_DISABLED {
            effectiveLock = unlockDisabled ? SignalHysteresisEngine.rssiRange.lowerBound : unlockRSSI
        } else {
            effectiveLock = lockRSSI
        }
        if rssi >= effectiveLock { return .approaching }
        if rssi >= effectiveLock - 10 { return .weakening }
        return .far
    }

    private var scenarioLevel: ScenarioLevel {
        Self.scenarioLevel(lockRSSI: manager.lockRSSI, unlockRSSI: manager.unlockRSSI, rssi: manager.rssi)
    }

    private var scenarioText: String { t(scenarioLevel.textKey) }
}

// MARK: - 设备行

private struct DeviceRowView: View {
    let device: DeviceSnapshot
    let onSelect: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: FUnlockTheme.Space.xs) {
                Image(systemName: deviceIconName(for: device.name))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let mac = device.macAddr {
                        Text(mac.replacingOccurrences(of: "-", with: ":").uppercased())
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: FUnlockTheme.Space.xs)
                Text("\(device.rssi) dBm")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(rssiColor(device.rssi))
            }
            .padding(.horizontal, FUnlockTheme.Space.xs)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: FUnlockTheme.Radius.md, style: .continuous)
                    .fill(isHovering ? FUnlockTheme.Surface.well.color : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : FUnlockTheme.Motion.fast, value: isHovering)
        .onHover { isHovering = $0 }
    }

    /// 与菜单栏信号档位同源（-60 / -75 单测锁定）
    private func rssiColor(_ rssi: Int) -> Color {
        switch MenuBarPopoverView.signalLevel(for: Double(rssi)) {
        case .excellent: FUnlockTheme.State.safeFill.color
        case .good: FUnlockTheme.State.amberFill.color
        case .weak: FUnlockTheme.State.dangerFill.color
        }
    }
}
