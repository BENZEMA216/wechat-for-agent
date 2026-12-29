import AppKit
import Combine
import SwiftUI
import WeChatCaptureEngine
import WeChatForAgentCore

// MARK: - View Model

/// State + callbacks for the WeChat window-attached companion pill.
///
/// Every primary action is copy-only (clipboard + non-activating toast). Nothing here ever activates
/// WeChat for Agent or moves focus away from WeChat; the only exception is `onOpenBasketInCodex`,
/// which is reachable solely through an explicit `···` menu item.
@MainActor
final class WeChatCompanionDockViewModel: ObservableObject {
    @Published var isEnabled: Bool = true
    @Published var isCollapsed: Bool = false
    @Published var isGrabbing: Bool = false
    @Published var grabProgressLabel: String = ""
    @Published var basketMessageCount: Int = 0
    @Published var basketAttachmentCount: Int = 0
    @Published var basketImageCount: Int = 0
    @Published var basketFileCount: Int = 0
    @Published var basketTitle: String = ""
    @Published var currentChatTitle: String = ""
    @Published var selectedScope: CopyMessageScope = .last30
    @Published var scopeShortLabel: String = "30 条"
    @Published var hasScreenRecordingPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var unifiedChatCount: Int = 0
    /// Automatically hides the redundant short chat title inside the pill when WeChat's window is narrow.
    @Published var isCompactWidth: Bool = false

    /// Default primary action when the basket has items (copy-only).
    var onCopyBasket: (() -> Void)?
    var onCopyBasketAsFileRef: (() -> Void)?
    /// Explicit user-invoked `codex://` action (menu only).
    var onOpenBasketInCodex: (() -> Void)?
    var onClearBasket: (() -> Void)?
    /// Default primary action when the basket is empty (copy-only).
    var onGrabCurrentChat: (() -> Void)?
    var onCancelGrab: (() -> Void)?
    var onGrabCurrentChatAsFileRef: (() -> Void)?
    /// Switches the copy scope directly from the floating pill.
    var onSelectScope: ((CopyMessageScope) -> Void)?
    /// Opens the floating drag-to-grant `PermissionGuidePanel` side-by-side with System Settings.
    var onOpenPermissionGuide: ((SystemSettingsPrivacyPane) -> Void)?
    /// Opens macOS Screen Recording permission prompt & System Settings.
    var onRequestScreenRecordingPermission: (() -> Void)?
    /// Opens macOS Accessibility permission prompt & System Settings.
    var onRequestAccessibilityPermission: (() -> Void)?
    /// Relaunches the app bundle so newly granted macOS TCC permissions take effect.
    var onRelaunchApp: (() -> Void)?
    /// Reveals the running `.app` bundle in Finder for `-` / drag-in re-authorization after upgrades.
    var onRevealAppInFinder: (() -> Void)?
    var onOpenQuickPicker: (() -> Void)?
    var onOpenMainPopover: (() -> Void)?
    var onOpenFeedbackIssue: (() -> Void)?
    var onCopyDiagnostics: (() -> Void)?
    /// Called after the user picks "关闭贴窗条"; the dock has already set `isEnabled = false` and hidden itself.
    var onDisableDock: (() -> Void)?

    // Internal drag plumbing (wired by `WeChatCompanionDockController`).
    var onDragBegan: (() -> Void)?
    var onDragChanged: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var onResetOffset: (() -> Void)?

    var hasBasketItems: Bool {
        basketMessageCount > 0 || basketAttachmentCount > 0 || basketImageCount > 0 || basketFileCount > 0
    }

    init() {}
}

// MARK: - Panel

/// Borderless, non-activating floating panel. Clicks run immediately without activating the app
/// or taking key status, so WeChat stays frontmost and keeps keyboard focus.
final class WeChatCompanionDockPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect = NSRect(x: 0, y: 0, width: 260, height: 36)) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
    }

    override func makeKey() {}
    override func makeMain() {}
}

/// Hosting view that accepts the first click (no "click once to focus" in a non-key panel)
/// and reports unconstrained intrinsic size changes so the controller can resize the panel
/// cleanly on the same layout pass without clamping to a prior narrow frame.
private final class DockHostingView<Content: View>: NSHostingView<Content> {
    var onIntrinsicSizeChange: (() -> Void)?
    private var lastMeasuredSize: NSSize = .zero
    private var isMeasuring = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        if !isMeasuring {
            onIntrinsicSizeChange?()
        }
    }

    override func layout() {
        super.layout()
        guard !isMeasuring else { return }
        let measured = currentNaturalSize()
        if measured != lastMeasuredSize {
            lastMeasuredSize = measured
            onIntrinsicSizeChange?()
        }
    }

    func measureUnconstrainedSize() -> NSSize {
        isMeasuring = true
        defer { isMeasuring = false }
        layoutSubtreeIfNeeded()
        let measured = currentNaturalSize()
        lastMeasuredSize = measured
        return measured
    }

    private func currentNaturalSize() -> NSSize {
        DockLayoutGeometry.normalizedPillSize(
            intrinsicSize: intrinsicContentSize,
            fittingSize: fittingSize
        )
    }
}

