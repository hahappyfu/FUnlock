// IMSettingsCard.swift
// 设置页 iMessage 通知配置：原生 Form 控件 + 收件人校验 / 授权状态 / 测试按钮

import SwiftUI
import FUnlockUI

struct IMSettingsCard: View {
    @AppStorage("iMessageNotify", store: ConfigStore.shared.defaults) private var iMessageNotify = false
    @AppStorage("iMessageNotifyRecipient", store: ConfigStore.shared.defaults) private var recipient = ""
    @State private var isTesting = false
    @State private var testState: TestState = .idle

    enum TestState {
        case idle
        case success
        case failure(String)
    }

    /// 授权徽标展示态：仅「测试成功」才显示已授权；
    /// 授权失败显示未授权 + 去授权；其余状态不展示（不再默认谎报已授权）
    enum AuthorizationDisplay: Equatable {
        case authorized
        case unauthorized
        case hidden
    }

    nonisolated static func authorizationDisplay(for state: TestState) -> AuthorizationDisplay {
        switch state {
        case .success: return .authorized
        case .failure(let msg) where msg.contains("授权") || msg.lowercased().contains("authorized"):
            return .unauthorized
        default: return .hidden
        }
    }

    /// 收件人规范化结果（用于校验与发送）
    private var normalizedRecipient: String {
        IMMessageComposer.normalizeRecipient(recipient)
    }

    /// 即时校验：手机号（10-15 位纯数字）或邮箱
    private var recipientValid: Bool {
        let r = normalizedRecipient
        guard !r.isEmpty else { return false }
        if r.contains("@") {
            let parts = r.split(separator: "@")
            return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".")
        }
        let digits = r.hasPrefix("+") ? String(r.dropFirst()) : r
        return digits.count >= 10 && digits.count <= 15 && digits.allSatisfy(\.isNumber)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FUnlockDesign.Space.sm) {
            SettingToggleRow(
                title: t("im_settings_title"),
                subtitle: t("im_settings_desc"),
                isOn: $iMessageNotify
            )

            if iMessageNotify {
                recipientRow
                authorizationRow
                testRow
                if !testStateMessage.isEmpty {
                    Text(testStateMessage)
                        .font(.caption)
                        .foregroundStyle(testStateColor)
                }
            }
        }
    }

    // MARK: - 子视图

    private var recipientRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(t("im_recipient_label")) {
                TextField(t("im_recipient_placeholder"), text: $recipient)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { recipient = normalizedRecipient }
                    .onChange(of: recipient) { _, _ in
                        // 编辑后旧的测试结果不再可信
                        if case .idle = testState {} else { testState = .idle }
                    }
            }
            if !recipient.isEmpty && !recipientValid {
                Text(t("im_recipient_invalid"))
                    .font(.caption)
                    .foregroundStyle(UITone.danger.textColor)
            }
        }
    }

    @ViewBuilder
    private var authorizationRow: some View {
        switch Self.authorizationDisplay(for: testState) {
        case .unauthorized:
            HStack(spacing: FUnlockDesign.Space.xs) {
                Text(t("im_unauthorized"))
                    .font(.caption)
                    .foregroundStyle(UITone.danger.textColor)
                Spacer(minLength: 0)
                Button(t("im_go_authorize")) { openAutomationSettings() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        case .authorized:
            Label(t("im_authorized"), systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(FUnlockDesign.Text.secondary)
        case .hidden:
            EmptyView()
        }
    }

    private var testRow: some View {
        HStack(spacing: FUnlockDesign.Space.xs) {
            Button(t("im_send_test")) { runTest() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTesting || !recipientValid)
            if isTesting {
                ProgressView().controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    private var testStateMessage: String {
        switch testState {
        case .idle: return ""
        case .success: return t("im_test_success")
        case .failure(let msg): return msg
        }
    }

    private var testStateColor: Color {
        switch testState {
        case .success: return UITone.safe.textColor
        case .failure: return UITone.danger.textColor
        case .idle: return FUnlockDesign.Text.secondary
        }
    }

    // MARK: - 动作

    private func runTest() {
        guard !isTesting, recipientValid else { return }
        isTesting = true
        testState = .idle
        // 规范化收件人写回 defaults，保证 AppleScript 使用国际格式
        ConfigStore.shared.set(normalizedRecipient, forKey: "iMessageNotifyRecipient")
        let (title, body) = IMMessageComposer.compose(.test)
        iMessageNotifier.shared.sendTestNotification(title: title, message: body) { result in
            isTesting = false
            switch result {
            case .success:
                testState = .success
            case .failure(let err):
                testState = .failure(err.message)
            }
        }
    }

    private func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
