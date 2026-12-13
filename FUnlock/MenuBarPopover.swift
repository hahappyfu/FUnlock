// MenuBarPopover.swift
// 状态栏菜单（NSPopover + SwiftUI）：原生无框 Control Center 质感 + 极简单色图标
// 功能契约见 docs/superpowers/specs/2026-09-24-modern-observation-design.md 第 3 节

import SwiftUI
import FUnlockUI

// MARK: - 动作

enum MenuBarAction {
    case openSettings, lockNow, showStats, quit
}

/// NSPopover 可见性由 AppDelegate 显式驱动，避免 object:nil 的系统通知串扰其他 popover
@MainActor final class PopoverVisibilityModel: ObservableObject {
    @Published var isVisible = false
}
// MARK: - 视图
struct MenuBarPopoverView: View {
    nonisolated static let preferredWidth: CGFloat = 304
    var manager: FUnManager
    var fun: FUn
    let onAction: (MenuBarAction) -> Void
    var onResizeRequest: (() -> Void)? = nil
    @ObservedObject var visibility: PopoverVisibilityModel
    @AppStorage("enabled", store: ConfigStore.shared.defaults) private var enabled = true
    @State private var showPauseOptions = false
    /// 弹窗可见性：NSPopover 的 hosting view 常驻，由 AppDelegate 在 show/close 时更新
    private var popoverVisible: Bool { visibility.isVisible }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    enum UpdateStatus: Equatable {
        case idle, downloading(Double), ready, failed
    }
    /// 下载器状态直接由 manager 派生，不再维护易漂移的本地副本
    private var updateStatus: UpdateStatus {
        switch manager.updateState {
        case .downloading(let progress): return .downloading(progress)
        case .completed: return .ready
        case .failed: return .failed
        default: return .idle
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            updateBanner
            if manager.isTemporarilyPaused {
                pauseBanner
            }

            statusHeader

            Divider()
                .padding(.horizontal, 10)

            VStack(spacing: 2) {
                enableRow
                pauseRow
                sceneRow
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)

            Divider()
                .padding(.horizontal, 10)

            actionRows
                .padding(.horizontal, 6)
                .padding(.vertical, 6)

            Divider()
                .padding(.horizontal, 10)

            quitRow
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
        }
        .frame(width: Self.preferredWidth)
        // 根视图透明：由 NSPopover 原生材质提供背景
        .background(Color.clear)
        .onChange(of: manager.updateState) { _, _ in notifyResize() }
        .onChange(of: manager.isTemporarilyPaused) { _, _ in notifyResize() }
        .onChange(of: enabled) { _, isOn in
            // 用户手动把总开关切回 true：同步清除暂停
            if isOn { manager.resumeFromPause() }
            if !isOn { showPauseOptions = false }
            manager.syncL0KeepAlive()
            notifyResize()
        }
    }
    // MARK: - 统一状态语义

    private var presentation: StatusPresentation {
        StatusPresentation.resolve(
            screen: manager.state.screen,
            connected: manager.connected,
            hasDevice: manager.monitoredDeviceName != nil
        )
    }

    // MARK: 功能 1：设备状态头部

    /// 信号档位：RSSI > -60 极佳；-75 ~ -60 良好；< -75 较弱
    enum SignalLevel: String, Equatable {
        case excellent, good, weak

        var main: String { t("mb_signal_\(rawValue)") }

        var proximity: String {
            switch self {
            case .excellent: return t("mb_signal_very_close")
            case .good: return t("mb_signal_close")
            case .weak: return t("mb_signal_far")
            }
        }

        /// 信号格数：档位内按子档细分（越近格数越多）
        func bars(for rssi: Double) -> Int {
            self == .excellent ? 5 : self == .good ? (rssi > -67 ? 4 : 3) : (rssi > -82 ? 2 : 1)
        }
    }

