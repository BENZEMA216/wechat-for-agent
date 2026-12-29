import AppKit
import Combine
import Darwin
import Foundation
import WeChatCaptureEngine
import WeChatForAgentCore
import WeChatShareKit

/// Central app state for WeChat for Agent v0.4.
///
/// v0.4 adds the native WeChat Share Extension inbox (多选 → 合并转发 → 转发到其他应用):
/// `复制到 Codex` / `分批收集超100条` / `带场景发给 Codex` / `仅存进 Context` (see `handleIncomingShareBatch`).
///
/// Delivery contract (A1 + A2):
/// - Every DEFAULT action is copy-to-clipboard + non-activating toast. Nothing here activates
///   WeChat for Agent or switches the foreground app.
/// - `codex://` deep links are only reachable via explicit, menu-only `open…InCodexDeepLink` actions.
/// - Raw Memory `local_only` records stay excluded unless the user flips `rawMemoryIncludeLocalOnly`
///   in Settings (fail-closed; handled inside `UnifiedWeChatRepository`).
@MainActor
final class AppState: ObservableObject {
    enum CopyMode {
        case compactText
        case codexReference
        case codexPrompt
        case fullMarkdown
    }

    struct OverlayToast: Equatable {
        let title: String
        let subtitle: String
        let style: ToastOverlayStyle

        init(title: String, subtitle: String, style: ToastOverlayStyle) {
            self.title = title
            self.subtitle = subtitle
            self.style = style
        }

        init(title: String, subtitle: String, isError: Bool) {
            self.init(title: title, subtitle: subtitle, style: .from(isError: isError))
        }

        var isError: Bool { style == .error }
    }

    @Published var settings: AppSettings
    @Published var exportedChats: [ExportedChatSummary] = []
    @Published var repositoryStatus: RepositoryStatus? = nil
    @Published var searchQuery: String = ""
    @Published var codexSkillStatus: AgentSkillInstaller.InstallStatus = .notInstalled(clientDetected: false)
    @Published var claudeSkillStatus: AgentSkillInstaller.InstallStatus = .notInstalled(clientDetected: false)
    @Published var isCLIInstalled: Bool = false
    @Published var hasScreenRecordingPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var hotKeyConflicts: [String] = []
    @Published var clipboardHasWeChatThread: Bool = false
    @Published var clipboardPreviewSnippet: String = ""
    @Published var toastMessage: String? = nil
    @Published var toastIsError: Bool = false
    @Published var overlayToast: OverlayToast? = nil
    @Published var pendingDraft: ChatSessionDraft? = nil
    @Published var isImportingFiles: Bool = false
    @Published var isGrabbingCurrentChat: Bool = false
    @Published var grabProgressLabel: String = ""
    @Published var basketMessageCount: Int = 0
    @Published var basketAttachmentCount: Int = 0
    @Published var basketImageCount: Int = 0
    @Published var basketFileCount: Int = 0
    @Published var basketTitle: String = ""
    @Published var basketPreview: String = ""

    // v0.4 · Native WeChat Share Extension
    @Published var scenePresets: [ScenePreset] = []
    @Published var selectedBatchSceneID: String = ScenePreset.plainID
    @Published var collectedBatches: [CollectedShareBatch] = []
    @Published var collectedTitleDraft: String = ""
    @Published var shareSlotStatuses: [ShareSlotStatus] = []
    @Published var pendingSceneForward: PendingSceneForward? = nil
    @Published var isUpdatingShareSlots: Bool = false
    /// Typed, PII-free symbolic code of the most recent failure (for optional user-initiated feedback diagnostics).
    @Published var lastDiagnosticErrorCode: DiagnosticErrorCode? = nil

    let archiveCoordinator = ArchiveCoordinator()
    let collector: AmbientWeChatCollector
    let unifiedRepository = UnifiedWeChatRepository()
    let clipboardWatcher = WeChatClipboardWatcher()
    let shareInboxWatcher = ShareInboxWatcher()
    let shareBatchCollector = ShareBatchCollector()
    let scenePresetStore = ScenePresetStore()
    let shareExtensionManager = ShareExtensionManager()

    private let settingsStore = SettingsStore()
    private let parser = ClipboardAndFileParser()
    private let exporter = MarkdownExporter()
    private let skillInstaller = AgentSkillInstaller()
    private var toastTask: Task<Void, Never>?
    private var overlayTask: Task<Void, Never>?
    private var settingsNavigationTask: Task<Void, Never>?
    private var chatsRefreshGeneration: UInt64 = 0
    /// Monotonically increasing token for explicit clipboard deliveries so a slow earlier grab
    /// NEVER overwrites a newer QuickPicker / Basket copy.
    private var deliveryGeneration: UInt64 = 0
    /// Incremented whenever privacy/redaction/exclusion/source-mount settings change so in-flight
    /// async reads/deliveries abort rather than outputting stale unredacted or unmounted data.
    private var privacyPolicyVersion: UInt64 = 0
    private var watcherAttachmentsDirectory: URL?
    /// Last title auto-filled into `collectedTitleDraft`, so user edits are never overwritten by new batches.
    private var lastAutoCollectedTitle: String = ""
    private var shareSlotRefreshGeneration: UInt64 = 0
    private var isCollectingDiagnostics: Bool = false

    private static let codexDeepLinkPrompt = "请阅读并分析以下微信聊天记录："
    /// Upper bound of messages written into a materialized `exports/<slug>.md` for Raw Memory / external sessions.
    nonisolated private static let materializeMessageLimit = 5000

    var onOpenReviewWindow: (() -> Void)?
    var onClosePopover: (() -> Void)?
    var onShowOverlayToast: (() -> Void)?
    var onHideOverlayToast: (() -> Void)?
    var onOpenQuickPicker: (() -> Void)?
    var onOpenSettingsWindow: (() -> Void)?
    /// Opens the floating drag-to-grant `PermissionGuidePanel` docked beside System Settings.
    var onOpenPermissionGuide: ((SystemSettingsPrivacyPane) -> Void)?
    /// Fired whenever basket / grab / chat-count / permission state changes so the companion dock can re-sync.
    var onDockStateChanged: (() -> Void)?
    /// Wired by the app delegate to `WeChatCompanionDockController.resetOffset()`.
    var onResetDockOffset: (() -> Void)?
    /// Share Extension floating panels (owned by the app delegate; all non-activating).
    var onShowBatchBar: (() -> Void)?
    var onHideBatchBar: (() -> Void)?
    var onShowScenePicker: (() -> Void)?
    var onHideScenePicker: (() -> Void)?

    init() {
        let loaded = settingsStore.load()
        self.settings = loaded

        var settingsBox: (() -> AppSettings)!
        self.collector = AmbientWeChatCollector(
            coordinator: archiveCoordinator,
            settingsProvider: { settingsBox() }
        )
        settingsBox = { [weak self] in self?.settings ?? loaded }

        collector.onArchiveUpdated = { [weak self] in
            self?.refreshExportedChatsAsync()
        }
        clipboardWatcher.onBasketChanged = { [weak self] in
            self?.syncBasketState()
        }
        RichMediaLinkReceiver.shared.onManualLinkReceived = { [weak self] url in
            guard let self else { return }
            self.deliveryGeneration &+= 1
            guard self.copyToPasteboard(url) else {
                self.showOverlayFlash(title: "写入剪贴板失败", subtitle: "未能复制卡片链接，请重试", isError: true)
                return
            }
            self.playSuccessSoundIfEnabled()
            let host = URL(string: url)?.host ?? url
            self.showOverlayFlash(
                title: "已复制卡片链接",
                subtitle: host,
                isError: false
            )
        }

        refreshAllState()
        collector.start()
        applyClipboardWatcherSettings()

        scenePresets = scenePresetStore.load()
        startShareInbox()
        refreshShareSlotStatusesAsync()
    }

