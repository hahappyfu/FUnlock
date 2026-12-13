# FUnlock 全方位工程审计报告（2026-12-13）

> 审计基准：`/Volumes/SSD/fuhaha_workspace/FUnlock`（`HEAD fb8d10d` 及当前 `Packages/FUnlockUI` 组件化重构工作区）  
> 审计方式：5 路只读独立专项审计（安全与隐私、核心架构/并发/状态机/BLE、性能/内存/功耗/生命周期/日志、UI/无障碍/本地化、工程健康度/CI/发布/测试质量），并交叉核验代码实现与现有单测。

---

## 一、执行摘要

| 审计维度 | P0（阻断/高危） | P1（高优先级） | P2（中优先级） | P3（低优先级/打磨） | 已验证防护/洁净项 |
|---|---:|---:|---:|---:|---:|
| 1. 安全与隐私 | 3 | 4 | 5 | 3 | 10 项已核实缓解 |
| 2. 核心逻辑、并发、状态机与信号管线 | 2 | 10 | 7 | 1 组（11 项） | — |
| 3. 性能、内存、功耗、生命周期与日志 | 0 | 9 | 5 | 5 | 4 项已核实洁净 |
| 4. UI/UX、无障碍、Swift 6 并发与本地化 | 0 | 21 | 24 节 | 5 | — |
| 5. 工程健康度、CI/发布管线与测试质量 | 4 | 8 | 10 | 3 | 3 项已核实洁净 |

> 说明：部分跨维度根因会在多张表中出现（例如 CI 无签名发布同时影响安全 P0-3 与工程 P0-1.1；`PowerKeepAliveAdapter` 未释放同时影响核心 P2-3 与性能 P1-6；`CalibrationWizardView` 睡眠后未检查取消同时影响核心 P2-6 与 UI P1-1），下文中均保留各自视角的精准定位，便于统一闭环修复。

### 最核心系统性风险（Top Risks）
1. **发布与更新信任链断裂（P0）**：CI Release 显式禁用签名与公证（`CODE_SIGNING_ALLOWED=NO`），未构建/上传 `FUnlock.zip`；`UpdateInstaller` 的 `codesign --verify` 缺少 `-R` 信任锚定，且 `parseTeamId` 易被伪造 `TeamIdentifier=` 行注入绕过；缺失 Hardened Runtime 定位权限（`com.apple.security.personal-information.location`）。
2. **BLE 与唤醒门控信任边界缺陷（P0/P1）**：无绑定加密校验的 BLE 广播即可驱动自动解锁，且 `.activePreferred` 连接失败 2 次即静默降级为无认证广播解锁；`attemptAutoUnlock()` 读取未衰减的 `signalSnapshot()` 且 `onSystemSleep()` 不清理存在态，睡眠前残留信号可在唤醒时直接越过门控解锁。
3. **跨线程与状态机核心缺陷（P0/P1）**：`UnfairLock` 在 Swift class 中以值语义存储 `os_unfair_lock`（`&_lock` 存在 Swift 独占访问崩溃与 UB）；`decayedEffectiveRSSI` `+6 dB` 封顶永远无法触及 `deepFadeDepth`（`10 dB`），导致正常离开场景长达 ~3.5 分钟不锁；取消 L1 Watch 探测后仍落入 L2 Keychain 读取并污染 5 秒防抖；L1 解锁漏写 `lastAutoUnlockSuccessTime`；`ProfileAutoSwitcher` 在 Wi-Fi 断开（`nil` SSID）时不释放暂停，重启后永久污染 `UserDefaults`。
4. **7×24 小时后台功耗与性能空转（P1）**：`LiveSignalProjection` / `StatusProjection` 在读取侧完全未接线，4 个常驻 SwiftUI 视图以 4 Hz 持续重绘；`onDeviceApproached()` 无节流高频触发 WindowServer / LaunchServices IPC 与日志风暴；离屏 `TimelineView`（1 Hz / 60 s）与 5 s 权限轮询常驻运行；未绑定/暂停/睡眠时 BLE 扫描未停止；每次 RSSI tick 均触发 `UNUserNotificationCenter` XPC 与内核定时器重建。
5. **UI 状态同步、无障碍与本地化缺口（P1）**：6 个非 EN/ZH `.lproj` 缺失 97 个 key 且 `t(_:)` 无 Base 回退；`ProximityRangeRail` 键盘 Tab 无焦点环、刻度非线性且边缘裁切；`SidebarDeviceDock` 长设备名截断；若干视图存在 Swift 6 `@MainActor` 静态方法告警与状态同步缺口。

---

## 二、分维度详查清单

### 维度 1：安全与隐私（Security & Privacy）

#### P0 Critical
- **[SEC-P0-1] 自动更新签名与 Team ID 校验可被绕过**
  - **位置**：`FUnlock/UpdateInstaller.swift:54-72, 105-142`，`FUnlock/UpdateDownloader.swift:45-51, 126-130`
  - **证据**：
    1. `codesign --verify --deep --strict <appPath>` 未指定 `-R` Designated Requirement，仅校验自签名/Ad-hoc 包的内部自洽性，任意自签名或 ad-hoc 签名包均返回 `0`。
    2. `extractTeamId`（`UpdateInstaller.swift:122-142`）忽略 `codesign -d` 退出码，仅凭 `.first(where: { $0.contains("TeamIdentifier=") })` 提取；由于 `Executable=<path>` 位于 `TeamIdentifier=` 之前且 POSIX 路径允许 `\n`，恶意包可通过可执行文件名注入 `\nTeamIdentifier=<expectedTeamId>` 骗过校验。
    3. `UpdateDownloader.bundleIdMatches` 仅读 `Info.plist`，未校验签名 CodeDirectory Identifier。
