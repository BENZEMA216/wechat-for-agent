import Foundation

/// Live snapshot of the two optional macOS TCC permissions used by WeChat for Agent.
public struct PermissionStatus: Equatable, Sendable {
    public let hasScreenRecording: Bool
    public let hasAccessibility: Bool

    public init(hasScreenRecording: Bool, hasAccessibility: Bool) {
        self.hasScreenRecording = hasScreenRecording
        self.hasAccessibility = hasAccessibility
    }

    public var isMissingAnyPermission: Bool {
        !hasScreenRecording || !hasAccessibility
    }

    public var allGranted: Bool {
        hasScreenRecording && hasAccessibility
    }
}

/// Actions exposed by permission recovery menus on the companion dock.
public enum PermissionMenuAction: Equatable, Sendable {
    case openScreenRecordingSettings
    case openAccessibilitySettings
    case relaunchApp
    case revealAppInFinder
}

/// Pure, view-independent representation of a permission menu entry.
public enum PermissionMenuItem: Equatable, Sendable {
    case action(title: String, symbol: String, action: PermissionMenuAction)
    case info(title: String, symbol: String?)
    case separator
}

/// Compactness mode for the permission prompt area inside `MainPopoverView`.
public enum PopoverPermissionBannerMode: Equatable, Sendable {
    /// Both Screen Recording and Accessibility are granted; render nothing.
    case hidden
    /// Screen Recording is granted and only optional Accessibility is missing; render one compact optional pill.
    case compactOptionalAccessibility
    /// Screen Recording is missing; render the full recovery card (Screen Recording + optional Accessibility + relaunch/Finder).
    case fullRecoveryCard
}

/// Pure UI policy for the companion dock's permission warning indicator and menus.
public enum DockPermissionPolicy {
    /// Shows the orange warning triangle ONLY when required Screen Recording permission is missing.
    /// Once Screen Recording is granted, missing optional Accessibility no longer triggers alarming dock chrome.
    public static func shouldShowWarningTriangle(for status: PermissionStatus) -> Bool {
        !status.hasScreenRecording
    }

    /// Determines whether `MainPopoverView` renders the full recovery card, a single compact optional pill,
    /// or nothing at all.
    public static func popoverBannerMode(for status: PermissionStatus) -> PopoverPermissionBannerMode {
        if !status.hasScreenRecording {
            return .fullRecoveryCard
        }
        if !status.hasAccessibility {
            return .compactOptionalAccessibility
        }
        return .hidden
    }

    /// Shows the neutral chat-bubble icon when there is no short chat title and no warning triangle.
    public static func shouldShowIdleChatIcon(for status: PermissionStatus, hasShortChatTitle: Bool) -> Bool {
        !hasShortChatTitle && !shouldShowWarningTriangle(for: status)
    }

    public static func warningTooltip(for status: PermissionStatus) -> String {
        switch (status.hasScreenRecording, status.hasAccessibility) {
        case (false, false):
            return "未开启「屏幕录制」权限（必选）· 点击打开权限菜单、重启生效或定位 App"
        case (false, true):
            return "未开启「屏幕录制」权限（辅助功能已开启）· 点击授权、重启生效或定位 App"
        case (true, false):
            return "「屏幕录制」已开启；如需自动上滚抓齐，可在「···」菜单开启「辅助功能」"
        case (true, true):
            return "「屏幕录制」与「辅助功能」权限均已开启"
        }
    }

    /// Structured status + recovery menu shown when clicking the dock's orange permission triangle.
    public static func warningMenuItems(for status: PermissionStatus) -> [PermissionMenuItem] {
        var items: [PermissionMenuItem] = []

        if status.hasScreenRecording {
            items.append(.info(title: "✓ 屏幕录制（抓当前屏）已开启", symbol: nil))
        } else {
            items.append(.action(
                title: "开启「屏幕录制」权限（必选 · 抓当前屏）",
                symbol: "lock.shield",
                action: .openScreenRecordingSettings
            ))
        }

        if status.hasAccessibility {
            items.append(.info(title: "✓ 辅助功能（自动上滚）已开启", symbol: nil))
        } else {
            items.append(.action(
                title: "开启「辅助功能」权限（可选 · 自动上滚抓齐）",
                symbol: "arrow.up.and.down.text.horizontal",
                action: .openAccessibilitySettings
            ))
        }

        items.append(.separator)
        items.append(.action(
            title: "已开启但仍提示？重启 App 生效",
            symbol: "arrow.clockwise",
            action: .relaunchApp
        ))
        items.append(.action(
            title: "在访达中显示 App（升级覆盖后请先点「-」删旧再拖入）",
            symbol: "folder",
            action: .revealAppInFinder
        ))
        return items
    }

