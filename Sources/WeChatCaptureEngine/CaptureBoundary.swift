import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import Security

public struct WeChatWindowInfo: Equatable, Sendable {
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let frame: CGRect
    public let title: String
    public let isFrontmost: Bool

    public init(
        windowID: CGWindowID,
        ownerPID: pid_t,
        frame: CGRect,
        title: String,
        isFrontmost: Bool
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.frame = frame
        self.title = title
        self.isFrontmost = isFrontmost
    }
}

/// Classification of an on-screen process relative to WeChat's multi-process family.
public enum WeChatWindowOwnerRole: Equatable, Sendable {
    /// Primary WeChat client (`com.tencent.xinWeChat`).
    case mainApp
    /// Bundled WeChat auxiliary/helper process (`com.tencent.flue.WeChatAppEx` for Channels / Official
    /// Accounts / Mini Programs / Search / Top Stories, `com.tencent.xinWeChat.xplayer`, or any helper
    /// nested inside `WeChat.app`).
    case helperApp
    /// Any unrelated application (used only for Z-order occlusion checks).
    case otherApp
}

/// Pure, testable snapshot of one on-screen window in front-to-back Z-order.
public struct ObservedScreenWindow: Equatable, Sendable {
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let ownerRole: WeChatWindowOwnerRole
    public let layer: Int
    public let alpha: Double
    public let frame: CGRect
    /// `nil` when macOS omits `kCGWindowName` (e.g., before Screen Recording is granted); `""` when explicitly empty.
    public let rawTitle: String?
    public let isOwnApp: Bool

    public init(
        windowID: CGWindowID,
        ownerPID: pid_t,
        ownerRole: WeChatWindowOwnerRole,
        layer: Int = 0,
        alpha: Double = 1.0,
        frame: CGRect,
        rawTitle: String?,
        isOwnApp: Bool = false
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerRole = ownerRole
        self.layer = layer
        self.alpha = alpha
        self.frame = frame
        self.rawTitle = rawTitle
        self.isOwnApp = isOwnApp
    }
}

/// Result of resolving WeChat's main window together with its full Z-order snapshot for occlusion checks.
public struct WeChatMainWindowResolution: Equatable, Sendable {
    public let window: WeChatWindowInfo
    public let zOrderIndex: Int
    public let screenWindows: [ObservedScreenWindow]

    public init(
        window: WeChatWindowInfo,
        zOrderIndex: Int,
        screenWindows: [ObservedScreenWindow]
    ) {
        self.window = window
        self.zOrderIndex = zOrderIndex
        self.screenWindows = screenWindows
    }

    /// Returns `true` when any higher-Z-order visible normal window (`layer == 0`, not belonging to our
    /// own app) overlaps `cgRect`, preventing the `.floating` companion pill from bleeding over
    /// Channels / Official Account / other windows.
    public func isPillOccluded(pillCGRect: CGRect) -> Bool {
        WeChatWindowMatchPolicy.isRectOccluded(
            pillCGRect,
            aboveWindowAt: zOrderIndex,
            in: screenWindows
        )
    }
}

/// Pure, `Sendable` policy governing which macOS WeChat windows qualify as the Main Window (for the
/// floating companion dock) vs. any capturable chat window (for explicit `⌥⇧C` / OCR capture),
/// without ever penetrating through frontmost `WeChatAppEx` (视频号 / 公众号 / 小程序) windows.
public enum WeChatWindowMatchPolicy: Sendable {
    /// Minimum size for a substantial WeChat-family window in the Z-order frontmost gate (ignores tiny tooltips).
    public static let substantialWindowMinWidth: CGFloat = 220
    public static let substantialWindowMinHeight: CGFloat = 180

    /// Minimum dimensions of the real macOS WeChat main window (filters login/mini popups such as 280x380).
    public static let mainWindowMinWidth: CGFloat = 560
    public static let mainWindowMinHeight: CGFloat = 420

    /// Minimum dimensions of a generic capturable WeChat chat window (including detached single-chat popouts).
    public static let chatWindowMinWidth: CGFloat = 320
    public static let chatWindowMinHeight: CGFloat = 320

    /// Exact canonical window titles used by macOS WeChat's Main Window across locales.
    public static let canonicalMainWindowTitles: Set<String> = [
        "微信",
        "wechat",
    ]

    /// Known WeChat helper bundle IDs (Channels / Official Accounts / Mini Programs / media player).
    public static let helperBundleIDs: Set<String> = [
        "com.tencent.flue.WeChatAppEx",
        "com.tencent.xinWeChat.xplayer",
    ]

