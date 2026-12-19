import AppKit
import Combine
import Foundation
import WeChatForAgentCore

/// Coordinates on-demand WeChat OCR capture sessions (both manual scrolling and automatic upward scrolling).
@MainActor
public final class CaptureSessionController: ObservableObject {
    public enum Phase: Equatable {
        case idle
        case capturing
    }

    public enum PermissionIssue: Equatable {
        case none
        case screenRecordingRequired
        case accessibilityRequired
        case weChatNotFound
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var sessionTitle: String = ""
    @Published public private(set) var isGroup: Bool = false
    @Published public private(set) var messageCount: Int = 0
    @Published public private(set) var frameCount: Int = 0
    @Published public private(set) var gapCount: Int = 0
    @Published public private(set) var isAutoScrolling: Bool = false
    @Published public var autoScrollDepth: AutoScrollDepth = .screens25
    @Published public private(set) var autoScrollStep: Int = 0
    @Published public private(set) var autoScrollMaxSteps: Int = 35
    @Published public private(set) var statusHint: String = "准备就绪"
    @Published public private(set) var permissionIssue: PermissionIssue = .none
    @Published public private(set) var latestPreviewLines: [String] = []
    @Published public private(set) var targetWindowFrame: CGRect? = nil

    private let recognizer = WeChatFrameRecognizer()
    private let stitcher = TimelineStitcher()
    private let autoScroller = AutoScroller()

    private var captureTask: Task<Void, Never>?
    private var autoScrollTask: Task<Void, Never>?
    private var autoScrollRunID: UInt64 = 0
    private var lockedWindowID: CGWindowID?
    private var lastFrameHash: String = ""
    private var lastGeometry: (paneLeft: Double, inputFloor: Double) = (0.30, 0.20)
    private var usedAutoScrollInSession = false

    public var onSessionFinished: ((ChatSessionDraft) -> Void)?
    public var onSessionCancelled: (() -> Void)?
    public var hudExclusionRectProvider: (() -> CGRect?)? {
        didSet {
            autoScroller.ignoredAppKitRectProvider = hudExclusionRectProvider
        }
    }

    public init() {}

    public func startSession(autoScroll: Bool = false, depth: AutoScrollDepth? = nil) {
        stopInternalTasks()
        stitcher.reset()
        autoScroller.resetCalibration()
        lockedWindowID = nil
        targetWindowFrame = nil

        if let depth {
            autoScrollDepth = depth
        }
        autoScrollMaxSteps = autoScrollDepth.maxSteps
        autoScrollStep = 0
        usedAutoScrollInSession = false
        lastFrameHash = ""
        sessionTitle = ""
        isGroup = false
        messageCount = 0
        frameCount = 0
        gapCount = 0
        latestPreviewLines = []
        permissionIssue = .none

        guard CaptureBoundary.hasScreenCapturePermission() else {
            _ = CaptureBoundary.requestScreenCapturePermission()
            permissionIssue = .screenRecordingRequired
            statusHint = "请先在系统设置授予「屏幕录制」权限，或直接使用剪贴板/文件导入"
            phase = .idle
            return
        }

        guard CaptureBoundary.isWeChatRunning() else {
            permissionIssue = .weChatNotFound
            statusHint = "未检测到正在运行的微信，请先打开微信聊天窗口"
            phase = .idle
            return
        }

        // Bring WeChat to front if started from our menu bar button
        if CaptureBoundary.findWeChatChatWindow(requireFrontmost: true) == nil {
            CaptureBoundary.activateWeChat()
        }

        phase = .capturing
        statusHint = autoScroll ? "正在自动向上滚屏抓取… 动鼠标或再按 ⌥⇧W 立即复制" : "向上滑动微信聊天，再按 ⌥⇧W 立即复制到剪贴板"

        captureTask = Task { [weak self] in
            guard let self else { return }
            // Give macOS a tiny moment to activate WeChat if invoked from menu bar
            try? await Task.sleep(nanoseconds: 220_000_000)

            // Perform immediate initial frame capture
            _ = await self.captureSingleFrame(force: true, preferredDirection: .up)

            if autoScroll && self.phase == .capturing {
                self.startAutoScroll()
            }

            // Continuous lightweight manual-scroll polling loop (pauses automatically while auto-scroll drives its own cadence)
            while !Task.isCancelled && self.phase == .capturing {
                try? await Task.sleep(nanoseconds: 680_000_000)
                guard !Task.isCancelled && self.phase == .capturing else { break }
                if !self.isAutoScrolling {
                    _ = await self.captureSingleFrame(force: false, preferredDirection: .up)
                }
            }
        }
    }

