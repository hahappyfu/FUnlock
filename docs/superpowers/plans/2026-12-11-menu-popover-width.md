# 菜单弹窗宽度稳定性 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 消除菜单开关与暂停操作时 304→282→304 pt 的宽度抖动和右栏裁切，保持高度变化正常。

**Architecture:** 保留现有 NSPopover/NSHostingController 和 SwiftUI 根视图。为固定宽度建立单一来源，初次显示及后续 resize 均采用该值；不要让 fittingSize 的瞬时变化改写宽度，高度继续使用现有测量逻辑。

**Tech Stack:** SwiftUI、AppKit、XCTest、Xcodebuild

**Spec:** `docs/superpowers/specs/2026-12-11-menu-popover-width-design.md`

## Global Constraints
- 固定宽度 304 pt；不新增依赖；不修改开关业务逻辑或蓝色加载动画。
- 保留现有未提交的 `FUnlock/FUnLockCoordinator.swift`、`FUnlock/Info.plist`、`FUnlockTests/SignalPipelineTests.swift` 改动；不提交或覆盖用户改动。
- 对额外 resize 删除或动画守卫，先证明必要性再决定，不能混入宽度修复。

## Review Focus
- 总开关反复切换：弹窗宽度不缩至 282 pt，右侧文字和快捷键不裁切；由 Task 1 回归测试及手动验收覆盖。
- 暂停选项展开与收起：宽度不变，高度仍调整；由 Task 1 高度测试及手动验收覆盖。
- 首次弹出与再次弹出：宽度恒定，菜单锚点不跳；由 Task 1 手动验收覆盖。
- 信号强弱、设备名及本地化长文案：右栏仍可见，既有截断规则不被改变；由 Task 1 手动验收覆盖。
- 连续快速操作：不出现延迟回弹或弹窗高度卡住；由 Task 1 手动验收覆盖。

---

### Task 1: 统一 popover 宽度并验收

**Files:**
- Modify: `FUnlock/MenuBarPopover.swift:63`（声明并使用固定宽度来源）
- Modify: `FUnlock/AppDelegate.swift:728-790`（初次显示与 resize 统一宽度，保留高度计算）
- Modify: `FUnlockTests/UATVisualTests.swift:18-44`（同步旧宽度期望）
- Test: 优先扩展 `FUnlockTests/UATVisualTests.swift`；若现有测试无法表达尺寸不变量，再加最小聚焦测试，避免新建测试框架。

**Interfaces:**
- Produces: `MenuBarPopoverView.preferredWidth: CGFloat`，值为 `304`，视图与 AppDelegate 共用。
- Preserves: `AppDelegate.resizePopoverToFit()` 的高度更新行为及 `MenuBarPopoverView.onResizeRequest` 调用链。

- [ ] **Step 1: 写失败检查**：先阅读现有尺寸测试与 `resizePopoverToFit()` 源码；测试约束视图固定宽度、初次显示宽度和 resize 目标宽度一致为 304 pt，同时证明暂停展开可改变高度而不改宽度。若 AppKit 动态尺寸难以自动验证，保留可自动检查的静态尺寸断言并记录手动检查方式。
- [ ] **Step 2: 运行聚焦测试使其变红**：`xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock -only-testing:FUnlockTests/UATVisualTests`（若项目需要指定 destination，从现有测试命令沿用）；记录与旧 282 pt 冲突的失败输出。
- [ ] **Step 3: 最小修复**：在 `MenuBarPopoverView` 定义并使用 `preferredWidth`；`AppDelegate` 初次 `contentSize` 和 `resizePopoverToFit()` 宽度均使用该来源，保持既有高度测量/动画逻辑。核实 `enabled` 是否改变高度后再决定是否保留其 `notifyResize()`；默认保留。不要混入额外动画守卫。
- [ ] **Step 4: 同步视觉测试并运行**：旧 282 pt 断言改为共用宽度或 304 pt；重复聚焦测试并运行 `xcodebuild test -project FUnlock.xcodeproj -scheme FUnlock`（沿用可用 destination）。记录实际通过/失败。
- [ ] **Step 5: 手动视觉验收**：运行 app，分别反复切换总开关、展开/收起暂停、关闭重开菜单并快速连续操作，观察右缘/快捷键/高度；与视频对应位置比较。若无法运行 GUI，明确标记未验证，不推断成功。
- [ ] **Step 6: 交付审核**：汇报变更文件与差异、红绿测试证据、手动检查结果、未完成项；不提交，由 Claude 独立审核。
