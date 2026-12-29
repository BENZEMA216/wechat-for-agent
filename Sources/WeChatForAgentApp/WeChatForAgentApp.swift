import AppKit
import Combine
import CoreGraphics
import SwiftUI
import WeChatCaptureEngine
import WeChatForAgentCore

@main
@MainActor
final class WeChatForAgentMain: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var quickPickerPanel: QuickPickerPanel?
    private let quickPickerModel = QuickPickerModel()
    private var toastPanel: ToastOverlayPanel?
    private var permissionGuideController: PermissionGuideController?
    private var batchBarPanel: ShareBatchBarPanel?
    private var scenePickerPanel: ScenePickerPanel?
    private let scenePickerModel = ScenePickerModel()
    private var reviewWindow: NSWindow?
    private var reviewWindowToken: UUID?
    private var settingsWindow: NSWindow?
    private var windowsHiddenForPicker: [NSWindow] = []
    private var hotKeyManager: GlobalHotKeyManager?
    private var previousFrontmostApp: NSRunningApplication?
    private var activeScreenForPicker: NSScreen?
    private let appState = AppState()
    private let dockController = WeChatCompanionDockController()
    private var cancellables: Set<AnyCancellable> = []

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

        hotKeyManager = GlobalHotKeyManager(
            onQuickPicker: { [weak self] in self?.toggleQuickPicker() },
            onInstantGrab: { [weak self] in
                guard let self else { return }
                switch HotKeyCopyRoutingPolicy.targetForInstantGrabShortcut(hasBasketItems: self.appState.hasBasketItems) {
                case .grabCurrentChat:
                    self.appState.grabCurrentChatAndCopy(ignoreBasket: true)
                case .copyBasket:
                    self.appState.copyBasketToClipboard()
                }
            }
        )
        hotKeyManager?.registerDefaults()
        appState.hotKeyConflicts = hotKeyManager?.failedShortcuts ?? []

        setupCompanionDock()

        try? FileManager.default.createDirectory(
            at: appState.settings.exportDirectoryURL,
            withIntermediateDirectories: true
        )
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        appState.refreshPermissions()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        RichMediaLinkReceiver.shared.handleIncomingURLs(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPopover()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        dockController.stop()
        permissionGuideController?.close()
        hotKeyManager?.unregister()
        quickPickerPanel?.removeKeyMonitor()
        scenePickerPanel?.removeKeyMonitor()
        scenePickerPanel?.orderOut(nil)
        batchBarPanel?.orderOut(nil)
        appState.shareInboxWatcher.stop()
        appState.clipboardWatcher.stop()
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
            button.toolTip = "RAW CONTEXT · WeChat for Agent（微信多选 → 转发到其他应用 · ⌥⇧C 复制当前会话 · ⌥⇧W 速选会话）"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        let hostingController = NSHostingController(
            rootView: MainPopoverView(
                state: appState,
                collector: appState.collector,
                onOpenQuickPicker: { [weak self] in self?.openQuickPicker() },
                onOpenSettings: { [weak self] in self?.openSettingsWindow() },
                onQuit: { NSApp.terminate(nil) }
            )
        )
        let popoverSize = NSSize(width: 392, height: 590)
        hostingController.preferredContentSize = popoverSize
        pop.contentViewController = hostingController
        pop.contentSize = popoverSize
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
        appState.onOpenPermissionGuide = { [weak self] pane in
            self?.openPermissionGuide(for: pane)
        }
        appState.onResetDockOffset = { [weak self] in
            self?.dockController.resetOffset()
        }
        appState.onShowBatchBar = { [weak self] in
            self?.showBatchBar()
        }
        appState.onHideBatchBar = { [weak self] in
            self?.batchBarPanel?.orderOut(nil)
        }
        appState.onShowScenePicker = { [weak self] in
            self?.showScenePicker()
        }
        appState.onHideScenePicker = { [weak self] in
            self?.scenePickerPanel?.orderOut(nil)
        }
        // A share or cold-launch Open-With URL toast may have arrived before callbacks were wired: catch up.
        if appState.pendingSceneForward != nil { showScenePicker() }
        if !appState.collectedBatches.isEmpty { showBatchBar() }
        if appState.overlayToast != nil { showToastOverlay() }
        appState.shareInboxWatcher.drainReadyBatches()
    }

    // MARK: - Share Extension Panels (Non-Activating)

    /// Screen of whatever app the user is in (usually WeChat right after a share), without activating anything.
    private func frontmostAppScreen() -> NSScreen? {
        let myPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            return resolveScreen(forPID: front.processIdentifier)
        }
        return nil
    }

    private func showBatchBar() {
        guard !appState.collectedBatches.isEmpty else { return }
        if batchBarPanel == nil {
            let view = ShareBatchBarView(
                state: appState,
                onLayoutChange: { [weak self] in self?.batchBarPanel?.fitToContent() }
            )
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 520, height: 150)
            batchBarPanel = ShareBatchBarPanel(contentView: hosting)
        }
        // Never `makeKey` / activate here: WeChat keeps focus so the user can keep multi-selecting.
        batchBarPanel?.present(preferredScreen: frontmostAppScreen())
    }

    private func showScenePicker() {
        guard appState.pendingSceneForward != nil else { return }
        scenePickerModel.reset()
        if scenePickerPanel == nil {
            let view = ScenePickerView(
                state: appState,
                model: scenePickerModel,
                onConfirm: { [weak self] preset, openInCodex in
                    self?.appState.confirmSceneForward(preset: preset, openInCodex: openInCodex)
                },
                onDismiss: { [weak self] in
                    self?.appState.dismissScenePicker()
                }
            )
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 440, height: 360)
            let panel = ScenePickerPanel(contentView: hosting)
            panel.onKeyAction = { [weak self] action in
                self?.handleScenePickerKeyAction(action)
            }
            scenePickerPanel = panel
        }
        // Order out regular windows so making the picker key never drags macOS to another Space.
        settingsWindow?.orderOut(nil)
        reviewWindow?.orderOut(nil)
        scenePickerPanel?.present(preferredScreen: frontmostAppScreen())
    }

    private func handleScenePickerKeyAction(_ action: ScenePickerPanel.KeyAction) {
        let presets = appState.scenePresets
        switch action {
        case .dismiss:
            appState.dismissScenePicker()
        case .select(let index):
            if presets.indices.contains(index) {
                scenePickerModel.selectedIndex = index
            }
        case .moveDown:
            if !presets.isEmpty {
                scenePickerModel.selectedIndex = (scenePickerModel.selectedIndex + 1) % presets.count
            }
        case .moveUp:
            if !presets.isEmpty {
                scenePickerModel.selectedIndex = (scenePickerModel.selectedIndex - 1 + presets.count) % presets.count
            }
        case .confirm(let openInCodex):
            if presets.indices.contains(scenePickerModel.selectedIndex) {
                appState.confirmSceneForward(preset: presets[scenePickerModel.selectedIndex], openInCodex: openInCodex)
            }
        }
    }

    // MARK: - Companion Dock (WeChat Window-Attached Pill)

    private func setupCompanionDock() {
        dockController.titleProvider = { [weak self] in
            self?.appState.collector.currentWeChatWindowTitle
        }
        dockController.onPermissionsChanged = { [weak self] in
            self?.appState.refreshPermissions(notifyDock: false)
        }

        let vm = dockController.viewModel
        vm.onCopyBasket = { [weak self] in self?.appState.copyBasketToClipboard() }
        vm.onCopyBasketAsFileRef = { [weak self] in self?.appState.copyBasketToClipboard(asFileRef: true) }
        vm.onOpenBasketInCodex = { [weak self] in self?.appState.openBasketInCodexDeepLink() }
        vm.onClearBasket = { [weak self] in self?.appState.clearBasket() }
        vm.onGrabCurrentChat = { [weak self] in self?.appState.grabCurrentChatAndCopy(ignoreBasket: true) }
        vm.onCancelGrab = { [weak self] in self?.appState.cancelCurrentChatGrab() }
        vm.onGrabCurrentChatAsFileRef = { [weak self] in self?.appState.grabCurrentChatAndCopy(asFileRef: true, ignoreBasket: true) }
        vm.onSelectScope = { [weak self] scope in
            self?.appState.setQuickCopyScope(scope)
        }
        vm.onOpenPermissionGuide = { [weak self] pane in
            self?.appState.openPermissionGuide(for: pane)
        }
        vm.onRequestScreenRecordingPermission = { [weak self] in
            self?.appState.openScreenRecordingSettings()
        }
        vm.onRequestAccessibilityPermission = { [weak self] in
            self?.appState.openAccessibilitySettings()
        }
        vm.onRelaunchApp = { [weak self] in
            self?.appState.relaunchApp()
        }
        vm.onRevealAppInFinder = { [weak self] in
            self?.appState.revealAppInFinder()
        }
        vm.onOpenQuickPicker = { [weak self] in self?.openQuickPicker() }
        vm.onOpenMainPopover = { [weak self] in self?.openPopover() }
        vm.onOpenFeedbackIssue = { [weak self] in self?.appState.openGitHubFeedbackIssue() }
        vm.onCopyDiagnostics = { [weak self] in self?.appState.copyDiagnosticsForFeedback() }
        vm.onDisableDock = { [weak self] in
            self?.appState.setCompanionDockEnabled(false)
            self?.appState.showOverlayFlash(
                title: "已关闭微信贴窗条",
                subtitle: "可在 设置 → 轻场景 2 步快发 中重新开启",
                isError: false
            )
        }

        appState.onDockStateChanged = { [weak self] in
            self?.syncDockViewModel()
        }

        appState.collector.$currentWeChatWindowTitle
            .removeDuplicates()
            .sink { [weak self] title in
                guard let self else { return }
                let next = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if self.dockController.viewModel.currentChatTitle != next {
                    self.dockController.viewModel.currentChatTitle = next
                }
            }
            .store(in: &cancellables)

        appState.$settings
            .map(\.companionDockEnabled)
            .removeDuplicates()
            .sink { [weak self] enabled in
                self?.dockController.setEnabled(enabled)
            }
            .store(in: &cancellables)

        appState.$settings
            .map(\.quickCopyScope)
            .removeDuplicates()
            .sink { [weak self] scope in
                guard let vm = self?.dockController.viewModel else { return }
                if vm.selectedScope != scope { vm.selectedScope = scope }
                if vm.scopeShortLabel != scope.shortLabel { vm.scopeShortLabel = scope.shortLabel }
            }
            .store(in: &cancellables)

        syncDockViewModel()
        dockController.setEnabled(appState.settings.companionDockEnabled)
        dockController.start()
    }

    /// Mirrors AppState into the dock view model, refreshing live permissions first so AppState and dock never fight over stale booleans.
    private func syncDockViewModel() {
        let vm = dockController.viewModel
        let s = appState
        let perms = s.refreshPermissions(notifyDock: false)
        if vm.basketMessageCount != s.basketMessageCount { vm.basketMessageCount = s.basketMessageCount }
        if vm.basketAttachmentCount != s.basketAttachmentCount { vm.basketAttachmentCount = s.basketAttachmentCount }
        if vm.basketImageCount != s.basketImageCount { vm.basketImageCount = s.basketImageCount }
        if vm.basketFileCount != s.basketFileCount { vm.basketFileCount = s.basketFileCount }
        if vm.basketTitle != s.basketTitle { vm.basketTitle = s.basketTitle }
        if vm.isGrabbing != s.isGrabbingCurrentChat { vm.isGrabbing = s.isGrabbingCurrentChat }
        if vm.grabProgressLabel != s.grabProgressLabel { vm.grabProgressLabel = s.grabProgressLabel }
        if vm.hasScreenRecordingPermission != perms.hasScreenRecording {
            vm.hasScreenRecordingPermission = perms.hasScreenRecording
        }
        if vm.hasAccessibilityPermission != perms.hasAccessibility {
            vm.hasAccessibilityPermission = perms.hasAccessibility
        }
        let chatCount = s.exportedChats.count
        if vm.unifiedChatCount != chatCount { vm.unifiedChatCount = chatCount }
        if vm.selectedScope != s.settings.quickCopyScope { vm.selectedScope = s.settings.quickCopyScope }
        let scopeLabel = s.settings.quickCopyScope.shortLabel
        if vm.scopeShortLabel != scopeLabel { vm.scopeShortLabel = scopeLabel }
        if let title = s.collector.currentWeChatWindowTitle, !title.isEmpty, vm.currentChatTitle != title {
            vm.currentChatTitle = title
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
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    // MARK: - Raycast-Style Quick Picker (`⌥⇧W`)

    private func toggleQuickPicker() {
        if quickPickerPanel?.isVisible == true {
            closeQuickPicker(restoreFocus: false)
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
                collector: appState.collector,
                model: quickPickerModel,
                onPickAndCopy: { [weak self] chat, scope, asFileRef in
                    self?.completeQuickPickerSelection(chat: chat, scope: scope, asFileRef: asFileRef)
                }
            )
            let hosting = NSHostingView(rootView: pickerView)
            hosting.frame = NSRect(x: 0, y: 0, width: 560, height: 390)

            let panel = QuickPickerPanel(contentView: hosting)
            panel.onResignFocus = { [weak self] in
                self?.closeQuickPicker(restoreFocus: false)
            }
            panel.onKeyAction = { [weak self] action in
                self?.handleQuickPickerKeyAction(action)
            }
            quickPickerPanel = panel
        }

        // Order out non-picker windows so bringing the picker key never drags macOS back to another Space,
        // remembering which ones were open so pressing `Esc` restores them cleanly.
        windowsHiddenForPicker = []
        if let sw = settingsWindow, sw.isVisible {
            windowsHiddenForPicker.append(sw)
            sw.orderOut(nil)
        }
        if let rw = reviewWindow, rw.isVisible {
            windowsHiddenForPicker.append(rw)
            rw.orderOut(nil)
        }

        // The picker is a `.nonactivatingPanel`: it takes keyboard focus WITHOUT activating WeChat for Agent,
        // so the app the user was in (Codex / WeChat) stays the active app and receives `⌘V` right after.
        quickPickerPanel?.positionUpperCenter(preferredScreen: activeScreenForPicker)
        quickPickerPanel?.installKeyMonitor()
        quickPickerPanel?.orderFrontRegardless()
        quickPickerPanel?.makeKey()
    }

    private func handleQuickPickerKeyAction(_ action: QuickPickerPanel.KeyAction) {
        let matches = quickPickerModel.filteredChats(from: appState.exportedChats)
        let clamped = quickPickerModel.syncSelection(in: matches)
        switch action {
        case .dismiss:
            closeQuickPicker(restoreFocus: true)
        case .moveDown:
            if !matches.isEmpty {
                let nextIdx = QuickPickerSelectionPolicy.moveDown(from: clamped, matchCount: matches.count)
                quickPickerModel.select(index: nextIdx, in: matches)
            }
        case .moveUp:
            if !matches.isEmpty {
                let prevIdx = QuickPickerSelectionPolicy.moveUp(from: clamped, matchCount: matches.count)
                quickPickerModel.select(index: prevIdx, in: matches)
            }
        case .cycleScope:
            let all = CopyMessageScope.allCases
            if let idx = all.firstIndex(of: appState.settings.quickCopyScope) {
                appState.setQuickCopyScope(all[(idx + 1) % all.count])
            }
        case .confirm(let cmdHeld):
            if matches.indices.contains(clamped) {
                let defaultAsRef = (appState.settings.clipboardOutputMode == .codexFileRef)
                let asFileRef = cmdHeld ? !defaultAsRef : defaultAsRef
                completeQuickPickerSelection(
                    chat: matches[clamped],
                    scope: appState.settings.quickCopyScope,
                    asFileRef: asFileRef
                )
            }
        }
    }

    private func completeQuickPickerSelection(chat: ExportedChatSummary, scope: CopyMessageScope, asFileRef: Bool) {
        // Copy-only: just hide the picker. Never activate/switch the foreground app.
        windowsHiddenForPicker.removeAll()
        closeQuickPicker(restoreFocus: false)
        appState.copyChatInstant(chat, scope: scope, forceFileRef: asFileRef)
    }

    /// Hides the picker. `restoreFocus` is only honored on `Esc` (restoring previously visible app windows
    /// or returning focus to the previous app if WeChat for Agent became active).
    private func closeQuickPicker(restoreFocus: Bool) {
        quickPickerPanel?.orderOut(nil)
        activeScreenForPicker = nil
        if restoreFocus {
            let hidden = windowsHiddenForPicker
            windowsHiddenForPicker.removeAll()
            if !hidden.isEmpty {
                for w in hidden {
                    w.orderFrontRegardless()
                }
                hidden.last?.makeKey()
            } else if NSApp.isActive, let prev = previousFrontmostApp, !prev.isTerminated {
                prev.activate()
            }
        } else {
            windowsHiddenForPicker.removeAll()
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
            hosting.frame = NSRect(origin: .zero, size: ToastOverlayPanel.canvasSize)
            toastPanel = ToastOverlayPanel(contentView: hosting)
        }
        // Show on the screen of whatever app the user is in (WeChat / Codex) without activating anything,
        // avoiding any overlap with the visible WeChat Companion Dock Pill.
        let myPID = ProcessInfo.processInfo.processIdentifier
        var screen = activeScreenForPicker
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            screen = resolveScreen(forPID: front.processIdentifier) ?? screen
        }
        let dockAvoidRect: NSRect? = dockController.panel.isVisible ? dockController.panel.frame : nil
        toastPanel?.positionTopCenter(preferredScreen: screen, avoidRect: dockAvoidRect)
        toastPanel?.orderFrontRegardless()
    }

    private func hideToastOverlay() {
        toastPanel?.orderOut(nil)
    }

    // MARK: - Floating Drag-to-Grant Permission Guide

    private func openPermissionGuide(for pane: SystemSettingsPrivacyPane) {
        let controller: PermissionGuideController
        if let existing = permissionGuideController {
            controller = existing
        } else {
            let created = PermissionGuideController()
            created.onSelectPane = { [weak self] nextPane in
                self?.appState.openSystemSettingsPane(nextPane)
            }
            created.onOpenSystemSettings = { [weak self] targetPane in
                self?.appState.openSystemSettingsPane(targetPane)
            }
            created.onRevealInFinder = { [weak self] in
                self?.appState.revealAppInFinder()
            }
            created.onRelaunchApp = { [weak self] in
                self?.appState.relaunchApp()
            }
            created.onResetPermission = { [weak self] targetPane, done in
                guard let self else {
                    done(false, "应用状态未就绪")
                    return
                }
                self.appState.resetPermissionRecord(for: targetPane, completion: done)
            }
            created.onOpenFeedbackIssue = { [weak self] in
                self?.appState.openGitHubFeedbackIssue(category: .permissions)
            }
            created.onPollPermissions = { [weak self] in
                self?.appState.refreshPermissions() ?? PermissionStatus(hasScreenRecording: false, hasAccessibility: false)
            }
            permissionGuideController = created
            controller = created
        }
        controller.present(pane: pane, status: appState.refreshPermissions())
    }

    // MARK: - Optional Preview & Settings Windows

    private func openReviewWindow() {
        guard let draft = appState.pendingDraft else { return }
        reviewWindow?.close()
        reviewWindow = nil
        let token = UUID()
        reviewWindowToken = token

        let view = ExportPreviewView(
            state: appState,
            initialDraft: draft,
            onClose: { [weak self] in
                guard let self, self.reviewWindowToken == token else { return }
                self.reviewWindow?.close()
                self.reviewWindow = nil
                self.reviewWindowToken = nil
            }
        )
        let controller = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: controller)
        win.title = "RAW CONTEXT · WeChat for Agent"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.minSize = NSSize(width: 580, height: 460)
        win.setContentSize(NSSize(width: 660, height: 540))
        win.center()
        win.isReleasedWhenClosed = false
        reviewWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func openSettingsWindow() {
        popover.performClose(nil)
        appState.refreshAllState()
        appState.refreshShareSlotStatusesAsync()
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(state: appState))
            let win = NSWindow(contentViewController: controller)
            win.title = "设置 · WeChat for Agent"
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.setContentSize(NSSize(width: 560, height: 640))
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
