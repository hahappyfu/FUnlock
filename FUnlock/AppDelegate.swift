// AppDelegate.swift — 纯 View Controller (NSPopover 版)
// 职责：NSPopover UI + 转发系统通知给 BluetoothManager

import Cocoa
import Carbon
import ServiceManagement
import UserNotifications
import SwiftUI
import Combine
import CoreBluetooth
import CoreGraphics
import FUnlockCore
import FUnlockUI

// MARK: - 输入活动监听

extension Notification.Name {
    static let menuShowStats = Notification.Name("menuShowStats")
    static let globalHotKeyPressed = Notification.Name("globalHotKeyPressed")
    /// 点击“配对失效”通知后：切到总览并展开设备发现列表，方便用户重新绑定。
    static let showDeviceRebind = Notification.Name("com.funlock.showDeviceRebind")
}

/// 输入活动监测：直接查询系统「距上次任何输入事件的秒数」。
/// 旧实现依赖 IOHIDManager，需要独立的「输入监控」TCC 授权；未授权时打开失败被静默忽略，
/// 导致 lockOnIdle 防误锁保护长期失效。CGEventSource 查询不需要该授权，也没有 HID 生命周期管理。
class InputActivityMonitor {
    private let idleTimeProvider: () -> TimeInterval
    var activityWindow: TimeInterval

    init(activityWindow: TimeInterval = 15,
         idleTimeProvider: @escaping () -> TimeInterval = {
             CGEventSource.secondsSinceLastEventType(.combinedSessionState,
                                                     eventType: CGEventType(rawValue: UInt32.max)!)
         }) {
        self.activityWindow = activityWindow
        self.idleTimeProvider = idleTimeProvider
    }

    /// 距上次任意输入事件的秒数；查询异常时返回无穷大（按不活跃处理）。
    var idleSeconds: TimeInterval {
        let idle = idleTimeProvider()
        return idle.isFinite && idle >= 0 ? idle : .infinity
    }

    /// 活跃判定：窗口 > 0、idle 有效（有限且非负）且小于窗口。
    /// 任何查询异常都保守返回 false，绝不因监测失效而永久阻止锁屏。
    var isActive: Bool {
        activityWindow > 0 && idleSeconds < activityWindow
    }

    /// 保留原公开接口：本实现无需要安装/卸载的系统资源，调用为幂等空操作。
    func start() {}
    func stop() {}
}

// MARK: - Carbon 全局快捷键回调

private func hotKeyCallback(_ nextHandler: EventHandlerCallRef?,
                            _ event: EventRef?,
                            _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    NotificationCenter.default.post(name: .globalHotKeyPressed, object: nil)
    return noErr
}

// MARK: - 权限检查视图

/// 权限状态查询单一入口：PermissionCheckView 与启动检查共用，避免两处判定漂移。
enum PermissionStatus {
    static func current() -> (accessibility: Bool, bluetooth: Bool) {
        (AXIsProcessTrusted(), CBManager.authorization == .allowedAlways)
    }
}

struct PermissionCheckView: View {
    @State private var accessibilityGranted = false
    @State private var bluetoothGranted = false
    @Environment(\.dismiss) private var dismiss
    /// 独立 NSWindow 中 `dismiss` 无效：由宿主注入真正的关闭动作
    var onClose: (() -> Void)? = nil

