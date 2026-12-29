import Darwin
import Foundation

/// Closed, PII-free set of GitHub Issue categories matching `.github/ISSUE_TEMPLATE/bug_report.yml`.
public enum FeedbackCategory: String, CaseIterable, Codable, Equatable, Sendable {
    case dock = "dock"
    case permissions = "permissions"
    case shareExtension = "share_extension"
    case ocrOrDedup = "ocr_or_dedup"
    case skillOrCLI = "skill_or_cli"
    case install = "install"
    case other = "other"

    /// Exact dropdown label in `.github/ISSUE_TEMPLATE/bug_report.yml` so URL prefill selects the right option.
    public var issueFormOptionLabel: String {
        switch self {
        case .dock:
            return "贴窗不显示 / 挡住了视频号或公众号"
        case .permissions:
            return "权限已开启但仍提示未获取到会话"
        case .shareExtension:
            return "微信「合并转发 → 转发到其他应用」看不到入口或解包异常"
        case .ocrOrDedup:
            return "OCR 错字 / 改价或消息被错误合并 / 范围不对"
        case .skillOrCLI:
            return "Codex / Claude Code Skill 或 wechat-ctx 搜不到记录"
        case .install:
            return "安装 / 打开 App 被系统拦截或崩溃"
        case .other:
            return "其他问题"
        }
    }
}

/// Typed, PII-free symbolic failure codes recorded for diagnostics.
/// Never accepts arbitrary chat text, window titles, or user paths.
public enum DiagnosticErrorCode: String, Codable, Equatable, Sendable {
    case screenRecordingDenied = "screen_recording_denied"
    case noWeChatWindow = "no_wechat_window"
    case sessionUnavailable = "session_unavailable"
    case noReadableMessages = "no_readable_messages"
    case shareExtensionNotRegistered = "share_extension_not_registered"
    case cliInstallFailed = "cli_install_failed"
}

/// High-level bundle code-signing classification (never exposes personal team IDs or cert CNs).
public enum AppSigningMode: String, Codable, Equatable, Sendable {
    case developerID = "developer_id"
    case adHoc = "ad_hoc"
    case unsigned = "unsigned"
    case unknown = "unknown"

    public var displayLabel: String {
        switch self {
        case .developerID: return "Developer ID"
        case .adHoc: return "ad-hoc"
        case .unsigned: return "unsigned"
        case .unknown: return "unknown"
        }
    }

    /// Pure parser for `codesign -dv --verbose=2` stderr output.
    public static func parseCodesignOutput(_ output: String) -> AppSigningMode {
        let lower = output.lowercased()
        if lower.contains("code object is not signed") {
            return .unsigned
        }
        if lower.contains("signature=adhoc") {
            return .adHoc
        }
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Authority=Developer ID Application") {
                return .developerID
            }
            if line.hasPrefix("TeamIdentifier=") {
                let value = String(line.dropFirst("TeamIdentifier=".count))
                    .trimmingCharacters(in: .whitespaces)
                if !value.isEmpty && value.lowercased() != "not set" {
                    return .developerID
                }
            }
        }
        return .unknown
    }
}

/// Coarse install-location bucket for troubleshooting macOS TCC and Share Extension registration.
public enum InstallLocationKind: String, Codable, Equatable, Sendable {
    case applications = "applications"
    case userApplications = "user_applications"
    case diskImage = "disk_image"
    case appTranslocation = "app_translocation"
    case other = "other"

    public static func classify(
        bundlePath: String,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> InstallLocationKind {
        let trimmed = bundlePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return .other }
        let std = DiagnosticPathSanitizer.stripAPFSDataVolumePrefix(
            URL(fileURLWithPath: trimmed).standardizedFileURL.path
        )
        if std.range(of: "/AppTranslocation/", options: .caseInsensitive) != nil {
            return .appTranslocation
        }
        if hasCaseInsensitivePrefix(std, "/Volumes/") {
            return .diskImage
        }
        if std.caseInsensitiveCompare("/Applications") == .orderedSame
            || hasCaseInsensitivePrefix(std, "/Applications/") {
            return .applications
        }
        let stdHome = DiagnosticPathSanitizer.stripAPFSDataVolumePrefix(
            URL(fileURLWithPath: homeDirectory).standardizedFileURL.path
        )
        let userApps = stdHome.hasSuffix("/") ? "\(stdHome)Applications/" : "\(stdHome)/Applications/"
        if hasCaseInsensitivePrefix(std, userApps) {
            return .userApplications
        }
        return .other
    }

