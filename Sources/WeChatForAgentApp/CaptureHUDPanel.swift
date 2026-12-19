import AppKit
import SwiftUI
import WeChatCaptureEngine
import WeChatForAgentCore

/// Non-activating floating capture capsule that hovers above WeChat without stealing window focus.
final class CaptureHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 536, height: 84),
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
            // Convert Quartz top-left rect to AppKit bottom-left coordinates and resolve the screen containing WeChat!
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
    @ObservedObject var controller: CaptureSessionController
    let onFinish: () -> Void
    let onCancel: () -> Void
    let onOpenAccessibility: () -> Void

    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                // Live recording dot + title
                HStack(spacing: 7) {
                    Circle()
                        .fill(controller.isAutoScrolling ? Color.orange : Color.green)
                        .frame(width: 9, height: 9)
                        .scaleEffect(pulse ? 1.25 : 0.85)
                        .opacity(pulse ? 1.0 : 0.65)
                        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)

                    Text(controller.sessionTitle.isEmpty ? "等待定位微信聊天…" : controller.sessionTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: 135, alignment: .leading)

                    Text("\(controller.messageCount) 条")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.18), in: Capsule())
                        .foregroundStyle(Color.green)

                    if controller.gapCount > 0 {
                        Label("断层 \(controller.gapCount)", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.orange)
                    }
                }

                Spacer(minLength: 4)

                // Depth selector + Auto-scroll toggle
                Menu {
                    ForEach(AutoScrollDepth.allCases) { depth in
                        Button {
                            controller.autoScrollDepth = depth
                        } label: {
                            HStack {
                                Text("自动滚 \(depth.displayLabel)")
                                if controller.autoScrollDepth == depth {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Text(controller.autoScrollDepth.displayLabel)
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    controller.toggleAutoScroll()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: controller.isAutoScrolling ? "stop.fill" : "arrow.up.circle.fill")
                            .font(.system(size: 11))
                        Text(controller.isAutoScrolling ? "停滚" : "自动滚屏")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        controller.isAutoScrolling ? Color.orange.opacity(0.22) : Color.primary.opacity(0.10),
                        in: Capsule()
                    )
                    .foregroundStyle(controller.isAutoScrolling ? Color.orange : Color.primary)
                }
                .buttonStyle(.plain)

                // Primary Finish button
                Button(action: onFinish) {
                    Text("完成导出")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            controller.messageCount > 0 ? Color.green : Color.secondary.opacity(0.35),
                            in: Capsule()
                        )
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(controller.messageCount == 0)

                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("取消抓取")
            }

            // Bottom subtle live status & latest captured line
            HStack(spacing: 8) {
                Text(controller.statusHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if controller.permissionIssue == .accessibilityRequired {
                    Button("去开辅助功能") {
                        onOpenAccessibility()
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                }

                Spacer(minLength: 4)

                if let latest = controller.latestPreviewLines.first {
                    Text(latest)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .frame(maxWidth: 185, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 536)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
        )
        .onAppear { pulse = true }
    }
}