    public func toggleAutoScroll() {
        if isAutoScrolling {
            stopAutoScroll(reasonHint: "已暂停自动滚屏 · 可继续手动滚动或点完成")
        } else {
            startAutoScroll()
        }
    }

    public func startAutoScroll() {
        guard phase == .capturing else { return }
        guard CaptureBoundary.hasAccessibilityPermission() else {
            _ = CaptureBoundary.requestAccessibilityPermission(prompt: true)
            permissionIssue = .accessibilityRequired
            statusHint = "自动滚屏需授予「辅助功能」权限（手动滚屏无需此权限）"
            return
        }

        permissionIssue = .none
        autoScrollTask?.cancel()
        autoScrollRunID &+= 1
        let myRunID = autoScrollRunID
        autoScroller.resetCalibration()
        isAutoScrolling = true
        usedAutoScrollInSession = true
        autoScrollStep = 0
        autoScrollMaxSteps = autoScrollDepth.maxSteps
        statusHint = "自动向上滚屏中 (0/\(autoScrollMaxSteps)) · 移动鼠标随时停止"

        autoScrollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var shouldAutoFinish = false
            var shouldCancel = false

            defer {
                if self.autoScrollRunID == myRunID {
                    self.autoScroller.stopMonitoringUserIntervention()
                    self.isAutoScrolling = false
                    if shouldCancel {
                        self.cancelSession()
                    } else if shouldAutoFinish && self.phase == .capturing && self.stitcher.messageCount > 0 {
                        _ = self.finishSession()
                    }
                }
            }

            // Ensure WeChat is frontmost before scrolling
            if CaptureBoundary.findWeChatChatWindow(requireFrontmost: true) == nil {
                CaptureBoundary.activateWeChat()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard !Task.isCancelled, self.autoScrollRunID == myRunID, self.phase == .capturing else { return }

            // Capture current bottom frame if not captured yet
            if self.frameCount == 0 {
                _ = await self.captureSingleFrame(force: true, preferredDirection: .up)
            }
            guard !Task.isCancelled, self.autoScrollRunID == myRunID, self.phase == .capturing else { return }

            guard self.resolveActiveWindow() != nil else {
                self.statusHint = "未检测到前台微信聊天窗口"
                return
            }

            var unchangedStreak = 0
            for step in 1...self.autoScrollMaxSteps {
                if Task.isCancelled || self.autoScrollRunID != myRunID || self.phase != .capturing || !self.isAutoScrolling {
                    return
                }
                if self.autoScroller.interventionKind == .cancelEscape {
                    shouldCancel = true
                    return
                }
                if self.autoScroller.interventionKind == .finishNow {
                    shouldAutoFinish = true
                    return
                }
                guard let currentWin = self.resolveActiveWindow(), currentWin.isFrontmost else {
                    shouldAutoFinish = self.stitcher.messageCount > 0
                    return
                }

                self.autoScrollStep = step
                self.statusHint = "自动滚屏中 (\(step)/\(self.autoScrollMaxSteps)) · 动鼠标或再按 ⌥⇧W 立即复制 · Esc 取消"

                let ctx = AutoScroller.StepContext(
                    windowFrame: currentWin.frame,
                    paneLeft: self.lastGeometry.paneLeft,
                    inputFloor: self.lastGeometry.inputFloor
                )
                let previousHash = self.lastFrameHash
                let ok = await self.autoScroller.performScrollStep(context: ctx)
                if !ok || Task.isCancelled || self.autoScrollRunID != myRunID || self.phase != .capturing {
                    if self.autoScrollRunID == myRunID {
                        if self.autoScroller.interventionKind == .cancelEscape {
                            shouldCancel = true
                        } else if self.autoScroller.interventionKind == .finishNow {
                            shouldAutoFinish = true
                        }
                    }
                    return
                }

                // Wait for WeChat to settle after smooth scroll
                try? await Task.sleep(nanoseconds: 420_000_000)
                if Task.isCancelled || self.autoScrollRunID != myRunID || self.phase != .capturing { return }
                if self.autoScroller.interventionKind == .cancelEscape {
                    shouldCancel = true
                    return
                }
                if self.autoScroller.interventionKind == .finishNow {
                    shouldAutoFinish = true
                    return
                }

                let outcome = await self.captureSingleFrame(force: false, preferredDirection: .up)
                if let report = outcome.report {
                    self.autoScroller.observeStitchDirection(report.direction)
                }

                if outcome.hash == previousHash && !previousHash.isEmpty {
                    // If we started at the bottom and Natural Scrolling inverted wheel direction, flip sign once and retry!
                    if step == 1 && self.autoScroller.tryFlipSignForInitialProbe() {
                        self.statusHint = "正在校准滚轮方向…"
                        continue
                    }
                    unchangedStreak += 1
                    if unchangedStreak == 1 {
                        self.statusHint = "等待微信加载更多历史消息…"
                        try? await Task.sleep(nanoseconds: 650_000_000)
                        if Task.isCancelled || self.autoScrollRunID != myRunID || self.phase != .capturing || !self.isAutoScrolling {
                            return
                        }
                        let retryOutcome = await self.captureSingleFrame(force: false, preferredDirection: .up)
                        if retryOutcome.hash != previousHash {
                            unchangedStreak = 0
                            continue
                        }
                    }
                    if unchangedStreak >= 2 {
                        shouldAutoFinish = true
                        return
                    }
                } else {
                    unchangedStreak = 0
                }
            }

            if self.autoScrollRunID == myRunID {
                shouldAutoFinish = true
            }
        }
    }

