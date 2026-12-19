import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WeChatCaptureEngine
import WeChatForAgentCore

struct MainPopoverView: View {
    @ObservedObject var state: AppState
    @ObservedObject var collector: AmbientWeChatCollector
    let onOpenQuickPicker: () -> Void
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

                    ambientStatusCard
                    scopeAndPrivacyRow
                    recentChatsSection
                    secondaryImportStrip
                }
                .padding(14)
            }
            .frame(maxHeight: 470)

            Divider().opacity(0.5)
            codexSkillFooter
        }
        .frame(width: 386)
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
                            Text("松手合并进本地归档并复制到剪贴板")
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

            Button(action: onOpenQuickPicker) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5))
                    Text("⌥⇧W")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("呼出速选浮窗（在 Codex 里直接按 ⌥⇧W）")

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
                Button("打开归档目录 (\(state.settings.displayExportPath))") {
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

    // MARK: - Passive Ambient Collector Status Card (Scheme A Heart)

    private var ambientStatusCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 9, height: 9)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(state.settings.ambientEnabled ? "后台无感收集中" : "已暂停收集")
                            .font(.system(size: 13, weight: .semibold))
                        if collector.todayAddedCount > 0 {
                            Text("今日 +\(collector.todayAddedCount) 条")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.green.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color(red: 0.06, green: 0.56, blue: 0.34))
                        }
                    }
                    Text(collector.statusSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { state.settings.ambientEnabled },
                    set: { _ in state.toggleAmbientCollection() }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
            }

            if !state.hasScreenRecordingPermission || !state.hasAccessibilityPermission {
                HStack(spacing: 7) {
                    if !state.hasScreenRecordingPermission {
                        Button {
                            state.openScreenRecordingSettings()
                        } label: {
                            Label("开启录屏（浏览自动攒）", systemImage: "lock.shield")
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
                            Label("开启辅助功能（通知自动攒）", systemImage: "bell.badge")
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
            } else {
                Text("平时正常聊微信即可自动攒好。在 Codex 中按 ⌥⇧W 选群回车，0.1 秒直接 ⌘V。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(11)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
    }

    private var statusDotColor: Color {
        if !state.settings.ambientEnabled { return .secondary }
        if !state.hasScreenRecordingPermission && !state.hasAccessibilityPermission { return .orange }
        return .green
    }

    // MARK: - Quick Copy Scope & Redaction Toggle

    private var scopeAndPrivacyRow: some View {
        HStack(spacing: 8) {
            Picker("", selection: Binding(
                get: { state.settings.quickCopyScope },
                set: { scope in
                    var next = state.settings
                    next.quickCopyScope = scope
                    state.saveSettings(next, refreshChats: false)
                }
            )) {
                ForEach(CopyMessageScope.allCases) { scope in
                    Text(scope.shortLabel).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 235)

            Spacer()

            Toggle("脱敏", isOn: Binding(
                get: { state.settings.defaultRedaction.enabled },
                set: { enabled in
                    var next = state.settings
                    next.defaultRedaction.enabled = enabled
                    state.saveSettings(next, refreshChats: false)
                }
            ))
            .toggleStyle(.checkbox)
            .font(.system(size: 11.5))
            .help("复制和归档时自动将手机号、邮箱、证件号、API Key 替换为占位符")
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Collected WeChat Sessions (Click Any Row -> 0.05s Copy!)

    private var recentChatsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("已攒微信会话（点一下即复制 \(state.settings.quickCopyScope.displayLabel)）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !state.exportedChats.isEmpty {
                    Button {
                        state.openExportDirectoryInFinder()
                    } label: {
                        Text("\(state.exportedChats.count) 个")
                            .font(.system(size: 10.5, design: .monospaced))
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
                    TextField("搜索会话或内容…", text: $state.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !state.searchQuery.isEmpty {
                        Button { state.searchQuery = "" } label: {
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
                    Text(state.exportedChats.isEmpty ? "还没有攒到微信会话" : "没有匹配的会话")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    if state.exportedChats.isEmpty {
                        Text("切去微信随便点开一个群聊，2 秒后这里就会自动出现")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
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
                state.copyChatInstant(chat)
            } label: {
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        Text(chat.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(chat.messageCount)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                        if chat.redacted {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.green)
                        }
                        Spacer(minLength: 2)
                        Text(relativeTime(chat.exportedAt))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    if let preview = chat.latestPreview, !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击立刻复制\(state.settings.quickCopyScope.displayLabel)到剪贴板")

            Button {
                state.copyCodexReference(for: chat)
            } label: {
                Text("@")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .frame(width: 24, height: 24)
                    .background(Color(red: 0.07, green: 0.65, blue: 0.40).opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(Color(red: 0.06, green: 0.56, blue: 0.34))
            }
            .buttonStyle(.plain)
            .help("复制 @文件路径 给 Codex")

            Menu {
                Button("复制\(state.settings.quickCopyScope.displayLabel)正文（直接 ⌘V）") {
                    state.copyChatInstant(chat, scope: state.settings.quickCopyScope, forceFileRef: false)
                }
                Button("复制全部正文（共 \(chat.messageCount) 条）") {
                    state.copyChatInstant(chat, scope: .all, forceFileRef: false)
                }
                Button("复制 @路径给 Codex") { state.copyCodexReference(for: chat) }
                Button("复制带引导词的 Codex 提示词") { state.copyCodexPrompt(for: chat) }
                Divider()
                Button("预览 / 编辑脱敏…") { state.openPreviewForExistingChat(chat) }
                Button("在 Finder 中显示") { state.revealFileInFinder(chat.fileURL) }
                Divider()
                Button("屏蔽此会话（不再收录）") { state.excludeChat(chat, alsoDeleteFile: true) }
                Button("仅删除记录", role: .destructive) { state.deleteChat(chat) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 22)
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

    // MARK: - Secondary History Backfill Strip (Drag & Drop / Clipboard)

    private var secondaryImportStrip: some View {
        VStack(spacing: 6) {
            if state.clipboardHasWeChatThread {
                Button {
                    state.cleanClipboardInstant()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Color(red: 0.07, green: 0.65, blue: 0.40))
                        Text("检测到剪贴板微信记录 · 点此洗净并归档")
                            .font(.system(size: 11, weight: .semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Button {
                    state.openFilePickerAndImport()
                } label: {
                    Label("补导入历史包（WeFlow / TXT / ZIP）", systemImage: "tray.and.arrow.down")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7.5))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Codex Skill Footer

    private var codexSkillFooter: some View {
        HStack(spacing: 10) {
            switch state.codexSkillStatus {
            case .installed:
                Circle().fill(Color.green).frame(width: 7.5, height: 7.5)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Codex Skill 已就绪")
                        .font(.system(size: 11, weight: .semibold))
                    Text("在 Codex 里直接开口问，自动读 ~/RawContext/WeChat")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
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
                VStack(alignment: .leading, spacing: 1) {
                    Text("一键接入 Codex")
                        .font(.system(size: 11, weight: .semibold))
                    Text("安装后 Codex 可直接查你攒下的微信记录")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("安装 Skill") { state.installSkill(for: .codex) }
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
                .font(.system(size: 11, weight: .medium))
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
