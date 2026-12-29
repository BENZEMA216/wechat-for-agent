import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WeChatCaptureEngine
import WeChatForAgentCore

private enum Palette {
    /// High-contrast emerald (~5.2:1 WCAG AA contrast with white text across Light & Dark Mode).
    static let green = Color(red: 0.05, green: 0.49, blue: 0.28)
    static let greenDeep = Color(red: 0.04, green: 0.42, blue: 0.24)
}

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

            // Pinned above ScrollView so bottom-of-list deletions & footer Skill installs are ALWAYS visible.
            if let msg = state.toastMessage {
                toastBanner(msg, isError: state.toastIsError)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                Divider().opacity(0.4)
            }

            ScrollView {
                VStack(spacing: 11) {
                    if state.hasBasketItems {
                        basketBanner
                    }

                    if !state.collectedBatches.isEmpty {
                        collectedBatchBanner
                    }

                    companionStatusCard
                    scopeAndPrivacyRow
                    recentChatsSection
                    importStrip
                }
                .padding(14)
            }
            .frame(minHeight: 380, idealHeight: 460, maxHeight: 500)

            Divider().opacity(0.5)
            agentIntegrationFooter
        }
        .frame(width: 392)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            state.refreshAllState()
            state.refreshShareSlotStatusesAsync()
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
        HStack(spacing: 6) {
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
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text("WeChat for Agent")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 2)

            Button {
                switch HotKeyCopyRoutingPolicy.targetForInstantGrabShortcut(hasBasketItems: state.hasBasketItems) {
                case .grabCurrentChat:
                    state.grabCurrentChatAndCopy(ignoreBasket: true)
                case .copyBasket:
                    state.copyBasketToClipboard()
                }
            } label: {
                headerChip(symbol: state.isGrabbingCurrentChat ? "hourglass" : "doc.on.doc", text: "⌥⇧C")
            }
            .buttonStyle(.plain)
            .disabled(state.isGrabbingCurrentChat)
            .help("复制当前会话到剪贴板，不切窗口（⌥⇧C）")

            Button(action: onOpenQuickPicker) {
                headerChip(symbol: "magnifyingglass", text: "⌥⇧W")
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
                Button("复制总索引 @INDEX.md 给 Agent") {
                    state.copyCodexIndexReference()
                }
                Divider()
                Button("刷新数据源") { state.refreshAllState() }
                Divider()
                Button("反馈问题（带诊断打开 GitHub）…") {
                    state.openGitHubFeedbackIssue()
                }
                Button("复制脱敏诊断信息") {
                    state.copyDiagnosticsForFeedback()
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
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func headerChip(symbol: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 10.5))
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Capture Basket Banner

    private var basketBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "tray.full.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.greenDeep)
                Text(basketHeadline)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            if !state.basketPreview.isEmpty {
                Text(state.basketPreview)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 6) {
                Button {
                    state.copyBasketToClipboard()
                } label: {
                    Label(DockCopyStrings.copyToAgentButtonTitle, systemImage: "doc.on.clipboard")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.green)
                .controlSize(.small)
                .help("复制到剪贴板（不切窗口），切去 Agent 直接 ⌘V")

                Button {
                    state.copyBasketToClipboard(asFileRef: true)
                } label: {
                    Text("@")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .frame(width: 18)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("保存为本地 Markdown 并复制 @路径")

                Menu {
                    Button("在 Codex 中打开") { state.openBasketInCodexDeepLink() }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Button("清空") { state.clearBasket() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(11)
        .background(Palette.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Palette.green.opacity(0.35), lineWidth: 0.9)
        )
    }

    private var basketHeadline: String {
        DockBasketCopy.popoverHeadline(
            title: state.basketTitle,
            messageCount: state.basketMessageCount,
            totalAttachments: state.basketAttachmentCount,
            imageCount: state.basketImageCount,
            fileCount: state.basketFileCount
        )
    }

    // MARK: - Multi-Batch (>100 条) Banner

    private var collectedBatchBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 12))
                .foregroundStyle(Palette.greenDeep)
            VStack(alignment: .leading, spacing: 1.5) {
                Text("分批收集进行中 · \(state.collectedBatches.count) 批 / \(state.collectedRawMessageCount) 条")
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text(state.collectedTitleDraft.isEmpty ? "继续在微信多选转发下一批" : "「\(state.collectedTitleDraft)」· 合并时自动去重")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button {
                state.revealBatchBar()
            } label: {
                Text("展开浮条")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.green)
            .controlSize(.small)
            .help("重新显示分批收集浮条（不切换当前窗口）")
        }
        .padding(11)
        .background(Palette.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Palette.green.opacity(0.35), lineWidth: 0.9)
        )
    }

    // MARK: - Companion & Ambient Status Card

    private var companionStatusCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button(action: onOpenSettings) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(shareSlotDotColor)
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 6) {
                            Text("微信原生转发")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("多选 → 合并转发 → 转发到其他应用")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Palette.green.opacity(0.13), in: Capsule())
                                .foregroundStyle(Palette.greenDeep)
                                .lineLimit(1)
                        }
                        Text(shareSlotSubtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("微信 4.1.13+：多选消息 → 合并转发 → 转发到其他应用 → 选「复制给 Agent」；点此管理入口")

            Divider().opacity(0.45)

            HStack(spacing: 10) {
                Circle()
                    .fill(state.settings.companionDockEnabled ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("微信贴窗悬浮条")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(state.settings.companionDockEnabled ? "微信前台自动停靠右上角，一键复制" : "已隐藏贴窗条")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { state.settings.companionDockEnabled },
                    set: { state.setCompanionDockEnabled($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("微信贴窗悬浮条")
                .help("在微信窗口右上角显示一键复制悬浮条")
            }

            Divider().opacity(0.45)

            HStack(spacing: 10) {
                Circle()
                    .fill(state.settings.clipboardAutoWatchEnabled ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("零权限 · ⌘C 自动收入发送篮")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(state.settings.clipboardAutoWatchEnabled ? "微信里多选消息按 ⌘C 自动汇入发送篮" : "已关闭剪贴板自动收入")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { state.settings.clipboardAutoWatchEnabled },
                    set: { state.setClipboardAutoWatchEnabled($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("⌘C 自动收入发送篮")
                .help("零权限：在微信里多选消息按 ⌘C 即收入发送篮")
            }

            Divider().opacity(0.45)

            HStack(spacing: 10) {
                Circle()
                    .fill(ambientDotColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text("后台浏览 / 通知收录")
                            .font(.system(size: 12.5, weight: .semibold))
                        if collector.todayAddedCount > 0 {
                            Text("今日 +\(collector.todayAddedCount)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.14), in: Capsule())
                                .foregroundStyle(Palette.greenDeep)
                        }
                    }
                    Text(state.settings.ambientEnabled ? collector.statusSummary : "已暂停")
                        .font(.system(size: 10.5))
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
                .accessibilityLabel("后台浏览与通知收录")
            }

            switch popoverPermissionBannerMode {
            case .hidden:
                EmptyView()
            case .compactOptionalAccessibility:
                HStack(spacing: 6) {
                    permissionPill("辅助功能 · 自动上滚（可选）", symbol: "arrow.up.and.down.text.horizontal", tint: .secondary) {
                        state.openAccessibilitySettings()
                    }
                    Spacer(minLength: 0)
                }
            case .fullRecoveryCard:
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        permissionPill("录屏 · 抓当前屏", symbol: "lock.shield", tint: .orange) {
                            state.openScreenRecordingSettings()
                        }
                        if !state.hasAccessibilityPermission {
                            permissionPill("辅助功能 · 自动上滚", symbol: "arrow.up.and.down.text.horizontal", tint: .secondary) {
                                state.openAccessibilitySettings()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 6) {
                        permissionPill("重启生效", symbol: "arrow.clockwise", tint: Palette.greenDeep) {
                            state.relaunchApp()
                        }
                        permissionPill("在访达中显示", symbol: "folder", tint: .secondary) {
                            state.revealAppInFinder()
                        }
                        Spacer(minLength: 0)
                    }
                    Text("点击上方按钮将打开拖入引导与系统设置；勾选开关后点「重启生效」")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button(action: onOpenSettings) {
                HStack(spacing: 5) {
                    Image(systemName: "externaldrive.connected.to.line.below")
                        .font(.system(size: 10))
                    Text(sourceSummaryLine)
                        .font(.system(size: 10.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("管理数据源（Raw Memory 只读挂载 / 外部导出目录）")
        }
        .padding(11)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
    }

    private var popoverPermissionBannerMode: PopoverPermissionBannerMode {
        DockPermissionPolicy.popoverBannerMode(
            for: PermissionStatus(
                hasScreenRecording: state.hasScreenRecordingPermission,
                hasAccessibility: state.hasAccessibilityPermission
            )
        )
    }

    private var shareSlotDotColor: Color {
        let statuses = state.shareSlotStatuses
        if statuses.isEmpty { return .secondary }
        if statuses.contains(where: { $0.state == .enabled }) { return .green }
        return .orange
    }

    private var shareSlotSubtitle: String {
        let statuses = state.shareSlotStatuses
        guard !statuses.isEmpty else { return "正在检测微信转发菜单入口…" }
        let enabled = statuses.filter { $0.state == .enabled }
        if enabled.isEmpty {
            return statuses.allSatisfy { $0.state == .notRegistered }
                ? "转发入口未注册 · 点此在设置里重新注册"
                : "转发入口未启用 · 点此在设置里打开"
        }
        if enabled.count == statuses.count {
            return "已启用：" + enabled.map(\.shortName).joined(separator: " / ")
        }
        return "已启用 \(enabled.count)/\(statuses.count)：" + enabled.map(\.shortName).joined(separator: " / ")
    }

    private var ambientDotColor: Color {
        if !state.settings.ambientEnabled { return .secondary }
        let ocrReady = state.settings.ambientOCREnabled && state.hasScreenRecordingPermission
        let notifReady = state.settings.ambientNotifEnabled && state.hasAccessibilityPermission
        if !ocrReady && !notifReady { return .orange }
        return .green
    }

    private var sourceSummaryLine: String {
        guard let status = state.repositoryStatus else {
            return "本机 \(state.exportedChats.count) · 正在读取数据源…"
        }
        var parts = ["本机 \(status.localArchiveChatCount)"]
        if status.rawMemoryHubEnabled {
            parts.append(status.rawMemoryHubAvailable
                ? "Raw Memory \(status.rawMemoryAccessibleMessageCount) 条"
                : "Raw Memory 未找到")
        }
        if !status.externalSourceDirs.isEmpty {
            parts.append("外部目录 \(status.externalChatCount)")
        }
        return parts.joined(separator: " · ")
    }

    private func permissionPill(_ text: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: symbol)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(tint.opacity(0.13), in: Capsule())
                .foregroundStyle(tint)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Scope & Redaction

    private var scopeAndPrivacyRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(CopyMessageScope.allCases) { scope in
                    let active = state.settings.quickCopyScope == scope
                    Button {
                        state.setQuickCopyScope(scope)
                    } label: {
                        Text(scope.compactLabel)
                            .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                active ? Palette.green : Color.primary.opacity(0.065),
                                in: Capsule()
                            )
                            .foregroundStyle(active ? Color.white : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("复制范围 \(scope.displayLabel)")
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }

            Spacer(minLength: 4)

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
            .fixedSize()
            .help("复制和归档时自动将手机号、邮箱、证件号、API Key 替换为占位符")
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Unified Recent Chats

    private var recentChatsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("微信会话（点一下即复制 \(state.settings.quickCopyScope.displayLabel)）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !state.exportedChats.isEmpty {
                    Text("\(state.exportedChats.count) 个")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }

            if state.exportedChats.count >= 5 || !state.searchQuery.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索会话、内容或来源…", text: $state.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !state.searchQuery.isEmpty {
                        Button { state.searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }

            if state.filteredChats.isEmpty {
                VStack(spacing: 6) {
                    Text(state.exportedChats.isEmpty ? "还没有可用的微信会话" : "没有匹配的会话")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    if state.exportedChats.isEmpty {
                        Text("在微信里多选消息按 ⌘C，或在设置里挂载 Raw Memory / 导出目录")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    } else if !state.searchQuery.isEmpty {
                        Button("清空搜索条件") {
                            state.searchQuery = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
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
                        SourceOriginBadge(origin: chat.origin)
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
            .help("点击立刻复制\(state.settings.quickCopyScope.displayLabel)到剪贴板（不切窗口）")

            Button {
                state.copyCodexReference(for: chat)
            } label: {
                Text("@")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .frame(width: 24, height: 24)
                    .background(Palette.green.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(Palette.greenDeep)
            }
            .buttonStyle(.plain)
            .help(chat.origin == .localArchive ? "复制 @文件路径 给 Agent" : "生成本地 Markdown 并复制 @路径")

            Menu {
                Button("复制正文（\(state.settings.quickCopyScope.displayLabel)）") {
                    state.copyChatInstant(chat, scope: state.settings.quickCopyScope, forceFileRef: false)
                }
                Button("复制全部正文（共 \(chat.messageCount) 条）") {
                    state.copyChatInstant(chat, scope: .all, forceFileRef: false)
                }
                Button("复制 @路径") { state.copyCodexReference(for: chat) }
                Divider()
                Button("在 Codex 中打开") { state.openChatInCodexDeepLink(chat) }
                if chat.origin == .localArchive {
                    Divider()
                    Button("预览 / 编辑脱敏…") { state.openPreviewForExistingChat(chat) }
                    Button("在访达中显示") { state.revealFileInFinder(chat.fileURL) }
                    Divider()
                    Button("屏蔽此会话（保留已存记录）") { state.excludeChat(chat, alsoDeleteFile: false) }
                    Button("屏蔽并移到废纸篓", role: .destructive) { state.excludeChat(chat, alsoDeleteFile: true) }
                    Button("移到废纸篓", role: .destructive) { state.deleteChat(chat) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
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

    // MARK: - Compact Import Strip

    private var importStrip: some View {
        VStack(spacing: 6) {
            if state.clipboardHasWeChatThread && !state.hasBasketItems {
                Button {
                    state.cleanClipboardInstant()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Palette.green)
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

            HStack(spacing: 6) {
                Button {
                    state.cleanClipboardInstant()
                } label: {
                    Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7.5))
                }
                .buttonStyle(.plain)
                .help("把剪贴板里的微信聊天文本洗净并归档")

                Button {
                    state.openFilePickerAndImport()
                } label: {
                    Label("导入文件 / ZIP", systemImage: "tray.and.arrow.down")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7.5))
                }
                .buttonStyle(.plain)
                .help("导入 WeFlow / ChatLab / TXT / HTML / CSV / ZIP（也可以直接把导出文件拖进这个面板）")
            }
        }
    }

    // MARK: - Codex & Claude Code Skill + `wechat-ctx` Footer

    private var agentIntegrationFooter: some View {
        let footer = AgentIntegrationFooterState.evaluate(
            codexStatus: state.codexSkillStatus,
            claudeStatus: state.claudeSkillStatus,
            isCLIInstalled: state.isCLIInstalled
        )
        return HStack(spacing: 10) {
            Circle()
                .fill(footer.allReady ? Color.green : (footer.needsUpdate ? Color.orange : Color.secondary.opacity(0.45)))
                .frame(width: 7.5, height: 7.5)

            VStack(alignment: .leading, spacing: 1) {
                Text(footer.headline)
                    .font(.system(size: 11, weight: .semibold))
                Text(footer.subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if footer.allReady {
                Button(footer.actionButtonTitle) { state.copyCodexIndexReference() }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                Button(footer.actionButtonTitle) {
                    state.installSkillAndCLI(for: [.codex, .claudeCode])
                }
                .font(.system(size: 10.5, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .tint(footer.needsUpdate ? .orange : Palette.green)
                .controlSize(.small)
                .help("安装 / 更新 Codex + Claude Code Skill，并把 wechat-ctx 链接到 ~/.local/bin")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    // MARK: - Helpers

    private func toastBanner(_ message: String, isError: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Palette.green)
                .font(.system(size: 12))
            Text(message)
                .font(.system(size: 11, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if isError {
                Button("复制诊断") {
                    state.copyDiagnosticsForFeedback()
                }
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Color.red)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Color.red.opacity(0.12), in: Capsule())
                .buttonStyle(.plain)
                .help("复制脱敏环境诊断（不含任何聊天内容），方便发给作者定位")
            }
            Button {
                state.toastMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help("关闭提示")
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            (isError ? Color.red : Palette.green).opacity(0.11),
            in: RoundedRectangle(cornerRadius: 8.5)
        )
    }

    private final class LockedURLCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []

        func append(_ url: URL) {
            lock.withLock { urls.append(url) }
        }

        func snapshot() -> [URL] {
            lock.withLock { urls }
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        let collector = LockedURLCollector()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    collector.append(url)
                } else if let url = item as? URL {
                    collector.append(url)
                }
            }
        }
        group.notify(queue: .main) {
            let collected = collector.snapshot()
            if !collected.isEmpty {
                state.importFiles(collected)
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
