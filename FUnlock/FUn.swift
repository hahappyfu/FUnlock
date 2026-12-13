import Foundation
@preconcurrency import CoreBluetooth
import os


/// 日志节流器：内部锁保护时间戳字典，消除裸全局可变状态
private final class BLELogThrottler: @unchecked Sendable {
    private let lock = NSLock()
    private var lastTime: [String: Date] = [:]

    /// 距上次记录超过 interval 时返回 true 并更新时间戳
    func shouldLog(key: String, interval: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        if let last = lastTime[key], now.timeIntervalSince(last) < interval { return false }
        lastTime[key] = now
        return true
    }
}

private let bleLogThrottler = BLELogThrottler()
func throttledBleLog(_ key: String, interval: TimeInterval = 1.0,
                     _ event: String, _ fields: @autoclosure () -> [(String, String?)] = []) {
    guard bleLogThrottler.shouldLog(key: key, interval: interval) else { return }
    AppLog.debug(.ble, event, fields())
}

/// BLE 服务/特征 UUID 命名空间
enum BLEUUIDs {
    static let deviceInformation = CBUUID(string: "180A")
    static let manufacturerName = CBUUID(string: "2A29")
    static let modelName = CBUUID(string: "2A24")
    static let exposureNotification = CBUUID(string: "FD6F")
}

/// 蓝牙事件回调协议：所有回调均涉及 UI 更新、通知或主线程状态机
/// （AppDelegate 的 manager.onDeviceDiscovered 等），故协议层隔离到主 actor。
/// 设备事件（newDevice/updateDevice/removeDevice）统一携带不可变纯值 `DeviceSnapshot`，
/// 由派发方在 `lock` 保护下调用 `Device.toSnapshot(isMonitored:)` 生成，杜绝堆引用跨 Actor 共享。
/// FUn 内部派发时统一通过 `Task { @MainActor [weak self] in ... }` 跨回主线程。
@MainActor
protocol FUnDelegate: AnyObject {
    func newDevice(device: DeviceSnapshot)
    func updateDevice(device: DeviceSnapshot)
    func removeDevice(device: DeviceSnapshot)
    func updateRSSI(rssi: Int?, active: Bool)
    func updatePresence(presence: Bool, reason: String)
    func bluetoothPowerWarn()
    func bluetoothPowerRecovered()
    func onDeviceApproached()
    func devicePairingMayHaveExpired()
    func deviceAdvertisementStale()
}

extension FUnDelegate {
    func bluetoothPowerRecovered() {}
    func devicePairingMayHaveExpired() {}
    func deviceAdvertisementStale() {}
}

