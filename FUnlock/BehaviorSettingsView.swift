// BehaviorSettingsView.swift
// Tab 2：行为与通知 —— 原生 Form(.grouped) 分组

import SwiftUI
import AppKit
import ServiceManagement

struct BehaviorSettingsView: View {
    @AppStorage("enabled", store: ConfigStore.shared.defaults) private var enabled = true
    @AppStorage("launchAtLogin", store: ConfigStore.shared.defaults) private var launchAtLogin = false
    @AppStorage("wakeOnProximity", store: ConfigStore.shared.defaults) private var wakeOnProximity = false
    @AppStorage("wakeWithoutUnlocking", store: ConfigStore.shared.defaults) private var wakeWithoutUnlocking = false
    @AppStorage("screensaver", store: ConfigStore.shared.defaults) private var useScreensaver = false
    @AppStorage("pauseItunes", store: ConfigStore.shared.defaults) private var pauseItunes = false
    @AppStorage("sleepDisplay", store: ConfigStore.shared.defaults) private var sleepDisplay = false
    @AppStorage("lockOnIdle", store: ConfigStore.shared.defaults) private var lockOnIdle = true
    @AppStorage("keepAliveWhilePresent", store: ConfigStore.shared.defaults) private var keepAliveWhilePresent = true
    @AppStorage("preferNativeWatchUnlock", store: ConfigStore.shared.defaults) private var preferNativeWatchUnlock = true

    var body: some View {
        Form {
            Section {
                toggleRow(t("enable"), t("enable_desc"), $enabled)
                    .onChange(of: enabled) { _, isOn in
                        // 手动重新开启总开关：同步清除临时暂停
                        if isOn { (NSApp.delegate as? AppDelegate)?.manager?.resumeFromPause() }
                    }
                toggleRow(t("launch_at_login"), t("launch_at_login_desc"), $launchAtLogin) { value in
                    syncLaunchAtLogin(value)
                }
                toggleRow(t("keep_alive_while_present"), t("keep_alive_while_present_desc"),
                          $keepAliveWhilePresent)
                Button(t("menu_change_password"), systemImage: "key") {
                    // 复用 AppDelegate 既有改密弹窗逻辑
                    (NSApp.delegate as? AppDelegate)?.changePassword()
                }
                .buttonStyle(.bordered)
            } header: {
                Text(t("settings_section_runtime"))
            }

            Section {
                toggleRow(t("wake_on_proximity"), t("wake_on_proximity_desc"), $wakeOnProximity)
                toggleRow(t("wake_without_unlock"), t("wake_without_unlock_desc"), $wakeWithoutUnlocking)
                toggleRow(t("use_screensaver"), t("use_screensaver_desc"), $useScreensaver)
                toggleRow(t("prefer_native_watch_unlock"), t("prefer_native_watch_unlock_desc"),
                          $preferNativeWatchUnlock)
            } header: {
                Text(t("settings_section_proximity"))
            }

            Section {
                toggleRow(t("pause_on_lock"), t("pause_on_lock_desc"), $pauseItunes)
                toggleRow(t("sleep_display_on_lock"), t("sleep_display_on_lock_desc"), $sleepDisplay)
                toggleRow(t("defer_lock_on_input"), t("defer_lock_on_input_desc"), $lockOnIdle)
            } header: {
                Text(t("settings_section_locking"))
            }

            Section {
                Text(t("settings_intruded_hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                IMSettingsCard()
                Divider()
                BarkSettingsCard()
            } header: {
                Text(t("settings_section_notifications"))
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 行

    private func toggleRow(_ title: String, _ subtitle: String,
                           _ isOn: Binding<Bool>,
                           onChange: ((Bool) -> Void)? = nil) -> some View {
        Toggle(isOn: Binding(
            get: { isOn.wrappedValue },
            set: { newValue in
                isOn.wrappedValue = newValue
                onChange?(newValue)
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }

    // MARK: - 开机自启

    private func syncLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            AppLog.error(.app, "smAppServiceFailed", [("error", "\(error)")])
        }
    }
}