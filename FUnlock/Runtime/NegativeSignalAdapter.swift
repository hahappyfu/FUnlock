import Foundation
import CoreAudio
import Network

/// 负向快采传感器适配器：监听耳机/默认音频输出设备变更与网络路径变化，
/// 在不开启持续高频扫描的前提下，触发 `NegativeHintSource` 加速 BLE `.activePoll`。
@MainActor
final class NegativeSignalAdapter {
    /// 网络路径快照签名：仅当状态/可用接口集合/费用或受限属性真正变化时才视为网络切换，
    /// 过滤 macOS 后台 AWDL/utun/DNS 周期性路由刷新导致的 5 秒一次假 networkChanged 风暴。
    struct NetworkPathSignature: Equatable, Sendable {
        let status: String
        let interfaces: [String]
        let isExpensive: Bool
        let isConstrained: Bool

        init(status: String, interfaces: [String], isExpensive: Bool, isConstrained: Bool) {
            self.status = status
            self.interfaces = interfaces.sorted()
            self.isExpensive = isExpensive
            self.isConstrained = isConstrained
        }

        init(path: NWPath) {
            let statusStr: String
            switch path.status {
            case .satisfied: statusStr = "satisfied"
            case .unsatisfied: statusStr = "unsatisfied"
            case .requiresConnection: statusStr = "requiresConnection"
            @unknown default: statusStr = "unknown"
            }
            var types: [String] = []
            if path.usesInterfaceType(.wifi) { types.append("wifi") }
            if path.usesInterfaceType(.wiredEthernet) { types.append("wiredEthernet") }
            if path.usesInterfaceType(.cellular) { types.append("cellular") }
            if path.usesInterfaceType(.loopback) { types.append("loopback") }
            if path.usesInterfaceType(.other) { types.append("other") }
            self.init(
                status: statusStr,
                interfaces: types,
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained
            )
        }
    }

    static let networkHintCooldown: TimeInterval = 10.0

    private let onHint: @MainActor (NegativeHintSource) -> Void
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "com.funlock.negativeHintMonitor", qos: .utility)
    private var lastNetworkSignature: NetworkPathSignature?
    private var lastNetworkEmitAt: Date = .distantPast
    private var lastAudioDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var audioListenerBlock: AudioObjectPropertyListenerBlock?
    private let systemAudioObject = AudioObjectID(kAudioObjectSystemObject)
    private var audioPropertyAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    init(onHint: @escaping @MainActor (NegativeHintSource) -> Void) {
        self.onHint = onHint
    }

    deinit {
        pathMonitor?.cancel()
    }

    func start() {
        startNetworkMonitor()
        startAudioOutputMonitor()
    }

    func stop() {
        pathMonitor?.cancel()
        pathMonitor = nil
        lastNetworkSignature = nil
        lastNetworkEmitAt = .distantPast
        if let block = audioListenerBlock {
            audioListenerBlock = nil
            AudioObjectRemovePropertyListenerBlock(
                systemAudioObject,
                &audioPropertyAddress,
                DispatchQueue.main,
                block
            )
        }
    }

    func emit(_ source: NegativeHintSource) {
        onHint(source)
    }

    func handleNetworkPathSignature(_ signature: NetworkPathSignature, now: Date = Date()) {
        guard let previous = lastNetworkSignature else {
            lastNetworkSignature = signature
            return
        }
        guard signature != previous else { return }
        lastNetworkSignature = signature
        guard now.timeIntervalSince(lastNetworkEmitAt) >= Self.networkHintCooldown else { return }
        lastNetworkEmitAt = now
        emit(.networkChanged)
    }

    private func startNetworkMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        lastNetworkSignature = nil
        lastNetworkEmitAt = .distantPast
        monitor.pathUpdateHandler = { [weak self] path in
            let signature = NetworkPathSignature(path: path)
            Task { @MainActor [weak self] in
                self?.handleNetworkPathSignature(signature)
            }
        }
        monitor.start(queue: monitorQueue)
        pathMonitor = monitor
    }

    private func startAudioOutputMonitor() {
        guard audioListenerBlock == nil else { return }
        lastAudioDeviceID = readDefaultOutputDeviceID()
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let current = self.readDefaultOutputDeviceID()
                defer { self.lastAudioDeviceID = current }
                if self.lastAudioDeviceID != AudioObjectID(kAudioObjectUnknown) && current != self.lastAudioDeviceID {
                    self.emit(.audioOutputDisconnected)
                }
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            systemAudioObject,
            &audioPropertyAddress,
            DispatchQueue.main,
            block
        )
        if status == noErr {
            audioListenerBlock = block
        }
    }

    private func readDefaultOutputDeviceID() -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        _ = AudioObjectGetPropertyData(systemAudioObject, &audioPropertyAddress, 0, nil, &size, &deviceID)
        return deviceID
    }
}
