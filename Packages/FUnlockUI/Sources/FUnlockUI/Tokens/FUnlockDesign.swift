// FUnlockDesign.swift
// Restrained Apple HIG design tokens and semantic tones.

import AppKit
import SwiftUI

public enum UITone: String, Equatable, Sendable, CaseIterable {
    case safe
    case amber
    case danger
    case accent
    case neutral

    public var textColor: Color {
        switch self {
        case .safe: FUnlockDesign.ToneColor.safe
        case .amber: FUnlockDesign.ToneColor.amber
        case .danger: FUnlockDesign.ToneColor.danger
        case .accent: FUnlockDesign.ToneColor.accent
        case .neutral: FUnlockDesign.Text.secondary
        }
    }

    public var fillColor: Color {
        switch self {
        case .safe: FUnlockDesign.ToneColor.safe
        case .amber: FUnlockDesign.ToneColor.amber
        case .danger: FUnlockDesign.ToneColor.danger
        case .accent: FUnlockDesign.ToneColor.accent
        case .neutral: FUnlockDesign.Text.secondary
        }
    }

    public func tintFill(reduceTransparency: Bool = false) -> Color {
        fillColor.opacity(reduceTransparency ? 0.16 : 0.08)
    }
}

public enum FUnlockDesign {

    public enum ToneColor {
        public static let safe = Color(nsColor: .systemGreen)
        public static let amber = Color(nsColor: .systemOrange)
        public static let danger = Color(nsColor: .systemRed)
        public static let accent = Color(nsColor: .controlAccentColor)
        public static let onAccent = Color(nsColor: .alternateSelectedControlTextColor)
    }

    public enum Surface {
        public static let windowCanvas = Color(nsColor: .windowBackgroundColor)
        public static let card = Color(nsColor: .controlBackgroundColor)
        public static let well = Color(nsColor: .quaternarySystemFill)
        public static let hover = adaptiveColor(
            light: NSColor.labelColor.withAlphaComponent(0.05),
            dark: NSColor.labelColor.withAlphaComponent(0.08)
        )
        public static let hairline = Color(nsColor: .separatorColor)
    }

    public enum Text {
        public static let primary = Color(nsColor: .labelColor)
        public static let secondary = Color(nsColor: .secondaryLabelColor)
        public static let tertiary = Color(nsColor: .tertiaryLabelColor)
    }

    public enum Space {
        public static let xxxs: CGFloat = 2
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let sm: CGFloat = 12
        public static let md: CGFloat = 16
        public static let lg: CGFloat = 20
        public static let xl: CGFloat = 24
    }

    public enum Radius {
        public static let xs: CGFloat = 4
        public static let sm: CGFloat = 6
        public static let md: CGFloat = 10
        public static let lg: CGFloat = 12
        public static let pill: CGFloat = 9999
    }

    public enum Motion {
        public static var fast: Animation { .easeOut(duration: 0.12) }
        public static var standard: Animation { .easeOut(duration: 0.16) }
        public static var smooth: Animation { .easeInOut(duration: 0.22) }
    }

    private static func adaptiveColor(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        })
    }
}