/// BLE 中央管理器（协调 Facade）。
/// 状态机细节拆分：锁定时延/心跳/信号超时见 `FUnLockCoordinator.swift`，
/// 信号处理/在场判定/共享状态快照见 `FUnSignalProcessor.swift`。
/// 线程契约（@unchecked Sendable 依据）：
/// - CBCentralManager 回调与设备扫描在串行 `bleQueue` 上执行，跨线程共享状态
///   （devices / monitoredUUID / presence / pipeline 等）统一由 `lock`（UnfairLock）保护；
///   同一把 `lock` 传入 BLEScanner / BLEPeripheralHandler，三方在锁内直接读写共享字段
///   以保持 startMonitor / unbindAllState 等跨对象复位的原子性；
/// - lockRSSI / unlockRSSI / thresholdRSSI / devices / monitoredUUID 经 computed 访问器自动走 lock
///   （UnfairLock 不可重入，锁内上下文须直接读 `_lockRSSI` / `_unlockRSSI` 私有存储或 scanner 裸字段）；
/// - Timer 统一注册在主 RunLoop；invalidate 必须在其注册线程执行——置换路径
///   在锁内取引用并清空字段，invalidate 派发回主线程（fire block 内自停直接主线程调用）；
/// - 向 `delegate`（@MainActor 协议）的派发统一走 `Task { @MainActor [weak self] }` 跨回主线程。
class FUn: NSObject, @unchecked Sendable, BLEScannerHost {
    static let UNLOCK_DISABLED = SignalHysteresisEngine.unlockDisabled
    static let LOCK_DISABLED = SignalHysteresisEngine.lockDisabled
    let bleQueue = DispatchQueue(label: "com.funlock.ble")
    let lock = UnfairLock()
    private(set) var scanner: BLEScanner!
    var centralMgr: CBCentralManager! { scanner.centralMgr }
    /// 设备字典：主线程 UI 读 / bleQueue 锁内读写，computed 访问器自带锁
    /// （UnfairLock 不可重入，锁内上下文须直访 `scanner.devices` 裸存储）
    var devices: [UUID: Device] {
        get { lock.withLock { scanner.devices } }
        set { lock.withLock { scanner.devices = newValue } }
    }
    private weak var _delegate: FUnDelegate?
    var delegate: FUnDelegate? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }
    private(set) var _inputMonitor: InputActivityMonitor?
    var inputMonitor: InputActivityMonitor? {
        get { lock.withLock { _inputMonitor } }
        set { lock.withLock { _inputMonitor = newValue } }
    }

    /// 用户是否有输入活动（nil-safe，线程安全）
    var isUserInputActive: Bool {
        inputMonitor?.isActive == true
    }

    /// 距上次输入事件的秒数（无监测器时视为无穷大：不启用余温保护）
    var userIdleSeconds: TimeInterval {
        inputMonitor?.idleSeconds ?? .infinity
    }

    /// 监控设备 UUID：主线程写（绑定/解绑）/ bleQueue 读，computed 访问器自带锁
    /// （UnfairLock 不可重入，锁内上下文须直访 `scanner.monitoredUUID` 裸存储）
    var monitoredUUID: UUID? {
        get { lock.withLock { scanner.monitoredUUID } }
        set { lock.withLock { scanner.monitoredUUID = newValue } }
    }
    var presence = false
    /// 解锁阈值（dBm）：主线程写（设置界面）/ bleQueue 判定读，统一走 lock 保护的私有存储——
    /// computed getter/setter 自带锁，外部裸读写无需改调用点。
    /// 注意：UnfairLock 不可重入，锁内上下文直接访问 `_unlockRSSI`（如 scannerPollingContext）。
    var unlockRSSI: Int {
        get { lock.withLock { _unlockRSSI } }
        set { lock.withLock { _unlockRSSI = newValue } }
    }
    private(set) var _unlockRSSI = -60
    /// 锁定阈值（dBm）：与 unlockRSSI 同模式，computed 访问器自带锁（锁内用 `_lockRSSI`）
    var lockRSSI: Int {
        get { lock.withLock { _lockRSSI } }
        set {
            lock.withLock { _lockRSSI = newValue }
            if newValue == Self.LOCK_DISABLED {
                cancelHeartbeat()
                scheduler.cancel(.lockConfirm)
            }
        }
    }
    private(set) var _lockRSSI = -80
    private(set) var _proximityTimeout = 15.0
    var proximityTimeout: TimeInterval {
        get { lock.withLock { _proximityTimeout } }
        set { lock.withLock { _proximityTimeout = newValue } }
    }
    private(set) var _signalTimeout = 60.0
    var signalTimeout: TimeInterval {
        get { lock.withLock { _signalTimeout } }
        set { lock.withLock { _signalTimeout = newValue } }
    }
    private var powerWarn = true
    /// 上次断电告警时间：同一分钟内的重复断电不反复弹窗
    private var lastPowerWarnTime = Date.distantPast
    /// 设备发现入库的最低信号门限（AppDelegate 从偏好写入；读写转发到 BLEScanner 并统一走 lock，
    /// 修复此前独立存储导致偏好写入被丢弃、扫描侧仍用默认值的问题）。
    /// 默认 -100：与最低可配置解锁阈值（-100）对齐——此前默认 -90 会导致解锁阈值放宽到 -100 时
    /// 可解锁设备先被列表门限过滤、永不出现
    var thresholdRSSI: Int {
        get { lock.withLock { scanner.thresholdRSSI } }
        set { lock.withLock { scanner.thresholdRSSI = newValue } }
    }
    // 管道状态 (替代旧的散装字段)
    var pipeline = SignalPipeline()
    var effectiveRSSI: Double = -60.0
    var displayRSSI: Double = -60.0
    /// 预唤醒 EMA：时间常数 1.0s，响应速度与采样率无关（主动扫描 0.5s 间隔 α≈0.39，与旧双驱动等效速度持平）
    var smoothedRSSIValue: Double = -100.0
    var smoothedLastUpdate: Date?
    static let preWakeEMATau: TimeInterval = 1.0
    var currentSmoothedRSSI: Double { lock.withLock { smoothedRSSIValue } }
    var lastReceiveTime: Date = Date()
    var lastSignalAnomalous: Bool = false
    // 单一底层调度器：收编 heartbeat / lockConfirm / signalTimeout / activePoll / connectTimeout / deviceExpiry
    private var _scheduler: LiveDeadlineScheduler?
    var scheduler: LiveDeadlineScheduler { _scheduler! }
    /// L0 保活续期回调（在 scheduler 触发 `.keepAliveRenew` 时派发至主线程）
    var onKeepAliveRenew: (@MainActor () -> Void)?
    var lastHeartbeatInterval: TimeInterval = 2.0
    var signalLostCount: Int = 0
    // 冷静期：解锁后短时间内不触发锁定，防止振荡
    var lastProximityEventTime: Date = .distantPast
    /// 近场 approach 回调节流：重复采样不重复派发主线程任务
    var lastApproachDispatchTime: Date = .distantPast
    let proximityGracePeriod: TimeInterval = 5.0
    // 锁屏计时器结算守卫（共享 lock 保护）：启动时间、启动前轮询间隔、是否已延长一次
    var lockTimerStartedAt: Date = .distantPast
    var pollIntervalBeforeLockTimer: TimeInterval = 2.0
    var lockTimerExtended = false
    /// 本次锁确认的计划时长（用于信号加深时动态缩短定时器）
    var lockTimerDuration: TimeInterval = 0
    /// 本次锁确认是否由 BLE 断连触发（跳过输入余温、断连期间忽略陈旧信号值）
    var lockTimerStartedByDisconnect = false
    /// 断连确认期间跳过输入余温保护（真实离开时不应被键鼠余温拦住）
    var lockTimerBypassInputWarm = false
    /// 真实 BLE 采样时间戳与监控起始时间（不受 lockOnIdle 键鼠活跃复位影响），
    /// 用于检测绑定设备长期完全无信号（如 macOS 解除配对导致随机地址轮换、旧 UUID 失效）
    var lastRealSampleTime: Date?
    private var sleepSampleBaseline: Date?
    var isWaitingForPostSleepSample: Bool {
        lock.withLock {
            guard let sleepSampleBaseline else { return false }
            return (lastRealSampleTime ?? .distantPast) <= sleepSampleBaseline
        }
    }
    func markSystemSleep() { lock.withLock { sleepSampleBaseline = Date() } }
    func invalidateStalePresenceOnWake() {
        lock.withLock {
            if let sleepSampleBaseline, (lastRealSampleTime ?? .distantPast) <= sleepSampleBaseline {
                presence = false
            }
            sleepSampleBaseline = nil
        }
    }
    /// advertisementOnly 长期无样本提示只派发一次；真实样本到达后复位。
    var advertisementStaleNotified = false
    /// UI 信号陈旧上报去重：同一段失联只派发一次 signalStale；真实样本到达后复位。
    var signalStaleReported = false
    var monitorStartedAt: Date = Date()
    /// 近场断连标记：断连前信号高于锁定阈值（链路闪断/身份轮换）时置位。
    /// 置位期间冻结有效信号衰减，避免合成衰减把在场的强信号"算"到锁定阈值以下；
    /// 真实离场由信号超时链（3 次 × signalTimeout）兜底，任何真实采样或 startMonitor 清除。
    var nearFieldLinkLoss = false

    /// 绑定设备持续无真实 BLE 样本超过该阈值后，提示用户检查蓝牙配对并手动重新绑定
    static let pairingExpiredThreshold: TimeInterval = 180.0

    /// 纯判断：已绑定设备是否长时间未收到任何真实 BLE 采样（不静默自动重绑，仅用于触发用户提示）
    static func isPairingLikelyExpired(
        monitoredUUID: UUID?,
        lastRealSampleTime: Date?,
        monitorStartedAt: Date,
        now: Date,
        threshold: TimeInterval = pairingExpiredThreshold
    ) -> Bool {
        guard monitoredUUID != nil else { return false }
        let baseline = lastRealSampleTime ?? monitorStartedAt
        return now.timeIntervalSince(baseline) >= threshold
    }

    func scanForPeripherals() {
        scanner.scanForPeripherals()
    }

    func startScanning() {
        scanner.startScanning()
    }

    func stopScanning() {
        scanner.stopScanning()
    }

    func stopAllScanning() {
        scanner.stopAllScanning()
    }

    func setPassiveMode(_ mode: Bool) {
        scanner.setPassiveMode(mode)
    }

    /// 当前绑定是否应使用广播采样：全局被动模式或 Apple Watch 绑定策略。
    var isAdvertisementOnly: Bool {
        lock.withLock {
            scanner.passiveMode || scanner.monitoredBinding?.transport == .advertisementOnly
        }
    }

    func startMonitor(uuid: UUID) {
        startMonitor(binding: DeviceBinding(
            advertisementUUID: uuid,
            connectionUUID: uuid,
            displayName: "",
            transport: .activePreferred
        ))
    }

    func startMonitor(binding: DeviceBinding) {
        // 共享状态复位在锁内原子完成；所有调度器截止时间在锁外统一取消（scheduler 自带锁，零重入）
        let oldPeripheral: CBPeripheral? = lock.withLock {
            let old = scanner.monitoredBinding?.advertisementUUID != binding.advertisementUUID ? scanner.monitoredPeripheral : nil

            // 重置所有共享状态
            scanner.monitoredBinding = binding
            scanner.monitoredUUID = binding.advertisementUUID
            // 已绑定设备直接进入监控态；scanMode 只属于用户手动「更换设备」的发现流程。
            // 若此处置 true，绑定设备长期无信号时会永久停留在发现模式（连接所有周边设备）。
            scanner.scanMode = false
            // presence 不强制置 true：绑定后须信号实际达到解锁阈值（checkProximity）才标记在场，
            // 避免"设备从未靠近"（如忘带手表）时因 presence 残留触发锁屏
            presence = false
            scanner.monitoredPeripheral = nil
            scanner.handler.stableCount = 0
            scanner.handler.activePollInterval = 2.0
            scanner.handler.lastEstimatedRSSI = 0
            scanner.handler.lastReadAt = 0
            signalLostCount = 0
            pipeline.reset()
            let now = Date()
            lastReceiveTime = now
            lastRealSampleTime = nil
            advertisementStaleNotified = false
            signalStaleReported = false
            monitorStartedAt = now
            effectiveRSSI = -60.0
            displayRSSI = -60.0
            smoothedRSSIValue = -100.0
            smoothedLastUpdate = nil
            lockTimerStartedAt = .distantPast
            lockTimerExtended = false
            lockTimerDuration = 0
            lockTimerStartedByDisconnect = false
            lockTimerBypassInputWarm = false
            var monitored: Set<UUID> = [binding.advertisementUUID]
            if binding.transport == .activePreferred, let connectionUUID = binding.connectionUUID {
                monitored.insert(connectionUUID)
            }
            scanner.monitoredUUIDs = monitored
            nearFieldLinkLoss = false
            return old
        }

        scheduler.cancel(.activePoll)
        scheduler.cancel(.peripheralConnectTimeout)
        scheduler.cancel(.signalTimeout)
        scheduler.cancel(.signalStale)
        scheduler.cancel(.pairingCheck)
        scheduler.cancel(.lockConfirm)
        scheduler.cancel(.heartbeat)

        scanner.handler.resetConnectionPolicy()
        resetSignalTimer()
        resetSignalStaleTimer()
        if binding.transport == .activePreferred {
            schedulePairingCheck()
        }
        cancelHeartbeat()

        // BLE 操作在锁外（CBCentralManager 在 bleQueue 执行）
        if let p = oldPeripheral {
            centralMgr.cancelPeripheralConnection(p)
        }

        guard binding.transport == .activePreferred else {
            // 广播模式只靠 scanForPeripherals 的 advertisement，绝不 retrieve/connect。
            scanForPeripherals()
            return
        }

        let connectionUUID = binding.connectionUUID ?? binding.advertisementUUID
        let known = centralMgr.retrievePeripherals(withIdentifiers: [connectionUUID])
        if let peripheral = known.first {
            AppLog.debug(.ble, "foundKnownPeripheral", [("id", "\(peripheral.identifier)"), ("state", "\(peripheral.state.rawValue)")])
            lock.withLock { scanner.monitoredPeripheral = peripheral }
            if peripheral.state == .disconnected {
                centralMgr.connect(peripheral, options: nil)
            } else if peripheral.state == .connected {
                // 系统级已连接（如应用重启后）：复用连接回调完成激活，避免永久等待重连
                scanner.handler.centralManager(centralMgr, didConnect: peripheral)
            }
        }

        scanForPeripherals()
    }

    func invalidateAllTimers() {
        scheduler.cancel(.signalTimeout)
        scheduler.cancel(.signalStale)
        scheduler.cancel(.pairingCheck)
        scheduler.cancel(.lockConfirm)
        scheduler.cancel(.heartbeat)
        lock.withLock {
            lockTimerStartedAt = .distantPast
            lockTimerExtended = false
            lockTimerDuration = 0
            lockTimerStartedByDisconnect = false
            lockTimerBypassInputWarm = false
        }
        scanner?.handler.invalidateAllTimers()
    }

    func invalidateAllDeviceTimers() { scanner?.invalidateAllDeviceTimers() }
    func resetScanTimer(device: Device) { scanner.resetScanTimer(device: device, timeout: signalTimeout) }
    func connectMonitoredPeripheral() { scanner.handler.connectMonitoredPeripheral() }

    override init() {
        super.init()
        let btAuth = CBManager.authorization
        AppLog.info(.ble, "initBLEScanner", [("btAuth", "\(btAuth.rawValue)")])
        _scheduler = LiveDeadlineScheduler { [weak self] id, scheduledAt in
            self?.handleScheduledDeadline(id, scheduledAt: scheduledAt)
        }
        scanner = BLEScanner(queue: bleQueue, lock: lock, host: self)
    }

    func updateSmoothedRSSIForTesting(_ value: Double) {
        lock.withLock {
            smoothedRSSIValue = value
            effectiveRSSI = value
        }
    }

    func applyNegativeHint(_ source: NegativeHintSource) {
        let state = lock.withLock { () -> (monitored: Bool, present: Bool, peripheral: CBPeripheral?, passive: Bool) in
            let monitored = scanner.monitoredUUID != nil
            guard monitored, presence,
                  !scanner.passiveMode,
                  scanner.monitoredBinding?.transport != .advertisementOnly else {
                return (monitored, presence, scanner.monitoredPeripheral, scanner.passiveMode)
            }
            if scanner.handler.activePollInterval > 0.5 {
                scanner.handler.activePollInterval = 0.5
                scanner.handler.stableCount = 0
            }
            return (true, true, scanner.monitoredPeripheral, scanner.passiveMode)
        }
        guard state.monitored, state.present else { return }
        if (state.peripheral?.state == .connected && !state.passive) || state.peripheral == nil {
            scheduler.scheduleAfter(.activePoll, interval: 0.5)
        }
        if let peripheral = state.peripheral, peripheral.state == .connected {
            bleQueue.async { peripheral.readRSSI() }
        }
        AppLog.debug(.ble, "negativeHintApplied", [("source", source.rawValue)])
    }

    private func handleScheduledDeadline(_ id: DeadlineID, scheduledAt: Date) {
        switch id {
        case .signalTimeout:
            handleSignalTimeoutTick()
        case .signalStale:
            handleSignalStaleTick()
        case .pairingCheck:
            handlePairingCheckTick()
        case .heartbeat:
            handleHeartbeatTick()
        case .lockConfirm:
            handleLockTimerFire(scheduledAt: scheduledAt)
        case .activePoll:
            scanner.handler.handleActivePollTick()
        case .peripheralConnectTimeout:
            scanner.handler.handleConnectionTimeout(scheduledAt: scheduledAt)
        case .deviceExpiry(let uuid):
            scanner.handleDeviceExpiry(uuid: uuid, scheduledAt: scheduledAt)
        case .keepAliveRenew:
            let handler = lock.withLock { onKeepAliveRenew }
            if let handler {
                Task { @MainActor in handler() }
            }
        default:
            break
        }
    }
}

