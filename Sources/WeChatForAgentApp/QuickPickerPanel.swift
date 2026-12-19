import AppKit
import SwiftUI
import WeChatForAgentCore

@MainActor
final class QuickPickerModel: ObservableObject {
    @Published var query: String = ""
    @Published var selectedIndex: Int = 0

    func filteredChats(from all: [ExportedChatSummary]) -> [ExportedChatSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.title.lowercased().contains(q)
                || ($0.latestPreview?.lowercased().contains(q) ?? false)
        }
    }

    func reset() {
        query = ""
        selectedIndex = 0
    }
}

/// Raycast/Spotlight-style instant keyboard picker triggered via `⌥⇧W` directly from Codex.
/// Owns its own scoped `NSEvent` local monitor (installed only while visible, removed on `orderOut` and `deinit`,
/// strictly restricted to `event.window === self`) so it never hijacks keys in Settings/Popover/Preview.
final class QuickPickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onResignFocus: (() -> Void)?
    var onKeyAction: ((KeyAction) -> Void)?

    enum KeyAction {
        case moveUp
        case moveDown
        case cycleScope
        case confirm(asFileRef: Bool)
        case dismiss
    }

    private var localKeyMonitor: Any?

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 390),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true

        isFloatingPanel = true
        level = .floating
        // `.canJoinAllSpaces` and `.moveToActiveSpace` are mutually exclusive in AppKit; never combine them!
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        self.contentView = contentView
    }

    deinit {
        removeKeyMonitor()
    }

    override func orderOut(_ sender: Any?) {
        removeKeyMonitor()
        super.orderOut(sender)
    }

    override func resignKey() {
        super.resignKey()
        onResignFocus?()
    }

    func installKeyMonitor() {
        removeKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.window === self else {
                return event
            }
            // Preserve Chinese/Japanese IME composition navigation & commit keys while composing!
            if let client = self.firstResponder as? NSTextInputClient, client.hasMarkedText() {
                return event
            }
            switch event.keyCode {
            case 53: // Escape
                self.onKeyAction?(.dismiss)
                return nil
            case 125: // Down Arrow
                self.onKeyAction?(.moveDown)
                return nil
            case 126: // Up Arrow
                self.onKeyAction?(.moveUp)
                return nil
            case 48: // Tab
                self.onKeyAction?(.cycleScope)
                return nil
            case 36, 76: // Return / Enter
                let asRef = event.modifierFlags.contains(.command)
                self.onKeyAction?(.confirm(asFileRef: asRef))
                return nil
            default:
                return event
            }
        }
    }

    func removeKeyMonitor() {
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    func positionUpperCenter(preferredScreen: NSScreen?) {
        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        let screen = preferredScreen
            ?? screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        let x = visible.midX - frame.width / 2
        let y = visible.minY + visible.height * 0.62 - frame.height / 2
        setFrameOrigin(NSPoint(x: x, y: max(visible.minY + 24, min(visible.maxY - frame.height - 24, y))))
    }
}

struct QuickPickerView: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: QuickPickerModel
    let onPickAndCopy: (ExportedChatSummary, CopyMessageScope, Bool) -> Void

    @FocusState private var searchFocused: Bool

    private var matches: [ExportedChatSummary] {
        model.filteredChats(from: state.exportedChats)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Search & Scope Bar
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField("搜索微信会话…（↵ 直接复制正文 · ⌘↵ 复制 @路径）", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14.5))
                    .focused($searchFocused)
                    .onChange(of: model.query) { _, _ in
                        model.selectedIndex = 0
                    }

                HStack(spacing: 3) {
                    ForEach(CopyMessageScope.allCases) { scope in
                        let active = state.settings.quickCopyScope == scope
                        Button {
                            setScope(scope)
                        } label: {
                            Text(scope.shortLabel)
                                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(
                                    active ? Color(red: 0.07, green: 0.65, blue: 0.40) : Color.primary.opacity(0.07),
                                    in: Capsule()
                                )
                                .foregroundStyle(active ? .white : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider().opacity(0.55)

            if matches.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: state.exportedChats.isEmpty ? "bubble.left.and.text.bubble.right" : "magnifyingglass")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text(state.exportedChats.isEmpty ? "暂无已自动攒下的微信聊天" : "没有找到匹配的会话")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if state.exportedChats.isEmpty {
                        Text("只需打开微信正常浏览或收到新消息，WeChat for Agent 会无感攒在这里；也可把导出文件拖入菜单栏。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { idx, chat in
                                pickerRow(chat, isSelected: idx == model.selectedIndex)
                                    .id(chat.id)
                                    .onTapGesture {
                                        onPickAndCopy(chat, state.settings.quickCopyScope, false)
                                    }
                            }
                        }
                        .padding(10)
                    }
                    .onChange(of: model.selectedIndex) { _, newIdx in
                        if matches.indices.contains(newIdx) {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(matches[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }
            }

            Divider().opacity(0.55)

            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(state.collector.isRunning ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(state.collector.statusSummary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 10) {
                    shortcutHint("↵", "复制正文")
                    shortcutHint("⌘↵", "复制 @路径")
                    shortcutHint("Tab", "切换条数")
                    shortcutHint("Esc", "关闭")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03))
        }
        .frame(width: 560, height: 390)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.9)
        )
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                searchFocused = true
            }
        }
    }

    private func pickerRow(_ chat: ExportedChatSummary, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.22) : Color(red: 0.07, green: 0.65, blue: 0.40).opacity(0.14))
                    .frame(width: 32, height: 32)
                Image(systemName: chat.isGroup ? "person.2.fill" : "person.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? .white : Color(red: 0.06, green: 0.56, blue: 0.34))
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(chat.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .lineLimit(1)

                    Text("\(chat.messageCount) 条")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            isSelected ? Color.white.opacity(0.20) : Color.primary.opacity(0.06),
                            in: Capsule()
                        )
                        .foregroundStyle(isSelected ? .white.opacity(0.92) : .secondary)

                    Spacer(minLength: 4)

                    Text(relativeTime(chat.exportedAt))
                        .font(.system(size: 10.5))
                        .foregroundStyle(isSelected ? .white.opacity(0.82) : .secondary)
                }

                if let preview = chat.latestPreview, !preview.isEmpty {
                    Text(preview)
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? .white.opacity(0.84) : .secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            isSelected ? Color(red: 0.07, green: 0.62, blue: 0.39) : Color.clear,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    private func shortcutHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text(key)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 4.5)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private func setScope(_ scope: CopyMessageScope) {
        var next = state.settings
        next.quickCopyScope = scope
        state.saveSettings(next, refreshChats: false)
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
