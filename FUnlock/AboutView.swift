import SwiftUI
import FUnlockUI

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ModalSheetScaffold(
            title: t("about_funlock"),
            closeAccessibilityLabel: t("sheet_close"),
            onClose: { dismiss() }
        ) {
            Form {
                Section {
                    VStack(spacing: FUnlockDesign.Space.xs) {
                        Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                            .resizable()
                            .frame(width: 64, height: 64)
                        Text("FUnlock")
                            .font(.title2.weight(.semibold))
                        Text("\(t("about_version")) \(versionString)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, FUnlockDesign.Space.xs)
                }

                Section {
                    Button {
                        NSWorkspace.shared.open(URL(string: "https://github.com/hahappyfu/FUnlock")!)
                    } label: {
                        Label(t("about_visit_homepage"), systemImage: "globe")
                    }
                    .buttonStyle(.borderless)

                    Button {
                        NSWorkspace.shared.open(URL(string: "https://github.com/hahappyfu/FUnlock/releases")!)
                    } label: {
                        Label(t("about_check_releases"), systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderless)

                    Button {
                        // 复用 AppDelegate 既有手动检查逻辑（发现更新后自动进入下载）
                        (NSApp.delegate as? AppDelegate)?.checkForUpdates()
                    } label: {
                        Label(t("menu_check_update"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                }
            }
            .formStyle(.grouped)
        } footer: {
            Button(t("done")) { dismiss() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 360, height: 420)
    }

    private var versionString: String {
        guard let info = Bundle.main.infoDictionary,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String else { return "" }
        return "\(version) (\(build))"
    }
}
