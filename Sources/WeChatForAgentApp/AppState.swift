import AppKit
import Combine
import Foundation
import WeChatCaptureEngine
import WeChatForAgentCore

@MainActor
final class AppState: ObservableObject {
    enum CopyMode {
        case compactText
        case codexReference
        case codexPrompt
        case fullMarkdown
    }

    struct HUDFlashBanner: Equatable {
        let title: String
        let subtitle: String
        let isError: Bool
    }

    @Published var settings: AppSettings
    @Published var exportedChats: [ExportedChatSummary] = []
    @Published var searchQuery: String = ""
    @Published var codexSkillStatus: AgentSkillInstaller.InstallStatus = .notInstalled(clientDetected: false)
    @Published var claudeSkillStatus: AgentSkillInstaller.InstallStatus = .notInstalled(clientDetected: false)
    @Published var hasScreenRecordingPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var clipboardHasWeChatThread: Bool = false
    @Published var clipboardPreviewSnippet: String = ""
    @Published var toastMessage: String? = nil
    @Published var toastIsError: Bool = false
    @Published var hudFlashBanner: HUDFlashBanner? = nil
    @Published var pendingDraft: ChatSessionDraft? = nil
    @Published var isImportingFiles: Bool = false

    let captureController = CaptureSessionController()

    private let settingsStore = SettingsStore()
    private let parser = ClipboardAndFileParser()
    private let exporter = MarkdownExporter()
    private let skillInstaller = AgentSkillInstaller()
    private let rawMemoryBridge = RawMemoryBridge()
    private var toastTask: Task<Void, Never>?
    private var hudFlashTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    var onOpenReviewWindow: (() -> Void)?
    var onClosePopover: (() -> Void)?
    var onShowHUD: (() -> Void)?
    var onHideHUD: (() -> Void)?
    var onOpenSettingsWindow: (() -> Void)?

    init() {
        let loaded = settingsStore.load()
        self.settings = loaded
        self.captureController.autoScrollDepth = loaded.autoScrollDepth

        // Zero-modal instant clipboard delivery when capture finishes!
        captureController.onSessionFinished = { [weak self] draft in
            guard let self else { return }
            self.deliverInstantClipboard(draft: draft)
        }

        captureController.onSessionCancelled = { [weak self] in
            guard let self else { return }
            self.showHUDFlash(
                title: "已取消抓取",
                subtitle: "剪贴板未被修改",
                isError: false,
                durationSeconds: 1.2
            )
        }

        refreshAllState()
    }

