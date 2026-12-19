import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WeChatForAgentCore

struct MainPopoverView: View {
    @ObservedObject var state: AppState
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.5)

            ScrollView {
                VStack(spacing: 12) {
                    if let msg = state.toastMessage {
                        toastBanner(msg, isError: state.toastIsError)
                    }

                    captureActionCard
                    importActionCard
                    exportedChatsSection
                }
                .padding(14)
            }
            .frame(maxHeight: 460)

            Divider().opacity(0.5)
            codexSkillFooter
        }
        .frame(width: 392)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            state.refreshAllState()
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.green, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "tray.and.arrow.down.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(.green)
                            Text("松手导入微信记录并转 Markdown")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .padding(8)
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.07, green: 0.67, blue: 0.42), Color(red: 0.04, green: 0.49, blue: 0.34)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 30, height: 30)
                Image(systemName: "bubble.left.and.text.bubble.right.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("RAW CONTEXT")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(.secondary)
                Text("WeChat for Agent")
                    .font(.system(size: 14, weight: .semibold))
            }

            Spacer()

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("设置")

            Menu {
                Button("打开导出目录 (\(state.settings.displayExportPath))") {
                    state.openExportDirectoryInFinder()
                }
                Button("复制总索引 INDEX.md 给 Codex") {
                    state.copyCodexIndexReference()
                }
                Divider()
                Button("退出 WeChat for Agent", action: onQuit)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: - Capture Card (OCR + Auto Scroll)

    private var captureActionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("抓取当前微信聊天", systemImage: "viewfinder")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text("⌥⇧W")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                    .foregroundStyle(.secondary)
            }

            Text("打开目标微信会话，悬浮条纯内存 OCR 实时拼接。零破库、零截图落盘，导完即停。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !state.hasScreenRecordingPermission {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.orange)
                    Text("抓屏需一次性授予「屏幕录制」权限")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去授权") {
                        state.openScreenRecordingSettings()
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 8) {
                Button {
                    state.startCapture(autoScroll: false)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "record.circle")
                            .font(.system(size: 12))
                        Text("手动滚屏抓")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color(red: 0.07, green: 0.65, blue: 0.40), in: RoundedRectangle(cornerRadius: 9))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    state.startCapture(autoScroll: true)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 12))
                        Text("自动滚 \(state.settings.autoScrollDepth.displayLabel)")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
    }

    // MARK: - Clipboard & File Drop Card (Zero Permission)

    private var importActionCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("剪贴板 & 文件导入", systemImage: "doc.on.clipboard")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text("零权限")
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
            }

            if state.clipboardHasWeChatThread {
                Button {
                    state.importFromClipboard()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Color(red: 0.07, green: 0.65, blue: 0.40))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("检测到剪贴板微信聊天 · 点此一键转 Markdown")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.primary)
                            if !state.clipboardPreviewSnippet.isEmpty {
                                Text(state.clipboardPreviewSnippet)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(9)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(Color.green.opacity(0.32), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Button {
                    state.importFromClipboard()
                } label: {
                    Label("从剪贴板解析", systemImage: "clipboard")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                Button {
                    state.openFilePickerAndImport()
                } label: {
                    Label("选择或拖入文件", systemImage: "folder.badge.plus")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }

            Text("支持微信多选复制 / 合并转发、WeFlow JSON、ChatLab、HTML、CSV、TXT、ZIP 拖拽导入")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
    }

    // MARK: - Exported Chats List

    private var exportedChatsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已导出会话")
                    .font(.system(size: 12, weight: .semibold))
                Text("\(state.exportedChats.count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                Spacer()
                Button {
                    state.openExportDirectoryInFinder()
                } label: {
                    Label(state.settings.displayExportPath, systemImage: "folder")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }

            if !state.exportedChats.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索会话名称…", text: $state.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !state.searchQuery.isEmpty {
                        Button {
                            state.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }

            if state.filteredChats.isEmpty {
                VStack(spacing: 5) {
                    Text(state.exportedChats.isEmpty ? "还没有导出的微信会话" : "没有匹配的会话")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    if state.exportedChats.isEmpty {
                        Text("按 ⌥⇧W 抓屏或拖入导出文件，10 秒即可喂给 Codex")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(state.filteredChats) { chat in
                        chatRow(chat)
                    }
                }
            }
        }
    }

    private func chatRow(_ chat: ExportedChatSummary) -> some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(chat.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    if chat.redacted {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                            .help("已本地脱敏")
                    }
                }
                HStack(spacing: 6) {
                    Text("\(chat.messageCount) 条")
                    Text("·")
                    Text(chat.source.displayName)
                    Text("·")
                    Text(relativeTime(chat.exportedAt))
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button {
                state.copyCodexReference(for: chat)
            } label: {
                Text("复制 @路径")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Color(red: 0.07, green: 0.65, blue: 0.40).opacity(0.14), in: Capsule())
                    .foregroundStyle(Color(red: 0.06, green: 0.56, blue: 0.34))
            }
            .buttonStyle(.plain)
            .help("复制 @文件路径，直接粘贴进 Codex")

            Menu {
                Button("复制 @路径给 Codex") { state.copyCodexReference(for: chat) }
                Button("复制带引导词的 Codex 提示词") { state.copyCodexPrompt(for: chat) }
                Button("复制完整 Markdown") { state.copyFullMarkdown(for: chat) }
                Divider()
                Button("在 Finder 中显示") { state.revealFileInFinder(chat.fileURL) }
                Button("删除记录", role: .destructive) { state.deleteChat(chat) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.7)
        )
    }

    // MARK: - Codex Skill Footer (Codex-First!)

    private var codexSkillFooter: some View {
        HStack(spacing: 10) {
            switch state.codexSkillStatus {
            case .installed:
                Circle().fill(Color.green).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Codex Skill 已就绪")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("直接对 Codex 说「看微信记录」即可自动检索")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("复制索引") {
                    state.copyCodexIndexReference()
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .needsUpdate:
                Circle().fill(Color.orange).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Codex Skill 路径需同步")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("导出目录已变动，点右侧同步至 ~/.codex/skills")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("同步更新") {
                    state.installSkill(for: .codex)
                }
                .font(.system(size: 11, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)

            case .notInstalled:
                Circle().fill(Color.secondary.opacity(0.45)).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("一键接入 Codex")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("安装 40 行轻量 Skill（零 MCP / 零后台端口）")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("安装 Skill") {
                    state.installSkill(for: .codex)
                }
                .font(.system(size: 11, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.07, green: 0.65, blue: 0.40))
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    private func toastBanner(_ message: String, isError: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.green)
                .font(.system(size: 12))
            Text(message)
                .font(.system(size: 11.5, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            (isError ? Color.red : Color.green).opacity(0.11),
            in: RoundedRectangle(cornerRadius: 9)
        )
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock(); urls.append(url); lock.unlock()
                } else if let url = item as? URL {
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty {
                state.importFiles(urls)
            }
        }
        return true
    }

    private func relativeTime(_ date: Date) -> String {
        let sec = Int(Date().timeIntervalSince(date))
        if sec < 60 { return "刚刚" }
        if sec < 3600 { return "\(sec / 60) 分钟前" }
        if sec < 86400 { return "\(sec / 3600) 小时前" }
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: date)
    }
}
