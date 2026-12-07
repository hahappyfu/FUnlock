# FUnlock 设备绑定身份重构 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把设备绑定从「单个可变化的 CBPeripheral UUID」改为「稳定广播身份 DeviceBinding + 可选连接句柄」，让 Apple Watch 使用广播 RSSI 永久绑定，连接失败只降级不换设备，彻底避免地址轮换后无信号和误绑他人手表。

**Architecture:** 在 `FUnlockCore` 增加纯值 `DeviceBinding`（advertisementUUID 主键 + connectionUUID 可选 + transport policy）；ConfigStore 持久化 JSON；FUn / BLEScanner / BLEPeripheralHandler 分离广播匹配与主动连接；FUnManager 负责选择、迁移、解绑；AppDelegate 启动时恢复新 binding，旧配置不自动沿用。Apple Watch 默认 `advertisementOnly`，永不主动连接。

**Tech Stack:** Swift 5.7+ / macOS 13+ / CoreBluetooth / SwiftUI / XCTest / Swift Package Manager / Xcode project.

**Spec:** `docs/superpowers/specs/2026-12-07-device-binding-identity-refactor-design.md`

## Global Constraints

- 不新增 watchOS App、iOS App 或第三方依赖。
- `advertisementUUID` 是绑定主键；任何 `connectionUUID` 变化都不能覆盖它。
- Apple Watch 绑定必须 `transport == .advertisementOnly`；广播匹配路径不得调用 `central.connect`。
- 旧 `device` / `deviceName` 不自动迁移成新 binding；升级后首次启动必须让用户重新选择一次。
- 全局 `passiveMode == true` 是主开关：所有设备禁止 connect；为 false 时才按 per-binding transport 决定。
- 不改变现有 RSSI 滤波、阈值、锁定/解锁、密码注入逻辑。
- 测试不得写真实生产配置：使用 `ConfigStore(suiteName:)` 或 `ConfigKeySnapshot` 隔离。

## Review Focus

- **旧配置迁移**：旧 `device` 可能已经是同事手表；首启必须进入待选择状态，不能继续监控或自动沿用。测试必须覆盖。
- **Apple Watch 广播采样**：`advertisementOnly` 绑定必须在不建立任何 BLE 连接的情况下持续产出 RSSI 样本。测试必须覆盖。
- **主动设备兼容**：iPhone/通用 BLE 设备仍能连接并 `readRSSI`；连接失败只在本运行时降级，不丢绑定。测试必须覆盖。
- **全局 passiveMode**：打开时即使是 `activePreferred` 也不能 connect。测试必须覆盖。
- **匿名/同名候选**：只有带名称的 Apple Watch 广播可作为绑定候选；不允许按 RSSI 静默选中。测试必须覆盖纯匹配/选择规则。

---

### Task 1: DeviceBinding 值类型与 ConfigStore 持久化

**Files:**
- Create: `Packages/FUnlockCore/Sources/FUnlockCore/Domain/DeviceBinding.swift`
- Modify: `FUnlock/ConfigStore.swift`（新增 `deviceBinding` computed property、save/clear；`dataKeys`、`legacyKeys`/`exportableKeys` 加入 `deviceBinding`）
- Test: `Packages/FUnlockCore/Tests/FUnlockCoreTests/DeviceBindingTests.swift`
- Test: `FUnlockTests/ConfigStoreTests.swift`

**Interfaces:**
- Produces:
```swift
public enum DeviceTransportPolicy: String, Codable, Sendable, Equatable {
    case advertisementOnly
    case activePreferred
}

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
                transport: DeviceTransportPolicy, boundAt: Date = Date())
}

extension ConfigStore {
    var deviceBinding: DeviceBinding? { get }
    func saveDeviceBinding(_ binding: DeviceBinding)
    func clearDeviceBinding()
}
```

- [ ] **Step 1: Write the failing core test**

