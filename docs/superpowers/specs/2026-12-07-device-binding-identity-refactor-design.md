# FUnlock 设备绑定身份重构设计（B 方案）

**Date:** 2026-12-07
**Status:** Draft for review

## 1. Intent & Why

用户要求：**设备绑定一次后永久有效，不因 Apple Watch 更换 BLE 地址而丢失，也不能静默绑到附近的他人手表。**

现状问题：

- 绑定只持久化 `device`（`CBPeripheral.identifier` UUID）和 `deviceName`（[FUnManager.swift:579](FUnlock/FUnManager.swift:579)）。
- Apple Watch 存在多个 BLE 身份：一个带名称的稳定广播身份（本机实测 `9110EB8B-C17C-44A5-9B18-D092B0CD9E00`，名称「傅苹果的Apple Watch」，广播数据 `4c001005289800921b`，RSSI -33～-44 dBm），以及会变化的可连接身份。App 把当前可连接 UUID 当成了“设备本身”。
- 连接超时后，旧版把该 UUID 判为丢失并静默自动重绑，在办公室会绑到同事的 Apple Watch Series 10 / Watch7,17。
- 1536 版本移除静默重绑后，又出现“手表还在旁边但永久显示 -- dBm / 无信号”，因为绑定指向的旧连接 UUID 已不存在。

本设计把“设备身份”和“连接句柄”拆成两层：**绑定永久指向稳定广播身份；连接地址只是可选加速通道，永不覆盖绑定身份。**

## 2. Goals

- 绑定一次后，Apple Watch 的广播身份 `9110EB8B...` 持续匹配，RSSI 持续更新；本机已实测该 UUID 跨 2026-12-06 13:55 → 2026-12-07 10:44 一直存在（含一次 Mac 重启）。其他 BLE 设备沿用现有主动连接模式；其广播 UUID 若不稳定，走提示迁移，不承诺永久广播身份。
- Apple Watch 默认使用广播被动采样，不主动建立 BLE 连接，避免连接超时把设备判为丢失。
- 绑定记录中包含设备类型/传输策略；主动连接失败时自动降级为广播模式，而不是换设备。
- 不静默绑定任何未确认的 Apple Watch；如果未来广播身份真的变化，只提示用户，不自动切换。
- 兼容旧配置，并提供一次性迁移提示。

## 3. Non-goals

- 不增加 watchOS 配套 App、iOS App 或新的多设备同时监测能力。
- 不改变 RSSI 滤波、解锁/锁定阈值、密码注入、状态机判定逻辑。
- 不试图用广告 payload 做密码学身份认证；BLE 中继攻击边界仍按 README 的既有安全边界处理。

## 4. Anti-goals

- 静默绑定附近任意 `Watch*` 设备。
- 用会变化的连接 UUID 作为绑定主键。
- 在无真实采样的断流期间继续显示旧 RSSI 或旧“信号良好”。

## 5. Evidence

探测工具（只读，不修改产品）在 2026-12-07 10:34–10:37 观察到：

- `9110EB8B-C17C-44A5-9B18-D092B0CD9E00` 名称 `傅苹果的Apple Watch`，广播数据每次均为 `4c001005289800921b`，RSSI -33～-44 dBm，约每 3–6 秒出现一次。
- 同一时段 App 当前绑定的是 `CAD7A334-5D99-05CC-D22B-3E26D6EC2EEE`，探针日志中找不到该 UUID 的广播；App 从 10:11:45 起无样本。
- 同时 App 自身日志在 10:33–10:44 持续出现 `didDiscover name="傅苹果的Apple Watch" rssi=-35~-74 inList=false`：手表就在旁边持续广播，只是因为 UUID 不在 `monitoredUUIDs` 里被当成非目标丢弃。这直接证明“无信号”是绑定身份不匹配，不是手表离开。
- 旧日志中 `9110` 从 2026-12-06 13:55 一直使用到 2026-12-07 08:29；当天 08:33–09:53 `autoRebindMonitoredDevice` 却切到了 `FAA45C89`、`F42EA805`、`64B910F2`、`31CD83B5`、`CAD7A334` 等多个其他 UUID，其中至少包含名称不同的其他手表。
- 结论：`9110` 是稳定的广播身份；`CAD7A334` 等是连接/身份轮换后的句柄。旧架构把两者混为一谈。

## 6. Approaches Considered

### A. 最小修复：只给 Apple Watch 打开被动模式

- 保留现有单 UUID 结构；在设备选择时根据名称/型号给 Apple Watch 设置 `passiveMode`，不连接。
- 优点：改动小，能解决当前 `9110` 广播稳定、连接超时的问题。
- 缺点：如果广播 UUID 真的变化，绑定仍会失效；旧配置里的错误 UUID 也没有迁移路径；不能从根本上表达“身份 vs 连接句柄”。