    public func stopAutoScroll(reasonHint: String? = nil) {
        autoScrollRunID &+= 1
        autoScrollTask?.cancel()
        autoScrollTask = nil
        autoScroller.stopMonitoringUserIntervention()
        isAutoScrolling = false
        if let reasonHint {
            statusHint = reasonHint
        }
    }

    public func cancelSession() {
        stopInternalTasks()
        phase = .idle
        lockedWindowID = nil
        targetWindowFrame = nil
        statusHint = "已取消"
        onSessionCancelled?()
    }

    /// Finalizes capture immediately (releasing screen capture timer) and returns the stitched chronological draft.
    @discardableResult
    public func finishSession() -> ChatSessionDraft? {
        stopInternalTasks()
        phase = .idle
        lockedWindowID = nil
        targetWindowFrame = nil

        guard stitcher.messageCount > 0 else {
            statusHint = "未捕获到有效聊天消息"
            return nil
        }
        let source: ChatSource = usedAutoScrollInSession ? .ocrAutoScroll : .ocrScroll
        let draft = stitcher.buildDraft(source: source, fallbackTitle: sessionTitle.isEmpty ? "微信聊天" : sessionTitle)
        onSessionFinished?(draft)
        return draft
    }

    // MARK: - Internal Single-Frame Capture

    private func resolveActiveWindow() -> WeChatWindowInfo? {
        if let front = CaptureBoundary.findWeChatChatWindow(requireFrontmost: true) {
            if lockedWindowID == nil {
                lockedWindowID = front.windowID
            }
            targetWindowFrame = front.frame
            return front
        }
        if let anyWin = CaptureBoundary.findWeChatChatWindow(requireFrontmost: false) {
            targetWindowFrame = anyWin.frame
            return anyWin
        }
        return nil
    }

