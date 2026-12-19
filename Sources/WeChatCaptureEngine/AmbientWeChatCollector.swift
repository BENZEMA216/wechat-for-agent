import AppKit
import Combine
import Foundation
import WeChatForAgentCore

/// Passive, zero-interruption ambient WeChat collector (Scheme A):
/// - Runs 0%-CPU notification banner capture whenever Accessibility is granted.
/// - Runs pixel-hash-gated Vision OCR strictly off the main thread ONLY while WeChat is frontmost.
/// - Canonicalizes explicit relative WeChat time dividers at capture time (preserving `nil` for unstamped bubbles).
/// - Shares `ArchiveCoordinator` with `AppState` so excluded/deleted chats can never be resurrected.
@MainActor
public final class AmbientWeChatCollector: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var isWeChatFrontmost: Bool = false
    @Published public private(set) var lastCapturedChat: String? = nil
    @Published public private(set) var lastCapturedAt: Date? = nil
    @Published public private(set) var todayAddedCount: Int = 0
    @Published public private(set) var statusSummary: String = "未启动"
    /// Best-known title of the WeChat chat window currently in front (in-memory only, never persisted).
    /// Updated on WeChat activation, passive OCR recognition and explicit single-frame grabs;
    /// cleared when WeChat resigns frontmost or the system sleeps / locks.
    @Published public private(set) var currentWeChatWindowTitle: String? = nil

    private let recognizer = WeChatFrameRecognizer()
    private let notifSensor = WeChatNotificationSensor()
    private let coordinator: ArchiveCoordinator

    private var settingsProvider: () -> AppSettings
    private var foregroundTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var inFlightOCR = false
    private var lastFrameHashes: [CGWindowID: String] = [:]
    private var stitchersBySlug: [String: TimelineStitcher] = [:]
    private var currentDayKey: String = ""

    public var onArchiveUpdated: (() -> Void)?

    public init(coordinator: ArchiveCoordinator, settingsProvider: @escaping () -> AppSettings) {
        self.coordinator = coordinator
        self.settingsProvider = settingsProvider
        self.currentDayKey = Self.todayKey()

        notifSensor.isEnabled = { [weak self] in
            guard let self else { return false }
            let s = self.settingsProvider()
            return self.isRunning && s.ambientEnabled && s.ambientNotifEnabled
        }
        notifSensor.onMessage = { [weak self] msg in
            self?.handleNotificationMessage(msg)
        }
    }

    deinit {
        foregroundTimer?.invalidate()
        let center = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            center.removeObserver(obs)
        }
    }

    public func start() {
        stop()
        let settings = settingsProvider()
        guard settings.ambientEnabled else {
            isRunning = false
            updateStatusSummary()
            return
        }

        isRunning = true
        installWorkspaceObservers()

        if settings.ambientNotifEnabled {
            notifSensor.start()
        }

        if let front = NSWorkspace.shared.frontmostApplication {
            handleAppActivation(front)
        }
        updateStatusSummary()
    }

    public func stop() {
        isRunning = false
        stopForegroundTimer()
        notifSensor.stop()
        removeWorkspaceObservers()
        isWeChatFrontmost = false
        currentWeChatWindowTitle = nil
        lastFrameHashes.removeAll()
        updateStatusSummary()
    }

    public func applyUpdatedSettings() {
        let s = settingsProvider()
        if !s.ambientEnabled {
            if isRunning { stop() }
            updateStatusSummary()
            return
        }
        if !isRunning {
            start()
            return
        }
        // Only start/stop notification observer when its toggle actually changed — never churn AXObserver on unrelated settings!
        if s.ambientNotifEnabled {
            if !notifSensor.isRunning {
                notifSensor.start()
            }
        } else if notifSensor.isRunning {
            notifSensor.stop()
        }

        if s.ambientOCREnabled && isWeChatFrontmost {
            startForegroundTimerIfNeeded()
        } else {
            stopForegroundTimer()
        }
        updateStatusSummary()
    }

    /// Drops cached in-memory stitcher & pixel hash for a chat when user deletes or excludes it.
    public func forgetSession(title: String) {
        let slug = TextSanitizer.safeFileSlug(for: title).lowercased()
        stitchersBySlug.removeValue(forKey: slug)
        lastFrameHashes.removeAll()
    }

    // MARK: - Workspace Lifecycle (Zero CPU Outside WeChat)

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let center = NSWorkspace.shared.notificationCenter

        workspaceObservers.append(
            center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                Task { @MainActor in
                    self?.handleAppActivation(app)
                }
            }
        )

        for interruptName in [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            workspaceObservers.append(
                center.addObserver(forName: interruptName, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.handleSystemInterrupt()
                    }
                }
            )
        }
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            center.removeObserver(obs)
        }
        workspaceObservers.removeAll()
    }

    private func handleAppActivation(_ app: NSRunningApplication) {
        let active = (app.bundleIdentifier == CaptureBoundary.chatBundleID)
        isWeChatFrontmost = active
        if active {
            refreshCurrentWeChatWindowTitle()
        } else {
            currentWeChatWindowTitle = nil
        }
        if active && isRunning && settingsProvider().ambientOCREnabled {
            startForegroundTimerIfNeeded()
            triggerPassiveOCRScan()
        } else {
            stopForegroundTimer()
        }
        updateStatusSummary()
    }

    private func handleSystemInterrupt() {
        stopForegroundTimer()
        lastFrameHashes.removeAll()
        isWeChatFrontmost = false
        currentWeChatWindowTitle = nil
        updateStatusSummary()
    }

    // MARK: - Current Window Title (Cheap, CGWindowList Only)

    /// Re-reads the frontmost WeChat chat window title via `CGWindowListCopyWindowInfo` (no pixels, no OCR).
    /// Clears `currentWeChatWindowTitle` when WeChat is not frontmost. Safe to call from a UI tracking timer.
    public func refreshCurrentWeChatWindowTitle() {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == CaptureBoundary.chatBundleID else {
            if currentWeChatWindowTitle != nil { currentWeChatWindowTitle = nil }
            return
        }
        guard let win = CaptureBoundary.findWeChatChatWindow(requireFrontmost: true) else { return }
        if let title = Self.meaningfulTitle(win.title), title != currentWeChatWindowTitle {
            currentWeChatWindowTitle = title
        }
    }

    nonisolated private static func meaningfulTitle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if trimmed == "微信" || trimmed.lowercased() == "wechat" { return nil }
        return trimmed
    }

    // MARK: - Explicit Single-Frame Grab (User Click / ⌥⇧C)

    /// Captures ONE fresh frame of the active WeChat chat window on explicit user request.
    /// - Bypasses the passive pixel-hash skip so a click ALWAYS yields freshly recognized text.
    /// - Runs geometry + Vision OCR off the main thread.
    /// - Persists via `ArchiveCoordinator.persistAmbient` only when `allowsAmbientCapture(forTitle:)` permits;
    ///   otherwise the recognized messages are still returned in memory (copy without archive writes).
    /// - Returns: the chat title, the session's stitched chronological messages (including this frame),
    ///   and the number of messages newly added to the archive (or to the in-memory timeline when not archived).
    ///   `nil` when Screen Recording is denied, the session is locked, or no chat window / bubbles were found.
    @MainActor
    public func captureCurrentWindowOnce() async -> (title: String, messages: [ChatMessage], newlyAdded: Int)? {
        guard CaptureBoundary.hasScreenCapturePermission(), CaptureBoundary.sessionAvailable() else { return nil }
        guard let win = CaptureBoundary.findWeChatChatWindow(requireFrontmost: true)
            ?? CaptureBoundary.findWeChatChatWindow(requireFrontmost: false) else {
            return nil
        }

        let windowID = win.windowID
        let recognizerRef = recognizer
        let frame: RecognizedChatFrame?
        do {
            guard let captured = try await recognizerRef.captureWindowImage(windowID: windowID) else { return nil }
            frame = try await Task.detached(priority: .userInitiated) { () throws -> RecognizedChatFrame? in
                let geo = recognizerRef.inspectGeometryAndHash(
                    cgImage: captured.image,
                    windowFrameWidth: captured.windowFrame.width,
                    windowTitle: captured.windowTitle
                )
                let titleHint = Self.meaningfulTitle(captured.windowTitle)
                return try recognizerRef.recognizeFrame(
                    cgImage: captured.image,
                    paneLeft: geo.paneLeft,
                    inputFloor: geo.inputFloor,
                    frameHash: geo.frameHash,
                    windowTitleHint: titleHint,
                    fallbackSessionTitle: nil
                )
            }.value
        } catch {
            return nil
        }
        guard let frame, !frame.bubbles.isEmpty else { return nil }
        lastFrameHashes[windowID] = frame.frameHash

        let captureTime = Date()
        let canonicalBubbles = frame.bubbles.map { bubble -> CapturedBubble in
            var copy = bubble
            copy.timeLabel = MarkdownExporter.resolveCanonicalTimeLabel(bubble.timeLabel, referenceDate: captureTime)
            return copy
        }

        let stitcher = sessionStitcher(forTitle: frame.title)
        let report = stitcher.ingestFrame(
            title: frame.title,
            isGroup: frame.isGroup,
            bubbles: canonicalBubbles,
            preferredGapDirection: .down
        )
        let draft = stitcher.buildDraft(source: .ambientOCR, fallbackTitle: frame.title)
        guard !draft.messages.isEmpty else { return nil }
        currentWeChatWindowTitle = Self.meaningfulTitle(frame.title) ?? currentWeChatWindowTitle

        var added = report.addedCount
        let settings = settingsProvider()
        if settings.allowsAmbientCapture(forTitle: frame.title) {
            let coord = coordinator
            let expectedEpoch = await coord.currentEpoch(forTitle: draft.title)
            if let result = await coord.persistAmbient(draft: draft, expectedEpoch: expectedEpoch, settings: settings) {
                added = result.addedCount
                rollDayIfNeeded()
                if result.addedCount > 0 {
                    todayAddedCount += result.addedCount
                }
                lastCapturedChat = result.summary.title
                lastCapturedAt = Date()
                updateStatusSummary()
                onArchiveUpdated?()
            }
        } else {
            lastCapturedChat = frame.title
            lastCapturedAt = Date()
        }

        return (title: frame.title, messages: draft.messages, newlyAdded: added)
    }

    private func sessionStitcher(forTitle title: String) -> TimelineStitcher {
        let slug = TextSanitizer.safeFileSlug(for: title).lowercased()
        if let existing = stitchersBySlug[slug] {
            return existing
        }
        if stitchersBySlug.count >= 40 {
            stitchersBySlug.removeAll(keepingCapacity: true)
        }
        let created = TimelineStitcher()
        stitchersBySlug[slug] = created
        return created
    }

    private func rollDayIfNeeded() {
        let dayKey = Self.todayKey()
        if dayKey != currentDayKey {
            currentDayKey = dayKey
            todayAddedCount = 0
        }
    }

    private func startForegroundTimerIfNeeded() {
        guard foregroundTimer == nil else { return }
        foregroundTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.triggerPassiveOCRScan()
            }
        }
    }

    private func stopForegroundTimer() {
        foregroundTimer?.invalidate()
        foregroundTimer = nil
    }

    // MARK: - Passive Foreground OCR Pass (100% Off-Main-Thread Image Processing)

    private func triggerPassiveOCRScan() {
        let settings = settingsProvider()
        guard isRunning, settings.ambientEnabled, settings.ambientOCREnabled else { return }
        guard !inFlightOCR, CaptureBoundary.hasScreenCapturePermission(), CaptureBoundary.sessionAvailable() else {
            updateStatusSummary()
            return
        }
        guard let win = CaptureBoundary.findWeChatChatWindow(requireFrontmost: true) else {
            return
        }

        inFlightOCR = true
        let windowID = win.windowID
        let prevHash = lastFrameHashes[windowID] ?? ""
        let recognizerRef = recognizer

        Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    self.inFlightOCR = false
                }
            }

            do {
                guard let captured = try await recognizerRef.captureWindowImage(windowID: windowID) else { return }

                // Run BOTH pixel-hash geometry check AND Apple Vision OCR completely off the Main Thread!
                let processed: (hash: String, frame: RecognizedChatFrame?)? = try await Task.detached(priority: .utility) {
                    let geo = recognizerRef.inspectGeometryAndHash(
                        cgImage: captured.image,
                        windowFrameWidth: captured.windowFrame.width,
                        windowTitle: captured.windowTitle
                    )
                    if !geo.frameHash.isEmpty && geo.frameHash == prevHash {
                        return nil
                    }
                    let titleHint = (captured.windowTitle.isEmpty || captured.windowTitle == "微信" || captured.windowTitle.lowercased() == "wechat")
                        ? nil : captured.windowTitle
                    let frame = try recognizerRef.recognizeFrame(
                        cgImage: captured.image,
                        paneLeft: geo.paneLeft,
                        inputFloor: geo.inputFloor,
                        frameHash: geo.frameHash,
                        windowTitleHint: titleHint,
                        fallbackSessionTitle: nil
                    )
                    return (geo.frameHash, frame)
                }.value

                guard let processed else { return }

                await MainActor.run {
                    // Re-check paused/enabled state after async OCR completes
                    let liveSettings = self.settingsProvider()
                    guard self.isRunning, liveSettings.ambientEnabled, liveSettings.ambientOCREnabled else { return }
                    self.lastFrameHashes[windowID] = processed.hash
                    guard let frame = processed.frame else { return }
                    self.ingestRecognizedOCRFrame(frame, settings: liveSettings)
                }
            } catch {
                // Transient window/capture error; skip cleanly until next tick
            }
        }
    }

    private func ingestRecognizedOCRFrame(_ frame: RecognizedChatFrame, settings: AppSettings) {
        if isWeChatFrontmost, let title = Self.meaningfulTitle(frame.title), title != currentWeChatWindowTitle {
            currentWeChatWindowTitle = title
        }
        guard settings.allowsAmbientCapture(forTitle: frame.title) else { return }

        // Resolve relative WeChat time dividers ("昨天 14:20", "下午 3:20") at capture time BEFORE stitching
        // so midnight rollover never shifts earlier bubbles forward, while leaving unstamped bubbles `nil`.
        let captureTime = Date()
        let canonicalBubbles = frame.bubbles.map { bubble -> CapturedBubble in
            var copy = bubble
            copy.timeLabel = MarkdownExporter.resolveCanonicalTimeLabel(bubble.timeLabel, referenceDate: captureTime)
            return copy
        }

        let stitcher = sessionStitcher(forTitle: frame.title)

        let report = stitcher.ingestFrame(
            title: frame.title,
            isGroup: frame.isGroup,
            bubbles: canonicalBubbles,
            preferredGapDirection: .down
        )
        guard report.addedCount > 0 || report.upgradedCount > 0 else { return }

        let draft = stitcher.buildDraft(source: .ambientOCR, fallbackTitle: frame.title)
        persistDraft(draft, settings: settings)
    }

    // MARK: - Passive Notification Banner Ingestion

    private func handleNotificationMessage(_ msg: NotificationCapturedMessage) {
        let settings = settingsProvider()
        guard isRunning, settings.allowsAmbientCapture(forTitle: msg.sessionTitle) else { return }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let timeLabel = df.string(from: msg.timestamp)

        let chatMsg = ChatMessage(
            id: "notif_\(msg.dedupKey)",
            sender: msg.sender,
            side: .peer,
            text: msg.text,
            timestampMs: Int64(msg.timestamp.timeIntervalSince1970 * 1000.0),
            timeLabel: timeLabel,
            sharedURL: TextSanitizer.extractFirstURL(from: msg.text)
        )
        let draft = ChatSessionDraft(
            title: msg.sessionTitle,
            isGroup: msg.isGroup,
            source: .ambientNotif,
            messages: [chatMsg],
            exportedAt: msg.timestamp
        )

        persistDraft(draft, settings: settings)
    }

    // MARK: - Serialized Epoch-Guarded Persistence

    private func persistDraft(_ draft: ChatSessionDraft, settings: AppSettings) {
        let coord = coordinator
        Task { [weak self] in
            let expectedEpoch = await coord.currentEpoch(forTitle: draft.title)
            guard let result = await coord.persistAmbient(
                draft: draft,
                expectedEpoch: expectedEpoch,
                settings: settings
            ) else {
                return
            }

            await MainActor.run {
                guard let self else { return }
                self.rollDayIfNeeded()
                if result.addedCount > 0 {
                    self.todayAddedCount += result.addedCount
                    self.lastCapturedChat = result.summary.title
                    self.lastCapturedAt = Date()
                    self.updateStatusSummary()
                    self.onArchiveUpdated?()
                }
            }
        }
    }

    private func updateStatusSummary() {
        let s = settingsProvider()
        if !s.ambientEnabled || !isRunning {
            statusSummary = "已暂停无感收录"
            return
        }
        let hasScreen = CaptureBoundary.hasScreenCapturePermission()
        let hasAX = CaptureBoundary.hasAccessibilityPermission()
        if !hasScreen && !hasAX {
            statusSummary = "请开启「屏幕录制」权限以启用自动收录"
            return
        }
        if isWeChatFrontmost && hasScreen && s.ambientOCREnabled {
            statusSummary = "正在无感收录当前微信浏览…"
        } else if hasAX && s.ambientNotifEnabled {
            statusSummary = "后台无感待命中（浏览 + 通知自动攒）"
        } else {
            statusSummary = "已开启微信浏览自动收录（开辅助功能可同步攒通知）"
        }
    }

    private static func todayKey() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }
}