- **[SEC-P0-2] BLE 设备身份缺少加密认证，广播/地址伪造可解锁 Mac**
  - **位置**：`FUnlock/BLEPeripheralHandler.swift:37-39, 125-138, 223-254`，`FUnlock/BLEScanner.swift:115-124, 283-312`，`FUnlock/FUnManager.swift:575-593`，`Packages/FUnlockCore/Sources/FUnlockCore/Domain/DeviceBinding.swift:13-33`
  - **证据**：`DeviceBinding` 仅记录 UUID/元数据，无系统配对绑定校验或链路加密验证；Apple Watch 强制 `.advertisementOnly`；即便是 `.activePreferred`，`handleMonitoredAdvertisement` 也在建立连接前将未认证广播 RSSI 送入监控管线，且连续连接失败 2 次后静默降级为纯广播解锁（`passiveFallbackActive = true`）。
- **[SEC-P0-3] CI Release 构建剥离代码签名、Hardened Runtime 与 Entitlements**
  - **位置**：`.github/workflows/ci.yml:10-11, 39-46, 68`，`FUnlock.xcodeproj/project.pbxproj:795, 823, 826-827`，`ExportOptions.plist:8`
  - **证据**：CI `release` 设置 `CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO`，导致分发版缺失 Hardened Runtime / Library Validation（易受 `DYLD_INSERT_LIBRARIES`、`task_for_pid` 注入窃取密码与 TCC 权限）；同时 Release 模式下测试注入钩子（`SecurityService.fetchPasswordOverride` 等）未以 `#if DEBUG` 隔离。

#### P1 High
- **[SEC-P1-1] `ConfigStore.importAllSettings` 存在 Bark 密钥外泄、BLE 劫持、iMessage 重定向、Shortcut 注入与 Profile 绕过风险**
  - **位置**：`FUnlock/ConfigStore.swift:117-131, 168-221, 249-274, 279-290`，`FUnlock/ScenariosSettingsView.swift:481-508`
  - **证据**：仅 `"barkNotifyKey"` 在 `sensitiveKeys` 黑名单中；攻击者构造导出 JSON 即可替换 `"barkNotifyServer"`（保留受害者 `"barkNotifyKey"` 导致下次推送外泄密钥）、篡改 `"deviceBinding"` 劫持解锁设备、重定向 `"iMessageNotifyRecipient"`、注入 `"shortcutOn*"`，或通过原始 Base64 `"profiles"` 绕过 `ProfileManager.importFrom` 校验（`"default"` 保护、RSSI 范围钳位）；此外 `decodeSettingValue` 对畸形数字/Data/Bool 值回退返回原 `String`，可绕过阈值范围校验。
- **[SEC-P1-2] 本地非沙盒 TCC 提权：无开关确认执行用户事件脚本与 Shortcuts**
  - **位置**：`FUnlock/ScriptRunner.swift:115-130, 146-193`，`FUnlock/ScenariosSettingsView.swift:530-545`
  - **证据**：`~/Library/Application Scripts/<bundleID>/event` 只要存在且可执行即无条件运行，缺少用户开关、symlink/属主/`0o022` 写位校验及执行超时，子进程继承 FUnlock 的 Accessibility / Automation TCC 权限；`AutomationActionRunner.runShortcut` 传 `["run", name]` 无 `"-"` 开头参数校验；`runScript` 在 `rssi == nil` 时省略参数导致 `$2/$3` 位置偏移并透传未清洗的 BLE 设备名。
- **[SEC-P1-3] 自动更新 TOCTOU（`sleep 2` + 固定 staging）、未签名解压、`tag_name` URL 注入与无防回滚**
  - **位置**：`FUnlock/UpdateInstaller.swift:28-51, 54-95`，`FUnlock/UpdateDownloader.swift:17, 35-37, 53-68, 108-137`，`FUnlock/checkUpdate.swift:74, 84-89, 113-124`，`FUnlock/FUnManager.swift:326-335, 750-768`
  - **证据**：`install.sh` 含 `sleep 2`、固定 `/Applications/FUnlock.app.staging` 及未写全路径的系统命令；`makeDownloadURL` 直接拼接未正则校验的 `version` 并 `!` 强解包；下载未校验 HTTP 200 与文件上限即自动调用 `unzip`；`targetVersion` 写入但从未校验防降级；`FUnManager` 在校验签名尚未运行前即弹窗提示“签名验证完成”，点“稍后安装”遗留临时目录。
- **[SEC-P1-4] 未验证 `com.apple.screensaver.didstart` 与重复 `screenIsUnlocked` 分布式通知欺骗**
  - **位置**：`FUnlock/AppDelegate.swift:838-854`，`FUnlock/FUnManager+Events.swift:118-235, 410`，`FUnlock/FUnManager.swift:128-137`
  - **证据**：任意同用户进程发送 `com.apple.screensaver.didstart` 未经 `isScreenSaverRunning` 核验即可将状态置为 `.screensaver` + `.manualLock`，导致离桌永不自动锁屏（`reconcileUnlockedSessionIfNeeded` 跳过 `.screensaver`）；且已处于 `.unlocked` 时仍可伪造 `com.apple.screenIsUnlocked` 重复触发解锁自动化与 `intruded` 脚本。

