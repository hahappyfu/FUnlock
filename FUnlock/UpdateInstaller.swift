import Cocoa
import Security

enum UpdateInstaller {
    enum InstallError: LocalizedError {
        case scriptCreationFailed
        case processLaunchFailed
        case signatureInvalid
        case teamIdMismatch
        case targetNotWritable

        var errorDescription: String? {
            switch self {
            case .scriptCreationFailed: return t("update_err_script_creation")
            case .processLaunchFailed: return t("update_err_script_launch")
            case .signatureInvalid: return t("update_err_signature_invalid")
            case .teamIdMismatch: return t("update_err_team_mismatch")
            case .targetNotWritable: return t("update_err_target_not_writable")
            }
        }
    }

    /// POSIX 单引号转义：整个字符串包在 '...' 中，内部 ' 变为 '\''（跨引号拼接）。
    /// 转义后的内容不会被 shell 二次展开，杜绝 $(…)、反引号与空格注入。
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 构造安装脚本：使用固定系统工具路径复制至 staging 并备份旧版，替换失败时自动回滚
    ///（供单元测试断言结构；路径以单引号安全转义嵌入，兼容自定义安装位置）
    static func makeInstallScript(
        appPath: URL,
        targetApp: URL = URL(fileURLWithPath: "/Applications/FUnlock.app")
    ) -> String {
        let updateDir = appPath.deletingLastPathComponent()
        let appAssignment = targetApp.path == "/Applications/FUnlock.app"
            ? "\"/Applications/FUnlock.app\""
            : shellQuote(targetApp.path)
        let stagingAssignment = targetApp.path == "/Applications/FUnlock.app"
            ? "\"/Applications/FUnlock.app.staging\""
            : shellQuote(targetApp.path + ".staging")
        return """
        #!/bin/bash
        export PATH="/bin:/usr/bin"
        sleep 2
        APP=\(appAssignment)
        UPDATE=\(shellQuote(appPath.path))
        STAGING=\(stagingAssignment)
        BACKUP="$APP.backup.$$"

        if [ -d "$UPDATE" ]; then
            rm -rf "$STAGING"
            if ditto "$UPDATE" "$STAGING"; then
                [ -e "$APP" ] && ditto "$APP" "$BACKUP"
                rm -rf "$APP"
                if mv "$STAGING" "$APP"; then
                    rm -rf "$BACKUP"
                    open "$APP"
                else
                    [ -e "$BACKUP" ] && mv "$BACKUP" "$APP"
                    rm -rf \(shellQuote(updateDir.path))
                    exit 1
                fi
            else
                rm -rf "$STAGING"
                rm -rf \(shellQuote(updateDir.path))
                exit 1
            fi
        fi
        rm -rf \(shellQuote(updateDir.path))
        """
    }

    static func installAsync(
        appPath: URL,
        completion: @escaping @MainActor (Result<Void, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try install(appPath: appPath) }
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    /// 校验代码签名后，生成安装脚本并启动，然后退出 app
    static func install(appPath: URL) throws {
        // 使用 Security.framework 严格校验代码签名链、Bundle ID 与签发 TeamID（防 ad-hoc/自签名与文本注入绕过）
        guard let installedIdentity = extractSignedIdentity(from: Bundle.main.bundleURL),
              let downloadedIdentity = extractSignedIdentity(from: appPath) else {
            throw InstallError.teamIdMismatch
        }
        guard installedIdentity.teamId == downloadedIdentity.teamId,
              installedIdentity.bundleId.caseInsensitiveCompare(downloadedIdentity.bundleId) == .orderedSame else {
            throw InstallError.teamIdMismatch
        }
        guard verifySignedBundle(
            at: appPath,
            expectedBundleId: installedIdentity.bundleId,
            expectedTeamId: installedIdentity.teamId
        ) else {
            throw InstallError.signatureInvalid
        }

        let targetApp = Bundle.main.bundleURL
        let parentDir = targetApp.deletingLastPathComponent()
        guard !targetApp.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw InstallError.targetNotWritable
        }

        let updateDir = appPath.deletingLastPathComponent()
        let script = makeInstallScript(appPath: appPath, targetApp: targetApp)

        let scriptPath = updateDir.appendingPathComponent("install.sh").path
        do {
            try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
        } catch {
            throw InstallError.scriptCreationFailed
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptPath]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw InstallError.processLaunchFailed
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApplication.shared.terminate(nil)
        }
    }

    static func extractSignedIdentity(from appURL: URL) -> (bundleId: String, teamId: String)? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else {
            return nil
        }
        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF)
        guard status == errSecSuccess, let info = infoCF as? [String: Any],
              let bundleId = info[kSecCodeInfoIdentifier as String] as? String, !bundleId.isEmpty,
              let teamId = info[kSecCodeInfoTeamIdentifier as String] as? String, !teamId.isEmpty,
              teamId.caseInsensitiveCompare("not set") != .orderedSame else {
            return nil
        }
        return (bundleId, teamId)
    }

    static func verifySignedBundle(at appPath: URL, expectedBundleId: String, expectedTeamId: String) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appPath as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else {
            return false
        }
        let escapedId = expectedBundleId.replacingOccurrences(of: "\"", with: "")
        let escapedTeam = expectedTeamId.replacingOccurrences(of: "\"", with: "")
        let reqString = "anchor apple generic and identifier \"\(escapedId)\" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"\(escapedTeam)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(reqString as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let req = requirement else {
            return false
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidityWithErrors(code, flags, req, nil) == errSecSuccess
    }

    /// 从 codesign -d --verbose=4 的 stderr 文本严格解析 TeamIdentifier（供单元测试）。
    /// 仅匹配去除前导空白后以 "TeamIdentifier=" 开头且全输出仅出现一次的行，防止 Executable= 等路径含换行注入伪造行。
    static func parseTeamId(fromOutput output: String) -> String? {
        let matchingLines = output.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("TeamIdentifier=") }
        guard matchingLines.count == 1, let firstMatch = matchingLines.first else {
            return nil
        }
        guard let raw = firstMatch.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).last else {
            return nil
        }
        let teamId = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !teamId.isEmpty,
              teamId.caseInsensitiveCompare("not set") != .orderedSame else {
            return nil
        }
        return teamId
    }
}
