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
    @Published var basketTitle: String = ""
    @Published var currentChatTitle: String = ""
    @Published var selectedScope: CopyMessageScope = .last30
    @Published var scopeShortLabel: String = "30 条"
    @Published var hasScreenRecordingPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var unifiedChatCount: Int = 0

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
    /// Called after the user picks "关闭贴窗条"; the dock has already set `isEnabled = false` and hidden itself.
    var onDisableDock: (() -> Void)?

    // Internal drag plumbing (wired by `WeChatCompanionDockController`).
    var onDragBegan: (() -> Void)?
    var onDragChanged: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var onResetOffset: (() -> Void)?

    var hasBasketItems: Bool { basketMessageCount > 0 || basketAttachmentCount > 0 }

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
/// and reports intrinsic size changes so the controller can resize the panel to hug the pill.
private final class DockHostingView<Content: View>: NSHostingView<Content> {
    var onIntrinsicSizeChange: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onIntrinsicSizeChange?()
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
    private static let trackingInterval: TimeInterval = 0.35
    /// Gap kept from WeChat's right edge so the pill sits left of the chat header's "···" button.
    private static let rightInset: CGFloat = 64
    private static let topInset: CGFloat = 14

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
    private var offset: CGVector
    private var dragStartMouse: NSPoint?
    private var dragStartOffset: CGVector = .zero
    private var pendingResize = false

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