#### P2 Medium
- **[SEC-P2-1] Keychain 访问控制与密码内存清零缺口**：`FUnlock/SecurityService.swift:35-52, 62-68, 75-91, 113-130, 190-192, 230-250`、`SecretUTF16Buffer.swift:12-22`、`AppDelegate.swift:882`、`UnlockOrchestrator.swift:170-171`。缺少 `kSecUseDataProtectionKeychain: true`（遗留 file keychain 忽略 `kSecAttrAccessible`，需 Developer ID + 组权限方可迁移，列入 Wave 4）；`SecItemDelete` 误传 `kSecValueData`；`pw` / `txt.stringValue` 未清零；`handlePasswordChanged` 与启动检查调 `fetchPassword()` 存在判空（应使用 `kSecReturnAttributes` 实现 `hasStoredPassword()`）；`tryUnlock()` 在 2.5s prelude 之前即取出密码驻留堆内存。
- **[SEC-P2-2] `passwordLength` 与未脱敏 Wi-Fi SSID 写入 `0o644` 日志、`os_log(.public)` 及诊断导出 ZIP**：`SystemInteractionService.swift:301, 465`、`UnlockOrchestrator+AutoUnlock.swift:97`、`DiagnosticsView.swift:370-420`、各 logger 缺 `0o600`/`0o700` 权限设置。
- **[SEC-P2-3] `barkNotifyKey` 明文存储、明文 `TextField`、`URL path` 携带与 `/` 编码漏洞**：`BarkNotifier.swift:23, 62-64, 79-95, 213-220`、`BarkSettingsCard.swift:9, 62, 123`。`urlPathAllowed` 允许 `/` 注入，缺 `URLComponents` 严格校验及信号量超时。
- **[SEC-P2-4] 私有 API 锁屏失败静默降级为息屏、锁屏通知早于 2s 验证、硬链接 `MediaRemote.framework` 及 `isSecureToInject(allowScreensaver: false)` 边界**：`lowlevel.c:123-148`、`FUnManager+Events.swift:446-479`、`FUnManager.swift:184-196`、`SystemInteractionService.swift:168-201, 567-584`、`project.pbxproj:120, 233`。
- **[SEC-P2-5] 可信 Wi-Fi 暂停仅匹配明文 SSID（无 BSSID/加密校验）且断网后粘滞残留**：`WiFiMonitor.swift:86-107`、`ProfileManager.swift:271-316`。

#### P3 Low / Defense-in-Depth
- **[SEC-P3-1]** `iMessageNotifier` 通过 `osascript -e` argv 暴露收件人/正文、无超时、非 buddy 错误日志未脱敏（`FUnlock/iMessageNotifier.swift:85-87, 151-176, 204-212`）。
- **[SEC-P3-2]** BLE 发现连接全部 `>= -100` 外设、无上限 `devices`、未过滤控制字符/CSV 公式字符（`=,+,-,@,\t,\r`）（`BLEScanner.swift:60, 358-380`、`TelemetryLogger.swift:139-142`）。
- **[SEC-P3-3]** `AutomationActionRunner` 管道死锁风险、导入配置无大小限制、导出包含 PII 缺提示、`funlock-update` 通知点击缺 `sessionDictIndicatesUnlocked` 校验、`openSystemSettingsPane` 未枚举类型化（`AppDelegate.swift:161-169, 436-440`、`ScriptRunner.swift:167-220`）。

#### 已核实安全控制（Verified Clean）
1. SQLite 参数化查询 + 只读打开 + `leDbLock`（`LEDeviceInfo.swift`）；
2. AppleScript 字符串字面量引号/反斜杠转义（`iMessageNotifier.swift:141-144`）；
3. `UpdateInstaller.shellQuote` POSIX 单引号转义与 `UpdateDownloader` 每任务独立 UUID 临时目录；
4. 移除 AppleScript L3 键入，保留 `CGEvent` + `SecretUTF16Buffer` 分批校验与物理键盘抢占检测；
5. C11 `memset_s` 零化（`lowlevel.c:18-22`, `SecretUTF16Buffer.swift`）；
6. 连续失败 3 次 `.degraded` 锁死与锁屏通知点击校验（`FUnlockStateMachine.swift`, `AppDelegate.swift:441-464`）；
7. `screenIsUnlocked` / `screenIsLocked` 跨 `CGSessionCopyCurrentDictionary` 核验；
8. 无 ATS 放宽，已移除硬编码 Bark 默认密钥并强制 HTTPS；
9. `AppLog` 敏感字段脱敏与 `os_log` `.private` 保护；
10. Xcode Target 默认开启 `ENABLE_HARDENED_RUNTIME = YES` 且无 dyld/library-validation 例外（仅 CI 关闭签名破坏了产出物）。

---

### 维度 2：核心架构、并发、状态机、BLE 与信号管线（Core, Concurrency, State Machine & BLE）

