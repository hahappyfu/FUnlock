// MenuBarPopover.swift
// 状态栏菜单（NSPopover + SwiftUI）：原生材质状态卡 + 快捷操作
// 功能契约见 docs/superpowers/specs/2026-09-24-modern-observation-design.md 第 3 节

import SwiftUI

// MARK: - 动作

enum MenuBarAction {
    case openSettings, lockNow, showStats, quit
}

// MARK: - 视图

struct MenuBarPopoverView: View {
    static let preferredWidth: CGFloat = 304

    var manager: FUnManager
    var fun: FUn
    let onAction: (MenuBarAction) -> Void
    var onResizeRequest: (() -> Void)? = nil

    @AppStorage("enabled", store: ConfigStore.shared.defaults) private var enabled = true
    @State private var updateStatus: UpdateStatus = .idle
    @State private var breathing = false
    @State private var showPauseOptions = false
    /// 弹窗可见性：NSPopover 的 hosting view 常驻，靠 onAppear/onDisappear 区分开/关，
    /// 用于停掉离屏期间空转的无限动画
    @State private var popoverVisible = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum UpdateStatus: Equatable {
        case idle, downloading(Double), ready, failed
    }

    var body: some View {
        VStack(spacing: 0) {
            updateBanner
            if manager.isTemporarilyPaused {
                pauseBanner
            }
            statusCard

            VStack(spacing: 2) {
                enableRow
                pauseRow
                sceneRow
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)

            Hairline(inset: 10)

            actionRows
                .padding(.horizontal, 6)
                .padding(.vertical, 6)

            Hairline(inset: 10)

            quitRow
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
        }
        .frame(width: Self.preferredWidth)
        // 根视图透明：由 NSPopover 原生材质提供背景
        .background(Color.clear)
        .onAppear {
            syncUpdateStatus()
            popoverVisible = true
            syncBreathing(visible: true)
        }
        .onDisappear {
            popoverVisible = false
            syncBreathing(visible: false)
        }
        // transient popover 点外部关闭只做窗口 orderOut，视图树常驻导致 onDisappear 不触发，
        // 故监听 AppKit 系统通知启停呼吸动画（本进程仅此一个 NSPopover，无需按 object 过滤）；
        // didShow 兜住再次弹出时 onAppear 不重放的问题
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didCloseNotification)) { _ in
            popoverVisible = false
            syncBreathing(visible: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didShowNotification)) { _ in
            popoverVisible = true
            syncBreathing(visible: true)
        }
        .onChange(of: manager.updateState) { _, _ in syncUpdateStatus() }
        .onChange(of: reduceMotion) { _, _ in syncBreathing(visible: popoverVisible) }
        .onChange(of: manager.isTemporarilyPaused) { _, _ in notifyResize() }
        .onChange(of: enabled) { _, isOn in
            // 用户手动把总开关切回 true：同步清除暂停
            if isOn { manager.resumeFromPause() }
            notifyResize()
        }
    }

    /// 下载器状态同步到 5 态状态机（onAppear 恢复现场 + onChange 实时跟踪进度）
    private func syncUpdateStatus() {
        switch manager.updateState {
        case .downloading(let p): updateStatus = .downloading(p)
        case .completed: updateStatus = .ready
        case .failed: updateStatus = .failed
        default: break
        }
    }

    // MARK: - 统一状态语义

    private var presentation: StatusPresentation {
        StatusPresentation.resolve(screen: manager.state.screen,
                                   connected: manager.connected,
                                   hasDevice: manager.monitoredDeviceName != nil)
    }

    // MARK: 功能 1：设备状态英雄卡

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
    static func signalLevel(for rssi: Double) -> SignalLevel {
        rssi > -60 ? .excellent : (rssi > -75 ? .good : .weak)
    }

    static func signalBars(for rssi: Double) -> Int { signalLevel(for: rssi).bars(for: rssi) }

    /// 信号展示统一走快照，避免跨线程直读 fun.effectiveRSSI
    private var rssiSnapshot: Double { fun.signalSnapshot().effectiveRSSI }

    private var signalLevel: SignalLevel { Self.signalLevel(for: rssiSnapshot) }

    /// 与总览「无信号」同源判据：manager.rssi 在失联 3 次超时后被置 nil
    private var hasSignal: Bool { manager.rssi != nil }

    private var deviceName: String { manager.monitoredDeviceName ?? t("mb_no_device") }

    /// 按设备名推断设备图标（Apple Watch / AirPods / iPhone 等）
    private var deviceIcon: String { deviceIconName(for: deviceName) }

    private var statusCard: some View {
        HStack(spacing: 10) {
            IconTile(systemImage: deviceIcon, tone: presentation.tone, size: 34)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(deviceName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(FUnlockTheme.Text.primary.color)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 6)
                    Text(signalText)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(FUnlockTheme.Text.secondary.color)
                        .fixedSize()
                }
                signalRow
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: FUnlockTheme.Radius.md, style: .continuous)
                .fill(FUnlockTheme.Surface.well.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: FUnlockTheme.Radius.md, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var signalRow: some View {
        HStack(spacing: 6) {
            statusDot
            Text(t(presentation.titleKey))
                .font(.caption.weight(.medium))
                .foregroundStyle(presentation.tone.altTextColor)
            Spacer(minLength: 6)
            if hasSignal {
                signalBarsView
                Text(signalLevel.main)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(signalLevel == .weak
                                     ? FUnlockTheme.State.amberText.color
                                     : FUnlockTheme.Text.secondary.color)
            } else {
                Text(t("mb_signal_lost"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(FUnlockTheme.State.amberText.color)
            }
        }
    }

    /// 生命圆点：仅安全在场且弹窗可见时呼吸（Reduce Motion 下静止）
    private var statusDot: some View {
        Circle()
            .fill(presentation.tone.fillColor)
            .frame(width: 7, height: 7)
            .scaleEffect(breathing ? 1.15 : 0.95)
            .opacity(breathing ? 1.0 : 0.7)
            .onAppear { syncBreathing(visible: popoverVisible) }
            .onChange(of: presentation.tone) { _, _ in syncBreathing(visible: popoverVisible) }
            .accessibilityHidden(true)
    }

    /// 呼吸动画启停同步：仅在安全在场、弹窗可见且未开启 Reduce Motion 时运行
    private func syncBreathing(visible: Bool) {
        let shouldBreathe = presentation.tone == .safe && visible && !reduceMotion
        withAnimation(shouldBreathe
            ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true)
            : .easeInOut(duration: 0.2)) {
            breathing = shouldBreathe
        }
    }

    /// 5 格指示柱：填充透明度随档位平滑插值，避免频繁跳动闪烁
    private var signalBarsView: some View {
        let count = Self.signalBars(for: rssiSnapshot)
        return HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2)
                    .fill(i < count ? FUnlockTheme.State.safeFill.color
                                    : FUnlockTheme.Text.primary.color.opacity(0.12))
                    .frame(width: 4, height: 4 + CGFloat(i) * 2)
            }
        }
        .frame(height: 12, alignment: .bottom)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: count)
        .accessibilityHidden(true)
    }

    /// 信号数值文本：失联（manager.rssi == nil）或有效信号低于无信号档时显示 "-- dBm"
    static func signalText(effectiveRSSI: Double, hasSignal: Bool) -> String {
        guard hasSignal, effectiveRSSI > -100 else { return "-- dBm" }
        return String(format: "%.0f dBm", effectiveRSSI)
    }

    private var signalText: String { Self.signalText(effectiveRSSI: rssiSnapshot, hasSignal: hasSignal) }

    // MARK: 功能 2：自动解锁总开关（原生 macOS 开关）

    private var enableRow: some View {
        HStack(spacing: FUnlockTheme.Space.xs) {
            Image(systemName: "power")
                .font(.callout)
                .foregroundStyle((enabled ? StatusTone.safe : StatusTone.neutral).textColor)
                .frame(width: 18)
            Text(t("mb_enable"))
                .font(.body)
                .foregroundStyle(FUnlockTheme.Text.primary.color)
            Spacer(minLength: FUnlockTheme.Space.xs)
            Toggle("", isOn: $enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(Text(t("mb_enable")))
        }
        .padding(.horizontal, FUnlockTheme.Space.xs)
        .padding(.vertical, 6)
        .frame(minHeight: 32)
    }

    // MARK: 功能 3-7：设置 / 统计 / 锁屏

    // MARK: - 临时暂停

    private var pauseBanner: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            HStack(spacing: 6) {
                Image(systemName: "pause.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(FUnlockTheme.State.amberText.color)
                Text(pauseDescription)
                    .font(.caption)
                    .foregroundStyle(.primary)
                Spacer(minLength: 6)
                Button(t("resume_now")) { resumePause() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal, FUnlockTheme.Space.sm)
            .padding(.vertical, 6)
            .background(FUnlockTheme.State.amberFill.color.opacity(0.12))
        }
    }

    private var pauseRow: some View {
        VStack(spacing: 0) {
            ControlRow(
                icon: manager.isTemporarilyPaused ? "pause.circle.fill" : "pause.circle",
                tone: manager.isTemporarilyPaused ? .amber : .neutral,
                title: manager.isTemporarilyPaused ? t("pause_active") : t("pause_temporarily"),
                trailing: AnyView(
                    Image(systemName: showPauseOptions ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                )
            ) {
                withAnimation(reduceMotion ? nil : FUnlockTheme.Motion.fast) {
                    showPauseOptions.toggle()
                }
                notifyResize()
            }
            .disabled(!enabled && !manager.isTemporarilyPaused)

            if showPauseOptions {
                VStack(spacing: 6) {
                    if manager.isTemporarilyPaused {
                        Text(pauseDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button(t("resume_now")) { resumePause() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    } else {
                        HStack(spacing: 6) {
                            pauseOptionButton(t("pause_hour"), mode: .hour)
                            pauseOptionButton(t("pause_until_lock"), mode: .untilLock)
                            pauseOptionButton(t("pause_today"), mode: .today)
                        }
                    }
                }
                .padding(.horizontal, FUnlockTheme.Space.xs)
                .padding(.top, 2)
                .padding(.bottom, 6)
            }
        }
    }

    private func pauseOptionButton(_ title: String, mode: FUnManager.TemporaryPauseMode) -> some View {
        Button(title) {
            manager.pauseTemporarily(mode)
            withAnimation(reduceMotion ? nil : FUnlockTheme.Motion.fast) { showPauseOptions = false }
            notifyResize()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(maxWidth: .infinity)
    }

    private func resumePause() {
        manager.resumeFromPause()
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
        HStack(spacing: FUnlockTheme.Space.xs) {
            Image(systemName: "square.stack.3d.up")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(t("scene_profile"))
                .font(.body)
            Spacer(minLength: FUnlockTheme.Space.xs)
            Picker("", selection: profileSelection) {
                ForEach(ProfileManager.shared.profiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 150)
        }
        .padding(.horizontal, FUnlockTheme.Space.xs)
        .padding(.vertical, 6)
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

    private var actionRows: some View {
        VStack(spacing: 2) {
            ControlRow(icon: "gearshape", title: t("menu_open_settings"),
                       shortcut: "⌘,", keyShortcut: (",", .command)) {
                onAction(.openSettings)
            }
            ControlRow(icon: "chart.bar", title: t("menu_stats"),
                       shortcut: "⌘S", keyShortcut: ("s", .command)) {
                onAction(.showStats)
            }
            // 锁屏沿用 AppDelegate 注册的全局 ⌘⇧L；此处只展示提示，避免双重触发
            ControlRow(icon: "lock.fill", tone: .danger, title: t("menu_lock_now"),
                       shortcut: "⌘⇧L") {
                onAction(.lockNow)
            }
        }
    }

    // MARK: 更新提示条（仅在新版本出现时展示于顶部）

    @ViewBuilder
    private var updateBanner: some View {
        switch updateStatus {
        case .downloading(let progress):
            updateBannerRow(icon: "arrow.down.circle.fill",
                            text: String(format: t("menu_download_progress"), Int(progress * 100)),
                            tone: .neutral)
        case .ready:
            updateBannerRow(icon: "checkmark.circle.fill",
                            text: t("notification_update_available"),
                            tone: .safe)
        case .failed:
            // 后台检查失败不打扰：仅在正向发现新版本时展示
            EmptyView()
        case .idle:
            EmptyView()
        }
    }

    private func updateBannerRow(icon: String, text: String, tone: StatusTone) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tone.textColor)
            Text(text)
                .font(.caption)
                .foregroundStyle(FUnlockTheme.Text.primary.color)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, FUnlockTheme.Space.sm)
        .padding(.vertical, 6)
        .background(tone.fillColor.opacity(0.12))
    }

    // MARK: 功能 8：退出

    private var quitRow: some View {
        ControlRow(icon: "rectangle.portrait.and.arrow.right", title: t("menu_quit"),
                   shortcut: "⌘Q", keyShortcut: ("q", .command)) {
            onAction(.quit)
        }
    }
}