```swift
import XCTest
@testable import FUnlockCore

final class DeviceBindingTests: XCTestCase {
    func testRoundTripPreservesAllFields() throws {
        let id = UUID(uuidString: "CAD7A334-5D99-05CC-D22B-3E26D6EC2EEE")!
        let conn = UUID(uuidString: "9110EB8B-C17C-44A5-9B18-D092B0CD9E00")!
        let binding = DeviceBinding(advertisementUUID: id, connectionUUID: conn,
                                    displayName: "Apple Watch", model: "Watch6,7",
                                    manufacturer: "Apple Inc.", transport: .advertisementOnly,
                                    boundAt: Date(timeIntervalSince1970: 1_000))
        let data = try JSONEncoder().encode(binding)
        XCTAssertEqual(try JSONDecoder().decode(DeviceBinding.self, from: data), binding)
    }

    func testAdvertisementOnlyDefaultsToNilConnection() {
        let binding = DeviceBinding(advertisementUUID: UUID(), displayName: "Apple Watch",
                                    transport: .advertisementOnly)
        XCTAssertNil(binding.connectionUUID)
        XCTAssertEqual(binding.transport, .advertisementOnly)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path Packages/FUnlockCore --filter DeviceBindingTests`
Expected: FAIL with `cannot find 'DeviceBinding' in scope`.

- [ ] **Step 3: Implement DeviceBinding and ConfigStore persistence**

Implement the struct and enum exactly as above. Add to `ConfigStore.swift`:
- `static let deviceBindingKey = "deviceBinding"`.
- `var deviceBinding: DeviceBinding?` decoding `defaults.data(forKey:)`.
- `func saveDeviceBinding(_:)` JSON encode and `defaults.set(_:forKey:)`.
- `func clearDeviceBinding()`.
- Add `"deviceBinding"` to `dataKeys` and `legacyKeys` (so export/import and migration include it).

- [ ] **Step 4: Write ConfigStore failing test**

Add to `FUnlockTests/ConfigStoreTests.swift`:
```swift
func testDeviceBindingRoundTripAndClear() {
    let binding = DeviceBinding(advertisementUUID: UUID(), displayName: "Apple Watch",
                                transport: .advertisementOnly)
    store.saveDeviceBinding(binding)
    XCTAssertEqual(store.deviceBinding, binding)
    store.clearDeviceBinding()
    XCTAssertNil(store.deviceBinding)
}

func testExportImportIncludesDeviceBinding() throws {
    let binding = DeviceBinding(advertisementUUID: UUID(), displayName: "Apple Watch",
                                transport: .advertisementOnly)
    store.saveDeviceBinding(binding)
    let exported = try XCTUnwrap(store.exportAllSettings())
    let importedSuite = "ConfigStoreTests-import-\(UUID().uuidString)"
    let imported = ConfigStore(suiteName: importedSuite)
    XCTAssertNotNil(imported.importAllSettings(json: exported))
    XCTAssertEqual(imported.deviceBinding, binding)
    UserDefaults.standard.removePersistentDomain(forName: importedSuite)
}
```
(If `importAllSettings` returns a result instead of throwing, match the existing ConfigStoreTests signature.)

- [ ] **Step 5: Run tests to verify they fail**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/ConfigStoreTests`
Expected: FAIL until ConfigStore methods exist.

- [ ] **Step 6: Implement ConfigStore tests to pass, then run**

Run:
- `swift test --package-path Packages/FUnlockCore --filter DeviceBindingTests`
- `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/ConfigStoreTests`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add Packages/FUnlockCore/Sources/FUnlockCore/Domain/DeviceBinding.swift Packages/FUnlockCore/Tests/FUnlockCoreTests/DeviceBindingTests.swift FUnlock/ConfigStore.swift FUnlockTests/ConfigStoreTests.swift
git commit -m "feat(binding): add DeviceBinding model and persistence"
```

---

### Task 2: DeviceSnapshot 识别与设备选择策略

**Files:**
- Modify: `Packages/FUnlockCore/Sources/FUnlockCore/Domain/DeviceSnapshot.swift`（新增 `isLikelyWatch` computed property）
- Modify: `FUnlock/FUnManager.swift`（`selectDevice` 构造并保存 `DeviceBinding`；`persistDeviceSelection` 改为接收 binding）
- Test: `FUnlockTests/UIAndUtilityTests.swift`

