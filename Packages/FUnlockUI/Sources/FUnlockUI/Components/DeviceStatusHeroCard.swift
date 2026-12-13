// DeviceStatusHeroCard.swift
// Native macOS Form section content for device status, unconfigured state, and candidate rows.

import SwiftUI

public struct DeviceHeroData: Equatable, Sendable {
    public let deviceName: String
    public let deviceIcon: String
    public let statusTitle: String
    public let statusTone: UITone
    public let scenarioText: String
    public let scenarioTone: UITone
    public let signalText: String
    public let activeSignalBars: Int
    public let hasSignal: Bool

    public init(
        deviceName: String,
        deviceIcon: String,
        statusTitle: String,
        statusTone: UITone,
        scenarioText: String,
        scenarioTone: UITone,
        signalText: String,
        activeSignalBars: Int,
        hasSignal: Bool
    ) {
        self.deviceName = deviceName
        self.deviceIcon = deviceIcon
        self.statusTitle = statusTitle
        self.statusTone = statusTone
        self.scenarioText = scenarioText
        self.scenarioTone = scenarioTone
        self.signalText = signalText
        self.activeSignalBars = activeSignalBars
        self.hasSignal = hasSignal
    }
}

public struct DeviceHeroLabels: Equatable, Sendable {
    public let calibrateTitle: String
    public let changeDeviceTitle: String
    public let unbindTitle: String
    public let moreActionsLabel: String

    public init(
        calibrateTitle: String,
        changeDeviceTitle: String,
        unbindTitle: String,
        moreActionsLabel: String
    ) {
        self.calibrateTitle = calibrateTitle
        self.changeDeviceTitle = changeDeviceTitle
        self.unbindTitle = unbindTitle
        self.moreActionsLabel = moreActionsLabel
    }
}

public struct DeviceStatusSectionContent<ExtraContent: View>: View {
    public let data: DeviceHeroData
    public let labels: DeviceHeroLabels
    public var isDevicePickerExpanded: Bool
    public let onOpenCalibration: () -> Void
    public let onToggleDevicePicker: () -> Void
    public let onUnbind: () -> Void
    private let extraContent: ExtraContent

    public init(
        data: DeviceHeroData,
        labels: DeviceHeroLabels,
        isDevicePickerExpanded: Bool = false,
        onOpenCalibration: @escaping () -> Void,
        onToggleDevicePicker: @escaping () -> Void,
        onUnbind: @escaping () -> Void,
        @ViewBuilder extraContent: () -> ExtraContent
    ) {
        self.data = data
        self.labels = labels
        self.isDevicePickerExpanded = isDevicePickerExpanded
        self.onOpenCalibration = onOpenCalibration
        self.onToggleDevicePicker = onToggleDevicePicker
        self.onUnbind = onUnbind
        self.extraContent = extraContent()
    }

    public init(
        data: DeviceHeroData,
        labels: DeviceHeroLabels,
        isDevicePickerExpanded: Bool = false,
        onOpenCalibration: @escaping () -> Void,
        onToggleDevicePicker: @escaping () -> Void,
        onUnbind: @escaping () -> Void
    ) where ExtraContent == EmptyView {
        self.init(
            data: data,
            labels: labels,
            isDevicePickerExpanded: isDevicePickerExpanded,
            onOpenCalibration: onOpenCalibration,
            onToggleDevicePicker: onToggleDevicePicker,
            onUnbind: onUnbind
        ) {
            EmptyView()
        }
    }

