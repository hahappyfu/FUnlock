// StatusIndicators.swift
// Quiet Apple-native status dot, neutral device emblem, and signal bars.

import SwiftUI

public struct StatusDot: View {
    public let tone: UITone
    public var isBreathing: Bool
    public var size: CGFloat

    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(tone: UITone, isBreathing: Bool = false, size: CGFloat = 6.5) {
        self.tone = tone
        self.isBreathing = isBreathing
        self.size = size
    }

    public var body: some View {
        Circle()
            .fill(tone.fillColor)
            .frame(width: size, height: size)
            .scaleEffect(shouldPulse && pulse ? 1.15 : 1.0)
            .opacity(shouldPulse ? (pulse ? 1.0 : 0.68) : 1.0)
            .accessibilityHidden(true)
            .onAppear { syncPulse() }
            .onChange(of: isBreathing) { _, _ in syncPulse() }
            .onChange(of: reduceMotion) { _, _ in syncPulse() }
            .onChange(of: tone) { _, _ in syncPulse() }
    }

    private var shouldPulse: Bool {
        isBreathing && !reduceMotion && tone == .safe
    }

    private func syncPulse() {
        if shouldPulse {
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                pulse = true
            }
        } else {
            withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.fast) {
                pulse = false
            }
        }
    }
}

public struct StatusPill: View {
    public let title: String
    public let tone: UITone
    public var isBreathing: Bool
    public var accessibilityLabelText: String?

    public init(
        title: String,
        tone: UITone,
        isBreathing: Bool = false,
        accessibilityLabel: String? = nil
    ) {
        self.title = title
        self.tone = tone
        self.isBreathing = isBreathing
        self.accessibilityLabelText = accessibilityLabel
    }

    public var body: some View {
        HStack(spacing: 5) {
            StatusDot(tone: tone, isBreathing: isBreathing)
            Text(title)
                .font(.caption)
                .foregroundStyle(FUnlockDesign.Text.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(accessibilityLabelText ?? title))
    }
}

public struct DeviceEmblem: View {
    public enum Style: Sendable {
        case mini
        case compact
        case hero
    }

    public let systemImage: String
    public var tone: UITone
    public var style: Style

    public init(systemImage: String, tone: UITone = .neutral, style: Style = .compact) {
        self.systemImage = systemImage
        self.tone = tone
        self.style = style
    }

    public var body: some View {
        Group {
            switch style {
            case .mini:
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(FUnlockDesign.Text.secondary)
                    .frame(width: 18, height: 18)
            case .compact:
                RoundedRectangle(cornerRadius: FUnlockDesign.Radius.sm, style: .continuous)
                    .fill(FUnlockDesign.Surface.well)
                    .overlay(
                        Image(systemName: systemImage)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(FUnlockDesign.Text.secondary)
                    )
                    .frame(width: 28, height: 28)
            case .hero:
                RoundedRectangle(cornerRadius: FUnlockDesign.Radius.md, style: .continuous)
                    .fill(FUnlockDesign.Surface.well)
                    .overlay(
                        Image(systemName: systemImage)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(FUnlockDesign.Text.primary)
                    )
                    .frame(width: 36, height: 36)
            }
        }
        .accessibilityHidden(true)
    }
}

public struct SignalStrengthBars: View {
    public enum Size: Sendable {
        case mini
        case compact
        case regular

        var barWidth: CGFloat {
            switch self {
            case .mini: 2.5
            case .compact: 2.5
            case .regular: 3.0
            }
        }

        var spacing: CGFloat {
            switch self {
            case .mini: 1.5
            case .compact: 2.0
            case .regular: 2.0
            }
        }

        var baseHeight: CGFloat {
            switch self {
            case .mini: 3.5
            case .compact: 3.5
            case .regular: 4.0
            }
        }

        var stepHeight: CGFloat {
            switch self {
            case .mini: 1.5
            case .compact: 1.6
            case .regular: 1.8
            }
        }

        var frameHeight: CGFloat {
            baseHeight + 4 * stepHeight
        }
    }

    nonisolated public static func clampedLevel(_ activeBars: Int, total: Int = 5) -> Int {
        min(max(activeBars, 0), max(total, 1))
    }

    public let activeBars: Int
    public var tone: UITone
    public var size: Size

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(activeBars: Int, tone: UITone = .neutral, size: Size = .regular) {
        self.activeBars = activeBars
        self.tone = tone
        self.size = size
    }

    public var body: some View {
        let level = Self.clampedLevel(activeBars)
        let activeFill = tone == .amber ? UITone.amber.fillColor : FUnlockDesign.Text.secondary
        HStack(alignment: .bottom, spacing: size.spacing) {
            ForEach(0..<5, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.2, style: .continuous)
                    .fill(index < level ? activeFill : Color.primary.opacity(0.14))
                    .frame(
                        width: size.barWidth,
                        height: size.baseHeight + CGFloat(index) * size.stepHeight
                    )
            }
        }
        .frame(height: size.frameHeight, alignment: .bottom)
        .animation(reduceMotion ? nil : FUnlockDesign.Motion.standard, value: level)
        .accessibilityHidden(true)
    }
}

#Preview("Status Indicators") {
    VStack(spacing: 12) {
        HStack(spacing: 12) {
            StatusPill(title: "已解锁", tone: .safe, isBreathing: true)
            StatusPill(title: "已锁定", tone: .amber)
            StatusPill(title: "已断开", tone: .danger)
            StatusPill(title: "待机", tone: .neutral)
        }
        HStack(spacing: 16) {
            DeviceEmblem(systemImage: "applewatch", style: .hero)
            DeviceEmblem(systemImage: "applewatch", style: .compact)
            DeviceEmblem(systemImage: "applewatch", style: .mini)
            SignalStrengthBars(activeBars: 4, size: .regular)
            SignalStrengthBars(activeBars: 2, tone: .amber, size: .compact)
        }
    }
    .padding()
}
