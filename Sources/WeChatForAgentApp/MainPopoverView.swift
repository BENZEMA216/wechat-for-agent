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
                VStack(spacing: 11) {
                    if let msg = state.toastMessage {
                        toastBanner(msg, isError: state.toastIsError)
                    }

                    instantCopyHeroCard
                    quickTogglesRow
                    clipboardAndDropStrip
                    recentChatsSection
                }
                .padding(14)
            }
            .frame(maxHeight: 450)

            Divider().opacity(0.5)
            codexSkillFooter
        }
        .frame(width: 376)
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
                            Image(systemName: "doc.on.clipboard.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(.green)
                            Text("松手洗净并直接复制到剪贴板")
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
                    .frame(width: 28, height: 28)
                Image(systemName: "bubble.left.and.text.bubble.right.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("RAW CONTEXT")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(.secondary)
                Text("WeChat for Agent")
                    .font(.system(size: 13.5, weight: .semibold))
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
                Button("打开本地归档 (\(state.settings.displayExportPath))") {
                    state.openExportDirectoryInFinder()
                }
                Button("复制总索引 @INDEX.md 给 Codex") {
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
        .padding(.vertical, 10)
    }

    // MARK: - Single Hero Action (One Keystroke -> Straight to Clipboard)

    private var instantCopyHeroCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                state.startInstantCapture(preferAutoScroll: true)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("抓取当前微信 → 直接进剪贴板")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(
                            state.hasAccessibilityPermission
                                ? "自动向上滚屏，动鼠标或再按 ⌥⇧W 即刻 ⌘V"
                                : "按 ⌥⇧W 开始，滚够再按 ⌥⇧W 即刻 ⌘V"
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.84))
                    }

                    Spacer()

                    Text("⌥⇧W")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.20), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.08, green: 0.68, blue: 0.43), Color(red: 0.05, green: 0.55, blue: 0.36)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                )
            }
            .buttonStyle(.plain)

            // Compact permission hints ONLY when missing
            if !state.hasScreenRecordingPermission || !state.hasAccessibilityPermission {
                HStack(spacing: 8) {
                    if !state.hasScreenRecordingPermission {
                        Button {
                            state.openScreenRecordingSettings()
                        } label: {
                            Label("开启录屏权限（必需）", systemImage: "lock.shield")
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                    }
                    if !state.hasAccessibilityPermission {
                        Button {
                            state.openAccessibilitySettings()
                        } label: {
                            Label("开启自动向上滚（辅助功能）", systemImage: "arrow.up.circle")
                                .font(.system(size: 10.5, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
            }
        }
    }

    // MARK: - Lightweight Inline Mode Switches (Zero Modal Friction)

    private var quickTogglesRow: some View {
        HStack(spacing: 8) {
            Picker("", selection: Binding(
                get: { state.settings.clipboardOutputMode },
                set: { mode in
                    var next = state.settings
                    next.clipboardOutputMode = mode
                    state.saveSettings(next, refreshChats: false)
                }
            )) {
                ForEach(ClipboardOutputMode.allCases) { mode in
                    Text(mode.displayLabel).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 200)

            Spacer()

            Toggle("自动脱敏", isOn: Binding(
                get: { state.settings.defaultRedaction.enabled },
                set: { enabled in
                    var next = state.settings
                    next.defaultRedaction.enabled = enabled
                    state.saveSettings(next, refreshChats: false)
                }
            ))
            .toggleStyle(.checkbox)
            .font(.system(size: 11.5))
            .help("复制时自动把手机号、邮箱、证件号和 API Key 替换为占位符")
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Zero-Permission Clipboard Clean & File Drop Strip

    private var clipboardAndDropStrip: some View {
        VStack(spacing: 7) {
            if state.clipboardHasWeChatThread {
                Button {
                    state.cleanClipboardInstant()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Color(red: 0.07, green: 0.65, blue: 0.40))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("检测到剪贴板微信记录 · 点此直接洗净")
                                .font(.system(size: 11.5, weight: .semibold))
                            if !state.clipboardPreviewSnippet.isEmpty {
                                Text(state.clipboardPreviewSnippet)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Image(systemName: "arrow.right.circle.fill")
                            .foregroundStyle(Color(red: 0.07, green: 0.65, blue: 0.40))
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
                    state.cleanClipboardInstant()
                } label: {
                    Label("洗净剪贴板", systemImage: "wand.and.stars")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                Button {
                    state.openFilePickerAndImport()
                } label: {
                    Label("拖入 / 导入导出包", systemImage: "tray.and.arrow.down")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Recent Exported Chats (Click to Copy Instantly)

    private var recentChatsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("最近抓取（点一下即复制）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !state.exportedChats.isEmpty {
                    Button {
                        state.openExportDirectoryInFinder()
                    } label: {
                        Text("\(state.exportedChats.count) 个归档")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if state.exportedChats.count >= 5 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("筛选会话…", text: $state.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }

            if state.filteredChats.isEmpty {
                Text("在微信里按 ⌥⇧W 即可开始抓取，完成后直接 ⌘V 粘贴给 Agent")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else {
                LazyVStack(spacing: 5) {
                    ForEach(state.filteredChats) { chat in
                        chatRow(chat)
                    }
                }
            }
        }
    }

    private func chatRow(_ chat: ExportedChatSummary) -> some View {
        HStack(spacing: 8) {
            Button {
                state.copyCompactText(for: chat)
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(chat.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if chat.redacted {
                                Image(systemName: "shield.lefthalf.filled")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.green)
                            }
                        }
                        HStack(spacing: 5) {
                            Text("\(chat.messageCount) 条")
                            Text("·")
                            Text(relativeTime(chat.exportedAt))
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点此立即复制聊天正文到剪贴板")

            Button {
                state.copyCodexReference(for: chat)
            } label: {
                Text("@路径")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("复制 @文件路径 给 Codex")

            Menu {
                Button("复制聊天正文（直接 ⌘V）") { state.copyCompactText(for: chat) }
                Button("复制 @路径给 Codex") { state.copyCodexReference(for: chat) }
                Button("复制带引导词的 Codex 提示词") { state.copyCodexPrompt(for: chat) }
                Divider()
                Button("预览 / 重新脱敏编辑…") { state.openPreviewForExistingChat(chat) }
                Button("在 Finder 中显示") { state.revealFileInFinder(chat.fileURL) }
                Button("删除归档", role: .destructive) { state.deleteChat(chat) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.7)
        )
    }

    // MARK: - Codex Skill Footer

    private var codexSkillFooter: some View {
        HStack(spacing: 10) {
            switch state.codexSkillStatus {
            case .installed:
                Circle().fill(Color.green).frame(width: 7.5, height: 7.5)
                Text("Codex Skill 已就绪")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Button("复制索引") { state.copyCodexIndexReference() }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)

            case .needsUpdate:
                Circle().fill(Color.orange).frame(width: 7.5, height: 7.5)
                Text("Codex Skill 路径需同步")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Button("同步") { state.installSkill(for: .codex) }
                    .font(.system(size: 10.5, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)

            case .notInstalled:
                Circle().fill(Color.secondary.opacity(0.45)).frame(width: 7.5, height: 7.5)
                Text("可选：一键安装 Codex Skill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("安装") { state.installSkill(for: .codex) }
                    .font(.system(size: 10.5, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.07, green: 0.65, blue: 0.40))
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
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
        .padding(.vertical, 7)
        .background(
            (isError ? Color.red : Color.green).opacity(0.11),
            in: RoundedRectangle(cornerRadius: 8.5)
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