    private func captureSingleFrame(
        force: Bool,
        preferredDirection: TimelineStitcher.ScrollDirection
    ) async -> (hash: String, report: TimelineStitcher.FrameMergeReport?) {
        guard CaptureBoundary.hasScreenCapturePermission(),
              let win = resolveActiveWindow() else {
            return ("", nil)
        }

        // Prevent accidentally mixing a second WeChat window if user switched chat windows mid-capture
        if let locked = lockedWindowID, locked != win.windowID {
            return (lastFrameHash, nil)
        }

        do {
            guard let captured = try await recognizer.captureWindowImage(windowID: win.windowID) else {
                return (lastFrameHash, nil)
            }
            let geo = recognizer.inspectGeometryAndHash(
                cgImage: captured.image,
                windowFrameWidth: captured.windowFrame.width,
                windowTitle: captured.windowTitle
            )
            lastGeometry = (geo.paneLeft, geo.inputFloor)
            targetWindowFrame = captured.windowFrame

            if !force && !geo.frameHash.isEmpty && geo.frameHash == lastFrameHash {
                return (geo.frameHash, nil)
            }

            let titleHint = (captured.windowTitle.isEmpty || captured.windowTitle == "微信" || captured.windowTitle.lowercased() == "wechat")
                ? nil : captured.windowTitle
            let fallbackTitle = sessionTitle.isEmpty ? nil : sessionTitle

            // Run Vision OCR off the MainActor to keep HUD butter-smooth
            let recognizerRef = recognizer
            let recognized = try await Task.detached(priority: .userInitiated) {
                try recognizerRef.recognizeFrame(
                    cgImage: captured.image,
                    paneLeft: geo.paneLeft,
                    inputFloor: geo.inputFloor,
                    frameHash: geo.frameHash,
                    windowTitleHint: titleHint,
                    fallbackSessionTitle: fallbackTitle
                )
            }.value

            guard let recognized else {
                return (geo.frameHash, nil)
            }

            // If user clicked a totally different chat in the sidebar mid-capture, do not contaminate current session!
            if !sessionTitle.isEmpty,
               TextSanitizer.normalizeTitle(sessionTitle).lowercased() != TextSanitizer.normalizeTitle(recognized.title).lowercased()
            {
                statusHint = "检测到已切换至「\(recognized.title)」，已暂停合入以防串会话"
                if isAutoScrolling {
                    stopAutoScroll()
                }
                return (geo.frameHash, nil)
            }

            lastFrameHash = geo.frameHash
            let report = stitcher.ingestFrame(
                title: recognized.title,
                isGroup: recognized.isGroup,
                bubbles: recognized.bubbles,
                preferredGapDirection: preferredDirection
            )

            sessionTitle = stitcher.sessionTitle
            isGroup = stitcher.isGroup
            messageCount = report.totalMessages
            frameCount = stitcher.frameCount
            gapCount = report.gapCount

            let previewDraft = stitcher.buildDraft(source: usedAutoScrollInSession ? .ocrAutoScroll : .ocrScroll)
            latestPreviewLines = previewDraft.messages
                .filter { !$0.isGapMarker }
                .prefix(2)
                .map { "\($0.sender): \(TextSanitizer.singleLine($0.text).prefix(42))" }

            if report.direction == .gapUp || report.direction == .gapDown {
                statusHint = "滚动稍快出现断层，放慢一点可无缝拼接 · 共 \(messageCount) 条"
            } else if !isAutoScrolling {
                statusHint = "捕获中「\(sessionTitle)」· 继续向上翻或点「完成导出」"
            }
            return (geo.frameHash, report)
        } catch {
            return (lastFrameHash, nil)
        }
    }

    private func stopInternalTasks() {
        autoScrollRunID &+= 1
        autoScrollTask?.cancel()
        autoScrollTask = nil
        captureTask?.cancel()
        captureTask = nil
        autoScroller.stopMonitoringUserIntervention()
        isAutoScrolling = false
    }
}