    public var body: some View {
        HStack(alignment: .center, spacing: FUnlockDesign.Space.sm) {
            DeviceEmblem(systemImage: data.deviceIcon, tone: .neutral, style: .hero)

            VStack(alignment: .leading, spacing: 3) {
                Text(data.deviceName)
                    .font(.headline)
                    .foregroundStyle(FUnlockDesign.Text.primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    StatusDot(tone: data.hasSignal ? data.scenarioTone : data.statusTone)
                    Text("\(data.statusTitle) · \(data.scenarioText)")
                        .font(.callout)
                        .foregroundStyle(FUnlockDesign.Text.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: FUnlockDesign.Space.xs)

            Text(data.signalText)
                .font(.body.monospacedDigit().weight(.medium))
                .foregroundStyle(data.hasSignal ? FUnlockDesign.Text.primary : FUnlockDesign.Text.secondary)
                .fixedSize()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(data.deviceName), \(data.statusTitle), \(data.scenarioText), \(data.signalText)"))

        HStack(spacing: FUnlockDesign.Space.xs) {
            Button(labels.calibrateTitle, action: onOpenCalibration)
                .buttonStyle(.bordered)
            Button(labels.changeDeviceTitle, action: onToggleDevicePicker)
                .buttonStyle(.bordered)
            Spacer(minLength: FUnlockDesign.Space.xs)
            Menu {
                Button(labels.unbindTitle, role: .destructive, action: onUnbind)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(FUnlockDesign.Text.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(Text(labels.moreActionsLabel))
        }

        extraContent
    }
}

public struct NoDeviceSectionContent<ScannerContent: View>: View {
    public let title: String
    public let message: String
    public let actionTitle: String
    public let isScanning: Bool
    public let onStartScan: () -> Void
    private let scannerContent: ScannerContent

    public init(
        title: String,
        message: String,
        actionTitle: String,
        isScanning: Bool,
        onStartScan: @escaping () -> Void,
        @ViewBuilder scannerContent: () -> ScannerContent
    ) {
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.isScanning = isScanning
        self.onStartScan = onStartScan
        self.scannerContent = scannerContent()
    }

    public init(
        title: String,
        message: String,
        actionTitle: String,
        isScanning: Bool,
        onStartScan: @escaping () -> Void
    ) where ScannerContent == EmptyView {
        self.init(
            title: title,
            message: message,
            actionTitle: actionTitle,
            isScanning: isScanning,
            onStartScan: onStartScan
        ) {
            EmptyView()
        }
    }

    public var body: some View {
        VStack(spacing: FUnlockDesign.Space.sm) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(FUnlockDesign.Text.secondary)
            VStack(spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(FUnlockDesign.Text.primary)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(FUnlockDesign.Text.secondary)
                    .multilineTextAlignment(.center)
            }
            if isScanning {
                ProgressView()
                    .controlSize(.small)
                    .padding(.top, 2)
            } else {
                Button(actionTitle, action: onStartScan)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, FUnlockDesign.Space.md)

        scannerContent
    }
}

public struct DeviceCandidateRow: View {
    public let name: String
    public let icon: String
    public let macAddress: String?
    public let rssiText: String
    public let onSelect: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        name: String,
        icon: String,
        macAddress: String? = nil,
        rssiText: String,
        onSelect: @escaping () -> Void
    ) {
        self.name = name
        self.icon = icon
        self.macAddress = macAddress
        self.rssiText = rssiText
        self.onSelect = onSelect
    }

    public var body: some View {
        Button(action: onSelect) {
            HStack(spacing: FUnlockDesign.Space.xs) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(FUnlockDesign.Text.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.body)
                        .foregroundStyle(FUnlockDesign.Text.primary)
                        .lineLimit(1)
                    if let macAddress, !macAddress.isEmpty {
                        Text(macAddress)
                            .font(.caption.monospaced())
                            .foregroundStyle(FUnlockDesign.Text.tertiary)
                    }
                }
                Spacer(minLength: FUnlockDesign.Space.xs)
                Text(rssiText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(FUnlockDesign.Text.secondary)
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: FUnlockDesign.Radius.sm, style: .continuous)
                    .fill(isHovering ? FUnlockDesign.Surface.hover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : FUnlockDesign.Motion.fast, value: isHovering)
    }
}

#Preview("DeviceStatusSectionContent") {
    Form {
        Section {
            DeviceStatusSectionContent(
                data: DeviceHeroData(
                    deviceName: "Apple Watch Series 7",
                    deviceIcon: "applewatch",
                    statusTitle: "已解锁",
                    statusTone: .safe,
                    scenarioText: "在范围内 — 已解锁",
                    scenarioTone: .safe,
                    signalText: "-56 dBm",
                    activeSignalBars: 5,
                    hasSignal: true
                ),
                labels: DeviceHeroLabels(
                    calibrateTitle: "自动校准向导",
                    changeDeviceTitle: "更换设备",
                    unbindTitle: "取消配对",
                    moreActionsLabel: "更多操作"
                ),
                onOpenCalibration: {},
                onToggleDevicePicker: {},
                onUnbind: {}
            )
        }
    }
    .formStyle(.grouped)
    .frame(width: 540, height: 220)
}