#### P0 Critical
- **[CORE-P0-1] 睡眠前/离开前陈旧信号绕过自动解锁门控（唤醒未授权解锁）**
  - **位置**：`UnlockOrchestrator+AutoUnlock.swift:44-58`、`FUnSignalProcessor.swift:112-123`、`FUnManager+Events.swift:66-79, 81-106`、`FUnLockCoordinator.swift:123-141`
  - **证据**：`attemptAutoUnlock()` 读取未衰减的 `signalSnapshot()`，`onSystemSleep()` 不清理 `presence`/`lastRealSampleTime`/`effectiveRSSI`。用户桌边合盖离开后，他人唤醒 Mac 时若蓝牙尚未断连上报 `.poweredOff`，冻结的 `presence == true` 与 `-55 >= unlockRSSI` 会零新鲜报文直接注入密码解锁。
- **[CORE-P0-2] `UnfairLock` 在 Swift class 中值存储 `os_unfair_lock`（`&_lock`）引发独占访问崩溃与 UB**
  - **位置**：`Packages/FUnlockCore/Sources/FUnlockCore/Signal/SignalPipeline.swift:19-30`
  - **证据**：`private var _lock = os_unfair_lock()` 通过 `&_lock` 传入 C 函数，在 `@MainActor` 与 `bleQueue`/`schedulerQueue` 竞争时触发 Swift 动态排他访问冲突崩溃并违背 `os_unfair_lock` 地址稳定性要求。

#### P1 High
- **[CORE-P1-1] `decayedEffectiveRSSI` `+6 dB` 封顶永远无法达到 `deepFadeDepth`（`10 dB`），导致 ~3.5 分钟锁屏延迟**
  - **位置**：`FUnLockCoordinator.swift:104-121, 378-395`、`SignalHysteresisEngine.swift:88, 96, 130-138`、`EngineReducer+BLESample.swift:20`
  - **证据**：当桌面信号好于 `lockThreshold + 14 dB` 时，衰减最低仅跌至 `lockThreshold - 6.0`，`depth = 6 < 10`，被 `shouldSuppressLockForUserActivity` 屏蔽整整 180s + 35s plateau = ~215s 才锁（需提升至 `+ deepFadeDepth + 2.0`）。
- **[CORE-P1-2] 取消 L1 Watch 探测后仍落入 L2 Keychain 读取并污染 5s 解锁防抖**
  - **位置**：`UnlockOrchestrator.swift:160-219`、`FUnlockStateMachine.swift:105, 119`
  - **证据**：`attemptL1NativeWatchProbeIfEligible()` 返回 `Bool`，`Task.isCancelled` 时也返回 `false`，导致 `tryUnlock()` 无 `!Task.isCancelled` 检查而直接走 Keychain + 写 `lastUnlockAttempt`，随后用户唤醒发起的新任务被错误防抖 5 秒。
- **[CORE-P1-3] L1 Watch 原生解锁漏设 `lastAutoUnlockSuccessTime` 导致重复自动化与 `intruded` 误判**
  - **位置**：`UnlockOrchestrator.swift:199-208, 47-51`、`FUnManager+Events.swift:150, 170-173, 191-209`
  - **证据**：`isAutoUnlockingOrRecentlyCompleted` 为 `false`，100–300ms 后收到 `screenIsUnlocked` 通知被误记为 `.userUnlocked`，重复执行 Shortcut/脚本并在信号波动时触发 `intruded`。
- **[CORE-P1-4] `parallelWakeUnlockStart` 漏设 `displayWakeRequested = true` 且 `startWakeRetry()` 过早改写 `state.screen`**
  - **位置**：`UnlockOrchestrator+AutoUnlock.swift:110-142, 176-214`、`FUnManager+Events.swift:25-64, 376-391`
  - **证据**：未设 `displayWakeRequested = true` 导致随后的 `onDisplayWake` 判定为人工干预自毁刚启动的并行解锁与 `selfWakeStartedAt`；`startWakeRetry()` 同步将 `.displaySleeping` 改写为 `.locked(.away)` 破坏后续判断与失败回退。
- **[CORE-P1-5] `applyNegativeHint` 为 Watch/passive 误调度 `.activePoll`；`shouldStopCentralScanOnStopDiscovery` 与 `didConnect` 误停扫描**
  - **位置**：`FUn.swift:349-369`、`BLEScanner.swift:170-177`、`BLEPeripheralHandler.swift:265-295, 394-403`
- **[CORE-P1-6] 延迟锁屏复检读未衰减 `signalSnapshot()` 导致衰减触发离桌后锁屏永久中止**
  - **位置**：`FUnManager+Events.swift:305-312`、`FUnLockCoordinator.swift:624-627`
- **[CORE-P1-7] `ProfileAutoSwitcher` 重启后永久损坏 `pauseOnWiFi` 且断网（`nil` SSID）不释放暂停**
  - **位置**：`ProfileManager.swift:271-316`
- **[CORE-P1-8] 跨线程 BLE 与调度器竞态：解绑后僵尸 `.signalTimeout`、无世代校验的过期 `.lockConfirm`、TOCTOU 扫描复活、锁内调 `cancelPeripheralConnection` 及未同步 `FUn` 属性**
  - **位置**：`FUnLockCoordinator.swift:238-262, 558-579`、`FUn.swift:88-89, 122-123, 371-397`、`BLEScanner.swift:137-197`、`BLEPeripheralHandler.swift:168-183, 451`