### B. 绑定身份重构（Selected）

- 新增 `DeviceBinding` 值类型，持久化 `advertisementUUID`（主键）+ 可选 `connectionUUID` + 设备信息 + 传输策略。
- `BLEScanner` 用 `advertisementUUID` 匹配广播并更新 RSSI；只有 `activePreferred` 策略才尝试连接。
- Apple Watch 选择时固定为 `advertisementOnly`；连接失败时自动降级为广播模式，不换设备。
- 旧配置做一次性迁移；迁移失败/旧 UUID 不可见时提示用户重新选择，不静默自动重绑。
- 优点：符合“绑定一次永久有效”；把根因（身份混用）解决；后续其他设备也能按策略工作。
- 缺点：需要改 FUn / BLEScanner / BLEPeripheralHandler / FUnManager / ConfigStore 及测试，工作量中等。

### C. 多锚点（iPhone + Watch）

- 同时绑定 iPhone 与 Apple Watch，任一在场即视为用户在附近；iPhone 使用稳定系统身份。
- 优点：冗余最强，iPhone 生态身份更稳定。
- 缺点：改变产品语义和 UI，用户可能只带手表；本设计不选。

**Selected:** B。A 作为 B 的“Apple Watch 传输策略”子行为保留；C 留作后续独立需求。

## 7. Detailed Design

### 7.1 Domain Model

新增纯值类型（建议 `Packages/FUnlockCore/Sources/FUnlockCore/Domain/DeviceBinding.swift`）：

```swift
public struct DeviceBinding: Codable, Equatable, Sendable {
    public enum TransportPolicy: String, Codable, Sendable {
        case advertisementOnly   // 仅广播采样，不建立连接（Apple Watch 默认）
        case activePreferred     // 优先主动连接，失败自动降级
    }

    public let advertisementUUID: UUID   // 主键：稳定广播身份
    public var connectionUUID: UUID?     // 可选：可连接句柄
    public var displayName: String
    public var model: String?
    public var manufacturer: String?
    public var transport: TransportPolicy
    public var boundAt: Date
}
```

说明：

- `advertisementUUID` 是唯一匹配依据；不得被 `connectionUUID` 覆盖。
- `connectionUUID` 仅在 `activePreferred` 时使用；如果连接失败，保持绑定不变，将 `transport` 降级为 `.advertisementOnly`。
- 不能把 `deviceName` 当作唯一身份；显示名称仅用于 UI 和迁移辅助，不用于自动绑定。
- 若未来 Apple Watch 广播身份变化：只提示用户重新确认（见 7.6），不静默更新 `advertisementUUID`。

### 7.2 Persistence

新增 `ConfigStore` data key `deviceBinding`（JSON Data）。保留旧 `device` / `deviceName` 作为兼容读入，但写入统一写新 key。

字段：

- `advertisementUUID`：主键。
- `connectionUUID`：可选。
- `displayName`、`model`、`manufacturer`。
- `transport`：`.advertisementOnly` / `.activePreferred`。
- `boundAt`。

迁移规则：

1. 启动时若存在 `deviceBinding`，直接使用。
2. 否则若存在旧 `device` + `deviceName`：
   - **不自动沿用旧 UUID，也不按同名自动迁移**（旧配置可能已经被旧 auto-rebind 写成同事的手表）。
   - 进入 `needsUserSelection` 状态：暂停自动解锁/自动锁定监控，状态卡显示“请重新选择设备”，并打开设备选择引导。
   - 保留旧 `device` / `deviceName` 仅用于排障和回滚，不参与监控；用户重新选择后写入 `deviceBinding` 并删除旧键。
3. `unbindDevice()` 同时删除 `deviceBinding`、`device`、`deviceName`。
4. `ConfigStore.dataKeys` 加入 `deviceBinding`，导出/导入保留。
5. Profile 导入旧数据不含该 key 时按迁移规则处理。

### 7.3 Scanner

`BLEScanner` 新增/调整：

