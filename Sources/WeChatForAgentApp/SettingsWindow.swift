import SwiftUI
import WeChatForAgentCore

struct SettingsView: View {
    @ObservedObject var state: AppState
    @State private var selfNamesText: String = ""
    @State private var endpointText: String = ""
    @State private var showAdvancedEcosystem = false

    var body: some View {
        Form {
            Section("导出目录与格式") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Markdown 归档根目录")
                            .font(.system(size: 12.5, weight: .medium))
                        Text(state.settings.displayExportPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("打开目录") { state.openExportDirectoryInFinder() }
                    Button("更改…") { state.chooseExportDirectory() }
                }

                Toggle("同会话多次导出时自动增量合并去重", isOn: binding(\.mergeExistingSession))

                Picker("默认复制到剪贴板格式", selection: binding(\.clipboardOutputMode)) {
                    ForEach(ClipboardOutputMode.allCases) { mode in
                        Text(mode.displayLabel).tag(mode)
                    }
                }

                Toggle("复制完成时播放轻提示音", isOn: binding(\.playCompletionSound))

                Picker("自动滚屏默认深度", selection: binding(\.autoScrollDepth)) {
                    ForEach(AutoScrollDepth.allCases) { depth in
                        Text(depth.displayLabel).tag(depth)
                    }
                }
            }

            Section("Codex 接入（零 MCP 轻量 Skill）") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Codex Skill")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("~/.codex/skills/wechat-for-agent/SKILL.md")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    switch state.codexSkillStatus {
                    case .installed:
                        Text("已安装")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.green)
                        Button("卸载") { state.uninstallSkill(for: .codex) }
                    case .needsUpdate:
                        Button("同步更新") { state.installSkill(for: .codex) }
                            .buttonStyle(.borderedProminent)
                    case .notInstalled:
                        Button("一键安装") { state.installSkill(for: .codex) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }

            Section("隐私脱敏与身份") {
                Toggle("导出预览默认开启本地脱敏", isOn: redactionBinding(\.enabled))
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

                VStack(alignment: .leading, spacing: 4) {
                    Text("本人微信昵称 / 别名（逗号分隔，导入文件时识别为「我」）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField("例如：张三, Alice", text: $selfNamesText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveSelfNames() }
                }
            }

            Section("macOS 系统权限") {
                HStack {
                    Label("屏幕录制（抓屏 OCR 必需）", systemImage: state.hasScreenRecordingPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(state.hasScreenRecordingPermission ? .green : .orange)
                    Spacer()
                    Button("打开系统设置") { state.openScreenRecordingSettings() }
                }
                HStack {
                    Label("辅助功能（仅「自动滚屏」需要）", systemImage: state.hasAccessibilityPermission ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(state.hasAccessibilityPermission ? .green : .secondary)
                    Spacer()
                    Button("打开系统设置") { state.openAccessibilitySettings() }
                }
                HStack {
                    Text("全局抓屏快捷键：⌥⇧W（无需辅助功能权限）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("刷新状态") { state.refreshAllState() }
                }
            }

            Section {
                DisclosureGroup("更多客户端与 Raw Memory 生态（可选）", isExpanded: $showAdvancedEcosystem) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Claude Code Skill")
                                .font(.system(size: 12))
                            Text("~/.claude/skills/wechat-for-agent/SKILL.md")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        switch state.claudeSkillStatus {
                        case .installed:
                            Button("卸载") { state.uninstallSkill(for: .claudeCode) }
                        case .needsUpdate:
                            Button("同步更新") { state.installSkill(for: .claudeCode) }
                        case .notInstalled:
                            Button("安装") { state.installSkill(for: .claudeCode) }
                        }
                    }

                    Toggle("导出时同步写入本机 Raw Memory（local_only）", isOn: binding(\.rawMemorySyncEnabled))
                    if state.settings.rawMemorySyncEnabled {
                        TextField("本机地址", text: $endpointText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .onSubmit { saveEndpoint() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 500)
        .onAppear {
            selfNamesText = state.settings.selfNames.joined(separator: ", ")
            endpointText = state.settings.rawMemoryEndpoint
            state.refreshAllState()
        }
        .onDisappear {
            saveSelfNames()
            saveEndpoint()
        }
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

    private func saveSelfNames() {
        let parsed = selfNamesText
            .split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if parsed != state.settings.selfNames {
            var next = state.settings
            next.selfNames = parsed
            state.saveSettings(next, refreshChats: false)
        }
    }

    private func saveEndpoint() {
        let trimmed = endpointText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != state.settings.rawMemoryEndpoint else { return }
        var next = state.settings
        next.rawMemoryEndpoint = trimmed
        state.saveSettings(next, refreshChats: false)
    }
}