// MARK: - BLEScannerHost

extension FUn {
    func scanner(_ scanner: BLEScanner, didSampleMonitoredRSSI rssi: Int) {
        updateMonitoredPeripheral(rssi)
    }

    func scannerDidDisconnectMonitored(_ scanner: BLEScanner) {
        let snapshot = lock.withLock {
            signalLostCount = 0
            return (effectiveRSSI, _unlockRSSI, _lockRSSI, presence)
        }
        // 断连不等于离场：只有断连前信号已跌破锁定阈值才启动快锁；
        // 近场闪断（链路抖动/手表身份轮换）冻结衰减交给信号超时链兜底，避免 -55 强信号误锁
        guard snapshot.3, snapshot.2 != Self.LOCK_DISABLED else { return }
        let lockThreshold = SignalHysteresisEngine.resolvedLockThreshold(unlockRSSI: snapshot.1, lockRSSI: snapshot.2)
        let shouldQuickLock = SignalHysteresisEngine.shouldStartDisconnectLock(
            preDisconnectRSSI: snapshot.0, lockThreshold: lockThreshold)
        lock.withLock { nearFieldLinkLoss = !shouldQuickLock }
        guard shouldQuickLock else {
            AppLog.info(.lock, "nearFieldLinkLossHold", [
                ("preEff", String(format: "%.1f", snapshot.0)),
                ("threshold", "\(lockThreshold)"),
            ])
            return
        }
        let timeout = SignalHysteresisEngine.disconnectLockTimeout(
            preDisconnectRSSI: snapshot.0,
            unlockRSSI: snapshot.1
        )
        startDisconnectLockTimer(preDisconnectRSSI: snapshot.0, timeout: timeout)
    }