    var allGranted: Bool { accessibilityGranted && bluetoothGranted }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    NoticeBanner(
                        tone: allGranted ? .neutral : .amber,
                        title: t("permission_check_desc")
                    )
                } header: {
                    Text(t("permission_check_title"))
                }

                Section {
                    row(t("permission_ax_name"), t("permission_ax_desc"), accessibilityGranted) { requestAX() }
                    row(t("permission_bt_name"), t("permission_bt_desc"), bluetoothGranted) { requestBT() }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: FUnlockDesign.Space.xs) {
                Spacer(minLength: 0)
                Button(t("permission_skip_all")) { close() }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                Button(allGranted ? t("permission_done") : t("permission_refresh")) {
                    refresh()
                    if allGranted { close() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, FUnlockDesign.Space.lg)
            .padding(.vertical, FUnlockDesign.Space.sm)
        }
        .frame(width: 460, height: 340)
        .onAppear { refresh() }
        // 用户从系统设置授权后切回应用时自动刷新
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func row(_ name: String, _ desc: String, _ granted: Bool, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: FUnlockDesign.Space.xs) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.title3)
                .foregroundStyle(granted ? UITone.safe.textColor : UITone.amber.textColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(.medium))
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: FUnlockDesign.Space.xs)
            if !granted {
                Button(t("permission_grant"), action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private func refresh() {
        let permissions = PermissionStatus.current()
        accessibilityGranted = permissions.accessibility
        bluetoothGranted = permissions.bluetooth
        AppLog.info(.app, "permissionCheckRefresh", [("accessibility", "\(accessibilityGranted)"), ("bluetooth", "\(bluetoothGranted)")])
    }

    private func requestAX() {
        openAccessibilitySettings()
    }

    private func requestBT() {
        openBluetoothSettings()
    }
}

func openSystemSettingsPane(_ pane: String) {
    // 1. 优先使用现代 URL Scheme（macOS 13+ Ventura / Sonoma / Sequoia 官方支持，无 AppleScript 权限阻塞）
    if let url = URL(string: "x-apple.systempreferences:\(pane)") {
        if NSWorkspace.shared.open(url) { return }
    }
    // 2. 兜底旧版 AppleScript（macOS 12 及更早 Monterey）
    // NSAppleScript 同步执行会阻塞调用线程，放到后台队列避免卡主线程
    let script = "tell application \"System Preferences\"\nactivate\nreveal pane id \"\(pane)\"\nend tell"
    DispatchQueue.global(qos: .utility).async {
        if let s = NSAppleScript(source: script) { var e: NSDictionary?; s.executeAndReturnError(&e) }
    }
}

/// 触发系统辅助功能授权询问，并直跳系统设置「隐私与安全性 -> 辅助功能」界面
func openAccessibilitySettings() {
    let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    AXIsProcessTrustedWithOptions(opts)
    openSystemSettingsPane("com.apple.preference.security?Privacy_Accessibility")
}

/// 直跳系统设置「隐私与安全性 -> 蓝牙」界面
func openBluetoothSettings() {
    openSystemSettingsPane("com.apple.preference.security?Privacy_Bluetooth")
}

class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, FUnDelegate, NSWindowDelegate, NSPopoverDelegate {

    override init() {
        super.init()
    }

    // MARK: - UI 组件

    /// 懒初始化：仅在真正安装状态栏时创建，避免 XCTest 宿主进程也生成菜单栏图标
    private var statusItem: NSStatusItem?
    var settingsWindow: NSWindow!
    private var popover: NSPopover?
    private var popoverHosting: NSHostingController<MenuBarPopoverView>?
    private let popoverVisibility = PopoverVisibilityModel()

    /// 状态栏图标离散态（unlocked / connected / disconnected）：
    /// updateRSSI 每次快轮询采样都会调用 updateStatusBarIcon，但可视态只在离散档位间切换，
    /// 缓存上一次绘制的态、仅在变化时重绘位图，避免高频 lockFocus 合成造成的 CPU/GPU 开销。
    private enum MenuBarIconState {
        case unlocked, connected, disconnected
    }
    private var cachedMenuBarIconState: MenuBarIconState?

    // MARK: - 核心依赖

    lazy var fun = FUn()
    var manager: FUnManager!
    let inputMonitor = InputActivityMonitor()
    let prefs = ConfigStore.shared.defaults
    private var cancellables = Set<AnyCancellable>()

    // MARK: - 全局快捷键

    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyEventHandler: EventHandlerRef?

    // MARK: - FUnDelegate（UI 更新 + 转发设备事件）

    @MainActor func newDevice(device: DeviceSnapshot) {
        manager.onDeviceDiscovered(device)
    }
    @MainActor func updateDevice(device: DeviceSnapshot) {
        manager.onDeviceUpdated(device)
    }
    @MainActor func removeDevice(device: DeviceSnapshot) {
        manager.onDeviceRemoved(device)
    }

    @MainActor func updateRSSI(rssi: Int?, active: Bool) {
        manager.onRSSIUpdated(rssi: rssi, active: active)
        if rssi != nil {
            if hasNotifiedPairingExpired {
                hasNotifiedPairingExpired = false
                UNUserNotificationCenter.current()
                    .removeDeliveredNotifications(withIdentifiers: [Self.pairingExpiredNotificationID])
            }
            // 仅当先前确实投递过 stale 通知才发起移除 XPC（原实现每个 4 Hz 采样都查一次）
            if hasNotifiedAdvertisementStale {
                hasNotifiedAdvertisementStale = false
                UNUserNotificationCenter.current()
                    .removeDeliveredNotifications(withIdentifiers: [Self.advertisementStaleNotificationID])
            }
        }
        // 连接态以「近期是否收到信号」为准，避免离开后菜单栏长期滞留 Connected
        let alive = rssi != nil && fun.isDeviceSignalAlive()
        if manager.connected != alive {
            manager.updateConnected(alive)
        }
        updateStatusBarIcon()
    }

    @MainActor func updatePresence(presence: Bool, reason: String) {
        // presence 翻转只刷新图标；靠近解锁动作统一由 FUnDelegate.onDeviceApproached 承载——
        // 此处再转调 manager.onDeviceApproached() 会让首次靠近触发两次解锁派发（双包装修复）
        if !presence {
            manager.onDeviceLeft(reason: reason)
        }
        let alive = fun.isDeviceSignalAlive()
        if manager.connected != alive {
            manager.updateConnected(alive)
        }
        updateStatusBarIcon()
    }

    /// 根据连接状态和屏幕状态更新菜单栏图标
    /// 仅当离散态（unlocked / connected / disconnected）变化时才 lockFocus 重绘位图，
    /// 平稳在场期（每 0.5s 快轮询都会调用）直接跳过，消除无谓的每采样图形合成。
    @MainActor private func updateStatusBarIcon() {
        StatusProjection.shared.sync(from: manager)
        guard let button = statusItem?.button else { return }
        let next: MenuBarIconState
        if manager.state.screen == .unlocked {
            next = .unlocked
        } else if manager.connected {
            next = .connected
        } else {
            next = .disconnected
        }
        guard next != cachedMenuBarIconState else { return }
        cachedMenuBarIconState = next
        switch next {
        case .unlocked:
            // 已解锁：用绿色渲染连接图标
            let img = NSImage(named: "StatusBarConnected")?.copy() as? NSImage
            img?.isTemplate = false
            img?.lockFocus()
            NSColor.controlAccentColor.set()
            NSRect(origin: .zero, size: img?.size ?? .zero).fill(using: .sourceAtop)
            img?.unlockFocus()
            button.image = img
            button.toolTip = "FUnlock — Unlocked"
        case .connected:
            // 已连接但锁屏：默认模板图标
            button.image = NSImage(named: "StatusBarConnected")
            button.toolTip = "FUnlock — Connected"
        case .disconnected:
            // 未连接
            button.image = NSImage(named: "StatusBarDisconnected")
            button.toolTip = "FUnlock — Disconnected"
        }
    }

    static let bluetoothPowerWarnNotificationID = "funlock-bt-power-warn"

    /// 判断当前是否应当发出蓝牙关闭告警：
    /// - 系统处于休眠态（`.sleeping`）时，macOS 会正常下电蓝牙控制器，不得误报；
    /// - 仅当底层蓝牙仍处于 `.poweredOff` 时才告警，避免异步派发到主线程时蓝牙已恢复仍提示陈旧状态。
    nonisolated static func shouldWarnBluetoothPowerOff(
        systemState: SystemPowerState,
        bluetoothState: CBManagerState
    ) -> Bool {
        systemState != .sleeping && bluetoothState == .poweredOff
    }

    @MainActor func bluetoothPowerWarn() {
        let systemState = manager?.state.system ?? .awake
        let btState = fun.centralMgr?.state ?? .unknown
        guard Self.shouldWarnBluetoothPowerOff(systemState: systemState, bluetoothState: btState) else {
            AppLog.info(.ble, "bluetoothPowerWarnSuppressed", [
                ("system", "\(systemState)"),
                ("btState", "\(btState.rawValue)")
            ])
            return
        }
        // 使用非阻塞系统通知替代模态 NSAlert.runModal()：
        // 阻塞主线程会导致休眠/唤醒事件队列卡死、Dock 图标滞留、以及暗唤醒期间反复排队弹窗。
        let content = UNMutableNotificationContent()
        content.title = "FUnlock"
        content.body = t("bluetooth_power_warn")
        let req = UNNotificationRequest(
            identifier: Self.bluetoothPowerWarnNotificationID,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    @MainActor func bluetoothPowerRecovered() {
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: [Self.bluetoothPowerWarnNotificationID])
    }

    static let pairingExpiredNotificationID = "funlock-pairing-expired"
    static let advertisementStaleNotificationID = "funlock-advertisement-stale"
    private var hasNotifiedPairingExpired = false
    private var hasNotifiedAdvertisementStale = false

    /// 判断是否应当提示用户「设备长期无信号 / 系统蓝牙配对可能已失效」：
    /// 仅在系统清醒、屏幕已解锁、蓝牙开启、已绑定设备且本轮失联尚未提醒过时发送；
    /// 锁屏态不推送、也不做静默自动重绑，避免陌生设备接管。
    nonisolated static func shouldWarnPairingExpired(
        systemState: SystemPowerState,
        screenState: ScreenState,
        bluetoothState: CBManagerState,
        hasMonitoredDevice: Bool,
        alreadyNotified: Bool
    ) -> Bool {
        systemState != .sleeping
            && screenState == .unlocked
            && bluetoothState == .poweredOn
            && hasMonitoredDevice
            && !alreadyNotified
    }

    @MainActor func devicePairingMayHaveExpired() {
        let systemState = manager?.state.system ?? .awake
        let screenState = manager?.state.screen ?? .unlocked
        let btState = fun.centralMgr?.state ?? .unknown
        let hasDevice = fun.monitoredUUID != nil
        guard Self.shouldWarnPairingExpired(
            systemState: systemState,
            screenState: screenState,
            bluetoothState: btState,
            hasMonitoredDevice: hasDevice,
            alreadyNotified: hasNotifiedPairingExpired
        ) else { return }

        hasNotifiedPairingExpired = true
        let deviceName = manager?.monitoredDeviceName ?? t("default_paired_device")
        AppLog.info(.ble, "pairingExpiredWarn", [("device", deviceName)])
        let content = UNMutableNotificationContent()
        content.title = "FUnlock"
        content.body = String(format: t("pairing_expired_warn"), deviceName)
        let req = UNNotificationRequest(
            identifier: Self.pairingExpiredNotificationID,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    @MainActor func deviceAdvertisementStale() {
        guard manager?.state.system != .sleeping else { return }
        guard !hasNotifiedAdvertisementStale else { return }
        hasNotifiedAdvertisementStale = true
        AppLog.info(.ble, "advertisementStaleWarn")
        let content = UNMutableNotificationContent()
        content.title = "FUnlock"
        content.body = "\(t("mb_signal_lost")) — \(t("select_device"))"
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: Self.advertisementStaleNotificationID,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    @MainActor private func openSettingsForRebind() {
        if settingsWindow == nil { setupSettingsWindow() }
        settingsWindow.center()
        settingsWindow.makeKeyAndOrderFront(nil)
        syncLiveProjectionVisibility()
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            self.settingsWindow.makeKey()
        }
        fun.startScanning()
        // 等设置窗口挂载 OverviewView 后再广播，避免切 Tab 与展开动作落在旧视图上。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            NotificationCenter.default.post(name: .showDeviceRebind, object: nil)
        }
    }

    @MainActor func onDeviceApproached() {
        manager.onDeviceApproached()
    }

    // MARK: - UNUserNotificationCenter

    // 注：FUnDelegate（@MainActor 协议）的 conformance 使本类整体推断为 main actor 隔离；
    // 而 UNUserNotificationCenterDelegate 的回调要求 nonisolated，显式标注 nonisolated，
    // 避免非 Sendable 参数（UNUserNotificationCenter/UNNotification/UNNotificationResponse）
    // 跨隔离域传入的 #NonSendableInAsyncConformanceOrOverride 警告。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        return [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        // 白名单分发：未知 identifier 只记日志 no-op——伪造的本地通知不得拉起浏览器
        switch id {
        case "funlock-update":
            // 点击更新通知 → 触发下载安装；仅会话明确解锁时响应，防锁屏接触者触发
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let dict = CGSessionCopyCurrentDictionary() as? [String: Any]
                if SystemInteractionService.sessionDictIndicatesUnlocked(dict) {
                    self.checkForUpdates()
                } else {
                    AppLog.info(.app, "updateNotificationTapIgnored", [("reason", "sessionLocked")])
                }
            }
        case FUnlockStateMachine.degradedNotificationID:
            // 点击降级通知 → 重置失败计数，恢复自动解锁
            // 审计修复 #9：锁定态下的点击可能来自屏幕前的物理接触者，不得重置降级；
            // 仅当 CGSession 显示会话未锁定时才执行恢复
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let dict = CGSessionCopyCurrentDictionary() as? [String: Any]
                if SystemInteractionService.sessionDictIndicatesUnlocked(dict) {
                    self.manager?.stateMachine.resetToActive()
                } else {
                    AppLog.info(.app, "degradedNotificationTapIgnored", [("reason", "sessionLocked")])
                }
            }
        case Self.pairingExpiredNotificationID:
            // 点击配对失效提示 → 仅在屏幕已解锁时打开设置窗口并开始扫描，由用户手动确认重新绑定
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let dict = CGSessionCopyCurrentDictionary() as? [String: Any]
                if SystemInteractionService.sessionDictIndicatesUnlocked(dict) {
                    self.openSettingsForRebind()
                } else {
                    AppLog.info(.app, "pairingExpiredNotificationTapIgnored", [("reason", "sessionLocked")])
                }
            }
        default:
            AppLog.info(.app, "notificationTapIgnored", [("reason", "unknownIdentifier"), ("id", id)])
        }
    }

    // MARK: - Popover

    /// 设置窗口关闭/隐藏后广播：UI 侧据此停止设备发现列表与轮询计时器
    static let stopDeviceDiscoveryNotification = Notification.Name("com.funlock.stopDeviceDiscovery")

    /// 窗口打开时是否需要自动开始扫描：已绑定设备时不再自动扫（避免无谓功耗）
    static func shouldStartDiscoveryOnOpen(monitoredUUID: UUID?) -> Bool {
        monitoredUUID == nil
    }

    /// 停扫并向 UI 广播（关闭窗口 / 隐藏窗口共用）
    @MainActor private func stopDiscoveryAndBroadcast() {
        fun.stopScanning()
        NotificationCenter.default.post(name: Self.stopDeviceDiscoveryNotification, object: nil)
    }

    @MainActor private func syncLiveProjectionVisibility() {
        let visible = (settingsWindow?.isVisible == true) || (popover?.isShown == true)
        LiveSignalProjection.shared.setVisible(
            visible,
            store: .shared,
            currentRSSI: manager?.rssi,
            smoothedRSSI: fun.currentSmoothedRSSI
        )
    }

    @MainActor @objc func toggleSettingsWindow(_ sender: AnyObject?) {
        // 防御：窗口延迟初始化可能尚未完成（macOS Sequoia TCC 兼容）
        if settingsWindow == nil { setupSettingsWindow() }
        if settingsWindow.isVisible {
            settingsWindow.orderOut(nil)
            stopDiscoveryAndBroadcast()
            syncLiveProjectionVisibility()
        } else {
            // 先前置窗口再激活：确保窗口先可见，再请求焦点
            settingsWindow.center()
            settingsWindow.makeKeyAndOrderFront(nil)
            syncLiveProjectionVisibility()
            NSApp.activate(ignoringOtherApps: true)
            // macOS Sequoia 上 LSUIElement 应用首次激活可能需要二次请求焦点
            DispatchQueue.main.async {
                self.settingsWindow.makeKey()
            }
            if Self.shouldStartDiscoveryOnOpen(monitoredUUID: fun.monitoredUUID) {
                fun.startScanning()
            }
        }
    }

    /// 关闭设置窗口（× / ⌘W）：停扫并通知 UI 复位发现状态
    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === permissionWindow {
            permissionWindow = nil
            return
        }
        guard (notification.object as? NSWindow) === settingsWindow else { return }
        stopDiscoveryAndBroadcast()
        Task { @MainActor [weak self] in
            self?.syncLiveProjectionVisibility()
        }
    }

    @MainActor @objc func lockNow() {
        manager.lockNow()
    }

    @MainActor @objc func showStats() {
        // 确保主窗口存在并置前，再通过 .menuShowStats 切到诊断 Tab
        if settingsWindow == nil { setupSettingsWindow() }
        settingsWindow.center()
        settingsWindow.makeKeyAndOrderFront(nil)
        syncLiveProjectionVisibility()
        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.post(name: .menuShowStats, object: nil)
    }

    @MainActor @objc func changePassword() {
        SecurityService.shared.askPassword()
    }

    @MainActor @objc func checkForUpdates() {
        // 更新检查已内嵌到菜单栏 Popover 视图；此方法保留给更新通知点击等外部入口
        manager.forceCheckUpdate { [weak self] version in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if version == nil {
                    self.showSimpleAlert(title: t("already_latest"))
                }
            }
        }
    }

    private func showSimpleAlert(title: String) {
        let alert = NSAlert()
        alert.messageText = "FUnlock"
        alert.informativeText = title
        alert.alertStyle = .informational
        alert.addButton(withTitle: t("ok"))
        alert.runModal()
    }

    @MainActor @objc func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - 全局快捷键注册

    func setupGlobalHotKey() {
        // 幂等：重复调用不重复注册事件处理器/热键
        guard hotKeyRef == nil, hotKeyEventHandler == nil else { return }
        // ⌘⇧L — Carbon RegisterEventHotKey
        let hotKeyID = EventHotKeyID(signature: OSType(0x4655_4C4B), id: 1) // 'FULK'

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))

        let status1 = InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyCallback,
            1, &eventType, nil,
            &hotKeyEventHandler
        )
        guard status1 == noErr else {
            hotKeyEventHandler = nil
            return
        }

        let status2 = RegisterEventHotKey(
            UInt32(kVK_ANSI_L),
            UInt32(cmdKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard status2 == noErr else {
            // 注册失败时回收已安装的 handler，避免部分失败残留
            if let handler = hotKeyEventHandler {
                RemoveEventHandler(handler)
                hotKeyEventHandler = nil
            }
            return
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleGlobalHotKey),
            name: .globalHotKeyPressed,
            object: nil
        )
    }

    func teardownGlobalHotKey() {
        NotificationCenter.default.removeObserver(self, name: .globalHotKeyPressed, object: nil)
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = hotKeyEventHandler {
            RemoveEventHandler(handler)
            hotKeyEventHandler = nil
        }
    }

    // MARK: - 用户主动干预监听

    // 审计修复 #4/#10：原独立的 screensDidWake 干预观察者已移除，
    // 用户手动唤醒的干预逻辑合并进 FUnManager.onDisplayWake（按固定顺序执行：
    // 先 attemptAutoUnlock 再 onUserIntervention），消除"先调度解锁任务、
    // 后被干预取消"的竞态；程序自唤醒（FUn 预唤醒）则完全跳过干预。

    @objc private func handleGlobalHotKey() {
        DispatchQueue.main.async { [weak self] in
            self?.lockNow()
        }
    }

    // MARK: - Accessibility

    /// 纯净检查（不弹窗），用于 UI 显示权限状态
    var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    /// 带弹窗请求（用户可在系统设置中手动批准）
    func requestAccessibilityIfNeeded() {
        guard !isAccessibilityGranted else { return }
        openAccessibilitySettings()
    }

    // MARK: - 生命周期

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        // 测试隔离：XCTest 宿主进程跳过全部启动副作用（蓝牙扫描/菜单栏/锁屏监听/
        // 配置迁移），宿主只是承载单测的空壳，绝不干扰正在运行的正式版。
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        // 启动时记录蓝牙权限状态
        AppLog.info(.app, "launch", [("btAuth", "\(CBManager.authorization.rawValue)")])

        // 启动时把旧 standard 域配置迁移到独立 suite 域（一次性）
        ConfigStore.shared.migrateIfNeeded(fromKeys: ConfigStore.legacyKeys)
        restoreSettingsToFUn()
        setupManager()
        manager.reconcileScreenStateAtLaunch()
        restoreSavedDevice()
        setupStatusBarAndMenu()
        setupNotificationSubscriptions()
        setupPermissionsAndPrivileges()
        // 临时暂停过期对账 + Wi-Fi 场景自动切换（事件驱动）
        manager.reconcilePauseState()
        ProfileAutoSwitcher.shared.start(manager: manager)
    }

    /// 从 UserDefaults 恢复 BLE 设置到 fun（manager init 会再同步一次）
    /// 先 synchronize 强制 cfprefsd 同步磁盘状态：bundle 替换后新进程首启时
    /// 偏好域缓存可能未就绪，直接读取会返回空值导致恢复被跳过（阈值退回默认）
    @MainActor private func restoreSettingsToFUn() {
        prefs.synchronize()
        let lockRSSI = prefs.integer(forKey: "lockRSSI"); if lockRSSI != 0 { fun.lockRSSI = lockRSSI }
        let unlockRSSI = prefs.integer(forKey: "unlockRSSI"); if unlockRSSI != 0 { fun.unlockRSSI = unlockRSSI }
        // 正数范围校验：外部写入的 0/负值不恢复（避免把无效配置当真值应用）
        if let timeout = prefs.object(forKey: "timeout") as? Int, timeout > 0 {
            fun.signalTimeout = Double(timeout)
        }
        fun.setPassiveMode(prefs.bool(forKey: "passiveMode"))
        let thresholdRSSI = prefs.integer(forKey: "thresholdRSSI"); if thresholdRSSI != 0 { fun.thresholdRSSI = thresholdRSSI }
        if let lockDelay = prefs.object(forKey: "lockDelay") as? Int, lockDelay > 0 {
            fun.proximityTimeout = Double(lockDelay)
        }
    }

    /// 初始化 manager 并接线 delegate / inputMonitor
    @MainActor private func setupManager() {
        manager = FUnManager(fun: fun)
        fun.delegate = self
        manager.inputMonitor = inputMonitor
        fun.inputMonitor = inputMonitor
        if NSClassFromString("XCTestCase") == nil {
            manager.startRuntimeAdapters()
        }
        // InputActivityMonitor 在 setupPermissionsAndPrivileges() 中无条件启动（无 TCC 依赖）
    }

    /// 恢复已保存的绑定设备
    @MainActor private func restoreSavedDevice() {
        if let binding = ConfigStore.shared.deviceBinding {
            manager.updateConnected(false)
            manager.restoreSavedBinding(binding)
        } else if FUnManager.legacyBindingNeedsUserSelection(
            deviceBinding: nil,
            legacyDevice: prefs.string(forKey: "device")
        ) {
            // 旧 UUID 可能已经是同事的手表；不自动沿用，交给用户重新选择。
            manager.updateConnected(false)
            manager.monitoredDeviceName = nil
            AppLog.info(.ble, "legacyBindingNeedsUserSelection")
        }
    }

    /// 状态栏图标 + 设置窗口延迟初始化（菜单改为 NSPopover + SwiftUI）
    @MainActor private func setupStatusBarAndMenu() {
        // 懒创建状态栏项：applicationDidFinishLaunching 已在 XCTest 宿主中提前返回，这里才真正安装
        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        }
        // 延迟初始化设置窗口（避免 macOS Sequoia TCC 框架崩溃）
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.setupSettingsWindow()
        }
        if let button = statusItem?.button {
            button.image = NSImage(named: "StatusBarDisconnected")
            button.target = self
            button.action = #selector(toggleMenuBarPopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "FUnlock"
        }

        let hosting = NSHostingController(rootView: MenuBarPopoverView(
            manager: manager,
            fun: fun,
            onAction: { [weak self] action in self?.handleMenuBarAction(action) },
            onResizeRequest: { [weak self] in self?.resizePopoverToFit() },
            visibility: popoverVisibility
        ))
        popoverHosting = hosting
        if #available(macOS 13.0, *) { hosting.sizingOptions = .preferredContentSize }
        let popover = NSPopover()
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.delegate = self
        self.popover = popover
    }

    // MARK: - 状态栏 Popover

    /// 计算状态栏 Popover 目标尺寸：固定使用 MenuBarPopoverView.preferredWidth，高度按内容 fittingSize 测量（异常小值兜底 360）。
    @MainActor static func popoverContentSize(for fittingSize: NSSize) -> NSSize {
        let targetHeight = fittingSize.height > 100 ? fittingSize.height : 360
        return NSSize(width: MenuBarPopoverView.preferredWidth, height: targetHeight)
    }

    @MainActor @objc func toggleMenuBarPopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button else { return }
        AppLog.debug(.app, "toggleMenuBarPopover", [("sender", String(describing: sender))])
        guard let popover = self.popover else { return }
        if popover.isShown {
            popover.performClose(nil)
            popoverVisibility.isVisible = false
            syncLiveProjectionVisibility()
        } else {
            let fit = popover.contentViewController?.view.fittingSize ?? .zero
            popover.contentSize = Self.popoverContentSize(for: fit)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popoverVisibility.isVisible = true
            syncLiveProjectionVisibility()
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// 收起状态栏菜单（应用失活时兜底，保证点击外部不常驻）
    @MainActor private func closeMenuBarPopover() {
        guard let popover, popover.isShown else { return }
        popover.performClose(nil)
        popoverVisibility.isVisible = false
        syncLiveProjectionVisibility()
    }

    func popoverDidClose(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.popoverVisibility.isVisible = false
            self?.syncLiveProjectionVisibility()
        }
    }
    func popoverDidShow(_ notification: Notification) {
        popoverVisibility.isVisible = true
    }

    /// 内容高度变化（暂停选项展开 / 恢复）时平滑跟随
    @MainActor private func resizePopoverToFit() {
        guard let popover, popover.isShown,
              let hosting = popover.contentViewController else { return }
        hosting.view.layoutSubtreeIfNeeded()
        let fit = hosting.view.fittingSize
        let targetSize = Self.popoverContentSize(for: fit)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            popover.contentSize = targetSize
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.allowsImplicitAnimation = true
            popover.contentSize = targetSize
        }
    }

    @MainActor private func handleMenuBarAction(_ action: MenuBarAction) {
        // 点击 Popover 任一动作后先收起弹窗；退出无需收起
        switch action {
        case .openSettings, .lockNow, .showStats:
            closeMenuBarPopover()
        case .quit:
            break
        }
        switch action {
        case .openSettings: toggleSettingsWindow(nil)
        case .lockNow: lockNow()
        case .showStats: showStats()
        case .quit: quitApp()
        }
    }

    /// 注册系统通知订阅（屏幕/系统睡眠唤醒、锁屏、屏保、密码变更）
    @MainActor private func setupNotificationSubscriptions() {
        // 通知权限
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        // 转发系统通知 → FUnManager。
        // sink 闭包直接调用 @MainActor 方法：DistributedNotificationCenter 交付线程不保证主线程
        // （NSWorkspace/NotificationCenter 亦无编译期保证），统一 receive(on:) 收敛到主队列后再触发
        let nc = NSWorkspace.shared.notificationCenter
        nc.publisher(for: NSWorkspace.screensDidSleepNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.manager.onDisplaySleep(); self?.updateStatusBarIcon() }
            .store(in: &cancellables)
        nc.publisher(for: NSWorkspace.screensDidWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.manager.onDisplayWake(); self?.updateStatusBarIcon() }
            .store(in: &cancellables)
        nc.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.manager.onSystemSleep(); self?.updateStatusBarIcon() }
            .store(in: &cancellables)
        nc.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.manager.onSystemWake(); self?.manager.reconcilePauseState(); self?.updateStatusBarIcon() }
            .store(in: &cancellables)

        let dnc = DistributedNotificationCenter.default
        dnc.publisher(for: NSNotification.Name("com.apple.screenIsUnlocked"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.manager.onUnlock(); self?.manager.reconcilePauseState(); self?.updateStatusBarIcon() }
            .store(in: &cancellables)
        dnc.publisher(for: NSNotification.Name("com.apple.screenIsLocked"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.manager.onSystemScreenLocked(); self?.updateStatusBarIcon() }
            .store(in: &cancellables)
        dnc.publisher(for: NSNotification.Name("com.apple.screensaver.didstart"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.manager.onScreensaverStart(); self?.updateStatusBarIcon() }
            .store(in: &cancellables)
        dnc.publisher(for: NSNotification.Name("com.apple.screensaver.didstop"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.manager.onScreensaverStop(); self?.updateStatusBarIcon() }
            .store(in: &cancellables)
        dnc.publisher(for: NSNotification.Name("com.apple.security.loginwindow.passwordChanged"))
            .sink { _ in
                Task { @MainActor in SecurityService.shared.handlePasswordChanged() }
            }
            .store(in: &cancellables)
        dnc.publisher(for: NSNotification.Name("com.funlock.showSettings"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.settingsWindow == nil { self.setupSettingsWindow() }
                self.settingsWindow.center()
                self.settingsWindow.makeKeyAndOrderFront(nil)
                self.syncLiveProjectionVisibility()
                NSApp.activate(ignoringOtherApps: true)
            }
            .store(in: &cancellables)

        // 外观/强调色变化时使菜单栏图标缓存失效并重绘（绿色模板图标依赖 accent color）
        // AppKit 无 effectiveAppearance 变更通知：用「应用激活」+ 全局外观偏好变更双通道覆盖
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.cachedMenuBarIconState = nil
                self.updateStatusBarIcon()
            }
            .store(in: &cancellables)
        dnc.publisher(for: NSNotification.Name("AppleColorPreferencesChangedNotification"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.cachedMenuBarIconState = nil
                self.updateStatusBarIcon()
            }
            .store(in: &cancellables)

        // 应用失活（点击桌面 / 切换到其他 App）时自动收起状态栏菜单
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.closeMenuBarPopover() }
            .store(in: &cancellables)
    }

    /// 密码检查 + 辅助功能权限 + 开机自启动同步 + 权限面板 + 快捷键 + 用户干预监听
    @MainActor private func setupPermissionsAndPrivileges() {
        // 密码检查（异步弹窗，不阻塞 applicationDidFinishLaunching 完成 accessory/热键/档位装配）
        if fun.unlockRSSI != FUn.UNLOCK_DISABLED && !prefs.bool(forKey: "wakeWithoutUnlocking") {
            if !SecurityService.shared.hasStoredPassword() {
                DispatchQueue.main.async {
                    SecurityService.shared.askPassword()
                }
            }
        }

        // 输入活动监测与解锁开关/AX 权限解耦：只要 App 运行就生效，
        // 保证「仅自动锁屏」用户也享有 lockOnIdle 防误锁保护。
        inputMonitor.start()

        // Accessibility — 解锁功能需要，每次启动都检查
        if fun.unlockRSSI != FUn.UNLOCK_DISABLED && !prefs.bool(forKey: "wakeWithoutUnlocking") {
            requestAccessibilityIfNeeded()
        }
        // UpdateChecker 已注入到 FUnManager，由 manager.onUnlock() 触发

        // 启动时同步开机自启动状态
        if #available(macOS 13.0, *) {
            let registered = SMAppService.mainApp.status == .enabled
            prefs.set(registered, forKey: "launchAtLogin")
        }

        // 启动时检查权限
        showPermissionCheck()

        NSApp.setActivationPolicy(.accessory)

        // 注册全局快捷键 ⌘⇧L（lock screen）
        setupGlobalHotKey()

        // 用户主动干预监听已合并进 onDisplayWake（审计修复 #4/#10，见类内注释）
    }

    func setupSettingsWindow() {
        let dashboard = MainWindowView(manager: manager, fun: fun)
        let hostingVC = NSHostingController(rootView: dashboard)
        settingsWindow = NSWindow(contentViewController: hostingVC)
        settingsWindow.title = "FUnlock"
        settingsWindow.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        settingsWindow.titlebarAppearsTransparent = true
        settingsWindow.toolbarStyle = .unified
        settingsWindow.isOpaque = true
        settingsWindow.backgroundColor = .windowBackgroundColor
        settingsWindow.contentMinSize = NSSize(width: 680, height: 520)
        settingsWindow.setContentSize(NSSize(width: 780, height: 620))
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.delegate = self
        settingsWindow.center()
    }

    // MARK: - 权限检查

    private var permissionWindow: NSWindow?

    func showPermissionCheck() {
        let permissions = PermissionStatus.current()
        let ax = permissions.accessibility
        let bt = permissions.bluetooth
        AppLog.info(.app, "permissionCheck", [("accessibility", "\(ax)"), ("bluetooth", "\(bt)")])
        if !ax || !bt {
            // 权限缺失：仅首次引导弹窗，之后转由设置窗口内的常驻提醒承担（避免每次启动打扰）
            guard !prefs.bool(forKey: "permissionOnboarded") else {
                AppLog.info(.app, "permissionCheckSkipped", [("reason", "alreadyOnboarded")])
                return
            }
            prefs.set(true, forKey: "permissionOnboarded")
            AppLog.info(.app, "permissionGuideShown", [("reason", "firstRun")])
            let view = PermissionCheckView(onClose: { [weak self] in
                self?.permissionWindow?.close()
                self?.permissionWindow = nil
            })
            let hosting = NSHostingController(rootView: view)
            let win = NSWindow(contentViewController: hosting)
            win.title = t("permission_check_window_title")
            win.styleMask = [.titled, .closable]
            win.contentMinSize = NSSize(width: 420, height: 320)
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.center()
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            permissionWindow = win
        }
    }

    func applicationWillTerminate(_ aNotification: Notification) {
        teardownGlobalHotKey()
        cancellables.removeAll()
        manager?.cleanup()
    }
}
