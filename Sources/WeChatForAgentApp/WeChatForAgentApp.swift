import AppKit
import Combine
import SwiftUI
import WeChatForAgentCore

@main
@MainActor
final class WeChatForAgentMain: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var hudPanel: CaptureHUDPanel?
    private var reviewWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var hotKeyManager: GlobalHotKeyManager?
    private var hudPositionCancellable: AnyCancellable?
    private var hudPositionedForCurrentSession = false
    private let appState = AppState()

    static func main() {
        let app = NSApplication.shared
        let delegate = WeChatForAgentMain()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupEditMenu()
        setupStatusBarAndPopover()
        wireCallbacks()

        hotKeyManager = GlobalHotKeyManager { [weak self] in
            self?.appState.toggleCaptureFromHotKey()
        }
        hotKeyManager?.registerOptionShiftW()

        // Ensure default export root exists on first launch so INDEX.md is immediately discoverable
        try? FileManager.default.createDirectory(
            at: appState.settings.exportDirectoryURL,
            withIntermediateDirectories: true
        )
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPopover()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager?.unregister()
        appState.captureController.cancelSession()
    }

    // MARK: - Setup

    private func setupStatusBarAndPopover() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            if let img = NSImage(systemSymbolName: "bubble.left.and.text.bubble.right.fill", accessibilityDescription: "WeChat for Agent") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "W"
            }
            button.toolTip = "RAW CONTEXT · WeChat for Agent (⌥⇧W)"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = NSHostingController(
            rootView: MainPopoverView(
                state: appState,
                onOpenSettings: { [weak self] in self?.openSettingsWindow() },
                onQuit: { NSApp.terminate(nil) }
            )
        )
        popover = pop
    }

    private func wireCallbacks() {
        appState.onClosePopover = { [weak self] in
            self?.popover.performClose(nil)
        }
        appState.onShowHUD = { [weak self] in
            self?.showCaptureHUD()
        }
        appState.onHideHUD = { [weak self] in
            self?.hideCaptureHUD()
        }
        appState.onOpenReviewWindow = { [weak self] in
            self?.openReviewWindow()
        }
        appState.onOpenSettingsWindow = { [weak self] in
            self?.openSettingsWindow()
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            openPopover()
        }
    }

    private func openPopover() {
        guard let button = statusItem.button else { return }
        appState.refreshAllState()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func showCaptureHUD() {
        if hudPanel == nil {
            let hudView = CaptureHUDView(
                state: appState,
                controller: appState.captureController,
                onFinish: { [weak self] in self?.appState.finishCapture() },
                onCancel: { [weak self] in self?.appState.cancelCapture() },
                onOpenAccessibility: { [weak self] in self?.appState.openAccessibilitySettings() }
            )
            let hosting = NSHostingView(rootView: hudView)
            hosting.frame = NSRect(x: 0, y: 0, width: 470, height: 58)
            hudPanel = CaptureHUDPanel(contentView: hosting)
            appState.captureController.hudExclusionRectProvider = { [weak self] in
                self?.hudPanel?.frame
            }
        }
        hudPositionedForCurrentSession = false
        hudPanel?.positionForCapture(targetWindowFrame: appState.captureController.targetWindowFrame)
        hudPanel?.orderFrontRegardless()

        hudPositionCancellable = appState.captureController.$targetWindowFrame
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] frame in
                guard let self, !self.hudPositionedForCurrentSession else { return }
                self.hudPositionedForCurrentSession = true
                self.hudPanel?.positionForCapture(targetWindowFrame: frame)
            }
    }

    private func hideCaptureHUD() {
        hudPositionCancellable = nil
        hudPositionedForCurrentSession = false
        hudPanel?.orderOut(nil)
    }

    private func openReviewWindow() {
        guard let draft = appState.pendingDraft else { return }
        // Close any previous review window before opening a new one to avoid orphaned windows.
        reviewWindow?.close()
        reviewWindow = nil

        let view = ExportPreviewView(
            state: appState,
            initialDraft: draft,
            onClose: { [weak self] in
                self?.reviewWindow?.close()
                self?.reviewWindow = nil
            }
        )
        let controller = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: controller)
        win.title = "RAW CONTEXT · WeChat for Agent"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.setContentSize(NSSize(width: 640, height: 520))
        win.center()
        win.isReleasedWhenClosed = false
        reviewWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func openSettingsWindow() {
        popover.performClose(nil)
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(state: appState))
            let win = NSWindow(contentViewController: controller)
            win.title = "设置 · WeChat for Agent"
            win.styleMask = [.titled, .closable, .miniaturizable]
            win.setContentSize(NSSize(width: 500, height: 500))
            win.center()
            win.isReleasedWhenClosed = false
            settingsWindow = win
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Standard macOS Edit menu so ⌘C / ⌘V / ⌘X / ⌘A work inside text fields in accessory menu-bar apps.
    private func setupEditMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 WeChat for Agent", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