    func scannerDidPowerOn(_ scanner: BLEScanner) {
        // 恢复供电后重置告警资格，并通知宿主清除已投递的蓝牙关闭通知；
        // 真正告警仍由 scannerDidPowerOff 的 60s 限频控制
        lock.withLock { powerWarn = true }
        let (isActivePreferred, hasMonitored) = lock.withLock {
            (scanner.monitoredBinding?.transport == .activePreferred, scanner.monitoredUUID != nil)
        }
        if hasMonitored {
            if isActivePreferred { schedulePairingCheck() }
            // 重新供电后重启信号超时/失联检查链，否则监控设备可能再无兜底判定
            resetSignalTimer()
            resetSignalStaleTimer()
        }
        Task { @MainActor [weak self] in
            self?.delegate?.bluetoothPowerRecovered()
        }
    }

    func scannerDidPowerOff(_ scanner: BLEScanner) {
        invalidateAllTimers()
        let now = Date()
        let shouldWarn: Bool = lock.withLock {
            presence = false
            guard powerWarn, now.timeIntervalSince(lastPowerWarnTime) >= 60 else { return false }
            lastPowerWarnTime = now
            powerWarn = false
            return true
        }
        if shouldWarn {
            Task { @MainActor [weak self] in
                self?.delegate?.bluetoothPowerWarn()
            }
        }
    }

