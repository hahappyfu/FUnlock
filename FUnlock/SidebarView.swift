// SidebarView.swift
// 原生全高侧边栏：顶部纯导航 List(.sidebar)，底部极简原生遥测页脚 + 版本入口

import SwiftUI
import FUnlockUI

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
        StatusPresentation.resolve(
            screen: manager.state.screen,
            connected: manager.connected,
            hasDevice: manager.monitoredDeviceName != nil
        )
    }

    private var deviceDock: some View {
        let deviceName = manager.monitoredDeviceName ?? t("no_device")

        return SidebarDeviceDock(
            deviceName: deviceName,
            deviceIcon: deviceIconName(for: manager.monitoredDeviceName ?? ""),
            statusTitle: t(presentation.titleKey),
            statusTone: presentation.tone.uiTone,
            signalText: manager.rssi.map { "\($0) dBm" } ?? "-- dBm",
            versionText: "v\(versionString)",
            aboutAccessibilityLabel: t("about_funlock"),
            onOpenAbout: onOpenAbout
        )
    }

    private var versionString: String {
        guard let info = Bundle.main.infoDictionary,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String else { return "" }
        return "\(version) (\(build))"
    }
}
