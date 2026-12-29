import AppKit
import SwiftUI
import WeChatCaptureEngine
import WeChatForAgentCore
import WeChatShareKit

@MainActor
private final class WeakWindowBox {
    weak var window: NSWindow?
}

/// Captures the exact hosting `NSWindow` for `SettingsView` without introducing a retain cycle.
private struct SettingsWindowAccessor: NSViewRepresentable {
    let box: WeakWindowBox

    func makeNSView(context: Context) -> WindowObserverNSView {
        WindowObserverNSView(box: box)
    }

    func updateNSView(_ nsView: WindowObserverNSView, context: Context) {
        nsView.box = box
        nsView.syncWindow()
    }

    final class WindowObserverNSView: NSView {
        var box: WeakWindowBox

        init(box: WeakWindowBox) {
            self.box = box
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncWindow()
        }

        func syncWindow() {
            if let window {
                box.window = window
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    @State private var hostWindowBox = WeakWindowBox()
    @State private var watchedText: String = ""
    @State private var excludedText: String = ""
    @State private var selfNamesText: String = ""
    @State private var endpointText: String = ""
    @State private var showAdvancedEcosystem = false
    @State private var showSceneForm = false
    @State private var sceneEditingID: String? = nil
    @State private var sceneNameText: String = ""
    @State private var scenePromptText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            if let message = state.toastMessage {
                settingsToastBanner(message, isError: state.toastIsError)
                Divider().opacity(0.45)
            }

            Form {
                shareExtensionSection
                if SettingsSectionVisibility.showScenePresets(for: ShareSlotAction.shippedSlots) {
                    scenePresetSection
                }
                instantSendSection
                externalSourcesSection
                ambientAndPrivacySection
                agentIntegrationSection
                archiveSection
                permissionsSection
                feedbackSection
                advancedSection
            }
            .formStyle(.grouped)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(SettingsWindowAccessor(box: hostWindowBox))
        .frame(minWidth: 540, idealWidth: 560, minHeight: 520, idealHeight: 640)
        .onAppear {
            syncFieldsFromState()
            state.refreshAllState()
            state.refreshShareSlotStatusesAsync()
        }
        .onDisappear {
            saveAllPendingTextFields()
        }
        .onChange(of: state.settings.watchedTitles) { _, newVal in
            let joined = newVal.joined(separator: ", ")
            if joined != watchedText { watchedText = joined }
        }
        .onChange(of: state.settings.excludedTitles) { _, newVal in
            let joined = newVal.joined(separator: ", ")
            if joined != excludedText { excludedText = joined }
        }
        .onChange(of: state.settings.selfNames) { _, newVal in
            let joined = newVal.joined(separator: ", ")
            if joined != selfNamesText { selfNamesText = joined }
        }
        .onChange(of: state.settings.rawMemoryEndpoint) { _, newVal in
            if newVal != endpointText { endpointText = newVal }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard let expected = hostWindowBox.window,
                  let closing = note.object as? NSWindow,
                  closing === expected else {
                return
            }
            saveAllPendingTextFields()
        }
    }

    private func settingsToastBanner(_ message: String, isError: Bool) -> some View {
        let tint: Color = isError ? .red : .green
        return HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
                .font(.system(size: 13))
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if isError {
                Button("复制诊断") {
                    state.copyDiagnosticsForFeedback()
                }
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Color.red)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.12), in: Capsule())
                .buttonStyle(.plain)
                .help("复制脱敏环境诊断（不含任何聊天内容），方便发给作者定位")
            }
            Button {
                state.toastMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 0.75)
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func saveAllPendingTextFields() {
        saveWatchedTitles()
        saveExcludedTitles()
        saveSelfNames()
        saveEndpoint()
    }

    // MARK: - 0. 微信转发菜单入口（Share Extension）

