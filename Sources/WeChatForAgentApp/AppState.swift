import AppKit
import Combine
import Foundation
import WeChatCaptureEngine
import WeChatForAgentCore

@MainActor
final class AppState: ObservableObject {
    enum CopyMode {
        case codexReference
        case codexPrompt
        case fullMarkdown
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
    @Published var pendingDraft: ChatSessionDraft? = nil
    @Published var isImportingFiles: Bool = false

    let captureController = CaptureSessionController()

    private let settingsStore = SettingsStore()
    private let parser = ClipboardAndFileParser()
    private let exporter = MarkdownExporter()
    private let skillInstaller = AgentSkillInstaller()
    private let rawMemoryBridge = RawMemoryBridge()
    private var toastTask: Task<Void, Never>?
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

        captureController.onSessionFinished = { [weak self] draft in
            guard let self else { return }
            self.onHideHUD?()
            self.pendingDraft = draft
            self.onOpenReviewWindow?()
        }

        captureController.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                guard let self else { return }
                if phase == .idle {
                    self.onHideHUD?()
                }
            }
            .store(in: &cancellables)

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

    // MARK: - Capture Flow

    func startCapture(autoScroll: Bool) {
        hasScreenRecordingPermission = CaptureBoundary.hasScreenCapturePermission()
        hasAccessibilityPermission = CaptureBoundary.hasAccessibilityPermission()

        if !hasScreenRecordingPermission {
            _ = CaptureBoundary.requestScreenCapturePermission()
            showToast("请先授予「屏幕录制」权限（也可直接使用剪贴板或文件导入）", isError: true)
            return
        }

        if autoScroll && !hasAccessibilityPermission {
            _ = CaptureBoundary.requestAccessibilityPermission(prompt: true)
            showToast("自动滚屏需先在系统设置勾选「辅助功能」，本次先以手动滚屏启动", isError: false)
        }

        onClosePopover?()
        onShowHUD?()
        captureController.startSession(
            autoScroll: autoScroll && hasAccessibilityPermission,
            depth: settings.autoScrollDepth
        )
    }

    func toggleCaptureFromHotKey() {
        if captureController.phase == .capturing {
            finishCapture()
        } else {
            startCapture(autoScroll: false)
        }
    }

    func finishCapture() {
        let draft = captureController.finishSession()
        if draft == nil {
            onHideHUD?()
            showToast("暂未捕获到微信消息，请确认已打开聊天窗口", isError: true)
        }
    }

    func cancelCapture() {
        captureController.cancelSession()
        onHideHUD?()
    }

    // MARK: - Clipboard & File Import Flow

    func importFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("剪贴板里没有文本内容", isError: true)
            return
        }
        do {
            let draft = try parser.parsePastedText(text, selfNames: settings.selfNames, source: .clipboardPaste)
            onClosePopover?()
            pendingDraft = draft
            onOpenReviewWindow?()
        } catch {
            showToast("未能识别微信聊天格式：\(error.localizedDescription)", isError: true)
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
                    self.pendingDraft = single
                    self.onOpenReviewWindow?()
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
                        // Push redacted draft when redaction is enabled!
                        let safeDraft = res.exportedDraft
                        Task { _ = await self.rawMemoryBridge.push(draft: safeDraft, endpoint: rawMemoryEndpoint) }
                    }
                }
                self.refreshAllState()
                let indexURL = exportRoot.appendingPathComponent("INDEX.md")
                self.copyToPasteboard(self.exporter.codexReference(for: indexURL))
                self.showToast("已批量导入 \(drafts.count) 个会话（+\(totalAdded) 条），已复制 INDEX 路径给 Codex")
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

    // MARK: - Commit Export & Copy to Codex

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
            case .codexReference:
                let ref = exporter.codexReference(for: result.summary.fileURL)
                copyToPasteboard(ref)
                showToast("已保存并复制 \(ref) — 切回 Codex 直接粘贴即可")
            case .codexPrompt:
                let prompt = exporter.codexPromptSnippet(for: result.summary)
                copyToPasteboard(prompt)
                showToast("已复制带引导词的 Codex 上下文引用")
            case .fullMarkdown:
                copyToPasteboard(result.markdown)
                showToast("已保存并复制完整 Markdown（\(result.summary.messageCount) 条）")
            }

            pendingDraft = nil
            refreshAllState()
            return result
        } catch {
            showToast("导出失败：\(error.localizedDescription)", isError: true)
            return nil
        }
    }

    func copyCodexReference(for summary: ExportedChatSummary) {
        let ref = exporter.codexReference(for: summary.fileURL)
        copyToPasteboard(ref)
        showToast("已复制 \(ref) 给 Codex")
    }

    func copyCodexIndexReference() {
        let indexURL = settings.exportDirectoryURL.appendingPathComponent("INDEX.md")
        if !FileManager.default.fileExists(atPath: indexURL.path) {
            try? exporter.rebuildIndex(in: settings.exportDirectoryURL)
        }
        let ref = exporter.codexReference(for: indexURL)
        copyToPasteboard(ref)
        showToast("已复制总索引 \(ref) 给 Codex")
    }

    func copyCodexPrompt(for summary: ExportedChatSummary) {
        copyToPasteboard(exporter.codexPromptSnippet(for: summary))
        showToast("已复制 Codex 引导提示词")
    }

    func copyFullMarkdown(for summary: ExportedChatSummary) {
        guard let text = try? String(contentsOf: summary.fileURL, encoding: .utf8) else {
            showToast("无法读取文件内容", isError: true)
            return
        }
        copyToPasteboard(text)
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
            try? await Task.sleep(nanoseconds: 3_600_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    private func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
