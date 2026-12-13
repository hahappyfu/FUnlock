// BehaviorSettingsView.swift
// Tab 2：行为与通知 —— 原生 Form(.grouped) 分组

import SwiftUI
import AppKit
import ServiceManagement
import FUnlockUI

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
                SettingToggleRow(title: t("enable"), subtitle: t("enable_desc"), isOn: $enabled) { isOn in
                    // 手动重新开启总开关：同步清除临时暂停
                    if isOn { (NSApp.delegate as? AppDelegate)?.manager?.resumeFromPause() }
                }
                SettingToggleRow(title: t("launch_at_login"), subtitle: t("launch_at_login_desc"), isOn: $launchAtLogin) { value in
                    syncLaunchAtLogin(value)
                }
                SettingToggleRow(
                    title: t("keep_alive_while_present"),
                    subtitle: t("keep_alive_while_present_desc"),
                    isOn: $keepAliveWhilePresent
                )
                Button(t("menu_change_password"), systemImage: "key") {
                    // 复用 AppDelegate 既有改密弹窗逻辑
                    (NSApp.delegate as? AppDelegate)?.changePassword()
                }
                .buttonStyle(.bordered)
            } header: {
                Text(t("settings_section_runtime"))
            }

            Section {
                SettingToggleRow(title: t("wake_on_proximity"), subtitle: t("wake_on_proximity_desc"), isOn: $wakeOnProximity)
                SettingToggleRow(title: t("wake_without_unlock"), subtitle: t("wake_without_unlock_desc"), isOn: $wakeWithoutUnlocking)
                SettingToggleRow(title: t("use_screensaver"), subtitle: t("use_screensaver_desc"), isOn: $useScreensaver)
                SettingToggleRow(
                    title: t("prefer_native_watch_unlock"),
                    subtitle: t("prefer_native_watch_unlock_desc"),
                    isOn: $preferNativeWatchUnlock
                )
            } header: {
                Text(t("settings_section_proximity"))
            }

            Section {
                SettingToggleRow(title: t("pause_on_lock"), subtitle: t("pause_on_lock_desc"), isOn: $pauseItunes)
                SettingToggleRow(title: t("sleep_display_on_lock"), subtitle: t("sleep_display_on_lock_desc"), isOn: $sleepDisplay)
                SettingToggleRow(title: t("defer_lock_on_input"), subtitle: t("defer_lock_on_input_desc"), isOn: $lockOnIdle)
            } header: {
                Text(t("settings_section_locking"))
            }

            Section {
                IMSettingsCard()
                BarkSettingsCard()
            } header: {
                Text(t("settings_section_notifications"))
            } footer: {
                Text(t("settings_intruded_hint"))
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 开机自启

    private func syncLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            AppLog.error(.app, "smAppServiceFailed", [("error", "\(error)")])
            // 注册失败时回滚 UI 开关，避免显示与系统状态不一致
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
