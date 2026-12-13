// NoticeAndToast.swift
// Quiet native macOS notice banner and material floating toast.

import SwiftUI

public struct NoticeBanner: View {
    public var tone: UITone
    public var icon: String?
    public let title: String
    public var message: String?
    public var actionTitle: String?
    public var action: (() -> Void)?

    public init(
        tone: UITone = .amber,
        icon: String? = nil,
        title: String,
        message: String? = nil,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.tone = tone
        self.icon = icon
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: FUnlockDesign.Radius.md, style: .continuous)
        HStack(alignment: .center, spacing: FUnlockDesign.Space.sm) {
            Image(systemName: icon ?? defaultIcon)
                .font(.callout)
                .foregroundStyle(iconColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(FUnlockDesign.Text.primary)
                if let message, !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(FUnlockDesign.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: FUnlockDesign.Space.xs)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, FUnlockDesign.Space.md)
        .background(shape.fill(FUnlockDesign.Surface.card))
        .overlay(shape.strokeBorder(FUnlockDesign.Surface.hairline, lineWidth: 1))
    }

    private var iconColor: Color {
        switch tone {
        case .amber: UITone.amber.textColor
        case .danger: UITone.danger.textColor
        case .safe: UITone.safe.textColor
        case .accent, .neutral: FUnlockDesign.Text.secondary
        }
    }

    private var defaultIcon: String {
        switch tone {
        case .safe: "checkmark.circle"
        case .amber: "exclamationmark.triangle"
        case .danger: "exclamationmark.octagon"
        case .accent, .neutral: "info.circle"
        }
    }
}

public struct FloatingToast: View {
    public let message: String
    public let icon: String
    public let iconColor: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(message: String, icon: String, tone: UITone) {
        self.message = message
        self.icon = icon
        self.iconColor = tone.textColor
    }

    public init(message: String, icon: String, color: Color) {
        self.message = message
        self.icon = icon
        self.iconColor = color
    }

    public var body: some View {
        let shape = Capsule()
        HStack(spacing: FUnlockDesign.Space.xs) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .foregroundStyle(FUnlockDesign.Text.primary)
        }
        .padding(.horizontal, FUnlockDesign.Space.md)
        .padding(.vertical, 7)
        .background(
            shape
                .fill(
                    reduceTransparency
                        ? AnyShapeStyle(FUnlockDesign.Surface.card)
                        : AnyShapeStyle(.regularMaterial)
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.10),
                    radius: 8,
                    x: 0,
                    y: 3
                )
        )
        .overlay(shape.strokeBorder(FUnlockDesign.Surface.hairline, lineWidth: 1))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

#Preview("Notice & Toast") {
    VStack(spacing: 12) {
        NoticeBanner(
            tone: .amber,
            title: "辅助功能权限未开启，自动解锁无法注入密码",
            message: "如已授权仍提示，请在系统设置中关闭该权限后再重新开启",
            actionTitle: "前往设置"
        ) {}
        FloatingToast(message: "Apple Watch 已连接", icon: "antenna.radiowaves.left.and.right", tone: .safe)
    }
    .padding()
    .frame(width: 520)
}