    private static func hasCaseInsensitivePrefix(_ value: String, _ prefix: String) -> Bool {
        guard let range = value.range(of: prefix, options: [.anchored, .caseInsensitive]) else {
            return false
        }
        return range.lowerBound == value.startIndex
    }
}

/// Strips local usernames and per-user temporary folder tokens from filesystem paths before rendering
/// diagnostics so users can safely share reports in public GitHub Issues or social replies.
public enum DiagnosticPathSanitizer {
    static func stripAPFSDataVolumePrefix(_ path: String) -> String {
        let prefix = "/System/Volumes/Data"
        if path.caseInsensitiveCompare(prefix) == .orderedSame {
            return "/"
        }
        if let range = path.range(of: prefix + "/", options: [.anchored, .caseInsensitive]) {
            return "/" + String(path[range.upperBound...])
        }
        return path
    }

    public static func sanitize(
        _ rawPath: String,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        // CRITICAL: Never pass non-absolute strings to `URL(fileURLWithPath:)`, which would
        // silently prepend `FileManager.default.currentDirectoryPath` and leak CWD.
        guard trimmed.hasPrefix("/") else { return "" }
        let std = stripAPFSDataVolumePrefix(URL(fileURLWithPath: trimmed).standardizedFileURL.path)

        if std.range(of: "/AppTranslocation/", options: .caseInsensitive) != nil {
            let last = URL(fileURLWithPath: std).lastPathComponent
            return last.isEmpty ? "<AppTranslocation>" : "<AppTranslocation>/\(last)"
        }

        let trimmedHome = homeDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHome.hasPrefix("/") {
            let stdHome = stripAPFSDataVolumePrefix(URL(fileURLWithPath: trimmedHome).standardizedFileURL.path)
            if !stdHome.isEmpty && stdHome != "/" {
                if std.caseInsensitiveCompare(stdHome) == .orderedSame {
                    return "~"
                }
                if let range = std.range(of: stdHome + "/", options: [.anchored, .caseInsensitive]) {
                    return "~/" + String(std[range.upperBound...])
                }
            }
        }

        // Defense-in-depth: also scrub any `/Users/<username>` prefix (case-insensitive for APFS).
        if let range = std.range(of: "/Users/", options: [.anchored, .caseInsensitive]) {
            let afterUsers = std[range.upperBound...]
            if let slashIdx = afterUsers.firstIndex(of: "/") {
                let remainder = afterUsers[slashIdx...]
                return "~" + remainder
            } else if !afterUsers.isEmpty {
                return "~"
            }
        }

        return std
    }
}

/// Read-only inspection of locally installed WeChat and WeChat for Agent app bundles.
public enum BundleEnvironmentInspector {
    public static let defaultAppBundleIdentifier = "app.rawcontext.wechat-for-agent"