    var filteredChats: [ExportedChatSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return exportedChats }
        return exportedChats.filter {
            $0.title.lowercased().contains(q)
                || ($0.latestPreview?.lowercased().contains(q) ?? false)
                || $0.source.displayName.lowercased().contains(q)
                || $0.origin.displayName.lowercased().contains(q)
        }
    }

    var hasBasketItems: Bool {
        basketMessageCount > 0 || basketAttachmentCount > 0 || basketImageCount > 0 || basketFileCount > 0
    }

    // MARK: - State Refresh

    /// Single source of truth for macOS Screen Recording & Accessibility permissions across
    /// AppState, MainPopoverView, SettingsWindow, and WeChatCompanionDockPanel.
    @discardableResult
    func refreshPermissions(notifyDock: Bool = true) -> PermissionStatus {
        let screenOK = CaptureBoundary.hasScreenCapturePermission()
        let axOK = CaptureBoundary.hasAccessibilityPermission()
        var changed = false
        if hasScreenRecordingPermission != screenOK {
            hasScreenRecordingPermission = screenOK
            changed = true
        }
        if hasAccessibilityPermission != axOK {
            hasAccessibilityPermission = axOK
            changed = true
        }
        if notifyDock && changed {
            onDockStateChanged?()
        }
        return PermissionStatus(hasScreenRecording: screenOK, hasAccessibility: axOK)
    }

    func refreshAllState() {
        refreshPermissions(notifyDock: false)
        refreshSkillAndCLIStatus()
        refreshClipboardDetection()
        refreshExportedChatsAsync()
        onDockStateChanged?()
    }

    private func refreshSkillAndCLIStatus() {
        isCLIInstalled = skillInstaller.isCLIInstalled()
        let cliPath = skillCLIBinaryPath()
        codexSkillStatus = skillInstaller.status(for: .codex, exportDirectory: settings.exportDirectoryURL, cliBinaryPath: cliPath)
        claudeSkillStatus = skillInstaller.status(for: .claudeCode, exportDirectory: settings.exportDirectoryURL, cliBinaryPath: cliPath)
    }

    /// Lists unified sessions (local archive + Raw Memory Hub + external dirs) and repository status
    /// OFF the main actor, so large Raw Memory databases never hitch the UI. Stale results are dropped.
    func refreshExportedChatsAsync() {
        chatsRefreshGeneration &+= 1
        let generation = chatsRefreshGeneration
        let repo = unifiedRepository
        let snapshot = settings
        Task { [weak self] in
            let (list, status) = await Task.detached(priority: .userInitiated) {
                (repo.listSessions(settings: snapshot), repo.status(settings: snapshot))
            }.value
            guard let self, generation == self.chatsRefreshGeneration else { return }
            if self.exportedChats != list { self.exportedChats = list }
            if self.repositoryStatus != status { self.repositoryStatus = status }
            self.onDockStateChanged?()
        }
    }

    func refreshClipboardDetection() {
        let pb = NSPasteboard.general
        guard !WeChatClipboardWatcher.containsSensitiveContent(in: pb) else {
            clipboardHasWeChatThread = false
            clipboardPreviewSnippet = ""
            return
        }
        guard let text = pb.string(forType: .string), !text.isEmpty else {
            clipboardHasWeChatThread = false
            clipboardPreviewSnippet = ""
            return
        }
        if CaptureBasket.isSelfExportedBundle(text) || text.hasPrefix("[微信聊天 · ") {
            clipboardHasWeChatThread = false
            clipboardPreviewSnippet = ""
            return
        }
        let looksLike = parser.looksLikeWeChatThread(text)
        clipboardHasWeChatThread = looksLike
        if looksLike {
            let firstNonEmpty = text.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty } ?? ""
            clipboardPreviewSnippet = String(firstNonEmpty.prefix(38))
        } else {
            clipboardPreviewSnippet = ""
        }
    }

    @discardableResult
    func saveSettings(_ updated: AppSettings, refreshChats: Bool = true) -> Bool {
        let previous = settings
        let dirChanged = updated.exportDirectoryPath != previous.exportDirectoryPath
        let sourcesChanged = dirChanged
            || updated.rawMemoryHubEnabled != previous.rawMemoryHubEnabled
            || updated.rawMemoryHubPath != previous.rawMemoryHubPath
            || updated.rawMemoryIncludeLocalOnly != previous.rawMemoryIncludeLocalOnly
            || updated.externalSourceDirs != previous.externalSourceDirs
            || updated.selfNames != previous.selfNames
        let privacyOrSourcesChanged = dirChanged
            || updated.defaultRedaction != previous.defaultRedaction
            || updated.excludedTitles != previous.excludedTitles
            || updated.excludedSessionKeys != previous.excludedSessionKeys
            || updated.rawMemoryHubEnabled != previous.rawMemoryHubEnabled
            || updated.rawMemoryHubPath != previous.rawMemoryHubPath
            || updated.rawMemoryIncludeLocalOnly != previous.rawMemoryIncludeLocalOnly
            || updated.rawMemorySyncEnabled != previous.rawMemorySyncEnabled
            || updated.rawMemoryEndpoint != previous.rawMemoryEndpoint
            || updated.externalSourceDirs != previous.externalSourceDirs
        if privacyOrSourcesChanged {
            privacyPolicyVersion &+= 1
        }
        settings = updated
        if dirChanged || sourcesChanged {
            // Immediately clear cached rows on ANY export-directory or source/privacy-tier change
            // (including nested `R/old -> R` or disabling `rawMemoryIncludeLocalOnly`) so no stale
            // preview or old archive row can be accessed during the async refresh window.
            exportedChats = []
        }
        var savedOK = true
        do {
            try settingsStore.save(updated)
        } catch {
            savedOK = false
            showToast("保存设置失败：\(error.localizedDescription)", isError: true)
        }
        collector.applyUpdatedSettings()
        applyClipboardWatcherSettings()
        if refreshChats || dirChanged {
            refreshAllState()
        } else {
            if sourcesChanged {
                refreshExportedChatsAsync()
            }
            onDockStateChanged?()
        }
        return savedOK
    }

    func toggleAmbientCollection() {
        var next = settings
        next.ambientEnabled.toggle()
        saveSettings(next, refreshChats: false)
    }

    func setCompanionDockEnabled(_ enabled: Bool) {
        guard settings.companionDockEnabled != enabled else { return }
        var next = settings
        next.companionDockEnabled = enabled
        saveSettings(next, refreshChats: false)
    }

    func setClipboardAutoWatchEnabled(_ enabled: Bool) {
        guard settings.clipboardAutoWatchEnabled != enabled else { return }
        var next = settings
        next.clipboardAutoWatchEnabled = enabled
        saveSettings(next, refreshChats: false)
    }

    func resetDockOffset() {
        onResetDockOffset?()
        showToast("已清除贴窗条位置偏移，下次显示时按默认位置停靠")
    }

    // MARK: - Zero-Permission `⌘C` Capture Basket

    private func applyClipboardWatcherSettings() {
        if settings.clipboardAutoWatchEnabled {
            let dir = settings.exportDirectoryURL.appendingPathComponent("attachments", isDirectory: true)
            if !clipboardWatcher.isWatching || watcherAttachmentsDirectory != dir {
                watcherAttachmentsDirectory = dir
                clipboardWatcher.start(
                    attachmentsDirectory: dir,
                    selfNamesProvider: { [weak self] in self?.settings.selfNames ?? [] }
                )
            }
        } else if clipboardWatcher.isWatching {
            clipboardWatcher.stop()
            watcherAttachmentsDirectory = nil
        }
    }

    private func syncBasketState() {
        let w = clipboardWatcher
        if basketMessageCount != w.basketMessageCount { basketMessageCount = w.basketMessageCount }
        if basketAttachmentCount != w.basketAttachmentCount { basketAttachmentCount = w.basketAttachmentCount }
        if basketImageCount != w.basketImageCount { basketImageCount = w.basketImageCount }
        if basketFileCount != w.basketFileCount { basketFileCount = w.basketFileCount }
        if basketTitle != w.basketTitle { basketTitle = w.basketTitle }
        if basketPreview != w.lastCapturedPreview { basketPreview = w.lastCapturedPreview }
        onDockStateChanged?()
    }

    func clearBasket() {
        clipboardWatcher.clearBasket()
        syncBasketState()
    }

    /// Removes exactly the basket entries that were delivered, so anything `⌘C`-ed meanwhile survives.
    private func clearDeliveredBasketEntries(_ ids: [String]) {
        let current = clipboardWatcher.basket.entries.map(\.id)
        if Set(current).isSubset(of: Set(ids)) {
            clipboardWatcher.clearBasket()
        } else {
            for id in ids {
                clipboardWatcher.removeEntry(id: id)
            }
        }
        syncBasketState()
    }

    /// Copies the `⌘C` capture basket to the clipboard (default) or its saved `@path` (`asFileRef`).
    /// Copy-only: never switches the foreground app. Checks every entry against exclusion rules.
    func copyBasketToClipboard(asFileRef: Bool = false) {
        if clipboardWatcher.basket.purgeIfStale() {
            syncBasketState()
        }
        let redaction = settings.defaultRedaction
        guard let snapshot = clipboardWatcher.exportBasketSnapshot(redaction: redaction),
              !snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showOverlayFlash(title: "发送篮还是空的", subtitle: "在微信里多选消息按 ⌘C 即可收入", isError: true)
            return
        }
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        let basket = clipboardWatcher.basket
        let title = basket.inferredChatTitle
        let count = snapshot.messageCount
        let imageCount = basket.totalImageAttachmentCount
        let fileCount = basket.totalFileAttachmentCount
        let entryIDs = basket.entries.map(\.id)
        let entryTitles = basket.entries.compactMap(\.inferredTitle)
        let draft = basket.toDraft()
        let excluded = isExcludedTitle(title) || entryTitles.contains(where: { isExcludedTitle($0) })
        let distinctExplicitTitles = Set(
            entryTitles
                .map { TextSanitizer.normalizeTitle($0).lowercased() }
                .filter { !$0.isEmpty }
        )
        let hasMixedSources = distinctExplicitTitles.count > 1
        let shouldArchive = !excluded && !hasMixedSources && (asFileRef || settings.clipboardAutoArchiveEnabled)

        if !asFileRef {
            guard copyToPasteboard(snapshot.text) else {
                showOverlayFlash(title: "写入剪贴板失败", subtitle: "发送篮内容已保留，请重试", isError: true)
                return
            }
            playSuccessSoundIfEnabled()
            showOverlayFlash(
                title: basketToastTitle(
                    title: title,
                    count: count,
                    attachments: snapshot.attachmentCount,
                    images: imageCount,
                    files: fileCount
                ),
                subtitle: (excluded || hasMixedSources)
                    ? "已写入剪贴板（含多来源或屏蔽会话，未自动归档）"
                    : "已写入剪贴板，切去 Agent 直接 ⌘V",
                isError: false
            )
            clearDeliveredBasketEntries(entryIDs)
            if shouldArchive, let draft {
                archiveDraftInBackground(draft)
            }
            return
        }

        guard let draft else {
            guard copyToPasteboard(snapshot.text) else {
                showOverlayFlash(title: "写入剪贴板失败", subtitle: "发送篮内容已保留，请重试", isError: true)
                return
            }
            playSuccessSoundIfEnabled()
            showOverlayFlash(
                title: basketToastTitle(
                    title: title,
                    count: count,
                    attachments: snapshot.attachmentCount,
                    images: imageCount,
                    files: fileCount
                ),
                subtitle: "仅含附件，已复制附件路径清单，直接 ⌘V",
                isError: false
            )
            clearDeliveredBasketEntries(entryIDs)
            return
        }

        let startPrivacyVer = privacyPolicyVersion
        Task { [weak self] in
            guard let self else { return }
            guard self.deliveryGeneration == myDeliveryGen, self.privacyPolicyVersion == startPrivacyVer else { return }
            do {
                let targetURL: URL
                if excluded || hasMixedSources {
                    guard let ephemeralURL = Self.materializeEphemeralExport(
                        draft: draft,
                        exportRoot: self.settings.exportDirectoryURL,
                        redaction: redaction,
                        uniqueSuffix: true
                    ) else {
                        self.showOverlayFlash(title: "保存发送篮失败", subtitle: "无法写入临时导出文件", isError: true)
                        return
                    }
                    targetURL = ephemeralURL
                } else {
                    targetURL = try await self.archiveDraft(draft).summary.fileURL
                    self.refreshExportedChatsAsync()
                }
                guard self.deliveryGeneration == myDeliveryGen, self.privacyPolicyVersion == startPrivacyVer else { return }
                let ref = CodexDeliveryHelper.codexReference(for: targetURL)
                guard self.copyToPasteboard(ref) else {
                    self.showOverlayFlash(title: "写入剪贴板失败", subtitle: "发送篮内容已保留，请重试", isError: true)
                    return
                }
                self.playSuccessSoundIfEnabled()
                self.showOverlayFlash(
                    title: "已复制 @路径「\(title)」· \(count) 条",
                    subtitle: (excluded || hasMixedSources) ? "已临时导出（未写入正式归档），直接 ⌘V" : "已写入剪贴板，切去 Agent 直接 ⌘V",
                    isError: false
                )
                self.clearDeliveredBasketEntries(entryIDs)
            } catch {
                self.showOverlayFlash(title: "保存发送篮失败", subtitle: error.localizedDescription, isError: true)
            }
        }
    }

    /// Explicit, menu-only action: archives the basket (unless excluded or mixed-source), copies the bundle
    /// as a fallback (aborting cleanly if clipboard write fails), then opens `codex://`.
    func openBasketInCodexDeepLink() {
        if clipboardWatcher.basket.purgeIfStale() {
            syncBasketState()
        }
        let redaction = settings.defaultRedaction
        guard let snapshot = clipboardWatcher.exportBasketSnapshot(redaction: redaction),
              !snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showOverlayFlash(title: "发送篮还是空的", subtitle: "在微信里多选消息按 ⌘C 即可收入", isError: true)
            return
        }
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        let startPrivacyVer = privacyPolicyVersion
        let basket = clipboardWatcher.basket
        let title = basket.inferredChatTitle
        let entryIDs = basket.entries.map(\.id)
        let entryTitles = basket.entries.compactMap(\.inferredTitle)
        let draft = basket.toDraft()
        let bundleText = snapshot.text
        let excluded = isExcludedTitle(title) || entryTitles.contains(where: { isExcludedTitle($0) })
        let distinctExplicitTitles = Set(
            entryTitles
                .map { TextSanitizer.normalizeTitle($0).lowercased() }
                .filter { !$0.isEmpty }
        )
        let hasMixedSources = distinctExplicitTitles.count > 1
        guard copyToPasteboard(bundleText) else {
            showOverlayFlash(title: "写入剪贴板失败", subtitle: "发送篮内容已保留，请重试", isError: true)
            return
        }

        Task { [weak self] in
            guard let self else { return }
            var savedURL: URL? = nil
            if let draft {
                if excluded || hasMixedSources {
                    savedURL = Self.materializeEphemeralExport(
                        draft: draft,
                        exportRoot: self.settings.exportDirectoryURL,
                        redaction: redaction,
                        uniqueSuffix: true
                    )
                } else {
                    savedURL = try? await self.archiveDraft(draft).summary.fileURL
                    self.refreshExportedChatsAsync()
                }
            }
            guard self.deliveryGeneration == myDeliveryGen, self.privacyPolicyVersion == startPrivacyVer else { return }
            self.clearDeliveredBasketEntries(entryIDs)
            self.openCodexDeepLink(fileURL: savedURL, bundleText: bundleText, title: title)
        }
    }

    // MARK: - `⌥⇧C` Grab Current Chat (Copy-Only)

    /// Stops an in-progress upward scroll backfill immediately while still copying everything captured so far.
    func cancelCurrentChatGrab() {
        collector.cancelActiveBackfill()
    }

    /// `⌥⇧C` / dock primary action. Always grabs the current WeChat chat by default (`ignoreBasket: true`)
    /// so passive `⌘C` items sitting in the capture basket NEVER hijack the `⌥⇧C` shortcut.
    func grabCurrentChatAndCopy(asFileRef: Bool = false, ignoreBasket: Bool = true) {
        guard !isGrabbingCurrentChat else { return }
        if !ignoreBasket {
            if clipboardWatcher.basket.purgeIfStale() {
                syncBasketState()
            }
            if !clipboardWatcher.basket.isEmpty {
                copyBasketToClipboard(asFileRef: asFileRef)
                return
            }
        }
        isGrabbingCurrentChat = true
        grabProgressLabel = "抓取中…"
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        let startPrivacyVer = privacyPolicyVersion
        let myPID = ProcessInfo.processInfo.processIdentifier
        let originatingApp: NSRunningApplication? = {
            guard let front = NSWorkspace.shared.frontmostApplication,
                  front.processIdentifier != myPID,
                  front.bundleIdentifier != CaptureBoundary.chatBundleID else {
                return nil
            }
            return front
        }()
        onDockStateChanged?()

        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isGrabbingCurrentChat = false
                self.grabProgressLabel = ""
                self.onDockStateChanged?()
            }

            let snapshot = self.settings
            let repo = self.unifiedRepository

            var activatedWeChatDuringGrab = false
            // Always attempt live ScreenCaptureKit capture on explicit user click even if
            // `CGPreflightScreenCaptureAccess()` returned a stale process-cached `false`.
            let captureResult = await self.collector.captureCurrentSessionResultToScope(
                scope: snapshot.quickCopyScope,
                storedMessagesProvider: { recognizedTitle in
                    await Task.detached(priority: .userInitiated) {
                        guard let found = repo.findSessionExact(matchingTitle: recognizedTitle, settings: snapshot) else { return [] }
                        return repo.loadMessages(for: found, settings: snapshot, scope: .all)
                    }.value
                },
                allowLivePermissionProbe: true,
                setClipboardSuppressed: { [weak self] suppressed in
                    self?.clipboardWatcher.setInternalCopySuppressed(suppressed)
                },
                markSelfClipboardWrite: { [weak self] changeCount in
                    self?.clipboardWatcher.markSelfClipboardWrite(changeCount: changeCount)
                },
                onWeChatActivated: {
                    activatedWeChatDuringGrab = true
                },
                onProgress: { [weak self] prog in
                    guard let self else { return }
                    if let statusText = prog.statusText, !statusText.isEmpty {
                        self.grabProgressLabel = statusText
                    } else if prog.stepIndex > 0 {
                        self.grabProgressLabel = "上滚 \(prog.capturedCount)/\(prog.targetShortLabel)"
                    } else {
                        self.grabProgressLabel = "抓取 \(prog.capturedCount) 条…"
                    }
                    self.onDockStateChanged?()
                }
            )
            // Sync live ScreenCaptureKit verification immediately so the dock's orange warning triangle
            // disappears right away if the live probe succeeded despite stale CG preflight state.
            let latestPermissions = self.refreshPermissions()

            let backfill: GrabBackfillResult?
            let captureFailure: GrabCaptureFailure?
            switch captureResult {
            case let .success(result):
                backfill = result
                captureFailure = nil
            case let .failure(failure):
                backfill = nil
                captureFailure = failure
            }

            // If we activated WeChat solely to scroll from an editor/Codex shortcut (`⌥⇧C`), smoothly
            // return focus to the originating app (even if capture failed) ONLY while WeChat is STILL
            // frontmost — never stealing focus if the user switched to a third app!
            if let orig = originatingApp,
               !orig.isTerminated,
               activatedWeChatDuringGrab,
               NSWorkspace.shared.frontmostApplication?.bundleIdentifier == CaptureBoundary.chatBundleID,
               backfill?.stopReason != .userIntervened,
               backfill?.stopReason != .windowLost
            {
                orig.activate()
            }

            self.collector.refreshCurrentWeChatWindowTitle()

            // Fail closed with an accurate, actionable failure toast when live capture fails.
            guard let backfill else {
                let failureKind = captureFailure?.toastKind ?? .noReadableMessages
                switch failureKind {
                case .screenRecordingDenied:
                    self.lastDiagnosticErrorCode = .screenRecordingDenied
                case .noWeChatWindow:
                    self.lastDiagnosticErrorCode = .noWeChatWindow
                case .sessionUnavailable:
                    self.lastDiagnosticErrorCode = .sessionUnavailable
                case .noReadableMessages:
                    self.lastDiagnosticErrorCode = .noReadableMessages
                }
                let spec = DockPermissionPolicy.captureFailureToast(
                    for: failureKind,
                    status: latestPermissions
                )
                self.showOverlayFlash(
                    title: spec.title,
                    subtitle: spec.subtitle,
                    style: spec.style,
                    durationSeconds: spec.durationSeconds
                )
                return
            }

            self.lastDiagnosticErrorCode = nil

            let usedFallbackTitle = backfill.usedFallbackTitle
            let title = backfill.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                self.showNoCurrentChatToast()
                return
            }

            // Re-read live privacy/redaction settings right before merge/persist so tightening redaction
            // or adding an exclusion mid-grab is ALWAYS honored.
            let liveSettings = self.settings
            let effectiveRedaction = liveSettings.defaultRedaction

            // Ephemeral fallback captures (e.g. pure-emoji contact headers with no OCR text) MUST NEVER
            // read or merge with an on-disk archive so distinct untitled contacts cannot mix.
            let (summary, stored): (ExportedChatSummary?, [ChatMessage])
            if usedFallbackTitle {
                (summary, stored) = (nil, [])
            } else {
                (summary, stored) = await Task.detached(priority: .userInitiated) { () -> (ExportedChatSummary?, [ChatMessage]) in
                    guard let found = repo.findSessionExact(matchingTitle: title, settings: liveSettings) else { return (nil, []) }
                    if found.origin == .localArchive,
                       MarkdownExporter.isSafeChatArchiveFile(found.fileURL, in: liveSettings.exportDirectoryURL),
                       let rawDraft = MarkdownExporter().loadDraft(fromArchivedFile: found.fileURL)
                    {
                        return (found, rawDraft.messages)
                    }
                    let msgs = repo.loadMessages(for: found, settings: liveSettings, scope: .all)
                    return (found, msgs)
                }.value
            }

            let displayTitle = summary?.title ?? title
            // Preserve unbridged gap markers in `freshRaw` so `isScopeSatisfied`, `mergeChronologicalMessagesWithAlignedFresh`,
            // and rendered Markdown NEVER erase a jump boundary or inherit a pre-gap timestamp onto post-gap messages.
            let freshRaw = backfill.messages
            let freshHasRealMessages = freshRaw.contains { !$0.isGapMarker }
            let storedHasRealMessages = stored.contains { !$0.isGapMarker }
            let freshAuthoritativeForCopy = freshHasRealMessages
                && !(snapshot.quickCopyScope == .all && storedHasRealMessages)
                && (
                    AmbientWeChatCollector.isScopeSatisfied(scope: snapshot.quickCopyScope, messages: freshRaw)
                    || backfill.stopReason == .reachedTop
                )
            let mergeOutcome = MarkdownExporter.mergeChronologicalMessagesWithAlignedFresh(
                stored: stored,
                fresh: freshRaw,
                redaction: effectiveRedaction
            )
            let mergedAll = mergeOutcome.merged
            let finalMessages: [ChatMessage]
            if freshAuthoritativeForCopy {
                finalMessages = Self.applyScope(snapshot.quickCopyScope, to: mergeOutcome.alignedFresh)
            } else {
                finalMessages = Self.applyScope(snapshot.quickCopyScope, to: mergedAll)
            }
            guard finalMessages.contains(where: { !$0.isGapMarker }) else {
                if freshHasRealMessages && (snapshot.quickCopyScope == .today || snapshot.quickCopyScope == .last7Days) {
                    self.showOverlayFlash(
                        title: "「\(displayTitle)」在\(snapshot.quickCopyScope.displayLabel)内暂无消息",
                        subtitle: "未修改剪贴板，可切换为「30 条」或「全部」后重试",
                        style: .warning,
                        durationSeconds: 2.6
                    )
                } else {
                    self.showNoCurrentChatToast()
                }
                return
            }

            // Abort if a newer explicit copy or privacy/source setting change happened while we were scrolling.
            guard self.deliveryGeneration == myDeliveryGen else { return }
            if self.privacyPolicyVersion != startPrivacyVer {
                self.showOverlayFlash(
                    title: "隐私或数据源设置已变更",
                    subtitle: "已中止本次旧抓取交付，未修改剪贴板，请重试",
                    style: .warning,
                    durationSeconds: 2.6
                )
                return
            }

            let hasArchiveUpgrade: Bool = {
                if mergedAll.count != stored.count { return true }
                for (a, b) in zip(mergedAll, stored) {
                    if a.text != b.text || a.sharedURL != b.sharedURL || a.sender != b.sender || a.timeLabel != b.timeLabel {
                        return true
                    }
                }
                return false
            }()

            // Persist named chats (epoch- and forget-checked using canonical sessionKey/raw title so a delete/exclude
            // during bottom-seek or backfill can NEVER resurrect them); keep untitled fallback captures ephemeral.
            var savedFileURL: URL? = nil
            let epochNow = await self.archiveCoordinator.currentEpoch(forTitle: title, sessionKey: summary?.sessionKey)
            guard self.deliveryGeneration == myDeliveryGen else { return }
            if self.privacyPolicyVersion != startPrivacyVer {
                self.showOverlayFlash(
                    title: "隐私或数据源设置已变更",
                    subtitle: "已中止本次旧抓取交付，未写入文件或剪贴板，请重试",
                    style: .warning,
                    durationSeconds: 2.6
                )
                return
            }
            let deletedOrExcludedMidGrab = backfill.wasForgottenDuringCapture
                || (!usedFallbackTitle && epochNow != backfill.initialEpoch)
                || self.settings.isSessionExcluded(title: title, sessionKey: summary?.sessionKey)
            let scope = snapshot.quickCopyScope

            if !usedFallbackTitle && !deletedOrExcludedMidGrab {
                if let summary, summary.origin == .localArchive, !hasArchiveUpgrade,
                   FileManager.default.fileExists(atPath: summary.fileURL.path),
                   summary.satisfiesRedaction(effectiveRedaction)
                {
                    savedFileURL = summary.fileURL
                } else {
                    let draft = ChatSessionDraft(
                        title: title,
                        isGroup: backfill.isGroup || (summary?.isGroup ?? false),
                        source: .ambientOCR,
                        messages: mergedAll,
                        sessionKey: summary?.sessionKey ?? MarkdownExporter.computeSessionKey(forRawTitle: title)
                    )
                    savedFileURL = try? await self.archiveCoordinator.exportExplicit(
                        draft: draft,
                        to: liveSettings.exportDirectoryURL,
                        redaction: effectiveRedaction,
                        mergeExisting: liveSettings.mergeExistingSession,
                        pushRawMemory: liveSettings.rawMemorySyncEnabled,
                        rawMemoryEndpoint: liveSettings.rawMemoryEndpoint,
                        expectedEpoch: backfill.initialEpoch
                    ).summary.fileURL
                    self.refreshExportedChatsAsync()
                }
            }

            guard self.deliveryGeneration == myDeliveryGen else { return }
            if self.privacyPolicyVersion != startPrivacyVer {
                self.showOverlayFlash(
                    title: "隐私或数据源设置已变更",
                    subtitle: "已中止本次旧抓取交付，未修改剪贴板，请重试",
                    style: .warning,
                    durationSeconds: 2.6
                )
                return
            }

            // Only `.all` may point directly at the cumulative full-history archive (`chats/*.md`).
            // Every bounded scope (`.last30`, `.last50`, `.last100`, `.today`, `.last7Days`), as well as
            // untitled or deleted-mid-grab captures, materializes a dedicated scoped snapshot containing
            // strictly `finalMessages` so `@path` NEVER leaks full historical chat files!
            let linkAction = DeliveryFileLinkPolicy.resolveAction(
                scope: scope,
                hasSafeLocalArchive: savedFileURL != nil,
                isUntitledOrExcluded: usedFallbackTitle || deletedOrExcludedMidGrab,
                requireFileRef: asFileRef
            )
            let deliveryFileURL: URL?
            switch linkAction {
            case .linkFullArchive:
                deliveryFileURL = savedFileURL
            case .materializeScopedSnapshot:
                let scopedDraft = ChatSessionDraft(
                    title: (usedFallbackTitle || deletedOrExcludedMidGrab) ? displayTitle : title,
                    isGroup: backfill.isGroup || (summary?.isGroup ?? false),
                    source: .ambientOCR,
                    messages: finalMessages,
                    sourceDetail: scope == .all ? nil : scope.displayLabel
                )
                deliveryFileURL = Self.materializeEphemeralExport(
                    draft: scopedDraft,
                    exportRoot: liveSettings.exportDirectoryURL,
                    redaction: effectiveRedaction,
                    uniqueSuffix: true
                )
            case .omitFileLink:
                deliveryFileURL = nil
            }

            let skippedMedia = backfill.skippedMediaCount
            let finalNonGapCount = finalMessages.filter { !$0.isGapMarker }.count
            let capturedImages = finalMessages.filter { !$0.isGapMarker && $0.text.hasPrefix("[图片] @") }.count
            let origImages = min(
                capturedImages,
                finalMessages.filter { !$0.isGapMarker && $0.text.contains("/attachments/orig_") }.count
            )
            let enrichedLinks = min(
                backfill.enrichedLinkCount,
                finalMessages.filter { !$0.isGapMarker && $0.sharedURL != nil }.count
            )
            var richParts: [String] = []
            if capturedImages > 0 {
                richParts.append(origImages > 0 ? "含 \(capturedImages) 张图（\(origImages) 张原图）" : "含 \(capturedImages) 张图")
            }
            if enrichedLinks > 0 {
                richParts.append("\(enrichedLinks) 条卡片链接")
            }

            let stopReason = backfill.stopReason
            let scopeSatisfied = AmbientWeChatCollector.isScopeSatisfied(
                scope: scope,
                messages: freshAuthoritativeForCopy ? freshRaw : mergedAll
            )

            if asFileRef {
                guard let fileURL = deliveryFileURL else {
                    self.showOverlayFlash(title: "保存当前会话失败", subtitle: "无法写入归档文件", isError: true)
                    return
                }
                let ref = CodexDeliveryHelper.codexReference(for: fileURL)
                guard self.copyToPasteboard(ref) else {
                    self.showOverlayFlash(title: "写入剪贴板失败", subtitle: "请重试复制当前会话 @路径", isError: true)
                    return
                }
                self.playSuccessSoundIfEnabled()
                let isPartialRef = (stopReason == .missingAccessibility || stopReason == .windowLost || stopReason == .userIntervened || stopReason == .cancelled || stopReason == .reachedStepLimit)
                let refSub: String
                if stopReason == .missingAccessibility {
                    refSub = "仅抓取当前屏 · 开启「辅助功能」即可自动上滚抓齐"
                } else if !richParts.isEmpty {
                    refSub = "\(richParts.joined(separator: " · ")) · 已写入 @路径，不切换窗口"
                } else if skippedMedia > 0 && !liveSettings.captureImagesInOCR {
                    refSub = "已跳过图片（可在设置开启「附带聊天图片」）"
                } else if scope != .all {
                    refSub = "已导出\(scope.displayLabel)范围 Markdown，不切换当前窗口"
                } else {
                    refSub = "已写入剪贴板，不切换当前窗口"
                }
                self.showOverlayFlash(
                    title: "已复制当前会话 @路径「\(displayTitle)」· \(finalNonGapCount) 条",
                    subtitle: refSub,
                    style: isPartialRef ? .warning : .success,
                    durationSeconds: isPartialRef ? 3.0 : 2.2
                )
                return
            }

            let bundle = CodexDeliveryHelper.formatClipboardBundle(
                title: displayTitle,
                messages: finalMessages,
                archiveFileURL: deliveryFileURL,
                redaction: effectiveRedaction
            )
            guard self.copyToPasteboard(bundle.text) else {
                self.showOverlayFlash(title: "写入剪贴板失败", subtitle: "未能复制当前会话，请重试", isError: true)
                return
            }
            self.playSuccessSoundIfEnabled()

            let defaultSub: String
            if !richParts.isEmpty {
                let tail = deliveryFileURL != nil ? "已附 @文件地址，直接 ⌘V 给 Agent" : "已写入剪贴板，直接 ⌘V 给 Agent"
                defaultSub = "\(richParts.joined(separator: " · ")) · \(tail)"
            } else if skippedMedia > 0 && !liveSettings.captureImagesInOCR {
                defaultSub = "已跳过图片（可在设置开启「附带聊天图片」）"
            } else if deliveryFileURL != nil {
                defaultSub = "已附带 @文件地址，直接 ⌘V 给 Agent"
            } else {
                defaultSub = "已写入剪贴板，不切换当前窗口"
            }
            let toastTitle: String
            let toastSubtitle: String
            let toastStyle: ToastOverlayStyle
            let toastDuration: Double
            switch stopReason {
            case .missingAccessibility:
                toastTitle = scopeSatisfied
                    ? "已复制「\(displayTitle)」· \(finalMessages.count) 条（仅当前屏）"
                    : "已复制 \(finalMessages.count) 条（仅当前屏）· 未满 \(scope.shortLabel)"
                toastSubtitle = "点贴窗条右侧「···」或设置页开启「辅助功能」即可自动向上补滚抓齐"
                toastStyle = .warning
                toastDuration = 3.5
            case .reachedStepLimit:
                toastTitle = "已复制「\(displayTitle)」· \(finalMessages.count) 条（已达单次上滚上限）"
                toastSubtitle = defaultSub
                toastStyle = .warning
                toastDuration = 3.0
            case .reachedTop where !scopeSatisfied:
                toastTitle = "已复制「\(displayTitle)」全部 \(finalMessages.count) 条（已到顶部）"
                toastSubtitle = defaultSub
                toastStyle = .success
                toastDuration = 2.2
            case .userIntervened, .cancelled:
                toastTitle = "已停止并复制「\(displayTitle)」· \(finalMessages.count) 条"
                toastSubtitle = defaultSub
                toastStyle = .warning
                toastDuration = 2.5
            case .windowLost:
                toastTitle = "已复制「\(displayTitle)」· \(finalMessages.count) 条（微信失焦或已切会话）"
                toastSubtitle = defaultSub
                toastStyle = .warning
                toastDuration = 2.8
            default:
                let scrollNote = backfill.scrolledSteps > 0 ? "（自动上滚 \(backfill.scrolledSteps) 屏）" : ""
                toastTitle = "已复制当前会话「\(displayTitle)」· \(finalMessages.count) 条\(scrollNote)"
                toastSubtitle = defaultSub
                toastStyle = .success
                toastDuration = 2.2
            }
            self.showOverlayFlash(
                title: toastTitle,
                subtitle: toastSubtitle,
                style: toastStyle,
                durationSeconds: toastDuration
            )
        }
    }

    func setQuickCopyScope(_ scope: CopyMessageScope) {
        guard settings.quickCopyScope != scope else { return }
        var next = settings
        next.quickCopyScope = scope
        saveSettings(next, refreshChats: false)
    }

    private func showNoCurrentChatToast() {
        let spec = DockPermissionPolicy.noCurrentChatToast(for: refreshPermissions())
        showOverlayFlash(
            title: spec.title,
            subtitle: spec.subtitle,
            style: spec.style,
            durationSeconds: spec.durationSeconds
        )
    }

    // MARK: - Instant Copy From Any Source (Local / Raw Memory / External)

    func copyChatInstant(
        _ summary: ExportedChatSummary,
        scope: CopyMessageScope? = nil,
        forceFileRef: Bool = false
    ) {
        guard Self.isSummaryWithinCurrentSources(summary, settings: settings) else {
            showToast("「\(summary.title)」所属来源已切换或移除，请刷新列表", isError: true)
            refreshExportedChatsAsync()
            return
        }
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        let startPrivacyVer = privacyPolicyVersion
        let effectiveScope = scope ?? settings.quickCopyScope
        let isDateBounded = (effectiveScope == .today || effectiveScope == .last7Days)
        let useFileRef = forceFileRef || (settings.clipboardOutputMode == .codexFileRef && scope == nil)

        if useFileRef {
            // Only `.all` may ever link the cumulative full-history local archive directly.
            // Every bounded scope (`.last30`, `.last50`, `.last100`, `.today`, `.last7Days`) MUST load
            // strictly `effectiveScope` messages and materialize a dedicated scoped snapshot!
            let localArchiveSafe = summary.origin == .localArchive
                && FileManager.default.fileExists(atPath: summary.fileURL.path)
                && summary.satisfiesRedaction(settings.defaultRedaction)
            let linkAction = DeliveryFileLinkPolicy.resolveAction(
                scope: effectiveScope,
                hasSafeLocalArchive: localArchiveSafe,
                isUntitledOrExcluded: false,
                requireFileRef: true
            )
            if linkAction == .linkFullArchive {
                let ref = CodexDeliveryHelper.codexReference(for: summary.fileURL)
                guard copyToPasteboard(ref) else {
                    showOverlayFlash(title: "写入剪贴板失败", subtitle: "未能复制 @路径，请重试", isError: true)
                    return
                }
                playSuccessSoundIfEnabled()
                showToast("已复制 \(ref) 给 Agent")
                showOverlayFlash(
                    title: "已复制 @路径「\(summary.title)」",
                    subtitle: "已写入剪贴板，切去 Agent 直接 ⌘V",
                    isError: false
                )
                return
            }
            let snapshot = settings
            let repo = unifiedRepository
            Task { [weak self] in
                enum LoadOutcome: Sendable {
                    case messages([ChatMessage])
                    case emptyForScope
                    case failed
                }
                // Phase 1: strictly read-only background load (NEVER write to disk before re-verifying generation & privacy!).
                let loadOutcome = await Task.detached(priority: .userInitiated) { () -> LoadOutcome in
                    let scopedMsgs = repo.loadMessages(
                        for: summary,
                        settings: snapshot,
                        scope: effectiveScope,
                        limit: effectiveScope == .all ? Self.materializeMessageLimit : nil
                    ).filter { !$0.isGapMarker }
                    if scopedMsgs.isEmpty {
                        if isDateBounded {
                            let anyMsgs = repo.loadMessages(for: summary, settings: snapshot, scope: .all)
                                .filter { !$0.isGapMarker }
                            return anyMsgs.isEmpty ? .failed : .emptyForScope
                        }
                        return .failed
                    }
                    return .messages(scopedMsgs)
                }.value
                guard let self, self.deliveryGeneration == myDeliveryGen else { return }
                guard self.privacyPolicyVersion == startPrivacyVer else {
                    self.showOverlayFlash(title: "隐私或数据源设置已变更", subtitle: "已中止旧复制任务，未写入文件或剪贴板，请重试", style: .warning)
                    return
                }
                switch loadOutcome {
                case .emptyForScope:
                    let title = "「\(summary.title)」在\(effectiveScope.displayLabel)内暂无消息"
                    self.showToast(title, isError: false)
                    self.showOverlayFlash(
                        title: title,
                        subtitle: "未修改剪贴板，可切换为「30 条」或「全部」后再复制",
                        style: .warning,
                        durationSeconds: 2.6
                    )
                    return
                case .failed:
                    self.showToast("无法读取「\(summary.title)」", isError: true)
                    self.showOverlayFlash(title: "无法读取「\(summary.title)」", subtitle: "该来源暂时没有可读消息", isError: true)
                    return
                case let .messages(msgs):
                    let draft = ChatSessionDraft(
                        title: summary.title,
                        isGroup: summary.isGroup,
                        source: summary.source,
                        messages: msgs,
                        sourceDetail: effectiveScope == .all ? summary.origin.displayName : effectiveScope.displayLabel
                    )
                    guard let fileURL = Self.materializeEphemeralExport(
                        draft: draft,
                        exportRoot: snapshot.exportDirectoryURL,
                        redaction: snapshot.defaultRedaction,
                        uniqueSuffix: true
                    ) else {
                        self.showToast("无法导出「\(summary.title)」", isError: true)
                        self.showOverlayFlash(title: "无法导出「\(summary.title)」", subtitle: "未能生成本地 Markdown 副本", isError: true)
                        return
                    }
                    let ref = CodexDeliveryHelper.codexReference(for: fileURL)
                    guard self.copyToPasteboard(ref) else {
                        self.showOverlayFlash(title: "写入剪贴板失败", subtitle: "未能复制 @路径，请重试", isError: true)
                        return
                    }
                    self.playSuccessSoundIfEnabled()
                    self.showToast("已生成并复制 \(ref) 给 Agent")
                    self.showOverlayFlash(
                        title: "已复制 @路径「\(summary.title)」",
                        subtitle: effectiveScope != .all
                            ? "已导出\(effectiveScope.displayLabel)范围 Markdown，直接 ⌘V"
                            : "已从\(summary.origin.displayName)生成本地 Markdown，直接 ⌘V",
                        isError: false
                    )
                }
            }
            return
        }

        let snapshot = settings
        let repo = unifiedRepository
        Task { [weak self] in
            enum LoadOutcome: Sendable {
                case loaded(messages: [ChatMessage], safeToLinkFullArchive: Bool)
                case emptyForScope
                case readFailed
            }
            // Phase 1: strictly read-only background load (NEVER write files before verifying generation & privacy on MainActor!).
            let outcome = await Task.detached(priority: .userInitiated) { () -> LoadOutcome in
                let msgs = repo.loadMessages(for: summary, settings: snapshot, scope: effectiveScope)
                    .filter { !$0.isGapMarker }
                if msgs.isEmpty {
                    if isDateBounded {
                        let anyMsgs = repo.loadMessages(for: summary, settings: snapshot, scope: .all)
                            .filter { !$0.isGapMarker }
                        if !anyMsgs.isEmpty {
                            return .emptyForScope
                        }
                    }
                    return .readFailed
                }
                let localArchiveSafe = summary.origin == .localArchive
                    && Self.isSummaryWithinCurrentSources(summary, settings: snapshot)
                    && FileManager.default.fileExists(atPath: summary.fileURL.path)
                    && summary.satisfiesRedaction(snapshot.defaultRedaction)
                return .loaded(messages: msgs, safeToLinkFullArchive: localArchiveSafe)
            }.value
            guard let self, self.deliveryGeneration == myDeliveryGen else { return }
            guard self.privacyPolicyVersion == startPrivacyVer else {
                self.showOverlayFlash(title: "隐私或数据源设置已变更", subtitle: "已中止旧复制任务，请重试", style: .warning)
                return
            }
            switch outcome {
            case .emptyForScope:
                let title = "「\(summary.title)」在\(effectiveScope.displayLabel)内暂无消息"
                self.showToast(title, isError: false)
                self.showOverlayFlash(
                    title: title,
                    subtitle: "未修改剪贴板，可切换为「30 条」或「全部」后再复制",
                    style: .warning,
                    durationSeconds: 2.6
                )
                return
            case .readFailed:
                self.showToast("无法读取「\(summary.title)」", isError: true)
                self.showOverlayFlash(title: "无法读取「\(summary.title)」", subtitle: "未复制任何内容", isError: true)
                return
            case let .loaded(msgs, safeToLinkFullArchive):
                let linkAction = DeliveryFileLinkPolicy.resolveAction(
                    scope: effectiveScope,
                    hasSafeLocalArchive: safeToLinkFullArchive,
                    isUntitledOrExcluded: false,
                    requireFileRef: false
                )
                let fileURL: URL?
                switch linkAction {
                case .linkFullArchive:
                    fileURL = summary.fileURL
                case .materializeScopedSnapshot:
                    let scopedDraft = ChatSessionDraft(
                        title: summary.title,
                        isGroup: summary.isGroup,
                        source: summary.source,
                        messages: msgs,
                        sourceDetail: effectiveScope == .all ? summary.origin.displayName : effectiveScope.displayLabel
                    )
                    fileURL = Self.materializeEphemeralExport(
                        draft: scopedDraft,
                        exportRoot: snapshot.exportDirectoryURL,
                        redaction: snapshot.defaultRedaction,
                        uniqueSuffix: true
                    )
                case .omitFileLink:
                    fileURL = nil
                }
                let bundle = CodexDeliveryHelper.formatClipboardBundle(
                    title: summary.title,
                    messages: msgs,
                    archiveFileURL: fileURL,
                    redaction: snapshot.defaultRedaction
                )
                guard self.copyToPasteboard(bundle.text) else {
                    self.showOverlayFlash(title: "写入剪贴板失败", subtitle: "未能复制「\(summary.title)」，请重试", isError: true)
                    return
                }
                self.playSuccessSoundIfEnabled()
                let title = "已复制「\(summary.title)」\(effectiveScope.displayLabel)（\(msgs.count) 条）"
                let sub = snapshot.defaultRedaction.enabled
                    ? "已自动脱敏 · 已写入剪贴板，不切换当前窗口"
                    : "已写入剪贴板，不切换当前窗口"
                self.showToast("\(title) · 直接 ⌘V")
                self.showOverlayFlash(title: title, subtitle: sub, isError: false)
            }
        }
    }

    /// Explicit, menu-only action: copies the bundle as a fallback, then opens the chat in Codex via `codex://`.
    func openChatInCodexDeepLink(_ summary: ExportedChatSummary, scope: CopyMessageScope? = nil) {
        guard Self.isSummaryWithinCurrentSources(summary, settings: settings) else {
            showToast("「\(summary.title)」所属来源已切换或移除，请刷新列表", isError: true)
            refreshExportedChatsAsync()
            return
        }
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        let startPrivacyVer = privacyPolicyVersion
        let effectiveScope = scope ?? settings.quickCopyScope
        let isDateBounded = (effectiveScope == .today || effectiveScope == .last7Days)
        let snapshot = settings
        let repo = unifiedRepository
        Task { [weak self] in
            // Phase 1: strictly read-only load in background (NEVER write to disk before re-verifying generation & privacy!).
            let msgs = await Task.detached(priority: .userInitiated) { () -> [ChatMessage] in
                repo.loadMessages(for: summary, settings: snapshot, scope: effectiveScope)
                    .filter { !$0.isGapMarker }
            }.value
            guard let self, self.deliveryGeneration == myDeliveryGen else { return }
            guard self.privacyPolicyVersion == startPrivacyVer else {
                self.showOverlayFlash(title: "隐私或数据源设置已变更", subtitle: "已中止旧发送任务，未写入文件或剪贴板，请重试", style: .warning)
                return
            }
            guard !msgs.isEmpty else {
                self.showOverlayFlash(
                    title: isDateBounded
                        ? "「\(summary.title)」在\(effectiveScope.displayLabel)内暂无消息"
                        : "无法读取「\(summary.title)」",
                    subtitle: "未打开 Codex",
                    style: isDateBounded ? .warning : .error
                )
                return
            }
            let localArchiveSafe = summary.origin == .localArchive
                && FileManager.default.fileExists(atPath: summary.fileURL.path)
                && summary.satisfiesRedaction(snapshot.defaultRedaction)
            let linkAction = DeliveryFileLinkPolicy.resolveAction(
                scope: effectiveScope,
                hasSafeLocalArchive: localArchiveSafe,
                isUntitledOrExcluded: false,
                requireFileRef: true
            )
            let fileURL: URL?
            if linkAction == .linkFullArchive {
                fileURL = summary.fileURL
            } else {
                let scopedDraft = ChatSessionDraft(
                    title: summary.title,
                    isGroup: summary.isGroup,
                    source: summary.source,
                    messages: msgs,
                    sourceDetail: effectiveScope == .all ? summary.origin.displayName : effectiveScope.displayLabel
                )
                fileURL = Self.materializeEphemeralExport(
                    draft: scopedDraft,
                    exportRoot: snapshot.exportDirectoryURL,
                    redaction: snapshot.defaultRedaction,
                    uniqueSuffix: true
                )
            }
            let bundle = CodexDeliveryHelper.formatClipboardBundle(
                title: summary.title,
                messages: msgs,
                archiveFileURL: fileURL,
                redaction: snapshot.defaultRedaction
            )
            guard self.copyToPasteboard(bundle.text) else {
                self.showOverlayFlash(title: "写入剪贴板失败", subtitle: "未打开 Codex，请重试", isError: true)
                return
            }
            self.openCodexDeepLink(fileURL: fileURL, bundleText: bundle.text, title: summary.title)
        }
    }

    private func openCodexDeepLink(fileURL: URL?, bundleText: String, title: String) {
        guard let url = CodexDeliveryHelper.codexDeepLinkURL(
            fileURL: fileURL,
            promptPrefix: Self.codexDeepLinkPrompt,
            inlineSnippet: bundleText
        ) else {
            showOverlayFlash(title: "无法生成 Codex 链接", subtitle: "内容已复制到剪贴板，可手动 ⌘V", isError: true)
            return
        }
        if NSWorkspace.shared.open(url) {
            playSuccessSoundIfEnabled()
            showOverlayFlash(title: "已在 Codex 中打开「\(title)」", subtitle: "正文也已复制到剪贴板作为兜底", isError: false)
        } else {
            showOverlayFlash(title: "未找到 Codex", subtitle: "内容已复制到剪贴板，可手动 ⌘V", isError: true)
        }
    }

    // MARK: - Exclusion & Deletion (Local Archive Only)

    func excludeChat(_ summary: ExportedChatSummary, alsoDeleteFile: Bool = false) {
        var next = settings
        let norm = TextSanitizer.normalizeTitle(summary.title).lowercased()
        let slug = summary.fileURL.deletingPathExtension().lastPathComponent
        let effectiveSessionKey = summary.sessionKey ?? MarkdownExporter.computeSessionKey(forRawTitle: summary.title)
        if !effectiveSessionKey.isEmpty && !next.excludedSessionKeys.contains(effectiveSessionKey) {
            next.excludedSessionKeys.append(effectiveSessionKey)
        }
        // Only add raw/non-placeholder titles to `excludedTitles` so blocking one redacted `[EMAIL_1]`
        // archive does NOT accidentally block every unrelated `[EMAIL_1]` contact via placeholder string!
        let isPlaceholderTitle = summary.title.contains("[") && summary.title.contains("_")
        if !isPlaceholderTitle,
           !next.excludedTitles.contains(where: { TextSanitizer.normalizeTitle($0).lowercased() == norm }) {
            next.excludedTitles.append(summary.title)
        }
        if !isPlaceholderTitle, summary.origin == .localArchive,
           !next.excludedTitles.contains(where: { TextSanitizer.safeFileSlug(for: $0).lowercased() == slug.lowercased() }) {
            next.excludedTitles.append(slug)
        }
        guard saveSettings(next, refreshChats: false) else { return }
        collector.forgetSession(title: summary.title, sessionKey: effectiveSessionKey)

        let coord = archiveCoordinator
        let root = settings.exportDirectoryURL
        let deleteLocal = alsoDeleteFile && summary.origin == .localArchive
        Task { [weak self] in
            if deleteLocal {
                do {
                    try await coord.deleteChat(
                        title: summary.title,
                        fileURL: summary.fileURL,
                        in: root,
                        sessionKey: effectiveSessionKey,
                        moveToTrash: true
                    )
                    self?.refreshExportedChatsAsync()
                    self?.showToast("已屏蔽「\(summary.title)」并将归档移到废纸篓")
                } catch {
                    self?.refreshExportedChatsAsync()
                    self?.showToast("已屏蔽「\(summary.title)」，但移到废纸篓失败：\(error.localizedDescription)", isError: true)
                }
            } else {
                _ = await coord.invalidate(title: summary.title, sessionKey: effectiveSessionKey)
                self?.refreshExportedChatsAsync()
                self?.showToast("已屏蔽「\(summary.title)」，后续不再收录（已保留历史文件）")
            }
        }
    }

    func removeExcludedSessionKey(_ key: String) {
        var next = settings
        next.excludedSessionKeys.removeAll { $0 == key }
        next.excludedTitles.removeAll { MarkdownExporter.computeSessionKey(forRawTitle: $0) == key }
        _ = saveSettings(next, refreshChats: false)
    }

    func clearExcludedSessionKeys() {
        guard !settings.excludedSessionKeys.isEmpty else { return }
        var next = settings
        next.excludedSessionKeys.removeAll()
        _ = saveSettings(next, refreshChats: false)
    }

    private func isExcludedTitle(_ title: String, sessionKey: String? = nil) -> Bool {
        settings.isSessionExcluded(title: title, sessionKey: sessionKey)
    }

    // MARK: - Secondary Zero-Permission Import (Clipboard Clean / File Drop)

    func cleanClipboardInstant() {
        let text: String
        switch WeChatClipboardWatcher.readSafePlainText(from: .general) {
        case .sensitiveBlocked:
            let title = "已跳过受保护的敏感剪贴板内容"
            let subtitle = "检测到密码管理器或 Vault 隐藏标记，已按隐私策略拒绝读取"
            showToast(title, isError: true)
            showOverlayFlash(title: title, subtitle: subtitle, isError: true, durationSeconds: 2.8)
            return
        case .empty:
            let title = "剪贴板里没有文本内容"
            showToast(title, isError: true)
            showOverlayFlash(title: title, subtitle: "请先在微信中复制聊天内容再重试", isError: true, durationSeconds: 2.4)
            return
        case let .text(raw):
            text = raw
        }
        do {
            let draft = try parser.parsePastedText(text, selfNames: settings.selfNames, source: .clipboardPaste)
            onClosePopover?()
            exportAndCopyDraftAsync(draft)
        } catch {
            showToast("剪贴板内容不像微信聊天记录：\(error.localizedDescription)", isError: true)
            showOverlayFlash(
                title: "剪贴板内容不像微信聊天记录",
                subtitle: error.localizedDescription,
                isError: true,
                durationSeconds: 2.8
            )
        }
    }

    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty, !isImportingFiles else { return }
        isImportingFiles = true
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        let startPrivacyVer = privacyPolicyVersion
        let selfNames = settings.selfNames
        let coord = archiveCoordinator

        Task { [weak self] in
            guard let self else { return }
            defer { self.isImportingFiles = false }
            do {
                let drafts = try await Task.detached(priority: .userInitiated) {
                    let bgParser = ClipboardAndFileParser()
                    return try bgParser.parseFiles(at: urls, selfNames: selfNames)
                }.value

                guard self.privacyPolicyVersion == startPrivacyVer else {
                    self.showOverlayFlash(
                        title: "隐私或目录设置已变更",
                        subtitle: "已中止本次导入，未写入归档或剪贴板，请重试",
                        style: .warning,
                        durationSeconds: 2.6
                    )
                    return
                }

                let liveSettings = self.settings
                let exportRoot = liveSettings.exportDirectoryURL
                let defaultRedaction = liveSettings.defaultRedaction
                let mergeExisting = liveSettings.mergeExistingSession
                let pushRawMemory = liveSettings.rawMemorySyncEnabled
                let rawMemoryEndpoint = liveSettings.rawMemoryEndpoint

                if drafts.count == 1, let single = drafts.first {
                    self.onClosePopover?()
                    self.exportAndCopyDraftAsync(
                        single,
                        existingDeliveryGen: myDeliveryGen,
                        existingPrivacyVer: startPrivacyVer
                    )
                    return
                }

                var totalAdded = 0
                for draft in drafts {
                    guard self.privacyPolicyVersion == startPrivacyVer else {
                        self.refreshExportedChatsAsync()
                        self.showOverlayFlash(
                            title: "隐私或目录设置已变更",
                            subtitle: "已中止剩余文件导入，未修改剪贴板",
                            style: .warning,
                            durationSeconds: 2.6
                        )
                        return
                    }
                    let res = try await coord.exportExplicit(
                        draft: draft,
                        to: exportRoot,
                        redaction: defaultRedaction,
                        mergeExisting: mergeExisting,
                        pushRawMemory: pushRawMemory,
                        rawMemoryEndpoint: rawMemoryEndpoint
                    )
                    totalAdded += res.addedCount
                }

                self.refreshExportedChatsAsync()
                guard self.deliveryGeneration == myDeliveryGen, self.privacyPolicyVersion == startPrivacyVer else { return }
                let indexURL = exportRoot.appendingPathComponent("INDEX.md")
                let ref = CodexDeliveryHelper.codexReference(for: indexURL)
                guard self.copyToPasteboard(ref) else {
                    self.showOverlayFlash(title: "已导入会话，但写入剪贴板失败", subtitle: "可稍后从菜单复制 @INDEX.md", isError: true)
                    return
                }
                self.playSuccessSoundIfEnabled()
                self.showToast("已导入 \(drafts.count) 个会话（+\(totalAdded) 条），已复制 \(ref)")
                self.showOverlayFlash(
                    title: "已导入 \(drafts.count) 个微信会话",
                    subtitle: "已复制索引 \(ref) — 直接粘进 Agent",
                    isError: false
                )
            } catch {
                self.showToast("导入失败：\(error.localizedDescription)", isError: true)
                self.showOverlayFlash(
                    title: "导入微信记录失败",
                    subtitle: error.localizedDescription,
                    isError: true,
                    durationSeconds: 3.0
                )
            }
        }
    }

    func openFilePickerAndImport() {
        let panel = NSOpenPanel()
        panel.title = "选择微信导出文件（WeFlow / ChatLab / TXT / HTML / CSV / ZIP）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.json, .plainText, .html, .commaSeparatedText, .zip]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK {
            importFiles(panel.urls)
        }
    }

    private func exportAndCopyDraftAsync(
        _ draft: ChatSessionDraft,
        existingDeliveryGen: UInt64? = nil,
        existingPrivacyVer: UInt64? = nil
    ) {
        let myDeliveryGen: UInt64
        if let existingDeliveryGen {
            myDeliveryGen = existingDeliveryGen
        } else {
            deliveryGeneration &+= 1
            myDeliveryGen = deliveryGeneration
        }
        let startPrivacyVer = existingPrivacyVer ?? privacyPolicyVersion
        let coord = archiveCoordinator
        let root = settings.exportDirectoryURL
        let redaction = settings.defaultRedaction
        let mergeExisting = settings.mergeExistingSession
        let outputMode = settings.clipboardOutputMode
        let pushRaw = settings.rawMemorySyncEnabled
        let endpoint = settings.rawMemoryEndpoint

        Task { [weak self] in
            guard let self else { return }
            do {
                let bundle = CodexDeliveryHelper.formatClipboardBundle(
                    title: draft.title,
                    messages: draft.messages.filter { !$0.isGapMarker },
                    redaction: redaction
                )
                let result = try await coord.exportExplicit(
                    draft: draft,
                    to: root,
                    redaction: redaction,
                    mergeExisting: mergeExisting,
                    pushRawMemory: pushRaw,
                    rawMemoryEndpoint: endpoint
                )
                guard self.deliveryGeneration == myDeliveryGen, self.privacyPolicyVersion == startPrivacyVer else {
                    self.refreshExportedChatsAsync()
                    return
                }
                if outputMode == .codexFileRef {
                    let ref = CodexDeliveryHelper.codexReference(for: result.summary.fileURL)
                    guard self.copyToPasteboard(ref) else {
                        self.showOverlayFlash(title: "已导入，但写入剪贴板失败", subtitle: "请重试复制 @路径", isError: true)
                        self.refreshExportedChatsAsync()
                        return
                    }
                    self.showOverlayFlash(title: "已导入「\(draft.title)」", subtitle: "已复制 \(ref) — 直接粘进 Agent", isError: false)
                } else {
                    guard self.copyToPasteboard(bundle.text) else {
                        self.showOverlayFlash(title: "已导入，但写入剪贴板失败", subtitle: "请重试复制正文", isError: true)
                        self.refreshExportedChatsAsync()
                        return
                    }
                    self.showOverlayFlash(title: "已复制 \(draft.nonGapMessageCount) 条「\(draft.title)」", subtitle: "直接 ⌘V 粘贴给 Agent", isError: false)
                }
                self.playSuccessSoundIfEnabled()
                self.refreshExportedChatsAsync()
            } catch {
                self.showToast("导出失败：\(error.localizedDescription)", isError: true)
                self.showOverlayFlash(
                    title: "导出失败",
                    subtitle: error.localizedDescription,
                    isError: true,
                    durationSeconds: 2.8
                )
            }
        }
    }

    // MARK: - Lossless Preview & Manual Review Export

    func openPreviewForExistingChat(_ summary: ExportedChatSummary) {
        guard summary.origin == .localArchive,
              Self.isSummaryWithinCurrentSources(summary, settings: settings),
              let loadedDraft = exporter.loadDraft(fromArchivedFile: summary.fileURL) else {
            showToast("无法读取会话文件（目录可能已切换）", isError: true)
            refreshExportedChatsAsync()
            return
        }
        onClosePopover?()
        pendingDraft = loadedDraft
        onOpenReviewWindow?()
    }

    func renderPreview(
        for draft: ChatSessionDraft,
        redaction: RedactionOptions
    ) -> (markdown: String, stats: RedactionStats, targetRelativePath: String) {
        let rendered = exporter.renderPreviewMarkdown(draft: draft, redaction: redaction)
        let targetRelativePath = exporter.previewTargetRelativePath(forTitle: draft.title, redaction: redaction)
        return (rendered.markdown, rendered.stats, targetRelativePath)
    }

    /// Pure clipboard copy from Export Preview — NEVER modifies or overwrites any local archive file.
    func copyPreviewMarkdownOnly(markdown: String, title: String, messageCount: Int) {
        deliveryGeneration &+= 1
        guard copyToPasteboard(markdown) else {
            showOverlayFlash(title: "写入剪贴板失败", subtitle: "未能复制 Markdown 预览，请重试", isError: true)
            return
        }
        playSuccessSoundIfEnabled()
        showToast("已仅复制 Markdown（未修改归档文件）")
        showOverlayFlash(
            title: "已仅复制「\(title)」Markdown · \(messageCount) 条",
            subtitle: "未修改本地归档，切去 Agent 直接 ⌘V",
            isError: false,
            durationSeconds: 2.0
        )
    }

    func commitExport(
        draft: ChatSessionDraft,
        redaction: RedactionOptions,
        mergeExisting: Bool,
        copyMode: CopyMode,
        onComplete: @escaping (Bool) -> Void
    ) {
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        let coord = archiveCoordinator
        let root = settings.exportDirectoryURL
        let pushRaw = settings.rawMemorySyncEnabled
        let endpoint = settings.rawMemoryEndpoint

        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await coord.exportExplicit(
                    draft: draft,
                    to: root,
                    redaction: redaction,
                    mergeExisting: mergeExisting,
                    pushRawMemory: pushRaw,
                    rawMemoryEndpoint: endpoint
                )
                guard self.deliveryGeneration == myDeliveryGen else {
                    onComplete(false)
                    return
                }
                let flashTitle: String
                let flashSubtitle: String
                let copiedOK: Bool
                switch copyMode {
                case .compactText:
                    let (compact, _) = self.exporter.renderCompactClipboardText(draft: draft, redaction: redaction)
                    copiedOK = self.copyToPasteboard(compact)
                    flashTitle = "已保存并复制「\(result.summary.title)」· \(draft.nonGapMessageCount) 条"
                    flashSubtitle = "已写入剪贴板，切去 Agent 直接 ⌘V"
                    if copiedOK { self.showToast("已复制 \(draft.nonGapMessageCount) 条正文 — 直接 ⌘V 粘贴") }
                case .codexReference:
                    let ref = CodexDeliveryHelper.codexReference(for: result.summary.fileURL)
                    copiedOK = self.copyToPasteboard(ref)
                    flashTitle = "已保存并复制 @路径「\(result.summary.title)」"
                    flashSubtitle = "\(ref) — 直接 ⌘V 粘贴给 Agent"
                    if copiedOK { self.showToast("已保存并复制 \(ref) 给 Agent") }
                case .codexPrompt:
                    copiedOK = self.copyToPasteboard(self.exporter.codexPromptSnippet(for: result.summary))
                    flashTitle = "已保存并复制 Agent 提示词"
                    flashSubtitle = "「\(result.summary.title)」· 直接 ⌘V 粘贴给 Agent"
                    if copiedOK { self.showToast("已复制带引导词的 Agent 提示词") }
                case .fullMarkdown:
                    copiedOK = self.copyToPasteboard(result.markdown)
                    flashTitle = "已保存并复制完整 Markdown"
                    flashSubtitle = "「\(result.summary.title)」· \(result.summary.messageCount) 条，直接 ⌘V"
                    if copiedOK { self.showToast("已保存并复制完整 Markdown") }
                }
                guard copiedOK else {
                    self.showOverlayFlash(title: "已保存文件，但写入剪贴板失败", subtitle: "请重试复制", isError: true)
                    onComplete(false)
                    return
                }
                self.playSuccessSoundIfEnabled()
                self.pendingDraft = nil
                self.refreshExportedChatsAsync()
                onComplete(true)
                self.showOverlayFlash(title: flashTitle, subtitle: flashSubtitle, isError: false, durationSeconds: 2.2)
            } catch {
                self.showToast("导出失败：\(error.localizedDescription)", isError: true)
                self.showOverlayFlash(title: "导出失败", subtitle: error.localizedDescription, isError: true, durationSeconds: 2.8)
                onComplete(false)
            }
        }
    }

    func copyCodexReference(for summary: ExportedChatSummary) {
        copyChatInstant(summary, forceFileRef: true)
    }

    func copyCodexIndexReference() {
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        let root = settings.exportDirectoryURL
        let indexURL = root.appendingPathComponent("INDEX.md")
        let coord = archiveCoordinator
        Task { [weak self] in
            if !FileManager.default.fileExists(atPath: indexURL.path) {
                try? await coord.rebuildIndex(in: root)
            }
            guard let self, self.deliveryGeneration == myDeliveryGen else { return }
            guard FileManager.default.fileExists(atPath: indexURL.path) else {
                self.showToast("无法生成总索引 INDEX.md，未修改剪贴板", isError: true)
                self.showOverlayFlash(title: "总索引生成失败", subtitle: "请检查归档目录写入权限", isError: true)
                return
            }
            let ref = CodexDeliveryHelper.codexReference(for: indexURL)
            guard self.copyToPasteboard(ref) else {
                self.showOverlayFlash(title: "写入剪贴板失败", subtitle: "未能复制总索引路径", isError: true)
                return
            }
            self.playSuccessSoundIfEnabled()
            self.showToast("已复制总索引 \(ref) 给 Agent")
            self.showOverlayFlash(title: "已复制总索引 @INDEX.md", subtitle: "切去 Agent 直接 ⌘V", isError: false)
        }
    }

    func copyCodexPrompt(for summary: ExportedChatSummary) {
        guard Self.isSummaryWithinCurrentSources(summary, settings: settings) else {
            showToast("「\(summary.title)」所属来源已切换或移除，请刷新列表", isError: true)
            refreshExportedChatsAsync()
            return
        }
        let safeToLinkLocalFile = summary.origin == .localArchive
            && FileManager.default.fileExists(atPath: summary.fileURL.path)
            && summary.satisfiesRedaction(settings.defaultRedaction)
        guard safeToLinkLocalFile else {
            copyChatInstant(summary, forceFileRef: true)
            return
        }
        guard copyToPasteboard(exporter.codexPromptSnippet(for: summary)) else {
            showOverlayFlash(title: "写入剪贴板失败", subtitle: "请重试复制提示词", isError: true)
            return
        }
        playSuccessSoundIfEnabled()
        showToast("已复制 Agent 引导提示词")
    }

    func copyFullMarkdown(for summary: ExportedChatSummary) {
        guard summary.origin == .localArchive,
              Self.isSummaryWithinCurrentSources(summary, settings: settings) else {
            showToast("无法读取文件内容（目录可能已切换）", isError: true)
            refreshExportedChatsAsync()
            return
        }
        if settings.defaultRedaction.enabled && !summary.satisfiesRedaction(settings.defaultRedaction) {
            guard let draft = exporter.loadDraft(fromArchivedFile: summary.fileURL) else {
                showToast("无法读取或脱敏文件内容", isError: true)
                return
            }
            let (redactedMD, _) = exporter.renderPreviewMarkdown(draft: draft, redaction: settings.defaultRedaction)
            guard copyToPasteboard(redactedMD) else {
                showToast("写入剪贴板失败", isError: true)
                return
            }
            playSuccessSoundIfEnabled()
            showToast("已复制脱敏后的完整 Markdown（\(summary.messageCount) 条）")
            return
        }
        guard let text = try? String(contentsOf: summary.fileURL, encoding: .utf8) else {
            showToast("无法读取文件内容", isError: true)
            return
        }
        guard copyToPasteboard(text) else {
            showToast("写入剪贴板失败", isError: true)
            return
        }
        playSuccessSoundIfEnabled()
        showToast("已复制完整 Markdown（\(summary.messageCount) 条）")
    }

    func deleteChat(_ summary: ExportedChatSummary) {
        guard summary.origin == .localArchive else {
            showToast("「\(summary.title)」来自\(summary.origin.displayName)（只读挂载），不会被删除", isError: true)
            return
        }
        collector.forgetSession(title: summary.title, sessionKey: summary.sessionKey)
        let coord = archiveCoordinator
        let root = settings.exportDirectoryURL
        Task { [weak self] in
            do {
                try await coord.deleteChat(
                    title: summary.title,
                    fileURL: summary.fileURL,
                    in: root,
                    sessionKey: summary.sessionKey,
                    moveToTrash: true
                )
                self?.refreshExportedChatsAsync()
                self?.showToast("已将「\(summary.title)」移到废纸篓")
            } catch {
                self?.showToast("移到废纸篓失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func openExportDirectoryInFinder() {
        let url = settings.exportDirectoryURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    func revealFileInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - External Read-Only Sources

    func addExternalSourceDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择外部微信导出目录（WeFlow / ChatLab / chatlog / Markdown，只读）"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        var next = settings
        var added = 0
        for url in panel.urls {
            let path = url.standardizedFileURL.path
            if !next.externalSourceDirs.contains(path) {
                next.externalSourceDirs.append(path)
                added += 1
            }
        }
        guard added > 0 else {
            showToast("所选目录已在外部数据源列表中")
            return
        }
        saveSettings(next, refreshChats: false)
        showToast("已挂载 \(added) 个外部目录（只读）")
    }

    func removeExternalSourceDirectory(_ path: String) {
        var next = settings
        next.externalSourceDirs.removeAll { $0 == path }
        guard next.externalSourceDirs != settings.externalSourceDirs else { return }
        saveSettings(next, refreshChats: false)
        showToast("已移除外部目录")
    }

    // MARK: - Codex / Claude Code Skill & `wechat-ctx` CLI

    /// The CLI path embedded in `SKILL.md` (only when the symlink is actually installed).
    private func skillCLIBinaryPath() -> String? {
        skillInstaller.effectiveCLIBinaryPath()
    }

    /// `wechat-ctx` shipped next to the app executable (`WeChatForAgent.app/Contents/MacOS/wechat-ctx`
    /// or the SwiftPM build directory). Never resolves to the installed symlink itself.
    private func bundledCLIBinaryURL() -> URL? {
        guard let exe = Bundle.main.executableURL else { return nil }
        let candidate = exe.deletingLastPathComponent().appendingPathComponent("wechat-ctx")
        let installed = skillInstaller.cliInstallPath().standardizedFileURL.path
        guard candidate.standardizedFileURL.path != installed,
              FileManager.default.isExecutableFile(atPath: candidate.path) else {
            return nil
        }
        return candidate
    }

    func installSkillAndCLI(for targets: [AgentSkillInstaller.AgentTarget]) {
        let root = settings.exportDirectoryURL
        let coord = archiveCoordinator
        Task { [weak self] in
            guard let self else { return }
            var notes: [String] = []
            var cliLinkFailed = false
            if let bundled = self.bundledCLIBinaryURL() {
                do {
                    try self.skillInstaller.installCLISymlink(from: bundled)
                    notes.append("wechat-ctx 已链接到 ~/.local/bin")
                } catch {
                    cliLinkFailed = true
                    self.lastDiagnosticErrorCode = .cliInstallFailed
                    notes.append("wechat-ctx 链接失败：\(error.localizedDescription)")
                }
            } else if !self.skillInstaller.isCLIInstalled() {
                notes.append("未找到内置 wechat-ctx，Skill 将直接读取 Markdown 归档")
            }

            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try? await coord.rebuildIndex(in: root)
                let cliPath = self.skillCLIBinaryPath()
                for target in targets {
                    try self.skillInstaller.install(for: target, exportDirectory: root, cliBinaryPath: cliPath)
                }
                if !cliLinkFailed && self.lastDiagnosticErrorCode == .cliInstallFailed {
                    self.lastDiagnosticErrorCode = nil
                }
                self.refreshSkillAndCLIStatus()
                let names = targets.map(\.displayName).joined(separator: " + ")
                let suffix = notes.isEmpty ? "" : "（\(notes.joined(separator: "；"))）"
                self.showToast("已为 \(names) 安装 Skill\(suffix)", isError: cliLinkFailed)
            } catch {
                self.lastDiagnosticErrorCode = .cliInstallFailed
                self.refreshSkillAndCLIStatus()
                self.showToast("安装 Skill 失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func installSkill(for target: AgentSkillInstaller.AgentTarget) {
        installSkillAndCLI(for: [target])
    }

    func uninstallSkill(for target: AgentSkillInstaller.AgentTarget) {
        do {
            try skillInstaller.uninstall(for: target)
            refreshSkillAndCLIStatus()
            showToast("已卸载 \(target.displayName) Skill")
        } catch {
            showToast("卸载失败：\(error.localizedDescription)", isError: true)
        }
    }

    var cliInstallDisplayPath: String { "~/.local/bin/wechat-ctx" }

    // MARK: - Permissions & Utilities

    /// Opens the target macOS System Settings privacy pane AND presents the floating side-by-side
    /// drag-to-grant `PermissionGuidePanel`.
    func openPermissionGuide(for pane: SystemSettingsPrivacyPane) {
        onClosePopover?()
        refreshPermissions()
        openSystemSettingsPane(pane)
        onOpenPermissionGuide?(pane)
    }

    func openScreenRecordingSettings() {
        let granted = CaptureBoundary.requestScreenCapturePermission()
        refreshPermissions()
        if granted {
            showOverlayFlash(
                title: "已获得「屏幕录制」权限",
                subtitle: "可直接点击「复制当前会话」自动抓屏",
                style: .success
            )
            return
        }
        openPermissionGuide(for: .screenCapture)
    }

    func openAccessibilitySettings() {
        // Use `prompt: false` so macOS's modal AX dialog never races with System Settings navigation.
        let granted = CaptureBoundary.requestAccessibilityPermission(prompt: false)
        refreshPermissions()
        if granted {
            showOverlayFlash(
                title: "已获得「辅助功能」权限",
                subtitle: "点击「复制当前会话」不够条数时将自动上滚补抓",
                style: .success
            )
            return
        }
        openPermissionGuide(for: .accessibility)
    }

    /// Reliably switches macOS System Settings between sibling Privacy panes even when System Settings is already open.
    func openSystemSettingsPane(_ pane: SystemSettingsPrivacyPane) {
        settingsNavigationTask?.cancel()
        settingsNavigationTask = nil

        let isRunning = !NSRunningApplication.runningApplications(
            withBundleIdentifier: SystemSettingsNavigator.systemSettingsBundleID
        ).isEmpty
        let steps = SystemSettingsNavigator.navigationSteps(for: pane, isSystemSettingsRunning: isRunning)
        guard let first = steps.first else { return }

        if first.delayMilliseconds == 0 {
            NSWorkspace.shared.open(first.url)
        }
        let remaining = first.delayMilliseconds == 0 ? Array(steps.dropFirst()) : steps
        guard !remaining.isEmpty else { return }

        settingsNavigationTask = Task { @MainActor [weak self] in
            for step in remaining {
                if step.delayMilliseconds > 0 {
                    do {
                        try await Task.sleep(nanoseconds: step.delayMilliseconds * 1_000_000)
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                NSWorkspace.shared.open(step.url)
            }
            self?.settingsNavigationTask = nil
        }
    }

    /// Safely relaunches the running `.app` bundle so newly granted macOS TCC permissions take effect.
    func relaunchApp() {
        guard let plan = AppRelaunchPlan.make(bundleURL: Bundle.main.bundleURL),
              FileManager.default.fileExists(atPath: plan.bundleURL.path) else {
            showOverlayFlash(
                title: "当前非 .app 安装包模式",
                subtitle: "请从 /Applications 打开 WeChat for Agent.app 后重试",
                isError: true,
                durationSeconds: 3.0
            )
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: plan.executablePath)
        process.arguments = plan.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            showOverlayFlash(
                title: "重启 App 失败",
                subtitle: error.localizedDescription,
                isError: true,
                durationSeconds: 3.0
            )
            return
        }
        NSApp.terminate(nil)
    }

    /// Reveals the running `.app` bundle in Finder so the user can remove (`-`) and drag-reauthorize after upgrades.
    func revealAppInFinder() {
        let targetURL = Bundle.main.bundleURL
        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
        showOverlayFlash(
            title: "已在访达中定位 \(targetURL.lastPathComponent)",
            subtitle: "覆盖升级后若权限无效，请先在系统设置点「-」删旧再将此 App 拖入",
            isError: false,
            durationSeconds: 4.0
        )
    }

    /// Clears stale macOS TCC approval entries (e.g. old ad-hoc `cdhash` rows returning `-67050`)
    /// exclusively for this app's bundle identifier via `/usr/bin/tccutil reset`, then refreshes System Settings.
    func resetPermissionRecord(
        for pane: SystemSettingsPrivacyPane,
        completion: @escaping @MainActor (Bool, String) -> Void
    ) {
        guard let plan = TCCResetPlan.make(for: pane, bundleIdentifier: Bundle.main.bundleIdentifier) else {
            completion(false, "无法识别当前 App 标识，请在系统设置手动点「-」删除旧条目")
            return
        }
        Task { @MainActor [weak self] in
            let ok = await Task.detached(priority: .userInitiated) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: plan.executablePath)
                process.arguments = plan.arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    return process.terminationStatus == 0
                } catch {
                    return false
                }
            }.value
            if ok && pane == .screenCapture {
                CaptureBoundary.markLiveScreenCaptureVerified(false)
            }
            guard let self else {
                completion(ok, ok ? "已清理旧记录" : "自动清理未成功")
                return
            }
            self.refreshPermissions()
            if ok {
                completion(true, "已清理旧记录，现在直接把上方图标拖入列表即可")
            } else {
                completion(false, "自动清理未成功，请先在系统设置选中旧条目点「-」删除")
            }
        }
    }

    func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择微信 Markdown 归档目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = settings.exportDirectoryURL
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let picked = panel.url {
            var next = settings
            next.exportDirectoryPath = picked.path
            saveSettings(next)
            showToast("归档目录已更新为 \(next.displayExportPath)")
        }
    }

    func showToast(_ message: String, isError: Bool = false) {
        toastTask?.cancel()
        toastMessage = message
        toastIsError = isError
        let durationNs: UInt64 = isError ? 7_500_000_000 : 3_000_000_000
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    /// Non-activating floating toast (never takes focus or switches apps).
    func showOverlayFlash(title: String, subtitle: String, isError: Bool, durationSeconds: Double = 1.7) {
        showOverlayFlash(
            title: title,
            subtitle: subtitle,
            style: .from(isError: isError),
            durationSeconds: durationSeconds
        )
    }

    /// Non-activating floating toast supporting `.success`, `.warning` (orange), and `.error` (red).
    func showOverlayFlash(title: String, subtitle: String, style: ToastOverlayStyle, durationSeconds: Double = 1.7) {
        overlayTask?.cancel()
        overlayToast = OverlayToast(title: title, subtitle: subtitle, style: style)
        onShowOverlayToast?()
        overlayTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(durationSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.overlayToast = nil
            self?.onHideOverlayToast?()
        }
    }

    private func playSuccessSoundIfEnabled() {
        guard settings.playCompletionSound else { return }
        if let sound = NSSound(named: NSSound.Name("Pop")) ?? NSSound(named: NSSound.Name("Glass")) {
            sound.volume = 0.45
            sound.play()
        }
    }

    private func copyToPasteboard(_ text: String) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.setString(text, forType: .string)
        if ok {
            // Loop guard: the `⌘C` watcher must never re-ingest our own writes.
            clipboardWatcher.markSelfClipboardWrite(changeCount: pb.changeCount)
        }
        return ok
    }

    // MARK: - Archiving Helpers

    private func archiveDraft(_ draft: ChatSessionDraft) async throws -> ExportResult {
        try await archiveCoordinator.exportExplicit(
            draft: draft,
            to: settings.exportDirectoryURL,
            redaction: settings.defaultRedaction,
            mergeExisting: settings.mergeExistingSession,
            pushRawMemory: settings.rawMemorySyncEnabled,
            rawMemoryEndpoint: settings.rawMemoryEndpoint
        )
    }

    private func archiveDraftInBackground(_ draft: ChatSessionDraft) {
        Task { [weak self] in
            guard let self else { return }
            if (try? await self.archiveDraft(draft)) != nil {
                self.refreshExportedChatsAsync()
            }
        }
    }

    private func basketToastTitle(title: String, count: Int, attachments: Int, images: Int, files: Int) -> String {
        DockBasketCopy.basketToastTitle(
            title: title,
            messageCount: count,
            totalAttachments: attachments,
            imageCount: images,
            fileCount: files
        )
    }

    // MARK: - Pure Helpers (nonisolated)

    nonisolated private static func meaningfulTitle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if trimmed == "微信" || trimmed.lowercased() == "wechat" || trimmed == "当前微信会话" { return nil }
        return trimmed
    }

    /// Chronologically merges freshly OCR-ed messages with stored history (prepending older backfill,
    /// appending newer messages, preserving genuine repeated replies like `"收到"`).
    nonisolated static func mergeMessages(
        stored: [ChatMessage],
        fresh: [ChatMessage],
        redaction: RedactionOptions
    ) -> [ChatMessage] {
        MarkdownExporter.mergeChronologicalMessages(stored: stored, fresh: fresh, redaction: redaction)
    }

    nonisolated static func applyScope(_ scope: CopyMessageScope, to messages: [ChatMessage]) -> [ChatMessage] {
        MarkdownExporter.filterMessagesByScope(scope, messages: messages)
    }

    /// Verifies a cached `ExportedChatSummary` row still belongs to the exact currently active `<exportRoot>/chats/*.md`
    /// directory, mounted external directories, or enabled Raw Memory Hub (preventing stale row delivery/preview
    /// including nested directory switches like `R/old -> R`).
    nonisolated static func isSummaryWithinCurrentSources(_ summary: ExportedChatSummary, settings: AppSettings) -> Bool {
        switch summary.origin {
        case .localArchive:
            return MarkdownExporter.isSafeChatArchiveFile(summary.fileURL, in: settings.exportDirectoryURL)
        case .rawMemoryHub:
            return settings.rawMemoryHubEnabled
        case .externalFolder:
            let resolvedFile = summary.fileURL.standardizedFileURL.resolvingSymlinksInPath().path
            return settings.externalSourceDirs.contains { rawDir in
                let expanded = NSString(string: rawDir).expandingTildeInPath
                let resolvedDir = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
                return resolvedFile == resolvedDir || resolvedFile.hasPrefix(resolvedDir + "/")
            }
        }
    }

    /// Writes an ephemeral `0o600` Markdown copy under `<exportRoot>/exports/<slug>_<id>.md` (never `chats/` or `INDEX.md`).
    /// Defaults to `uniqueSuffix: true` so concurrent exports for the same chat never overwrite each other's file.
    nonisolated static func materializeEphemeralExport(
        draft: ChatSessionDraft,
        exportRoot: URL,
        redaction: RedactionOptions,
        uniqueSuffix: Bool = true
    ) -> URL? {
        let fm = FileManager.default
        let (markdown, _) = MarkdownExporter().renderPreviewMarkdown(draft: draft, redaction: redaction)
        let effectiveTitle = redaction.enabled
            ? PrivacyRedactor().redactText(draft.title, options: redaction).0
            : draft.title
        let exportsDir = exportRoot.appendingPathComponent("exports", isDirectory: true)
        let baseSlug = TextSanitizer.safeFileSlug(for: effectiveTitle)
        let filename = uniqueSuffix
            ? "\(baseSlug)_\(UUID().uuidString.prefix(8).lowercased()).md"
            : "\(baseSlug).md"
        let fileURL = exportsDir.appendingPathComponent(filename)
        do {
            if fm.fileExists(atPath: exportsDir.path) {
                let attrs = try fm.attributesOfItem(atPath: exportsDir.path)
                guard (attrs[.type] as? FileAttributeType) == .typeDirectory else {
                    return nil
                }
            } else {
                try fm.createDirectory(at: exportsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            let tmp = exportsDir.appendingPathComponent(".\(fileURL.lastPathComponent).tmp.\(UUID().uuidString)")
            guard fm.createFile(atPath: tmp.path, contents: Data(markdown.utf8), attributes: [.posixPermissions: 0o600]) else {
                return nil
            }
            _ = chmod(tmp.path, 0o600)
            if Darwin.rename(tmp.path, fileURL.path) != 0 {
                try? fm.removeItem(at: tmp)
                return nil
            }
            let dirToPrune = exportsDir
            let newestToKeep = fileURL
            Task.detached(priority: .utility) {
                Self.pruneStaleEphemeralExports(in: dirToPrune, keeping: newestToKeep)
            }
            return fileURL
        } catch {
            return nil
        }
    }

    nonisolated private static func pruneStaleEphemeralExports(
        in exportsDir: URL,
        keeping newestURL: URL,
        maxAgeDays: TimeInterval = 7,
        maxRetainedFiles: Int = 200
    ) {
        let fm = FileManager.default
        guard let dirAttrs = try? fm.attributesOfItem(atPath: exportsDir.path),
              (dirAttrs[.type] as? FileAttributeType) == .typeDirectory else {
            return
        }
        guard let urls = try? fm.contentsOfDirectory(
            at: exportsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let keepPath = newestURL.standardizedFileURL.resolvingSymlinksInPath().path
        let cutoff = Date().addingTimeInterval(-maxAgeDays * 86_400)
        var retained: [(url: URL, modified: Date)] = []
        for url in urls where url.pathExtension.lowercased() == "md" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
            let resolvedPath = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard resolvedPath != keepPath else { continue }
            let mod = values?.contentModificationDate ?? Date.distantPast
            if mod < cutoff {
                try? fm.removeItem(at: url)
            } else {
                retained.append((url, mod))
            }
        }
        let maxOtherFiles = max(0, maxRetainedFiles - 1)
        if retained.count > maxOtherFiles {
            retained.sort { $0.modified > $1.modified }
            for extra in retained.dropFirst(maxOtherFiles) {
                try? fm.removeItem(at: extra.url)
            }
        }
    }

    /// Writes a clean (redaction-honoring) Markdown copy of a Raw Memory / external / unredacted local session to
    /// `<exportDir>/exports/<slug>.md` so `@path` references NEVER point at an unredacted file when redaction is enabled.
    nonisolated static func materializeSession(
        _ summary: ExportedChatSummary,
        settings: AppSettings,
        repository: UnifiedWeChatRepository
    ) -> URL? {
        let fm = FileManager.default
        let safeToReuseLocal = summary.origin == .localArchive
            && fm.fileExists(atPath: summary.fileURL.path)
            && summary.satisfiesRedaction(settings.defaultRedaction)
        if safeToReuseLocal {
            return summary.fileURL
        }
        let messages = repository.loadMessages(
            for: summary,
            settings: settings,
            scope: .all,
            limit: materializeMessageLimit
        ).filter { !$0.isGapMarker }
        guard !messages.isEmpty else { return nil }

        let draft = ChatSessionDraft(
            title: summary.title,
            isGroup: summary.isGroup,
            source: summary.source,
            messages: messages,
            sourceDetail: summary.origin.displayName
        )
        return materializeEphemeralExport(
            draft: draft,
            exportRoot: settings.exportDirectoryURL,
            redaction: settings.defaultRedaction
        )
    }
}

// MARK: - v0.4 · Native WeChat Share Extension (多选 → 合并转发 → 转发到其他应用)

extension AppState {
    enum BatchDeliveryMode: Sendable {
        /// Scene prompt + full clean bundle → clipboard (default, never switches windows).
        case copyText
        /// Scene prompt + `@~/RawContext/WeChat/...md` → clipboard.
        case copyFileRef
        /// Explicit only: clipboard fallback + `codex://new?prompt=...`.
        case openCodex
    }

    var collectedRawMessageCount: Int {
        collectedBatches.reduce(0) { $0 + $1.messageCount }
    }

    var collectedAttachmentCount: Int {
        collectedBatches.reduce(0) { $0 + $1.attachments.count }
    }

    var selectedBatchScene: ScenePreset {
        scenePresets.first { $0.id == selectedBatchSceneID }
            ?? scenePresets.first
            ?? ScenePreset.defaults[0]
    }

    // MARK: Inbox Wiring

    fileprivate func startShareInbox() {
        shareInboxWatcher.onBatchReady = { [weak self] incoming in
            self?.handleIncomingShareBatch(incoming)
        }
        shareInboxWatcher.onBatchFailed = { [weak self] action, message in
            self?.showOverlayFlash(
                title: "微信转发处理失败（\(action.shortName)）",
                subtitle: message,
                isError: true,
                durationSeconds: 2.8
            )
        }
        shareInboxWatcher.start(
            attachmentsRootProvider: { [weak self] in
                (self?.settings.exportDirectoryURL ?? AppSettings().exportDirectoryURL)
                    .appendingPathComponent("attachments", isDirectory: true)
            },
            selfNamesProvider: { [weak self] in self?.settings.selfNames ?? [] },
            titleHintProvider: { [weak self] in
                Self.shareTitleHint(self?.collector.currentWeChatWindowTitle)
            },
            redactionProvider: { [weak self] in
                self?.settings.defaultRedaction ?? .allEnabled
            }
        )
    }

    nonisolated private static func shareTitleHint(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if trimmed == "微信" || trimmed.lowercased() == "wechat" { return nil }
        return trimmed
    }

    // MARK: Incoming Share Dispatch

    func handleIncomingShareBatch(_ incoming: ShareInboxWatcher.IncomingShareBatch) {
        switch incoming.manifest.action {
        case .copyToCodex:
            handleShareCopyToCodex(incoming.parsed)
        case .collectBatch:
            handleShareCollectBatch(incoming)
        case .sendToCodex:
            handleShareSendToCodex(incoming)
        case .archiveOnly:
            handleShareArchiveOnly(incoming.parsed)
        }
    }

    /// `复制给 Agent` (single clean WeChat Share entry):
    /// archives to `~/RawContext/WeChat/chats/<slug>.md` first so the clipboard ALWAYS carries
    /// both the `@file` address AND the clean text + `@attachments`, without stealing focus.
    private func handleShareCopyToCodex(_ parsed: ParsedNativeForward) {
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        let startPrivacyVer = privacyPolicyVersion
        let title = parsed.title
        let messages = parsed.messages.filter { !$0.isGapMarker }
        let attachmentURLs = parsed.attachments.map(\.fileURL)
        let excluded = isExcludedTitle(title)
        let canArchive = !messages.isEmpty && !excluded
        let redaction = settings.defaultRedaction
        let draft = Self.shareDraft(from: parsed)

        Task { [weak self] in
            guard let self else { return }
            var savedFileURL: URL? = nil
            if canArchive {
                savedFileURL = try? await self.archiveDraft(draft).summary.fileURL
                self.refreshExportedChatsAsync()
            }
            guard self.deliveryGeneration == myDeliveryGen, self.privacyPolicyVersion == startPrivacyVer else { return }
            let bundle = CodexDeliveryHelper.formatClipboardBundle(
                title: title,
                messages: messages,
                attachments: attachmentURLs,
                archiveFileURL: savedFileURL,
                redaction: redaction
            )
            guard self.copyToPasteboard(bundle.text) else {
                self.showOverlayFlash(
                    title: "写入剪贴板失败",
                    subtitle: savedFileURL != nil ? "转发内容已归档，请从主面板重试复制" : "未能写入剪贴板（未归档），请重新转发",
                    isError: true
                )
                return
            }
            self.playSuccessSoundIfEnabled()

            self.showOverlayFlash(
                title: "已复制「\(title)」· \(Self.countLabel(messages.count, attachments: attachmentURLs.count))",
                subtitle: savedFileURL != nil
                    ? "已带 @文件地址并存入 Context，直接 ⌘V 给 Agent"
                    : (excluded ? "已写入剪贴板（该会话在屏蔽名单，未归档）" : "已写入剪贴板，直接 ⌘V 给 Agent"),
                isError: false,
                durationSeconds: 2.2
            )
        }
    }

    /// `分批收集超100条`: appends into the multi-batch collector and shows the floating batch bar.
    private func handleShareCollectBatch(_ incoming: ShareInboxWatcher.IncomingShareBatch) {
        let batch = shareBatchCollector.appendBatch(
            incoming.parsed,
            batchID: incoming.manifest.batchID,
            receivedAt: incoming.manifest.createdAt
        )
        syncCollectedBatches()
        onShowBatchBar?()
        let index = (collectedBatches.firstIndex { $0.id == batch.id } ?? (collectedBatches.count - 1)) + 1
        showOverlayFlash(
            title: "已收第 \(index) 批「\(batch.title)」(+\(batch.messageCount) 条)",
            subtitle: "可继续在微信多选转发下一批，或点浮条一键合并",
            isError: false,
            durationSeconds: 2.0
        )
    }

    /// `带场景发给 Codex`: archive (so `@path` is durable) + clipboard fallback, then the scene picker.
    private func handleShareSendToCodex(_ incoming: ShareInboxWatcher.IncomingShareBatch) {
        let parsed = incoming.parsed
        let messages = parsed.messages.filter { !$0.isGapMarker }
        let attachmentURLs = parsed.attachments.map(\.fileURL)
        let bundle = CodexDeliveryHelper.formatClipboardBundle(
            title: parsed.title,
            messages: messages,
            attachments: attachmentURLs,
            redaction: settings.defaultRedaction
        )
        // Fail-safe: content is on the clipboard even if the user dismisses the picker.
        deliveryGeneration &+= 1
        let startPrivacyVer = privacyPolicyVersion
        let copiedFallback = copyToPasteboard(bundle.text)
        if !copiedFallback {
            showOverlayFlash(title: "写入剪贴板失败", subtitle: "场景选择器仍已打开，选择场景时会重新复制", style: .warning, durationSeconds: 2.2)
        }

        let shouldArchive = !messages.isEmpty && !isExcludedTitle(parsed.title)
        let draft = Self.shareDraft(from: parsed)
        Task { [weak self] in
            guard let self else { return }
            var fileURL: URL? = nil
            if shouldArchive {
                fileURL = try? await self.archiveDraft(draft).summary.fileURL
                self.refreshExportedChatsAsync()
            }
            guard self.privacyPolicyVersion == startPrivacyVer else { return }
            self.pendingSceneForward = PendingSceneForward(
                id: incoming.manifest.batchID,
                title: parsed.title,
                messageCount: messages.count,
                attachmentCount: attachmentURLs.count,
                fileURL: fileURL,
                bundleText: bundle.text,
                attachments: attachmentURLs
            )
            self.onShowScenePicker?()
        }
    }

    /// `仅存进 Context`: silent archive. NEVER touches `NSPasteboard.general`.
    private func handleShareArchiveOnly(_ parsed: ParsedNativeForward) {
        let title = parsed.title
        let count = parsed.messages.filter { !$0.isGapMarker }.count
        guard count > 0 else {
            showOverlayFlash(
                title: "「\(title)」里没有可存的文字消息",
                subtitle: "附件已保存到本地 attachments 目录，未改剪贴板",
                isError: false
            )
            return
        }
        guard !isExcludedTitle(title) else {
            showOverlayFlash(
                title: "「\(title)」在屏蔽名单中，未存入",
                subtitle: "可在 设置 → 屏蔽名单 中移除，未改剪贴板",
                isError: true,
                durationSeconds: 2.4
            )
            return
        }
        let draft = Self.shareDraft(from: parsed)
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.archiveDraft(draft)
                self.refreshExportedChatsAsync()
                self.showOverlayFlash(
                    title: "已存入 Context「\(title)」· \(count) 条",
                    subtitle: "未改剪贴板，可在 Codex 中直接用 Skill 查询",
                    isError: false,
                    durationSeconds: 2.0
                )
            } catch {
                self.showOverlayFlash(title: "存入 Context 失败", subtitle: error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: Multi-Batch Collector (>100 messages)

    func syncCollectedBatches() {
        let batches = shareBatchCollector.batches
        if collectedBatches != batches { collectedBatches = batches }
        let auto = shareBatchCollector.effectiveTitle
        let draft = collectedTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if batches.isEmpty {
            collectedTitleDraft = ""
            lastAutoCollectedTitle = ""
        } else if draft.isEmpty || draft == lastAutoCollectedTitle {
            // Only auto-fill while the user has not typed their own title.
            collectedTitleDraft = auto
            lastAutoCollectedTitle = auto
        }
    }

    func revealBatchBar() {
        guard !collectedBatches.isEmpty else { return }
        onShowBatchBar?()
    }

    func collapseBatchBar() {
        onHideBatchBar?()
    }

    func removeCollectedBatch(id: String) {
        shareBatchCollector.removeBatch(id: id)
        syncCollectedBatches()
        if collectedBatches.isEmpty {
            onHideBatchBar?()
        }
    }

    func clearCollectedBatches() {
        shareBatchCollector.clear()
        syncCollectedBatches()
        onHideBatchBar?()
    }

    /// Merges every collected batch (auto-dedups overlaps), archives it, composes the selected scene,
    /// and copies it. Only `.openCodex` opens `codex://`; the other modes never switch windows.
    func deliverCollectedBatches(mode: BatchDeliveryMode) {
        guard !shareBatchCollector.isEmpty else {
            showOverlayFlash(title: "还没有收集到批次", subtitle: "在微信多选 → 合并转发 → 选「分批收集超100条」", isError: true)
            return
        }
        let typedTitle = collectedTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        shareBatchCollector.setSessionTitle(typedTitle.isEmpty ? nil : typedTitle)
        guard let merged = shareBatchCollector.buildMergedResult() else { return }

        let deliveredIDs = shareBatchCollector.batches.map(\.id)
        let batchCount = deliveredIDs.count
        let draft = merged.draft
        let title = draft.title
        let messages = draft.messages.filter { !$0.isGapMarker }
        let finalCount = messages.count
        let dedup = merged.deduplicatedCount
        let attachmentURLs = merged.attachments.map(\.fileURL)
        let preset = selectedBatchScene
        let bundle = CodexDeliveryHelper.formatClipboardBundle(
            title: title,
            messages: messages,
            attachments: attachmentURLs,
            redaction: settings.defaultRedaction
        )
        let shouldArchive = !messages.isEmpty && !isExcludedTitle(title)
        let headline = dedup > 0
            ? "已合并 \(batchCount) 批 · \(finalCount) 条（自动去重 \(dedup) 条）"
            : "已合并 \(batchCount) 批 · \(finalCount) 条"

        let finish: () -> Void = { [weak self] in
            guard let self else { return }
            let remaining = Set(self.shareBatchCollector.batches.map(\.id))
            if remaining.isSubset(of: Set(deliveredIDs)) {
                self.shareBatchCollector.clear()
            } else {
                // A new batch arrived while archiving: keep it, drop only what was delivered.
                for id in deliveredIDs { self.shareBatchCollector.removeBatch(id: id) }
            }
            self.syncCollectedBatches()
            if self.collectedBatches.isEmpty { self.onHideBatchBar?() }
            self.refreshExportedChatsAsync()
        }

        if mode == .copyText {
            deliveryGeneration &+= 1
            guard copyToPasteboard(preset.composePrompt(for: bundle.text)) else {
                showOverlayFlash(title: "写入剪贴板失败", subtitle: "已收集的批次仍保留，请重试", isError: true)
                return
            }
            playSuccessSoundIfEnabled()
            showOverlayFlash(
                title: headline,
                subtitle: preset.id == ScenePreset.plainID
                    ? "已写入剪贴板，直接 ⌘V 给 Agent"
                    : "已带「\(preset.name)」场景写入剪贴板，直接 ⌘V 给 Agent",
                isError: false,
                durationSeconds: 2.2
            )
            if shouldArchive { archiveDraftInBackground(draft) }
            finish()
            return
        }

        // Clipboard fallback first so nothing is lost even if archiving fails.
        deliveryGeneration &+= 1
        let myDeliveryGen = deliveryGeneration
        guard copyToPasteboard(preset.composePrompt(for: bundle.text)) else {
            showOverlayFlash(title: "写入剪贴板失败", subtitle: "已收集的批次仍保留，请重试", isError: true)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            var fileURL: URL? = nil
            if shouldArchive {
                do {
                    fileURL = try await self.archiveDraft(draft).summary.fileURL
                } catch {
                    self.showOverlayFlash(title: "合并归档失败", subtitle: "正文已复制到剪贴板：\(error.localizedDescription)", isError: true)
                    return
                }
            }
            guard self.deliveryGeneration == myDeliveryGen else { return }
            switch mode {
            case .copyText:
                break
            case .copyFileRef:
                if let fileURL {
                    let payload = Self.fileRefPayload(fileURL: fileURL, attachments: attachmentURLs)
                    guard self.copyToPasteboard(preset.composePrompt(for: payload)) else {
                        self.showOverlayFlash(title: "写入剪贴板失败", subtitle: "已保留批次，请重试", isError: true)
                        return
                    }
                }
                self.playSuccessSoundIfEnabled()
                self.showOverlayFlash(
                    title: headline,
                    subtitle: fileURL != nil ? "已复制 @路径，直接 ⌘V 给 Agent" : "未归档（屏蔽名单），已复制正文",
                    isError: false,
                    durationSeconds: 2.2
                )
            case .openCodex:
                self.openSceneDeepLink(
                    preset: preset,
                    fileURL: fileURL,
                    attachments: attachmentURLs,
                    bundleText: bundle.text,
                    title: title,
                    toastTitle: headline
                )
            }
            finish()
        }
    }

    // MARK: Scene Picker (`带场景发给 Codex`)

    func confirmSceneForward(preset: ScenePreset, openInCodex: Bool) {
        guard let pending = pendingSceneForward else {
            onHideScenePicker?()
            return
        }
        pendingSceneForward = nil
        onHideScenePicker?()

        // Clipboard always gets the full content (or `@path` when the user prefers file refs).
        let clipboardBody: String
        if settings.clipboardOutputMode == .codexFileRef, let fileURL = pending.fileURL {
            clipboardBody = Self.fileRefPayload(fileURL: fileURL, attachments: pending.attachments)
        } else {
            clipboardBody = pending.bundleText
        }
        deliveryGeneration &+= 1
        guard copyToPasteboard(preset.composePrompt(for: clipboardBody)) else {
            showOverlayFlash(title: "写入剪贴板失败", subtitle: "请重试场景复制", isError: true)
            return
        }

        let headline = "「\(pending.title)」· \(Self.countLabel(pending.messageCount, attachments: pending.attachmentCount))"
        if openInCodex {
            openSceneDeepLink(
                preset: preset,
                fileURL: pending.fileURL,
                attachments: pending.attachments,
                bundleText: pending.bundleText,
                title: pending.title,
                toastTitle: "已带「\(preset.name)」在 Codex 打开\(headline)"
            )
        } else {
            playSuccessSoundIfEnabled()
            showOverlayFlash(
                title: "已带「\(preset.name)」复制\(headline)",
                subtitle: "已写入剪贴板，不切换当前窗口，直接 ⌘V 给 Codex",
                isError: false,
                durationSeconds: 2.0
            )
        }
    }

    /// `Esc`: content is already archived and on the clipboard, so just close.
    func dismissScenePicker() {
        let hadPending = pendingSceneForward != nil
        pendingSceneForward = nil
        onHideScenePicker?()
        if hadPending {
            showOverlayFlash(title: "已收起场景选择", subtitle: "内容已存入 Context 并在剪贴板中，可直接 ⌘V", isError: false)
        }
    }

    private func openSceneDeepLink(
        preset: ScenePreset,
        fileURL: URL?,
        attachments: [URL],
        bundleText: String,
        title: String,
        toastTitle: String
    ) {
        let basePrompt = preset.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = basePrompt.isEmpty ? Self.codexDeepLinkPrompt : basePrompt
        let url: URL?
        if let fileURL {
            let payload = Self.fileRefPayload(fileURL: fileURL, attachments: attachments)
            url = CodexDeliveryHelper.codexDeepLinkURL(promptPrefix: "\(prefix)\n\n\(payload)")
        } else {
            url = CodexDeliveryHelper.codexDeepLinkURL(promptPrefix: prefix, inlineSnippet: bundleText)
        }
        guard let url else {
            showOverlayFlash(title: "无法生成 Codex 链接", subtitle: "内容已复制到剪贴板，可手动 ⌘V", isError: true)
            return
        }
        if NSWorkspace.shared.open(url) {
            playSuccessSoundIfEnabled()
            showOverlayFlash(title: toastTitle, subtitle: "正文也已复制到剪贴板作为兜底", isError: false)
        } else {
            showOverlayFlash(title: "未找到 Codex「\(title)」", subtitle: "内容已复制到剪贴板，可手动 ⌘V", isError: true)
        }
    }

    // MARK: Share Extension Slots (`pluginkit`, always off the main actor)

    func refreshShareSlotStatusesAsync(notifyToast: Bool = false) {
        shareSlotRefreshGeneration &+= 1
        let generation = shareSlotRefreshGeneration
        let manager = shareExtensionManager
        Task { [weak self] in
            let statuses = await Task.detached(priority: .utility) {
                Self.queryShareSlotStatuses(manager: manager)
            }.value
            guard let self, generation == self.shareSlotRefreshGeneration else { return }
            if self.shareSlotStatuses != statuses { self.shareSlotStatuses = statuses }
            if notifyToast {
                let enabled = statuses.filter { $0.state == .enabled }.count
                self.showToast("已刷新微信转发入口状态 · \(enabled)/\(statuses.count) 个已启用")
            }
        }
    }

    func setShareSlotEnabled(_ slot: ShareSlotStatus, enabled: Bool) {
        let manager = shareExtensionManager
        let bundleID = slot.bundleID
        isUpdatingShareSlots = true
        Task { [weak self] in
            let ok = await Task.detached(priority: .userInitiated) {
                manager.setEnabled(enabled, bundleID: bundleID)
            }.value
            guard let self else { return }
            self.isUpdatingShareSlots = false
            if !ok {
                self.showToast("切换「\(slot.shortName)」失败，请先点「重新注册入口」", isError: true)
            } else {
                self.showToast(enabled ? "已在微信转发菜单启用「\(slot.shortName)」" : "已从微信转发菜单隐藏「\(slot.shortName)」")
            }
            self.refreshShareSlotStatusesAsync()
        }
    }

    func registerShareExtensionsNow() {
        shareSlotRefreshGeneration &+= 1
        let generation = shareSlotRefreshGeneration
        let manager = shareExtensionManager
        let bundleURL = Bundle.main.bundleURL
        let priorStates = Dictionary(uniqueKeysWithValues: shareSlotStatuses.map { ($0.bundleID, $0.state) })
        isUpdatingShareSlots = true
        Task { [weak self] in
            let (registered, statuses) = await Task.detached(priority: .userInitiated) { () -> (Int, [ShareSlotStatus]) in
                let count = manager.registerAppExtensions(in: bundleURL)
                var states = Self.queryShareSlotStatuses(manager: manager)
                let defaults = Set(ShareSlotAction.shippedSlots.filter(\.defaultEnabled).map(\.rawValue))
                var changed = false
                // Only auto-enable newly registered slots; NEVER silently re-enable one the user explicitly disabled!
                for slot in states where defaults.contains(slot.actionRawValue) && slot.state == .disabled {
                    if priorStates[slot.bundleID] != .disabled {
                        if manager.setEnabled(true, bundleID: slot.bundleID) { changed = true }
                    }
                }
                if changed { states = Self.queryShareSlotStatuses(manager: manager) }
                return (count, states)
            }.value
            guard let self else { return }
            // ALWAYS clear `isUpdatingShareSlots` even if a concurrent refresh bumped `shareSlotRefreshGeneration`!
            self.isUpdatingShareSlots = false
            guard generation == self.shareSlotRefreshGeneration else { return }
            self.shareSlotStatuses = statuses
            let enabled = statuses.filter { $0.state == .enabled }.count
            if registered == 0 && statuses.allSatisfy({ $0.state == .notRegistered }) {
                self.lastDiagnosticErrorCode = .shareExtensionNotRegistered
                self.showToast("未找到转发入口：请从 /Applications 打开 WeChat for Agent.app 后重试", isError: true)
            } else {
                if self.lastDiagnosticErrorCode == .shareExtensionNotRegistered {
                    self.lastDiagnosticErrorCode = nil
                }
                self.showToast("已注册微信转发入口 · \(enabled)/\(statuses.count) 个已启用")
            }
        }
    }

    nonisolated private static func queryShareSlotStatuses(manager: ShareExtensionManager) -> [ShareSlotStatus] {
        let actions = ShareSlotAction.shippedSlots
        let states = manager.queryStates(for: actions.map { $0.extensionBundleID() })
        return actions.map { action in
            let bundleID = action.extensionBundleID()
            return ShareSlotStatus(
                id: action.rawValue,
                actionRawValue: action.rawValue,
                displayName: action.displayName,
                shortName: action.shortName,
                bundleID: bundleID,
                state: states[bundleID] ?? .notRegistered
            )
        }
    }

    // MARK: Scene Presets

    func upsertScenePreset(_ preset: ScenePreset) {
        do {
            scenePresets = try scenePresetStore.upsert(preset)
            showToast("已保存场景「\(preset.name)」")
        } catch {
            showToast("保存场景失败：\(error.localizedDescription)", isError: true)
        }
    }

    func deleteScenePreset(id: String) {
        do {
            scenePresets = try scenePresetStore.delete(id: id)
            if !scenePresets.contains(where: { $0.id == selectedBatchSceneID }) {
                selectedBatchSceneID = ScenePreset.plainID
            }
        } catch {
            showToast("删除场景失败：\(error.localizedDescription)", isError: true)
        }
    }

    func resetScenePresets() {
        do {
            try scenePresetStore.resetToDefaults()
            scenePresets = scenePresetStore.load()
            selectedBatchSceneID = ScenePreset.plainID
            showToast("场景模板已恢复默认")
        } catch {
            showToast("恢复默认失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - User-Initiated PII-Free Diagnostics & Feedback (100% Local)

    func copyDiagnosticsForFeedback() {
        collectDiagnosticSnapshotAsync { [weak self] snapshot in
            guard let self else { return }
            self.copyDiagnosticsSnapshotToPasteboard(snapshot)
        }
    }

    private func copyDiagnosticsSnapshotToPasteboard(_ snapshot: DiagnosticFeedbackSnapshot) {
        let markdown = DiagnosticFeedbackFormatter.renderMarkdownBlock(snapshot)
        guard copyToPasteboard(markdown) else {
            showToast("写入剪贴板失败，请重试", isError: true)
            showOverlayFlash(
                title: "复制脱敏诊断失败",
                subtitle: "未能写入剪贴板，请重试",
                isError: true,
                durationSeconds: 2.6
            )
            return
        }
        playSuccessSoundIfEnabled()
        showToast("已复制脱敏诊断信息（不含任何聊天内容）")
        showOverlayFlash(
            title: "已复制脱敏诊断信息",
            subtitle: "仅含版本与权限状态，可直接贴到 GitHub Issue 或发给作者",
            isError: false,
            durationSeconds: 2.6
        )
    }

    func openGitHubFeedbackIssue(category: FeedbackCategory? = nil) {
        collectDiagnosticSnapshotAsync { [weak self] snapshot in
            guard let self else { return }
            guard let url = DiagnosticFeedbackFormatter.buildGitHubIssueURL(
                snapshot: snapshot,
                category: category
            ) else {
                self.copyDiagnosticsSnapshotToPasteboard(snapshot)
                return
            }
            if NSWorkspace.shared.open(url) {
                self.showToast("已打开 GitHub 反馈页并自动预填脱敏诊断")
                self.showOverlayFlash(
                    title: "已打开 GitHub 反馈页",
                    subtitle: "脱敏诊断已自动预填，仅需简述问题或拖入截图",
                    isError: false,
                    durationSeconds: 2.4
                )
            } else {
                let markdown = DiagnosticFeedbackFormatter.renderMarkdownBlock(snapshot)
                let copied = self.copyToPasteboard(markdown)
                self.showToast(
                    copied ? "无法打开浏览器，已将脱敏诊断复制到剪贴板" : "无法打开浏览器且复制诊断失败",
                    isError: true
                )
                self.showOverlayFlash(
                    title: copied ? "无法打开浏览器，已复制诊断" : "反馈页打开失败",
                    subtitle: copied
                        ? "脱敏诊断已复制到剪贴板，可手动贴到 GitHub Issue 或发给作者"
                        : "请稍后重试，或在终端运行 wechat-ctx doctor --markdown",
                    isError: true,
                    durationSeconds: 3.2
                )
            }
        }
    }

    func openXFeedbackPage() {
        guard let url = URL(string: "https://x.com/BENZEMA_zzzzzz") else { return }
        _ = NSWorkspace.shared.open(url)
    }

    private func collectDiagnosticSnapshotAsync(
        completion: @escaping @MainActor (DiagnosticFeedbackSnapshot) -> Void
    ) {
        guard !isCollectingDiagnostics else { return }
        isCollectingDiagnostics = true

        let perms = refreshPermissions(notifyDock: false)
        let liveVerified = CaptureBoundary.isLiveScreenCaptureVerified()
        let settingsSnapshot = settings
        let hotKeys = hotKeyConflicts
        let lastErr = lastDiagnosticErrorCode
        let repo = unifiedRepository
        let manager = shareExtensionManager
        let bundleURL = Bundle.main.bundleURL
        let infoDict = Bundle.main.infoDictionary
        let appVersion = (infoDict?["CFBundleShortVersionString"] as? String) ?? "unknown"
        let appBuild = (infoDict?["CFBundleVersion"] as? String) ?? "unknown"

        Task { [weak self] in
            let snapshot = await Task.detached(priority: .userInitiated) { () -> DiagnosticFeedbackSnapshot in
                let scDiag = CaptureBoundary.inspectScreenCaptureDiagnostic(bundleURL: bundleURL)
                let signingMode = BundleEnvironmentInspector.inspectCodesignMode(bundlePath: scDiag.runningBundlePath)
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                let installLoc = InstallLocationKind.classify(
                    bundlePath: scDiag.runningBundlePath,
                    homeDirectory: home
                )
                let wechatVersion = BundleEnvironmentInspector.readInstalledWeChatVersion()
                // Always query fresh live state (never stale UI cache) so diagnostics reflect
                // recent System Settings / pluginkit / Skill / CLI changes accurately.
                let freshShareSlots = Self.queryShareSlotStatuses(manager: manager)
                let shareStateStr = freshShareSlots.first
                    .map { DiagnosticFeedbackSnapshot.formatShareExtensionState($0.state) }
                    ?? "unknown"

                let freshInstaller = AgentSkillInstaller()
                let cliInstalledNow = freshInstaller.isCLIInstalled()
                let cliPath = freshInstaller.effectiveCLIBinaryPath()
                let codexStatusStr = DiagnosticFeedbackSnapshot.formatSkillStatus(
                    freshInstaller.status(
                        for: .codex,
                        exportDirectory: settingsSnapshot.exportDirectoryURL,
                        cliBinaryPath: cliPath
                    )
                )
                let claudeStatusStr = DiagnosticFeedbackSnapshot.formatSkillStatus(
                    freshInstaller.status(
                        for: .claudeCode,
                        exportDirectory: settingsSnapshot.exportDirectoryURL,
                        cliBinaryPath: cliPath
                    )
                )
                let repoStatus = repo.status(settings: settingsSnapshot)

                return DiagnosticFeedbackSnapshot(
                    appVersion: appVersion,
                    appBuild: appBuild,
                    macOSVersion: BundleEnvironmentInspector.currentMacOSVersion(),
                    architecture: BundleEnvironmentInspector.currentArchitecture(),
                    wechatVersion: wechatVersion,
                    installLocation: installLoc,
                    runningBundlePath: scDiag.runningBundlePath,
                    duplicateAppBundlePaths: scDiag.duplicateAppBundlePaths,
                    signingMode: signingMode,
                    hasScreenRecordingPermission: perms.hasScreenRecording,
                    preflightScreenRecordingGranted: scDiag.preflightGranted,
                    liveScreenCaptureVerified: liveVerified,
                    hasAccessibilityPermission: perms.hasAccessibility,
                    shareExtensionState: shareStateStr,
                    codexSkillStatus: codexStatusStr,
                    claudeSkillStatus: claudeStatusStr,
                    cliInstalled: cliInstalledNow,
                    localArchiveChatCount: repoStatus.localArchiveChatCount,
                    localArchiveMessageCount: repoStatus.localArchiveMessageCount,
                    latestLocalArchiveUpdatedAt: repoStatus.latestLocalArchiveUpdatedAt,
                    rawMemoryHubEnabled: repoStatus.rawMemoryHubEnabled,
                    rawMemoryHubAvailable: repoStatus.rawMemoryHubAvailable,
                    externalSourceDirCount: repoStatus.externalSourceDirs.count,
                    companionDockEnabled: settingsSnapshot.companionDockEnabled,
                    hotKeyConflicts: hotKeys,
                    lastErrorCode: lastErr,
                    homeDirectory: home
                )
            }.value
            await MainActor.run {
                self?.isCollectingDiagnostics = false
                completion(snapshot)
            }
        }
    }

    // MARK: Pure Helpers

    nonisolated static func shareDraft(from parsed: ParsedNativeForward) -> ChatSessionDraft {
        ChatSessionDraft(
            title: parsed.title,
            isGroup: parsed.isGroup,
            source: .fileImport,
            messages: parsed.messages,
            sourceDetail: "微信原生转发"
        )
    }

    nonisolated static func fileRefPayload(fileURL: URL, attachments: [URL]) -> String {
        var lines = [CodexDeliveryHelper.codexReference(for: fileURL)]
        if !attachments.isEmpty {
            lines.append("附件：" + attachments.map { CodexDeliveryHelper.codexReference(for: $0) }.joined(separator: " "))
        }
        return lines.joined(separator: "\n")
    }

    nonisolated static func countLabel(_ count: Int, attachments: Int) -> String {
        if count == 0, attachments > 0 { return "\(attachments) 个附件" }
        let attPart = attachments > 0 ? " + \(attachments) 个附件" : ""
        return "\(count) 条\(attPart)"
    }
}
