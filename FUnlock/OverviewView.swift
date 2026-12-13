// OverviewView.swift
// 总览：原生 macOS Form(.grouped) 布局 —— 设备状态分节 + 距离阈值分节

import SwiftUI
import FUnlockUI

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
        Form {
            if manager.monitoredDeviceName == nil {
                Section {
                    noDeviceContent
                }
            } else {
                Section {
                    deviceStatusContent
                }
                RangeRailView(manager: manager, fun: fun)
            }
        }
        .formStyle(.grouped)
        .onDisappear { stopScan() }
        .onReceive(NotificationCenter.default.publisher(for: AppDelegate.stopDeviceDiscoveryNotification)) { _ in
            // 设置窗口关闭/隐藏：停掉 UI 扫描任务并收起发现列表
            stopScan()
            withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.smooth) {
                isDeviceListExpanded = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showDeviceRebind)) { _ in
            // 配对失效通知点击后：展开设备列表并开始扫描，用户可直接选择新 UUID。
            if !isDeviceListExpanded {
                withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.smooth) {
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

    // MARK: - 设备状态分节

    private var deviceStatusContent: some View {
        let presentation = StatusPresentation.resolve(
            screen: manager.state.screen,
            connected: manager.connected,
            hasDevice: manager.monitoredDeviceName != nil
        )
        let deviceName = manager.monitoredDeviceName ?? ""
        let hasSignal = manager.rssi != nil
        let bars = hasSignal ? MenuBarPopoverView.signalBars(for: Double(manager.rssi ?? -100)) : 0

        return DeviceStatusSectionContent(
            data: DeviceHeroData(
                deviceName: deviceName,
                deviceIcon: deviceIconName(for: deviceName),
                statusTitle: t(presentation.titleKey),
                statusTone: presentation.tone.uiTone,
                scenarioText: scenarioText,
                scenarioTone: scenarioLevel.uiTone,
                signalText: signalText,
                activeSignalBars: bars,
                hasSignal: hasSignal
            ),
            labels: DeviceHeroLabels(
                calibrateTitle: t("calibration_wizard"),
                changeDeviceTitle: t("change_device"),
                unbindTitle: t("unbind"),
                moreActionsLabel: t("more_actions")
            ),
            isDevicePickerExpanded: isDeviceListExpanded,
            onOpenCalibration: { showCalibration = true },
            onToggleDevicePicker: toggleDeviceList,
            onUnbind: { showUnbindConfirm = true }
        ) {
            if manager.isTemporarilyPaused {
                if manager.temporaryPauseMode == .untilLock {
                    pauseBannerContent
                } else {
                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                        pauseBannerContent
                    }
                }
            }
            if isDeviceListExpanded {
                scanSection
            }
        }
    }

    private var pauseBannerContent: some View {
        PauseBanner(
            title: t("pause_active"),
            description: pauseDescription,
            resumeTitle: t("resume_now"),
            style: .inline
        ) {
            manager.resumeFromPause()
        }
    }
    private var pauseDescription: String {
        if manager.temporaryPauseMode == .untilLock { return t("pause_until_lock") }
        guard let remaining = manager.pauseRemainingSeconds else { return t("pause_active") }
        let duration = Duration.seconds(Int(remaining))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
        return "\(t("pause_remaining")) \(duration)"
    }

    private var signalText: String {
        manager.rssi.map { "\($0) dBm" } ?? "-- dBm"
    }

    @ViewBuilder
    private var scanSection: some View {
        HStack(spacing: FUnlockDesign.Space.xs) {
            Text(t("select_device"))
                .font(.callout)
                .foregroundStyle(FUnlockDesign.Text.secondary)
            Spacer(minLength: 0)
            if isScanning {
                ProgressView().controlSize(.small)
                Button(t("stop_search")) { stopScan() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                Button(t("start_search")) { startScan() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        ForEach(bindableDevices, id: \.uuid) { device in
            deviceCandidateRow(device)
        }
    }
    private func deviceCandidateRow(_ device: DeviceSnapshot) -> some View {
        let mac = device.macAddr?.replacingOccurrences(of: "-", with: ":").uppercased()
        return DeviceCandidateRow(
            name: device.name,
            icon: deviceIconName(for: device.name),
            macAddress: mac,
            rssiText: "\(device.rssi) dBm"
        ) {
            manager.selectDevice(device)
            stopScan()
            withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.smooth) {
                isDeviceListExpanded = false
            }
        }
    }

    // MARK: - 未绑定设备引导

    private var noDeviceContent: some View {
        NoDeviceSectionContent(
            title: t("select_device"),
            message: t("scan_hint"),
            actionTitle: t("start_search"),
            isScanning: isScanning,
            onStartScan: startScan
        ) {
            ForEach(bindableDevices, id: \.uuid) { device in
                deviceCandidateRow(device)
            }
        }
    }

    // MARK: - 扫描

    private func toggleDeviceList() {
        withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.smooth) {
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
        let startedAt = Date()
        scanTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { break }
                if Date().timeIntervalSince(startedAt) >= 30 {
                    stopScan()
                    break
                }
                guard !Task.isCancelled else { break }
                let boundUUID = fun.monitoredUUID
                let sorted = manager.discoveredDevices
                    .filter { boundUUID == nil || $0.uuid != boundUUID }
                    .sorted { $0.rssi > $1.rssi }
                withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.smooth) {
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

        var uiTone: UITone {
            switch self {
            case .veryClose, .inRange: .safe
            case .approaching, .weakening: .amber
            case .far: .danger
            case .noSignal: .neutral
            }
        }

        var color: Color { uiTone.fillColor }
    }

    nonisolated static func scenarioLevel(lockRSSI: Int, unlockRSSI: Int, rssi: Int?) -> ScenarioLevel {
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
