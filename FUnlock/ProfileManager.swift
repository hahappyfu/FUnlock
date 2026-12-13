import Foundation
import Observation

struct Profile: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    var lockRSSI: Int
    var unlockRSSI: Int
    var enabled: Bool
    /// 可选 Wi-Fi 绑定：连上该 SSID 时自动切换到本档位（或自动暂停）
    var ssid: String? = nil
    /// true = 匹配该 SSID 时自动暂停自动化；false = 自动切换阈值
    var pauseWhenMatched: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, name, lockRSSI, unlockRSSI, enabled, ssid, pauseWhenMatched
    }

    init(id: String, name: String, lockRSSI: Int, unlockRSSI: Int, enabled: Bool,
         ssid: String? = nil, pauseWhenMatched: Bool = false) {
        self.id = id
        self.name = name
        self.lockRSSI = lockRSSI
        self.unlockRSSI = unlockRSSI
        self.enabled = enabled
        self.ssid = ssid
        self.pauseWhenMatched = pauseWhenMatched
    }

    /// 自定义解码：旧 JSON 无 ssid / pauseWhenMatched 字段时按默认值兼容
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        lockRSSI = try container.decode(Int.self, forKey: .lockRSSI)
        unlockRSSI = try container.decode(Int.self, forKey: .unlockRSSI)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        ssid = try container.decodeIfPresent(String.self, forKey: .ssid)
        pauseWhenMatched = try container.decodeIfPresent(Bool.self, forKey: .pauseWhenMatched) ?? false
    }

    /// 内置默认档位；名称走本地化（key `profile_default` 各语言均已就位）
    static let `default` = Profile(id: "default", name: t("profile_default"), lockRSSI: -80, unlockRSSI: -60, enabled: true)
}

@Observable
@MainActor
final class ProfileManager {
    static let shared = ProfileManager()

    var profiles: [Profile] = []
    var activeProfileID: String = "default"

    private let profilesKey = "profiles"
    private let activeKey = "activeProfileID"

    init() {
        load()
    }

    var activeProfile: Profile {
        profiles.first(where: { $0.id == activeProfileID }) ?? .default
    }

    func addProfile(_ profile: Profile) {
        profiles.append(profile)
        save()
    }

