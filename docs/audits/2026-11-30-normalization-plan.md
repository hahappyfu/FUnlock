# FUnlock 规模化发布规范化计划（审计 + 路线图）

- 日期：2026-11-30
- 审计对象：`main` @ `1a6e105`，版本 2.8.37（build 1528），公开 Release v2.8.37
- 假设负载：GitHub 直接分发、无自建服务端，用户量数百到数千；数据全部留在本机；自动更新经 GitHub Releases
- 结论：**代码质量与测试基础好（616 个测试函数，FUnlockCore 15 个包测试全绿），但发布链路目前是不可用于规模分发的状态**。最优先不是加功能，而是把「签名 → 公证 → 发布 → 自动更新」这条链修成可信、可验证、可回滚。

---

## 一、已核实的硬证据

在本机对公开 Release v2.8.37 做了只读校验（未运行其中代码）：

| 检查 | 结果 |
|---|---|
| `gh release view v2.8.37 --json assets` | 只有 `FUnlock.dmg`，**没有 `FUnlock.zip`** |
| `spctl -a -t open --context context:primary-signature FUnlock.dmg` | `rejected`，`source=no usable signature` |
| 挂载 DMG 后 `codesign -dv FUnlock.app` | `Signature=adhoc / TeamIdentifier=not set / Info.plist=not bound / Sealed Resources=none` |
| `spctl -a -vvv FUnlock.app` | `rejected`，`source=no usable signature` |
| `swift test --package-path Packages/FUnlockCore` | 15 tests，0 failures |
| 本地化 key 数 | Base/zh-Hans 404；da/de/ja/nb/sv/tr 各 308 |

---

## 二、问题清单（按严重度）

### Must fix（不修就不能面向公众分发）

#### F1. 公开发布产物是 ad-hoc 未签名、未公证的构建
- **证据**：v2.8.37 的 app 为 `Signature=adhoc`、`TeamIdentifier=not set`；`.github/workflows/ci.yml:39-46` 用 `CODE_SIGNING_ALLOWED=NO` 归档。README 自己也在 `README.md:244` 记录了 ad-hoc 签名会导致 TCC 辅助功能权限反复失效。
- **问题**：浏览器下载带 quarantine，Gatekeeper 会拒绝首次打开；即使右键绕过，TCC 以代码签名身份识别应用，每次更新 cdhash 变化后辅助功能授权可能丢失，用户表现为「更新后自动解锁失灵」。
- **修法**：申请 **Developer ID Application** 证书；Release 签名从当前的 `CODE_SIGN_IDENTITY = "Apple Development"` + `CODE_SIGN_STYLE = Automatic`（`project.pbxproj:824-825`）切到 Manual/Developer ID，或走 `xcodebuild -exportArchive` + `ExportOptions.plist`（`method` 改 `developer-id`）；`ENABLE_HARDENED_RUNTIME=YES` 已开；`notarytool submit --wait` 后 staple，Release job 用 `codesign -dv`、`spctl -a -vvv`、`stapler validate` 做门禁。
- **不修的后果**：每个新用户都要先过「应用已损坏/无法验证开发者」这一关；权限在更新后随机失效，差评与支持成本会淹没项目。

#### F2. 自动更新链路与发布资产不匹配，当前 100% 不可用
- **证据**：`FUnlock/UpdateDownloader.swift:36` 固定下载 `.../v<version>/FUnlock.zip`；最新 Release 只有 `.dmg`；`FUnlock/UpdateInstaller.swift:66-73` 要求新旧应用 `TeamIdentifier` 相同，而 ad-hoc 的 Team ID 解析为 nil，两端都 nil 直接判失败。
- **问题**：README 主打的「自动更新」在 v2.8.37 上必然失败：要么 404，要么 `teamIdMismatch`。存量 ad-hoc 用户即使拿到 zip，也无法自动跨到首个 Developer ID 版本，必须手动覆盖一次并重新授权。
- **修法**：发布同时产出 zip 与 DMG。顺序必须正确：签名 `.app` → 打临时 zip 交 `notarytool submit --wait` 公证 → 通过后对 `FUnlock.app` 执行 `stapler staple` → 再 `ditto -c -k --keepParent` 打最终 `FUnlock.zip`；DMG 则「打包 → `codesign` → 公证 → `stapler staple FUnlock.dmg`」。加端到端测试：从上一 tag 触发下载→验签→安装。
- **不修的后果**：自动更新是安全修复的下发通道；通道断了，任何漏洞都只能靠用户手动升级。

