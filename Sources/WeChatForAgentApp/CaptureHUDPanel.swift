import AppKit
import SwiftUI
import WeChatCaptureEngine
import WeChatForAgentCore

/// Ultra-slim, non-activating floating island pill that hovers above WeChat without stealing focus.
/// During capture it shows live message count; the instant capture finishes it morphs into a 2-second
/// "Copied to Clipboard — ⌘V to paste" confirmation and disappears automatically.
final class CaptureHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 58),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        self.contentView = contentView
    }

    func positionForCapture(targetWindowFrame: CGRect?) {
        let screens = NSScreen.screens
        guard let fallbackScreen = NSScreen.main ?? screens.first else { return }
        let primaryHeight = screens.first?.frame.height ?? fallbackScreen.frame.height
        let size = frame.size

        if let wx = targetWindowFrame, wx.width >= 320 {
            let appKitTopY = primaryHeight - wx.minY
            let appKitMidPoint = NSPoint(x: wx.midX, y: primaryHeight - wx.midY)
            let targetScreen = screens.first(where: { $0.frame.contains(appKitMidPoint) }) ?? fallbackScreen
            let visible = targetScreen.visibleFrame
            let x = max(visible.minX + 16, min(visible.maxX - size.width - 16, wx.midX - size.width / 2))
            let y = min(visible.maxY - size.height - 12, max(visible.minY + 16, appKitTopY - size.height - 14))
            setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            let visible = fallbackScreen.visibleFrame
            let x = visible.midX - size.width / 2
            let y = visible.maxY - size.height - 24
            setFrameOrigin(NSPoint(x: x, y: y))
        }
    }
}

struct CaptureHUDView: View {
    @ObservedObject var state: AppState
    @ObservedObject var controller: CaptureSessionController
    let onFinish: () -> Void
    let onCancel: () -> Void
    let onOpenAccessibility: () -> Void

    @State private var pulse = false

    var body: some View {
        Group {
            if let flash = state.hudFlashBanner {
                flashPill(flash)
            } else {
                capturingPill
            }
        }
        .frame(width: 470, height: 58)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(borderColor, lineWidth: 1.0)
        )
        .onAppear { pulse = true }
    }

    private var borderColor: Color {
        if let flash = state.hudFlashBanner {
            return (flash.isError ? Color.red : Color.green).opacity(0.45)
        }
        return Color.primary.opacity(0.15)
    }

    private func flashPill(_ flash: AppState.HUDFlashBanner) -> some View {
        HStack(spacing: 10) {
            Image(systemName: flash.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(flash.isError ? Color.red : Color.green)

            VStack(alignment: .leading, spacing: 1) {
                Text(flash.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(flash.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 18)
    }

    private var capturingPill: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(controller.isAutoScrolling ? Color.orange : Color.green)
                .frame(width: 9, height: 9)
                .scaleEffect(pulse ? 1.28 : 0.82)
                .opacity(pulse ? 1.0 : 0.65)
                .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: pulse)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(controller.sessionTitle.isEmpty ? "正在读取微信…" : controller.sessionTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: 130, alignment: .leading)

                    Text("\(controller.messageCount) 条")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.green.opacity(0.18), in: Capsule())
                        .foregroundStyle(Color.green)

                    if controller.isAutoScrolling {
                        Text("自动滚 \(controller.autoScrollStep)/\(controller.autoScrollMaxSteps)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.orange)
                    }
                }

                Text(
                    controller.isAutoScrolling
                        ? "动鼠标或再按 ⌥⇧W 立即复制 · Esc 取消"
                        : "向上滑微信，再按 ⌥⇧W 立即复制到剪贴板"
                )
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if !controller.isAutoScrolling && !state.hasAccessibilityPermission {
                Button("自动滚") {
                    onOpenAccessibility()
                }
                .font(.system(size: 10.5, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.16), in: Capsule())
                .foregroundStyle(.orange)
                .buttonStyle(.plain)
                .help("开启辅助功能后按 ⌥⇧W 自动向上滚屏")
            }

            Button(action: onFinish) {
                Text("复制")
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(
                        controller.messageCount > 0 ? Color(red: 0.07, green: 0.65, blue: 0.40) : Color.secondary.opacity(0.35),
                        in: Capsule()
                    )
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(controller.messageCount == 0)

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("取消（Esc）")
        }
        .padding(.horizontal, 16)
    }
}