    /// Permission entries appended inside the dock's `···` ("更多") menu whenever either permission is missing.
    public static func moreMenuPermissionItems(for status: PermissionStatus) -> [PermissionMenuItem] {
        guard status.isMissingAnyPermission else { return [] }
        var items: [PermissionMenuItem] = []
        if !status.hasScreenRecording {
            items.append(.action(
                title: "开启「屏幕录制」权限（必选 · 抓当前屏）",
                symbol: "lock.shield",
                action: .openScreenRecordingSettings
            ))
        }
        if !status.hasAccessibility {
            items.append(.action(
                title: "开启「辅助功能」权限（自动上滚抓齐）",
                symbol: "arrow.up.and.down.text.horizontal",
                action: .openAccessibilitySettings
            ))
        }
        items.append(.action(
            title: "重启 App 生效",
            symbol: "arrow.clockwise",
            action: .relaunchApp
        ))
        items.append(.action(
            title: "在访达中显示 App…",
            symbol: "folder",
            action: .revealAppInFinder
        ))
        return items
    }
}

/// Privacy & Security sub-panes opened in macOS System Settings.
public enum SystemSettingsPrivacyPane: String, Equatable, Sendable, CaseIterable {
    case screenCapture = "Privacy_ScreenCapture"
    case accessibility = "Privacy_Accessibility"

    public var deepLinkURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)")!
    }
}

/// One URL-open step in a System Settings navigation plan.
public struct SystemSettingsNavigationStep: Equatable, Sendable {
    public let url: URL
    public let delayMilliseconds: UInt64

    public init(url: URL, delayMilliseconds: UInt64) {
        self.url = url
        self.delayMilliseconds = delayMilliseconds
    }
}

/// Reliable macOS 13–26 System Settings pane-switching planner.
///
/// When `System Settings.app` is already open on a sibling privacy leaf (e.g. `Privacy_ScreenCapture`),
/// directly opening `Privacy_Accessibility` frequently fails to switch panes. Resetting to the
/// `com.apple.preference.security` root first and then opening the target leaf after ~280ms
/// forces System Settings to reset its navigation stack before pushing the requested pane.
public enum SystemSettingsNavigator {
    public static let systemSettingsBundleID = "com.apple.systempreferences"
    public static let privacySecurityRootURL = URL(string: "x-apple.systempreferences:com.apple.preference.security")!
    public static let runningResetDelayMs: UInt64 = 280

    public static func navigationSteps(
        for pane: SystemSettingsPrivacyPane,
        isSystemSettingsRunning: Bool
    ) -> [SystemSettingsNavigationStep] {
        if isSystemSettingsRunning {
            return [
                SystemSettingsNavigationStep(url: privacySecurityRootURL, delayMilliseconds: 0),
                SystemSettingsNavigationStep(url: pane.deepLinkURL, delayMilliseconds: runningResetDelayMs),
            ]
        }
        return [
            SystemSettingsNavigationStep(url: pane.deepLinkURL, delayMilliseconds: 0),
        ]
    }
}

/// Injection-safe relaunch process specification for macOS `.app` bundles.
public struct AppRelaunchPlan: Equatable, Sendable {
    public let executablePath: String
    public let arguments: [String]
    public let bundleURL: URL

    public static let shellExecutablePath = "/bin/sh"
    /// Constant shell script with zero interpolated paths: `$1` is always passed as a separate argv element.
    public static let relaunchScript = "sleep 0.4; exec /usr/bin/open -n -- \"$1\""
    public static let scriptArgv0 = "relaunch"

    /// Validates that `bundleURL` refers to a local `.app` bundle and builds a safe relaunch plan.
    ///
    /// Returns `nil` for non-file URLs, non-`.app` executables (such as `swift run` / `xctest`),
    /// empty or relative paths, dot-only names, or paths containing NUL bytes.
    public static func make(bundleURL: URL) -> AppRelaunchPlan? {
        guard bundleURL.isFileURL else { return nil }
        let standardized = bundleURL.standardizedFileURL
        let path = standardized.path
        guard !path.isEmpty,
              path.hasPrefix("/"),
              !path.contains("\0"),
              standardized.pathExtension.lowercased() == "app" else {
            return nil
        }
        let stem = standardized.deletingPathExtension().lastPathComponent
        guard !stem.isEmpty, stem != ".", stem != ".." else {
            return nil
        }
        return AppRelaunchPlan(
            executablePath: shellExecutablePath,
            arguments: ["-c", relaunchScript, scriptArgv0, path],
            bundleURL: standardized
        )
    }
}
