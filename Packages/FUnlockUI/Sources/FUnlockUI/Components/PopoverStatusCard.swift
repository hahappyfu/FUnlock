// PopoverStatusCard.swift
// Borderless Apple Control Center style device header for MenuBarPopover.

import SwiftUI

public struct PopoverStatusCard: View {
    public let deviceName: String
    public let deviceIcon: String
    public let statusTitle: String
    public let statusTone: UITone
    public let isBreathing: Bool
    public let signalText: String
    public let signalLabel: String
    public let hasSignal: Bool

    public init(
        deviceName: String,
        deviceIcon: String,
        statusTitle: String,
        statusTone: UITone,
        isBreathing: Bool,
        signalText: String,
        signalLabel: String,
        hasSignal: Bool
    ) {
        self.deviceName = deviceName
        self.deviceIcon = deviceIcon
        self.statusTitle = statusTitle
        self.statusTone = statusTone
        self.isBreathing = isBreathing
        self.signalText = signalText
        self.signalLabel = signalLabel
        self.hasSignal = hasSignal
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: deviceIcon)
                .font(.title3)
                .foregroundStyle(FUnlockDesign.Text.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(deviceName)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(FUnlockDesign.Text.primary)
                    .lineLimit(1)
                    .layoutPriority(1)

                HStack(spacing: 5) {
                    StatusDot(tone: statusTone, isBreathing: isBreathing)
                    Text(statusTitle)
                        .font(.caption)
                        .foregroundStyle(FUnlockDesign.Text.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 2) {
                Text(signalText)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(hasSignal ? FUnlockDesign.Text.primary : FUnlockDesign.Text.secondary)
                    .fixedSize()
                Text(signalLabel)
                    .font(.caption2)
                    .foregroundStyle(FUnlockDesign.Text.tertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }
}

#Preview("PopoverStatusCard") {
    VStack(spacing: 0) {
        PopoverStatusCard(
            deviceName: "Apple Watch Series 7",
            deviceIcon: "applewatch",
            statusTitle: "已解锁",
            statusTone: .safe,
            isBreathing: true,
            signalText: "-56 dBm",
            signalLabel: "信号极佳",
            hasSignal: true
        )
        Divider().padding(.horizontal, 10)
        PopoverStatusCard(
            deviceName: "Apple Watch Series 7",
            deviceIcon: "applewatch",
            statusTitle: "已解锁",
            statusTone: .safe,
            isBreathing: false,
            signalText: "-- dBm",
            signalLabel: "无信号",
            hasSignal: false
        )
    }
    .frame(width: 304)
}
