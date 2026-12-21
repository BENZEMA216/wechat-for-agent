import AppKit
import SwiftUI
import WeChatCaptureEngine

/// Lightweight non-activating confirmation toast pill that appears for ~1.6s after an instant copy
/// without ever stealing focus from WeChat, Codex, or any active editor.
///
/// The panel reserves a fixed transparent canvas (`canvasSize`) and the pill is top-aligned inside it,
/// so long titles/subtitles can wrap to a second line without clipping, regardless of when SwiftUI
/// finishes laying out the new toast content. The canvas is click-through (`ignoresMouseEvents`).
final class ToastOverlayPanel: NSPanel {
    /// Transparent canvas the hosting view fills; the visible pill hugs its top edge.
    static let canvasSize = NSSize(width: 480, height: 96)

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.canvasSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false // SwiftUI draws its own soft shadow; avoids a rectangular shadow around the clear canvas.
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        contentView.frame = NSRect(origin: .zero, size: Self.canvasSize)
        contentView.autoresizingMask = [.width, .height]
        self.contentView = contentView
    }

    /// Never become key or main, even if AppKit asks (e.g. during `orderFrontRegardless`).
    override func makeKey() {}
    override func makeMain() {}

    func positionTopCenter(preferredScreen: NSScreen? = nil, avoidRect: NSRect? = nil) {
        if frame.size != Self.canvasSize {
            setContentSize(Self.canvasSize)
        }
        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        let screen = preferredScreen
            ?? screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        let x = (visible.midX - frame.width / 2).rounded()
        var y = (visible.maxY - frame.height - 20).rounded()

        // Never obscure the visible WeChat Companion Dock Pill! If the visible top pill area of this
        // toast canvas intersects `avoidRect`, drop the toast cleanly below the dock pill.
        if let avoid = avoidRect, !avoid.isEmpty {
            let pillVisualHeight: CGFloat = 68
            let toastVisualRect = NSRect(
                x: x + (frame.width - 440) / 2,
                y: y + frame.height - 6 - pillVisualHeight,
                width: 440,
                height: pillVisualHeight
            )
            if toastVisualRect.intersects(avoid.insetBy(dx: -4, dy: -4)) {
                let shiftedY = (avoid.minY - frame.height - 8).rounded()
                if shiftedY >= visible.minY + 12 {
                    y = shiftedY
                }
            }
        }
        setFrameOrigin(NSPoint(x: x, y: y))
    }
}

struct ToastOverlayView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            if let flash = state.overlayToast {
                ToastPill(title: flash.title, subtitle: flash.subtitle, style: flash.style)
                    .padding(.top, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Spacer(minLength: 0)
        }
        .frame(
            width: ToastOverlayPanel.canvasSize.width,
            height: ToastOverlayPanel.canvasSize.height,
            alignment: .top
        )
        .animation(.easeOut(duration: 0.18), value: state.overlayToast)
    }
}

/// The visible pill (fixed 440pt wide, height grows with content). Title and subtitle each wrap to at
/// most two lines with middle truncation so chat titles and `@path` refs stay readable.
struct ToastPill: View {
    let title: String
    let subtitle: String
    let style: ToastOverlayStyle

    private var tint: Color {
        switch style {
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private var symbolForeground: Color {
        switch style {
        case .warning: return Color.black.opacity(0.85)
        case .success, .error: return .white
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: style.symbolName)
                .font(.system(size: 17, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(symbolForeground, tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(width: 440)
        .frame(minHeight: 44)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(tint.opacity(0.42), lineWidth: 0.9)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 4)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