- **[CORE-P1-9] `markSignalLost()` 在 `<= 180s` 取消 `.signalStale` 饿死 `deviceAdvertisementStale()`；`scannerDidPowerOn` 误调度 `.pairingCheck` 且未重建定时器**
  - **位置**：`FUnLockCoordinator.swift:191-230, 300-311`、`FUn.swift:123, 178, 283-285, 433-443`、`DeadlineTable.swift:36-37`
- **[CORE-P1-10] 选中发现阶段已连上的外设导致主动轮询卡死；陈旧 `lastReadAt = 0` 触发立即假性被动降级**
  - **位置**：`FUn.swift:231-232, 244-246, 299-309`、`BLEScanner.swift:378-380`、`BLEPeripheralHandler.swift:29, 195-204, 265-295`

#### P2 Medium
- **[CORE-P2-1]** `FUnlockStateMachine.resetToActive(clearFailures: false)` 错误清除 `.degraded`；`UnlockOrchestrator` 存在重复失败计数不同步。
- **[CORE-P2-2]** `handleHeartbeatTick` & `handleLockTimerFire` 忽略 `LOCK_DISABLED`（`-100`），导致运行中关闭自动锁仍触发锁定与抹除 `presence`。
- **[CORE-P2-3]** L0 息屏保持断言未在手动锁/屏保/临时暂停/切换开关时释放，且传未衰减 RSSI 与混用注入时钟/真实时钟。
- **[CORE-P2-4]** 锁屏校验失败回滚漏重置 `.autoLock`；解锁未递增 `lockVerificationGeneration`；`onScreensaverStop` 未核验是否无需密码即已解锁。
- **[CORE-P2-5]** `SignalPipeline` 冷启动 `-60 dBm` 先验在低解锁阈值时引发首包误解锁；`deviceClose` 清空 `rssiTimestamps` 破坏 >30s 中断重置。 *(注：变更冷启动先验前需核对现有 `SignalPipelineTests` 契约，避免破坏显式验证平滑起步的单测)*
- **[CORE-P2-6]** 校准向导在 300ms sleep 后缺少 `!Task.isCancelled` 检查，且以 10 Hz 重复采样陈旧未更新 RSSI。
- **[CORE-P2-7]** `EngineReducer`（2,082 LOC）与线上运行时分裂漂移，且 `EngineReducer` 自身存在 4 处已验证状态缺陷（`reduceDisplayDidWake` 漏清 `selfWakeStartedAt`/未释放 wake assertion/覆盖手动锁；`triggerSelfWakeIfNeeded` 过早改写 `.locked(.away)`；`reduceSessionUnlockedConfirmed` 先清 `intent` 致学习判断失效；`reduceBindDevice` 未停用 keep-alive）。

#### P3 Low（11 项合并）
- `checkAndPauseMedia` 回调缺少 `@MainActor`；`pauseTask` 未在 `deinit`/`cleanup()` 取消；`NegativeSignalAdapter` 缺 `deinit`；`LiveSignalProjection.setVisible` 未清除 `nil` 陈旧 RSSI 且无用拷贝 600 样本；`persistDeviceSelection` 切设备未清 Watch L1 标志；超限/缺失特征发现连接与定时器清理；L2 晚确认分支漏通知/脚本/遥测；混用 `Date()` 与 `nowProvider`；`scannerPollingContext` 未钳位 `-100`；`pipeline.decayBaseline` 仅写未读；`RingBuffer.init` 缺 `precondition(capacity > 0)`。

---

### 维度 3：性能、内存、功耗、生命周期与日志（Performance, Memory, Energy, Lifecycle & Logging）