// MARK: - Controller

/// Shows the pill docked at the top-right of WeChat's chat window ONLY while WeChat is frontmost.
/// Outside WeChat it runs no timer and the panel is ordered out (zero CPU).
@MainActor
final class WeChatCompanionDockController {
    let viewModel: WeChatCompanionDockViewModel
    let panel: WeChatCompanionDockPanel

    /// Optional live chat-title source (e.g. `collector.currentWeChatWindowTitle`). When nil, the dock
    /// falls back to the CoreGraphics window title (ignoring the generic "微信"/"WeChat").
    var titleProvider: (() -> String?)?
    /// Fired when live permission polling observes a transition (or when WeChat becomes active) so `AppState` stays in sync.
    var onPermissionsChanged: (() -> Void)?

    private static let offsetXKey = "WeChatCompanionDock.offsetX"
    private static let offsetYKey = "WeChatCompanionDock.offsetY"
    private static let collapsedKey = "WeChatCompanionDock.collapsed"
    private static let trackingInterval: TimeInterval = 0.25
    /// Clearance from WeChat's right edge so the pill sits cleanly left of WeChat 4.2.1's `👤` / `···` icons.
    private static let rightInset: CGFloat = DockLayoutGeometry.defaultRightInset
    private static let topInset: CGFloat = DockLayoutGeometry.defaultTopInset

    private final class DockTeardown: @unchecked Sendable {
        var trackingTimer: Timer?
        var workspaceObservers: [NSObjectProtocol] = []

        func stopTimer() {
            trackingTimer?.invalidate()
            trackingTimer = nil
        }

        func removeObservers() {
            let center = NSWorkspace.shared.notificationCenter
            for obs in workspaceObservers {
                center.removeObserver(obs)
            }
            workspaceObservers.removeAll()
        }

        func tearDown() {
            guard trackingTimer != nil || !workspaceObservers.isEmpty else { return }
            if Thread.isMainThread {
                stopTimer()
                removeObservers()
            } else {
                DispatchQueue.main.async { [self] in
                    stopTimer()
                    removeObservers()
                }
            }
        }
    }

    private let hostingView: DockHostingView<WeChatCompanionDockView>
    private let teardown = DockTeardown()
    private var cancellables: Set<AnyCancellable> = []
    private var isStarted = false
    private var lastWeChatFrame: CGRect?
    private var lastMainResolution: WeChatMainWindowResolution?
    private var offset: CGVector
    private var dragStartMouse: NSPoint?
    private var dragStartOffset: CGVector = .zero
    private var didMoveDuringDrag = false
    private var pendingResize = false
    private var screenChangeObserver: NSObjectProtocol?

    init(viewModel providedModel: WeChatCompanionDockViewModel? = nil) {
        let viewModel = providedModel ?? WeChatCompanionDockViewModel()
        self.viewModel = viewModel
        let defaults = UserDefaults.standard
        self.offset = CGVector(
            dx: defaults.double(forKey: Self.offsetXKey),
            dy: defaults.double(forKey: Self.offsetYKey)
        )
        viewModel.isCollapsed = defaults.bool(forKey: Self.collapsedKey)

        panel = WeChatCompanionDockPanel()
        hostingView = DockHostingView(rootView: WeChatCompanionDockView(model: viewModel))
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView

        hostingView.onIntrinsicSizeChange = { [weak self] in
            self?.scheduleResize()
        }
        wireViewModel()
    }

    deinit {
        teardown.tearDown()
    }

    // MARK: Public API

    func start() {
        guard !isStarted else {
            evaluateVisibility()
            return
        }
        isStarted = true
        installWorkspaceObservers()
        evaluateVisibility()
    }

    func stop() {
        isStarted = false
        removeWorkspaceObservers()
        stopTracking()
        panel.orderOut(nil)
    }

    func setEnabled(_ enabled: Bool) {
        if viewModel.isEnabled != enabled {
            viewModel.isEnabled = enabled // `$isEnabled` sink re-evaluates visibility.
        } else {
            evaluateVisibility()
        }
    }

