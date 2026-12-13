import Foundation
import Cocoa

/// Keychain 操作错误类型，用于区分冷启动等安全限制场景
enum KeychainError: Error, CustomStringConvertible {
    /// 冷启动：系统重启后用户尚未手动解锁一次
    case coldBoot
    /// 其他 Keychain 错误
    case other(OSStatus, String?)

    var description: String {
        switch self {
        case .coldBoot:
            return "Keychain 冷启动：设备重启后需手动解锁一次"
        case .other(let status, let msg):
            return msg ?? "Keychain 错误 Status \(status)"
        }
    }
}

final class SecurityService: Sendable {
    static let shared = SecurityService()
    /// 测试注入：避免单元测试触碰宿主的生产 Keychain 条目（`com.fuhahah.FUnlock`）
    nonisolated(unsafe) static var fetchPasswordOverride: (() -> Result<String?, KeychainError>)?
    let serviceName: String

    init(serviceName: String = Bundle.main.bundleIdentifier ?? "FUnlock") {
        self.serviceName = serviceName
    }

    // MARK: - Keychain

    /// Store password in Keychain. Returns nil on success, error message on failure.
    @discardableResult
    func storePassword(_ password: String) -> String? {
        guard var pw = password.data(using: .utf8) else { return "encoding error" }
        defer {
            pw.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress {
                    funlock_secureZero(base, raw.count)
                }
            }
        }
        let deleteQuery: [String: Any] = [
            String(kSecClass): kSecClassGenericPassword,
            String(kSecAttrAccount): NSUserName(),
            String(kSecAttrService): serviceName,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        var addQuery = deleteQuery
        addQuery[String(kSecAttrLabel)] = "FUnlock"
        addQuery[String(kSecAttrAccessible)] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[String(kSecValueData)] = pw
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            let err = SecCopyErrorMessageString(status, nil)
            return err as String? ?? "Status \(status)"
        }
        return nil
    }

    /// 仅校验 Keychain 中是否已存密码（使用 kSecReturnAttributes，不取回密码明文或生成 String）
    @MainActor
    func hasStoredPassword() -> Bool {
        if let override = Self.fetchPasswordOverride {
            switch override() {
            case .success(let pw?):
                return !pw.isEmpty
            case .success(nil), .failure:
                return false
            }
        }
        let query: [String: Any] = [
            String(kSecClass): kSecClassGenericPassword,
            String(kSecAttrAccount): NSUserName(),
            String(kSecAttrService): serviceName,
            String(kSecReturnAttributes): true as CFBoolean,
            String(kSecMatchLimit): kSecMatchLimitOne,
        ]
        var item: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    /// Fetch password from Keychain as managed UTF-16 buffer (zeroes source UTF-8 Data immediately).
    @MainActor
    func fetchPasswordBuffer(warn: Bool = false) -> Result<SecretUTF16Buffer?, KeychainError> {
        switch fetchPasswordData(warn: warn) {
        case .failure(let err):
            return .failure(err)
        case .success(nil):
            return .success(nil)
        case .success(var data?):
            guard let buffer = SecretUTF16Buffer(utf8Data: &data) else {
                UIHelper.errorModal(t("failed_convert_password"))
                return .success(nil)
            }
            return .success(buffer)
        }
    }

    /// Fetch password from Keychain.
    /// - Returns: password string on success, nil on not-found (shows modal if warn=true), KeychainError on security error.
    /// 标注 @MainActor：warn=true 时弹模态窗，需主线程。
    @MainActor
    func fetchPassword(warn: Bool = false) -> Result<String?, KeychainError> {
        switch fetchPasswordData(warn: warn) {
        case .failure(let err):
            return .failure(err)
        case .success(nil):
            return .success(nil)
        case .success(var data?):
            defer {
                data.withUnsafeMutableBytes { raw in
                    if let base = raw.baseAddress {
                        funlock_secureZero(base, raw.count)
                    }
                }
            }
            return .success(String(data: data, encoding: .utf8))
        }
    }

    @MainActor
    private func fetchPasswordData(warn: Bool) -> Result<Data?, KeychainError> {
        if let override = Self.fetchPasswordOverride {
            switch override() {
            case .success(let pw?):
                return .success(Data(pw.utf8))
            case .success(nil):
                if warn { SystemInteractionService.shared.enqueueOrPresentAlert(.noPassword) }
                return .success(nil)
            case .failure(let err):
                return .failure(err)
            }
        }
        let query: [String: Any] = [
            String(kSecClass): kSecClassGenericPassword,
            String(kSecAttrAccount): NSUserName(),
            String(kSecAttrService): serviceName,
            String(kSecReturnData): true as CFBoolean,
            String(kSecMatchLimit): kSecMatchLimitOne,
        ]
        var item: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            if warn { SystemInteractionService.shared.enqueueOrPresentAlert(.noPassword) }
            return .success(nil)
        }
        if status == errSecInteractionNotAllowed {
            return .failure(.coldBoot)
        }
        guard status == errSecSuccess else {
            let info = SecCopyErrorMessageString(status, nil)
            return .failure(.other(status, info as String?))
        }
        guard let data = item as? Data else {
            UIHelper.errorModal(t("failed_convert_password"))
            return .success(nil)
        }
        return .success(data)
    }

    /// 便捷方法：从 Result 中提取密码，冷启动时显示提示并返回 nil
    @MainActor
    func fetchPasswordOrShowError(warn: Bool = false) -> String? {
        switch fetchPassword(warn: warn) {
        case .success(let pw):
            return pw
        case .failure(let error):
            if error.isColdBoot {
                UIHelper.errorModal(t("cold_boot_keychain"), info: error.description)
            } else {
                UIHelper.errorModal(t("failed_retrieve_password"), info: error.description)
            }
            return nil
        }
    }

    /// Delete stored password from Keychain
    func deletePassword() {
        let query: [String: Any] = [
            String(kSecClass): kSecClassGenericPassword,
            String(kSecAttrAccount): NSUserName(),
            String(kSecAttrService): serviceName,
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Password Change Detection

    // P1-1: 以下钩子与 pending 标记仅由 @MainActor 路径读写
    // （handlePasswordChanged / onUnlock / 测试），actor 隔离保证 Sendable 约束

    /// 单元测试注入确认结果（true=确认重输）；nil 时走真实 alert.runModal()
    @MainActor var confirmHandler: (@MainActor () -> Bool)?
    /// 确认后的重输引导，可注入替换以避免测试弹真实输入框；nil 时走 askPassword()
    @MainActor var reEntryHandler: (@MainActor () -> Void)?
    /// 测试注入锁定态；nil 时读真实 CGSession
    @MainActor var sessionLockProvider: (@MainActor () -> Bool)?
    /// 锁屏期间收到改密通知 → 标记待确认，解锁后由 onUnlock 消费再弹确认
    /// （internal 可写：onUnlock 所在 extension 跨文件重置）
    @MainActor var hasPendingPasswordChange = false

    /// CGSession 当前会话是否处于锁定态（审计修复 #5 的前置校验）
    @MainActor private var isSessionLocked: Bool {
        if let provider = sessionLockProvider { return provider() }
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return dict["CGSSessionScreenIsLocked"] as? Int == 1
    }

    /// Handle system password change notification: clear old password and prompt user
    /// 审计修复 #5：com.apple.security.loginwindow.passwordChanged 为无认证分布式通知，
    /// 任意本地进程可伪造广播。三层防护：
    /// 1) 无存储密码时直接忽略；
    /// 2) 删除密码前先经用户确认弹窗（confirmHandler 可注入），拒绝则保留旧密码，
    ///    旧密码失效导致的解锁失败由状态机 degraded 保护兜底；
    /// 3) P1-1: 屏幕锁定时不弹窗（runModal 会被锁屏遮挡挂起主线程），
    ///    仅标记 hasPendingPasswordChange，由 onUnlock 在解锁后消费再弹确认
    @MainActor
    func handlePasswordChanged() {
        guard hasStoredPassword() else { return }
        if isSessionLocked {
            AppLog.info(.app, "passwordChangeDeferred", [("reason", "sessionLocked")])
            hasPendingPasswordChange = true
            return
        }
        AppLog.info(.app, "passwordChangePrompting")
        let confirmed = confirmHandler.map { $0() } ?? runPasswordChangeConfirmation()
        if confirmed {
            AppLog.info(.app, "passwordChangeConfirmed")
            deletePassword()
            if let handler = reEntryHandler { handler() } else { askPassword() }
        }
    }

    /// 改密确认弹窗（主线程 UI）。返回用户是否选择立即重输密码。
    @MainActor
    private func runPasswordChangeConfirmation() -> Bool {
        let alert = NSAlert()
        alert.messageText = t("password_changed_title")
        alert.informativeText = t("password_changed_info")
        alert.alertStyle = .warning
        alert.addButton(withTitle: t("re_enter_password"))
        alert.addButton(withTitle: t("later"))
        alert.window.title = "FUnlock"
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Password Dialog

    /// 弹出密码输入模态窗（主线程 UI）
    /// 空密码会覆盖已有 Keychain 密码：输入校验单一来源（供单元测试）
    static func shouldAcceptPassword(_ text: String) -> Bool {
        !text.isEmpty
    }

    @MainActor
    func askPassword() {
        let msg = NSAlert()
        msg.addButton(withTitle: t("ok"))
        msg.addButton(withTitle: t("cancel"))
        msg.messageText = t("enter_password")
        msg.informativeText = t("password_info")
        msg.window.title = "FUnlock"
        let txt = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 20))
        msg.accessoryView = txt
        txt.becomeFirstResponder()
        NSApp.activate(ignoringOtherApps: true)
        let response = msg.runModal()
        defer { txt.stringValue = "" }
        if response == .alertFirstButtonReturn {
            // 空密码会覆盖 Keychain 中已有的正确密码：直接忽略
            guard Self.shouldAcceptPassword(txt.stringValue) else { return }
            let err = storePassword(txt.stringValue)
            if let err = err {
                UIHelper.errorModal(t("failed_store_password"), info: err)
            }
        }
    }
}

// MARK: - UI Helper (shared alert utilities)

enum UIHelper {
    /// 弹出错误模态窗（主线程 UI）
    @MainActor
    static func errorModal(_ msg: String, info: String? = nil) {
        let alert = NSAlert()
        alert.messageText = msg
        alert.informativeText = info ?? ""
        alert.window.title = "FUnlock"
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

// MARK: - KeychainError 便捷扩展

extension KeychainError {
    /// 是否为冷启动错误（errSecInteractionNotAllowed）
    var isColdBoot: Bool {
        if case .coldBoot = self { return true }
        return false
    }

    /// 底层 OSStatus（仅 .other 有值）
    var osStatus: OSStatus? {
        if case .other(let status, _) = self { return status }
        return nil
    }
}
