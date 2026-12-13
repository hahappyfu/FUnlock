// FUnlock/WiFiMonitor.swift
import Foundation
import CoreWLAN
import CoreLocation

/// Wi-Fi SSID 读取与定位授权管理。
/// 标注 @MainActor：locationManager 在主线程创建（CoreLocation 期望的线程），
/// `pendingCompletions` 与代理回调状态统一受主线程隔离保护，避免 CoreLocation 回调线程与主线程竞态。
@MainActor
class WiFiMonitor: NSObject, CLLocationManagerDelegate, CWEventDelegate {
    static let shared = WiFiMonitor()

    /// 触发系统定位授权弹窗的持有实例（macOS 14+ 读 SSID 依赖定位权限，不持有会被释放）
    private let locationManager = CLLocationManager()

    /// CoreWLAN 事件客户端：delegate 为 weak，客户端必须由本单例强持有
    private let wifiClient = CWWiFiClient.shared()
    /// SSID 读取串行队列：CoreWLAN 同步 XPC 不落在主线程
    private let ssidQueue = DispatchQueue(label: "com.funlock.wifi.ssid", qos: .utility)
    /// 最近一次后台读取的 SSID（自动切换与 UI 使用）
    private(set) var cachedSSID: String?
    /// SSID / 电源 / 链路变化回调（~1s 去抖后，主线程）
    var onSSIDChange: ((String?) -> Void)?
    /// 多播观察者：用于延迟锁屏补锁等事件驱动路径，避免与 onSSIDChange 单槽互相覆盖
    private var ssidChangeObservers: [UUID: (String?) -> Void] = [:]
    private var debounceTask: Task<Void, Never>?
    private var debounceGeneration: UInt64 = 0

    @discardableResult
    func addSSIDChangeObserver(_ observer: @escaping (String?) -> Void) -> UUID {
        let token = UUID()
        ssidChangeObservers[token] = observer
        return token
    }

    func removeSSIDChangeObserver(_ token: UUID) {
        ssidChangeObservers.removeValue(forKey: token)
    }

    override private init() {
        super.init()
        locationManager.delegate = self
        wifiClient.delegate = self
        startWiFiEventMonitoring()
    }

    private func startWiFiEventMonitoring() {
        do {
            try wifiClient.startMonitoringEvent(with: .ssidDidChange)
            try wifiClient.startMonitoringEvent(with: .powerDidChange)
            try wifiClient.startMonitoringEvent(with: .linkDidChange)
        } catch {
            AppLog.error(.app, "wifiEventMonitorFailed", [("error", "\(error)")])
        }
    }

    // MARK: - CWEventDelegate（回调线程不保证主线程）

    nonisolated func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor in self.scheduleSSIDRefresh() }
    }

    nonisolated func powerStateDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor in self.scheduleSSIDRefresh() }
    }

    nonisolated func linkDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor in self.scheduleSSIDRefresh() }
    }

    nonisolated func clientConnectionInterrupted() {
        // 事件会自动重注册；主动重读一次对齐本地状态
        Task { @MainActor in self.scheduleSSIDRefresh() }
    }

    private func scheduleSSIDRefresh() {
        debounceGeneration &+= 1
        let generation = debounceGeneration
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self, self.debounceGeneration == generation else { return }
            self.refreshSSIDCache()
        }
    }

    private func refreshSSIDCache() {
        ssidQueue.async { [weak self] in
            let ssid = Self.readSSIDOnce()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cachedSSID = ssid
                self.onSSIDChange?(ssid)
                for observer in self.ssidChangeObservers.values {
                    observer(ssid)
                }
            }
        }
    }

    /// 后台串行队列读取（测试注入点同样生效）
    private nonisolated static func readSSIDOnce() -> String? {
        if let provider = Self.ssidProvider { return provider() }
        guard let interface = CWWiFiClient.shared().interface() else { return nil }
        return interface.ssid()
    }

    /// 测试注入点：非 nil 时替代真实 CoreWLAN 读取，使门控可确定性构造
    /// （与 SystemInteractionService.displayPoweredOnProvider 同款模式）
    nonisolated(unsafe) static var ssidProvider: (() -> String?)?

    var currentSSID: String? {
        if let provider = Self.ssidProvider { return provider() }
        guard let interface = CWWiFiClient.shared().interface() else {
            throttledLog("wifiSSIDUnavailable", [("reason", "noInterface"), ("detail", "Wi-Fi off or not associated")])
            return nil
        }
        guard let ssid = interface.ssid() else {
            throttledLog("wifiSSIDUnavailable", [("reason", "nilSSID"), ("detail", "check location permission or association")])
            return nil
        }
        return ssid
    }

    /// SSID 读取失败诊断：60 秒限频，避免每秒轮询刷屏（区分 Wi-Fi 未关联与定位权限缺失）
    private var lastLogTime: TimeInterval = 0

    private func throttledLog(_ event: String, _ fields: [(String, String?)] = []) {
        let now = Date().timeIntervalSince1970
        if now - lastLogTime >= 60 {
            lastLogTime = now
            AppLog.debug(.app, event, fields)
        }
    }

    /// 当前定位授权状态（denied / notDetermined 时 UI 给出提示）
    var authorizationStatus: CLAuthorizationStatus { locationManager.authorizationStatus }

    /// 请求定位权限：已授权直接回调；未决弹系统窗；被拒回调 false（由 UI 引导去系统设置）。
    /// completion 在主线程回调，参数为是否已授权。
    @MainActor func requestLocationIfNeeded(completion: @escaping (Bool) -> Void) {
        switch locationManager.authorizationStatus {
        case .authorizedAlways:
            completion(true)
        case .notDetermined:
            pendingCompletions.append(completion)
            locationManager.requestWhenInUseAuthorization()
        default:
            completion(false)
        }
    }

    private var pendingCompletions: [(Bool) -> Void] = []

    /// CLLocationManagerDelegate 回调不保证在主线程到达（协议为 nonisolated，回调线程由 CoreLocation 决定）：
    /// 读取授权状态后统一收敛到主线程修改 `pendingCompletions` 并派发回调，
    /// 与 `requestLocationIfNeeded` 对同一数组的读写在 @MainActor 上串行。
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let granted = manager.authorizationStatus == .authorizedAlways
        Task { @MainActor in
            let callbacks = self.pendingCompletions
            self.pendingCompletions = []
            callbacks.forEach { $0(granted) }
        }
    }
}
