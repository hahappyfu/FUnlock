import SwiftUI

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: t("about_funlock")) { dismiss() } content: {
            VStack(alignment: .leading, spacing: FUnlockTheme.Space.md) {
                FUnlockCard(padding: FUnlockTheme.Space.lg, cornerRadius: FUnlockTheme.Radius.lg) {
                    VStack(spacing: FUnlockTheme.Space.xs) {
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
                }

                FUnlockCard(padding: FUnlockTheme.Space.xs, cornerRadius: FUnlockTheme.Radius.lg) {
                    VStack(spacing: 2) {
                        ControlRow(icon: "globe", title: t("about_visit_homepage")) {
                            NSWorkspace.shared.open(URL(string: "https://github.com/hahappyfu/FUnlock")!)
                        }
                        ControlRow(icon: "arrow.down.circle", title: t("about_check_releases")) {
                            NSWorkspace.shared.open(URL(string: "https://github.com/hahappyfu/FUnlock/releases")!)
                        }
                        ControlRow(icon: "arrow.clockwise", title: t("menu_check_update")) {
                            // 复用 AppDelegate 既有手动检查逻辑（发现更新后自动进入下载）
                            (NSApp.delegate as? AppDelegate)?.checkForUpdates()
                        }
                    }
                }

                SheetFooter {
                    Button(t("done")) { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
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