#### P1 High
- **[PERF-P1-1]** CQRS 投影（`LiveSignalProjection`/`StatusProjection`）读取侧 0 引用：4 个常驻隐藏视图在每次 RSSI tick（最高 4 Hz）全量重绘并加锁读快照；`StatusProjection.sync` 每 tick 重复执行 2 次；`LiveSignalProjection.setVisible` 在 `currentRSSI == nil` 时保留旧值并无用分配 600 样本数组；`com.funlock.showSettings` 漏调用可见性同步。
- **[PERF-P1-2]** `onDeviceApproached()` 无节流：连接 Watch 静坐桌前时每秒多次派发主线程任务，全量执行 `CGSessionCopyCurrentDictionary` + `NSRunningApplication.runningApplications` IPC，并在手动锁/仅唤醒模式下持续高频刷日志。
- **[PERF-P1-3]** 离屏 `TimelineView`（Diagnostics 1 Hz 图表、PauseBanner 60 s）与 `MainWindowView` 5 s 权限轮询 `.task` 在窗口/弹窗关闭后仍无限运行。
- **[PERF-P1-4]** BLE 射频扫描与定时器泄漏：未绑定设备时启动即常驻扫描、`enabled = false`/暂停/系统睡眠时不停止扫描与定时器、`toggleSettingsWindow`/`openSettingsForRebind` 在后台无感开启全外设连接发现。
- **[PERF-P1-5]** 每次有效 RSSI tick 无条件执行 `UNUserNotificationCenter.removeDeliveredNotifications` XPC；`LiveDeadlineScheduler.rearmLocked` 每次调度/取消均销毁并重建 `DispatchSourceTimer` 且硬编码 5 ms 反合并 `leeway`。
- **[PERF-P1-6]** `PowerKeepAliveAdapter` 未在手动锁/屏保/暂停/关闭开关时释放 `PreventUserIdleDisplaySleep` `IOPMAssertion`。
- **[PERF-P1-7]** 日志 I/O 风暴与崩溃风险：`DebugLog.queue` 无后台 QoS（继承主线程高 QoS）、每行 7 次系统调用、`didDiscover` 缺 `@autoclosure` 频繁构造数组字符串、`signalStale` 15s 无限循环打日志；全工程 5 个日志模块使用 ObjC 异常版 `FileHandle` 旧 API（磁盘满即 `NSFileHandleOperationException` 崩溃）。
- **[PERF-P1-8]** 主线程阻塞：`UpdateInstaller` 同步运行 4 个 `Process.waitUntilExit()`（`codesign`/`chmod`）；`ScriptRunner.writeLine` 主线程写盘；`WiFiMonitor.currentSSID` 主线程同步 CoreWLAN XPC（含 10s 轮询）；启动时 `askPassword()` 同步 `NSAlert.runModal()` 阻塞应用初始化；`DiagnosticsView` 使用 `runModal()` 并在 `Task.detached` 阻塞 `zip`。
- **[PERF-P1-9]** `BLEScanner.devices` 与 `discoveredDevices` 无数量上限、发现阶段对缺失 DIS 特征的设备持续占用连接、`unbindDevice()` 泄漏字典与连接、低于阈值设备产生孤儿 `.deviceExpiry` 定时器、发现包每包触发 SQLite 查询。

#### P2 Medium & P3 Low
- **[PERF-P2-1]** `AppDelegate.permissionWindow` 点标题栏 `×`/`⌘W` 关闭时永久内存泄漏且继续监听激活通知做权限刷新。
- **[PERF-P2-2]** `CalibrationWizardView` 300ms sleep 后缺取消保护、`FUnManager.pauseTask`/`downloader`/同步 `cleanup()` 及 `NegativeSignalAdapter.deinit` 缺失。
- **[PERF-P2-3]** `DecisionLogger` 旋转时删文件后 500 次循环 open/encode/write/close（非原子且易丢日志）；`TelemetryLogger` 仅 `init` 建目录且非线程安全共享 `csvFormatter`。
- **[PERF-P2-4]** `DiagnosticsView` 每帧 O(D×N) 重复按天分组、两次执行 `filteredEvents`、`chunk.first.id` + `.id(events.first?.id)` 导致每次新增事件销毁重建整条时间线。
- **[PERF-P2-5]** `iMessageNotifier` 与 `AutomationActionRunner` 子进程管道读写死锁与缺失超时。
- **[PERF-P3-1..5]** `MenuBarPopoverView` 监听全局 `NSPopover` 通知（`object: nil`）及 `StatusDot` 缺 `onDisappear`；`OverviewView` 无用 `@AppStorage("enabled")`；`setupGlobalHotKey` 幂等与失败泄露；`openSystemSettingsPane` 主线程 `NSAppleScript`；`lowlevel.c` `funlock_wakeDisplay` 在 `os_unfair_lock` 持锁期间执行 Mach IPC。

#### 已核实洁净领域（Verified Clean）
1. 全部 5 份日志文件均已配置大小/周期轮转；
2. 内存环形缓冲区与节流字典均有界；
3. `AppDelegate.cancellables` 与主要代理对象已验证无保留环；
4. `Packages/FUnlockUI` 原语组件本身无泄露定时器/后台任务。

---

### 维度 4：UI/UX、无障碍、Swift 6 并发与本地化（UI/UX, Accessibility, Swift Concurrency & L10N）

#### P1 High（21 项）
1. **状态同步 / 并发**（11 项）：
   - `CalibrationWizardView` 最终 300ms sleep 后缺 `!Task.isCancelled` 检查；
   - `ScenariosSettingsView.applyPendingImport()` 导入后未调用 `manager.setPassiveMode` / 同步绑定状态；
   - `ScenariosSettingsView` 编辑/清除 Wi-Fi 绑定未通知 `ProfileAutoSwitcher` 立即生效；
   - `MenuBarPopoverView` 禁用时暂停展开选项仍可点击、恢复暂停未收起面板、`updateStatus` 不回退 `.idle` 且改变高度未调 `notifyResize()`、监听全局 `NSPopover`；
   - `OverviewView` 扫描状态与 `AppDelegate` 脱节、无终止条件与停止按钮；
   - `IMSettingsCard` / `BarkSettingsCard` 持久化未规范化地址且编辑后不清除过期 `testState`；
   - `BehaviorSettingsView` `launchAtLogin` 注册失败不回滚且 `.onAppear` 不同步，开关切换未立即通知 `manager.syncL0KeepAlive()`；
   - `PermissionCheckView` 窗口 `×` 关闭泄漏且与 `MainWindowView` 蓝牙权限判定口径不一致；
   - `MainWindowView` `DistributedNotificationCenter.publisher` 缺少 `.receive(on: DispatchQueue.main)`；
   - `MainWindowView` 多重 `.sheet` + 脆弱 250ms 串行切换（未绑定设备首跑直接打开校准），`ScenariosSettingsView` 多重 `.alert` + 非模态文件面板，`DiagnosticsView` 阻塞式 `runModal()`；
   - `RangeRailView` “设为当前位置”静默丢弃未应用草稿且 `-100` (`LOCK_DISABLED`) 超出 stepper 范围。