    var filteredChats: [ExportedChatSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return exportedChats }
        return exportedChats.filter {
            $0.title.lowercased().contains(q)
                || $0.source.displayName.lowercased().contains(q)
                || ($0.dateRange?.lowercased().contains(q) ?? false)
        }
    }

    func refreshAllState() {
        hasScreenRecordingPermission = CaptureBoundary.hasScreenCapturePermission()
        hasAccessibilityPermission = CaptureBoundary.hasAccessibilityPermission()
        exportedChats = exporter.listExportedChats(in: settings.exportDirectoryURL)
        codexSkillStatus = skillInstaller.status(for: .codex, exportDirectory: settings.exportDirectoryURL)
        claudeSkillStatus = skillInstaller.status(for: .claudeCode, exportDirectory: settings.exportDirectoryURL)
        refreshClipboardDetection()
    }

    func refreshClipboardDetection() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            clipboardHasWeChatThread = false
            clipboardPreviewSnippet = ""
            return
        }
        // Don't re-flag our own already-cleaned compact output
        if text.hasPrefix("[微信聊天 · ") {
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

    func saveSettings(_ updated: AppSettings, refreshChats: Bool = true) {
        let dirChanged = updated.exportDirectoryPath != settings.exportDirectoryPath
        settings = updated
        captureController.autoScrollDepth = updated.autoScrollDepth
        do {
            try settingsStore.save(updated)
        } catch {
            showToast("保存设置失败：\(error.localizedDescription)", isError: true)
        }
        if refreshChats || dirChanged {
            refreshAllState()
        }
    }

    // MARK: - One-Keystroke Instant Capture Flow

    /// Starts capture immediately. Auto-scroll engages automatically whenever Accessibility permission is available,
    /// falling back seamlessly to manual scrolling otherwise — zero extra clicks needed.
    func startInstantCapture(preferAutoScroll: Bool = true) {
        hudFlashTask?.cancel()
        hudFlashBanner = nil
        hasScreenRecordingPermission = CaptureBoundary.hasScreenCapturePermission()
        hasAccessibilityPermission = CaptureBoundary.hasAccessibilityPermission()

        if !hasScreenRecordingPermission {
            _ = CaptureBoundary.requestScreenCapturePermission()
            showToast("请先授予「屏幕录制」权限（也可直接使用剪贴板清洗或拖入文件）", isError: true)
            showHUDFlash(
                title: "需要「屏幕录制」权限",
                subtitle: "请在系统设置 → 隐私与安全性 → 屏幕录制勾选 WeChat for Agent",
                isError: true,
                durationSeconds: 3.0
            )
            return
        }

        onClosePopover?()
        onShowHUD?()
        captureController.startSession(
            autoScroll: preferAutoScroll && hasAccessibilityPermission,
            depth: settings.autoScrollDepth
        )
    }

    func toggleCaptureFromHotKey() {
        if captureController.phase == .capturing {
            finishCapture()
        } else {
            startInstantCapture(preferAutoScroll: true)
        }
    }

    func finishCapture() {
        let draft = captureController.finishSession()
        if draft == nil {
            showHUDFlash(
                title: "未识别到微信聊天消息",
                subtitle: "请确认已打开微信聊天窗口后重试",
                isError: true,
                durationSeconds: 2.0
            )
        }
    }

    func cancelCapture() {
        captureController.cancelSession()
    }

    // MARK: - Zero-Modal Instant Clipboard Delivery

    private func deliverInstantClipboard(draft: ChatSessionDraft) {
        let redaction = settings.defaultRedaction
        let exportRoot = settings.exportDirectoryURL
        let mergeExisting = settings.mergeExistingSession
        let outputMode = settings.clipboardOutputMode
        let pushRawMemory = settings.rawMemorySyncEnabled
        let rawMemoryEndpoint = settings.rawMemoryEndpoint

        do {
            // 1. Format compact clipboard payload & write to system pasteboard IMMEDIATELY (zero latency!)
            let (compactText, compactStats) = exporter.renderCompactClipboardText(draft: draft, redaction: redaction)
            let result = try exporter.export(
                draft: draft,
                to: exportRoot,
                redaction: redaction,
                mergeExisting: mergeExisting
            )

            let finalClipboard: String
            let subtitle: String
            switch outputMode {
            case .compactText:
                finalClipboard = compactText
                let redactNote = (redaction.enabled && compactStats.total > 0) ? "（已脱敏 \(compactStats.total) 处）" : ""
                subtitle = "直接切回 Agent 按 ⌘V 粘贴即可\(redactNote)"
            case .codexFileRef:
                let ref = exporter.codexReference(for: result.summary.fileURL)
                finalClipboard = ref
                subtitle = "已复制 \(ref) — 直接粘进 Codex"
            }

            copyToPasteboard(finalClipboard)
            playSuccessSoundIfEnabled()

            if pushRawMemory {
                let safeDraft = result.exportedDraft
                Task { _ = await rawMemoryBridge.push(draft: safeDraft, endpoint: rawMemoryEndpoint) }
            }

            refreshAllState()
            let title = "已复制 \(draft.nonGapMessageCount) 条「\(draft.title)」"
            showToast("\(title) · \(subtitle)")
            showHUDFlash(title: title, subtitle: subtitle, isError: false, durationSeconds: 2.0)
        } catch {
            showToast("导出失败：\(error.localizedDescription)", isError: true)
            showHUDFlash(title: "导出失败", subtitle: error.localizedDescription, isError: true, durationSeconds: 2.5)
        }
    }

    // MARK: - Zero-Modal Clipboard Clean & File Import

    /// Cleans WeChat copy-paste / merged-forward text straight back into the clipboard with zero popup dialogs.
    func cleanClipboardInstant() {
        guard let text = NSPasteboard.general.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("剪贴板里没有文本内容", isError: true)
            return
        }
        do {
            let draft = try parser.parsePastedText(text, selfNames: settings.selfNames, source: .clipboardPaste)
            onClosePopover?()
            deliverInstantClipboard(draft: draft)
        } catch {
            showToast("剪贴板内容不像微信聊天记录：\(error.localizedDescription)", isError: true)
        }
    }

    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty, !isImportingFiles else { return }
        isImportingFiles = true
        let selfNames = settings.selfNames
        let exportRoot = settings.exportDirectoryURL
        let defaultRedaction = settings.defaultRedaction
        let mergeExisting = settings.mergeExistingSession
        let pushRawMemory = settings.rawMemorySyncEnabled
        let rawMemoryEndpoint = settings.rawMemoryEndpoint

        Task { [weak self] in
            guard let self else { return }
            defer { self.isImportingFiles = false }
            do {
                let drafts = try await Task.detached(priority: .userInitiated) {
                    let bgParser = ClipboardAndFileParser()
                    return try bgParser.parseFiles(at: urls, selfNames: selfNames)
                }.value

                if drafts.count == 1, let single = drafts.first {
                    self.onClosePopover?()
                    self.deliverInstantClipboard(draft: single)
                    return
                }

                // Batch import (e.g. ZIP bundle with multiple conversations) off MainActor
                let results = try await Task.detached(priority: .userInitiated) {
                    let bgExporter = MarkdownExporter()
                    var out: [ExportResult] = []
                    for draft in drafts {
                        let res = try bgExporter.export(
                            draft: draft,
                            to: exportRoot,
                            redaction: defaultRedaction,
                            mergeExisting: mergeExisting
                        )
                        out.append(res)
                    }
                    return out
                }.value

                let totalAdded = results.reduce(0) { $0 + $1.addedCount }
                if pushRawMemory {
                    for res in results {
                        let safeDraft = res.exportedDraft
                        Task { _ = await self.rawMemoryBridge.push(draft: safeDraft, endpoint: rawMemoryEndpoint) }
                    }
                }
                self.refreshAllState()
                let indexURL = exportRoot.appendingPathComponent("INDEX.md")
                let ref = self.exporter.codexReference(for: indexURL)
                self.copyToPasteboard(ref)
                self.playSuccessSoundIfEnabled()
                self.showToast("已批量导入 \(drafts.count) 个会话（+\(totalAdded) 条），已复制 \(ref)")
                self.showHUDFlash(
                    title: "已导入 \(drafts.count) 个微信会话",
                    subtitle: "已复制索引 \(ref) — 直接粘进 Codex",
                    isError: false,
                    durationSeconds: 2.2
                )
            } catch {
                self.showToast("导入失败：\(error.localizedDescription)", isError: true)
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

    // MARK: - Optional Review & Existing Chat Actions

    func openPreviewForExistingChat(_ summary: ExportedChatSummary) {
        guard let md = try? String(contentsOf: summary.fileURL, encoding: .utf8),
              let compact = exporter.compactClipboardText(fromArchivedFile: summary.fileURL) else {
            showToast("无法读取文件", isError: true)
            return
        }
        // Build lightweight draft so power users can still inspect/re-redact an existing chat on demand.
        if let parsed = try? parser.parsePastedText(compact, fallbackTitle: summary.title, selfNames: settings.selfNames, source: summary.source) {
            onClosePopover?()
            pendingDraft = parsed
            onOpenReviewWindow?()
        } else {
            copyToPasteboard(md)
            showToast("已复制「\(summary.title)」全文")
        }
    }

    func renderPreview(for draft: ChatSessionDraft, redaction: RedactionOptions) -> (markdown: String, stats: RedactionStats) {
        exporter.renderPreviewMarkdown(draft: draft, redaction: redaction)
    }

    @discardableResult
    func commitExport(
        draft: ChatSessionDraft,
        redaction: RedactionOptions,
        mergeExisting: Bool,
        copyMode: CopyMode
    ) -> ExportResult? {
        do {
            let result = try exporter.export(
                draft: draft,
                to: settings.exportDirectoryURL,
                redaction: redaction,
                mergeExisting: mergeExisting
            )
            if settings.rawMemorySyncEnabled {
                let safeDraft = result.exportedDraft
                let endpoint = settings.rawMemoryEndpoint
                Task { _ = await rawMemoryBridge.push(draft: safeDraft, endpoint: endpoint) }
            }

            switch copyMode {
            case .compactText:
                let (compact, _) = exporter.renderCompactClipboardText(draft: draft, redaction: redaction)
                copyToPasteboard(compact)
                showToast("已复制 \(result.summary.messageCount) 条聊天正文 — 直接 ⌘V 粘贴")
            case .codexReference:
                let ref = exporter.codexReference(for: result.summary.fileURL)
                copyToPasteboard(ref)
                showToast("已保存并复制 \(ref) — 切回 Codex 直接粘贴即可")
            case .codexPrompt:
                copyToPasteboard(exporter.codexPromptSnippet(for: result.summary))
                showToast("已复制带引导词的 Codex 上下文引用")
            case .fullMarkdown:
                copyToPasteboard(result.markdown)
                showToast("已保存并复制完整 Markdown（\(result.summary.messageCount) 条）")
            }

            playSuccessSoundIfEnabled()
            pendingDraft = nil
            refreshAllState()
            return result
        } catch {
            showToast("导出失败：\(error.localizedDescription)", isError: true)
            return nil
        }
    }

    /// Primary 1-click action on any exported chat row: copies clean compact text straight to clipboard!
    func copyCompactText(for summary: ExportedChatSummary) {
        guard let text = exporter.compactClipboardText(fromArchivedFile: summary.fileURL) else {
            copyFullMarkdown(for: summary)
            return
        }
        copyToPasteboard(text)
        playSuccessSoundIfEnabled()
        showToast("已复制「\(summary.title)」(\(summary.messageCount) 条) — 直接 ⌘V 粘贴")
    }

    func copyCodexReference(for summary: ExportedChatSummary) {
        let ref = exporter.codexReference(for: summary.fileURL)
        copyToPasteboard(ref)
        playSuccessSoundIfEnabled()
        showToast("已复制 \(ref) 给 Codex")
    }

    func copyCodexIndexReference() {
        let indexURL = settings.exportDirectoryURL.appendingPathComponent("INDEX.md")
        if !FileManager.default.fileExists(atPath: indexURL.path) {
            try? exporter.rebuildIndex(in: settings.exportDirectoryURL)
        }
        let ref = exporter.codexReference(for: indexURL)
        copyToPasteboard(ref)
        playSuccessSoundIfEnabled()
        showToast("已复制总索引 \(ref) 给 Codex")
    }

    func copyCodexPrompt(for summary: ExportedChatSummary) {
        copyToPasteboard(exporter.codexPromptSnippet(for: summary))
        playSuccessSoundIfEnabled()
        showToast("已复制 Codex 引导提示词")
    }

    func copyFullMarkdown(for summary: ExportedChatSummary) {
        guard let text = try? String(contentsOf: summary.fileURL, encoding: .utf8) else {
            showToast("无法读取文件内容", isError: true)
            return
        }
        copyToPasteboard(text)
        playSuccessSoundIfEnabled()
        showToast("已复制完整 Markdown（\(summary.messageCount) 条）")
    }

    func deleteChat(_ summary: ExportedChatSummary) {
        do {
            try exporter.deleteExportedChat(fileURL: summary.fileURL, in: settings.exportDirectoryURL)
            refreshAllState()
            showToast("已删除「\(summary.title)」")
        } catch {
            showToast("删除失败：\(error.localizedDescription)", isError: true)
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

    // MARK: - Codex & Optional Secondary Skill Installation

    func installSkill(for target: AgentSkillInstaller.AgentTarget) {
        do {
            try FileManager.default.createDirectory(at: settings.exportDirectoryURL, withIntermediateDirectories: true)
            try? exporter.rebuildIndex(in: settings.exportDirectoryURL)
            let path = try skillInstaller.install(for: target, exportDirectory: settings.exportDirectoryURL)
            refreshAllState()
            showToast("已为 \(target.displayName) 安装轻量 Skill（\(path.lastPathComponent)）")
        } catch {
            showToast("安装 \(target.displayName) Skill 失败：\(error.localizedDescription)", isError: true)
        }
    }

    func uninstallSkill(for target: AgentSkillInstaller.AgentTarget) {
        do {
            try skillInstaller.uninstall(for: target)
            refreshAllState()
            showToast("已卸载 \(target.displayName) Skill")
        } catch {
            showToast("卸载失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Permissions & Utilities

    func openScreenRecordingSettings() {
        _ = CaptureBoundary.requestScreenCapturePermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAccessibilitySettings() {
        _ = CaptureBoundary.requestAccessibilityPermission(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择微信 Markdown 导出目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = settings.exportDirectoryURL
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let picked = panel.url {
            var next = settings
            next.exportDirectoryPath = picked.path
            saveSettings(next)
            showToast("导出目录已更新为 \(next.displayExportPath)")
        }
    }

    func showToast(_ message: String, isError: Bool = false) {
        toastTask?.cancel()
        toastMessage = message
        toastIsError = isError
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    func showHUDFlash(title: String, subtitle: String, isError: Bool, durationSeconds: Double) {
        hudFlashTask?.cancel()
        hudFlashBanner = HUDFlashBanner(title: title, subtitle: subtitle, isError: isError)
        onShowHUD?()
        hudFlashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(durationSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.hudFlashBanner = nil
            if self?.captureController.phase == .idle {
                self?.onHideHUD?()
            }
        }
    }

    private func playSuccessSoundIfEnabled() {
        guard settings.playCompletionSound else { return }
        if let sound = NSSound(named: NSSound.Name("Pop")) ?? NSSound(named: NSSound.Name("Glass")) {
            sound.volume = 0.45
            sound.play()
        }
    }

    private func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