    func deleteProfile(id: String) {
        guard id != "default" else { return }
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = "default" }
        save()
    }

    func updateProfile(_ profile: Profile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
            save()
        }
    }

    func setActive(_ id: String) {
        activeProfileID = id
        save()
    }

    @MainActor func applyActiveProfile(to manager: FUnManager) {
        let profile = activeProfile
        manager.setUnlockRSSI(profile.unlockRSSI)
        manager.setLockRSSI(profile.lockRSSI)
    }

    // MARK: - Wi-Fi 绑定

    /// 绑定到指定 SSID 的档位（同一 SSID 全局唯一）
    func profile(boundToSSID ssid: String) -> Profile? {
        profiles.first { $0.ssid == ssid }
    }

    /// 设置 / 清除某档位的 Wi-Fi 绑定；设置新绑定时清掉其他档位的同一 SSID
    func setSSIDBinding(profileID: String, ssid: String?, pauseWhenMatched: Bool) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        let normalized = ssid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if normalized.isEmpty {
            profiles[index].ssid = nil
            profiles[index].pauseWhenMatched = false
        } else {
            for i in profiles.indices where i != index && profiles[i].ssid == normalized {
                profiles[i].ssid = nil
                profiles[i].pauseWhenMatched = false
            }
            profiles[index].ssid = normalized
            profiles[index].pauseWhenMatched = pauseWhenMatched
        }
        save()
    }

    /// 一次性迁移旧的 pauseOnWiFi + pauseOnWiFiSSID：转成 default 档位的「自动暂停」绑定，
    /// 旧键随后清空，改为自动切换器在命中 SSID 时写入的运行时传输层。
    func migrateLegacyWiFiPauseIfNeeded() {
        guard !ConfigStore.shared.bool(forKey: "wifiBindingMigrated", default: false) else { return }
        let legacyEnabled = ConfigStore.shared.bool(forKey: "pauseOnWiFi", default: false)
        let legacySSID = (ConfigStore.shared.string(forKey: "pauseOnWiFiSSID") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if legacyEnabled, !legacySSID.isEmpty, profile(boundToSSID: legacySSID) == nil {
            setSSIDBinding(profileID: "default", ssid: legacySSID, pauseWhenMatched: true)
        }
        ConfigStore.shared.set(false, forKey: "pauseOnWiFi")
        ConfigStore.shared.set("", forKey: "pauseOnWiFiSSID")
        ConfigStore.shared.set(true, forKey: "wifiBindingMigrated")
    }

    // MARK: - Save current thresholds as a new profile

    func saveCurrentAsProfile(name: String, lockRSSI: Int, unlockRSSI: Int) {
        let newProfile = Profile(
            id: UUID().uuidString,
            name: name,
            lockRSSI: lockRSSI,
            unlockRSSI: unlockRSSI,
            enabled: true
        )
        addProfile(newProfile)
    }

    // MARK: - 导入导出

    /// 导出全部用户配置为 JSON 字符串（prettyPrinted）；编码失败返回 nil。
    /// 内置 default 配置不导出（导入端对 default 有跳过保护，导出端对称排除）
    func exportJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(profiles.filter { $0.id != "default" }) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 解析 JSON 并合并进现有配置：
    /// 同 id 覆盖（updated）；id == "default" 跳过保护（skipped）；新 id 追加（added）。
    /// 解析失败返回 nil；成功则持久化并返回统计。
    /// 清洗导入或加载的 Profile 列表（钳位 RSSI、保证 lock < unlock，且确保 default 存在）
    nonisolated static func sanitizeProfiles(_ incoming: [Profile]) -> [Profile] {
        var result = incoming.prefix(64).map { sanitizeProfile($0) }
        if !result.contains(where: { $0.id == "default" }) {
            result.insert(.default, at: 0)
        }
        return result
    }

    nonisolated static func sanitizeProfilesData(_ data: Data) -> Data {
        guard let decoded = try? JSONDecoder().decode([Profile].self, from: data) else {
            return data
        }
        let cleaned = sanitizeProfiles(decoded)
        return (try? JSONEncoder().encode(cleaned)) ?? data
    }

    nonisolated private static func sanitizeProfile(_ p: Profile) -> Profile {
        var sanitized = p
        sanitized.name = String(p.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        if sanitized.name.isEmpty { sanitized.name = p.id }
        if let rawSSID = p.ssid {
            let trimmedSSID = rawSSID.trimmingCharacters(in: .whitespacesAndNewlines)
            sanitized.ssid = trimmedSSID.isEmpty ? nil : trimmedSSID
        }
        if p.unlockRSSI == SignalHysteresisEngine.unlockDisabled {
            sanitized.unlockRSSI = p.unlockRSSI
        } else {
            sanitized.unlockRSSI = SignalHysteresisEngine.clampRSSI(p.unlockRSSI)
        }
        if p.lockRSSI == SignalHysteresisEngine.lockDisabled {
            sanitized.lockRSSI = p.lockRSSI
        } else if sanitized.unlockRSSI == SignalHysteresisEngine.unlockDisabled {
            sanitized.lockRSSI = SignalHysteresisEngine.clampRSSI(p.lockRSSI)
        } else {
            sanitized.lockRSSI = min(
                SignalHysteresisEngine.clampRSSI(p.lockRSSI),
                sanitized.unlockRSSI - 1
            )
        }
        return sanitized
    }

    func importFrom(json: String) -> (added: Int, updated: Int, skipped: Int)? {
        guard json.utf8.count <= 1_048_576,
              let data = json.data(using: .utf8),
              let incoming = try? JSONDecoder().decode([Profile].self, from: data) else {
            return nil
        }
        var added = 0, updated = 0, skipped = 0
        for p in incoming.prefix(64) {
            if p.id == "default" {
                skipped += 1
                continue
            }
            let sanitized = Self.sanitizeProfile(p)

            if let idx = profiles.firstIndex(where: { $0.id == sanitized.id }) {
                profiles[idx] = sanitized
                updated += 1
            } else {
                profiles.append(sanitized)
                added += 1
            }
        }
        save()
        return (added, updated, skipped)
    }

    // MARK: - Persistence

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) {
            ConfigStore.shared.set(data, forKey: profilesKey)
        }
        ConfigStore.shared.set(activeProfileID, forKey: activeKey)
    }

    func load() {
        if let data = ConfigStore.shared.getData(profilesKey),
           let decoded = try? JSONDecoder().decode([Profile].self, from: data) {
            profiles = Self.sanitizeProfiles(decoded)
        } else if !profiles.contains(where: { $0.id == "default" }) {
            profiles.insert(.default, at: 0)
        }
        activeProfileID = ConfigStore.shared.string(forKey: activeKey) ?? "default"
        // 迁移仅在正式进程执行：测试宿主不写真实偏好域
        if NSClassFromString("XCTestCase") == nil {
            migrateLegacyWiFiPauseIfNeeded()
        }
    }
}

