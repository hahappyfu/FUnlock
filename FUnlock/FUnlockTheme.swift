// FUnlockTheme.swift
// 原生 macOS 语义层：保留 StatusPresentation / StatusTone 契约，
// 颜色全部改由系统语义色与用户强调色提供，不再硬编码 Surface/Accent hex。

import SwiftUI
import AppKit
import FUnlockUI

// MARK: - 系统语义色包装

/// 保留 `.color` 调用面：系统 NSColor 自身随外观 / 强调色 / 对比度设置动态切换。
struct DynamicToken {
    let nsColor: NSColor

    init(_ nsColor: NSColor) {
        self.nsColor = nsColor
    }

    var color: Color { Color(nsColor: nsColor) }
}

// MARK: - Token

enum FUnlockTheme {

    /// 表面与描边：系统语义色 + 精细半透明发丝描边
    enum Surface {
        static let canvas = DynamicToken(.windowBackgroundColor)
        static let sidebar = DynamicToken(.underPageBackgroundColor)
        static let card = DynamicToken(.controlBackgroundColor)
        static let well = DynamicToken(.quaternarySystemFill)
        static let border = DynamicToken(.separatorColor)
        static let borderStrong = DynamicToken(.tertiaryLabelColor)
    }

    enum Text {
        static let primary = DynamicToken(.labelColor)
        static let secondary = DynamicToken(.secondaryLabelColor)
        static let tertiary = DynamicToken(.tertiaryLabelColor)
    }

    /// 语义色：*Text 用于文字，*Fill 用于图形/填充；*TextAlt 保留给存量调用点
    enum State {
        static let safeText = DynamicToken(.systemGreen)
        static let safeTextAlt = DynamicToken(.systemGreen)
        static let safeFill = DynamicToken(.systemGreen)
        static let amberText = DynamicToken(.systemOrange)
        static let amberTextAlt = DynamicToken(.systemOrange)
        static let amberFill = DynamicToken(.systemOrange)
        static let dangerText = DynamicToken(.systemRed)
        static let dangerTextAlt = DynamicToken(.systemRed)
        static let dangerFill = DynamicToken(.systemRed)
    }

    enum Accent {
        static let base = DynamicToken(.controlAccentColor)
        static let hover = DynamicToken(.controlAccentColor)
        static let onAccent = DynamicToken(.alternateSelectedControlTextColor)
    }

    enum Radius {
        static let sm: CGFloat = 6
        static let md: CGFloat = 10
        static let lg: CGFloat = 12
        static let pill: CGFloat = 9999
    }

    /// 4/8pt 网格
    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 24
    }

    enum Motion {
        static var fast: Animation { .easeOut(duration: 0.12) }
        static var standard: Animation { .easeOut(duration: 0.15) }
        static var settle: Animation { .easeOut(duration: 0.20) }
    }
}

// MARK: - 状态语义契约（单一来源）

enum StatusTone: Equatable, Sendable {
    case safe, amber, danger, neutral

    /// 文字色
    var textColor: Color {
        switch self {
        case .safe: FUnlockTheme.State.safeText.color
        case .amber: FUnlockTheme.State.amberText.color
        case .danger: FUnlockTheme.State.dangerText.color
        case .neutral: FUnlockTheme.Text.secondary.color
        }
    }

    /// 图形/填充色（点、条、图标底）
    var fillColor: Color {
        switch self {
        case .safe: FUnlockTheme.State.safeFill.color
        case .amber: FUnlockTheme.State.amberFill.color
        case .danger: FUnlockTheme.State.dangerFill.color
        case .neutral: FUnlockTheme.Text.secondary.color
        }
    }

    /// sidebar / well 表面上的文字色（系统色已自适应对比度，与 textColor 同源）
    var altTextColor: Color {
        switch self {
        case .safe: FUnlockTheme.State.safeTextAlt.color
        case .amber: FUnlockTheme.State.amberTextAlt.color
        case .danger: FUnlockTheme.State.dangerTextAlt.color
        case .neutral: FUnlockTheme.Text.secondary.color
        }
    }

    var uiTone: UITone {
        switch self {
        case .safe: .safe
        case .amber: .amber
        case .danger: .danger
        case .neutral: .neutral
        }
    }
}

/// 四种主状态的单源映射：Sidebar / Popover / Overview / 诊断页全部消费它
struct StatusPresentation: Equatable, Sendable {
    let tone: StatusTone
    let icon: String
    let titleKey: String
    let detailKey: String?

    static func resolve(screen: ScreenState, connected: Bool, hasDevice: Bool) -> StatusPresentation {
        guard hasDevice else {
            return StatusPresentation(tone: .neutral,
                                      icon: "antenna.radiowaves.left.and.right",
                                      titleKey: "no_device",
                                      detailKey: nil)
        }
        switch screen {
        case .unlocked:
            return StatusPresentation(tone: .safe, icon: "lock.open.fill",
                                      titleKey: "mb_unlocked", detailKey: nil)
        case .locked:
            if connected {
                return StatusPresentation(tone: .amber, icon: "lock.fill",
                                          titleKey: "mb_locked", detailKey: nil)
            }
            return StatusPresentation(tone: .danger, icon: "wifi.slash",
                                      titleKey: "mb_disconnected", detailKey: nil)
        case .screensaver:
            return StatusPresentation(tone: .neutral, icon: "moon.zzz.fill",
                                      titleKey: "status_standby", detailKey: "status_screensaver")
        case .displaySleeping:
            return StatusPresentation(tone: .neutral, icon: "moon.zzz.fill",
                                      titleKey: "status_standby", detailKey: "status_display_sleeping")
        }
    }
}