#### F3. CI 在任何 `v*` tag 上都会发布未签名 DMG（fail-open）
- **证据**：`.github/workflows/ci.yml:29-73`，release job 不依赖任何签名 secret，缺 secret 也照常构建并 `action-gh-release` 上传。
- **问题**：一次误推 tag 就把不可分发的产物发出去；与 README 的「Release 必须走团队签名」直接矛盾。发布流程没有单一事实源。
- **修法**：二选一——(a) 删除 release job，改为本地/受控机器发布；(b) 保留的话，签名物料缺失时 job 必须失败（`test -n "$CERT_P12"`），并且在 `codesign`/`spctl` 校验通过前不允许上传。
- **不修的后果**：发布事故只是时间问题，且事后无法从 tag 判断产物是否可信。

#### F4. 构建号在 Release 构建时直接改写受版本控制的 `Info.plist`
- **证据**：`FUnlock.xcodeproj/project.pbxproj:521` 的 Run Script 用 PlistBuddy 每次 Release 构建把 `CFBundleVersion` +1；当前 `Info.plist` 为 1528。
- **问题**：构建动作会弄脏工作区；不同机器/CI 构建号各自漂移；tag、`CFBundleShortVersionString`、build number 三者没有一致性校验。历史审计（2026-10-02 P3-2）已经踩过一次。
- **修法**：删除该 Run Script；把 `FUnlock/Info.plist:19-22` 的字面量 `2.8.37`/`1528` 改成 `$(MARKETING_VERSION)`/`$(CURRENT_PROJECT_VERSION)`，再用 tag/CI 注入（`xcodebuild ... MARKETING_VERSION=${TAG#v} CURRENT_PROJECT_VERSION=$GITHUB_RUN_NUMBER`）；CI 断言 `tag == CFBundleShortVersionString`。
- **不修的后果**：崩溃报告/诊断日志里的 build number 无法对应到确切源码，回滚与支持都变猜谜。

#### F5. 没有隐私政策与数据流向说明
- **证据**：仓库无 `PRIVACY.md`/隐私章节；应用会处理：Keychain 登录密码、BLE 设备名与 UUID、Wi-Fi SSID、iMessage 收件人、Bark key；会把锁屏/解锁事件发到用户配置的 Bark 服务器与用户自己的 Messages 账号；每天向 GitHub API 检查更新。支持德语/瑞典语/挪威语/丹麦语（GDPR 适用地区）。
- **问题**：处理密码与位置相关数据（SSID）的应用，没有可读的数据说明，无法回答用户「你们把密码传哪了」；欧盟用户有知情权要求。
- **修法**：写 `PRIVACY.md`（本地存储清单、保留期、第三方：GitHub 更新检查 / Bark / Messages、绝不外传密码）；About 页与 README 链接；诊断导出前明确告知包含哪些文件；日志保留期写清楚。
- **不修的后果**：一旦有安全研究者或用户质疑，项目没有可引用的承诺；也不利于建立「密码只在本机」的信任。

### Should fix（影响可靠性/可维护性，规模越大越痛）

#### F6. CI 门禁不完整
- **证据**：`ci.yml` 只跑 app scheme 的 `xcodebuild test`；FUnlockCore 包测试不在 scheme 里；无 lint/format；无本地化 key 对齐检查；`runs-on: macos-14` 未固定 Xcode 版本。
- **问题**：核心状态机的 15 个测试在当前 CI 里不会跑；格式与本地化靠人眼；Xcode 升级可能无声改变构建行为。
- **修法**：加 `swift test --package-path Packages/FUnlockCore`；固定 Xcode（`setup-xcode` 指定版本）；本地化 parity 只卡 Base vs zh-Hans。`swift-format` 与覆盖率基线延后到发布链路稳定后。
- **不修的后果**：重构核心逻辑时没有安全网，回归只能在用户机器上发现。

