// MenuRows.swift
// Restrained native macOS menu popover rows with monochrome SF Symbols and borderless pickers.

import SwiftUI

public struct MenuActionRow<Trailing: View>: View {
    public let icon: String
    public var tone: UITone
    public let title: String
    public var subtitle: String?
    public var shortcut: String?
    public var keyShortcut: (key: KeyEquivalent, modifiers: EventModifiers)?
    public var isEnabled: Bool
    public let action: () -> Void
    private let trailing: Trailing

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        icon: String,
        tone: UITone = .neutral,
        title: String,
        subtitle: String? = nil,
        shortcut: String? = nil,
        keyShortcut: (key: KeyEquivalent, modifiers: EventModifiers)? = nil,
        isEnabled: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.icon = icon
        self.tone = tone
        self.title = title
        self.subtitle = subtitle
        self.shortcut = shortcut
        self.keyShortcut = keyShortcut
        self.isEnabled = isEnabled
        self.action = action
        self.trailing = trailing()
    }

    public init(
        icon: String,
        tone: UITone = .neutral,
        title: String,
        subtitle: String? = nil,
        shortcut: String? = nil,
        keyShortcut: (key: KeyEquivalent, modifiers: EventModifiers)? = nil,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) where Trailing == EmptyView {
        self.init(
            icon: icon,
            tone: tone,
            title: title,
            subtitle: subtitle,
            shortcut: shortcut,
            keyShortcut: keyShortcut,
            isEnabled: isEnabled,
            action: action
        ) {
            EmptyView()
        }
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: FUnlockDesign.Space.xs) {
                Image(systemName: icon)
                    .font(.callout)
                    .foregroundStyle(tone == .neutral ? FUnlockDesign.Text.secondary : tone.textColor)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(FUnlockDesign.Text.primary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(FUnlockDesign.Text.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: FUnlockDesign.Space.xs)
                if let shortcut {
                    Text(shortcut)
                        .font(.caption)
                        .foregroundStyle(FUnlockDesign.Text.tertiary)
                }
                trailing
            }
            .padding(.horizontal, FUnlockDesign.Space.xs)
            .padding(.vertical, 5)
            .frame(minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: FUnlockDesign.Radius.sm, style: .continuous)
                    .fill(isHovering ? FUnlockDesign.Surface.hover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(OptionalKeyShortcutModifier(shortcut: keyShortcut))
        .onHover { isHovering = $0 && isEnabled }
        .animation(reduceMotion ? nil : FUnlockDesign.Motion.fast, value: isHovering)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.45)
    }
}

private struct OptionalKeyShortcutModifier: ViewModifier {
    let shortcut: (key: KeyEquivalent, modifiers: EventModifiers)?

    func body(content: Content) -> some View {
        if let shortcut {
            content.keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
        } else {
            content
        }
    }
}

public struct MenuToggleRow: View {
    public let icon: String
    public var iconTone: UITone
    public let title: String
    public var subtitle: String?
    @Binding public var isOn: Bool
    public var controlSize: ControlSize

    public init(
        icon: String,
        iconTone: UITone = .neutral,
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        controlSize: ControlSize = .small
    ) {
        self.icon = icon
        self.iconTone = iconTone
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.controlSize = controlSize
    }

    public var body: some View {
        HStack(spacing: FUnlockDesign.Space.xs) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(iconTone == .neutral ? FUnlockDesign.Text.secondary : iconTone.textColor)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(FUnlockDesign.Text.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(FUnlockDesign.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: FUnlockDesign.Space.xs)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(controlSize)
                .accessibilityLabel(Text(title))
        }
        .padding(.horizontal, FUnlockDesign.Space.xs)
        .padding(.vertical, 5)
        .frame(minHeight: 28)
    }
}

public struct MenuPickerOption<Value: Hashable>: Identifiable {
    public let id: Value
    public let label: String

    public init(id: Value, label: String) {
        self.id = id
        self.label = label
    }
}

public struct MenuPickerRow<SelectionValue: Hashable>: View {
    public let icon: String
    public var iconTone: UITone
    public let title: String
    public let options: [MenuPickerOption<SelectionValue>]
    @Binding public var selection: SelectionValue

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        icon: String,
        iconTone: UITone = .neutral,
        title: String,
        options: [MenuPickerOption<SelectionValue>],
        selection: Binding<SelectionValue>
    ) {
        self.icon = icon
        self.iconTone = iconTone
        self.title = title
        self.options = options
        self._selection = selection
    }

    private var selectedLabel: String {
        options.first(where: { $0.id == selection })?.label ?? ""
    }

    public var body: some View {
        HStack(spacing: FUnlockDesign.Space.xs) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(iconTone == .neutral ? FUnlockDesign.Text.secondary : iconTone.textColor)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title)
                .font(.body)
                .foregroundStyle(FUnlockDesign.Text.primary)
            Spacer(minLength: FUnlockDesign.Space.xs)

            Menu {
                ForEach(options) { option in
                    Button {
                        selection = option.id
                    } label: {
                        if option.id == selection {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                Text(selectedLabel)
                    .font(.callout)
                    .foregroundStyle(FUnlockDesign.Text.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 140, alignment: .trailing)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: FUnlockDesign.Radius.sm, style: .continuous)
                    .fill(isHovering ? FUnlockDesign.Surface.hover : .clear)
            )
            .onHover { isHovering = $0 }
            .animation(reduceMotion ? nil : FUnlockDesign.Motion.fast, value: isHovering)
            .accessibilityLabel(Text("\(title): \(selectedLabel)"))
        }
        .padding(.horizontal, FUnlockDesign.Space.xs)
        .padding(.vertical, 5)
        .frame(minHeight: 28)
    }
}

#Preview("Menu Rows") {
    struct PreviewHost: View {
        @State var enabled = true
        @State var profile = "home"

        var body: some View {
            VStack(spacing: 2) {
                MenuToggleRow(icon: "power", title: "启用 FUnlock", isOn: $enabled)
                MenuActionRow(icon: "pause.circle", title: "临时暂停") {} trailing: {
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                MenuPickerRow(
                    icon: "square.stack.3d.up",
                    title: "场景",
                    options: [
                        MenuPickerOption(id: "default", label: "默认"),
                        MenuPickerOption(id: "home", label: "居家")
                    ],
                    selection: $profile
                )
                Divider().padding(.horizontal, 8)
                MenuActionRow(icon: "gearshape", title: "打开设置", shortcut: "⌘,") {}
                MenuActionRow(icon: "lock", title: "立即锁定", shortcut: "⌘⇧L") {}
            }
            .padding(6)
            .frame(width: 304)
        }
    }
    return PreviewHost()
}