- `var monitoredBinding: DeviceBinding?`
- `var monitoredAdvertisementUUID: UUID? { monitoredBinding?.advertisementUUID }`
- `var monitoredConnectionUUID: UUID? { monitoredBinding?.connectionUUID }`
- `monitoredUUID` 保留为兼容计算属性，返回 `advertisementUUID`（减少上层改动）。
- `monitoredUUIDs` 作为当前允许匹配的广播 UUID 集合：`advertisementUUID` 必须包含；`activePreferred` 时同时包含 `connectionUUID`，否则 7.3 第 2 条匹配永远无法触发。
- `didDiscover` 匹配规则：
  1. `peripheral.identifier == binding.advertisementUUID`：**总是**上报 `didSampleMonitoredRSSI` 并更新 UI。
  2. `peripheral.identifier == binding.connectionUUID`：仅 `activePreferred` 且当前未在 activePoll 时上报（避免重复计数）。
  3. 其他：仍按现有 `shouldDropDiscovery` 过滤。
- 被动模式/广播模式：`computeAllowDuplicatesLocked()` 在 `transport == .advertisementOnly` 或全局 `passiveMode` 时返回 true，保证广播采样频率。

### 7.4 Peripheral Handler

- `handleMonitoredAdvertisement(peripheral:rssi:)`：
  - 匹配 `binding.advertisementUUID`：上报 RSSI；若 `transport == .advertisementOnly` 或全局 passiveMode，**绝不 connect**。
  - 匹配 `connectionUUID` 且 `activePreferred`：按现有逻辑连接/轮询。
- `connectMonitoredPeripheral()` 增加失败计数：同一 binding 连续 2 次连接超时/失败后，**仅本次运行**将运行时状态降级为广播采样；不修改持久化的 `transport`，不换设备、不自动重绑。下次启动仍按保存的 `activePreferred` 重试一次；若持续失败，用户在诊断页可见并可手动切换或重新选择。
- 主动模式已有 `fallbackToPassiveMode` 保留，但只影响 polling 状态，不修改 binding 主键。
- `startMonitor(binding:)` 在 `.advertisementOnly` 下不调用 `retrievePeripherals` / `connect`；只启动扫描。
- `.advertisementOnly` 绑定不触发 `pairingExpiredWarn`（没有配对概念）；只用 `signalStale` / `signalTimeout` 表达无信号。
- `FUnManager.currentEngineConfig` 的 `passiveMode` 改为 `binding.transport == .advertisementOnly || prefs.passiveMode`，保持状态机与运行时一致。

### 7.5 Manager / UI

- `FUnManager.selectDevice(_ device: DeviceSnapshot)`：
  - 计算 `transport`：如果 `device.name` / `device.model` 表明 Apple Watch（`name` 含 `Watch` 或 `model.hasPrefix("Watch")` 或 `manufacture == "Apple Inc."` 且 name 含 Watch）→ `.advertisementOnly`；否则 `.activePreferred`。
  - `advertisementUUID = device.uuid`（UI 看到的设备 UUID 即广播身份）。
  - `connectionUUID = device.uuid`（非 Apple Watch 默认与广播身份相同；Apple Watch 填 nil）。`activePreferred` 下如果 `connectionUUID` 为空，Handler 回退连接 `advertisementUUID`。
  - 持久化 `deviceBinding`；`fun.startMonitor(binding:)`。
- `restoreSavedDevice()`：读 `deviceBinding`；无则按 7.2 迁移；旧 binding 不可见时提示重新选择，不自动绑其他表。
- 设备列表：继续按 RSSI 排序，但显示“绑定”状态基于 `advertisementUUID` 匹配；对没有名称/型号的匿名设备不主动推荐绑定（可保留展示，用户仍可手动选）。
- Apple Watch 的绑定候选必须是带可读名称的广播（如「傅苹果的Apple Watch」）：匿名连接身份只能作为 `connectionUUID`，不能作为 `advertisementUUID`。若列表里只有匿名 Watch 广播，提示“请让手表亮屏/靠近后重试”，不静默选择。
- 顶部状态卡：显示绑定名；连接状态由真实样本新鲜度驱动（沿用 1536 的 `signalStale`）。
- 全局 `passiveMode` 是主开关：为 true 时所有设备强制广播采样、禁止 connect；为 false 时由 per-binding 的 `transport` 决定。这样设置页语义保持不变。

### 7.6 Identity Change / Security Fallback

- 正常路径：`advertisementUUID` 持续可见 → 永久绑定，无提示。
- 若广播 UUID 消失且出现同 `displayName` + Apple 广播厂商数据（`4c00`）+ RSSI ≥ -55 的候选：
  - 不静默更新绑定；
  - 显示本地通知/菜单提示「检测到你的 Apple Watch，但蓝牙身份已变化，点击确认重新绑定」；
  - 用户点击后才更新 `advertisementUUID` 并持久化。
- 说明：纯广播模式拿不到 GATT `model`，因此 7.6 的候选判断只用广播可得的 `displayName` + Apple manufacturer data，绝不为了验证而自动连接陌生设备；用户确认是最后一道安全门。
- 任何情况下不允许自动接受其他 `Watch*` 设备，即使型号相同、RSSI 更强。

