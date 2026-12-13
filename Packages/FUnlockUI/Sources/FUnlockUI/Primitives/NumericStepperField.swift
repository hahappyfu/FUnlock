// NumericStepperField.swift
// Native macOS grouped-form threshold row with roundedBorder TextField and native Stepper.

import SwiftUI

public struct ThresholdStepperRow: View {
    public let title: String
    public var subtitle: String?
    public let value: Int
    public let range: ClosedRange<Int>
    public let unit: String
    public let onChange: (Int) -> Void

    public init(
        title: String,
        subtitle: String? = nil,
        value: Int,
        range: ClosedRange<Int>,
        unit: String,
        onChange: @escaping (Int) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.range = range
        self.unit = unit
        self.onChange = onChange
    }

    public var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                TextField("", value: clampedBinding, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .font(.body.monospacedDigit())
                    .frame(width: 52)
                    .accessibilityLabel(Text("\(title) \(unit)"))

                Text(unit)
                    .font(.callout)
                    .foregroundStyle(FUnlockDesign.Text.secondary)
                    .frame(minWidth: 28, alignment: .leading)
                    .accessibilityHidden(true)

                Stepper("", value: clampedBinding, in: range)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel(Text(title))
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(FUnlockDesign.Text.secondary)
                }
            }
        }
    }

    private var clampedBinding: Binding<Int> {
        Binding(
            get: { value },
            set: { onChange(min(max($0, range.lowerBound), range.upperBound)) }
        )
    }
}

#Preview("ThresholdStepperRow") {
    Form {
        Section("距离阈值") {
            ThresholdStepperRow(title: "锁定", value: -80, range: -95 ... -31, unit: "dBm") { _ in }
            ThresholdStepperRow(title: "解锁", value: -60, range: -94 ... -30, unit: "dBm") { _ in }
            ThresholdStepperRow(
                title: "唤醒提前量",
                subtitle: "→ -80 dBm",
                value: 20,
                range: 0 ... 20,
                unit: "dB"
            ) { _ in }
        }
    }
    .formStyle(.grouped)
    .frame(width: 500, height: 220)
}