#### F7. 国际化缺口：6 种语言各缺 96 个 key，另有约 56 处硬编码中文
- **证据**：Base/zh-Hans 404 个 key，da/de/ja/nb/sv/tr 各 308；`UpdateInstaller.swift:12-15`、`UpdateDownloader.swift:26-28`、`iMessageNotifier.swift:99-105` 等错误文案直接写中文。
- **问题**：德语/日语用户会看到中英混排的错误弹窗；更新失败这类关键路径无法本地化。
- **修法（按评审建议分步）**：先把约 56 处硬编码中文迁入 `Localizable.strings`，保证 Base 与 zh-Hans 100% 对齐（非中文用户至少看到英文，而不是中文报错）；其余 6 种小语种明确「缺省回退英文」策略，不要求首发补齐 96×6；CI 只卡 Base vs zh-Hans 的 parity。
- **不修的后果**：非中文用户遇到问题时看不懂原因，只能卸载。

#### F8. 密钥落盘与 Keychain 语义需要核实/对齐文档
- **证据**：Bark key 存 UserDefaults（`BarkSettingsCard.swift:8,138`；`ConfigStore.swift:112` 只把它列为「导出敏感」）；Keychain 写入用 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`（`SecurityService.swift:42`）但未传 `kSecUseDataProtectionKeychain`。
- **问题**：macOS 上不显式使用 data protection keychain 时，item 落在 login keychain，`kSecAttrAccessible` 不提供 iOS 式的保证；`README.md:105` 的表述超出实际。Bark key 是第三方推送凭据，放 UserDefaults 明文不合适。
- **修法（按评审建议降级）**：不引入 Data Protection Keychain——Developer ID 下需要 `keychain-access-groups` + 内嵌 Provisioning Profile，否则 `SecItemAdd` 易报 `-34018`，维护成本高。保持 login keychain，把 Bark key 迁入 login keychain（带旧值迁移）；把 README/PRIVACY 的描述改成真实语义（login keychain 随登录解锁、不同步 iCloud）。
- **不修的后果**：安全承诺与实现不一致，属于最危险的一类文档债务。

#### F9. 强链接私有框架 MediaRemote，未来 macOS 可能启动即崩
- **证据**：`project.pbxproj:10` 把 `/System/Library/PrivateFrameworks/MediaRemote.framework` 放进 Frameworks 构建阶段；`SystemInteractionService.swift:535-548` 直接调用 `MRMediaRemote*`。锁屏私有 API 已用 `dlopen` + 降级（`lowlevel.c:116-140`），是正确做法。
- **问题**：Apple 一旦移走 MediaRemote，dyld 在启动阶段就失败，用户看到的是「应用打不开」，而不是「暂停播放不可用」。
- **修法**：改 weak link（`-weak_framework MediaRemote`）或与 SAC 一样 `dlopen`/`dlsym`，取不到就禁用「锁定时暂停播放」并在诊断页标降级。
- **不修的后果**：一次系统升级可能让所有用户的自动解锁一起消失。

#### F10. 用户事件脚本没有超时与进程回收
- **证据**：`FUnlock/ScriptRunner.swift:115-129`，`try? process.run()` 后既不等待也不设超时；每次锁屏/解锁事件都可能启动一个新进程。
- **问题**：用户脚本挂住时，每次事件留下一个僵尸进程，长期运行会积累；且没有任何日志说明脚本失败。
- **修法**：照抄同文件 `AutomationActionRunner` 的 10s 超时 + `terminate()` 模式，串行队列执行，失败写 AppLog（脚本输出不要进日志）。
- **不修的后果**：一个写错脚本的用户会在几天内积累数百个进程，表现为风扇狂转。

#### F11. 更新检查失败没有退避
- **证据**：`checkUpdate.swift:82-83` 只在成功拿到 tag 后写 `lastCheckAt`；失败分支不写。
- **问题**：离线/被墙用户每次解锁都会触发一次 GitHub 请求（`check()` 由 onUnlock 调用），每次都要等超时。
- **修法**：无论成功失败都记录「本次尝试时间」，失败用更长间隔（如 6h）退避；成功仍 24h。
- **不修的后果**：无网络环境下解锁变慢，且对 GitHub 产生无意义的请求。

#### F12. 更新临时目录会残留
- **证据**：`UpdateDownloader.swift:39-42` 每次用 `FUnlock-update-<UUID>`，成功后安装脚本删除，但应用中途退出/崩溃/取消时没有启动期清理。
- **问题**：`/tmp` 里会留下完整的 app 与 zip，长期累积占空间；也扩大本地攻击面。
- **修法**：启动时清理 24h 前的 `FUnlock-update-*`；下载前也清理一次。
- **不修的后果**：小问题，但属于「规模用户才会抱怨」的磁盘泄漏。

#### F13. 文档与仓库规范漂移
- **证据**：README 徽章写 macOS 13.0+（`README.md:6`）与「要求 macOS 13.0+」（`:265`），工程实际 `MACOSX_DEPLOYMENT_TARGET = 14.0`（`project.pbxproj:720`）；徽章写 Swift 5.7+，工程用 Swift 6 strict concurrency；无 `SECURITY.md`、`CHANGELOG.md`、`CONTRIBUTING.md`；`BUGS.md` 是手写表。
- **问题**：用户按 README 在 macOS 13 上安装会失败；安全研究者不知道如何私下报告漏洞；版本变更无人类可读记录。
- **修法**：README 改为 macOS 14+；加 SECURITY.md（私下报告渠道与响应时限）、CHANGELOG（按 tag）、CONTRIBUTING；BUGS.md 迁到 GitHub Issues 模板或标注为历史存档。
- **不修的后果**：支持成本上升，安全问题可能被公开披露而不是先修复。

#### F14. 支持与诊断能力不足
- **证据**：无崩溃上报依赖；`DiagnosticsView.swift:425-495` 只打包日志文件，不含应用版本/build、macOS 版本、权限状态、设备型号等上下文；Release 虽生成 `dwarf-with-dsym`（`project.pbxproj:766`）但 CI 不归档 `.dSYM`；无「一键重置/卸载清理」。
- **问题**：用户报「不解锁」时，拿到的日志无法对应版本与权限状态；用户提交 `.ips` 崩溃日志时无法符号化；卸载后 Keychain 密码、`~/Library/Logs/FUnlock`、Application Scripts 仍残留。
- **修法**：诊断包加 `system-info.txt`（版本/build、macOS、机型、AX/蓝牙/定位权限状态、配置摘要脱敏）；CI 归档 `.dSYM`；README 写卸载/清理步骤（「一键重置」UI 延后）。
- **不修的后果**：每个支持请求都要多轮追问，规模越大越不可持续。

#### F15. 自动更新安装脚本硬编码 `/Applications` 且替换无备份回滚
- **证据**：`FUnlock/UpdateInstaller.swift:33` 固定 `APP="/Applications/FUnlock.app"`；`:41-42` 先 `rm -rf "$APP"` 再 `mv "$STAGING" "$APP"`，`mv` 失败即丢失旧版。
- **问题**：装在 `~/Applications` 或其它目录的用户更新会写错位置或因权限失败；替换阶段失败会留下「无应用」状态。
- **修法**：目标路径改用当前运行实例的 `Bundle.main.bundleURL`（处理 App Translocation/只读卷，失败则提示手动安装）；替换改为 `mv "$APP" "$BACKUP" && mv "$STAGING" "$APP"`，成功后再删 backup，失败回滚。
- **不修的后果**：非标准安装路径用户永远更新失败；一次磁盘/权限异常可能把应用删没。

### Nice to have（加固与小优化）

#### F16. GitHub Actions 供应链加固
- **证据**：`actions/checkout@v4`、`softprops/action-gh-release@v2` 用 tag 而非 commit SHA；`permissions: contents: write` 在 workflow 级，test job 也拿到写权限；Release 无校验和文件。
- **修法**：action 固定到 SHA；`permissions` 收到 release job；发布 `SHA256SUMS`。
- **收益**：防止 action 供应链被劫持后直接改写 Release。

#### F17. 更新包在验签前先解压
- **证据**：`UpdateDownloader.swift` 先 `unzip` 再 `UpdateInstaller.install` 验签。
- **问题**：GitHub Release 被攻破时，恶意 zip 可在验签前利用 zip-slip/解压炸弹。概率低，但这是自动更新通道。
- **修法**：发布 `SHA256SUMS`，下载后先比对 hash；限制下载大小；解压用 `ditto -x -k` 并校验解压路径都在临时目录内。

#### F18. 预发布版本比较过于宽松
- **证据**：`UpdateChecker.compareVersions` 把 `2.8.38-beta` 解析为 `[2,8,38]`，会判定比 `2.8.37` 新。
- **问题**：一旦启用 beta tag，稳定用户会被推去 beta（GitHub latest 目前排除 prerelease，所以暂时不触发）。
- **修法**：若引入 beta 通道，版本解析支持 prerelease 排序或只接受 `vX.Y.Z` 格式。

#### F19. 超大文件混职责（可选重构）
- **证据**：`SystemInteractionService.swift` 950 行，同时管屏幕状态、键盘注入、媒体控制、通知、告警；`RangeRailView.swift` 606 行。
- **问题**：改一处要读全文件，测试也只能整文件注入；不是当前故障源，但会拖慢后续修复。
- **修法**：按现有职责拆（ScreenState / KeyboardInjection / MediaControl / Notifications），只在下一次改到该文件时做；不要为拆而拆。

---

## 三、规范化路线图（建议顺序）

### P0 发布信任链（1–2 天）——不修不能发版
1. 准备 Developer ID Application 证书、notarytool 凭据（Apple ID + app-specific password 或 API key），存 GitHub Secrets；Release 签名从当前的 `Apple Development` + Automatic（`project.pbxproj:824-825`）切到 Developer ID（Manual，或 `xcodebuild -exportArchive` + `ExportOptions.plist` 的 `method=developer-id`）。
2. 改 release job，严格按顺序：签名 `.app` → 打临时 zip 交 `notarytool submit --wait` → 通过后 `stapler staple FUnlock.app` → `ditto -c -k --keepParent` 打最终 `FUnlock.zip`；DMG 则打包 → `codesign` → 公证 → `stapler staple FUnlock.dmg` → 上传 zip + DMG + `SHA256SUMS`。
3. 删除/禁用「无签名也发布」的路径；签名物料缺失时 job 失败。
4. 删除 `project.pbxproj:521` 的 PlistBuddy 脚本；把 `Info.plist:19-22` 的字面量 `2.8.37`/`1528` 改为 `$(MARKETING_VERSION)`/`$(CURRENT_PROJECT_VERSION)`，由 tag 与 CI run number 注入。
5. 发布门禁：`codesign -dv` 含 `Authority=Developer ID Application` 与正确 TeamIdentifier；`spctl -a -vvv` 对 app 与 dmg 均 accepted；`stapler validate` 通过；tag == `CFBundleShortVersionString`；`lipo -info` 含 arm64+x86_64（v2.8.37 已是 universal，守住即可）；归档 `.dSYM` 为 workflow artifact；在 `~/Applications` 路径做一次更新安装测试。
6. 首个签名版的 Release Notes 写明：存量 ad-hoc 用户不能自动更新，需手动下载覆盖一次，并重新授予辅助功能权限（TCC 身份变化）。
7. 顺手把 README 的 `macOS 13.0+` 改为 `macOS 14.0+`，Swift 版本声明与工程一致。

**验收**：对一个预发布 tag 走完整流程；另一台从未装过 FUnlock 的 Mac 上从浏览器下载 DMG，双击可直接打开、无需右键；辅助功能授权后重启仍在；从上一版触发自动更新能完成下载→验签→安装→重启；`~/Applications` 安装同样能更新；`.dSYM` artifact 可下载。

### P1 隐私与密钥（1–2 天）
1. `PRIVACY.md` + About/README 链接 + 诊断导出告知。
2. Keychain 不引入 Data Protection Keychain；把 README 的保护描述改成 login keychain 的真实语义；Bark key 从 UserDefaults 迁入 login keychain（带旧值迁移）。
3. 日志脱敏复核：`passwordLength`、`recipient`、`ssid`、设备名；诊断包加 `system-info.txt`；CI 归档 `.dSYM`。
4. README 写清卸载/清理步骤；「一键重置」UI 延后。

**验收**：新文档能回答「密码去哪了」；`grep -r` 确认敏感字段不落明文；Bark key 不再出现在 UserDefaults。

### P2 CI 质量门禁（1–2 天）
1. 加 `swift test --package-path Packages/FUnlockCore`。
2. 固定 Xcode 版本。
3. 本地化 key parity 脚本：只卡 Base vs zh-Hans（小语种缺省回退英文）。
4. action 固定 SHA、per-job permissions、发布校验和。
5. `swift-format`/覆盖率基线延后到发布链路稳定后再做。

**验收**：核心包测试失败会红；Base/zh-Hans 缺 key 会红；`main` 保护要求 CI 通过。

### P3 国际化与文档（2–3 天）
1. 56 处硬编码中文错误文案迁入 Localizable，Base 与 zh-Hans 对齐；小语种明确英文回退（不要求首发补齐 96×6）。
2. 加 SECURITY.md、CHANGELOG.md、CONTRIBUTING.md；README 的 macOS 14+/Swift 版本修正在 P0 已做。

**验收**：Base/zh-Hans parity 100%；`grep` 用户可见字符串无中文硬编码（注释与日志除外）。

### P4 运行期健壮性（2–3 天）
1. MediaRemote 改 weak link/dlopen，失败时禁用对应功能并在诊断页显示降级（优先）。
2. `ScriptRunner.runScript` 加 10s 超时 + terminate + 日志（优先）。
3. 更新安装路径改用 `Bundle.main.bundleURL` + 备份回滚（F15）。
4. 更新检查失败退避；启动清理旧更新目录。
5. 更新下载先校验 hash/大小，再解压；解压路径校验。

**验收**：每个改动配一个单测（超时、退避、清理、降级、hash 不匹配拒绝、安装路径/回滚）。

### P5 可选重构
- 只在下次触碰 `SystemInteractionService` 时按职责拆分；不单独开重构 PR。

---

## 四、发布检查清单（建议固化到 `docs/release-checklist.md`）

- [ ] `git status` 干净；tag 与 `CFBundleShortVersionString` 一致
- [ ] `xcodebuild archive` 使用 Developer ID，`ENABLE_HARDENED_RUNTIME=YES`
- [ ] `codesign -dv`：Authority=Developer ID Application；TeamIdentifier 正确
- [ ] `notarytool submit --wait` 成功；`stapler staple` 成功；`stapler validate` 通过
- [ ] `spctl -a -vvv` 对 app 与 dmg 均 accepted
- [ ] `Info.plist` 使用 `$(MARKETING_VERSION)`/`$(CURRENT_PROJECT_VERSION)`，tag 与版本一致
- [ ] `lipo -info` 含 arm64 与 x86_64
- [ ] `.dSYM` 已作为 workflow artifact 归档
- [ ] Release 同时包含 `FUnlock.zip`、`FUnlock.dmg`、`SHA256SUMS`
- [ ] 从上一版触发自动更新：下载→验签→安装→重启→辅助功能仍有效
- [ ] 在 `~/Applications` 安装一次并完成自动更新
- [ ] 在未安装过的干净 Mac 上从浏览器下载并首次打开
- [ ] 首个签名版 Release Notes 含手动迁移与重新授权说明
- [ ] CHANGELOG 已更新；隐私相关变更已检查

---

## 五、本次未检查

- 未运行 app 全量测试（616 个测试函数）：会启动 UI 测试并可能抢占当前会话，只跑了 FUnlockCore 包测试（15/15 通过）。
- 未在干净 Mac / 其他 macOS 版本上验证 Gatekeeper 与 TCC 行为（结论来自本机 `spctl`/`codesign` 与 README 自述）。
- 未验证 Keychain item 的实际保护属性（需要在签名构建上读取 `SecItemCopyMatching` 属性）。
- 未审计全部 27k 行代码；重点读了发布/更新/密码/脚本/日志/配置路径。上一轮 2026-10-02 的运行期缺陷清单（CPU 空转、intruded 误报等）不在本计划重复。

---

## 六、反重力评审结论（2026-11-30，已逐条核实）

结论：F1–F5 全部成立、无误判；评审补充的 3 个执行细节与 5 个规模风险已核实并并入本计划。

**已采纳**
- F2 公证顺序修正：zip 不能直接 staple，必须先 staple `.app` 再重新打包。
- F4 补充：`Info.plist:19-22` 是字面量，必须改成 `$(MARKETING_VERSION)`/`$(CURRENT_PROJECT_VERSION)` 才能注入。
- F1/F3 补充：Release 当前是 `Apple Development` + Automatic（`project.pbxproj:824-825`），需切 Developer ID（Manual 或 `-exportArchive`）。
- 新增 F15：安装脚本硬编码 `/Applications` 且替换无回滚。
- P0 增加：存量 ad-hoc 用户迁移说明、dSYM 归档、Universal Binary 门禁、非 `/Applications` 安装测试。
- 优先级调整：README macOS 14+ 提前到 P0；F9/F10 提到 P4 最前。
- 降级：不引入 Data Protection Keychain；小语种不做 96×6 首发卡点；`swift-format`/覆盖率延后；一键重置 UI 延后。

**评审提到但已确认不是问题**
- Universal Binary：v2.8.37 的 app 已是 `Mach-O universal (x86_64 arm64)`，保留门禁即可。
