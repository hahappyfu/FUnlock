// SidebarView.swift
// 原生全高侧边栏：顶部纯导航 List(.sidebar)，底部设备实时遥测停靠区 + 版本入口

import SwiftUI

struct SidebarView: View {
    @Binding var selectedTab: MenuTab
    var manager: FUnManager
    var onOpenAbout: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            List(selection: selectionBinding) {
                ForEach(MenuTab.allCases) { tab in
                    Label(tab.label, systemImage: tab.icon)
                        .tag(tab)
                }
            }
            .listStyle(.sidebar)

            deviceDock
        }
    }

    /// 单选 List 需要可选 selection；保留非可选 selectedTab 以兼容外部通知驱动
    private var selectionBinding: Binding<MenuTab?> {
        Binding(
            get: { selectedTab },
            set: { if let tab = $0 { selectedTab = tab } }
        )
    }

    // MARK: - 底部实时遥测停靠区

    private var presentation: StatusPresentation {
        StatusPresentation.resolve(screen: manager.state.screen,
                                   connected: manager.connected,
                                   hasDevice: manager.monitoredDeviceName != nil)
    }

    private var deviceDock: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    StatusBadge(presentation: presentation, onElevatedSurface: true)
                    Spacer(minLength: 4)
                    Text(manager.rssi.map { "\($0) dBm" } ?? "-- dBm")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Image(systemName: deviceIconName(for: manager.monitoredDeviceName ?? ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(manager.monitoredDeviceName ?? t("no_device"))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: FUnlockTheme.Radius.md, style: .continuous)
                    .fill(FUnlockTheme.Surface.well.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: FUnlockTheme.Radius.md, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )

            Button(action: onOpenAbout) {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                    Text("FUnlock \(versionString)")
                        .font(.caption.monospacedDigit())
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(t("about_funlock")))
        }
        .padding(.horizontal, FUnlockTheme.Space.sm)
        .padding(.top, FUnlockTheme.Space.xs)
        .padding(.bottom, FUnlockTheme.Space.sm)
    }

    private var versionString: String {
        guard let info = Bundle.main.infoDictionary,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String else { return "" }
        return "\(version) (\(build))"
    }
}