    /// 按有效 RSSI 分档（单测锁定 -60 / -75 边界）
    nonisolated static func signalLevel(for rssi: Double) -> SignalLevel {
        rssi > -60 ? .excellent : (rssi > -75 ? .good : .weak)
    }

    nonisolated static func signalBars(for rssi: Double) -> Int { signalLevel(for: rssi).bars(for: rssi) }

    /// 信号展示统一走快照，避免跨线程直读 fun.effectiveRSSI
    private var rssiSnapshot: Double { fun.signalSnapshot().effectiveRSSI }

    private var signalLevel: SignalLevel { Self.signalLevel(for: rssiSnapshot) }

    /// 与总览「无信号」同源判据：manager.rssi 在失联 3 次超时后被置 nil
    private var hasSignal: Bool { manager.rssi != nil }

    private var deviceName: String { manager.monitoredDeviceName ?? t("mb_no_device") }

    /// 按设备名推断设备图标（Apple Watch / AirPods / iPhone 等）
    private var deviceIcon: String { deviceIconName(for: deviceName) }

    private var statusHeader: some View {
        PopoverStatusCard(
            deviceName: deviceName,
            deviceIcon: deviceIcon,
            statusTitle: t(presentation.titleKey),
            statusTone: presentation.tone.uiTone,
            isBreathing: popoverVisible,
            signalText: signalText,
            signalLabel: hasSignal ? signalLevel.main : t("mb_signal_lost"),
            hasSignal: hasSignal
        )
    }

    /// 信号数值文本：失联（manager.rssi == nil）或有效信号低于无信号档时显示 "-- dBm"
    nonisolated static func signalText(effectiveRSSI: Double, hasSignal: Bool) -> String {
        guard hasSignal, effectiveRSSI > -100 else { return "-- dBm" }
        return String(format: "%.0f dBm", effectiveRSSI)
    }

    private var signalText: String { Self.signalText(effectiveRSSI: rssiSnapshot, hasSignal: hasSignal) }

    // MARK: 功能 2：自动解锁总开关

    private var enableRow: some View {
        MenuToggleRow(
            icon: "power",
            iconTone: .neutral,
            title: t("mb_enable"),
            isOn: $enabled,
            controlSize: .small
        )
    }

    // MARK: - 临时暂停