**Interfaces:**
- Consumes: `DeviceBinding`, `DeviceTransportPolicy`, `ConfigStore.saveDeviceBinding`.
- Produces:
```swift
extension DeviceSnapshot {
    public var isLikelyWatch: Bool { get }
}

extension FUnManager {
    func selectDevice(_ device: DeviceSnapshot) // now persists DeviceBinding
}
```

- [ ] **Step 1: Write failing test for watch detection and selection**

Add to `FUnlockTests/UIAndUtilityTests.swift`:
```swift
final class DeviceBindingSelectionTests: XCTestCase {
    func testLikelyWatchDetection() {
        XCTAssertTrue(DeviceSnapshot(uuid: UUID(), name: "Apple Watch", rssi: -40).isLikelyWatch)
        XCTAssertTrue(DeviceSnapshot(uuid: UUID(), name: "傅苹果的 Apple Watch", rssi: -40).isLikelyWatch)
        XCTAssertFalse(DeviceSnapshot(uuid: UUID(), name: "iPhone", rssi: -40).isLikelyWatch)
    }

    @MainActor
    func testSelectAppleWatchPersistsAdvertisementOnlyBinding() {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        let id = UUID()
        let device = DeviceSnapshot(uuid: id, name: "Apple Watch", rssi: -40)
        let snapshot = ConfigKeySnapshot(keys: ["deviceBinding", "device", "deviceName"])
        addTeardownBlock { snapshot.restore() }

        manager.selectDevice(device)

        let binding = ConfigStore.shared.deviceBinding
        XCTAssertEqual(binding?.advertisementUUID, id)
        XCTAssertEqual(binding?.transport, .advertisementOnly)
        XCTAssertNil(binding?.connectionUUID)
        XCTAssertEqual(manager.monitoredDeviceName, "Apple Watch")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingSelectionTests`
Expected: FAIL because `isLikelyWatch`/select behavior not implemented.

- [ ] **Step 3: Implement**

- `DeviceSnapshot.isLikelyWatch`: name contains "watch" case-insensitive, or `model?.hasPrefix("Watch") == true`.
- `FUnManager.selectDevice`: build `DeviceBinding`:
  - `isWatch = device.isLikelyWatch`
  - `transport = isWatch ? .advertisementOnly : .activePreferred`
  - `connectionUUID = isWatch ? nil : device.uuid`
  - `displayName = device.name`, `model = device.model`, `manufacturer = device.manufacture`
  - `ConfigStore.shared.saveDeviceBinding(binding)` and `fun.startMonitor(uuid: device.uuid)` for now (Task 3 replaces this with `startMonitor(binding:)`).
- Keep `monitoredDeviceName = device.name`.

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingSelectionTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/FUnlockCore/Sources/FUnlockCore/Domain/DeviceSnapshot.swift FUnlock/FUnManager.swift FUnlockTests/UIAndUtilityTests.swift
git commit -m "feat(binding): select advertisement-only binding for Apple Watch"
```

---

### Task 3: FUn / BLEScanner 支持 binding 主键与双 UUID 集合

**Files:**
- Modify: `FUnlock/FUn.swift`（`startMonitor(binding:)`、`startMonitor(uuid:)` wrapper、`unbindAllState` 清 binding、`isAdvertisementOnly`）
- Modify: `FUnlock/BLEScanner.swift`（`monitoredBinding`、`monitoredConnectionUUID`、`computeAllowDuplicatesLocked`、纯匹配 helper）
- Modify: `FUnlock/FUnManager.swift`（把 Task 2 的 `startMonitor(uuid:)` 调用替换为 `startMonitor(binding:)`）
- Test: `FUnlockTests/IntegrationPipelineTests.swift`

**Interfaces:**
- Consumes: `DeviceBinding`.
- Produces:
```swift
extension FUn {
    func startMonitor(binding: DeviceBinding)
    var isAdvertisementOnly: Bool { get }
}

