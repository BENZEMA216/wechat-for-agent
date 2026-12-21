import AppKit
import SwiftUI
import WeChatForAgentCore

struct ExportPreviewView: View {
    @ObservedObject var state: AppState
    let initialDraft: ChatSessionDraft
    let onClose: () -> Void

    @State private var title: String
    @State private var redaction: RedactionOptions
    @State private var mergeExisting: Bool
    @State private var isSubmitting = false

    private static let emerald = Color(red: 0.05, green: 0.49, blue: 0.28)

    init(state: AppState, initialDraft: ChatSessionDraft, onClose: @escaping () -> Void) {
        self.state = state
        self.initialDraft = initialDraft
        self.onClose = onClose
        _title = State(initialValue: initialDraft.title)
        _redaction = State(initialValue: state.settings.defaultRedaction)
        _mergeExisting = State(initialValue: state.settings.mergeExistingSession)
    }

    private var editedDraft: ChatSessionDraft {
        var copy = initialDraft
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.title = cleanTitle.isEmpty ? initialDraft.title : cleanTitle
        return copy
    }

    var body: some View {
        let preview = state.renderPreview(for: editedDraft, redaction: redaction)
        let targetPathDisplay = "\(state.settings.displayExportPath)/\(preview.targetRelativePath)"

        VStack(spacing: 0) {
            // Header & editable title
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("RAW CONTEXT · 导出确认")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text("核对并一键交给 Agent")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Label("\(editedDraft.nonGapMessageCount) 条消息", systemImage: "text.bubble")
                        Text("·")
                        Text(editedDraft.source.displayName)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }

                HStack(spacing: 10) {
                    Text("会话名")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("输入会话标题", text: $title)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                        .disabled(isSubmitting)
                }

                HStack(spacing: 14) {
                    Toggle("本地脱敏（手机 / 邮箱 / 证件 / API Key）", isOn: $redaction.enabled)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                        .disabled(isSubmitting)

                    if redaction.enabled && preview.stats.total > 0 {
                        Text("已脱敏 \(preview.stats.total) 处")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Self.emerald.opacity(0.14), in: Capsule())
                            .foregroundStyle(Self.emerald)
                    }

                    Spacer()

                    Toggle("与同名历史合并去重", isOn: $mergeExisting)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                        .disabled(isSubmitting)
                }

                HStack(spacing: 6) {
                    Image(systemName: "doc.plaintext")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("保存路径：\(targetPathDisplay)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if editedDraft.gapCount > 0 {
                        Spacer()
                        Label("含 \(editedDraft.gapCount) 处快速滚屏断层", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }
                }
            }
            .padding(16)

            Divider()

            // Markdown live preview
            ScrollView {
                Text(preview.markdown)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .background(Color(nsColor: .textBackgroundColor))

            Divider()

            // Action footer: clearly separate pure clipboard copy (zero disk writes) from explicit save actions.
            HStack(spacing: 10) {
                Button("取消") {
                    state.pendingDraft = nil
                    onClose()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("仅复制 Markdown") {
                    state.copyPreviewMarkdownOnly(markdown: preview.markdown, title: editedDraft.title, messageCount: editedDraft.nonGapMessageCount)
                }
                .disabled(isSubmitting)
                .help("只将上方预览文本写入剪贴板，不修改或覆盖本地归档文件")

                Button("保存并复制提示词") {
                    submitExport(copyMode: .codexPrompt)
                }
                .disabled(isSubmitting)

                Button {
                    submitExport(copyMode: .compactText)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc.fill")
                            .font(.system(size: 11.5))
                        Text(isSubmitting ? "保存中…" : "保存并复制正文")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(Self.emerald)
                .disabled(isSubmitting)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 580, idealWidth: 660, minHeight: 460, idealHeight: 540)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func submitExport(copyMode: AppState.CopyMode) {
        guard !isSubmitting else { return }
        isSubmitting = true
        state.commitExport(draft: editedDraft, redaction: redaction, mergeExisting: mergeExisting, copyMode: copyMode) { succeeded in
            isSubmitting = false
            if succeeded {
                onClose()
            }
        }
    }
}