2. **导航与数据安全**（2 项）：
   - `DecisionReason.unlockDisabled` / `.signalBelowLockThreshold` 返回 `.goToTab("unlock")` 被路由到 `BehaviorSettingsView`（无解锁开关/阈值滑杆，应路由到 `overview`）；
   - `DiagnosticsView` “清空记录”无二次确认弹窗即永久删除 `decisions.jsonl`。
3. **Swift 6 并发告警**（1 项）：
   - `StatusIndicators.clampedLevel`、`IMSettingsCard.authorizationDisplay`（在 `xcodebuild` 实际输出 4 条 `#ActorIsolatedCall` 警告）及 7 个 `View` 纯静态方法/常量缺少 `nonisolated`。
4. **无障碍（Accessibility）**（4 项）：
   - `ProximityRangeRail` 滑块禁用系统焦点环且仅按方向键才显示自定义焦点环（键盘 Tab 无视觉焦点）；
   - `MainWindowView` 注入重复侧边栏切换按钮且无 `accessibilityLabel`；
   - `DiagnosticsView` 两个分段 `Picker` 传入空标签 `""`；
   - `FloatingToast` 忽略 Reduce Transparency、默认拦截鼠标点击、图标未隐藏且无 VoiceOver 播报。
5. **本地化、字符串与布局**（3 项）：
   - 6 个 `.lproj`（`da/de/ja/nb/sv/tr`）各缺失 97 个 key 且 `t(_:)` 无 `Base.lproj` 回退；
   - 图表标签/系统工具提示/按钮/更新提示/`BarkNotifier`/`iMessageNotifier` 错误硬编码中英文；`CalibrationWizardView` 样本数拼接产生双空格；`RangeRailView` 将 `t("enabled")` 用作“启用”按钮文案；`IMSettingsCard` 硬编码匹配 `"授权"` 子串；
   - `SidebarDeviceDock` 第一行在真实连接下将 `"Apple Watch Series 7"` 截断为 `"Apple Watch Serie..."` 且第二行可折行；`ProximityRangeRail` 标题栏窄窗溢出、非线性刻度轴与 `±0` 边缘手柄裁切 `8–11pt`。

#### P2 Moderate（24 节，重点摘要）
- **无障碍与对比度**：Popover 尺寸动画未适配 Reduce Motion；`PopoverStatusCard`、`MenuToggleRow`、`MenuPickerRow`、`statBlock` 缺组合标签；多处装饰性图标与无标签 `ProgressView` 未清理；`ScenariosSettingsView` 4 个相同“验证”按钮与 `PermissionCheckView` 2 个“授权”按钮无上下文标签；`OnboardingView` / `CalibrationWizardView` 主按钮缺 `.keyboardShortcut(.defaultAction)`；多处 `.tertiary` 文本与图表线低对比度。
- **布局与视觉**：`DiagnosticsView` 分段头部窄屏换行；`PauseDurationPicker` `"Until Next Lock"` 折行；`PopoverStatusCard` 信号文案缺 `.fixedSize()`；`MenuPickerRow` 长情境名挤压标题；`AppDelegate` 状态栏图标使用已废弃 `NSImage.lockFocus()` 缓存位图导致系统外观/强调色变化后陈旧。
- **逻辑与体验**：暂停剩余 `<60s` 显示 `"0 min"`；Sidebar/Overview 显示原始 RSSI 而 RangeRail/Popover 显示平滑 RSSI；`deviceIconName` 大小写敏感且先匹配 `"Mac"` 误判 `"Mac's iPhone"`；`SignalChartsView` 降采样丢失最新 4 个点且 `SlopeChartView` 单系列 `AreaMark` 无法按正负分色；`ScenariosSettingsView` 空名称配置、过时文案、“捷径”分区无标题、模板脚本未查可执行位。
- **死代码与重复逻辑**：`FUnlockTheme.swift` 大部分 token 已由 `FUnlockDesign` 取代但有 2 处残留引用；`FUnlockUI` 中 `StatusPill` 等少数未启用原语及视图内重复函数（`versionString`、`pauseDescription`、`DeviceCandidateRow`、`RangeRailGeometry` 重复实现）。

#### P3 Minor（5 项）
- `FUnlockDesign` 未使用 token、`ModalSheetScaffold` 英文默认关闭标签、`@available(macOS 13.0, *)` 废弃守卫与 `.foregroundColor`、直接颜色字面量代替 `UITone`、`PauseBanner.compactBar` 冗余参数。

---

### 维度 5：工程健康度、CI/发布管线与测试质量（Engineering, CI/Release & Tests）