extension BLEScanner {
    var monitoredBinding: DeviceBinding?
    var monitoredConnectionUUID: UUID? { get }
    static func shouldAcceptMonitoredAdvertisement(
        advertisementUUID: UUID?, connectionUUID: UUID?,
        transport: DeviceTransportPolicy, candidate: UUID
    ) -> Bool
}
```

- [ ] **Step 1: Write failing pure matching test**

Add to `FUnlockTests/IntegrationPipelineTests.swift`:
```swift
final class DeviceBindingScannerTests: XCTestCase {
    func testAdvertisementOnlyAcceptsOnlyAdvertisementUUID() {
        let ad = UUID()
        XCTAssertTrue(BLEScanner.shouldAcceptMonitoredAdvertisement(
            advertisementUUID: ad, connectionUUID: UUID(), transport: .advertisementOnly, candidate: ad))
        XCTAssertFalse(BLEScanner.shouldAcceptMonitoredAdvertisement(
            advertisementUUID: ad, connectionUUID: UUID(), transport: .advertisementOnly, candidate: UUID()))
    }

    func testActivePreferredAcceptsBothUUIDs() {
        let ad = UUID(); let conn = UUID()
        XCTAssertTrue(BLEScanner.shouldAcceptMonitoredAdvertisement(
            advertisementUUID: ad, connectionUUID: conn, transport: .activePreferred, candidate: ad))
        XCTAssertTrue(BLEScanner.shouldAcceptMonitoredAdvertisement(
            advertisementUUID: ad, connectionUUID: conn, transport: .activePreferred, candidate: conn))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingScannerTests`
Expected: FAIL with missing helper.

- [ ] **Step 3: Implement scanner fields and pure helper**

- Add `var monitoredBinding: DeviceBinding?` and `var monitoredConnectionUUID: UUID? { monitoredBinding?.connectionUUID }` to `BLEScanner` (under shared lock).
- Add `shouldAcceptMonitoredAdvertisement` pure function exactly as test.
- `computeAllowDuplicatesLocked()` returns `true` when `passiveMode || monitoredBinding?.transport == .advertisementOnly`.
- `FUn.startMonitor(binding:)`: set `scanner.monitoredBinding`, `scanner.monitoredUUID = binding.advertisementUUID`, `scanner.monitoredUUIDs = [binding.advertisementUUID]` then insert `connectionUUID` if `.activePreferred`. Do not call `retrievePeripherals`/`connect` for `.advertisementOnly`; set `monitoredPeripheral = nil`. Schedule timers as existing `startMonitor`.
- `startMonitor(uuid:)` wrapper creates `DeviceBinding(advertisementUUID: uuid, connectionUUID: uuid, displayName: "", transport: .activePreferred)` and calls `startMonitor(binding:)` (preserves old tests).
- `FUnManager.selectDevice` 的 `fun.startMonitor(uuid: device.uuid)` 改为 `fun.startMonitor(binding: binding)`（Task 2 暂时使用旧 wrapper）。
- `unbindAllState()` sets `scanner.monitoredBinding = nil` and clears set.

- [ ] **Step 4: Run tests to verify**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingScannerTests -only-testing:FUnlockTests/ScanSeparationTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FUnlock/FUn.swift FUnlock/BLEScanner.swift FUnlock/FUnManager.swift FUnlockTests/IntegrationPipelineTests.swift
git commit -m "feat(binding): separate advertisement identity from connection handle"
```

---

### Task 4: BLEPeripheralHandler 广播采样与主动连接策略

**Files:**
- Modify: `FUnlock/BLEPeripheralHandler.swift`
- Modify: `FUnlock/FUn.swift`（`startMonitor(binding:)` 调用 `scanner.handler.resetConnectionPolicy()`）
- Test: `FUnlockTests/UIAndUtilityTests.swift`

**Interfaces:**
- Consumes: `BLEScanner.monitoredBinding`, `DeviceTransportPolicy`.
- Produces:
```swift
extension BLEPeripheralHandler {
    static func shouldDowngradeAfterConnectFailures(_ count: Int) -> Bool // count >= 2
}
```

- [ ] **Step 1: Write failing policy tests**

Add to `FUnlockTests/UIAndUtilityTests.swift`:
```swift
final class DeviceBindingConnectPolicyTests: XCTestCase {
    func testDowngradeThreshold() {
        XCTAssertFalse(BLEPeripheralHandler.shouldDowngradeAfterConnectFailures(1))
        XCTAssertTrue(BLEPeripheralHandler.shouldDowngradeAfterConnectFailures(2))
    }
}
```

- [ ] **Step 2: Run failing test**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingConnectPolicyTests`
Expected: FAIL.

- [ ] **Step 3: Implement**

- In `handleMonitoredAdvertisement`: read binding via lock; use `BLEScanner.shouldAcceptMonitoredAdvertisement` and `transport`.
  - `advertisementOnly` / global passive: report RSSI to host, never `connectMonitoredPeripheral()`; do not set `monitoredPeripheral`.
  - `activePreferred`: report RSSI; connect only if `!isActiveModeActive` and `monitoredPeripheral` is available/known.
- `didReadRSSI`/`didConnect`/`didDisconnect` 的 monitored 匹配必须同时接受 `scanner.monitoredUUID` 与 `scanner.monitoredConnectionUUID`（activePreferred 时两者可能不同）；`BLEScanner` 必须实现并转发 `centralManager(_:didFailToConnect:error:)` 到 handler，否则立即失败不会触发降级。
- Add `private var consecutiveConnectFailures = 0` guarded by `lock`. Increment in `handleConnectionTimeout` / `didFailToConnect`; reset to 0 on `didConnect` and `didDisconnect` with no error. When `shouldDowngradeAfterConnectFailures(count)`, set a **runtime** `passiveFallbackActive = true` (private in handler), cancel `activePoll`, log `bindingRuntimePassiveFallback`, continue advertising without persisting transport.
- 增加 `func resetConnectionPolicy()` 清空 failure count / passiveFallbackActive；`FUn.startMonitor(binding:)` 切换 binding 时调用，避免上一台设备的失败状态污染新绑定。
- `startMonitor` for advertisementOnly should not populate `monitoredPeripheral`, so `connectMonitoredPeripheral` no-op.

- [ ] **Step 4: Run policy test + existing scan tests**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingConnectPolicyTests -only-testing:FUnlockTests/ScanSeparationTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FUnlock/BLEPeripheralHandler.swift FUnlockTests/UIAndUtilityTests.swift
git commit -m "feat(binding): advertise-only sampling and runtime connect fallback"
```

---

### Task 5: FUnManager 解绑、启动恢复与旧配置迁移

**Files:**
- Modify: `FUnlock/FUnManager.swift`（`persistDeviceSelection` 使用 ConfigStore binding；`unbindDevice` 清 binding；新增 `restoreSavedBinding`）
- Modify: `FUnlock/AppDelegate.swift`（`restoreSavedDevice` 读新 binding；旧 `device` 存在时设置待选择状态，不启动监控）
- Test: `FUnlockTests/StateAndConfigTests.swift`

**Interfaces:**
- Consumes: `ConfigStore.deviceBinding`, `ConfigStore.saveDeviceBinding`, `ConfigStore.clearDeviceBinding`.
- Produces:
```swift
extension FUnManager {
    func restoreSavedBinding(_ binding: DeviceBinding)
    static func legacyBindingNeedsUserSelection(deviceBinding: DeviceBinding?, legacyDevice: String?) -> Bool
}
```

- [ ] **Step 1: Write failing migration tests**

Add to `FUnlockTests/StateAndConfigTests.swift`:
```swift
final class DeviceBindingMigrationTests: XCTestCase {
    func testUnbindClearsNewAndLegacyKeys() {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        let snapshot = ConfigKeySnapshot(keys: ["deviceBinding", "device", "deviceName"])
        addTeardownBlock { snapshot.restore() }
        ConfigStore.shared.saveDeviceBinding(DeviceBinding(
            advertisementUUID: UUID(), displayName: "Apple Watch", transport: .advertisementOnly))
        manager.unbindDevice()
        XCTAssertNil(ConfigStore.shared.deviceBinding)
        XCTAssertNil(ConfigStore.shared.string(forKey: "device"))
        XCTAssertNil(ConfigStore.shared.string(forKey: "deviceName"))
    }

    func testLegacyDeviceDoesNotStartMonitor() {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        let snapshot = ConfigKeySnapshot(keys: ["device", "deviceName", "deviceBinding"])
        addTeardownBlock { snapshot.restore() }
        ConfigStore.shared.defaults.set(UUID().uuidString, forKey: "device")
        ConfigStore.shared.defaults.set("Old Watch", forKey: "deviceName")
        ConfigStore.shared.clearDeviceBinding()

        XCTAssertTrue(FUnManager.legacyBindingNeedsUserSelection(
            deviceBinding: nil,
            legacyDevice: ConfigStore.shared.string(forKey: "device")
        ))
        XCTAssertFalse(FUnManager.legacyBindingNeedsUserSelection(
            deviceBinding: DeviceBinding(advertisementUUID: UUID(), displayName: "Apple Watch", transport: .advertisementOnly),
            legacyDevice: "old"
        ))
    }
}
```

- [ ] **Step 2: Run failing test**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingMigrationTests`
Expected: FAIL until clear/restore implemented.

- [ ] **Step 3: Implement**

- `FUnManager.persistDeviceSelection(_ binding: DeviceBinding)`: save to ConfigStore, `monitoredDeviceName = binding.displayName`, `fun.startMonitor(binding:)`.
- `FUnManager.unbindDevice()`: `ConfigStore.shared.clearDeviceBinding()`, remove legacy `device`/`deviceName`, existing state cleanup.
- `FUnManager.restoreSavedBinding(_ binding:)`: set `monitoredDeviceName`, `fun.startMonitor(binding:)`.
- `FUnManager.legacyBindingNeedsUserSelection(deviceBinding:legacyDevice:)`: return `deviceBinding == nil && legacyDevice != nil`.
- `AppDelegate.restoreSavedDevice()`:
  ```swift
  if let binding = ConfigStore.shared.deviceBinding {
      manager.restoreSavedBinding(binding)
  } else if FUnManager.legacyBindingNeedsUserSelection(
      deviceBinding: nil, legacyDevice: prefs.string(forKey: "device")) {
      manager.monitoredDeviceName = nil
      AppLog.info(.ble, "legacyBindingNeedsUserSelection")
  }
  ```
- Ensure `FUnManager.selectDevice` saves through `ConfigStore.saveDeviceBinding` (Task 2) and `persistDeviceSelection` accepts binding.

- [ ] **Step 4: Run migration tests + all ConfigStore tests**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingMigrationTests -only-testing:FUnlockTests/ConfigStoreTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FUnlock/FUnManager.swift FUnlock/AppDelegate.swift FUnlockTests/StateAndConfigTests.swift
git commit -m "feat(binding): migrate saved device selection safely"
```

---

### Task 6: 状态机 passiveMode 与运行时降级收口

**Files:**
- Modify: `FUnlock/FUnManager.swift`（`currentEngineConfig.passiveMode = fun.isAdvertisementOnly`）
- Modify: `FUnlock/FUn.swift`（`isAdvertisementOnly` 读取 binding/global passive）
- Test: `FUnlockTests/OrchestratorGatesTests.swift`

**Interfaces:**
- Consumes: `FUn.isAdvertisementOnly`.
- Produces: same public state as existing.

- [ ] **Step 1: Write failing test**

Add to `FUnlockTests/OrchestratorGatesTests.swift`:
```swift
@MainActor
final class DeviceBindingPassivePolicyTests: XCTestCase {
    func testAdvertisementOnlyBindingReportsPassiveToEngineConfig() {
        let fun = FUn()
        let manager = FUnManager(fun: fun)
        let binding = DeviceBinding(advertisementUUID: UUID(), displayName: "Apple Watch",
                                    transport: .advertisementOnly)
        fun.startMonitor(binding: binding)
        XCTAssertTrue(fun.isAdvertisementOnly)
        XCTAssertTrue(manager.currentEngineConfig().passiveMode)
    }

    func testGlobalPassiveModeOverridesActiveBinding() {
        let fun = FUn()
        let binding = DeviceBinding(advertisementUUID: UUID(), connectionUUID: UUID(),
                                    displayName: "iPhone", transport: .activePreferred)
        fun.startMonitor(binding: binding)
        fun.setPassiveMode(true)
        XCTAssertTrue(fun.isAdvertisementOnly)
    }
}
```

- [ ] **Step 2: Run failing test**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingPassivePolicyTests`
Expected: FAIL.

- [ ] **Step 3: Implement**

- `FUn.isAdvertisementOnly`: lock read `scanner.passiveMode || scanner.monitoredBinding?.transport == .advertisementOnly`.
- `FUnManager.currentEngineConfig`: replace `passiveMode: prefs.bool(forKey: "passiveMode")` with `passiveMode: fun.isAdvertisementOnly`.
- Ensure `setPassiveMode` runtime toggles without clearing binding.

- [ ] **Step 4: Run tests**

Run: `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS' -only-testing:FUnlockTests/DeviceBindingPassivePolicyTests -only-testing:FUnlockTests/OrchestratorGatesTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FUnlock/FUn.swift FUnlock/FUnManager.swift FUnlockTests/OrchestratorGatesTests.swift
git commit -m "feat(binding): align engine passive mode with binding transport"
```

---

### Task 7: 集成验证与实机回归

**Files:**
- Test: `FUnlockTests/IntegrationPipelineTests.swift`（新增 ad-only 完整链路测试）
- Verify: `Packages/FUnlockCore` full suite, `FUnlock` full suite

**Interfaces:**
- Consumes all previous tasks.

- [ ] **Step 1: Add integration test**

Add to `IntegrationPipelineTests.swift`:
```swift
@MainActor
final class AdvertisementOnlyBindingIntegrationTests: XCTestCase {
    func testAdvertisementOnlySamplesWithoutConnecting() {
        let fun = FUn()
        let id = UUID()
        let binding = DeviceBinding(advertisementUUID: id, displayName: "Apple Watch",
                                    transport: .advertisementOnly)
        let snapshot = ConfigKeySnapshot(keys: ["deviceBinding", "device", "deviceName"])
        addTeardownBlock { snapshot.restore() }
        fun.startMonitor(binding: binding)
        fun.updateMonitoredPeripheral(rssi: -42)
        XCTAssertGreaterThan(fun.signalSnapshot().effectiveRSSI, -55)
        XCTAssertNotNil(fun.lastRealSampleTime)
        XCTAssertNil(fun.scanner.monitoredPeripheral)
    }
}
```

- [ ] **Step 2: Run core + app full suites**

Run:
- `swift test --package-path Packages/FUnlockCore`
- `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -destination 'platform=macOS'`

Expected: `TEST SUCCEEDED` for app; core all tests pass.

- [ ] **Step 3: Real-device checklist**

1. Build Release and install to a test copy (do not overwrite user's app yet).
2. Bind Apple Watch Series 7 from `傅苹果的Apple Watch` row; verify `deviceBinding` JSON has the stable advertisement UUID.
3. Put watch on wrist; verify menu bar RSSI updates every few seconds without a new UUID in log.
4. Turn off/on Mac Bluetooth; verify same binding recovers via advertisement without manual rebind.
5. Wait at least 10 minutes; verify no `autoRebindMonitoredDevice` and no `pairingExpiredWarn`.
6. Optionally connect a generic BLE device; verify active mode still reads RSSI.
7. Confirm `signalStale` shows `-- dBm` after the watch is taken away.

- [ ] **Step 4: Commit verification-only changes if any**

```bash
git add FUnlockTests/IntegrationPipelineTests.swift
git commit -m "test(binding): cover advertisement-only binding integration"
```

---

## Self-Review

- Spec coverage:
  - 稳定广播身份 / connectionUUID 分离 → Tasks 1, 3, 4.
  - Apple Watch advertisementOnly → Tasks 2, 3, 4.
  - 迁移不静默沿用旧配置 → Task 5.
  - 全局 passiveMode 与引擎配置一致 → Task 6.
  - 连接失败只运行时降级 → Task 4.
  - 身份变化只提示确认 → 设计已写，实施时在 Task 4 的匹配/日志路径保留；本计划不新增自动重绑。
  - 测试与实机验证 → Task 7.
- Type consistency: `DeviceBinding`, `DeviceTransportPolicy`, `DeviceSnapshot.isLikelyWatch`, `FUn.startMonitor(binding:)`, `FUn.isAdvertisementOnly`, `BLEScanner.monitoredBinding`, `FUnManager.restoreSavedBinding`.
- Review Focus tests: migration (Task 5), ad-only sampling (Task 7), active compatibility (Task 4/7), global passive (Task 6), named candidate selection (Task 2).