    private func hideAndStopTracking() {
        stopTracking()
        lastWeChatFrame = nil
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

    private func trackTick() {
        guard isStarted, viewModel.isEnabled, weChatIsFrontmost else {
            hideAndStopTracking()
            return
        }
        pollPermissions(forceNotify: false)
        guard let win = CaptureBoundary.findWeChatChatWindow(requireFrontmost: true) else {
            // Minimized / hidden / only non-chat WeChat windows on screen.
            lastWeChatFrame = nil
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        refreshTitle(windowTitle: win.title)

        if win.frame != lastWeChatFrame || !panel.isVisible {
            lastWeChatFrame = win.frame
            applyLayout(weChatFrame: win.frame)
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
            guard let self else { return }
            self.pendingResize = false
            guard self.panel.isVisible, let frame = self.lastWeChatFrame else { return }
            self.applyLayout(weChatFrame: frame)
        }
    }

    private func pillSize() -> NSSize {
        hostingView.layoutSubtreeIfNeeded()
        var size = hostingView.intrinsicContentSize
        if size.width <= 0 || size.width == NSView.noIntrinsicMetric
            || size.height <= 0 || size.height == NSView.noIntrinsicMetric {
            size = hostingView.fittingSize
        }
        return NSSize(width: ceil(max(size.width, 36)), height: ceil(max(size.height, 36)))
    }

    /// Converts WeChat's CoreGraphics (top-left origin) window rect into AppKit (bottom-left origin)
    /// screen coordinates and docks the pill at its top-right, clamped inside the screen's visible frame
    /// and kept clear of WeChat's traffic-light buttons.
    private func applyLayout(weChatFrame cgRect: CGRect) {
        guard let primary = NSScreen.screens.first else { return }
        let primaryHeight = primary.frame.height
        let win = NSRect(
            x: cgRect.minX,
            y: primaryHeight - cgRect.maxY,
            width: cgRect.width,
            height: cgRect.height
        )
        let center = NSPoint(x: win.midX, y: win.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? NSScreen.screens.max(by: { $0.frame.intersection(win).area < $1.frame.intersection(win).area })
            ?? primary
        let visible = screen.visibleFrame

        let size = pillSize()
        var x = win.maxX - Self.rightInset - size.width + offset.dx
        var y = win.maxY - Self.topInset - size.height + offset.dy

        // Keep clear of the traffic lights (top-left ~84×34pt of WeChat's window).
        let trafficLights = NSRect(x: win.minX, y: win.maxY - 34, width: 84, height: 34)
        if NSRect(x: x, y: y, width: size.width, height: size.height).intersects(trafficLights) {
            x = trafficLights.maxX + 6
        }

        // Never clip off-screen.
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)
        y = min(max(y, visible.minY + 4), visible.maxY - size.height - 4)

        let target = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        if panel.frame != target {
            panel.setFrame(target, display: true, animate: false)
            panel.invalidateShadow()
        }
    }

    // MARK: Drag Offset

    private func beginDrag() {
        dragStartMouse = NSEvent.mouseLocation
        dragStartOffset = offset
    }

    private func updateDrag() {
        guard let start = dragStartMouse, let frame = lastWeChatFrame else { return }
        let now = NSEvent.mouseLocation
        offset = CGVector(dx: dragStartOffset.dx + (now.x - start.x), dy: dragStartOffset.dy + (now.y - start.y))
        applyLayout(weChatFrame: frame)
    }

    private func endDrag() {
        guard dragStartMouse != nil else { return }
        dragStartMouse = nil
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
        DispatchQueue.main.async {
            menu.popUp(positioning: nil, at: NSPoint(x: location.x - 8, y: location.y - 6), in: nil)
        }
    }
}

// MARK: - SwiftUI View

struct WeChatCompanionDockView: View {
    @ObservedObject var model: WeChatCompanionDockViewModel

    private static let pillHeight: CGFloat = 36
    private static let accent = Color(red: 0.11, green: 0.70, blue: 0.36)

    var body: some View {
        Group {
            if model.isCollapsed {
                collapsedButton
            } else {
                expandedPill
            }
        }
        .fixedSize()
        .animation(.spring(response: 0.26, dampingFraction: 0.88), value: model.isCollapsed)
        .animation(.easeOut(duration: 0.16), value: model.hasBasketItems)
        .animation(.easeOut(duration: 0.16), value: model.isGrabbing)
    }

    // MARK: Collapsed

    private var collapsedButton: some View {
        Button {
            model.isCollapsed = false
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.8))
                    .frame(width: Self.pillHeight, height: Self.pillHeight)
                if model.hasBasketItems {
                    Circle()
                        .fill(Self.accent)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1))
                        .offset(x: -7, y: 7)
                }
            }
            .frame(width: Self.pillHeight, height: Self.pillHeight)
            .background(Circle().fill(.ultraThinMaterial))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(dragGesture)
        .help(model.hasBasketItems ? "已捕 \(model.basketMessageCount) 条 · 点击展开" : "展开贴窗条")
        .accessibilityLabel("展开 WeChat for Agent 贴窗条")
    }

    // MARK: Expanded

    private var expandedPill: some View {
        HStack(spacing: 6) {
            dragHandle
            if model.hasBasketItems {
                basketContent
            } else {
                emptyContent
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 5)
        .frame(height: Self.pillHeight)
        .background(Capsule(style: .continuous).fill(.ultraThinMaterial))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .clipShape(Capsule(style: .continuous))
    }

    private var dragHandle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 9, weight: .semibold))
            .rotationEffect(.degrees(90))
            .foregroundStyle(.secondary.opacity(0.7))
            .frame(width: 14, height: Self.pillHeight)
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.onResetOffset?() })
            .help("拖动调整位置 · 双击复位")
            .accessibilityLabel("拖动调整贴窗条位置")
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { _ in
                // First change event starts the drag; positions come from NSEvent.mouseLocation
                // so moving the panel never feeds back into the gesture's coordinate space.
                if !DragState.active {
                    DragState.active = true
                    model.onDragBegan?()
                }
                model.onDragChanged?()
            }
            .onEnded { _ in
                DragState.active = false
                model.onDragEnded?()
            }
    }

    // MARK: Basket State

    private var basketContent: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                PulsingDot(color: Self.accent)
                Text(basketLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .help(model.basketTitle.isEmpty ? basketLabel : "\(model.basketTitle) · \(basketLabel)")

            Button {
                model.onCopyBasket?()
            } label: {
                Label("复制给 Codex", systemImage: "doc.on.doc")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(DockPrimaryButtonStyle(tint: Self.accent))
            .help("复制篮子内容到剪贴板（不切换窗口）")

            DockIconButton(symbol: "ellipsis", help: "更多") {
                DockMenu.popUp([
                    .action("复制 @文件路径", "at", { model.onCopyBasketAsFileRef?() }),
                    .action("在 Codex 中打开 (codex://)", "arrow.up.forward.app", { model.onOpenBasketInCodex?() }),
                    .action("打开速选 (⌥⇧W)", "magnifyingglass", { model.onOpenQuickPicker?() }),
                    .separator,
                    .action("清空篮子", "trash", { model.onClearBasket?() }),
                    .action("折叠胶囊", "chevron.right.circle", { model.isCollapsed = true }),
                    .action("关闭贴窗条", "xmark.circle", { disableDock() }),
                ])
            }

            DockIconButton(symbol: "xmark", help: "清空篮子") {
                model.onClearBasket?()
            }
        }
    }

    private var basketLabel: String {
        var text = "已捕 \(model.basketMessageCount)条"
        if model.basketAttachmentCount > 0 {
            text += " +图\(model.basketAttachmentCount)"
        }
        return text
    }

    // MARK: Empty State

    private var permissionStatus: PermissionStatus {
        PermissionStatus(
            hasScreenRecording: model.hasScreenRecordingPermission,
            hasAccessibility: model.hasAccessibilityPermission
        )
    }

    private var emptyContent: some View {
        HStack(spacing: 6) {
            if DockPermissionPolicy.shouldShowWarningTriangle(for: permissionStatus) {
                DockWarningPermissionButton(help: permissionWarningHelp) {
                    handlePermissionWarningClick()
                }
            }

            if let short = shortChatTitle {
                Text(short)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(model.currentChatTitle)
            } else if DockPermissionPolicy.shouldShowIdleChatIcon(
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
                    model.onGrabCurrentChat?()
                } label: {
                    HStack(spacing: 5) {
                        if model.isGrabbing {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.6)
                                .frame(width: 12, height: 12)
                                .tint(.white)
                            Text(model.grabProgressLabel.isEmpty ? "抓取中…" : model.grabProgressLabel)
                                .monospacedDigit()
                        } else {
                            Image(systemName: "doc.on.doc")
                            Text("复制当前会话")
                        }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isGrabbing)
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
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .opacity(0.9)
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                        .padding(.leading, 7)
                        .padding(.trailing, 9)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("选择复制范围（30 条 / 50 条 / 100 条 / 今日 / 近 7 天 / 全部）")
                }
            }
            .background(
                Capsule(style: .continuous)
                    .fill(Self.accent.opacity(model.isGrabbing ? 0.88 : 1.0))
            )
            .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .clipShape(Capsule(style: .continuous))

            DockIconButton(symbol: "magnifyingglass", help: "速选会话 (⌥⇧W)") {
                model.onOpenQuickPicker?()
            }

            DockIconButton(symbol: "ellipsis", help: "更多") {
                var items: [DockMenu.Entry] = [
                    .action("复制当前会话 @路径", "at", { model.onGrabCurrentChatAsFileRef?() }),
                    .action("打开主面板", "menubar.rectangle", { model.onOpenMainPopover?() }),
                ]
                let permissionEntries = mapPermissionMenuItems(
                    DockPermissionPolicy.moreMenuPermissionItems(for: permissionStatus)
                )
                if !permissionEntries.isEmpty {
                    items.append(.separator)
                    items.append(contentsOf: permissionEntries)
                }
                items.append(contentsOf: [
                    .separator,
                    .action("折叠胶囊", "chevron.right.circle", { model.isCollapsed = true }),
                    .action("关闭贴窗条", "xmark.circle", { disableDock() }),
                ])
                DockMenu.popUp(items)
            }

            DockIconButton(symbol: "chevron.right", help: "折叠") {
                model.isCollapsed = true
            }
        }
    }

    private var permissionWarningHelp: String {
        DockPermissionPolicy.warningTooltip(for: permissionStatus)
    }

    private func handlePermissionWarningClick() {
        let entries = mapPermissionMenuItems(
            DockPermissionPolicy.warningMenuItems(for: permissionStatus)
        )
        DockMenu.popUp(entries)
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
                    switch action {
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
            parts.append("点击左侧橙色告警图标可开启「屏幕录制」权限")
        }
        return parts.joined(separator: " ")
    }

    private func disableDock() {
        model.isEnabled = false
        model.onDisableDock?()
    }
}

/// Tracks whether a drag is in progress across gesture callbacks (only one pill exists).
@MainActor
private enum DragState {
    static var active = false
}

// MARK: - Pieces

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
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1.0) : 0.7))
            )
            .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .contentShape(Capsule(style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

private struct DockIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.10 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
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