#### P0 Release Blockers
- **[ENG-P0-1.1]** `.github/workflows/ci.yml` `release` 任务 fail-open，关闭签名与公证发布 Ad-hoc 包；
- **[ENG-P0-1.2]** CI 仅上传 `FUnlock.dmg` 未构建 `FUnlock.zip`，加上 Ad-hoc 导致 `TeamIdentifier=not set`，自动更新 100% 失败；
- **[ENG-P0-1.3]** `project.pbxproj` Release 配置与 `ExportOptions.plist`（`method = mac-application`）均不符合 `Developer ID Application` 直接分发要求；
- **[ENG-P0-1.4]** `FUnlock.entitlements` 在 `ENABLE_HARDENED_RUNTIME = YES` 下缺失 `com.apple.security.personal-information.location`，导致公证后 macOS 14+ 无法请求位置权限获取 Wi-Fi SSID。

#### P1 High Impact
- **[ENG-P1-1.5]** Release Run Script 在编译后就地修改受跟踪 `FUnlock/Info.plist`，产生 build number 差一漂移与工作区脏文件；
- **[ENG-P1-1.6]** CI `test` 任务遗漏 `FUnlockCore`（17 项）与 `FUnlockUI`（4 项）测试、顶层授予 `contents: write` 权限、未固定 Xcode 与 Action SHA；
- **[ENG-P1-1.7]** `UpdateInstaller` 硬编码 `/Applications/FUnlock.app` 并先删后移无回滚；
- **[ENG-P1-2.1]** 私有 `MediaRemote.framework` 通过脆弱 4 级相对路径硬链接，新系统受限将导致启动期 dyld 崩溃；
- **[ENG-P1-2.2]** 2,082 行 `EngineReducer` 与 write-only CQRS 投影造成双轨分裂；
- **[ENG-P1-3.1]** `UATVisualTests` 0 断言、每次单测弹出 11 个真实窗口抢占焦点并写入未清理的 `/tmp/uat_screenshots/`；
- **[ENG-P1-3.2]** `ProfileSentinelAndCalibrationTests` 漏快照 `"profiles"` / `"activeProfileID"` 污染测试套件域，`TestBundleGuard` 未清空测试静态钩子与配置域；
- **[ENG-P1-3.3]** 8 个测试依赖宿主机 `CGSession` 解锁态、测试宿主加载 XIB 时提前生成真实 `NSStatusBar` 图标、`UpdateChecker.check()` 在测试中可能发起外网请求。

#### P2 Medium & P3 Low
- **[ENG-P2-2.3]** SPM 测试目标缺失 `.enableUpcomingFeature("StrictConcurrency")` 与大量多余 `@available(macOS 13.0, *)` 守卫；
- **[ENG-P2-3.4..3.8]** `ConfigStoreTests` 污染 `UserDefaults.standard`、4 处真实系统 Keychain 操作缺 `defer` 且有静默空过断言、`UIAndUtilityTests.swift:547-555` 双重 `sqlite3_close(db)` UB、`BarkNotifierTests` 多线程竞争无锁且 42 处壁钟等待、2 处已 mock 测试仍调真实 `skipIfHostSessionLocked()`、核心管线与 `ScriptRunner`/`WiFiMonitor`/`BLEScanner` 存在测试覆盖盲区；
- **[ENG-P2-4.1..4.2]** `.gitignore` 重复 `.worktrees/` 且缺失 `.claude/`、`.build/`、`.swiftpm/` 及 `Packages/FUnlockUI/.gitignore`；根目录滞留 `build/` 等构建产物；`package.json` 许可证声明 `ISC` 与 `LICENSE`（MIT）矛盾、Husky/Commitlint 漂移；
- **[ENG-P2-5.1..5.2]** `README.md` 与 `README.ja.md` 严重滞后于代码现状（仍写 macOS 13、7 个 Tab、603 个测试、旧架构路径等），缺 `PRIVACY.md`/`SECURITY.md`/`CHANGELOG.md`/`CONTRIBUTING.md`，6 个 `.lproj` 落后 97 键；
- **[ENG-P3-2.4, 5.3]** `FUnlockTheme` 死 token、`MediaRemote.h` 未收入工程索引、`Info.plist` 权限描述拼写 `"Funlock"` 大小写不统一、若干单测注释与冗余断言。

#### 已核实洁净项（Verified Clean）
1. 全部 5 个日志与脚本记录器在 `XCTestCase` 环境下均自动隔离到 `temporaryDirectory`，不会污染生产日志；
2. `ConfigStore.defaultSuiteName` 在测试中自动切换到 `com.fuhahah.Funlock.config.xctest`；
3. `Base.lproj` 与 `zh-Hans.lproj` 均精确包含 405 个键，零差集。

---

## 三、修复范围边界说明
- **可直接在代码 / CI / 测试层完成修复（本次 Wave 1–3 全量执行）**：所有安全加固（签名信任链代码逻辑、BLE 降级与导入边界、脚本校验、PII 脱敏、权限 entitlement）、并发/状态机/信号管线修复、`FUnlockCore` 修复、性能/功耗/生命周期修复、UI/无障碍/本地化修复、测试隔离与新增回归测试、CI/工作区卫生改造。
- **需外部 Apple Developer 凭据 / 架构切换决策（列入 Wave 4 Runbook）**：GitHub Secrets 注入 `Developer ID Application` `.p12` 与 Apple 公证 API Key；`SecurityService` 启用 `kSecUseDataProtectionKeychain: true`（需 Developer ID 签名与 Keychain Access Group entitlement）；`FUnManager` 向 `EngineReducer` 彻底切换的 ADR；6 种社区语言的 97 键专业翻译。
