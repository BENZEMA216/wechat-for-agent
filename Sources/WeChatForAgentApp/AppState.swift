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

    struct OverlayToast: Equatable {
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
    @Published var overlayToast: OverlayToast? = nil
    @Published var pendingDraft: ChatSessionDraft? = nil
    @Published var isImportingFiles: Bool = false

    let archiveCoordinator = ArchiveCoordinator()
    let collector: AmbientWeChatCollector

    private let settingsStore = SettingsStore()
    private let parser = ClipboardAndFileParser()
    private let exporter = MarkdownExporter()
    private let skillInstaller = AgentSkillInstaller()
    private var toastTask: Task<Void, Never>?
    private var overlayTask: Task<Void, Never>?

    var onOpenReviewWindow: (() -> Void)?
    var onClosePopover: (() -> Void)?
    var onShowOverlayToast: (() -> Void)?
    var onHideOverlayToast: (() -> Void)?
    var onOpenQuickPicker: (() -> Void)?
    var onOpenSettingsWindow: (() -> Void)?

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

        refreshAllState()
        collector.start()
    }

    var filteredChats: [ExportedChatSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return exportedChats }
        return exportedChats.filter {
            $0.title.lowercased().contains(q)
                || ($0.latestPreview?.lowercased().contains(q) ?? false)
                || $0.source.displayName.lowercased().contains(q)
        }
    }

    func refreshAllState() {
        hasScreenRecordingPermission = CaptureBoundary.hasScreenCapturePermission()
        hasAccessibilityPermission = CaptureBoundary.hasAccessibilityPermission()
        codexSkillStatus = skillInstaller.status(for: .codex, exportDirectory: settings.exportDirectoryURL)
        claudeSkillStatus = skillInstaller.status(for: .claudeCode, exportDirectory: settings.exportDirectoryURL)
        refreshClipboardDetection()
        refreshExportedChatsAsync()
    }

    func refreshExportedChatsAsync() {
        let root = settings.exportDirectoryURL
        let coord = archiveCoordinator
        Task { [weak self] in
            let list = await coord.listChats(in: root)
            await MainActor.run {
                self?.exportedChats = list
            }
        }
    }

    func refreshClipboardDetection() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            clipboardHasWeChatThread = false
            clipboardPreviewSnippet = ""
            return
        }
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
        do {
            try settingsStore.save(updated)
        } catch {
            showToast("保存设置失败：\(error.localizedDescription)", isError: true)
        }
        collector.applyUpdatedSettings()
        if refreshChats || dirChanged {
            refreshAllState()
        }
    }

    func toggleAmbientCollection() {
        var next = settings
        next.ambientEnabled.toggle()
        saveSettings(next, refreshChats: false)
    }

    // MARK: - 0.05s Instant Copy From Collected Archive

    func copyChatInstant(
        _ summary: ExportedChatSummary,
        scope: CopyMessageScope? = nil,
        forceFileRef: Bool = false
    ) {
        let effectiveScope = scope ?? settings.quickCopyScope
        let useFileRef = forceFileRef || (settings.clipboardOutputMode == .codexFileRef && scope == nil)

        if useFileRef {
            let ref = exporter.codexReference(for: summary.fileURL)
            copyToPasteboard(ref)
            playSuccessSoundIfEnabled()
            showToast("已复制 \(ref) 给 Codex")
            showOverlayFlash(
                title: "已复制 @路径「\(summary.title)」",
                subtitle: "\(ref) — 直接 ⌘V 给 Codex",
                isError: false
            )
            return
        }

        guard let packed = exporter.compactClipboardText(
            fromArchivedFile: summary.fileURL,
            scope: effectiveScope,
            redaction: settings.defaultRedaction
        ) else {
            // Fail closed when redaction is enabled: never fall back to copying unredacted raw Markdown!
            if settings.defaultRedaction.enabled {
                showToast("无法读取或脱敏「\(summary.title)」", isError: true)
                return
            }
            copyFullMarkdown(for: summary)
            return
        }

        copyToPasteboard(packed.text)
        playSuccessSoundIfEnabled()
        let title = "已复制「\(packed.title)」\(packed.effectiveScopeLabel)（\(packed.count) 条）"
        let sub = settings.defaultRedaction.enabled ? "已自动脱敏 — 直接 ⌘V 粘贴给 Agent" : "直接 ⌘V 粘贴给 Agent"
        showToast("\(title) · \(sub)")
        showOverlayFlash(title: title, subtitle: sub, isError: false)
    }

    func excludeChat(_ summary: ExportedChatSummary, alsoDeleteFile: Bool = true) {
        var next = settings
        let norm = TextSanitizer.normalizeTitle(summary.title).lowercased()
        let slug = summary.fileURL.deletingPathExtension().lastPathComponent
        if !next.excludedTitles.contains(where: { TextSanitizer.normalizeTitle($0).lowercased() == norm }) {
            next.excludedTitles.append(summary.title)
        }
        // Also record the canonical filename slug in case `summary.title` was previously redacted.
        if !next.excludedTitles.contains(where: { TextSanitizer.safeFileSlug(for: $0).lowercased() == slug.lowercased() }) {
            next.excludedTitles.append(slug)
        }
        saveSettings(next, refreshChats: false)
        collector.forgetSession(title: summary.title)

        let coord = archiveCoordinator
        let root = settings.exportDirectoryURL
        Task { [weak self] in
            if alsoDeleteFile {
                try? await coord.deleteChat(title: summary.title, fileURL: summary.fileURL, in: root)
            } else {
                _ = await coord.invalidate(title: summary.title)
            }
            await MainActor.run {
                self?.refreshExportedChatsAsync()
                self?.showToast("已屏蔽「\(summary.title)」，后续不再收录")
            }
        }
    }

    // MARK: - Secondary Zero-Permission Import (Clipboard Clean / File Drop)

    func cleanClipboardInstant() {
        guard let text = NSPasteboard.general.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("剪贴板里没有文本内容", isError: true)
            return
        }
        do {
            let draft = try parser.parsePastedText(text, selfNames: settings.selfNames, source: .clipboardPaste)
            onClosePopover?()
            exportAndCopyDraftAsync(draft)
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
        let coord = archiveCoordinator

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
                    self.exportAndCopyDraftAsync(single)
                    return
                }

                var totalAdded = 0
                for draft in drafts {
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
                let indexURL = exportRoot.appendingPathComponent("INDEX.md")
                let ref = self.exporter.codexReference(for: indexURL)
                self.copyToPasteboard(ref)
                self.playSuccessSoundIfEnabled()
                self.showToast("已导入 \(drafts.count) 个会话（+\(totalAdded) 条），已复制 \(ref)")
                self.showOverlayFlash(
                    title: "已导入 \(drafts.count) 个微信会话",
                    subtitle: "已复制索引 \(ref) — 直接粘进 Codex",
                    isError: false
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

    private func exportAndCopyDraftAsync(_ draft: ChatSessionDraft) {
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
                let (compact, _) = self.exporter.renderCompactClipboardText(draft: draft, redaction: redaction)
                let result = try await coord.exportExplicit(
                    draft: draft,
                    to: root,
                    redaction: redaction,
                    mergeExisting: mergeExisting,
                    pushRawMemory: pushRaw,
                    rawMemoryEndpoint: endpoint
                )
                if outputMode == .codexFileRef {
                    let ref = self.exporter.codexReference(for: result.summary.fileURL)
                    self.copyToPasteboard(ref)
                    self.showOverlayFlash(title: "已导入「\(draft.title)」", subtitle: "已复制 \(ref) — 直接粘进 Codex", isError: false)
                } else {
                    self.copyToPasteboard(compact)
                    self.showOverlayFlash(title: "已复制 \(draft.nonGapMessageCount) 条「\(draft.title)」", subtitle: "直接 ⌘V 粘贴给 Agent", isError: false)
                }
                self.playSuccessSoundIfEnabled()
                self.refreshExportedChatsAsync()
            } catch {
                self.showToast("导出失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    // MARK: - Lossless Preview & Manual Review Export

    func openPreviewForExistingChat(_ summary: ExportedChatSummary) {
        guard let loadedDraft = exporter.loadDraft(fromArchivedFile: summary.fileURL) else {
            showToast("无法读取会话文件", isError: true)
            return
        }
        onClosePopover?()
        pendingDraft = loadedDraft
        onOpenReviewWindow?()
    }

    func renderPreview(for draft: ChatSessionDraft, redaction: RedactionOptions) -> (markdown: String, stats: RedactionStats) {
        exporter.renderPreviewMarkdown(draft: draft, redaction: redaction)
    }

    func commitExport(
        draft: ChatSessionDraft,
        redaction: RedactionOptions,
        mergeExisting: Bool,
        copyMode: CopyMode,
        onComplete: @escaping () -> Void
    ) {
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
                switch copyMode {
                case .compactText:
                    let (compact, _) = self.exporter.renderCompactClipboardText(draft: draft, redaction: redaction)
                    self.copyToPasteboard(compact)
                    self.showToast("已复制 \(result.summary.messageCount) 条正文 — 直接 ⌘V 粘贴")
                case .codexReference:
                    let ref = self.exporter.codexReference(for: result.summary.fileURL)
                    self.copyToPasteboard(ref)
                    self.showToast("已保存并复制 \(ref) 给 Codex")
                case .codexPrompt:
                    self.copyToPasteboard(self.exporter.codexPromptSnippet(for: result.summary))
                    self.showToast("已复制带引导词的 Codex 提示词")
                case .fullMarkdown:
                    self.copyToPasteboard(result.markdown)
                    self.showToast("已保存并复制完整 Markdown")
                }
                self.playSuccessSoundIfEnabled()
                self.pendingDraft = nil
                self.refreshExportedChatsAsync()
                onComplete()
            } catch {
                self.showToast("导出失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func copyCodexReference(for summary: ExportedChatSummary) {
        copyChatInstant(summary, forceFileRef: true)
    }

    func copyCodexIndexReference() {
        let root = settings.exportDirectoryURL
        let indexURL = root.appendingPathComponent("INDEX.md")
        let coord = archiveCoordinator
        Task { [weak self] in
            if !FileManager.default.fileExists(atPath: indexURL.path) {
                try? await coord.rebuildIndex(in: root)
            }
            await MainActor.run {
                guard let self else { return }
                let ref = self.exporter.codexReference(for: indexURL)
                self.copyToPasteboard(ref)
                self.playSuccessSoundIfEnabled()
                self.showToast("已复制总索引 \(ref) 给 Codex")
            }
        }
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
        collector.forgetSession(title: summary.title)
        let coord = archiveCoordinator
        let root = settings.exportDirectoryURL
        Task { [weak self] in
            do {
                try await coord.deleteChat(title: summary.title, fileURL: summary.fileURL, in: root)
                await MainActor.run {
                    self?.refreshExportedChatsAsync()
                    self?.showToast("已删除「\(summary.title)」")
                }
            } catch {
                await MainActor.run {
                    self?.showToast("删除失败：\(error.localizedDescription)", isError: true)
                }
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

    // MARK: - Codex & Optional Secondary Skill Installation

    func installSkill(for target: AgentSkillInstaller.AgentTarget) {
        let root = settings.exportDirectoryURL
        let coord = archiveCoordinator
        Task { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try? await coord.rebuildIndex(in: root)
                let path = try self.skillInstaller.install(for: target, exportDirectory: root)
                self.refreshAllState()
                self.showToast("已为 \(target.displayName) 安装轻量 Skill（\(path.lastPathComponent)）")
            } catch {
                self.showToast("安装 \(target.displayName) Skill 失败：\(error.localizedDescription)", isError: true)
            }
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
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    func showOverlayFlash(title: String, subtitle: String, isError: Bool, durationSeconds: Double = 1.7) {
        overlayTask?.cancel()
        overlayToast = OverlayToast(title: title, subtitle: subtitle, isError: isError)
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

    private func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
