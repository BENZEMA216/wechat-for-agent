import AppKit
import SwiftUI

/// Lightweight non-activating confirmation toast pill that appears for ~1.6s after an instant copy
/// without ever stealing focus from Codex or any active editor.
final class ToastOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 50),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        self.contentView = contentView
    }

    func positionTopCenter(preferredScreen: NSScreen? = nil) {
        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        let screen = preferredScreen
            ?? screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        let x = visible.midX - frame.width / 2
        let y = visible.maxY - frame.height - 26
        setFrameOrigin(NSPoint(x: x, y: y))
    }
}

struct ToastOverlayView: View {
    @ObservedObject var state: AppState

    var body: some View {
        Group {
            if let flash = state.overlayToast {
                HStack(spacing: 10) {
                    Image(systemName: flash.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(flash.isError ? Color.red : Color.green)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(flash.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        Text(flash.subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 16)
                .frame(width: 420, height: 50)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder((flash.isError ? Color.red : Color.green).opacity(0.45), lineWidth: 1)
                )
            }
        }
    }
}