    /// Re-reads WeChat's window frame and repositions immediately (also shows/hides as appropriate).
    func refreshPositionNow() {
        evaluateVisibility(forceReposition: true)
    }

    /// Clears the user's custom drag offset and snaps back to the default top-right dock position.
    func resetOffset() {
        offset = .zero
        UserDefaults.standard.removeObject(forKey: Self.offsetXKey)
        UserDefaults.standard.removeObject(forKey: Self.offsetYKey)
        refreshPositionNow()
    }

    // MARK: Wiring

    private func wireViewModel() {
        viewModel.$isEnabled
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.evaluateVisibility(forceReposition: true) }
            }
            .store(in: &cancellables)

        viewModel.$isCollapsed
            .dropFirst()
            .removeDuplicates()
            .sink { value in
                UserDefaults.standard.set(value, forKey: Self.collapsedKey)
            }
            .store(in: &cancellables)

        // Fallback resize hook: any published change may alter the pill width.
        viewModel.objectWillChange
            .sink { [weak self] _ in self?.scheduleResize() }
            .store(in: &cancellables)

        viewModel.onDragBegan = { [weak self] in self?.beginDrag() }
        viewModel.onDragChanged = { [weak self] in self?.updateDrag() }
        viewModel.onDragEnded = { [weak self] in self?.endDrag() }
        viewModel.onResetOffset = { [weak self] in self?.resetOffset() }
    }

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let center = NSWorkspace.shared.notificationCenter

        teardown.workspaceObservers.append(
            center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.evaluateVisibility(forceReposition: true) }
            }
        )

        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.evaluateVisibility(forceReposition: true)
            }
        }

        for name in [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            teardown.workspaceObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.hideAndStopTracking() }
                }
            )
        }

        for name in [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ] {
            teardown.workspaceObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.evaluateVisibility(forceReposition: true) }
                }
            )
        }
    }

    private func removeWorkspaceObservers() {
        teardown.removeObservers()
        if let obs = screenChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            screenChangeObserver = nil
        }
    }

    // MARK: Visibility & Tracking

    private var weChatIsFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == CaptureBoundary.chatBundleID
    }

    private func evaluateVisibility(forceReposition: Bool = false) {
        guard isStarted, viewModel.isEnabled, weChatIsFrontmost else {
            hideAndStopTracking()
            return
        }
        pollPermissions(forceNotify: true)
        startTrackingIfNeeded()
        if forceReposition { lastWeChatFrame = nil }
        trackTick()
    }

    private func cancelInProgressDragAndRestoreOffset() {
        if dragStartMouse != nil {
            offset = dragStartOffset
            dragStartMouse = nil
            didMoveDuringDrag = false
        }
    }

    private func hideAndStopTracking() {
        stopTracking()
        cancelInProgressDragAndRestoreOffset()
        DockMenu.cancelActiveMenu()
        lastWeChatFrame = nil
        lastMainResolution = nil
        if !viewModel.currentChatTitle.isEmpty {
            viewModel.currentChatTitle = ""
        }
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func startTrackingIfNeeded() {
        guard teardown.trackingTimer == nil else { return }
        let timer = Timer(timeInterval: Self.trackingInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackTick() }
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        teardown.trackingTimer = timer
    }

    private func stopTracking() {
        teardown.stopTimer()
    }

    private func pollPermissions(forceNotify: Bool) {
        let screenOK = CaptureBoundary.hasScreenCapturePermission()
        let axOK = CaptureBoundary.hasAccessibilityPermission()
        var changed = false
        if viewModel.hasScreenRecordingPermission != screenOK {
            viewModel.hasScreenRecordingPermission = screenOK
            changed = true
        }
        if viewModel.hasAccessibilityPermission != axOK {
            viewModel.hasAccessibilityPermission = axOK
            changed = true
        }
        if changed || forceNotify {
            onPermissionsChanged?()
        }
    }

    private func hideForNonMainOrOccludedWindow() {
        lastWeChatFrame = nil
        lastMainResolution = nil
        cancelInProgressDragAndRestoreOffset()
        DockMenu.cancelActiveMenu()
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func trackTick() {
        guard isStarted, viewModel.isEnabled, weChatIsFrontmost else {
            hideAndStopTracking()
            return
        }
        pollPermissions(forceNotify: false)
        guard let resolution = CaptureBoundary.findWeChatMainWindowForDock() else {
            // Minimized / hidden / Channels / Official Accounts / Mini Programs / non-main window on top.
            hideForNonMainOrOccludedWindow()
            return
        }
        let win = resolution.window
        refreshTitle(windowTitle: win.title)
        let compact = win.frame.width < 660
        if viewModel.isCompactWidth != compact {
            viewModel.isCompactWidth = compact
        }

        let desiredSize = pillSize()
        guard let layout = computeTargetFrames(weChatFrame: win.frame, premeasuredSize: desiredSize) else {
            hideForNonMainOrOccludedWindow()
            return
        }
        // Never paint the floating pill over any higher-Z-order normal window (e.g. Channels, Official
        // Accounts, or overlapping third-party windows covering the main window's top-right area).
        // Skip occlusion hide mid-drag so dragging across an occluded zone doesn't abort and strand `offset`;
        // `endDrag()` validates and reverts occluded drop positions cleanly.
        if dragStartMouse == nil && resolution.isPillOccluded(pillCGRect: layout.cg) {
            hideForNonMainOrOccludedWindow()
            return
        }

        if win.frame != lastWeChatFrame || !panel.isVisible || panel.frame != layout.appKit {
            lastWeChatFrame = win.frame
            lastMainResolution = resolution
            applyTargetFrame(layout.appKit)
        } else {
            lastMainResolution = resolution
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func refreshTitle(windowTitle: String) {
        let provided = titleProvider?()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cg = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cgMeaningful = (cg.isEmpty || cg == "微信" || cg.lowercased() == "wechat") ? nil : cg
        let next = (provided?.isEmpty == false ? provided : nil) ?? cgMeaningful ?? ""
        if next != viewModel.currentChatTitle {
            viewModel.currentChatTitle = next
        }
    }

    // MARK: Geometry

    private func scheduleResize() {
        guard !pendingResize else { return }
        pendingResize = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingResize = false
                guard self.panel.isVisible, let frame = self.lastWeChatFrame else { return }
                guard let layout = self.computeTargetFrames(weChatFrame: frame) else { return }
                if self.dragStartMouse == nil,
                   self.lastMainResolution?.isPillOccluded(pillCGRect: layout.cg) == true
                {
                    self.hideForNonMainOrOccludedWindow()
                    return
                }
                self.applyTargetFrame(layout.appKit)
            }
        }
    }

    private func pillSize() -> NSSize {
        hostingView.measureUnconstrainedSize()
    }

    /// Computes both AppKit and CoreGraphics target rects for the pill relative to WeChat's main window.
    private func computeTargetFrames(
        weChatFrame cgRect: CGRect,
        premeasuredSize: NSSize? = nil
    ) -> (appKit: NSRect, cg: CGRect)? {
        guard let primary = NSScreen.screens.first else { return nil }
        let primaryHeight = primary.frame.height
        let win = DockLayoutGeometry.appKitWindowRect(
            fromCoreGraphics: cgRect,
            primaryScreenHeight: primaryHeight
        )
        let center = NSPoint(x: win.midX, y: win.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? NSScreen.screens.max(by: { $0.frame.intersection(win).area < $1.frame.intersection(win).area })
            ?? primary
        let visible = screen.visibleFrame

        let size = premeasuredSize ?? pillSize()
        let target = DockLayoutGeometry.frame(
            weChatAppKitFrame: win,
            pillSize: size,
            visibleScreenFrame: visible,
            offset: offset,
            rightInset: Self.rightInset,
            topInset: Self.topInset
        )
        let cgTarget = DockLayoutGeometry.coreGraphicsRect(
            fromAppKit: target,
            primaryScreenHeight: primaryHeight
        )
        return (target, cgTarget)
    }

    private func applyTargetFrame(_ target: NSRect) {
        let targetContentRect = NSRect(origin: .zero, size: target.size)
        if panel.frame != target || hostingView.frame != targetContentRect {
            panel.setFrame(target, display: true, animate: false)
            hostingView.frame = targetContentRect
            hostingView.layoutSubtreeIfNeeded()
            panel.invalidateShadow()
        }
    }

    /// Converts WeChat's CoreGraphics (top-left origin) window rect into AppKit (bottom-left origin)
    /// screen coordinates and docks the pill at its top-right, clear of WeChat 4.2.1's header icons
    /// and top-left traffic lights and clamped inside the screen's visible frame.
    private func applyLayout(weChatFrame cgRect: CGRect, premeasuredSize: NSSize? = nil) {
        guard let layout = computeTargetFrames(weChatFrame: cgRect, premeasuredSize: premeasuredSize) else {
            return
        }
        applyTargetFrame(layout.appKit)
    }

    // MARK: Drag Offset

    private func beginDrag() {
        DockMenu.cancelActiveMenu()
        dragStartMouse = NSEvent.mouseLocation
        dragStartOffset = offset
        didMoveDuringDrag = false
    }

    private func updateDrag() {
        guard let start = dragStartMouse, let frame = lastWeChatFrame else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - start.x
        let dy = now.y - start.y
        if hypot(dx, dy) >= 3 {
            didMoveDuringDrag = true
        }
        offset = CGVector(dx: dragStartOffset.dx + dx, dy: dragStartOffset.dy + dy)
        applyLayout(weChatFrame: frame)
    }

    private func endDrag() {
        guard dragStartMouse != nil else { return }
        dragStartMouse = nil
        let moved = didMoveDuringDrag
        didMoveDuringDrag = false
        guard moved else { return }
        if let frame = lastWeChatFrame,
           let layout = computeTargetFrames(weChatFrame: frame),
           lastMainResolution?.isPillOccluded(pillCGRect: layout.cg) == true
        {
            offset = dragStartOffset
            applyLayout(weChatFrame: frame)
            return
        }
        UserDefaults.standard.set(Double(offset.dx), forKey: Self.offsetXKey)
        UserDefaults.standard.set(Double(offset.dy), forKey: Self.offsetYKey)
    }
}

private extension NSRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

// MARK: - Popup Menu (no activation)

/// Pops an `NSMenu` at the cursor. Menus track without activating the app, so WeChat stays frontmost.
@MainActor
private enum DockMenu {
    private static weak var activeMenu: NSMenu?

    static func cancelActiveMenu() {
        activeMenu?.cancelTracking()
        activeMenu = nil
    }

    enum Entry {
        case action(String, String?, () -> Void)
        case checkedAction(String, Bool, () -> Void)
        case info(String, String?)
        case separator
    }

    private final class Handler: NSObject {
        let block: () -> Void
        init(_ block: @escaping () -> Void) { self.block = block }
        @objc func fire() { block() }
    }

    static func popUp(_ entries: [Entry]) {
        cancelActiveMenu()
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case let .action(title, symbol, block):
                let handler = Handler(block)
                let item = NSMenuItem(title: title, action: #selector(Handler.fire), keyEquivalent: "")
                item.target = handler
                item.representedObject = handler // retain the handler for the menu's lifetime
                if let symbol {
                    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                }
                menu.addItem(item)
            case let .checkedAction(title, isSelected, block):
                let handler = Handler(block)
                let item = NSMenuItem(title: title, action: #selector(Handler.fire), keyEquivalent: "")
                item.target = handler
                item.representedObject = handler
                item.state = isSelected ? .on : .off
                menu.addItem(item)
            case let .info(title, symbol):
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.isEnabled = false
                if let symbol {
                    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                }
                menu.addItem(item)
            }
        }
        let location = NSEvent.mouseLocation
        activeMenu = menu
        DispatchQueue.main.async {
            guard activeMenu === menu else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: location.x - 8, y: location.y - 6), in: nil)
            if activeMenu === menu { activeMenu = nil }
        }
    }
}

