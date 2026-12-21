import AppKit
@preconcurrency import ApplicationServices
import Combine
import CoreGraphics
import Foundation
import WeChatForAgentCore

public struct GrabBackfillProgress: Equatable, Sendable {
    public let capturedCount: Int
    public let targetShortLabel: String
    public let stepIndex: Int
    public let statusText: String?

    public init(capturedCount: Int, targetShortLabel: String, stepIndex: Int, statusText: String? = nil) {
        self.capturedCount = capturedCount
        self.targetShortLabel = targetShortLabel
        self.stepIndex = stepIndex
        self.statusText = statusText
    }
}

public enum GrabBackfillStopReason: Equatable, Sendable {
    case targetSatisfied
    case reachedTop
    case reachedStepLimit
    case userIntervened
    case missingAccessibility
    case windowLost
    case cancelled
}

public struct GrabBackfillResult: Sendable {
    public let title: String
    public let isGroup: Bool
    public let messages: [ChatMessage]
    public let stopReason: GrabBackfillStopReason
    public let scrolledSteps: Int
    public let usedFallbackTitle: Bool
    public let skippedMediaCount: Int
    public let capturedImageCount: Int
    public let enrichedLinkCount: Int
    public let upgradedOriginalImageCount: Int

    public init(
        title: String,
        isGroup: Bool,
        messages: [ChatMessage],
        stopReason: GrabBackfillStopReason,
        scrolledSteps: Int,
        usedFallbackTitle: Bool = false,
        skippedMediaCount: Int = 0,
        capturedImageCount: Int = 0,
        enrichedLinkCount: Int = 0,
        upgradedOriginalImageCount: Int = 0
    ) {
        self.title = title
        self.isGroup = isGroup
        self.messages = messages
        self.stopReason = stopReason
        self.scrolledSteps = scrolledSteps
        self.usedFallbackTitle = usedFallbackTitle
        self.skippedMediaCount = skippedMediaCount
        self.capturedImageCount = capturedImageCount
        self.enrichedLinkCount = enrichedLinkCount
        self.upgradedOriginalImageCount = upgradedOriginalImageCount
    }
}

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
    private let autoScroller = AutoScroller()
    private let richMediaEnricher = RichMediaEnricher()
    private let coordinator: ArchiveCoordinator
    private var isBackfilling = false

    private final class LifecycleBag: @unchecked Sendable {
        var foregroundTimer: Timer?
        var workspaceObservers: [NSObjectProtocol] = []

        func tearDownAll() {
            if Thread.isMainThread {
                performTearDownOnMain()
            } else {
                DispatchQueue.main.async {
                    self.performTearDownOnMain()
                }
            }
        }

        private func performTearDownOnMain() {
            foregroundTimer?.invalidate()
            foregroundTimer = nil
            let observers = workspaceObservers
            workspaceObservers.removeAll()
            let center = NSWorkspace.shared.notificationCenter
            for obs in observers {
                center.removeObserver(obs)
            }
        }
    }

    private var settingsProvider: () -> AppSettings
    private let lifecycleBag = LifecycleBag()
    private var inFlightOCR = false
    private var lastFrameHashes: [CGWindowID: String] = [:]
    private var stitchersBySlug: [String: TimelineStitcher] = [:]
    private var forgetGenerationsBySlug: [String: UInt64] = [:]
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
        lifecycleBag.tearDownAll()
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

    /// Drops cached in-memory stitcher & pixel hash for a chat when user deletes or excludes it,
    /// and bumps its forget-generation so any in-flight async OCR/backfill cannot resurrect it.
    public func forgetSession(title: String) {
        let slug = TextSanitizer.safeFileSlug(for: title).lowercased()
        forgetGenerationsBySlug[slug, default: 0] &+= 1
        stitchersBySlug.removeValue(forKey: slug)
        lastFrameHashes.removeAll()
    }

    // MARK: - Workspace Lifecycle (Zero CPU Outside WeChat)

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let center = NSWorkspace.shared.notificationCenter

        lifecycleBag.workspaceObservers.append(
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
            lifecycleBag.workspaceObservers.append(
                center.addObserver(forName: interruptName, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.handleSystemInterrupt()
                    }
                }
            )
        }

        // Resume foreground OCR after sleep/wake or lock/unlock even when WeChat stayed frontmost
        // (macOS does not re-emit didActivateApplicationNotification in that case).
        for resumeName in [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            lifecycleBag.workspaceObservers.append(
                center.addObserver(forName: resumeName, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.handleSystemResume()
                    }
                }
            )
        }
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for obs in lifecycleBag.workspaceObservers {
            center.removeObserver(obs)
        }
        lifecycleBag.workspaceObservers.removeAll()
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

    private func handleSystemResume() {
        guard isRunning else { return }
        guard CaptureBoundary.sessionAvailable() else {
            updateStatusSummary()
            return
        }
        if let front = NSWorkspace.shared.frontmostApplication {
            handleAppActivation(front)
        } else {
            updateStatusSummary()
        }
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
        if trimmed == "微信" || trimmed.lowercased() == "wechat" || trimmed == "当前微信会话" { return nil }
        return trimmed
    }

    public func cancelActiveBackfill() {
        autoScroller.cancel()
    }

    /// Evaluates whether the combined messages already satisfy the requested `CopyMessageScope`
    /// without needing additional upward scrolling.
    nonisolated public static func isScopeSatisfied(
        scope: CopyMessageScope,
        messages: [ChatMessage],
        referenceDate: Date = Date()
    ) -> Bool {
        let nonGap = messages.filter { !$0.isGapMarker }
        switch scope {
        case .last30:
            return nonGap.count >= 30
        case .last50:
            return nonGap.count >= 50
        case .last100:
            return nonGap.count >= 100
        case .today:
            let startOfDay = Calendar.current.startOfDay(for: referenceDate)
            let startOfDayMs = Int64(startOfDay.timeIntervalSince1970 * 1000.0)
            let todayPrefix = dayPrefixString(referenceDate)
            // Satisfied once we have crossed past midnight into a strictly earlier day.
            return nonGap.contains { msg in
                if let ts = msg.timestampMs, ts < startOfDayMs {
                    return true
                }
                if let t = msg.timeLabel {
                    if t.hasPrefix("昨天") || t.hasPrefix("前天") { return true }
                    if let day = extractISODayPrefix(t), day < todayPrefix {
                        return true
                    }
                }
                return false
            }
        case .last7Days:
            let cutoffDate = Calendar.current.date(byAdding: .day, value: -7, to: referenceDate)
                ?? referenceDate.addingTimeInterval(-7.0 * 86_400.0)
            let cutoffMs = Int64(cutoffDate.timeIntervalSince1970 * 1000.0)
            let cutoffPrefix = dayPrefixString(cutoffDate)
            // Satisfied once we observe a message strictly older than 7 days ago.
            return nonGap.contains { msg in
                if let ts = msg.timestampMs, ts < cutoffMs {
                    return true
                }
                if let t = msg.timeLabel, let day = extractISODayPrefix(t), day < cutoffPrefix {
                    return true
                }
                return false
            }
        case .all:
            return false
        }
    }

    nonisolated private static func dayPrefixString(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    nonisolated private static func extractISODayPrefix(_ timeLabel: String) -> String? {
        guard timeLabel.count >= 10 else { return nil }
        let prefix = String(timeLabel.prefix(10))
        guard prefix.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return prefix
    }

    /// Determines whether upward backfill can stop cleanly for `scope`.
    /// - Always returns `true` once the freshly scrolled timeline itself satisfies `scope`.
    /// - Only allows archived `storedMessages` to satisfy `scope` AFTER the freshly scrolled timeline
    ///   has genuinely overlapped/connected with `storedMessages` (preventing older archived history
    ///   from short-circuiting step 0 and leaving an uncaptured gap between archive and current screen!).
    nonisolated public static func isBackfillSatisfied(
        scope: CopyMessageScope,
        freshMessages: [ChatMessage],
        storedMessages: [ChatMessage],
        referenceDate: Date = Date()
    ) -> Bool {
        if isScopeSatisfied(scope: scope, messages: freshMessages, referenceDate: referenceDate) {
            return true
        }
        guard !storedMessages.isEmpty,
              freshConnectsToStored(fresh: freshMessages, stored: storedMessages) else {
            return false
        }
        let combined = mergeUniqueCountMessages(stored: storedMessages, captured: freshMessages)
        return isScopeSatisfied(scope: scope, messages: combined, referenceDate: referenceDate)
    }

    nonisolated private static func freshConnectsToStored(
        fresh: [ChatMessage],
        stored: [ChatMessage]
    ) -> Bool {
        let freshClean = fresh.filter { !$0.isGapMarker }
        let storedClean = stored.filter { !$0.isGapMarker }
        guard !freshClean.isEmpty, !storedClean.isEmpty else { return false }

        let storedNorms = storedClean.map { ($0.side, TextSanitizer.normalizeForDedup($0.text)) }
        let freshNorms = freshClean.map { ($0.side, TextSanitizer.normalizeForDedup($0.text)) }

        // Check whether a prefix/suffix overlap or strong anchor connects the fresh scroll timeline to stored history.
        let headWindow = min(freshNorms.count, 8)
        for i in 0..<headWindow {
            let (side, norm) = freshNorms[i]
            if norm.count >= 8, storedNorms.contains(where: { $0.0 == side && $0.1 == norm }) {
                return true
            }
            if i + 1 < headWindow {
                let next = freshNorms[i + 1]
                for j in 0..<(storedNorms.count - 1) {
                    if storedNorms[j] == freshNorms[i] && storedNorms[j + 1] == next {
                        return true
                    }
                }
            }
        }
        return false
    }

    nonisolated static func mergeUniqueCountMessages(
        stored: [ChatMessage],
        captured: [ChatMessage]
    ) -> [ChatMessage] {
        let storedClean = stored.filter { !$0.isGapMarker }
        let capturedClean = captured.filter { !$0.isGapMarker }
        guard !storedClean.isEmpty else { return capturedClean }
        guard !capturedClean.isEmpty else { return storedClean }

        func key(_ m: ChatMessage) -> String {
            "\(m.side.rawValue)|\(TextSanitizer.normalizeForDedup(m.text))"
        }
        // Track remaining multiplicity of keys already in `stored` so genuine repeated messages
        // inside `captured` (e.g. "收到" twice in a row) are NOT collapsed to 1!
        var storedIDs = Set(storedClean.map(\.id))
        var storedKeyBudget: [String: Int] = [:]
        for m in storedClean {
            storedKeyBudget[key(m), default: 0] += 1
        }
        var combined = storedClean
        for msg in capturedClean {
            if storedIDs.contains(msg.id) { continue }
            let k = key(msg)
            if let remaining = storedKeyBudget[k], remaining > 0 {
                storedKeyBudget[k] = remaining - 1
                continue
            }
            storedIDs.insert(msg.id)
            combined.append(msg)
        }
        return combined
    }

    /// Captures the active WeChat chat and — if the currently visible screen + stored history do not yet
    /// satisfy `scope` (e.g. 50 msgs / today / last 7 days) — automatically scrolls upward inside the
    /// WeChat chat canvas to backfill until satisfied, reaching top, or user intervention/cancel.
    @MainActor
    public func captureCurrentSessionToScope(
        scope: CopyMessageScope,
        existingStoredMessages: [ChatMessage] = [],
        storedMessagesProvider: (@Sendable (String) async -> [ChatMessage])? = nil,
        setClipboardSuppressed: ((Bool) -> Void)? = nil,
        markSelfClipboardWrite: ((Int) -> Void)? = nil,
        onProgress: ((GrabBackfillProgress) -> Void)? = nil
    ) async -> GrabBackfillResult? {
        guard !isBackfilling else { return nil }
        guard CaptureBoundary.hasScreenCapturePermission(), CaptureBoundary.sessionAvailable() else { return nil }
        guard let initialWin = CaptureBoundary.findWeChatChatWindow(requireFrontmost: true)
            ?? CaptureBoundary.findWeChatChatWindow(requireFrontmost: false) else {
            return nil
        }

        isBackfilling = true
        autoScroller.resetForSession()
        richMediaEnricher.resetForSession()
        stopForegroundTimer()
        let startForgetGenerations = forgetGenerationsBySlug
        let initialSettings = settingsProvider()
        let planAMediaRoot: URL? = initialSettings.captureImagesInOCR ? initialSettings.exportDirectoryURL : nil
        let enrichAttachmentsRoot = initialSettings.exportDirectoryURL
        let allowPlanB = initialSettings.enrichLinksAndOriginalMedia
        defer {
            autoScroller.stopMonitoringUserIntervention()
            autoScroller.restoreOriginalCursorIfNeeded()
            isBackfilling = false
            let live = settingsProvider()
            if isRunning && live.ambientEnabled && live.ambientOCREnabled && isWeChatFrontmost {
                startForegroundTimerIfNeeded()
            }
        }

        let windowID = initialWin.windowID
        let ownerPID = initialWin.ownerPID
        let recognizerRef = recognizer

        func captureOneFrame(fallbackTitle: String?) async -> (frame: RecognizedChatFrame, geo: (paneLeft: Double, paneRight: Double, headerBottom: Double, inputFloor: Double, frameHash: String, headerHash: String), winFrame: CGRect)? {
            guard CaptureBoundary.sessionAvailable() else { return nil }
            guard let captured = try? await recognizerRef.captureWindowImage(windowID: windowID) else { return nil }
            let result = try? await Task.detached(priority: .userInitiated) { () throws -> (RecognizedChatFrame, Double, Double, Double, Double, String, String)? in
                let geo = recognizerRef.inspectGeometryAndHash(
                    cgImage: captured.image,
                    windowFrameWidth: captured.windowFrame.width,
                    windowFrameHeight: captured.windowFrame.height,
                    windowTitle: captured.windowTitle
                )
                let headerHash = recognizerRef.computeHeaderHash(
                    cgImage: captured.image,
                    paneLeft: geo.paneLeft,
                    paneRight: geo.paneRight,
                    headerBottom: geo.headerBottom
                )
                let titleHint = Self.meaningfulTitle(captured.windowTitle)
                guard let frame = try recognizerRef.recognizeFrame(
                    cgImage: captured.image,
                    paneLeft: geo.paneLeft,
                    paneRight: geo.paneRight,
                    headerBottom: geo.headerBottom,
                    inputFloor: geo.inputFloor,
                    frameHash: geo.frameHash,
                    windowTitleHint: titleHint,
                    fallbackSessionTitle: fallbackTitle,
                    windowFrameSize: captured.windowFrame.size,
                    captureMediaRoot: planAMediaRoot
                ) else {
                    return nil
                }
                return (frame, geo.paneLeft, geo.paneRight, geo.headerBottom, geo.inputFloor, geo.frameHash, headerHash)
            }.value
            guard let result else { return nil }
            return (result.0, (result.1, result.2, result.3, result.4, result.5, result.6), captured.windowFrame)
        }

        guard let first = await captureOneFrame(fallbackTitle: "当前微信会话"), !first.frame.bubbles.isEmpty else {
            return nil
        }

        let initialOCRUsedFallback = first.frame.usedFallbackTitle
        var usedFallbackTitle = first.frame.usedFallbackTitle
        var targetTitle = first.frame.title
        var isGroup = first.frame.isGroup

        // Recover pure-emoji / symbol-only contact titles via a bounded AX lookup in the header title strip
        // when Vision OCR couldn't read the header text, keeping the graceful `"当前微信会话"` fallback if unavailable.
        if usedFallbackTitle && CaptureBoundary.hasAccessibilityPermission() {
            let winFrame = first.winFrame
            let pLeft = first.geo.paneLeft
            let pRight = first.geo.paneRight
            let hBottom = first.geo.headerBottom
            let axTitle = await Task.detached(priority: .userInitiated) {
                Self.findAXHeaderTitle(
                    ownerPID: ownerPID,
                    windowFrame: winFrame,
                    paneLeft: pLeft,
                    paneRight: pRight,
                    headerBottom: hBottom
                )
            }.value
            if let axTitle {
                let display = TextSanitizer.displayTitle(axTitle)
                if !display.isEmpty {
                    targetTitle = display
                    usedFallbackTitle = false
                    if let count = Self.extractGroupMemberCount(from: axTitle), count >= 2 {
                        isGroup = true
                    }
                }
            }
        }

        let targetSlug = TextSanitizer.safeFileSlug(for: targetTitle).lowercased()
        let initialHeaderHash = first.geo.headerHash
        // Snapshot the ArchiveCoordinator epoch BEFORE multi-second upward backfill begins so a concurrent
        // delete/exclude during backfill cannot be resurrected when persistAmbient runs at the end!
        let initialEpoch = await coordinator.currentEpoch(forTitle: targetTitle)
        lastFrameHashes[windowID] = first.geo.frameHash
        if !usedFallbackTitle {
            currentWeChatWindowTitle = Self.meaningfulTitle(targetTitle) ?? currentWeChatWindowTitle
        }

        // Resolve stored history ONLY for real named chats; ephemeral fallback captures (e.g. pure-emoji
        // contacts whose header OCR is empty) must NEVER merge with another untitled contact's archive!
        let resolvedStoredMessages: [ChatMessage]
        if usedFallbackTitle {
            resolvedStoredMessages = []
        } else if let storedMessagesProvider {
            resolvedStoredMessages = await storedMessagesProvider(targetTitle)
        } else {
            resolvedStoredMessages = existingStoredMessages
        }

        // Always start backfill with a fresh TimelineStitcher so stale passive-OCR state from an earlier
        // scroll position can NEVER create a disjoint gap and scramble chronological order.
        let stitcher = TimelineStitcher()
        let firstCaptureTime = Date()
        var firstBubbles = first.frame.bubbles.map { bubble -> CapturedBubble in
            var copy = bubble
            copy.timeLabel = MarkdownExporter.resolveCanonicalTimeLabel(bubble.timeLabel, referenceDate: firstCaptureTime)
            return copy
        }
        var totalEnrichedLinks = 0
        var totalUpgradedOrigImages = 0
        var sessionCreatedCropPaths = first.frame.newlyCreatedMediaPaths
        if allowPlanB {
            let enriched = await richMediaEnricher.enrichFrameBubbles(
                firstBubbles,
                windowID: windowID,
                windowFrame: first.winFrame,
                ownerPID: ownerPID,
                attachmentsRoot: enrichAttachmentsRoot,
                autoScroller: autoScroller,
                recognizer: recognizer,
                sessionCreatedCropPaths: sessionCreatedCropPaths,
                stitchedMediaPaths: [],
                setClipboardSuppressed: setClipboardSuppressed,
                markSelfClipboardWrite: markSelfClipboardWrite,
                onStatusLabel: { label in
                    onProgress?(GrabBackfillProgress(capturedCount: firstBubbles.count, targetShortLabel: scope.shortLabel, stepIndex: 0, statusText: label))
                }
            )
            firstBubbles = enriched.bubbles
            totalEnrichedLinks += enriched.enrichedLinkCount
            totalUpgradedOrigImages += enriched.upgradedOriginalImageCount
        }
        _ = stitcher.ingestFrame(
            title: targetTitle,
            isGroup: isGroup,
            bubbles: firstBubbles,
            preferredGapDirection: .down
        )

        var currentDraft = stitcher.buildDraft(source: .ambientOCR, fallbackTitle: targetTitle)
        var progressCount = Self.freshConnectsToStored(fresh: currentDraft.messages, stored: resolvedStoredMessages)
            ? Self.mergeUniqueCountMessages(stored: resolvedStoredMessages, captured: currentDraft.messages).count
            : currentDraft.nonGapMessageCount
        onProgress?(GrabBackfillProgress(capturedCount: progressCount, targetShortLabel: scope.shortLabel, stepIndex: 0))

        var stopReason: GrabBackfillStopReason = autoScroller.isCancelled
            ? .cancelled
            : (autoScroller.didUserIntervene ? .userIntervened : .targetSatisfied)
        var scrolledSteps = 0
        var totalSkippedMedia = first.frame.skippedMediaCount

        if stopReason == .targetSatisfied
            && !Self.isBackfillSatisfied(scope: scope, freshMessages: currentDraft.messages, storedMessages: resolvedStoredMessages)
        {
            if autoScroller.isCancelled {
                stopReason = .cancelled
            } else if !CaptureBoundary.hasAccessibilityPermission() {
                stopReason = .missingAccessibility
            } else {
                let maxSteps: Int
                switch scope {
                case .last30: maxSteps = 22
                case .last50: maxSteps = 34
                case .last100: maxSteps = 56
                case .today: maxSteps = 45
                case .last7Days: maxSteps = 60
                case .all: maxSteps = 70
                }

                var lastHash = first.geo.frameHash
                var lastGeo = first.geo
                var lastWinFrame = first.winFrame
                var unchangedStreak = 0
                stopReason = .reachedStepLimit

                for step in 1...maxSteps {
                    if autoScroller.isCancelled {
                        stopReason = .cancelled
                        break
                    }
                    if autoScroller.didUserIntervene {
                        stopReason = .userIntervened
                        break
                    }
                    guard CaptureBoundary.findWeChatChatWindow(requireFrontmost: true)?.windowID == windowID else {
                        stopReason = .windowLost
                        break
                    }

                    let stepCtx = AutoScroller.StepContext(
                        windowFrame: lastWinFrame,
                        paneLeft: lastGeo.paneLeft,
                        paneRight: lastGeo.paneRight,
                        inputFloor: lastGeo.inputFloor
                    )
                    let ok = await autoScroller.performScrollStep(context: stepCtx)
                    if !ok {
                        stopReason = autoScroller.isCancelled ? .cancelled : (autoScroller.didUserIntervene ? .userIntervened : .missingAccessibility)
                        break
                    }
                    scrolledSteps = step

                    // Wait briefly for WeChat Qt viewport to finish scrolling & repainting.
                    try? await Task.sleep(nanoseconds: 210_000_000)

                    if autoScroller.isCancelled {
                        stopReason = .cancelled
                        break
                    }
                    if autoScroller.didUserIntervene {
                        stopReason = .userIntervened
                        break
                    }

                    guard let next = await captureOneFrame(fallbackTitle: targetTitle) else {
                        stopReason = .windowLost
                        break
                    }
                    lastWinFrame = next.winFrame
                    lastGeo = next.geo

                    // Guard against user switching chats mid-scroll (both by title slug and by header-crop hash
                    // for pure-emoji contacts where OCR returns no header text).
                    let nextSlug = TextSanitizer.safeFileSlug(for: next.frame.title).lowercased()
                    if (!nextSlug.isEmpty && nextSlug != targetSlug)
                        || (next.frame.usedFallbackTitle && !initialHeaderHash.isEmpty && !next.geo.headerHash.isEmpty && next.geo.headerHash != initialHeaderHash)
                        || (initialOCRUsedFallback != next.frame.usedFallbackTitle)
                    {
                        stopReason = .windowLost
                        break
                    }

                    if !next.geo.frameHash.isEmpty && next.geo.frameHash == lastHash {
                        if autoScroller.tryFlipSignForInitialProbe() {
                            continue
                        }
                        unchangedStreak += 1
                        if unchangedStreak >= 2 {
                            stopReason = .reachedTop
                            break
                        }
                        continue
                    }

                    unchangedStreak = 0
                    lastHash = next.geo.frameHash
                    lastFrameHashes[windowID] = lastHash
                    totalSkippedMedia = max(totalSkippedMedia, next.frame.skippedMediaCount)

                    let stepTime = Date()
                    sessionCreatedCropPaths.formUnion(next.frame.newlyCreatedMediaPaths)
                    var canonical = next.frame.bubbles.map { bubble -> CapturedBubble in
                        var copy = bubble
                        copy.timeLabel = MarkdownExporter.resolveCanonicalTimeLabel(bubble.timeLabel, referenceDate: stepTime)
                        return copy
                    }
                    if allowPlanB {
                        let stitchedPaths = Set(currentDraft.messages.compactMap { msg -> String? in
                            guard msg.text.hasPrefix("[图片] @") else { return nil }
                            let raw = String(msg.text.dropFirst("[图片] @".count))
                            return (raw as NSString).expandingTildeInPath
                        })
                        let enriched = await richMediaEnricher.enrichFrameBubbles(
                            canonical,
                            windowID: windowID,
                            windowFrame: next.winFrame,
                            ownerPID: ownerPID,
                            attachmentsRoot: enrichAttachmentsRoot,
                            autoScroller: autoScroller,
                            recognizer: recognizer,
                            sessionCreatedCropPaths: sessionCreatedCropPaths,
                            stitchedMediaPaths: stitchedPaths,
                            setClipboardSuppressed: setClipboardSuppressed,
                            markSelfClipboardWrite: markSelfClipboardWrite,
                            onStatusLabel: { label in
                                onProgress?(GrabBackfillProgress(capturedCount: progressCount, targetShortLabel: scope.shortLabel, stepIndex: step, statusText: label))
                            }
                        )
                        canonical = enriched.bubbles
                        totalEnrichedLinks += enriched.enrichedLinkCount
                        totalUpgradedOrigImages += enriched.upgradedOriginalImageCount
                    }
                    let report = stitcher.ingestFrame(
                        title: targetTitle,
                        isGroup: isGroup,
                        bubbles: canonical,
                        preferredGapDirection: .up
                    )
                    autoScroller.observeStitchDirection(report.direction)

                    currentDraft = stitcher.buildDraft(source: .ambientOCR, fallbackTitle: targetTitle)
                    progressCount = Self.freshConnectsToStored(fresh: currentDraft.messages, stored: resolvedStoredMessages)
                        ? Self.mergeUniqueCountMessages(stored: resolvedStoredMessages, captured: currentDraft.messages).count
                        : currentDraft.nonGapMessageCount
                    onProgress?(GrabBackfillProgress(capturedCount: progressCount, targetShortLabel: scope.shortLabel, stepIndex: step))

                    if Self.isBackfillSatisfied(scope: scope, freshMessages: currentDraft.messages, storedMessages: resolvedStoredMessages) {
                        stopReason = .targetSatisfied
                        break
                    }
                }
            }
        }

        // Clean up any Plan A clipped/superseded `img_` crops created during this backfill session
        // that were discarded or upgraded during timeline stitching.
        Self.cleanupDiscardedSessionCrops(
            createdPaths: sessionCreatedCropPaths,
            retainedMessages: currentDraft.messages
        )

        // Re-read live settings and verify the chat was not deleted/excluded mid-backfill before persisting.
        let liveSettings = settingsProvider()
        let notForgotten = forgetGenerationsBySlug[targetSlug, default: 0] == startForgetGenerations[targetSlug, default: 0]
        if !usedFallbackTitle && notForgotten {
            stitchersBySlug[targetSlug] = stitcher
        }
        if !usedFallbackTitle, notForgotten, !currentDraft.messages.isEmpty, liveSettings.allowsAmbientCapture(forTitle: targetTitle) {
            let coord = coordinator
            if let result = await coord.persistAmbient(draft: currentDraft, expectedEpoch: initialEpoch, settings: liveSettings) {
                rollDayIfNeeded()
                if result.addedCount > 0 {
                    todayAddedCount += result.addedCount
                }
                lastCapturedChat = result.summary.title
                lastCapturedAt = Date()
                updateStatusSummary()
                onArchiveUpdated?()
            }
        }

        let capturedImageCount = currentDraft.messages.filter { !$0.isGapMarker && $0.text.hasPrefix("[图片] @") }.count
        return GrabBackfillResult(
            title: targetTitle,
            isGroup: isGroup,
            messages: currentDraft.messages,
            stopReason: stopReason,
            scrolledSteps: scrolledSteps,
            usedFallbackTitle: usedFallbackTitle,
            skippedMediaCount: totalSkippedMedia,
            capturedImageCount: capturedImageCount,
            enrichedLinkCount: totalEnrichedLinks,
            upgradedOriginalImageCount: totalUpgradedOrigImages
        )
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
        guard !isBackfilling else { return nil }
        guard CaptureBoundary.hasScreenCapturePermission(), CaptureBoundary.sessionAvailable() else { return nil }
        guard let win = CaptureBoundary.findWeChatChatWindow(requireFrontmost: true)
            ?? CaptureBoundary.findWeChatChatWindow(requireFrontmost: false) else {
            return nil
        }

        let startForgetGenerations = forgetGenerationsBySlug
        let hintTitle = Self.meaningfulTitle(win.title) ?? currentWeChatWindowTitle
        let preEpoch: UInt64? = if let hintTitle {
            await coordinator.currentEpoch(forTitle: hintTitle)
        } else {
            nil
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
                    windowFrameHeight: captured.windowFrame.height,
                    windowTitle: captured.windowTitle
                )
                let titleHint = Self.meaningfulTitle(captured.windowTitle)
                return try recognizerRef.recognizeFrame(
                    cgImage: captured.image,
                    paneLeft: geo.paneLeft,
                    paneRight: geo.paneRight,
                    headerBottom: geo.headerBottom,
                    inputFloor: geo.inputFloor,
                    frameHash: geo.frameHash,
                    windowTitleHint: titleHint,
                    fallbackSessionTitle: "当前微信会话",
                    windowFrameSize: captured.windowFrame.size
                )
            }.value
        } catch {
            return nil
        }
        guard !isBackfilling, let frame, !frame.bubbles.isEmpty else { return nil }
        lastFrameHashes[windowID] = frame.frameHash

        let captureTime = Date()
        let canonicalBubbles = frame.bubbles.map { bubble -> CapturedBubble in
            var copy = bubble
            copy.timeLabel = MarkdownExporter.resolveCanonicalTimeLabel(bubble.timeLabel, referenceDate: captureTime)
            return copy
        }

        let slug = TextSanitizer.safeFileSlug(for: frame.title).lowercased()
        let notForgotten = forgetGenerationsBySlug[slug, default: 0] == startForgetGenerations[slug, default: 0]
        let stitcher = (frame.usedFallbackTitle || !notForgotten) ? TimelineStitcher() : sessionStitcher(forTitle: frame.title)
        let report = stitcher.ingestFrame(
            title: frame.title,
            isGroup: frame.isGroup,
            bubbles: canonicalBubbles,
            preferredGapDirection: .down
        )
        let draft = stitcher.buildDraft(source: .ambientOCR, fallbackTitle: frame.title)
        guard !draft.messages.isEmpty else { return nil }
        if !frame.usedFallbackTitle {
            currentWeChatWindowTitle = Self.meaningfulTitle(frame.title) ?? currentWeChatWindowTitle
        }

        var added = report.addedCount
        let liveSettings = settingsProvider()
        if !frame.usedFallbackTitle, notForgotten, liveSettings.allowsAmbientCapture(forTitle: frame.title) {
            let coord = coordinator
            let sameHintSlug = hintTitle.map { TextSanitizer.safeFileSlug(for: $0).lowercased() == slug } ?? false
            let expectedEpoch: UInt64
            if sameHintSlug, let preEpoch {
                expectedEpoch = preEpoch
            } else {
                expectedEpoch = await coord.currentEpoch(forTitle: draft.title)
            }
            if let result = await coord.persistAmbient(draft: draft, expectedEpoch: expectedEpoch, settings: liveSettings) {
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
        guard lifecycleBag.foregroundTimer == nil else { return }
        lifecycleBag.foregroundTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.triggerPassiveOCRScan()
            }
        }
    }

    private func stopForegroundTimer() {
        lifecycleBag.foregroundTimer?.invalidate()
        lifecycleBag.foregroundTimer = nil
    }

    // MARK: - Passive Foreground OCR Pass (100% Off-Main-Thread Image Processing)

    private func triggerPassiveOCRScan() {
        let settings = settingsProvider()
        guard isRunning, !isBackfilling, settings.ambientEnabled, settings.ambientOCREnabled else { return }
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
        let startForgetGenerations = forgetGenerationsBySlug
        let hintTitle = Self.meaningfulTitle(win.title) ?? currentWeChatWindowTitle
        let recognizerRef = recognizer

        Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    self.inFlightOCR = false
                }
            }

            let preEpoch: UInt64? = if let hintTitle {
                await self.coordinator.currentEpoch(forTitle: hintTitle)
            } else {
                nil
            }

            do {
                guard let captured = try await recognizerRef.captureWindowImage(windowID: windowID) else { return }

                // Run BOTH pixel-hash geometry check AND Apple Vision OCR completely off the Main Thread!
                let processed: (hash: String, frame: RecognizedChatFrame?)? = try await Task.detached(priority: .utility) {
                    let geo = recognizerRef.inspectGeometryAndHash(
                        cgImage: captured.image,
                        windowFrameWidth: captured.windowFrame.width,
                        windowFrameHeight: captured.windowFrame.height,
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
                        paneRight: geo.paneRight,
                        headerBottom: geo.headerBottom,
                        inputFloor: geo.inputFloor,
                        frameHash: geo.frameHash,
                        windowTitleHint: titleHint,
                        fallbackSessionTitle: nil,
                        windowFrameSize: captured.windowFrame.size
                    )
                    return (geo.frameHash, frame)
                }.value

                guard let processed else { return }

                await MainActor.run {
                    // Re-check paused/enabled/backfill/forget state after async OCR completes so passive scans
                    // never race with `captureCurrentSessionToScope` or resurrect a deleted/excluded chat.
                    let liveSettings = self.settingsProvider()
                    guard self.isRunning, !self.isBackfilling, liveSettings.ambientEnabled, liveSettings.ambientOCREnabled else { return }
                    self.lastFrameHashes[windowID] = processed.hash
                    guard let frame = processed.frame else { return }
                    let slug = TextSanitizer.safeFileSlug(for: frame.title).lowercased()
                    guard self.forgetGenerationsBySlug[slug, default: 0] == startForgetGenerations[slug, default: 0] else { return }
                    let matchedEpoch: UInt64? = if let hintTitle, TextSanitizer.safeFileSlug(for: hintTitle).lowercased() == slug {
                        preEpoch
                    } else {
                        nil
                    }
                    self.ingestRecognizedOCRFrame(frame, settings: liveSettings, preCapturedEpoch: matchedEpoch)
                }
            } catch {
                // Transient window/capture error; skip cleanly until next tick
            }
        }
    }

    private func ingestRecognizedOCRFrame(_ frame: RecognizedChatFrame, settings: AppSettings, preCapturedEpoch: UInt64? = nil) {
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
        persistDraft(draft, preCapturedEpoch: preCapturedEpoch)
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

        persistDraft(draft)
    }

    // MARK: - Serialized Epoch-Guarded Persistence

    private func persistDraft(_ draft: ChatSessionDraft, preCapturedEpoch: UInt64? = nil) {
        let coord = coordinator
        let slug = TextSanitizer.safeFileSlug(for: draft.title).lowercased()
        let expectedForgetGen = forgetGenerationsBySlug[slug, default: 0]
        Task { [weak self] in
            let expectedEpoch: UInt64
            if let preCapturedEpoch {
                expectedEpoch = preCapturedEpoch
            } else {
                expectedEpoch = await coord.currentEpoch(forTitle: draft.title)
            }
            // Re-read live settings and verify the chat was not forgotten/excluded before touching disk.
            let gate: AppSettings? = await MainActor.run { [weak self] in
                guard let self else { return nil }
                guard self.forgetGenerationsBySlug[slug, default: 0] == expectedForgetGen else { return nil }
                let live = self.settingsProvider()
                guard self.isRunning, live.allowsAmbientCapture(forTitle: draft.title) else { return nil }
                return live
            }
            guard let liveSettings = gate else { return }
            guard let result = await coord.persistAmbient(
                draft: draft,
                expectedEpoch: expectedEpoch,
                settings: liveSettings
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

    // MARK: - Bounded AX Header Title Fallback & Discarded Crop Cleanup

    nonisolated private static let axHeaderIgnoredChrome: Set<String> = [
        "微信", "wechat", "搜索", "search", "聊天", "通讯录", "收藏", "朋友圈", "视频号",
        "看一看", "搜一搜", "小程序", "图片查看", "图片与视频", "文件预览", "设置", "偏好设置",
        "更多", "置顶", "折叠置顶聊天", "聊天记录", "订阅号消息", "服务通知", "微信团队",
        "腾讯新闻", "微信运动", "微信支付", "wechat pay", "公众号", "微信当前窗口", "登录", "微信登录",
        "语音通话", "视频通话", "详情", "群聊的聊天记录", "合并转发的聊天记录", "收藏详情",
        "消息详情", "资料设置", "朋友权限", "发现", "文件", "图片", "视频", "链接", "音乐",
        "新建群聊", "选择联系人", "聊天信息", "当前微信会话", "微信会话",
        "关闭", "最小化", "最大化", "缩放", "全屏", "进入全屏", "退出全屏", "窗口置顶", "取消置顶",
        "返回", "消息免打扰", "对方正在输入", "对方正在输入...", "对方正在输入…",
        "close", "minimize", "zoom", "full screen", "fullscreen", "enter full screen", "exit full screen",
        "back", "typing", "typing...",
        "moments", "channels", "mini program", "settings", "preferences", "favorites",
    ]

    nonisolated static let axIgnoredWindowControlSubroles: Set<String> = [
        "AXCloseButton",
        "AXMinimizeButton",
        "AXZoomButton",
        "AXFullScreenButton",
    ]

    nonisolated static func isIgnoredAXHeaderSubrole(_ subrole: String?) -> Bool {
        guard let subrole, !subrole.isEmpty else { return false }
        return axIgnoredWindowControlSubroles.contains(subrole)
    }

    nonisolated static func sanitizedAXHeaderTitle(_ raw: String) -> String? {
        let single = TextSanitizer.singleLine(TextSanitizer.sanitize(raw, as: .ocrTitle))
        guard !single.isEmpty, single.count <= 32 else { return nil }
        let display = TextSanitizer.displayTitle(single)
        guard !display.isEmpty, display.count <= 32 else { return nil }
        let lower = display.lowercased()
        guard !axHeaderIgnoredChrome.contains(lower),
              !display.hasSuffix("的聊天记录"),
              display.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) == nil
        else {
            return nil
        }
        let hasMeaningfulScalar = display.unicodeScalars.contains { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF)
                || (scalar.value >= 0x3040 && scalar.value <= 0x30FF)
                || (scalar.value >= 0xAC00 && scalar.value <= 0xD7AF)
                || (0x1F300...0x1FAFF).contains(scalar.value)
                || (scalar.value >= 0x2600 && scalar.properties.isEmoji)
                || scalar.properties.isEmojiPresentation
        }
        guard hasMeaningfulScalar else { return nil }
        return single
    }

    nonisolated static func extractGroupMemberCount(from raw: String) -> Int? {
        let stripped = TextSanitizer.stripIconArtifacts(raw)
        guard let regex = try? NSRegularExpression(pattern: #"[（(](\d+)[）)]$"#),
              let match = regex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)),
              let range = Range(match.range(at: 1), in: stripped)
        else {
            return nil
        }
        return Int(stripped[range])
    }

    /// Bounded Accessibility lookup for the chat header title when Vision OCR returned empty
    /// (for example, pure-emoji contact names). Scans static-text/title elements inside the header
    /// title region (`x in [paneLeft..paneLeft+0.45*paneW]`, `y in [0..headerBottom]`).
    nonisolated private static func findAXHeaderTitle(
        ownerPID: pid_t,
        windowFrame: CGRect,
        paneLeft: Double,
        paneRight: Double,
        headerBottom: Double
    ) -> String? {
        guard windowFrame.width > 100, windowFrame.height > 100 else { return nil }
        let paneW = max(0.0, paneRight - paneLeft)
        guard paneW > 0.1, headerBottom > 0.01, headerBottom < 0.35 else { return nil }

        let regionMinX = windowFrame.minX + CGFloat(paneLeft) * windowFrame.width
        let regionMaxX = windowFrame.minX + CGFloat(paneLeft + 0.45 * paneW) * windowFrame.width
        let paneMaxX = windowFrame.minX + CGFloat(paneRight) * windowFrame.width
        let regionMinY = windowFrame.minY
        let regionMaxY = windowFrame.minY + CGFloat(headerBottom) * windowFrame.height

        let appAX = AXUIElementCreateApplication(ownerPID)
        _ = AXUIElementSetMessagingTimeout(appAX, 0.25)

        func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
            var val: AnyObject?
            return AXUIElementCopyAttributeValue(el, name as CFString, &val) == .success ? val : nil
        }

        func elementRect(_ el: AXUIElement) -> CGRect? {
            var pos = CGPoint.zero
            var sz = CGSize.zero
            guard let pVal = attr(el, kAXPositionAttribute as String), CFGetTypeID(pVal) == AXValueGetTypeID(),
                  let sVal = attr(el, kAXSizeAttribute as String), CFGetTypeID(sVal) == AXValueGetTypeID()
            else {
                return nil
            }
            guard AXValueGetValue(pVal as! AXValue, .cgPoint, &pos),
                  AXValueGetValue(sVal as! AXValue, .cgSize, &sz),
                  pos.x.isFinite, pos.y.isFinite,
                  sz.width.isFinite, sz.height.isFinite,
                  sz.width > 0, sz.height > 0
            else {
                return nil
            }
            return CGRect(origin: pos, size: sz)
        }

        let headerSearchRect = CGRect(
            x: regionMinX - 8,
            y: regionMinY - 4,
            width: max(1, (paneMaxX - regionMinX) + 16),
            height: max(1, (regionMaxY - regionMinY) + 12)
        )

        struct Candidate {
            let text: String
            let rolePriority: Int
            let minX: CGFloat
            let minY: CGFloat
        }

        var candidates: [Candidate] = []
        var visited = 0

        func walk(_ el: AXUIElement, depth: Int) {
            guard depth <= 8, visited < 220, candidates.count < 8 else { return }
            visited += 1

            let rect = elementRect(el)
            if let rect, !rect.intersects(headerSearchRect) {
                return
            }

            let subrole = (attr(el, kAXSubroleAttribute as String) as? String) ?? ""
            if isIgnoredAXHeaderSubrole(subrole) {
                return
            }

            let role = (attr(el, kAXRoleAttribute as String) as? String) ?? ""
            let rolePriority: Int?
            if role == (kAXStaticTextRole as String) || role == "AXHeading" {
                rolePriority = 0
            } else if role == (kAXTextFieldRole as String) {
                rolePriority = 1
            } else if role == (kAXButtonRole as String) {
                rolePriority = 2
            } else {
                rolePriority = nil
            }

            if let rolePriority, let rect,
               rect.width >= 4, rect.height >= 8,
               rect.minX >= regionMinX - 4,
               rect.minX <= regionMaxX,
               rect.midY >= regionMinY,
               rect.midY <= regionMaxY,
               rect.maxX <= paneMaxX + 8
            {
                let rawTexts: [String?] = [
                    attr(el, kAXValueAttribute as String) as? String,
                    attr(el, kAXTitleAttribute as String) as? String,
                    attr(el, kAXDescriptionAttribute as String) as? String,
                ]
                for raw in rawTexts {
                    if let raw, let cleaned = sanitizedAXHeaderTitle(raw) {
                        candidates.append(Candidate(
                            text: cleaned,
                            rolePriority: rolePriority,
                            minX: rect.minX,
                            minY: rect.minY
                        ))
                        break
                    }
                }
            }

            if let children = attr(el, kAXChildrenAttribute as String) as? [AXUIElement] {
                for child in children {
                    if visited >= 220 || candidates.count >= 8 { break }
                    walk(child, depth: depth + 1)
                }
            }
        }

        guard let windows = attr(appAX, kAXWindowsAttribute as String) as? [AXUIElement], !windows.isEmpty else {
            return nil
        }

        let matchingWindows = windows.filter { win in
            guard let r = elementRect(win) else { return true }
            return abs(r.minX - windowFrame.minX) <= 24
                && abs(r.minY - windowFrame.minY) <= 24
                && abs(r.width - windowFrame.width) <= 24
                && abs(r.height - windowFrame.height) <= 24
        }
        let targetWindows = matchingWindows.isEmpty ? Array(windows.prefix(1)) : matchingWindows
        for win in targetWindows {
            walk(win, depth: 0)
            if !candidates.isEmpty { break }
        }

        candidates.sort { a, b in
            if a.rolePriority != b.rolePriority { return a.rolePriority < b.rolePriority }
            if abs(a.minY - b.minY) > 6 { return a.minY < b.minY }
            return a.minX < b.minX
        }
        return candidates.first?.text
    }

    /// Removes newly created Plan A `/attachments/img_` crops that were superseded or discarded
    /// while stitching the backfill timeline (never touches `orig_` or retained images).
    nonisolated static func cleanupDiscardedSessionCrops(
        createdPaths: Set<String>,
        retainedMessages: [ChatMessage]
    ) {
        guard !createdPaths.isEmpty else { return }
        var retainedPaths = Set<String>()
        var retainedFilenames = Set<String>()
        for msg in retainedMessages where !msg.isGapMarker {
            guard msg.text.hasPrefix("[图片] @") else { continue }
            let rawToken = String(msg.text.dropFirst("[图片] @".count))
                .split(whereSeparator: \.isNewline)
                .first
                .map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawToken.isEmpty else { continue }
            let expanded = (rawToken as NSString).expandingTildeInPath
            retainedPaths.insert(expanded)
            retainedPaths.insert(URL(fileURLWithPath: expanded).standardizedFileURL.path)
            retainedFilenames.insert(URL(fileURLWithPath: expanded).lastPathComponent)
        }
        let fm = FileManager.default
        for path in createdPaths {
            guard path.contains("/attachments/img_") else { continue }
            let stdPath = URL(fileURLWithPath: path).standardizedFileURL.path
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            if retainedPaths.contains(path)
                || retainedPaths.contains(stdPath)
                || retainedFilenames.contains(fileName)
            {
                continue
            }
            try? fm.removeItem(atPath: path)
        }
    }
}
