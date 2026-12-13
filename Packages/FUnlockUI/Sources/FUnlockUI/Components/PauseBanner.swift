// PauseBanner.swift
// Quiet native macOS pause status row/bar and duration picker.

import SwiftUI

public struct PauseBanner: View {
    public enum Style: Sendable {
        case inline
        case compactBar
    }

    public let title: String
    public let description: String
    public let resumeTitle: String
    public var style: Style
    public let onResume: () -> Void

    public init(
        title: String,
        description: String,
        resumeTitle: String,
        style: Style = .inline,
        onResume: @escaping () -> Void
    ) {
        self.title = title
        self.description = description
        self.resumeTitle = resumeTitle
        self.style = style
        self.onResume = onResume
    }

    public var body: some View {
        switch style {
        case .inline:
            HStack(spacing: FUnlockDesign.Space.xs) {
                Image(systemName: "pause.circle")
                    .font(.callout)
                    .foregroundStyle(UITone.amber.textColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(FUnlockDesign.Text.primary)
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(FUnlockDesign.Text.secondary)
                }
                Spacer(minLength: FUnlockDesign.Space.xs)
                Button(resumeTitle, action: onResume)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

        case .compactBar:
            HStack(spacing: 6) {
                Image(systemName: "pause.circle")
                    .font(.caption)
                    .foregroundStyle(UITone.amber.textColor)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(FUnlockDesign.Text.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button(resumeTitle, action: onResume)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal, FUnlockDesign.Space.sm)
            .padding(.vertical, 6)
            .background(FUnlockDesign.Surface.well)
        }
    }
}

public struct PauseDurationOption: Identifiable, Sendable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct PauseDurationPicker: View {
    public let options: [PauseDurationOption]
    public let onSelect: (String) -> Void

    public init(options: [PauseDurationOption], onSelect: @escaping (String) -> Void) {
        self.options = options
        self.onSelect = onSelect
    }

    public var body: some View {
        HStack(spacing: 6) {
            ForEach(options) { option in
                Button {
                    onSelect(option.id)
                } label: {
                    Text(option.title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

#Preview("Pause Components") {
    VStack(spacing: 12) {
        PauseBanner(
            title: "自动解锁已临时暂停",
            description: "剩余 1小时",
            resumeTitle: "立即恢复",
            style: .inline
        ) {}
        PauseBanner(
            title: "自动解锁已临时暂停",
            description: "已暂停 · 剩余 59 分钟",
            resumeTitle: "立即恢复",
            style: .compactBar
        ) {}
        PauseDurationPicker(
            options: [
                PauseDurationOption(id: "hour", title: "1 小时"),
                PauseDurationOption(id: "lock", title: "直到锁屏"),
                PauseDurationOption(id: "today", title: "今天")
            ]
        ) { _ in }
    }
    .padding()
    .frame(width: 340)
}