// MARK: - SwiftUI View

struct WeChatCompanionDockView: View {
    @ObservedObject var model: WeChatCompanionDockViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDraggingPill = false
    @State private var suppressNextOrbTap = false

    private static let pillHeight: CGFloat = DockLayoutGeometry.pillHeight
    /// High-contrast emerald (~5.2:1 WCAG AA contrast with white text across Light & Dark Mode).
    private static let accent = Color(red: 0.05, green: 0.49, blue: 0.28)

    private var hairlineBorderColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.11)
    }

    var body: some View {
        Group {
            if model.isCollapsed {
                collapsedOrb
            } else {
                expandedPill
            }
        }
        .fixedSize()
    }

    // MARK: Collapsed

    private var collapsedOrb: some View {
        Button {
            if suppressNextOrbTap {
                suppressNextOrbTap = false
                return
            }
            DockMenu.cancelActiveMenu()
            model.isCollapsed = false
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.84))
                    .frame(width: Self.pillHeight, height: Self.pillHeight)
                if model.hasBasketItems {
                    Circle()
                        .fill(Self.accent)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(.white.opacity(0.88), lineWidth: 1))
                        .offset(x: -7, y: 7)
                }
            }
            .frame(width: Self.pillHeight, height: Self.pillHeight)
            .background(Circle().fill(.ultraThinMaterial))
            .overlay(Circle().strokeBorder(hairlineBorderColor, lineWidth: 0.75))
            .contentShape(Circle())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .fixedSize()
        .simultaneousGesture(orbDragGesture)
        .help(collapsedTooltip)
        .accessibilityLabel("展开 WeChat for Agent 贴窗条")
    }

    private var collapsedTooltip: String {
        DockBasketCopy.collapsedTooltip(
            messageCount: model.basketMessageCount,
            totalAttachments: model.basketAttachmentCount,
            imageCount: model.basketImageCount,
            fileCount: model.basketFileCount
        )
    }

    // MARK: Expanded

    private var expandedPill: some View {
        HStack(spacing: 7) {
            dragHandle
            if model.isGrabbing {
                emptyContent
            } else if model.hasBasketItems {
                basketContent
            } else {
                emptyContent
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .frame(height: Self.pillHeight)
        .fixedSize(horizontal: true, vertical: false)
        .background(Capsule(style: .continuous).fill(.ultraThinMaterial))
        .overlay(Capsule(style: .continuous).strokeBorder(hairlineBorderColor, lineWidth: 0.75))
        .clipShape(Capsule(style: .continuous))
    }

    private var dragHandle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 9, weight: .semibold))
            .rotationEffect(.degrees(90))
            .foregroundStyle(.secondary.opacity(0.65))
            .frame(width: 12, height: Self.pillHeight)
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.onResetOffset?() })
            .help("拖动调整位置 · 双击复位")
            .accessibilityLabel("拖动调整贴窗条位置")
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { _ in
                if !isDraggingPill {
                    isDraggingPill = true
                    model.onDragBegan?()
                }
                model.onDragChanged?()
            }
            .onEnded { _ in
                isDraggingPill = false
                model.onDragEnded?()
            }
    }

    /// Dragging the collapsed circular orb repositions it WITHOUT popping it open on mouse-up.
    private var orbDragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if hypot(value.translation.width, value.translation.height) >= 4 {
                    suppressNextOrbTap = true
                }
                if !isDraggingPill {
                    isDraggingPill = true
                    model.onDragBegan?()
                }
                model.onDragChanged?()
            }
            .onEnded { _ in
                isDraggingPill = false
                model.onDragEnded?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    suppressNextOrbTap = false
                }
            }
    }

    // MARK: Basket State

    private var basketContent: some View {
        HStack(spacing: 7) {
            HStack(spacing: 5) {
                PulsingDot(color: Self.accent)
                Text(basketLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .help(model.basketTitle.isEmpty ? basketLabel : "\(model.basketTitle) · \(basketLabel)")

            Button {
                model.onCopyBasket?()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.doc")
                    Text(DockCopyStrings.copyToAgentButtonTitle)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(DockPrimaryButtonStyle(tint: Self.accent))
            .help("复制篮子内容到剪贴板（不切换窗口）")

            HStack(spacing: 2) {
                DockIconButton(symbol: "trash", help: DockCopyStrings.clearBasketHelp, destructive: true) {
                    model.onClearBasket?()
                }

                DockIconButton(symbol: "ellipsis", help: DockCopyStrings.moreMenuHelp) {
                    popBasketMoreMenu()
                }

                DockIconButton(symbol: "chevron.right", help: DockCopyStrings.collapseDockHelp) {
                    model.isCollapsed = true
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var basketLabel: String {
        DockBasketCopy.pillLabel(
            messageCount: model.basketMessageCount,
            totalAttachments: model.basketAttachmentCount,
            imageCount: model.basketImageCount,
            fileCount: model.basketFileCount
        )
    }

    private func popBasketMoreMenu() {
        let items = DockBasketMenuPolicy.moreMenuItems(
            scopeShortLabel: model.selectedScope.shortLabel,
            permissionStatus: permissionStatus
        )
        var entries: [DockMenu.Entry] = []
        var insertedFeedback = false
        for item in items {
            if case let .action(_, _, action) = item, action == .collapseDock, !insertedFeedback {
                entries.append(contentsOf: [
                    .action("反馈问题（打开 GitHub）…", "exclamationmark.bubble", { model.onOpenFeedbackIssue?() }),
                    .action("复制脱敏诊断信息", "doc.on.clipboard", { model.onCopyDiagnostics?() }),
                    .separator,
                ])
                insertedFeedback = true
            }
            switch item {
            case .separator:
                entries.append(.separator)
            case let .info(title, symbol):
                entries.append(.info(title, symbol))
            case let .action(title, symbol, action):
                entries.append(.action(title, symbol) {
                    switch action {
                    case .grabCurrentChat:
                        model.onGrabCurrentChat?()
                    case .copyBasketAsFileRef:
                        model.onCopyBasketAsFileRef?()
                    case .openQuickPicker:
                        model.onOpenQuickPicker?()
                    case .openBasketInCodex:
                        model.onOpenBasketInCodex?()
                    case let .permission(permissionAction):
                        executePermissionAction(permissionAction)
                    case .clearBasket:
                        model.onClearBasket?()
                    case .collapseDock:
                        model.isCollapsed = true
                    case .disableDock:
                        disableDock()
                    }
                })
            }
        }
        if !insertedFeedback {
            entries.append(contentsOf: [
                .separator,
                .action("反馈问题（打开 GitHub）…", "exclamationmark.bubble", { model.onOpenFeedbackIssue?() }),
                .action("复制脱敏诊断信息", "doc.on.clipboard", { model.onCopyDiagnostics?() }),
            ])
        }
        DockMenu.popUp(entries)
    }

    // MARK: Empty State

    private var permissionStatus: PermissionStatus {
        PermissionStatus(
            hasScreenRecording: model.hasScreenRecordingPermission,
            hasAccessibility: model.hasAccessibilityPermission
        )
    }

    private var emptyContent: some View {
        HStack(spacing: 7) {
            if DockPermissionPolicy.shouldShowWarningTriangle(for: permissionStatus) {
                DockWarningPermissionButton(help: permissionWarningHelp) {
                    handlePermissionWarningClick()
                }
            }

            if !model.isCompactWidth, let short = shortChatTitle {
                Text(short)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(model.currentChatTitle)
            } else if !model.isCompactWidth, DockPermissionPolicy.shouldShowIdleChatIcon(
                for: permissionStatus,
                hasShortChatTitle: false
            ) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 16)
            }

            // Split primary pill: left copies current conversation (auto-scrolling up if needed); right picks scope.
            HStack(spacing: 0) {
                Button {
                    guard !model.isGrabbing else { return }
                    model.onGrabCurrentChat?()
                } label: {
                    HStack(spacing: 5) {
                        if model.isGrabbing {
                            DockGrabbingSpinner()
                            Text(model.grabProgressLabel.isEmpty ? "抓取中…" : model.grabProgressLabel)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        } else {
                            Image(systemName: "doc.on.doc")
                            Text(DockCopyStrings.grabCurrentChatButtonTitle)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, 11)
                    .padding(.trailing, 9)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!model.isGrabbing)
                .help(grabHelp)

                Rectangle()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 1, height: 14)

                if model.isGrabbing {
                    Button {
                        model.onCancelGrab?()
                    } label: {
                        Text("停")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("立即停止滚屏，并复制已抓取到的消息")
                } else {
                    Button {
                        popScopeMenu()
                    } label: {
                        HStack(spacing: 3) {
                            Text(model.scopeShortLabel)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .opacity(0.9)
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, 7)
                        .padding(.trailing, 10)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("选择复制范围（30 条 / 50 条 / 100 条 / 今日 / 近 7 天 / 全部）")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .background(
                Capsule(style: .continuous)
                    .fill(Self.accent.opacity(model.isGrabbing ? 0.88 : 1.0))
            )
            .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.20), lineWidth: 0.5))
            .clipShape(Capsule(style: .continuous))

            HStack(spacing: 2) {
                DockIconButton(symbol: "magnifyingglass", help: "速选会话 (⌥⇧W)") {
                    model.onOpenQuickPicker?()
                }

                DockIconButton(symbol: "ellipsis", help: DockCopyStrings.moreMenuHelp) {
                    popEmptyMoreMenu()
                }

                DockIconButton(
                    symbol: "chevron.right",
                    help: model.isGrabbing ? "抓取中，请先点击「停」" : DockCopyStrings.collapseDockHelp
                ) {
                    guard !model.isGrabbing else { return }
                    DockMenu.cancelActiveMenu()
                    model.isCollapsed = true
                }
                .disabled(model.isGrabbing)
                .opacity(model.isGrabbing ? 0.38 : 1.0)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func popEmptyMoreMenu() {
        var items: [DockMenu.Entry] = []
        if model.isGrabbing {
            items.append(.action("立即停止抓取并复制已抓消息", "stop.circle", { model.onCancelGrab?() }))
            items.append(.info("正在抓取当前会话，暂不可切换 @路径或折叠", "hourglass"))
        } else {
            items.append(.action("复制当前会话 @路径", "at", { model.onGrabCurrentChatAsFileRef?() }))
        }
        items.append(.action("打开主面板", "menubar.rectangle", { model.onOpenMainPopover?() }))
        let permissionEntries = mapPermissionMenuItems(
            DockPermissionPolicy.moreMenuPermissionItems(for: permissionStatus)
        )
        if !permissionEntries.isEmpty {
            items.append(.separator)
            items.append(contentsOf: permissionEntries)
        }
        if !model.isGrabbing {
            items.append(contentsOf: [
                .separator,
                .action("反馈问题（打开 GitHub）…", "exclamationmark.bubble", { model.onOpenFeedbackIssue?() }),
                .action("复制脱敏诊断信息", "doc.on.clipboard", { model.onCopyDiagnostics?() }),
                .separator,
                .action("折叠胶囊", "chevron.right.circle", { model.isCollapsed = true }),
                .action("关闭贴窗条", "xmark.circle", { disableDock() }),
            ])
        }
        DockMenu.popUp(items)
    }

    private var permissionWarningHelp: String {
        DockPermissionPolicy.warningTooltip(for: permissionStatus)
    }

    private func handlePermissionWarningClick() {
        model.onOpenPermissionGuide?(.screenCapture)
    }

    private func executePermissionAction(_ action: PermissionMenuAction) {
        switch action {
        case .openPermissionGuide:
            model.onOpenPermissionGuide?(DockPermissionPolicy.defaultGuidePane(for: permissionStatus))
        case .openScreenRecordingSettings:
            model.onRequestScreenRecordingPermission?()
        case .openAccessibilitySettings:
            model.onRequestAccessibilityPermission?()
        case .relaunchApp:
            model.onRelaunchApp?()
        case .revealAppInFinder:
            model.onRevealAppInFinder?()
        }
    }

    private func mapPermissionMenuItems(_ items: [PermissionMenuItem]) -> [DockMenu.Entry] {
        items.map { item in
            switch item {
            case .separator:
                return .separator
            case let .info(title, symbol):
                return .info(title, symbol)
            case let .action(title, symbol, action):
                return .action(title, symbol) {
                    executePermissionAction(action)
                }
            }
        }
    }

    private func popScopeMenu() {
        let entries: [DockMenu.Entry] = CopyMessageScope.allCases.map { scope in
            .checkedAction(scope.displayLabel, scope == model.selectedScope) {
                model.selectedScope = scope
                model.scopeShortLabel = scope.shortLabel
                model.onSelectScope?(scope)
            }
        }
        DockMenu.popUp(entries)
    }

    private var shortChatTitle: String? {
        let title = model.currentChatTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return title.count > 8 ? String(title.prefix(7)) + "…" : title
    }

    private var grabHelp: String {
        var parts: [String] = []
        if !model.currentChatTitle.isEmpty {
            parts.append("「\(model.currentChatTitle)」")
        }
        parts.append("复制当前会话（\(model.selectedScope.displayLabel)）到剪贴板，不切换窗口 · ⌥⇧C")
        if !model.hasScreenRecordingPermission {
            parts.append("点击左侧橙色图标可打开拖入权限引导")
        }
        return parts.joined(separator: " ")
    }

    private func disableDock() {
        DockMenu.cancelActiveMenu()
        model.isEnabled = false
        model.onDisableDock?()
    }
}

// MARK: - Pieces

private struct DockGrabbingSpinner: View {
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.30), lineWidth: 1.6)
            Circle()
                .trim(from: 0.08, to: 0.78)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .rotationEffect(.degrees(spinning ? 360 : 0))
        }
        .frame(width: 11, height: 11)
        .onAppear {
            withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                spinning = true
            }
        }
        .onDisappear { spinning = false }
    }
}

private struct PulsingDot: View {
    let color: Color
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.35))
                .frame(width: 12, height: 12)
                .scaleEffect(pulse ? 1.0 : 0.5)
                .opacity(pulse ? 0 : 0.9)
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
        }
        .frame(width: 12, height: 12)
        .onAppear {
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
        .onDisappear { pulse = false }
    }
}

private struct DockPrimaryButtonStyle: ButtonStyle {
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(isEnabled ? (configuration.isPressed ? 0.80 : 1.0) : 0.70))
            )
            .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.20), lineWidth: 0.5))
            .clipShape(Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
            .fixedSize(horizontal: true, vertical: false)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

private struct DockIconButton: View {
    let symbol: String
    let help: String
    var destructive: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(foregroundColor)
                .frame(width: 24, height: 24)
                .background(Circle().fill(hoverBackground))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }

    private var foregroundColor: Color {
        if destructive && hovering {
            return .red
        }
        return hovering ? .primary : .secondary
    }

    private var hoverBackground: Color {
        guard hovering else { return .clear }
        return destructive ? Color.red.opacity(0.14) : Color.primary.opacity(0.10)
    }
}

private struct DockWarningPermissionButton: View {
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.orange)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.orange.opacity(hovering ? 0.22 : 0.10)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