    private var shareExtensionSection: some View {
        Section {
            if state.shareSlotStatuses.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取 pluginkit 状态…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(state.shareSlotStatuses) { slot in
                    shareSlotRow(slot)
                }
            }
            HStack(alignment: .top) {
                Text("微信 4.1.13+：多选消息 → 合并转发 → 转发到其他应用 → 选对应入口。自动解包原文与原图 / 文件，全程本机处理。入口也可在 系统设置 → 通用 → 登录项与扩展 → 共享 中管理。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    Button("重新注册入口") { state.registerShareExtensionsNow() }
                        .disabled(state.isUpdatingShareSlots)
                    Button("刷新") { state.refreshShareSlotStatusesAsync(notifyToast: true) }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                }
            }
        } header: {
            Text("微信转发菜单入口（Share Extension）")
        }
    }

    private func shareSlotRow(_ slot: ShareSlotStatus) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(slot.shortName)
                    .font(.system(size: 12.5, weight: .medium))
                Text(shareSlotDescription(slot))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            shareStatePill(slot.state)
            Toggle("", isOn: Binding(
                get: { slot.state == .enabled },
                set: { state.setShareSlotEnabled(slot, enabled: $0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel("启用转发入口 \(slot.shortName)")
            .disabled(slot.state == .notRegistered || state.isUpdatingShareSlots)
        }
    }

    private func shareSlotDescription(_ slot: ShareSlotStatus) -> String {
        switch ShareSlotAction(rawValue: slot.actionRawValue) {
        case .copyToCodex: return "微信多选合并转发后，自动解包归档并复制正文 + @文件地址 + 附件路径，不切窗"
        case .collectBatch: return "超 100 条分多批转发，浮条显示首尾锚点，合并时自动去重"
        case .sendToCodex: return "弹出场景选择（1–5 / ↵），带 Prompt 在 Codex 打开或仅复制"
        case .archiveOnly: return "静默存入 Context，不改剪贴板，之后在 Codex 用 Skill 查询"
        case nil: return slot.bundleID
        }
    }

    private func shareStatePill(_ value: ShareExtensionState) -> some View {
        let (text, tint): (String, Color) = {
            switch value {
            case .enabled: return ("已启用", .green)
            case .disabled: return ("未启用", .orange)
            case .notRegistered: return ("未注册", .secondary)
            }
        }()
        return Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
            .foregroundStyle(tint)
            .fixedSize()
    }

    // MARK: - 0b. 场景 Prompt 模板

    private var scenePresetSection: some View {
        Section {
            ForEach(state.scenePresets) { preset in
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: preset.icon.isEmpty ? "text.bubble" : preset.icon)
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(preset.name)
                                .font(.system(size: 12.5, weight: .medium))
                            if preset.isBuiltIn {
                                Text("内置")
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.07), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(preset.prompt.isEmpty ? "仅原文，不加引导词" : preset.prompt)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button("编辑") { beginEditingScene(preset) }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                    if !preset.isBuiltIn {
                        Button("删除") { state.deleteScenePreset(id: preset.id) }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    } else if preset != ScenePreset.defaults.first(where: { $0.id == preset.id }) {
                        Button("恢复") { state.deleteScenePreset(id: preset.id) }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                            .help("恢复为内置默认文案")
                    }
                }
            }

            if showSceneForm {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("场景名称，例如：生成周报", text: $sceneNameText)
                        .textFieldStyle(.roundedBorder)
                    TextField("Prompt（留空 = 仅原文），会放在聊天记录前面", text: $scenePromptText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...5)
                    HStack {
                        if !scenePromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("预览：\(TextSanitizer.singleLine(scenePromptText)) … [微信聊天 · …]")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("取消") { resetSceneForm() }
                        Button(sceneEditingID == nil ? "添加" : "保存") { saveSceneForm() }
                            .buttonStyle(.borderedProminent)
                            .disabled(sceneNameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(.vertical, 2)
            }

            HStack {
                Text("用于「带场景发给 Codex」与分批浮条；Prompt 会拼在聊天记录 / @路径前面")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                if !showSceneForm {
                    Button("+ 新增场景") {
                        resetSceneForm()
                        showSceneForm = true
                    }
                }
                Button("恢复默认") { state.resetScenePresets() }
            }
        } header: {
            Text("场景 Prompt 模板")
        }
    }

    private func beginEditingScene(_ preset: ScenePreset) {
        sceneEditingID = preset.id
        sceneNameText = preset.name
        scenePromptText = preset.prompt
        showSceneForm = true
    }

    private func resetSceneForm() {
        sceneEditingID = nil
        sceneNameText = ""
        scenePromptText = ""
        showSceneForm = false
    }

    private func saveSceneForm() {
        let name = sceneNameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let prompt = scenePromptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = sceneEditingID.flatMap { id in state.scenePresets.first { $0.id == id } }
        let preset = ScenePreset(
            id: existing?.id ?? "",
            name: name,
            icon: existing?.icon ?? "sparkles",
            prompt: prompt,
            isBuiltIn: existing?.isBuiltIn ?? false
        )
        state.upsertScenePreset(preset)
        resetSceneForm()
    }

    // MARK: - 1. 微信内秒发

    private var instantSendSection: some View {
        Section {
            Toggle("微信前台显示贴窗发送条", isOn: binding(\.companionDockEnabled))
            Toggle("抓取当前会话时附带聊天图片（裁切存至本地 attachments）", isOn: binding(\.captureImagesInOCR))
            Toggle("自动提取链接卡片真实网址与高清原图（需辅助功能）", isOn: binding(\.enrichLinksAndOriginalMedia))
            Toggle("微信内 ⌘C 自动收入发送篮（零权限）", isOn: binding(\.clipboardAutoWatchEnabled))
            Toggle("发送篮复制正文后自动沉淀到本地归档（可被 wechat-ctx 检索）", isOn: binding(\.clipboardAutoArchiveEnabled))
            HStack {
                Text("所有默认动作都只写入剪贴板 + 轻提示，不会切换当前窗口")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重置贴窗条位置") { state.resetDockOffset() }
            }
        } header: {
            Text("轻场景 2 步快发（⌘C 贴窗条 · ⌥⇧C · ⌥⇧W）")
        }
    }

    // MARK: - 2. 外接数据源

    private var externalSourcesSection: some View {
        Section {
            Toggle("挂载 Raw Memory 本地库（只读 ?mode=ro）", isOn: binding(\.rawMemoryHubEnabled))
            if state.settings.rawMemoryHubEnabled {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.settings.displayRawMemoryHubPath)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(rawMemoryStatusLine)
                            .font(.system(size: 11))
                            .foregroundStyle(rawMemoryAvailable ? .green : .orange)
                    }
                    Spacer()
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("同时检索 local_only 私密微信记录", isOn: binding(\.rawMemoryIncludeLocalOnly))
                        .tint(.orange)
                    Text("默认关闭：仅读取已在 Raw Memory 放行的 shareable/redacted 记录。开启后，本 App 以及 wechat-ctx 命令行 / Codex · Claude Code Skill 都可以在本机读取 local_only 私密微信记录（数据不出本机）。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("外部导出目录（WeFlow / ChatLab / chatlog / Markdown）")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Button("+ 添加目录") { state.addExternalSourceDirectory() }
                }
                if state.settings.externalSourceDirs.isEmpty {
                    Text("尚未挂载外部目录。只读扫描，最多 3 层 / 200 个文件，不会修改原文件。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.settings.externalSourceDirs, id: \.self) { path in
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text(abbreviatedPath(path))
                                .font(.system(size: 10.5, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                state.removeExternalSourceDirectory(path)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("移除此目录（不会删除任何文件）")
                        }
                    }
                    if let status = state.repositoryStatus {
                        Text("已识别 \(status.externalChatCount) 个外部会话")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("外接数据源（只读挂载）")
        }
    }

    private var rawMemoryAvailable: Bool {
        state.repositoryStatus?.rawMemoryHubAvailable ?? false
    }

    private var rawMemoryStatusLine: String {
        guard let status = state.repositoryStatus else { return "正在检测…" }
        guard status.rawMemoryHubAvailable else { return "未找到可读的 Raw Memory 数据库" }
        var line = "可读 \(status.rawMemoryAccessibleMessageCount) 条 · \(status.rawMemorySessionCount) 个会话"
        if !status.rawMemoryIncludeLocalOnly, status.rawMemoryLocalOnlyCount > 0 {
            line += " · 已隐藏 \(status.rawMemoryLocalOnlyCount) 条 local_only"
        }
        return line
    }

    // MARK: - 3. 后台无感收录 & 隐私过滤

    private var ambientAndPrivacySection: some View {
        Section {
            Toggle("开启后台无感收录", isOn: binding(\.ambientEnabled))
            Toggle("浏览微信聊天时自动收录可见消息（需录屏权限，仅微信在前台）", isOn: binding(\.ambientOCREnabled))
            Toggle("后台收到微信通知横幅时自动收录（需辅助功能）", isOn: binding(\.ambientNotifEnabled))

            Picker("收录范围", selection: binding(\.captureScopeMode)) {
                ForEach(CaptureScopeMode.allCases) { mode in
                    Text(mode.displayLabel).tag(mode)
                }
            }

            if state.settings.captureScopeMode == .whitelistOnly {
                VStack(alignment: .leading, spacing: 4) {
                    Text("仅收录这些群聊 / 联系人（逗号分隔）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField("例如：产品需求群, 核心研发群", text: $watchedText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveWatchedTitles() }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("屏蔽名单（逗号分隔，命中则永不收录）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("例如：家人群, 个人私聊", text: $excludedText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { saveExcludedTitles() }
                if !state.settings.excludedSessionKeys.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("已按会话键屏蔽（含已脱敏会话 · \(state.settings.excludedSessionKeys.count) 项）")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("全部清除") {
                                state.clearExcludedSessionKeys()
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 10.5))
                        }
                        ForEach(state.settings.excludedSessionKeys, id: \.self) { key in
                            HStack(spacing: 6) {
                                Text("session:\(key)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    state.removeExcludedSessionKey(key)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("解除此会话的屏蔽")
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("本人昵称 / 别名（逗号分隔，识别为「我」）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("例如：张三, Alice", text: $selfNamesText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { saveSelfNames() }
            }

            Toggle("自动本地脱敏（归档与复制时替换敏感信息）", isOn: redactionBinding(\.enabled))
            if state.settings.defaultRedaction.enabled {
                HStack(spacing: 14) {
                    Toggle("手机号", isOn: redactionBinding(\.redactPhone))
                    Toggle("邮箱", isOn: redactionBinding(\.redactEmail))
                    Toggle("身份证", isOn: redactionBinding(\.redactIDCard))
                    Toggle("银行卡", isOn: redactionBinding(\.redactBankCard))
                    Toggle("API Key", isOn: redactionBinding(\.redactAPIKeys))
                }
                .toggleStyle(.checkbox)
            }
        } header: {
            Text("后台无感收录 & 隐私过滤")
        }
    }

    // MARK: - 4. Codex / Claude Code Skill & CLI

    private var agentIntegrationSection: some View {
        Section {
            skillRow(
                title: "Codex Skill",
                path: "~/.codex/skills/wechat-for-agent/SKILL.md",
                status: state.codexSkillStatus,
                target: .codex
            )
            skillRow(
                title: "Claude Code Skill",
                path: "~/.claude/skills/wechat-for-agent/SKILL.md",
                status: state.claudeSkillStatus,
                target: .claudeCode
            )
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("wechat-ctx 命令行")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(state.cliInstallDisplayPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if state.isCLIInstalled {
                    Text("已链接")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.green)
                } else {
                    Text("未安装")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("Agent 可直接运行 wechat-ctx search / read 检索全部数据源")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("一键安装 / 更新全部") {
                    state.installSkillAndCLI(for: [.codex, .claudeCode])
                }
                .buttonStyle(.borderedProminent)
            }
        } header: {
            Text("Codex / Claude Code Skill & wechat-ctx CLI")
        }
    }

    @ViewBuilder
    private func skillRow(
        title: String,
        path: String,
        status: AgentSkillInstaller.InstallStatus,
        target: AgentSkillInstaller.AgentTarget
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(path)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            switch status {
            case .installed:
                Text("已安装")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.green)
                Button("卸载") { state.uninstallSkill(for: target) }
            case .needsUpdate:
                Button("同步更新") { state.installSkillAndCLI(for: [target]) }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                Button("卸载") { state.uninstallSkill(for: target) }
            case .notInstalled:
                Button("安装") { state.installSkillAndCLI(for: [target]) }
            }
        }
    }

    // MARK: - Archive & Quick Copy

    private var archiveSection: some View {
        Section("归档目录与速选复制") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本地 Markdown 归档目录")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(state.settings.displayExportPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("打开目录") { state.openExportDirectoryInFinder() }
                Button("更改…") { state.chooseExportDirectory() }
            }

            Picker("默认复制条数（⌥⇧C / ⌥⇧W）", selection: binding(\.quickCopyScope)) {
                ForEach(CopyMessageScope.allCases) { scope in
                    Text(scope.displayLabel).tag(scope)
                }
            }

            Picker("点选会话默认复制格式", selection: binding(\.clipboardOutputMode)) {
                ForEach(ClipboardOutputMode.allCases) { mode in
                    Text(mode.displayLabel).tag(mode)
                }
            }

            Toggle("复制完成播放轻提示音", isOn: binding(\.playCompletionSound))
        }
    }

    // MARK: - Permissions

    private var permissionsSection: some View {
        Section("macOS 系统权限（均为可选）") {
            HStack {
                Label("⌘C 发送篮 · 贴窗条：无需任何权限", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
            }
            HStack {
                Label("屏幕录制（浏览自动收录 / ⌥⇧C 抓当前会话）", systemImage: state.hasScreenRecordingPermission ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(state.hasScreenRecordingPermission ? .green : .secondary)
                Spacer()
                Button("打开系统设置") { state.openPermissionGuide(for: .screenCapture) }
            }
            HStack {
                Label("辅助功能（自动上滚补抓 / 后台通知横幅收录）", systemImage: state.hasAccessibilityPermission ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(state.hasAccessibilityPermission ? .green : .secondary)
                Spacer()
                Button("打开系统设置") { state.openPermissionGuide(for: .accessibility) }
            }
            HStack(alignment: .center, spacing: 8) {
                Text("点击「打开系统设置」会同步弹出侧边拖入引导；覆盖升级若无效，请先在系统设置点「-」删旧再拖入图标并点「重启生效」。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("在访达中显示") { state.revealAppInFinder() }
                Button("重启生效") { state.relaunchApp() }
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("全局快捷键：⌥⇧C 复制当前会话 · ⌥⇧W 速选会话")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if !state.hotKeyConflicts.isEmpty {
                        Label("快捷键冲突未生效：\(state.hotKeyConflicts.joined(separator: "、"))（已被其他应用占用，可改用菜单栏或贴窗条）", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Button("刷新状态") {
                    state.refreshAllState()
                    state.showToast("已刷新权限、Skill 与数据源状态")
                }
            }
        }
    }

    // MARK: - Feedback & Diagnostics

    private var feedbackSection: some View {
        Section("问题反馈与脱敏诊断（纯本地，不联网）") {
            Text("遇到贴窗不显示、权限异常、OCR 错字或 Skill 搜不到时，可一键生成脱敏诊断：仅含版本、安装路径（~ 脱敏）、签名、权限与插件状态，绝不包含聊天正文、群名或本地用户名。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    state.openGitHubFeedbackIssue()
                } label: {
                    Label("带诊断提 Issue", systemImage: "exclamationmark.bubble")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.05, green: 0.49, blue: 0.28))

                Button {
                    state.copyDiagnosticsForFeedback()
                } label: {
                    Label("复制诊断信息", systemImage: "doc.on.clipboard")
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)

                Spacer(minLength: 4)

                Button("X 反馈") {
                    state.openXFeedbackPage()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(.secondary)
                .help("打开 @BENZEMA_zzzzzz 主页，可直接甩截图反馈")
            }
        }
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        Section {
            DisclosureGroup("写入 Raw Memory（可选，默认关闭）", isExpanded: $showAdvancedEcosystem) {
                Toggle("导入 / 归档时同步写入本机 Raw Memory（local_only）", isOn: binding(\.rawMemorySyncEnabled))
                if state.settings.rawMemorySyncEnabled {
                    TextField("本机地址", text: $endpointText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .onSubmit { saveEndpoint() }
                }
            }
        }
    }

    // MARK: - Helpers

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func syncFieldsFromState() {
        watchedText = state.settings.watchedTitles.joined(separator: ", ")
        excludedText = state.settings.excludedTitles.joined(separator: ", ")
        selfNamesText = state.settings.selfNames.joined(separator: ", ")
        endpointText = state.settings.rawMemoryEndpoint
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { state.settings[keyPath: keyPath] },
            set: { newValue in
                var next = state.settings
                next[keyPath: keyPath] = newValue
                state.saveSettings(next, refreshChats: false)
            }
        )
    }

    private func redactionBinding(_ keyPath: WritableKeyPath<RedactionOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { state.settings.defaultRedaction[keyPath: keyPath] },
            set: { newValue in
                var next = state.settings
                next.defaultRedaction[keyPath: keyPath] = newValue
                state.saveSettings(next, refreshChats: false)
            }
        )
    }

    private func splitList(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func saveWatchedTitles() {
        let list = splitList(watchedText)
        guard list != state.settings.watchedTitles else { return }
        var next = state.settings
        next.watchedTitles = list
        state.saveSettings(next, refreshChats: false)
    }

    private func saveExcludedTitles() {
        let list = splitList(excludedText)
        guard list != state.settings.excludedTitles else { return }
        let removedTitles = Set(state.settings.excludedTitles).subtracting(list)
        let removedKeys = Set(removedTitles.map { MarkdownExporter.computeSessionKey(forRawTitle: $0) })
        var next = state.settings
        next.excludedTitles = list
        if !removedKeys.isEmpty {
            next.excludedSessionKeys.removeAll { removedKeys.contains($0) }
        }
        state.saveSettings(next, refreshChats: false)
    }

    private func saveSelfNames() {
        let list = splitList(selfNamesText)
        guard list != state.settings.selfNames else { return }
        var next = state.settings
        next.selfNames = list
        state.saveSettings(next, refreshChats: false)
    }

    private func saveEndpoint() {
        let ep = endpointText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ep.isEmpty, ep != state.settings.rawMemoryEndpoint else { return }
        var next = state.settings
        next.rawMemoryEndpoint = ep
        state.saveSettings(next, refreshChats: false)
    }
}
