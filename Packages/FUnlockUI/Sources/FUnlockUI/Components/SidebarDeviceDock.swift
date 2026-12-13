// SidebarDeviceDock.swift
// Quiet borderless macOS sidebar bottom telemetry footer.

import SwiftUI

public struct SidebarDeviceDock: View {
    public let deviceName: String
    public let deviceIcon: String
    public let statusTitle: String
    public let statusTone: UITone
    public let signalText: String
    public let versionText: String
    public let aboutAccessibilityLabel: String
    public let onOpenAbout: () -> Void

    @State private var isHoveringAbout = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        deviceName: String,
        deviceIcon: String,
        statusTitle: String,
        statusTone: UITone,
        signalText: String,
        versionText: String,
        aboutAccessibilityLabel: String,
        onOpenAbout: @escaping () -> Void
    ) {
        self.deviceName = deviceName
        self.deviceIcon = deviceIcon
        self.statusTitle = statusTitle
        self.statusTone = statusTone
        self.signalText = signalText
        self.versionText = versionText
        self.aboutAccessibilityLabel = aboutAccessibilityLabel
        self.onOpenAbout = onOpenAbout
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    StatusDot(tone: statusTone)
                    Text(deviceName)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(FUnlockDesign.Text.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(deviceName)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(deviceName))

                Button(action: onOpenAbout) {
                    HStack(spacing: 5) {
                        Text(statusTitle)
                            .foregroundStyle(FUnlockDesign.Text.secondary)
                        Text("·")
                            .foregroundStyle(FUnlockDesign.Text.tertiary)
                        Text(signalText)
                            .monospacedDigit()
                            .foregroundStyle(FUnlockDesign.Text.secondary)
                        Text("·")
                            .foregroundStyle(FUnlockDesign.Text.tertiary)
                        Text(versionText)
                            .monospacedDigit()
                            .foregroundStyle(isHoveringAbout ? FUnlockDesign.Text.secondary : FUnlockDesign.Text.tertiary)
                        Spacer(minLength: 0)
                    }
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isHoveringAbout = $0 }
                .animation(reduceMotion ? nil : FUnlockDesign.Motion.fast, value: isHoveringAbout)
                .accessibilityLabel(Text("\(deviceName), \(statusTitle), \(signalText), \(versionText)"))
                .accessibilityValue(Text(statusTitle))
                .accessibilityHint(Text(aboutAccessibilityLabel))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}

#Preview("SidebarDeviceDock") {
    SidebarDeviceDock(
        deviceName: "Apple Watch Series 7",
        deviceIcon: "applewatch",
        statusTitle: "已解锁",
        statusTone: .safe,
        signalText: "-58 dBm",
        versionText: "FUnlock 2.8.37 (1537)",
        aboutAccessibilityLabel: "关于 FUnlock"
    ) {}
    .frame(width: 216)
}
