import AppKit
import SwiftUI
import WeChatForAgentCore

/// Floating, non-activating multi-batch bar for `分批收集超100条` (WeChat caps a merged forward at 100 messages).
///
/// `.nonactivatingPanel` + `orderFrontRegardless()`: showing it never activates WeChat for Agent or pulls focus
/// away from WeChat. `canBecomeKey` is true only so the inline title `TextField` can accept typing once clicked.
final class ShareBatchBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private final class ObserverHolder: @unchecked Sendable {
        var observer: NSObjectProtocol?

        func remove() {
            guard let obs = observer else { return }
            observer = nil
            if Thread.isMainThread {
                NotificationCenter.default.removeObserver(obs)
            } else {
                let box = ObsBox(value: obs)
                DispatchQueue.main.async { NotificationCenter.default.removeObserver(box.value) }
            }
        }

        private struct ObsBox: @unchecked Sendable { let value: NSObjectProtocol }
    }

    private var hasBeenPositioned = false
    private let frameObserverHolder = ObserverHolder()

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 150),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = .floating
        // `.canJoinAllSpaces` and `.moveToActiveSpace` are mutually exclusive in AppKit; never combine them!
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        self.contentView = contentView
        contentView.postsFrameChangedNotifications = true
        frameObserverHolder.observer = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.invalidateShadow()
            }
        }
    }

    deinit {
        frameObserverHolder.remove()
    }

    /// Shows the bar without activating the app. Positions it bottom-center on first show only,
    /// so a user-dragged position is kept for the rest of the session.
    func present(preferredScreen: NSScreen?) {
        fitToContent()
        if !hasBeenPositioned || !isOnAnyScreen {
            positionBottomCenter(preferredScreen: preferredScreen)
            hasBeenPositioned = true
        }
        orderFrontRegardless()
    }

    func fitToContent() {
        guard let content = contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        guard size.width > 0, size.height > 0, size != frame.size else { return }
        // Grow / shrink upward from the bottom edge so the bar never jumps under the cursor.
        var newFrame = frame
        newFrame.size = size
        setFrame(newFrame, display: true)
        invalidateShadow()
    }

    private var isOnAnyScreen: Bool {
        NSScreen.screens.contains { $0.visibleFrame.intersects(frame) }
    }

    private func positionBottomCenter(preferredScreen: NSScreen?) {
        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        let screen = preferredScreen
            ?? screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        let x = (visible.midX - frame.width / 2).rounded()
        let y = (visible.minY + 28).rounded()
        setFrameOrigin(NSPoint(x: x, y: y))
    }
}

struct ShareBatchBarView: View {
    @ObservedObject var state: AppState
    /// Called after the content height changes (anchor list expanded / batches added) so the panel can re-fit.
    var onLayoutChange: () -> Void = {}

    @State private var showAnchors = false

    private static let green = Color(red: 0.07, green: 0.65, blue: 0.40)
    private static let greenDeep = Color(red: 0.06, green: 0.56, blue: 0.34)

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            topBar
            if showAnchors {
                anchorList
            }
            sceneChips
            actionRow
        }
        .padding(12)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Self.green.opacity(0.35), lineWidth: 0.9)
        )
        .onChange(of: showAnchors) { _, _ in
            relayoutSoon()
        }
        .onChange(of: state.collectedBatches.count) { _, _ in
            relayoutSoon()
        }
    }

    private func relayoutSoon() {
        DispatchQueue.main.async {
            onLayoutChange()
        }
    }

    // MARK: Top Bar

    private var topBar: some View {
        HStack(spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 10.5))
                Text("分批收集 · \(state.collectedBatches.count) 批 · 共 \(state.collectedRawMessageCount) 条")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Self.green.opacity(0.16), in: Capsule())
            .foregroundStyle(Self.greenDeep)

            if state.collectedAttachmentCount > 0 {
                Label("\(state.collectedAttachmentCount)", systemImage: "paperclip")
                    .font(.system(size: 10.5, weight: .semibold))
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help("\(state.collectedAttachmentCount) 个原图 / 文件附件")
            }

            TextField("会话标题", text: $state.collectedTitleDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .frame(minWidth: 90)
                .help("合并后的会话标题（归档文件名）")

            Button {
                showAnchors.toggle()
            } label: {
                Label("查看首尾", systemImage: showAnchors ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10.5, weight: .medium))
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("查看每批的首条 / 尾条，方便在微信里从上一批末尾继续多选下 100 条")

            Button {
                state.collapseBatchBar()
            } label: {
                Text("收起")
                    .font(.system(size: 10.5, weight: .medium))
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("收起浮条（已收集的批次会保留，可在菜单栏重新展开）")
        }
    }

    // MARK: Anchors

    private var anchorList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(state.collectedBatches.enumerated()), id: \.element.id) { idx, batch in
                    HStack(alignment: .top, spacing: 8) {
                        Text("#\(idx + 1) · \(batch.messageCount) 条")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Self.greenDeep)
                            .frame(width: 76, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("首: \(batch.firstMessagePreview)")
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text("尾: \(batch.lastMessagePreview)")
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(.primary)
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button {
                            state.removeCollectedBatch(id: batch.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 16, height: 16)
                                .background(Color.primary.opacity(0.07), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("移除这一批")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }
        .frame(maxHeight: min(CGFloat(state.collectedBatches.count) * 46, 184))
    }

    // MARK: Scene Chips

    private var sceneChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(state.scenePresets) { preset in
                    let active = state.selectedBatchSceneID == preset.id
                    Button {
                        state.selectedBatchSceneID = preset.id
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: preset.icon.isEmpty ? "text.bubble" : preset.icon)
                                .font(.system(size: 9.5))
                            Text(preset.name)
                                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(active ? Self.green : Color.primary.opacity(0.07), in: Capsule())
                        .foregroundStyle(active ? Color.white : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(preset.prompt.isEmpty ? "仅原文，不加引导词" : preset.prompt)
                }
            }
        }
    }

    // MARK: Actions

    private var actionRow: some View {
        HStack(spacing: 6) {
            Button {
                state.deliverCollectedBatches(mode: .copyText)
            } label: {
                Label("合并并复制给 Codex", systemImage: "doc.on.clipboard")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Self.green)
            .controlSize(.small)
            .help("自动去重合并全部批次 → 写入剪贴板（不切窗口），切去 Codex 直接 ⌘V")

            Button("复制 @路径") {
                state.deliverCollectedBatches(mode: .copyFileRef)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("合并后保存为本地 Markdown 并复制 @路径")

            Button("在 Codex 中打开") {
                state.deliverCollectedBatches(mode: .openCodex)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("codex://new 打开新会话（正文同时留在剪贴板兜底）")

            Button("清空") {
                state.clearCollectedBatches()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}