### 7.7 Logging / Diagnostics

新增事件：

- `bindingLoaded`：`advertisementUUID`、`transport`、`name`。
- `bindingMigrated`：oldUUID、newUUID、name。
- `bindingDowngraded`：reason=connectTimeout、uuid。
- `advertisementSample`：仅当现有 `updateMonitored` 日志门控触发时记录 source=advertisement。
- `bindingIdentityMismatch`：候选名称/型号与绑定不符时不接受并记录（用于诊断）。

### 7.8 State Machine Integration

- `EngineReducer`/`EngineModel` 的 `monitoredUUID` 继续接收 `fun.monitoredUUID`（= `advertisementUUID`），不改变状态机逻辑。
- 广播采样继续调用现有 `scanner(_:didSampleMonitoredRSSI:)` → `updateMonitoredPeripheral(_:)`，因此 `presence`、`effectiveRSSI`、锁定/解锁阈值全部沿用。
- `signalStale` 逻辑不变：真实广播样本到达即刷新 `lastRealSampleTime`；断流 15/18s 显示 `-- dBm`。

## 8. Edge Cases

- **Apple Watch 不在手腕/充电**：广播可能暂停；按现有 signalTimeout 判定为无信号，不自动换设备。
- **用户只有连接身份可见、广播身份不可见**：提示重新选择；不自动把连接 UUID 持久化为主键。
- **Apple Watch 广播 UUID 变化**：只提示确认，不静默绑定。
- **全局 passiveMode 切换**：不改变已保存 binding；只影响运行时连接策略。
- **旧版配置当前绑定错误设备**：升级后迁移检测到旧 UUID 不可见 → 引导重新选择，避免继续使用同事的手表。
- **多块同型号手表**：不依靠型号自动识别；用户确认才更新绑定。

## 9. Testing Plan

新增/修改测试建议：

1. `DeviceBindingMigrationTests`
   - 旧 `device` + `deviceName` → v2 binding。
   - 旧 UUID 不可见时不自动绑定其他手表。
   - 导出/导入保留 `deviceBinding`。
2. `BLEScannerIdentityTests`
   - `advertisementOnly` binding 匹配广播并上报 RSSI，不调用 connect。
   - `activePreferred` binding 匹配 `connectionUUID` 时连接。
   - 非目标广播仍被丢弃。
   - 广播身份 UUID 稳定跨重启（通过持久化 binding 验证）。
3. `BLEPeripheralHandlerTests`
   - 连续连接失败 → `bindingDowngraded`，`transport == .advertisementOnly`，绑定 UUID 未变。
   - 已降级后不重新尝试 connect。
4. `FUnManagerBindingTests`
   - 选择 Apple Watch 保存 `advertisementOnly`。
   - `unbindDevice` 清除 `deviceBinding`/旧键。
5. `SignalFreshnessTests`
   - 广播样本刷新 `lastRealSampleTime`；断流触发 `signalStale`（复用 1536 测试）。
6. 集成：模拟 9110 广播 + 连接 UUID 不存在，验证 presence/解锁/锁定完全正常。

## 10. Rollout / Migration

- 版本升级时不自动沿用旧 `device`/`deviceName`，也不删除它们；进入 `needsUserSelection`，显示“请重新选择设备”。
- 用户完成一次重新选择后写入 `deviceBinding` 并删除旧键；此后不再需要重绑。
- 发布说明明确：Apple Watch 绑定将改为广播采样；升级后需一次性重新选择手表，之后绑定永久生效。

## 11. Open Decisions for Builder

- `deviceBinding` 用 JSON Data 还是拆成多个 UserDefaults key；建议 JSON（单 key、可扩展）。
- Apple Watch 识别条件是否要提取到 `DeviceSnapshot` 的 `isLikelyWatch` 计算属性，便于测试。
- 运行时连接失败降级的具体实现位置（Handler 还是 FUn coordinator）；建议 Handler，方便单测。
- 是否在 UI 显示“广播模式/主动模式”状态；建议只在诊断页显示，避免增加主界面复杂度。

## 12. Risks

- Apple 未来 watchOS 若更换广播 UUID 或停止稳定广播，本设计会在身份变化时提示用户，不会静默误绑；这仍需后续监控。
- 广播 RSSI 采样频率低于主动 readRSSI，解锁响应可能略慢；需在实机对比现有阈值与 poll 行为，必要时只对 Apple Watch 调整 signalTimeout/预唤醒。
- 不改变现有 BLE 中继威胁模型。