// MARK: - SSID → 配置档自动切换

/// Wi-Fi 事件驱动的档位自动切换/自动暂停。
/// 事件来源：WiFiMonitor（CWWiFiClient，1s 去抖）；手动切档后保持到下次 SSID 真正变化或重启。
@MainActor
final class ProfileAutoSwitcher {
    static let shared = ProfileAutoSwitcher()

    private weak var manager: FUnManager?
    private var lastSSID: String?
    private var manualOverride = false
    /// 进入「自动暂停」前的引擎传输键快照（pauseOnWiFi / pauseOnWiFiSSID）
    private var pauseBackup: (enabled: Bool, ssid: String)?

    init() {}

    func start(manager: FUnManager) {
        self.manager = manager
        WiFiMonitor.shared.onSSIDChange = { [weak self] ssid in
            self?.handleSSIDChange(ssid)
        }
        handleSSIDChange(WiFiMonitor.shared.currentSSID)
    }

    /// 测试装配：不接管 WiFiMonitor 回调
    func attachForTesting(manager: FUnManager) {
        self.manager = manager
    }

    func resetForTesting() {
        manager = nil
        lastSSID = nil
        manualOverride = false
        pauseBackup = nil
    }

    /// 用户在 UI 手动切档：保持到下一次 SSID 真正变化或重启
    func noteManualSelection() {
        manualOverride = true
    }

    /// 配置界面修改 Wi-Fi 绑定或删除配置后立即按当前 SSID 重新对账
    func reconcileCurrentSSID() {
        manualOverride = false
        handleSSIDChange(WiFiMonitor.shared.currentSSID)
    }

    func handleSSIDChange(_ ssid: String?) {
        guard let manager else { return }
        // nil / 断开 Wi-Fi / 未授权定位：清 lastSSID 并释放网络自动暂停，防止断网粘滞
        guard let ssid, !ssid.isEmpty else {
            lastSSID = nil
            manualOverride = false
            releaseNetworkPause()
            return
        }

        if ssid != lastSSID {
            lastSSID = ssid
            manualOverride = false
        }
        guard !manualOverride else { return }
        // 注入中 / 校准中不切换，避免打断进行中的解锁流程
        guard !manager.isCalibrating, !manager.orchestrator.hasPendingUnlockTask else { return }

        let profiles = ProfileManager.shared
        guard let profile = profiles.profile(boundToSSID: ssid) else {
            releaseNetworkPause()
            return
        }
        if profile.pauseWhenMatched {
            engageNetworkPause(ssid: ssid)
        } else {
            releaseNetworkPause()
            if profiles.activeProfileID != profile.id {
                profiles.setActive(profile.id)
                profiles.applyActiveProfile(to: manager)
            }
        }
    }

    // MARK: - 旧引擎暂停门控的运行时传输

    private func engageNetworkPause(ssid: String) {
        ConfigStore.shared.set(true, forKey: "pauseOnWiFi")
        ConfigStore.shared.set(ssid, forKey: "pauseOnWiFiSSID")
    }

    private func releaseNetworkPause() {
        pauseBackup = nil
        if ConfigStore.shared.bool(forKey: "pauseOnWiFi", default: false) {
            ConfigStore.shared.set(false, forKey: "pauseOnWiFi")
        }
        if !(ConfigStore.shared.string(forKey: "pauseOnWiFiSSID") ?? "").isEmpty {
            ConfigStore.shared.set("", forKey: "pauseOnWiFiSSID")
        }
    }
}
