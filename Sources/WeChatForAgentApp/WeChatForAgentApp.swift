import AppKit
import CoreGraphics
import SwiftUI
import WeChatForAgentCore

@main
@MainActor
final class WeChatForAgentMain: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var quickPickerPanel: QuickPickerPanel?
    private let quickPickerModel = QuickPickerModel()
    private var toastPanel: ToastOverlayPanel?
    private var reviewWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var hotKeyManager: GlobalHotKeyManager?
    private var previousFrontmostApp: NSRunningApplication?
    private var activeScreenForPicker: NSScreen?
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
            self?.toggleQuickPicker()
        }
        hotKeyManager?.registerOptionShiftW()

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
        quickPickerPanel?.removeKeyMonitor()
        appState.collector.stop()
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
            button.toolTip = "RAW CONTEXT · WeChat for Agent (⌥⇧W 速选微信记录)"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = NSHostingController(
            rootView: MainPopoverView(
                state: appState,
                collector: appState.collector,
                onOpenQuickPicker: { [weak self] in self?.openQuickPicker() },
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
        appState.onShowOverlayToast = { [weak self] in
            self?.showToastOverlay()
        }
        appState.onHideOverlayToast = { [weak self] in
            self?.hideToastOverlay()
        }
        appState.onOpenQuickPicker = { [weak self] in
            self?.openQuickPicker()
        }
        appState.onOpenReviewWindow = { [weak self] in
            self?.openReviewWindow()
        }
        appState.onOpenSettingsWindow = { [weak self] in
            self?.openSettingsWindow()
        }
    }

    // MARK: - Popover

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

    // MARK: - Raycast-Style Quick Picker (`⌥⇧W`)

    private func toggleQuickPicker() {
        if quickPickerPanel?.isVisible == true {
            dismissQuickPicker(restorePreviousApp: true)
        } else {
            openQuickPicker()
        }
    }

    private func openQuickPicker() {
        popover.performClose(nil)
        let myPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            previousFrontmostApp = front
            activeScreenForPicker = resolveScreen(forPID: front.processIdentifier)
        } else {
            activeScreenForPicker = nil
        }

        quickPickerModel.reset()
        appState.refreshAllState()

        if quickPickerPanel == nil {
            let pickerView = QuickPickerView(
                state: appState,
                model: quickPickerModel,
                onPickAndCopy: { [weak self] chat, scope, asFileRef in
                    self?.completeQuickPickerSelection(chat: chat, scope: scope, asFileRef: asFileRef)
                }
            )
            let hosting = NSHostingView(rootView: pickerView)
            hosting.frame = NSRect(x: 0, y: 0, width: 560, height: 390)

            let panel = QuickPickerPanel(contentView: hosting)
            panel.onResignFocus = { [weak self] in
                self?.dismissQuickPicker(restorePreviousApp: false)
            }
            panel.onKeyAction = { [weak self] action in
                self?.handleQuickPickerKeyAction(action)
            }
            quickPickerPanel = panel
        }

        // Order out non-picker windows so bringing the picker key never drags macOS back to another Space.
        settingsWindow?.orderOut(nil)
        reviewWindow?.orderOut(nil)

        quickPickerPanel?.positionUpperCenter(preferredScreen: activeScreenForPicker)
        quickPickerPanel?.installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)
        quickPickerPanel?.makeKeyAndOrderFront(nil)
    }

    private func handleQuickPickerKeyAction(_ action: QuickPickerPanel.KeyAction) {
        let matches = quickPickerModel.filteredChats(from: appState.exportedChats)
        switch action {
        case .dismiss:
            dismissQuickPicker(restorePreviousApp: true)
        case .moveDown:
            if !matches.isEmpty {
                quickPickerModel.selectedIndex = (quickPickerModel.selectedIndex + 1) % matches.count
            }
        case .moveUp:
            if !matches.isEmpty {
                quickPickerModel.selectedIndex = (quickPickerModel.selectedIndex - 1 + matches.count) % matches.count
            }
        case .cycleScope:
            let all = CopyMessageScope.allCases
            if let idx = all.firstIndex(of: appState.settings.quickCopyScope) {
                var next = appState.settings
                next.quickCopyScope = all[(idx + 1) % all.count]
                appState.saveSettings(next, refreshChats: false)
            }
        case .confirm(let asFileRef):
            if matches.indices.contains(quickPickerModel.selectedIndex) {
                completeQuickPickerSelection(
                    chat: matches[quickPickerModel.selectedIndex],
                    scope: appState.settings.quickCopyScope,
                    asFileRef: asFileRef
                )
            }
        }
    }

    private func completeQuickPickerSelection(chat: ExportedChatSummary, scope: CopyMessageScope, asFileRef: Bool) {
        dismissQuickPicker(restorePreviousApp: true)
        appState.copyChatInstant(chat, scope: scope, forceFileRef: asFileRef)
    }

    private func dismissQuickPicker(restorePreviousApp: Bool) {
        quickPickerPanel?.orderOut(nil)
        if restorePreviousApp, let prev = previousFrontmostApp, !prev.isTerminated {
            prev.activate()
        }
        previousFrontmostApp = nil
    }

    private func resolveScreen(forPID pid: pid_t) -> NSScreen? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
            return nil
        }
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return nil }
        for item in windows {
            guard (item[kCGWindowLayer as String] as? Int) == 0,
                  (item[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width >= 100, rect.height >= 100 else {
                continue
            }
            let appKitCenter = NSPoint(x: rect.midX, y: primaryHeight - rect.midY)
            if let screen = screens.first(where: { $0.frame.contains(appKitCenter) }) {
                return screen
            }
        }
        return nil
    }

    // MARK: - Non-Activating Confirmation Toast

    private func showToastOverlay() {
        if toastPanel == nil {
            let hosting = NSHostingView(rootView: ToastOverlayView(state: appState))
            hosting.frame = NSRect(x: 0, y: 0, width: 420, height: 50)
            toastPanel = ToastOverlayPanel(contentView: hosting)
        }
        toastPanel?.positionTopCenter(preferredScreen: activeScreenForPicker)
        toastPanel?.orderFrontRegardless()
    }

    private func hideToastOverlay() {
        toastPanel?.orderOut(nil)
    }

    // MARK: - Optional Preview & Settings Windows

    private func openReviewWindow() {
        guard let draft = appState.pendingDraft else { return }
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
            win.setContentSize(NSSize(width: 520, height: 560))
            win.center()
            win.isReleasedWhenClosed = false
            settingsWindow = win
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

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