    public static let helperBundleIDPrefixes: [String] = [
        "com.tencent.xinWeChat.",
        "com.tencent.flue.WeChat",
    ]

    public static func classifyBundle(
        bundleIdentifier: String?,
        bundlePath: String?,
        mainAppBundlePaths: [String]
    ) -> WeChatWindowOwnerRole {
        if bundleIdentifier == CaptureBoundary.chatBundleID {
            return .mainApp
        }
        if let bid = bundleIdentifier, !bid.isEmpty {
            if helperBundleIDs.contains(bid)
                || helperBundleIDPrefixes.contains(where: { bid.hasPrefix($0) })
            {
                return .helperApp
            }
        }
        if let path = bundlePath, !path.isEmpty {
            let stdPath = URL(fileURLWithPath: path).standardizedFileURL.path
            for mainPath in mainAppBundlePaths where !mainPath.isEmpty {
                let stdMain = URL(fileURLWithPath: mainPath).standardizedFileURL.path
                let prefix = stdMain.hasSuffix("/") ? stdMain : stdMain + "/"
                if stdPath.hasPrefix(prefix) {
                    return .helperApp
                }
            }
        }
        return .otherApp
    }

    /// Known CoreGraphics window owner names for WeChat auxiliary helpers (fallback when
    /// `NSWorkspace.runningApplications` has not yet registered a newly spawned helper PID).
    public static let helperOwnerNames: Set<String> = [
        "wechatappex",
        "xplayer",
        "wechat helper",
        "wechathelper",
    ]