    /// 轮询自适应上下文：卡尔曼估计 + 是否处于快速轮询接近窗口。
    /// 三段式判定（对齐重构前语义）：
    /// 1. 解锁开启：走近方向的解锁爬升区 [stair-window, stair) 即启用快速轮询——
    ///    用户从远处走回时若只按锁定阈值触发，爬升区用 8s 慢采样会出现"走到面前等几十秒"；
    /// 2. 解锁禁用但锁定阈值有效：按锁定阈值判定接近窗口；
    /// 3. 两者皆禁用：不做快速轮询。
    func scannerPollingContext(_ scanner: BLEScanner) -> BLEScanner.PollingContext {
        let (k, near) = lock.withLock {
            // 注意：锁内只能读私有阈值存储并内联派生（unlockStairThreshold 等 computed 属性
            // 内部会取锁，UnfairLock 不可重入，不能嵌套调用）
            let isNear: Bool
            if _unlockRSSI != Self.UNLOCK_DISABLED {
                let trigger = SignalHysteresisEngine.offsetSetting("preUnlockTrigger", default: Self.defaultPreUnlockTrigger)
                let stair = max(-100, _unlockRSSI - trigger)
                let nearClimb = SignalHysteresisEngine.isNearThreshold(effectiveRSSI, threshold: Double(stair))
                let lockThreshold = SignalHysteresisEngine.resolvedLockThreshold(unlockRSSI: _unlockRSSI, lockRSSI: _lockRSSI)
                let nearLock = _lockRSSI == Self.LOCK_DISABLED
                    ? false
                    : SignalHysteresisEngine.isNearThreshold(effectiveRSSI, threshold: Double(lockThreshold))
                isNear = nearClimb || nearLock
            } else if _lockRSSI != Self.LOCK_DISABLED {
                isNear = SignalHysteresisEngine.isNearThreshold(effectiveRSSI, threshold: Double(_lockRSSI))
            } else {
                isNear = false
            }
            return (pipeline.kalmanEstimate, isNear)
        }
        return BLEScanner.PollingContext(kalman: k, nearThreshold: near)
    }

    func scannerDeviceScanTimeout(_ scanner: BLEScanner) -> TimeInterval {
        signalTimeout
    }

    /// 监控设备信号是否仍在活跃窗口内（maxAge 内收到过真实 BLE 广播/readRSSI）。
    /// 使用 lastRealSampleTime 而非 lastReceiveTime，避免 lockOnIdle 键鼠活跃伪造「仍有信号」。
    func isDeviceSignalAlive(now: Date = Date(), maxAge: TimeInterval = 15.0) -> Bool {
        guard let last = lock.withLock({ lastRealSampleTime }) else { return false }
        return now.timeIntervalSince(last) <= maxAge
    }

    var bleDelegate: FUnDelegate? {
        delegate
    }
}
