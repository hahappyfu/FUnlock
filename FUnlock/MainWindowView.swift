// MainWindowView.swift
// 4 分区主骨架：侧边栏 + 内容区 + 权限提示 + Sheet 管理

import SwiftUI
import AppKit
import CoreBluetooth
import FUnlockUI

// MARK: - Tab 枚举（4 分区 + 旧 key 兼容路由）

enum MenuTab: String, CaseIterable, Identifiable {
    case overview    = "overview"
    case behavior    = "behavior"
    case scenarios   = "scenarios"
    case diagnostics = "diagnostics"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview:    "gauge.with.dots.needle.bottom.50percent"
        case .behavior:    "switch.2"
        case .scenarios:   "square.stack.3d.up"
        case .diagnostics: "waveform.path.ecg"
        }
    }

    var label: String { t(rawValue) }

    /// 旧版 Tab key（basic/unlock/lock/network/config）继续路由到新分区，
    /// 保证诊断页 `.goToTab` 按钮与外部 DistributedNotification 不会静默失效。
    static func resolve(_ raw: String) -> MenuTab? {
        switch raw {
        case "overview":                       .overview
        case "behavior", "basic", "unlock", "lock": .behavior
        case "scenarios", "network", "config": .scenarios
        case "diagnostics":                    .diagnostics
        default:                               nil
        }
    }
}

private enum ActiveSheet: String, Identifiable {
    case calibration, onboarding, about
    var id: String { rawValue }
}

struct MainWindowView: View {
    var manager: FUnManager
    var fun: FUn

    @State private var selectedTab: MenuTab = .overview
    @State private var activeSheet: ActiveSheet?
    @State private var onboardingStep = 0
    @State private var toastMessage: String? = nil
    @State private var toastIcon = ""
    @State private var toastColor: Color = .green
    /// 当前 toast 的世代标识：连续 showToast 时旧延迟任务据此放弃收尾
    @State private var currentToastID = UUID()
    @State private var previousConnected: Bool? = nil
    @State private var settingsActive = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 权限状态（仅 UI 展示，不影响解锁逻辑；缺失期间通过 .task(id:) 每 5 秒刷新）
    @State private var axGranted = false
    @State private var btGranted = false

    init(manager: FUnManager, fun: FUn, initialTab: MenuTab = .overview) {
        self.manager = manager
        self.fun = fun
        self._selectedTab = State(initialValue: initialTab)
        let permissions = PermissionStatus.current()
        _axGranted = State(initialValue: permissions.accessibility)
        _btGranted = State(initialValue: permissions.bluetooth)
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(selectedTab: $selectedTab, manager: manager) {
                activeSheet = .about
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 216, max: 244)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                if !axGranted || !btGranted {
                    permissionNotices
                        .padding(.horizontal, FUnlockDesign.Space.lg)
                        .padding(.top, FUnlockDesign.Space.sm)
                        .padding(.bottom, FUnlockDesign.Space.xs)
                }
                contentView
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle(selectedTab.label)
        }
        .frame(minWidth: 680, minHeight: 520)
        .overlay(alignment: .top) {
            if let msg = toastMessage {
                FloatingToast(message: msg, icon: toastIcon, color: toastColor)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, FUnlockDesign.Space.xs)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: toastMessage)
        .onAppear {
            previousConnected = manager.connected
            refreshPermissions()
            if !ConfigStore.shared.defaults.bool(forKey: "hasCompletedOnboarding") {
                activeSheet = .onboarding
            }
        }
        .task(id: settingsActive && (!axGranted || !btGranted)) {
            guard settingsActive && (!axGranted || !btGranted) else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { break }
                refreshPermissions()
            }
        }
        .onChange(of: manager.connected) { _, connected in
            guard let prev = previousConnected, prev != connected else {
                previousConnected = connected
                return
            }
            previousConnected = connected
            if connected {
                showToast(t("toast_bt_connected"), icon: "antenna.radiowaves.left.and.right", color: FUnlockTheme.State.safeFill.color)
            } else {
                showToast(t("toast_bt_disconnected"), icon: "wifi.slash", color: FUnlockTheme.State.amberFill.color)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .menuShowStats)) { _ in
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { selectedTab = .diagnostics }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showDeviceRebind)) { _ in
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { selectedTab = .overview }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            settingsActive = true
            refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            settingsActive = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("com.funlock.bluetoothStateChanged"))) { _ in
            refreshPermissions()
        }
        .onReceive(DistributedNotificationCenter.default.publisher(for: NSNotification.Name("com.funlock.selectTab")).receive(on: DispatchQueue.main)) { notif in
            if let raw = notif.object as? String, let tab = MenuTab.resolve(raw) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { selectedTab = tab }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .calibration:
                CalibrationWizardView(manager: manager, isPresented: sheetBinding(.calibration))
            case .onboarding:
                OnboardingView(step: $onboardingStep, isPresented: sheetBinding(.onboarding)) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        activeSheet = .calibration
                    }
                }
            case .about:
                AboutView()
            }
        }
    }
    private func sheetBinding(_ sheet: ActiveSheet) -> Binding<Bool> {
        Binding(
            get: { activeSheet == sheet },
            set: { if $0 { activeSheet = sheet } else if activeSheet == sheet { activeSheet = nil } }
        )
    }

    // MARK: - 内容

    @ViewBuilder
    private var contentView: some View {
        switch selectedTab {
        case .overview:
            OverviewView(manager: manager, fun: fun, showCalibration: sheetBinding(.calibration))
        case .behavior:
            BehaviorSettingsView()
        case .scenarios:
            ScenariosSettingsView(manager: manager) { message, icon, color in
                showToast(message, icon: icon, color: color)
            }
        case .diagnostics:
            DiagnosticsView(manager: manager,
                            onNavigate: { selectedTab = $0 })
        }
    }

    func showToast(_ message: String, icon: String, color: Color) {
        toastMessage = message
        toastIcon = icon
        toastColor = color
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
        let toastID = UUID()
        currentToastID = toastID
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard currentToastID == toastID else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { toastMessage = nil }
        }
    }

    // MARK: - 权限提醒

    @ViewBuilder
    private var permissionNotices: some View {
        VStack(alignment: .leading, spacing: FUnlockDesign.Space.xs) {
            if !axGranted {
                NoticeBanner(
                    tone: .amber,
                    title: t("permission_banner_ax"),
                    message: t("permission_banner_ax_hint"),
                    actionTitle: t("permission_banner_ax_action")
                ) {
                    openAccessibilitySettings()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        refreshPermissions()
                    }
                }
            }
            if !btGranted {
                NoticeBanner(
                    tone: .amber,
                    title: t("permission_banner_bt"),
                    actionTitle: t("permission_banner_bt_action")
                ) {
                    openBluetoothSettings()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        refreshPermissions()
                    }
                }
            }
        }
    }

    private func refreshPermissions() {
        axGranted = AXIsProcessTrusted()
        let btAuth = (CBManager.authorization == .allowedAlways)
        let btPoweredOn = (fun.centralMgr?.state == .poweredOn)
        btGranted = btAuth || btPoweredOn
    }

    private func toggleSidebar() {
        NSApp.keyWindow?.firstResponder?
            .tryToPerform(#selector(NSSplitViewController.toggleSidebar(_:)), with: nil)
    }
}