    private var pauseBanner: some View {
        Group {
            // 离屏或 untilLock 模式（文案无倒计时）无需每秒/每分钟唤醒
            if popoverVisible && manager.temporaryPauseMode != .untilLock {
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    pauseBannerContent
                }
            } else {
                pauseBannerContent
            }
        }
    }
    private var pauseBannerContent: some View {
        PauseBanner(
            title: t("pause_active"),
            description: pauseDescription,
            resumeTitle: t("resume_now"),
            style: .compactBar
        ) {
            resumePause()
        }
    }

    private var pauseRow: some View {
        VStack(spacing: 0) {
            MenuActionRow(
                icon: manager.isTemporarilyPaused ? "pause.circle.fill" : "pause.circle",
                tone: manager.isTemporarilyPaused ? .amber : .neutral,
                title: manager.isTemporarilyPaused ? t("pause_active") : t("pause_temporarily"),
                isEnabled: enabled || manager.isTemporarilyPaused
            ) {
                withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.fast) {
                    showPauseOptions.toggle()
                }
                notifyResize()
            } trailing: {
                Image(systemName: showPauseOptions ? "chevron.up" : "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(FUnlockDesign.Text.tertiary)
            }

            if showPauseOptions {
                VStack(spacing: 6) {
                    if manager.isTemporarilyPaused {
                        Text(pauseDescription)
                            .font(.caption)
                            .foregroundStyle(FUnlockDesign.Text.secondary)
                        Button(t("resume_now")) { resumePause() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    } else {
                        PauseDurationPicker(
                            options: [
                                PauseDurationOption(id: "hour", title: t("pause_hour")),
                                PauseDurationOption(id: "untilLock", title: t("pause_until_lock")),
                                PauseDurationOption(id: "today", title: t("pause_today"))
                            ]
                        ) { selectedID in
                            let mode: FUnManager.TemporaryPauseMode = switch selectedID {
                            case "hour": .hour
                            case "untilLock": .untilLock
                            default: .today
                            }
                            manager.pauseTemporarily(mode)
                            withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.fast) {
                                showPauseOptions = false
                            }
                            notifyResize()
                        }
                    }
                }
                .padding(.horizontal, FUnlockDesign.Space.xs)
                .padding(.top, 2)
                .padding(.bottom, 6)
            }
        }
    }

    private func resumePause() {
        manager.resumeFromPause()
        showPauseOptions = false
        notifyResize()
    }

    private var pauseDescription: String {
        if manager.temporaryPauseMode == .untilLock {
            return "\(t("pause_active")) · \(t("pause_until_lock"))"
        }
        guard let remaining = manager.pauseRemainingSeconds else { return t("pause_active") }
        let duration = Duration.seconds(Int(remaining))
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        return "\(t("pause_active")) · \(t("pause_remaining")) \(duration)"
    }

    private func notifyResize() {
        DispatchQueue.main.async { onResizeRequest?() }
    }

    // MARK: - 场景快切

    private var sceneRow: some View {
        let options = ProfileManager.shared.profiles.map {
            MenuPickerOption(id: $0.id, label: $0.name)
        }
        return MenuPickerRow(
            icon: "square.stack.3d.up",
            iconTone: .neutral,
            title: t("scene_profile"),
            options: options,
            selection: profileSelection
        )
    }

    private var profileSelection: Binding<String> {
        Binding(
            get: { ProfileManager.shared.activeProfileID },
            set: { id in
                ProfileManager.shared.setActive(id)
                ProfileManager.shared.applyActiveProfile(to: manager)
                ProfileAutoSwitcher.shared.noteManualSelection()
            }
        )
    }

    // MARK: - 快捷操作

    private var actionRows: some View {
        VStack(spacing: 2) {
            MenuActionRow(
                icon: "gearshape",
                title: t("menu_open_settings"),
                shortcut: "⌘,",
                keyShortcut: (",", .command)
            ) {
                onAction(.openSettings)
            }
            MenuActionRow(
                icon: "chart.bar",
                title: t("menu_stats"),
                shortcut: "⌘S",
                keyShortcut: ("s", .command)
            ) {
                onAction(.showStats)
            }
            // 锁屏沿用 AppDelegate 注册的全局 ⌘⇧L；此处只展示提示，避免双重触发
            MenuActionRow(
                icon: "lock",
                tone: .neutral,
                title: t("menu_lock_now"),
                shortcut: "⌘⇧L"
            ) {
                onAction(.lockNow)
            }
        }
    }

    // MARK: 更新提示条（仅在新版本出现时展示于顶部）

    @ViewBuilder
    private var updateBanner: some View {
        switch updateStatus {
        case .downloading(let progress):
            updateBannerRow(
                icon: "arrow.down.circle",
                text: String(format: t("menu_download_progress"), Int(progress * 100)),
                tone: .neutral
            )
        case .ready:
            updateBannerRow(
                icon: "checkmark.circle",
                text: t("notification_update_available"),
                tone: .safe
            )
        case .failed, .idle:
            EmptyView()
        }
    }

    private func updateBannerRow(icon: String, text: String, tone: UITone) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tone.textColor)
            Text(text)
                .font(.caption)
                .foregroundStyle(FUnlockDesign.Text.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, FUnlockDesign.Space.sm)
        .padding(.vertical, 6)
        .background(FUnlockDesign.Surface.well)
    }

    // MARK: 功能 8：退出

    private var quitRow: some View {
        MenuActionRow(
            icon: "rectangle.portrait.and.arrow.right",
            title: t("menu_quit"),
            shortcut: "⌘Q",
            keyShortcut: ("q", .command)
        ) {
            onAction(.quit)
        }
    }
}