    /// Returns the actual executable path of the current process via `_NSGetExecutablePath`,
    /// completely independent of `argv[0]` and `currentDirectoryPath`.
    public static func currentExecutablePath() -> String? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: Int(size))
            if _NSGetExecutablePath(&buffer, &size) == 0 {
                let raw = String(cString: buffer)
                if raw.hasPrefix("/") {
                    return URL(fileURLWithPath: raw).resolvingSymlinksInPath().standardizedFileURL.path
                }
            }
        }
        if let url = Bundle.main.executableURL {
            return url.resolvingSymlinksInPath().standardizedFileURL.path
        }
        return nil
    }

    /// Resolves the enclosing `<App>.app` bundle ONLY when `executablePath` is an absolute path
    /// matching `<App>.app/Contents/MacOS/<binary>` AND its `Info.plist` matches `expectedBundleID`.
    public static func enclosingAppBundlePath(
        forExecutablePath executablePath: String?,
        expectedBundleID: String = defaultAppBundleIdentifier,
        fileManager: FileManager = .default
    ) -> String? {
        guard let raw = executablePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.hasPrefix("/") else {
            return nil
        }
        let resolved = URL(fileURLWithPath: raw).resolvingSymlinksInPath().standardizedFileURL
        let macOSDir = resolved.deletingLastPathComponent()
        guard macOSDir.lastPathComponent == "MacOS" else { return nil }
        let contentsDir = macOSDir.deletingLastPathComponent()
        guard contentsDir.lastPathComponent == "Contents" else { return nil }
        let appURL = contentsDir.deletingLastPathComponent()
        guard appURL.pathExtension.lowercased() == "app",
              fileManager.fileExists(atPath: appURL.path) else {
            return nil
        }
        let plistPath = contentsDir.appendingPathComponent("Info.plist").path
        guard let data = fileManager.contents(atPath: plistPath),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let bundleID = dict["CFBundleIdentifier"] as? String,
              bundleID == expectedBundleID else {
            return nil
        }
        return appURL.path
    }

    /// Reads WeChat's `CFBundleShortVersionString` / `CFBundleVersion` from its Info.plist
    /// without launching or sending AppleEvents to WeChat.
    public static func readInstalledWeChatVersion(
        candidateAppPaths: [String]? = nil,
        fileManager: FileManager = .default
    ) -> String? {
        let home = fileManager.homeDirectoryForCurrentUser.path
        let candidates = candidateAppPaths ?? [
            "/Applications/WeChat.app",
            "\(home)/Applications/WeChat.app",
        ]
        for appPath in candidates {
            let plistPath = URL(fileURLWithPath: appPath)
                .appendingPathComponent("Contents/Info.plist")
                .path
            guard let data = fileManager.contents(atPath: plistPath),
                  let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                continue
            }
            let shortVer = (dict["CFBundleShortVersionString"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let buildVer = (dict["CFBundleVersion"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !shortVer.isEmpty && !buildVer.isEmpty && buildVer != shortVer {
                return "\(shortVer) (\(buildVer))"
            }
            if !shortVer.isEmpty { return shortVer }
            if !buildVer.isEmpty { return buildVer }
        }
        return nil
    }

    /// Reads short version & build from an app bundle's `Info.plist`.
    public static func readBundleVersion(
        appBundlePath: String,
        fileManager: FileManager = .default
    ) -> (version: String, build: String)? {
        guard appBundlePath.hasPrefix("/") else { return nil }
        let plistPath = URL(fileURLWithPath: appBundlePath)
            .appendingPathComponent("Contents/Info.plist")
            .path
        guard let data = fileManager.contents(atPath: plistPath),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        let version = (dict["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let build = (dict["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !version.isEmpty || !build.isEmpty else { return nil }
        return (version.isEmpty ? "unknown" : version, build.isEmpty ? "unknown" : build)
    }

    /// Discovers installed `WeChat for Agent.app` copies across standard macOS locations.
    public static func discoverInstalledAppBundles(
        appName: String = "WeChat for Agent.app",
        fileManager: FileManager = .default
    ) -> [String] {
        let home = fileManager.homeDirectoryForCurrentUser
        let candidates = [
            URL(fileURLWithPath: "/Applications").appendingPathComponent(appName),
            home.appendingPathComponent("Applications").appendingPathComponent(appName),
            home.appendingPathComponent("Downloads").appendingPathComponent(appName),
        ]
        var found: [String] = []
        var seen = Set<String>()
        for url in candidates {
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
                if seen.insert(resolved).inserted {
                    found.append(resolved)
                }
            }
        }
        return found
    }

    private final class TimeoutGuard: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var timedOut = false

        func markTimedOutIfRunning(terminate: () -> Void) {
            lock.withLock {
                guard !finished else { return }
                timedOut = true
                terminate()
            }
        }

        func markFinishedAndReadTimedOut() -> Bool {
            lock.withLock {
                finished = true
                return timedOut
            }
        }
    }

    /// Runs `/usr/bin/codesign -dv --verbose=2 -- <bundlePath>` with thread-safe timeout handling
    /// to classify signing mode without exposing personal Team IDs or cert names.
    public static func inspectCodesignMode(
        bundlePath: String,
        codesignPath: String = "/usr/bin/codesign",
        timeout: TimeInterval = 5
    ) -> AppSigningMode {
        guard bundlePath.hasPrefix("/"), FileManager.default.fileExists(atPath: bundlePath) else {
            return .unknown
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: codesignPath)
        process.arguments = ["-dv", "--verbose=2", "--", bundlePath]
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let timeoutGuard = TimeoutGuard()
        do {
            try process.run()
        } catch {
            return .unknown
        }

        let deadline = DispatchWorkItem { [process, timeoutGuard] in
            timeoutGuard.markTimedOutIfRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)

        let data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        let didTimeOut = timeoutGuard.markFinishedAndReadTimedOut()
        deadline.cancel()

        if didTimeOut {
            return .unknown
        }
        let text = String(decoding: data, as: UTF8.self)
        return AppSigningMode.parseCodesignOutput(text)
    }

    public static func currentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    public static func currentMacOSVersion() -> String {
        ProcessInfo.processInfo.operatingSystemVersionString
    }
}

/// 100% PII-free diagnostic snapshot safe to paste into public GitHub Issues or social support replies.
/// Never stores chat titles, message bodies, contact names, local usernames, or signing identities.
public struct DiagnosticFeedbackSnapshot: Codable, Equatable, Sendable {
    public var appVersion: String
    public var appBuild: String
    public var macOSVersion: String
    public var architecture: String
    public var wechatVersion: String?
    public var installLocation: InstallLocationKind
    public var runningBundlePath: String
    public var duplicateAppBundlePaths: [String]
    public var signingMode: AppSigningMode
    public var hasScreenRecordingPermission: Bool?
    public var preflightScreenRecordingGranted: Bool?
    public var liveScreenCaptureVerified: Bool?
    public var hasAccessibilityPermission: Bool?
    public var shareExtensionState: String
    public var codexSkillStatus: String
    public var claudeSkillStatus: String
    public var cliInstalled: Bool
    public var localArchiveChatCount: Int
    public var localArchiveMessageCount: Int
    public var latestLocalArchiveUpdatedAt: String?
    public var rawMemoryHubEnabled: Bool
    public var rawMemoryHubAvailable: Bool
    public var externalSourceDirCount: Int
    public var companionDockEnabled: Bool
    public var hotKeyConflicts: [String]
    public var lastErrorCode: DiagnosticErrorCode?
    public var warnings: [String]
    public var generatedAt: Date

    public init(
        appVersion: String,
        appBuild: String,
        macOSVersion: String,
        architecture: String,
        wechatVersion: String?,
        installLocation: InstallLocationKind,
        runningBundlePath: String,
        duplicateAppBundlePaths: [String],
        signingMode: AppSigningMode,
        hasScreenRecordingPermission: Bool?,
        preflightScreenRecordingGranted: Bool?,
        liveScreenCaptureVerified: Bool?,
        hasAccessibilityPermission: Bool?,
        shareExtensionState: String,
        codexSkillStatus: String,
        claudeSkillStatus: String,
        cliInstalled: Bool,
        localArchiveChatCount: Int,
        localArchiveMessageCount: Int,
        latestLocalArchiveUpdatedAt: String?,
        rawMemoryHubEnabled: Bool,
        rawMemoryHubAvailable: Bool,
        externalSourceDirCount: Int,
        companionDockEnabled: Bool,
        hotKeyConflicts: [String],
        lastErrorCode: DiagnosticErrorCode?,
        warnings: [String]? = nil,
        generatedAt: Date = Date(),
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.macOSVersion = macOSVersion
        self.architecture = architecture
        self.wechatVersion = wechatVersion
        self.installLocation = installLocation
        self.runningBundlePath = DiagnosticPathSanitizer.sanitize(runningBundlePath, homeDirectory: homeDirectory)
        self.duplicateAppBundlePaths = duplicateAppBundlePaths
            .map { DiagnosticPathSanitizer.sanitize($0, homeDirectory: homeDirectory) }
            .filter { !$0.isEmpty }
        self.signingMode = signingMode
        self.hasScreenRecordingPermission = hasScreenRecordingPermission
        self.preflightScreenRecordingGranted = preflightScreenRecordingGranted
        self.liveScreenCaptureVerified = liveScreenCaptureVerified
        self.hasAccessibilityPermission = hasAccessibilityPermission
        self.shareExtensionState = shareExtensionState
        self.codexSkillStatus = codexSkillStatus
        self.claudeSkillStatus = claudeSkillStatus
        self.cliInstalled = cliInstalled
        self.localArchiveChatCount = localArchiveChatCount
        self.localArchiveMessageCount = localArchiveMessageCount
        self.latestLocalArchiveUpdatedAt = latestLocalArchiveUpdatedAt
        self.rawMemoryHubEnabled = rawMemoryHubEnabled
        self.rawMemoryHubAvailable = rawMemoryHubAvailable
        self.externalSourceDirCount = externalSourceDirCount
        self.companionDockEnabled = companionDockEnabled
        self.hotKeyConflicts = hotKeyConflicts
        self.lastErrorCode = lastErrorCode
        self.generatedAt = generatedAt
        self.warnings = warnings ?? Self.evaluateWarnings(
            installLocation: installLocation,
            duplicateCount: self.duplicateAppBundlePaths.count,
            signingMode: signingMode,
            wechatVersion: wechatVersion,
            hasScreenRecording: hasScreenRecordingPermission,
            hasAccessibility: hasAccessibilityPermission,
            shareExtensionState: shareExtensionState,
            codexSkillStatus: codexSkillStatus,
            claudeSkillStatus: claudeSkillStatus,
            cliInstalled: cliInstalled,
            hotKeyConflicts: hotKeyConflicts
        )
    }

    public static func evaluateWarnings(
        installLocation: InstallLocationKind,
        duplicateCount: Int,
        signingMode: AppSigningMode,
        wechatVersion: String?,
        hasScreenRecording: Bool?,
        hasAccessibility: Bool?,
        shareExtensionState: String,
        codexSkillStatus: String,
        claudeSkillStatus: String,
        cliInstalled: Bool,
        hotKeyConflicts: [String]
    ) -> [String] {
        var out: [String] = []
        if installLocation == .diskImage || installLocation == .appTranslocation {
            out.append("App 正在安装包或临时隔离目录运行，请拖入 /Applications 后重新打开")
        }
        if duplicateCount > 0 {
            out.append("检测到 \(duplicateCount) 份多余的 WeChat for Agent.app 副本，可能导致 TCC 权限或转发入口串号")
        }
        if signingMode == .adHoc || signingMode == .unsigned {
            out.append("当前构建为 \(signingMode.displayLabel) 签名，覆盖升级后需清理旧 TCC 授权并重授")
        }
        if wechatVersion == nil {
            out.append("未在 /Applications 或 ~/Applications 检测到 WeChat.app")
        }
        if hasScreenRecording == false {
            out.append("未获得「屏幕录制」权限（贴窗一键复制当前会话需要此权限；原生合并转发无需权限）")
        }
        if hasAccessibility == false {
            out.append("未获得「辅助功能」权限（仅自动上滚补抓需要，可选）")
        }
        if shareExtensionState != "enabled" {
            out.append("微信原生转发扩展状态为 \(shareExtensionState)（可在 设置 → 重新注册入口 修复）")
        }
        if !cliInstalled {
            out.append("未安装 ~/.local/bin/wechat-ctx（可在菜单栏底部一键安装 Skill 与 CLI）")
        }
        if codexSkillStatus == "needs_update" || claudeSkillStatus == "needs_update" {
            out.append("已安装的 Agent Skill 版本滞后，建议在菜单栏点「更新 Skill」")
        }
        if !hotKeyConflicts.isEmpty {
            out.append("全局快捷键被其他应用占用：\(hotKeyConflicts.joined(separator: ", "))")
        }
        return out
    }

    public static func formatSkillStatus(_ status: AgentSkillInstaller.InstallStatus) -> String {
        switch status {
        case .installed: return "installed"
        case .needsUpdate: return "needs_update"
        case .notInstalled(clientDetected: true): return "not_installed"
        case .notInstalled(clientDetected: false): return "not_detected"
        }
    }

    public static func formatShareExtensionState(_ state: ShareExtensionState) -> String {
        switch state {
        case .enabled: return "enabled"
        case .disabled: return "disabled"
        case .notRegistered: return "not_registered"
        }
    }
}

/// Renders compact, privacy-safe Markdown blocks and prefilled GitHub Issue URLs.
public enum DiagnosticFeedbackFormatter {
    public static let defaultRepoURL = "https://github.com/BENZEMA216/wechat-for-agent"
    /// Hard cap on final percent-encoded URL UTF-8 byte length (comfortably below GitHub/Fastly's 8 KB limit,
    /// even when CJK text expands up to 9 bytes per character).
    public static let maxPrefillEncodedURLBytes = 6000

    public static func renderMarkdownBlock(_ snapshot: DiagnosticFeedbackSnapshot) -> String {
        var lines: [String] = [
            "<!-- WeChat for Agent 脱敏诊断（仅含版本/权限/环境状态，不含任何聊天记录或联系人） -->",
            "- App: `\(snapshot.appVersion) (\(snapshot.appBuild))` · signing: `\(snapshot.signingMode.displayLabel)`",
            "- macOS: `\(snapshot.macOSVersion)` (`\(snapshot.architecture)`)",
            "- WeChat: `\(snapshot.wechatVersion ?? "not_found")`",
            "- Install: `\(snapshot.installLocation.rawValue)` (`\(snapshot.runningBundlePath.isEmpty ? "unknown" : snapshot.runningBundlePath)`)",
        ]

        if !snapshot.duplicateAppBundlePaths.isEmpty {
            lines.append("- Duplicate Bundles: `\(snapshot.duplicateAppBundlePaths.joined(separator: ", "))`")
        }

        var permParts: [String] = []
        if let sr = snapshot.hasScreenRecordingPermission {
            var srLabel = sr ? "granted" : "denied"
            if let preflight = snapshot.preflightScreenRecordingGranted,
               let live = snapshot.liveScreenCaptureVerified,
               preflight != live {
                srLabel += " (preflight=\(preflight), live=\(live))"
            }
            permParts.append("ScreenRecording=`\(srLabel)`")
        } else {
            permParts.append("ScreenRecording=`n/a (cli)`")
        }
        if let ax = snapshot.hasAccessibilityPermission {
            permParts.append("Accessibility=`\(ax ? "granted" : "denied")`")
        } else {
            permParts.append("Accessibility=`n/a (cli)`")
        }
        lines.append("- Permissions: \(permParts.joined(separator: ", "))")
        lines.append("- Share Extension: `\(snapshot.shareExtensionState)` · Dock: `\(snapshot.companionDockEnabled ? "on" : "off")`")
        lines.append("- Agent Integration: CLI=`\(snapshot.cliInstalled ? "installed" : "missing")`, CodexSkill=`\(snapshot.codexSkillStatus)`, ClaudeSkill=`\(snapshot.claudeSkillStatus)`")

        var dataLine = "- Local Archive: `\(snapshot.localArchiveChatCount)` chats / `\(snapshot.localArchiveMessageCount)` msgs"
        if let updated = snapshot.latestLocalArchiveUpdatedAt, !updated.isEmpty {
            dataLine += " (latest: `\(updated)`)"
        }
        dataLine += " · RawMemoryHub=`\(snapshot.rawMemoryHubEnabled ? (snapshot.rawMemoryHubAvailable ? "available" : "missing") : "disabled")`"
        if snapshot.externalSourceDirCount > 0 {
            dataLine += " · ExternalDirs=`\(snapshot.externalSourceDirCount)`"
        }
        lines.append(dataLine)

        if !snapshot.hotKeyConflicts.isEmpty {
            lines.append("- HotKey Conflicts: `\(snapshot.hotKeyConflicts.joined(separator: ", "))`")
        }
        if let err = snapshot.lastErrorCode {
            lines.append("- Last Error Code: `\(err.rawValue)`")
        }
        if !snapshot.warnings.isEmpty {
            lines.append("- Detected Warnings:")
            for warning in snapshot.warnings {
                lines.append("  - \(warning)")
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func buildGitHubIssueURL(
        snapshot: DiagnosticFeedbackSnapshot,
        category: FeedbackCategory? = nil,
        repoBaseURL: String = defaultRepoURL,
        maxEncodedURLBytes: Int = maxPrefillEncodedURLBytes
    ) -> URL? {
        let base = repoBaseURL.hasSuffix("/") ? String(repoBaseURL.dropLast()) : repoBaseURL
        let resolvedCategory = category ?? inferCategory(from: snapshot)
        let fullDiag = renderMarkdownBlock(snapshot)

        func makeURL(diagnostics: String) -> URL? {
            guard var components = URLComponents(string: "\(base)/issues/new") else {
                return nil
            }
            var items: [URLQueryItem] = [
                URLQueryItem(name: "template", value: "bug_report.yml"),
                URLQueryItem(name: "diagnostics", value: diagnostics),
            ]
            if let resolvedCategory {
                items.append(URLQueryItem(name: "category", value: resolvedCategory.issueFormOptionLabel))
            }
            components.queryItems = items
            // Foundation leaves `+` unencoded in query items, which GitHub form decoders read as a space.
            if let encoded = components.percentEncodedQuery {
                components.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
            }
            return components.url
        }

        guard let fullURL = makeURL(diagnostics: fullDiag) else { return nil }
        if fullURL.absoluteString.utf8.count <= maxEncodedURLBytes {
            return fullURL
        }

        // Binary-search the longest prefix of `fullDiag` whose final percent-encoded URL fits within `maxEncodedURLBytes`.
        let suffix = "\n...(truncated)"
        let chars = Array(fullDiag)
        var low = 0
        var high = chars.count
        var bestURL: URL? = nil
        while low <= high {
            let mid = (low + high) / 2
            let candidate = String(chars.prefix(mid)) + suffix
            if let candidateURL = makeURL(diagnostics: candidate),
               candidateURL.absoluteString.utf8.count <= maxEncodedURLBytes {
                bestURL = candidateURL
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return bestURL ?? makeURL(diagnostics: "(truncated)")
    }

    /// Picks the most helpful initial category in the GitHub Issue dropdown based on the snapshot's state.
    public static func inferCategory(from snapshot: DiagnosticFeedbackSnapshot) -> FeedbackCategory? {
        if snapshot.installLocation == .diskImage || snapshot.installLocation == .appTranslocation {
            return .install
        }
        if let err = snapshot.lastErrorCode {
            switch err {
            case .screenRecordingDenied: return .permissions
            case .shareExtensionNotRegistered: return .shareExtension
            case .cliInstallFailed: return .skillOrCLI
            case .noWeChatWindow, .sessionUnavailable, .noReadableMessages: return .dock
            }
        }
        if snapshot.hasScreenRecordingPermission == false {
            return .permissions
        }
        if snapshot.shareExtensionState != "enabled" {
            return .shareExtension
        }
        if !snapshot.cliInstalled || snapshot.codexSkillStatus == "needs_update" || snapshot.claudeSkillStatus == "needs_update" {
            return .skillOrCLI
        }
        return nil
    }
}
