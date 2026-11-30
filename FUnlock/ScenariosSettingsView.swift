// ScenariosSettingsView.swift
// Tab 3：场景与配置 —— 原生 Form(.grouped)：配置档 / Wi-Fi 绑定 / 事件与自动化 / 高级

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ScenariosSettingsView: View {
    var manager: FUnManager
    var onToast: ((String, String, Color) -> Void)? = nil

    @AppStorage("passiveMode", store: ConfigStore.shared.defaults) private var passiveMode = false
    @AppStorage("autoMuteOnLock", store: ConfigStore.shared.defaults) private var autoMuteOnLock = false
    @AppStorage("unlockSoundEnabled", store: ConfigStore.shared.defaults) private var unlockSoundEnabled = false
    @AppStorage("shortcutOnUnlocked", store: ConfigStore.shared.defaults) private var shortcutOnUnlocked = ""
    @AppStorage("shortcutOnAway", store: ConfigStore.shared.defaults) private var shortcutOnAway = ""
    @AppStorage("shortcutOnLost", store: ConfigStore.shared.defaults) private var shortcutOnLost = ""
    @AppStorage("shortcutOnIntruded", store: ConfigStore.shared.defaults) private var shortcutOnIntruded = ""

    @State private var profileManager = ProfileManager.shared
    @State private var showAddProfile = false
    @State private var showDeleteProfile = false
    @State private var newProfileName = ""
    @State private var showImportAllConfirm = false
    @State private var pendingImportJSON: String? = nil
    @State private var wifiHint: String? = nil
    @State private var scriptConfigured = false
    @State private var showAdvanced = false
    @State private var shortcutChecks: [String: ShortcutCheck] = [:]

    private enum ShortcutCheck {
        case checking, found, notFound
    }

    private struct EventItem: Identifiable {
        let name: String
        let icon: String
        var id: String { name }
    }

    private let events: [EventItem] = [
        EventItem(name: "away", icon: "lock.fill"),
        EventItem(name: "lost", icon: "wifi.slash"),
        EventItem(name: "unlocked", icon: "lock.open.fill"),
        EventItem(name: "intruded", icon: "hand.raised.fill")
    ]

    private var activeProfile: Profile { profileManager.activeProfile }

    var body: some View {
        Form {
            profilesSection
            wifiSection
            automationSection
            advancedSection
        }
        .formStyle(.grouped)
        .onAppear { refreshScriptStatus() }
        .alert(t("profile_add"), isPresented: $showAddProfile) {
            TextField(t("profile_name_placeholder"), text: $newProfileName)
            Button(t("ok")) {
                guard !newProfileName.isEmpty else { return }
                profileManager.saveCurrentAsProfile(
                    name: newProfileName,
                    lockRSSI: manager.lockRSSI,
                    unlockRSSI: manager.unlockRSSI
                )
            }
            Button(t("cancel"), role: .cancel) {}
        } message: {
            Text(t("profile_add_hint"))
        }
        .alert(t("profile_delete_confirm"), isPresented: $showDeleteProfile) {
            Button(t("ok"), role: .destructive) {
                let id = profileManager.activeProfileID
                profileManager.activeProfileID = "default"
                profileManager.deleteProfile(id: id)
                profileManager.applyActiveProfile(to: manager)
            }
            Button(t("cancel"), role: .cancel) {}
        } message: {
            Text(t("profile_delete_hint"))
        }
        .alert(t("settings_import_all_confirm"), isPresented: $showImportAllConfirm) {
            Button(t("ok"), role: .destructive) { applyPendingImport() }
            Button(t("cancel"), role: .cancel) { pendingImportJSON = nil }
        } message: {
            Text(t("settings_import_all_confirm_desc"))
        }
    }

    // MARK: - 配置档与场景

    private var profilesSection: some View {
        Section {
            Picker(t("profile"), selection: profileSelection) {
                ForEach(profileManager.profiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }

            HStack(spacing: FUnlockTheme.Space.xs) {
                Button {
                    newProfileName = ""
                    showAddProfile = true
                } label: {
                    Label(t("profile_add"), systemImage: "plus")
                }
                .buttonStyle(.bordered)

                if profileManager.activeProfileID != "default" {
                    Button(role: .destructive) {
                        showDeleteProfile = true
                    } label: {
                        Label(t("profile_delete"), systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                }
                Spacer(minLength: 0)
            }
        } header: {
            Text(t("settings_section_profiles"))
        }
    }

    private var profileSelection: Binding<String> {
        Binding(
            get: { profileManager.activeProfileID },
            set: { id in
                profileManager.setActive(id)
                profileManager.applyActiveProfile(to: manager)
                // 手动切档后保持到下次 SSID 真正变化
                ProfileAutoSwitcher.shared.noteManualSelection()
            }
        )
    }

    // MARK: - Wi-Fi 绑定（收敛旧的 pauseOnWiFi）

    private var wifiSection: some View {
        Section {
            if let ssid = activeProfile.ssid {
                LabeledContent(t("profile_binding")) { Text(ssid) }
                Picker(t("profile_binding_action"), selection: Binding(
                    get: { activeProfile.pauseWhenMatched },
                    set: { pause in
                        profileManager.setSSIDBinding(profileID: activeProfile.id,
                                                     ssid: ssid,
                                                     pauseWhenMatched: pause)
                    }
                )) {
                    Text(t("profile_action_switch")).tag(false)
                    Text(t("profile_action_pause")).tag(true)
                }
                HStack {
                    Button(role: .destructive) {
                        profileManager.setSSIDBinding(profileID: activeProfile.id,
                                                     ssid: nil,
                                                     pauseWhenMatched: false)
                    } label: {
                        Label(t("profile_clear_binding"), systemImage: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                    Spacer(minLength: 0)
                }
            } else {
                Text(t("profile_not_bound"))
                    .foregroundStyle(.secondary)
                HStack {
                    Button {
                        bindCurrentWiFi()
                    } label: {
                        Label(t("profile_bind_current_wifi"), systemImage: "wifi")
                    }
                    .buttonStyle(.bordered)
                    Spacer(minLength: 0)
                }
            }
            if let hint = wifiHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(t("settings_section_wifi"))
        }
    }

    private func bindCurrentWiFi() {
        let profile = activeProfile
        wifiHint = nil
        NSApp.activate(ignoringOtherApps: true)
        WiFiMonitor.shared.requestLocationIfNeeded { granted in
            guard granted else {
                wifiHint = t("wifi_need_location")
                return
            }
            guard let ssid = WiFiMonitor.shared.currentSSID ?? WiFiMonitor.shared.cachedSSID,
                  !ssid.isEmpty else {
                wifiHint = t("wifi_unavailable")
                return
            }
            profileManager.setSSIDBinding(profileID: profile.id,
                                         ssid: ssid,
                                         pauseWhenMatched: profile.pauseWhenMatched)
            wifiHint = nil
        }
    }

    // MARK: - 事件与自动化

    private var automationSection: some View {
        Section {
            HStack(spacing: FUnlockTheme.Space.xs) {
                Label(t("automation_title"), systemImage: "terminal")
                Spacer(minLength: 0)
                Button {
                    openEventDirectory()
                } label: {
                    Label(t("automation_open_folder"), systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Text(scriptConfigured ? t("automation_configured") : t("automation_not_configured"))
                .font(.caption)
                .foregroundStyle(scriptConfigured
                                 ? FUnlockTheme.State.safeText.color
                                 : Color.secondary)
            Text(t("automation_hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                GridItem(.flexible(), alignment: .leading)],
                      spacing: FUnlockTheme.Space.xs) {
                ForEach(events) { event in
                    eventTag(event)
                }
            }

            Divider()

            // 内置动作
            Text(t("automation_actions"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            toggleRow(t("auto_mute_on_lock"), t("auto_mute_on_lock_desc"), $autoMuteOnLock)
            toggleRow(t("unlock_sound"), t("unlock_sound_desc"), $unlockSoundEnabled)

            Divider()

            // 快捷指令
            ForEach(events) { event in
                shortcutRow(event)
            }
            Text(t("shortcut_hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(t("settings_section_automation"))
        }
    }

    private func toggleRow(_ title: String, _ subtitle: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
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

    private func shortcutRow(_ event: EventItem) -> some View {
        HStack(spacing: FUnlockTheme.Space.xs) {
            Label(t("shortcut_\(event.name)"), systemImage: event.icon)
                .font(.footnote)
                .frame(width: 170, alignment: .leading)
            TextField(t("shortcut_placeholder"), text: shortcutBinding(event.name))
                .textFieldStyle(.roundedBorder)
            Button(t("shortcut_verify")) { verifyShortcut(event.name) }
                .buttonStyle(.bordered)
                .controlSize(.small)
            shortcutBadge(event.name)
        }
    }

    private func shortcutBinding(_ event: String) -> Binding<String> {
        switch event {
        case "unlocked": return $shortcutOnUnlocked
        case "away": return $shortcutOnAway
        case "lost": return $shortcutOnLost
        case "intruded": return $shortcutOnIntruded
        default: return .constant("")
        }
    }

    private func verifyShortcut(_ event: String) {
        let name = shortcutBinding(event).wrappedValue
        shortcutChecks[event] = .checking
        Task { @MainActor in
            let found = await AutomationActionRunner.shared.validateShortcut(named: name)
            shortcutChecks[event] = found ? .found : .notFound
        }
    }

    @ViewBuilder
    private func shortcutBadge(_ event: String) -> some View {
        switch shortcutChecks[event] {
        case .some(.checking):
            ProgressView().controlSize(.small)
        case .some(.found):
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(FUnlockTheme.State.safeText.color)
                .help(t("shortcut_found"))
        case .some(.notFound):
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(FUnlockTheme.State.dangerText.color)
                .help(t("shortcut_not_found"))
        case .none:
            EmptyView()
        }
    }

    private func eventTag(_ event: EventItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: event.icon)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(t("event_\(event.name)"))
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Text("$1=\(event.name)")
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: FUnlockTheme.Radius.sm)
                .fill(FUnlockTheme.Surface.well.color)
        )
    }

    // MARK: - 高级（默认折叠）

    private var advancedSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showAdvanced) {
                Toggle(isOn: Binding(
                    get: { passiveMode },
                    set: { value in
                        passiveMode = value
                        manager.setPassiveMode(value)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("passive_mode"))
                        Text(t("passive_mode_desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)

                HStack(spacing: FUnlockTheme.Space.xs) {
                    Button { importProfiles() } label: {
                        Label(t("profile_import"), systemImage: "arrow.down.doc")
                    }
                    .buttonStyle(.bordered)
                    Button { exportProfiles() } label: {
                        Label(t("profile_export"), systemImage: "arrow.up.doc")
                    }
                    .buttonStyle(.bordered)
                    Spacer(minLength: 0)
                }

                Text(t("settings_backup_desc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: FUnlockTheme.Space.xs) {
                    Button { exportAllSettings() } label: {
                        Label(t("settings_export_all"), systemImage: "arrow.up.doc")
                    }
                    .buttonStyle(.bordered)
                    Button { importAllSettings() } label: {
                        Label(t("settings_import_all"), systemImage: "arrow.down.doc")
                    }
                    .buttonStyle(.bordered)
                    Spacer(minLength: 0)
                }
            } label: {
                Text(t("settings_section_advanced"))
                    .font(.headline)
            }
        }
    }

    // MARK: - 配置档导入导出

    private func importProfiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            // 用户取消：静默返回，不弹红色错误
            guard response == .OK, let url = panel.url else { return }
            guard let content = try? String(contentsOf: url, encoding: .utf8),
                  let stats = profileManager.importFrom(json: content) else {
                onToast?(t("profile_import_failed"), "xmark.circle", .red)
                return
            }
            onToast?(String(format: t("profile_import_done"), stats.added, stats.updated),
                     "checkmark.circle", .green)
        }
    }

    private func exportProfiles() {
        guard let json = profileManager.exportJSON() else {
            onToast?(t("profile_export_failed"), "xmark.circle", .red)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = t("profile_export_filename")
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try json.write(to: url, atomically: true, encoding: .utf8)
                onToast?(t("profile_export_done"), "checkmark.circle", .green)
            } catch {
                onToast?(t("profile_export_failed"), "xmark.circle", .red)
            }
        }
    }

    // MARK: - 全量备份

    private func exportAllSettings() {
        guard let json = ConfigStore.shared.exportAllSettings() else {
            onToast?(t("profile_export_failed"), "xmark.circle", .red)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = t("settings_export_filename")
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try json.write(to: url, atomically: true, encoding: .utf8)
                onToast?(t("settings_export_done"), "checkmark.circle", .green)
            } catch {
                onToast?(t("profile_export_failed"), "xmark.circle", .red)
            }
        }
    }

    private func importAllSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url,
                  let content = try? String(contentsOf: url, encoding: .utf8) else { return }
            pendingImportJSON = content
            showImportAllConfirm = true
        }
    }

    /// 确认替换后落盘：写入全部 key，再重载内存态（档位、阈值、Wi-Fi 暂停等）
    private func applyPendingImport() {
        guard let json = pendingImportJSON else { return }
        pendingImportJSON = nil
        guard let stats = ConfigStore.shared.importAllSettings(json: json) else {
            onToast?(t("settings_import_failed"), "xmark.circle", .red)
            return
        }
        profileManager.load()
        // 阈值以导入文件为准：先 setUnlockRSSI（会联动 lock），再用导入的 lock 覆盖
        manager.setUnlockRSSI(ConfigStore.shared.get("unlockRSSI", fallback: manager.unlockRSSI))
        manager.setLockRSSI(ConfigStore.shared.get("lockRSSI", fallback: manager.lockRSSI))
        onToast?(String(format: t("settings_import_done"), stats.applied),
                 "checkmark.circle", .green)
    }

    // MARK: - 事件脚本目录

    /// 与旧 AutomationView 同源：Application Scripts 下唯一的 event 文件
    private static let eventScriptDir: URL = {
        let dir = try? FileManager.default.url(for: .applicationScriptsDirectory,
                                               in: .userDomainMask, appropriateFor: nil, create: true)
        return dir ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("FUnlock")
    }()

    private var eventScriptURL: URL {
        Self.eventScriptDir.appendingPathComponent("event")
    }

    private func refreshScriptStatus() {
        var isDir: ObjCBool = false
        scriptConfigured = FileManager.default.fileExists(atPath: eventScriptURL.path, isDirectory: &isDir)
            && !isDir.boolValue
    }

    private func openEventDirectory() {
        try? FileManager.default.createDirectory(at: Self.eventScriptDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: eventScriptURL.path) {
            let example = """
            #!/bin/bash
            # FUnlock event script
            # 参数：$1 = 事件名（away / lost / unlocked / intruded），$2 = RSSI，$3 = 设备名，$4 = 时间戳
            echo "event=$1 rssi=$2 device=$3 time=$4"
            """
            try? example.write(to: eventScriptURL, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                  ofItemAtPath: eventScriptURL.path)
        }
        refreshScriptStatus()
        NSWorkspace.shared.activateFileViewerSelecting([eventScriptURL])
    }
}