// SettingsPrimitives.swift
// Native macOS settings toggle row, empty state panel, and sheet scaffold primitives.

import SwiftUI

public struct SettingToggleRow: View {
    public let title: String
    public var subtitle: String?
    @Binding public var isOn: Bool
    public var onChange: ((Bool) -> Void)?

    public init(
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        onChange: ((Bool) -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.onChange = onChange
    }

    public var body: some View {
        Toggle(isOn: Binding(
            get: { isOn },
            set: { newValue in
                isOn = newValue
                onChange?(newValue)
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(FUnlockDesign.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.switch)
    }
}

public struct EmptyStatePanel: View {
    public let icon: String
    public let title: String
    public var message: String?
    public var actionTitle: String?
    public var action: (() -> Void)?

    public init(
        icon: String,
        title: String,
        message: String? = nil,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.icon = icon
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            if let message, !message.isEmpty {
                Text(message)
            }
        } actions: {
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

public struct ModalSheetScaffold<Content: View, Footer: View>: View {
    public let title: String
    public let closeAccessibilityLabel: String
    public let onClose: () -> Void
    private let content: Content
    private let footer: Footer

    public init(
        title: String,
        closeAccessibilityLabel: String = "Close",
        onClose: @escaping () -> Void,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.closeAccessibilityLabel = closeAccessibilityLabel
        self.onClose = onClose
        self.content = content()
        self.footer = footer()
    }

    public init(
        title: String,
        closeAccessibilityLabel: String = "Close",
        onClose: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) where Footer == EmptyView {
        self.init(
            title: title,
            closeAccessibilityLabel: closeAccessibilityLabel,
            onClose: onClose,
            content: content
        ) {
            EmptyView()
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: FUnlockDesign.Space.xs) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(FUnlockDesign.Text.primary)
                Spacer(minLength: FUnlockDesign.Space.sm)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(FUnlockDesign.Text.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(closeAccessibilityLabel))
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, FUnlockDesign.Space.lg)
            .padding(.vertical, 14)

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if Footer.self != EmptyView.self {
                Divider()
                HStack(spacing: FUnlockDesign.Space.xs) {
                    Spacer(minLength: 0)
                    footer
                }
                .padding(.horizontal, FUnlockDesign.Space.lg)
                .padding(.vertical, FUnlockDesign.Space.sm)
            }
        }
        .background(FUnlockDesign.Surface.windowCanvas)
    }
}