    public static func isHelperOwnerName(_ ownerName: String?) -> Bool {
        guard let raw = ownerName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return false
        }
        return helperOwnerNames.contains(raw)
    }

    public static func isMainWindowTitle(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return canonicalMainWindowTitles.contains(lower)
    }

    /// Single source of truth for whether CoreGraphics actually populated `kCGWindowName` in this process.
    /// Guards against processes where live ScreenCaptureKit succeeded before restart while
    /// `CGWindowListCopyWindowInfo` still omits `kCGWindowName` (`nil`).
    public static func areWindowTitlesReadable(
        in windows: [ObservedScreenWindow],
        screenCaptureReadable: Bool
    ) -> Bool {
        let anyReadableMainTitle = windows.contains { w in
            w.ownerRole == .mainApp
                && isVisibleNormalWindow(w)
                && !(w.rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        if anyReadableMainTitle { return true }
        guard screenCaptureReadable else { return false }
        return windows.contains { w in
            (w.ownerRole == .mainApp || w.ownerRole == .helperApp)
                && isVisibleNormalWindow(w)
                && w.rawTitle != nil
        }
    }

    public static func framesMatchWithinTolerance(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 16) -> Bool {
        guard lhs.width > 0, lhs.height > 0, rhs.width > 0, rhs.height > 0 else { return false }
        return abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.maxX - rhs.maxX) <= tolerance
            && abs(lhs.maxY - rhs.maxY) <= tolerance
    }

    /// Returns `true` when `mainRect` and `helperRect` represent the paired WeChat wrapper +
    /// `WeChatAppEx` content window pair (e.g., Channels / Official Account / Mini Program container).
    public static func framesMatchHelperContainer(mainRect: CGRect, helperRect: CGRect) -> Bool {
        guard mainRect.width > 0, mainRect.height > 0,
              helperRect.width > 0, helperRect.height > 0 else {
            return false
        }
        if framesMatchWithinTolerance(mainRect, helperRect, tolerance: 16) {
            return true
        }
        let intersection = mainRect.intersection(helperRect)
        guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else {
            return false
        }
        let interArea = intersection.width * intersection.height
        let mainArea = mainRect.width * mainRect.height
        let helperArea = helperRect.width * helperRect.height
        let unionArea = mainArea + helperArea - interArea
        if unionArea > 0, (interArea / unionArea) >= 0.80 {
            return true
        }
        // Native wrapper window with top titlebar enclosing a WeChatAppEx WebView filling >= 75% of it.
        if (interArea / helperArea) >= 0.90 && (interArea / mainArea) >= 0.75 {
            return true
        }
        return false
    }

    private static func isVisibleNormalWindow(_ w: ObservedScreenWindow) -> Bool {
        w.layer == 0 && w.alpha > 0.05 && w.frame.width > 0 && w.frame.height > 0
    }

    private static func isSubstantialWeChatFamilyWindow(_ w: ObservedScreenWindow) -> Bool {
        guard isVisibleNormalWindow(w),
              w.ownerRole == .mainApp || w.ownerRole == .helperApp else {
            return false
        }
        return w.frame.width >= substantialWindowMinWidth && w.frame.height >= substantialWindowMinHeight
    }

    /// Checks whether a `.mainApp` window with missing/empty or non-main title is coupled to a visible
    /// `.helperApp` window (matching bounds and either directly coupled in Z-order or immediately paired).
    /// Never rejects a window whose title is already confirmed to be `"微信"` / `"WeChat"`.
    private static func isHelperPairedContainer(
        _ candidate: ObservedScreenWindow,
        at index: Int,
        in windows: [ObservedScreenWindow]
    ) -> Bool {
        let trimmed = candidate.rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isMainWindowTitle(trimmed) {
            return false
        }
        for (otherIdx, other) in windows.enumerated() {
            guard other.ownerRole == .helperApp,
                  isSubstantialWeChatFamilyWindow(other),
                  framesMatchHelperContainer(mainRect: candidate.frame, helperRect: other.frame) else {
                continue
            }
            // Helper directly above or coupled with this wrapper window.
            if otherIdx < index {
                return true
            }
            // Check whether no other substantial WeChat-family window lies between `candidate` and `other`
            // (the exact `WeChat` wrapper + `WeChatAppEx` child pair observed on macOS WeChat 4.x).
            let betweenHasOtherWeChat = windows[(index + 1)..<otherIdx].contains(where: isSubstantialWeChatFamilyWindow)
            if !betweenHasOtherWeChat {
                return true
            }
        }
        return false
    }

    /// Resolves ONLY the WeChat Main Window for attaching the floating companion dock pill.
    ///
    /// Guarantees:
    /// 1. Never attaches to `WeChatAppEx` (视频号 / 公众号 / 小程序 / 看一看 / 搜一搜) or `XPlayer`.
    /// 2. Never penetrates through a frontmost helper / sub-window / dialog onto the occluded main window behind it.
    /// 3. Never attaches to empty-titled helper container windows, article windows, detached single-chat popouts,
    ///    or mini/login popups (`< 560x420`).
    /// 4. Still works cleanly before Screen Recording is granted (when macOS omits all `kCGWindowName` values)
    ///    so new users still see the permission guide badge on the WeChat main window.
    public static func matchMainWindow(
        in windows: [ObservedScreenWindow],
        isWeChatFrontmost: Bool,
        screenCaptureReadable: Bool,
        focusedAXTitle: String? = nil,
        focusedAXFrame: CGRect? = nil
    ) -> WeChatMainWindowResolution? {
        guard isWeChatFrontmost else { return nil }

        let titlesReadable = areWindowTitlesReadable(
            in: windows,
            screenCaptureReadable: screenCaptureReadable
        )

        // Strict frontmost Z-order gate: inspect ONLY the topmost substantial WeChat-family window.
        // Never `continue` past a frontmost Channels / Official Account / Mini Program / dialog window.
        guard let topIndex = windows.firstIndex(where: isSubstantialWeChatFamilyWindow) else {
            return nil
        }
        let top = windows[topIndex]

        guard top.ownerRole == .mainApp else {
            return nil
        }
        guard top.frame.width >= mainWindowMinWidth, top.frame.height >= mainWindowMinHeight else {
            return nil
        }

        let trimmedTitle = top.rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedAXTitle = focusedAXTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var verifiedAXTitleForTop: String? = nil

        if titlesReadable {
            guard isMainWindowTitle(trimmedTitle) else {
                return nil
            }
        } else {
            // No Screen Recording permission yet (OS hides kCGWindowName).
            // Only attribute `focusedAXTitle` to `top` when `focusedAXFrame` confirms AX is describing `top`
            // itself (prevents an underlying Main Window's AX focus from bleeding onto a frontmost
            // Channels / Official Account wrapper window).
            if let axFrame = focusedAXFrame {
                if framesMatchWithinTolerance(top.frame, axFrame, tolerance: 16) {
                    if !trimmedAXTitle.isEmpty {
                        guard isMainWindowTitle(trimmedAXTitle) else {
                            return nil
                        }
                        verifiedAXTitleForTop = trimmedAXTitle
                    } else if isHelperPairedContainer(top, at: topIndex, in: windows) {
                        return nil
                    }
                } else {
                    // AX focused window is a DIFFERENT window than `top`: if AX proves the Main Window is
                    // behind `top`, or if `top` is a paired helper container, reject `top`.
                    if isMainWindowTitle(trimmedAXTitle) || isHelperPairedContainer(top, at: topIndex, in: windows) {
                        return nil
                    }
                }
            } else {
                // Frame unavailable from AX: never allow an unverified AX title to bypass helper pairing.
                if isHelperPairedContainer(top, at: topIndex, in: windows) {
                    return nil
                }
                if !trimmedAXTitle.isEmpty {
                    guard isMainWindowTitle(trimmedAXTitle) else {
                        return nil
                    }
                    verifiedAXTitleForTop = trimmedAXTitle
                }
            }
        }

        let effectiveTitle: String
        if !trimmedTitle.isEmpty {
            effectiveTitle = trimmedTitle
        } else if let verifiedAXTitleForTop {
            effectiveTitle = verifiedAXTitleForTop
        } else {
            effectiveTitle = ""
        }

        return WeChatMainWindowResolution(
            window: WeChatWindowInfo(
                windowID: top.windowID,
                ownerPID: top.ownerPID,
                frame: top.frame,
                title: effectiveTitle,
                isFrontmost: true
            ),
            zOrderIndex: topIndex,
            screenWindows: windows
        )
    }

    private struct ChatWindowCandidateCheck {
        let valid: Bool
        let effectiveTitle: String
        let verifiedAXMain: Bool
    }

    /// Returns the frame-verified AX title when CoreGraphics titles are unavailable and AX
    /// describes `w` itself (keeps dock visibility and `⌥⇧C` capture in strict lockstep).
    private static func axTitleForChatWindow(
        _ w: ObservedScreenWindow,
        isTopFrontmost: Bool,
        titlesReadable: Bool,
        isWeChatFrontmost: Bool,
        trimmedAXTitle: String,
        focusedAXFrame: CGRect?
    ) -> String? {
        guard !titlesReadable, isWeChatFrontmost, !trimmedAXTitle.isEmpty else { return nil }
        if let axFrame = focusedAXFrame {
            return framesMatchWithinTolerance(w.frame, axFrame, tolerance: 16) ? trimmedAXTitle : nil
        }
        return isTopFrontmost ? trimmedAXTitle : nil
    }

    @inline(never)
    private static func checkChatWindowCandidate(
        _ w: ObservedScreenWindow,
        at idx: Int,
        in windows: [ObservedScreenWindow],
        isTopFrontmost: Bool,
        titlesReadable: Bool,
        isWeChatFrontmost: Bool,
        trimmedAXTitle: String,
        focusedAXFrame: CGRect?
    ) -> ChatWindowCandidateCheck {
        guard w.ownerRole == .mainApp,
              isVisibleNormalWindow(w),
              w.frame.width >= chatWindowMinWidth,
              w.frame.height >= chatWindowMinHeight else {
            return ChatWindowCandidateCheck(valid: false, effectiveTitle: "", verifiedAXMain: false)
        }
        let cgTitle = w.rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let axTitle = axTitleForChatWindow(
            w,
            isTopFrontmost: isTopFrontmost,
            titlesReadable: titlesReadable,
            isWeChatFrontmost: isWeChatFrontmost,
            trimmedAXTitle: trimmedAXTitle,
            focusedAXFrame: focusedAXFrame
        )
        let effectiveTitle = !cgTitle.isEmpty ? cgTitle : (axTitle ?? "")

        if CaptureBoundary.isIgnoredWindowTitle(effectiveTitle) {
            return ChatWindowCandidateCheck(valid: false, effectiveTitle: "", verifiedAXMain: false)
        }
        if titlesReadable && cgTitle.isEmpty {
            // With Screen Recording granted, both the WeChat main window ("微信"/"WeChat") and
            // popped-out chat windows have non-empty titles; empty-titled windows are helper wrappers.
            return ChatWindowCandidateCheck(valid: false, effectiveTitle: "", verifiedAXMain: false)
        }
        // Frame-verified AX Main Window confirmation skips helper-container rejection (matching dock
        // behavior on maximized 14" screens where a background WeChatAppEx shares the screen size).
        let verifiedAXMain: Bool
        if let axTitle, focusedAXFrame != nil, isMainWindowTitle(axTitle) {
            verifiedAXMain = true
        } else {
            verifiedAXMain = false
        }
        if !verifiedAXMain && isHelperPairedContainer(w, at: idx, in: windows) {
            return ChatWindowCandidateCheck(valid: false, effectiveTitle: "", verifiedAXMain: false)
        }
        return ChatWindowCandidateCheck(valid: true, effectiveTitle: effectiveTitle, verifiedAXMain: verifiedAXMain)
    }

    /// Resolves a capturable WeChat chat window (Main Window or legitimate detached chat popout) for
    /// OCR capture and clipboard attribution, while strictly rejecting `WeChatAppEx`, helper-paired
    /// container windows, and ignored utility/media/Channels/Official-Account windows.
    public static func matchChatWindow(
        in windows: [ObservedScreenWindow],
        isWeChatFrontmost: Bool,
        requireFrontmost: Bool,
        screenCaptureReadable: Bool,
        focusedAXTitle: String? = nil,
        focusedAXFrame: CGRect? = nil
    ) -> WeChatWindowInfo? {
        if requireFrontmost && !isWeChatFrontmost {
            return nil
        }

        let titlesReadable = areWindowTitlesReadable(
            in: windows,
            screenCaptureReadable: screenCaptureReadable
        )
        let trimmedAXTitle = focusedAXTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if requireFrontmost {
            // Strict frontmost gate: never fall through behind a frontmost Channels / Official Account / ignored window.
            guard let topIndex = windows.firstIndex(where: isSubstantialWeChatFamilyWindow) else {
                return nil
            }
            let top = windows[topIndex]
            let check = checkChatWindowCandidate(
                top,
                at: topIndex,
                in: windows,
                isTopFrontmost: true,
                titlesReadable: titlesReadable,
                isWeChatFrontmost: isWeChatFrontmost,
                trimmedAXTitle: trimmedAXTitle,
                focusedAXFrame: focusedAXFrame
            )
            guard check.valid else {
                return nil
            }
            return WeChatWindowInfo(
                windowID: top.windowID,
                ownerPID: top.ownerPID,
                frame: top.frame,
                title: check.effectiveTitle,
                isFrontmost: true
            )
        }

        // Non-frontmost lookup (e.g. `⌥⇧C` invoked from Codex while WeChat is in background):
        // skip helper & wrapper windows cleanly and prefer a canonical Main Window when available.
        let topIndex = windows.firstIndex(where: isSubstantialWeChatFamilyWindow)
        var fallbackChat: WeChatWindowInfo? = nil
        for (idx, w) in windows.enumerated() {
            let check = checkChatWindowCandidate(
                w,
                at: idx,
                in: windows,
                isTopFrontmost: idx == topIndex,
                titlesReadable: titlesReadable,
                isWeChatFrontmost: isWeChatFrontmost,
                trimmedAXTitle: trimmedAXTitle,
                focusedAXFrame: focusedAXFrame
            )
            guard check.valid else { continue }
            let info = WeChatWindowInfo(
                windowID: w.windowID,
                ownerPID: w.ownerPID,
                frame: w.frame,
                title: check.effectiveTitle,
                isFrontmost: isWeChatFrontmost
            )
            if (isMainWindowTitle(check.effectiveTitle) || check.verifiedAXMain)
                && w.frame.width >= mainWindowMinWidth
                && w.frame.height >= mainWindowMinHeight
            {
                return info
            }
            if fallbackChat == nil {
                fallbackChat = info
            }
        }
        return fallbackChat
    }

    /// Returns `true` if any visible normal (`layer == 0`) window above `windowIndex` (not owned by our
    /// own app) intersects `targetCGRect`. Prevents the `.floating` pill from painting over Channels,
    /// Official Account windows, or overlapping third-party windows.
    public static func isRectOccluded(
        _ targetCGRect: CGRect,
        aboveWindowAt windowIndex: Int,
        in windows: [ObservedScreenWindow]
    ) -> Bool {
        guard windowIndex > 0, targetCGRect.width > 0, targetCGRect.height > 0 else {
            return false
        }
        let upperBound = min(windowIndex, windows.count)
        for idx in 0..<upperBound {
            let w = windows[idx]
            guard !w.isOwnApp,
                  isVisibleNormalWindow(w),
                  w.frame.width >= 40, w.frame.height >= 24 else {
                continue
            }
            let overlap = w.frame.intersection(targetCGRect)
            if !overlap.isNull && overlap.width > 1 && overlap.height > 1 {
                return true
            }
        }
        return false
    }
}

