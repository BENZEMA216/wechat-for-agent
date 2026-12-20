import AppKit
import SwiftUI
import WeChatForAgentCore

/// A WeChat forward waiting for the user to pick a Scene preset (`带场景发给 Codex` share slot).
/// By the time this exists the content is already archived (`fileURL`) and on the clipboard (`bundleText`).
struct PendingSceneForward: Identifiable, Equatable {
    let id: String
    let title: String
    let messageCount: Int
    let attachmentCount: Int
    let fileURL: URL?
    let bundleText: String
    let attachments: [URL]
}

@MainActor
final class ScenePickerModel: ObservableObject {
    @Published var selectedIndex: Int = 0

    func reset() {
        selectedIndex = 0
    }
}

/// Raycast-style keyboard panel shown ONLY after the user explicitly picks `带场景发给 Codex` in WeChat's share menu.
/// `.nonactivatingPanel`: it becomes key (so `1`–`9` / `↑↓` / `↵` / `⌘↵` / `Esc` work) without activating the app.
/// The scoped local key monitor exists only while visible and only handles events for this panel.
final class ScenePickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    enum KeyAction {
        case select(Int)
        case moveUp
        case moveDown
        /// `↵` opens Codex (`codex://`), `⌘↵` copies only (never switches windows).
        case confirm(openInCodex: Bool)
        case dismiss
    }

    var onKeyAction: ((KeyAction) -> Void)?

    private final class KeyMonitorHolder: @unchecked Sendable {
        var monitor: Any?

        func remove() {
            guard let m = monitor else { return }
            monitor = nil
            if Thread.isMainThread {
                NSEvent.removeMonitor(m)
            } else {
                let box = MonitorBox(value: m)
                DispatchQueue.main.async { NSEvent.removeMonitor(box.value) }
            }
        }

        private struct MonitorBox: @unchecked Sendable { let value: Any }
    }

    private let keyMonitorHolder = KeyMonitorHolder()

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 360),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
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
    }

    deinit {
        keyMonitorHolder.remove()
    }

    override func orderOut(_ sender: Any?) {
        removeKeyMonitor()
        super.orderOut(sender)
    }

    /// Shows the panel and gives it keyboard focus without activating WeChat for Agent.
    func present(preferredScreen: NSScreen?) {
        fitToContent()
        positionUpperCenter(preferredScreen: preferredScreen)
        installKeyMonitor()
        orderFrontRegardless()
        makeKey()
    }

    func fitToContent() {
        guard let content = contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        if size.width > 0, size.height > 0, size != frame.size {
            setContentSize(size)
        }
        invalidateShadow()
    }

    func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitorHolder.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.window === self else {
                return event
            }
            // IME-safe: never steal navigation / commit keys while a composition is in progress.
            if let client = self.firstResponder as? NSTextInputClient, client.hasMarkedText() {
                return event
            }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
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
            case 36, 76: // Return / Enter
                self.onKeyAction?(.confirm(openInCodex: !mods.contains(.command)))
                return nil
            default:
                break
            }
            if mods.isDisjoint(with: [.command, .control, .option]),
               let chars = event.charactersIgnoringModifiers, chars.count == 1,
               let digit = Int(chars), (1...9).contains(digit) {
                self.onKeyAction?(.select(digit - 1))
                return nil
            }
            return event
        }
    }

    func removeKeyMonitor() {
        keyMonitorHolder.remove()
    }

    private func positionUpperCenter(preferredScreen: NSScreen?) {
        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        let screen = preferredScreen
            ?? screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        let x = (visible.midX - frame.width / 2).rounded()
        let y = (visible.minY + visible.height * 0.64 - frame.height / 2).rounded()
        setFrameOrigin(NSPoint(x: x, y: max(visible.minY + 24, min(visible.maxY - frame.height - 24, y))))
    }
}

struct ScenePickerView: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: ScenePickerModel
    let onConfirm: (ScenePreset, Bool) -> Void
    let onDismiss: () -> Void

    private static let green = Color(red: 0.07, green: 0.65, blue: 0.40)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            VStack(spacing: 3) {
                ForEach(Array(state.scenePresets.enumerated()), id: \.element.id) { idx, preset in
                    row(preset, index: idx, isSelected: idx == model.selectedIndex)
                        .onTapGesture(count: 2) {
                            model.selectedIndex = idx
                            onConfirm(preset, true)
                        }
                        .onTapGesture {
                            model.selectedIndex = idx
                        }
                        .help("单击选中 · 双击在 Codex 打开")
                }
            }
            .padding(8)
            Divider().opacity(0.5)
            footer
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.9)
        )
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Self.green)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(headline)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(state.pendingSceneForward?.fileURL != nil
                    ? "已沉淀到 Context 并复制到剪贴板 · 选个场景发给 Codex"
                    : "已复制到剪贴板 · 选个场景发给 Codex")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain)
            .help("收起（Esc）· 内容已在剪贴板")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var headline: String {
        guard let pending = state.pendingSceneForward else { return "微信转发" }
        let attNote = pending.attachmentCount > 0 ? " + \(pending.attachmentCount) 个附件" : ""
        return "微信转发 · \(pending.title)（\(pending.messageCount) 条\(attNote)）"
    }

    private func row(_ preset: ScenePreset, index: Int, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Text(index < 9 ? "\(index + 1)" : "·")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .frame(width: 18, height: 18)
                .background(
                    isSelected ? Color.white.opacity(0.24) : Color.primary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .foregroundStyle(isSelected ? .white : .secondary)

            Image(systemName: preset.icon.isEmpty ? "text.bubble" : preset.icon)
                .font(.system(size: 12.5))
                .frame(width: 18)
                .foregroundStyle(isSelected ? .white : Self.green)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(preset.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                Text(promptPreview(preset))
                    .font(.system(size: 10.5))
                    .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .background(
            isSelected ? Self.green : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    private func promptPreview(_ preset: ScenePreset) -> String {
        let trimmed = TextSanitizer.singleLine(preset.prompt)
        return trimmed.isEmpty ? "仅原文，不加引导词" : trimmed
    }

    private var selectedPreset: ScenePreset? {
        state.scenePresets.indices.contains(model.selectedIndex) ? state.scenePresets[model.selectedIndex] : nil
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                if let preset = selectedPreset { onConfirm(preset, true) }
            } label: {
                footerLabel("↵", "在 Codex 打开")
            }
            .buttonStyle(.borderedProminent)
            .tint(Self.green)
            .controlSize(.small)
            .help("codex://new 打开新会话（附 @路径），正文同时留在剪贴板兜底")

            Button {
                if let preset = selectedPreset { onConfirm(preset, false) }
            } label: {
                footerLabel("⌘↵", "仅带场景复制")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("只写入剪贴板，不切换当前窗口")

            Spacer(minLength: 0)

            Button(action: onDismiss) {
                footerLabel("Esc", "收起")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.03))
    }

    private func footerLabel(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
            Text(text)
                .font(.system(size: 11, weight: .semibold))
        }
    }
}
