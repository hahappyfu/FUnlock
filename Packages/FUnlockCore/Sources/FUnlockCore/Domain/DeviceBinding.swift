import Foundation

/// 设备绑定的传输策略：
/// - advertisementOnly：只用广播 RSSI，不建立 BLE 连接（Apple Watch 默认）
/// - activePreferred：优先主动连接；连接失败时仅运行时降级为广播采样
public enum DeviceTransportPolicy: String, Codable, Sendable, Equatable {
    case advertisementOnly
    case activePreferred
}

/// 设备绑定记录：advertisementUUID 是稳定广播身份，connectionUUID 只是可选连接句柄。
/// 任何连接地址变化都不能覆盖 advertisementUUID。
public struct DeviceBinding: Codable, Equatable, Sendable {
    public let advertisementUUID: UUID
    public var connectionUUID: UUID?
    public let displayName: String
    public let model: String?
    public let manufacturer: String?
    public let transport: DeviceTransportPolicy
    public let boundAt: Date

    public init(advertisementUUID: UUID, connectionUUID: UUID? = nil,
                displayName: String, model: String? = nil, manufacturer: String? = nil,
                transport: DeviceTransportPolicy, boundAt: Date = Date()) {
        self.advertisementUUID = advertisementUUID
        self.connectionUUID = connectionUUID
        self.displayName = displayName
        self.model = model
        self.manufacturer = manufacturer
        self.transport = transport
        self.boundAt = boundAt
    }
}