/// Inspects active console session, permissions, and visible WeChat chat windows strictly via official macOS APIs.
public enum CaptureBoundary {
    public static let chatBundleID = "com.tencent.xinWeChat"

    private final class LiveScreenCaptureState: @unchecked Sendable {
        private let lock = NSLock()
        private var verified = false

        func set(_ value: Bool) {
            lock.lock()
            verified = value
            lock.unlock()
        }

        func get() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return verified
        }
    }

    private static let liveScreenCaptureState = LiveScreenCaptureState()

    private static let ignoredExactTitles: Set<String> = [
        "朋友圈", "视频号", "微信视频号", "公众号", "订阅号", "订阅号消息", "服务号",
        "小程序", "看一看", "搜一搜", "收藏", "聊天文件", "微信文章",
        "图片查看", "图片与视频", "文件预览",
        "设置", "偏好设置", "登录", "微信登录", "语音通话", "视频通话",
        "moments", "channels", "official accounts", "subscriptions", "mini program",
        "top stories", "search", "favorites", "settings", "preferences",
    ]
    private static let ignoredTitlePrefixes: [String] = [
        "图片查看", "图片与视频", "文件预览", "微信登录",
        "视频号 -", "视频号-", "公众号 -", "公众号-", "微信文章 -", "微信文章-",
        "设置 -", "设置-", "偏好设置 -", "偏好设置-",
    ]

    static func isIgnoredWindowTitle(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if ignoredExactTitles.contains(lower) { return true }
        return ignoredTitlePrefixes.contains(where: { lower.hasPrefix($0) })
    }

    /// Records whether a live user-initiated ScreenCaptureKit call succeeded in this process.
    /// Needed because `CGPreflightScreenCaptureAccess()` caches `false` for the lifetime of the
    /// process on macOS 14–26 even after ScreenCaptureKit authorization succeeds.
    public static func markLiveScreenCaptureVerified(_ verified: Bool) {
        liveScreenCaptureState.set(verified)
    }

    public static func isLiveScreenCaptureVerified() -> Bool {
        liveScreenCaptureState.get()
    }

    public static func hasScreenCapturePermission() -> Bool {
        CGPreflightScreenCaptureAccess() || isLiveScreenCaptureVerified()
    }

    /// Inspects the running bundle path, sibling duplicate `.app` installations, and signing mode
    /// so permission-denial toasts and the permission guide can explain stale TCC entries accurately.
    public static func inspectScreenCaptureDiagnostic(
        bundleURL: URL = Bundle.main.bundleURL,
        fileManager: FileManager = .default
    ) -> ScreenCaptureDiagnostic {
        let appName = bundleURL.pathExtension.lowercased() == "app"
            ? bundleURL.lastPathComponent
            : "WeChat for Agent.app"
        let home = fileManager.homeDirectoryForCurrentUser
        let searchCandidates = [
            URL(fileURLWithPath: "/Applications").appendingPathComponent(appName),
            home.appendingPathComponent("Applications").appendingPathComponent(appName),
            home.appendingPathComponent("Downloads").appendingPathComponent(appName),
        ]
        var existingPaths: [String] = []
        for candidate in searchCandidates {
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                existingPaths.append(candidate.resolvingSymlinksInPath().path)
            }
        }
        return ScreenCaptureDiagnostic.evaluate(
            runningBundlePath: bundleURL.resolvingSymlinksInPath().path,
            candidateAppPaths: existingPaths,
            isAdHocSigned: isBundleAdHocSigned(bundleURL: bundleURL),
            preflightGranted: CGPreflightScreenCaptureAccess()
        )
    }

    public static func isBundleAdHocSigned(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            return true
        }
        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF)
        guard status == errSecSuccess, let info = infoCF as? [String: Any] else {
            return true
        }
        if let flags = info[kSecCodeInfoFlags as String] as? UInt32,
           (flags & 0x0002) != 0 // kSecCodeSignatureAdhoc
        {
            return true
        }
        let teamID = (info[kSecCodeInfoTeamIdentifier as String] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return teamID.isEmpty
    }

    @discardableResult
    public static func requestScreenCapturePermission() -> Bool {
        if hasScreenCapturePermission() { return true }
        return CGRequestScreenCaptureAccess()
    }

    public static func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestAccessibilityPermission(prompt: Bool = true) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    public static func sessionAvailable() -> Bool {
        guard let properties = CGSessionCopyCurrentDictionary() as? [String: Any],
              properties[kCGSessionOnConsoleKey as String] as? Bool == true,
              properties["CGSSessionScreenIsLocked"] as? Bool != true,
              CGDisplayIsAsleep(CGMainDisplayID()) == 0 else {
            return false
        }
        return true
    }

    public static func isWeChatRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: chatBundleID).isEmpty
    }

    @MainActor
    @discardableResult
    public static func activateWeChat() -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: chatBundleID).first else {
            return false
        }
        if app.isHidden {
            app.unhide()
        }
        return app.activate(options: [.activateAllWindows])
    }

    private static func captureObservedScreenWindows() -> (
        windows: [ObservedScreenWindow],
        mainPIDs: Set<pid_t>,
        frontPID: pid_t?,
        isWeChatFrontmost: Bool
    )? {
        guard sessionAvailable() else { return nil }
        let runningApps = NSWorkspace.shared.runningApplications
        let mainApps = runningApps.filter { $0.bundleIdentifier == chatBundleID && !$0.isHidden }
        let mainPIDs = Set(mainApps.map(\.processIdentifier))
        guard !mainPIDs.isEmpty else { return nil }

        let mainBundlePaths = mainApps.compactMap { $0.bundleURL?.path }
        var roleByPID: [pid_t: WeChatWindowOwnerRole] = [:]
        // Keep `!$0.isHidden` strictly for main apps; include all running helper apps (even hidden-flagged
        // accessory processes) so their on-screen windows are never misclassified as `.otherApp`.
        for app in runningApps {
            if app.bundleIdentifier == chatBundleID && app.isHidden {
                continue
            }
            let role = WeChatWindowMatchPolicy.classifyBundle(
                bundleIdentifier: app.bundleIdentifier,
                bundlePath: app.bundleURL?.path,
                mainAppBundlePaths: mainBundlePaths
            )
            if role != .otherApp {
                roleByPID[app.processIdentifier] = role
            }
        }

        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let isWeChatFrontmost = frontPID.map { mainPIDs.contains($0) } ?? false
        let ownPID = ProcessInfo.processInfo.processIdentifier

        guard let rawWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
            return nil
        }

        var unknownPIDRoleCache: [pid_t: WeChatWindowOwnerRole] = [:]
        var observed: [ObservedScreenWindow] = []
        observed.reserveCapacity(rawWindows.count)
        for item in rawWindows {
            guard let layer = item[kCGWindowLayer as String] as? Int,
                  let pid = item[kCGWindowOwnerPID as String] as? pid_t,
                  let wid = item[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = item[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let alpha = (item[kCGWindowAlpha as String] as? Double) ?? 1.0
            let rawTitle = item[kCGWindowName as String] as? String
            let ownerName = item[kCGWindowOwnerName as String] as? String
            let role: WeChatWindowOwnerRole
            if let known = roleByPID[pid] {
                role = known
            } else if let cached = unknownPIDRoleCache[pid] {
                role = cached
            } else {
                // Fallback for freshly spawned WeChatAppEx / XPlayer helpers not yet in `runningApplications`.
                var resolved: WeChatWindowOwnerRole = .otherApp
                if let app = NSRunningApplication(processIdentifier: pid) {
                    let classified = WeChatWindowMatchPolicy.classifyBundle(
                        bundleIdentifier: app.bundleIdentifier,
                        bundlePath: app.bundleURL?.path,
                        mainAppBundlePaths: mainBundlePaths
                    )
                    if classified == .helperApp {
                        resolved = .helperApp
                    }
                }
                if resolved == .otherApp && WeChatWindowMatchPolicy.isHelperOwnerName(ownerName) {
                    resolved = .helperApp
                }
                unknownPIDRoleCache[pid] = resolved
                role = resolved
            }
            observed.append(
                ObservedScreenWindow(
                    windowID: wid,
                    ownerPID: pid,
                    ownerRole: role,
                    layer: layer,
                    alpha: alpha,
                    frame: rect,
                    rawTitle: rawTitle,
                    isOwnApp: pid == ownPID
                )
            )
        }
        return (observed, mainPIDs, frontPID, isWeChatFrontmost)
    }

    /// Reads focused window title + bounds via bounded-timeout AX IPC (0.15s cap) with safe CFTypeID checks.
    private static func focusedAXWindowSnapshot(forPID pid: pid_t) -> (title: String?, frame: CGRect?) {
        guard hasAccessibilityPermission() else { return (nil, nil) }
        let axApp = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(axApp, 0.15)
        var focusedRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedRef)
        guard status == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return (nil, nil)
        }
        let focusedWin = focusedRef as! AXUIElement
        _ = AXUIElementSetMessagingTimeout(focusedWin, 0.15)

        var title: String? = nil
        var titleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedWin, kAXTitleAttribute as CFString, &titleRef) == .success,
           let raw = titleRef as? String
        {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                title = trimmed
            }
        }

        var frame: CGRect? = nil
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedWin, kAXPositionAttribute as CFString, &posRef) == .success,
           AXUIElementCopyAttributeValue(focusedWin, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let posRef, let sizeRef,
           CFGetTypeID(posRef) == AXValueGetTypeID(),
           CFGetTypeID(sizeRef) == AXValueGetTypeID()
        {
            var pt = CGPoint.zero
            var sz = CGSize.zero
            if AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
               AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz),
               sz.width > 0, sz.height > 0
            {
                frame = CGRect(origin: pt, size: sz)
            }
        }

        return (title, frame)
    }

    private static func focusedAXSnapshotIfNeeded(
        snapshot: (windows: [ObservedScreenWindow], mainPIDs: Set<pid_t>, frontPID: pid_t?, isWeChatFrontmost: Bool),
        cgPreflight: Bool
    ) -> (title: String?, frame: CGRect?) {
        guard snapshot.isWeChatFrontmost,
              !WeChatWindowMatchPolicy.areWindowTitlesReadable(
                in: snapshot.windows,
                screenCaptureReadable: cgPreflight
              ),
              let frontPID = snapshot.frontPID,
              snapshot.mainPIDs.contains(frontPID) else {
            return (nil, nil)
        }
        return focusedAXWindowSnapshot(forPID: frontPID)
    }

    /// Resolves ONLY the WeChat Main Window for docking the floating companion pill, together with
    /// the Z-order snapshot needed to hide the pill whenever Channels / Official Accounts / Mini Programs
    /// or other windows sit above it.
    public static func findWeChatMainWindowForDock() -> WeChatMainWindowResolution? {
        guard let snapshot = captureObservedScreenWindows() else { return nil }
        guard snapshot.isWeChatFrontmost else { return nil }
        let cgPreflight = CGPreflightScreenCaptureAccess()
        let ax = focusedAXSnapshotIfNeeded(snapshot: snapshot, cgPreflight: cgPreflight)
        return WeChatWindowMatchPolicy.matchMainWindow(
            in: snapshot.windows,
            isWeChatFrontmost: true,
            screenCaptureReadable: cgPreflight,
            focusedAXTitle: ax.title,
            focusedAXFrame: ax.frame
        )
    }

    /// Returns the frontmost WeChat chat window if WeChat is currently active, or optionally the topmost visible WeChat chat window.
    public static func findWeChatChatWindow(requireFrontmost: Bool) -> WeChatWindowInfo? {
        guard let snapshot = captureObservedScreenWindows() else { return nil }
        let cgPreflight = CGPreflightScreenCaptureAccess()
        let ax = focusedAXSnapshotIfNeeded(snapshot: snapshot, cgPreflight: cgPreflight)
        return WeChatWindowMatchPolicy.matchChatWindow(
            in: snapshot.windows,
            isWeChatFrontmost: snapshot.isWeChatFrontmost,
            requireFrontmost: requireFrontmost,
            screenCaptureReadable: cgPreflight,
            focusedAXTitle: ax.title,
            focusedAXFrame: ax.frame
        )
    }

    /// Returns the topmost visible macOS System Settings window rect in CoreGraphics (top-left origin)
    /// coordinates. Inspects only PID + window bounds so it works even before Screen Recording is granted.
    public static func findSystemSettingsWindowCGFrame() -> CGRect? {
        let apps = NSRunningApplication.runningApplications(
            withBundleIdentifier: SystemSettingsNavigator.systemSettingsBundleID
        )
        let pids = Set(apps.filter { !$0.isHidden }.map(\.processIdentifier))
        guard !pids.isEmpty else { return nil }

        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
            return nil
        }

        for item in windows {
            guard (item[kCGWindowLayer as String] as? Int) == 0,
                  let pid = item[kCGWindowOwnerPID as String] as? pid_t,
                  pids.contains(pid),
                  let boundsDict = item[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 300, rect.height >= 300 else {
                continue
            }
            let alpha = (item[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.05 else { continue }
            return rect
        }
        return nil
    }
}
