import Foundation

/// 设备不可变纯值快照：跨线程 / 跨 Actor 传递与 UI 消费的唯一形态。
/// 由 `Device.toSnapshot(isMonitored:)` 生成，替代引用类型跨并发域共享。
public struct DeviceSnapshot: Sendable, Identifiable, Hashable, Equatable {
    public var id: UUID { uuid }
    public let uuid: UUID
    public let name: String
    public let rssi: Int
    public let manufacture: String?
    public let model: String?
    /// LE 厂商解析出的 MAC 地址（若可得），供设备列表副标题展示
    public let macAddr: String?
    public let isMonitored: Bool
    /// 首次广播发现时是否有可读名称；GATT 读取不会改写此来源标记。
    public let wasAdvertisedWithName: Bool

    public init(uuid: UUID, name: String, rssi: Int, manufacture: String? = nil, model: String? = nil, macAddr: String? = nil, isMonitored: Bool = false, wasAdvertisedWithName: Bool = false) {
        self.uuid = uuid
        self.name = name
        self.rssi = rssi
        self.manufacture = manufacture
        self.model = model
        self.macAddr = macAddr
        self.isMonitored = isMonitored
        self.wasAdvertisedWithName = wasAdvertisedWithName
    }

    /// 是否像 Apple Watch：广播名含 watch，或 GATT 型号以 Watch 开头。
    public var isLikelyWatch: Bool {
        name.localizedCaseInsensitiveContains("watch")
            || (model?.localizedCaseInsensitiveContains("watch") == true)
    }

    /// Apple Watch 只有首次广播带可读名称的行才能作为绑定候选；
    /// GATT 连接后派生出的型号行即使后来填了 model，也保留不可绑定标记。
    public var isBindableAdvertisementCandidate: Bool {
        !isLikelyWatch || wasAdvertisedWithName
    }
}
