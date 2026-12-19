import SwiftUI
import WeChatForAgentCore

struct SettingsView: View {
    @ObservedObject var state: AppState
    @State private var watchedText: String = ""
    @State private var excludedText: String = ""
    @State private var selfNamesText: String = ""
    @State private var endpointText: String = ""
    @State private var showAdvancedEcosystem = false

    var body: some View {
        Form {
            instantSendSection
            externalSourcesSection
            ambientAndPrivacySection
            agentIntegrationSection
            archiveSection
            permissionsSection
            advancedSection
        }
        .formStyle(.grouped)
        .frame(minWidth: 540, idealWidth: 560, minHeight: 520, idealHeight: 640)
        .onAppear {
            syncFieldsFromState()
            state.refreshAllState()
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
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            saveWatchedTitles()
            saveExcludedTitles()
            saveSelfNames()
            saveEndpoint()
        }
    }

    // MARK: - 1. 微信内秒发

    private var instantSendSection: some View {
        Section {
            Toggle("微信前台显示贴窗发送条", isOn: binding(\.companionDockEnabled))
            Toggle("微信内 ⌘C 自动收入发送篮（零权限）", isOn: binding(\.clipboardAutoWatchEnabled))
            Toggle("复制后自动沉淀到本地归档（可被 wechat-ctx 检索）", isOn: binding(\.clipboardAutoArchiveEnabled))
            HStack {
                Text("所有默认动作都只写入剪贴板 + 轻提示，不会切换当前窗口")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重置贴窗条位置") { state.resetDockOffset() }
            }
        } header: {
            Text("微信内秒发（体验 1）")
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
                Label("屏幕录制（浏览自动收录 / ⌥⇧C 抓当前群）", systemImage: state.hasScreenRecordingPermission ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(state.hasScreenRecordingPermission ? .green : .secondary)
                Spacer()
                Button("打开系统设置") { state.openScreenRecordingSettings() }
            }
            HStack {
                Label("辅助功能（后台通知横幅收录）", systemImage: state.hasAccessibilityPermission ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(state.hasAccessibilityPermission ? .green : .secondary)
                Spacer()
                Button("打开系统设置") { state.openAccessibilitySettings() }
            }
            HStack {
                Text("全局快捷键：⌥⇧C 复制当前群 / 发送篮 · ⌥⇧W 速选会话")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("刷新状态") { state.refreshAllState() }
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
        var next = state.settings
        next.excludedTitles = list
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
