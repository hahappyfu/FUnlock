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

    public init(uuid: UUID, name: String, rssi: Int, manufacture: String? = nil, model: String? = nil, macAddr: String? = nil, isMonitored: Bool = false) {
        self.uuid = uuid
        self.name = name
        self.rssi = rssi
        self.manufacture = manufacture
        self.model = model
        self.macAddr = macAddr
        self.isMonitored = isMonitored
    }

    /// 是否像 Apple Watch：广播名含 watch，或 GATT 型号以 Watch 开头。
    public var isLikelyWatch: Bool {
        name.localizedCaseInsensitiveContains("watch")
            || (model?.localizedCaseInsensitiveContains("watch") == true)
    }

    /// Apple Watch 只有带名称的广播行（model == nil）才能作为绑定候选；
    /// GATT 连接后派生出的型号行使用会轮换的随机身份，不能固化为 advertisementUUID。
    public var isBindableAdvertisementCandidate: Bool {
        !isLikelyWatch || model == nil
    }
}