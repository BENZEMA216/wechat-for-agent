import AppKit
import Combine
import CoreGraphics
import SwiftUI
import WeChatCaptureEngine

// MARK: - View Model

@MainActor
final class PermissionGuideModel: ObservableObject {
    @Published var selectedPane: SystemSettingsPrivacyPane = .screenCapture
    @Published var hasScreenRecording: Bool = false
    @Published var hasAccessibility: Bool = false
    @Published var arrowDirection: PermissionGuideArrowDirection = .left
    @Published var hasSettingsWindowTarget: Bool = true
    @Published var isDragging: Bool = false
    @Published var droppedPanes: Set<SystemSettingsPrivacyPane> = []
    @Published var showUpgradeTip: Bool = false
    @Published var isResettingPermission: Bool = false
    @Published var resetFeedbackMessage: String? = nil
    @Published var resetFeedbackIsError: Bool = false
    @Published var diagnosticWarningMessage: String? = nil
    @Published var draggableAppURL: URL? = nil
    @Published var appDisplayName: String = "WeChat for Agent.app"

    /// Optional image override used exclusively for visual previews/verification snapshots.
    /// Production code leaves this `nil` so `DraggableAppIconView` always uses the live `.app` bundle icon.
    var previewIconOverride: NSImage? = nil

    var onSelectPane: ((SystemSettingsPrivacyPane) -> Void)?
    var onOpenSystemSettings: ((SystemSettingsPrivacyPane) -> Void)?
    var onRevealInFinder: (() -> Void)?
    var onRelaunchApp: (() -> Void)?
    var onResetPermission: ((SystemSettingsPrivacyPane) -> Void)?
    var onOpenFeedbackIssue: (() -> Void)?
    var onClose: (() -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?
    var onDragCompleted: ((Bool) -> Void)?

    var isAppBundle: Bool {
        draggableAppURL != nil
    }

    var isCurrentPermissionGranted: Bool {
        switch selectedPane {
        case .screenCapture: return hasScreenRecording
        case .accessibility: return hasAccessibility
        }
    }

    var hasDroppedInCurrentPane: Bool {
        droppedPanes.contains(selectedPane)
    }

    var otherPane: SystemSettingsPrivacyPane {
        selectedPane == .screenCapture ? .accessibility : .screenCapture
    }

    var isOtherPermissionGranted: Bool {
        switch otherPane {
        case .screenCapture: return hasScreenRecording
        case .accessibility: return hasAccessibility
        }
    }

    var allPermissionsGranted: Bool {
        hasScreenRecording && hasAccessibility
    }

    init() {}

    func syncPermissions(_ status: PermissionStatus) {
        if hasScreenRecording != status.hasScreenRecording {
            if hasScreenRecording && !status.hasScreenRecording {
                droppedPanes.remove(.screenCapture)
            }
            hasScreenRecording = status.hasScreenRecording
        }
        if hasAccessibility != status.hasAccessibility {
            if hasAccessibility && !status.hasAccessibility {
                droppedPanes.remove(.accessibility)
            }
            hasAccessibility = status.hasAccessibility
        }
    }

    func markDragBegan() {
        isDragging = true
        resetFeedbackMessage = nil
        resetFeedbackIsError = false
        onDragStateChanged?(true)
    }

    func markDragEnded(dropped: Bool) {
        isDragging = false
        if dropped {
            droppedPanes.insert(selectedPane)
        }
        onDragStateChanged?(false)
        onDragCompleted?(dropped)
    }
}

// MARK: - Real AppKit Finder-Grade Drag Source

/// AppKit-backed draggable `.app` icon that writes `NSURL` directly onto the dragging pasteboard
/// (synthesizing both `public.file-url` and legacy `NSFilenamesPboardType`), 100% identical to
/// dragging an application from Finder into macOS System Settings Privacy tables.
struct DraggableAppIconView: NSViewRepresentable {
    let appURL: URL?
    let iconSize: CGFloat
    let isEnabled: Bool
    let previewIconOverride: NSImage?
    let onDragBegan: () -> Void
    let onDragEnded: (Bool) -> Void

    func makeNSView(context: Context) -> DraggableAppIconNSView {
        let view = DraggableAppIconNSView()
        view.configure(
            appURL: appURL,
            iconSize: iconSize,
            isEnabled: isEnabled,
            previewIconOverride: previewIconOverride,
            onDragBegan: onDragBegan,
            onDragEnded: onDragEnded
        )
        return view
    }

    func updateNSView(_ nsView: DraggableAppIconNSView, context: Context) {
        nsView.configure(
            appURL: appURL,
            iconSize: iconSize,
            isEnabled: isEnabled,
            previewIconOverride: previewIconOverride,
            onDragBegan: onDragBegan,
            onDragEnded: onDragEnded
        )
    }
}

final class DraggableAppIconNSView: NSView, NSDraggingSource {
    private static let dragThresholdPoints: CGFloat = 3.0

    private var appURL: URL?
    private var iconSize: CGFloat = 64
    private var isDragEnabled: Bool = false
    private var previewIconOverride: NSImage?
    private var cachedIcon: NSImage?
    private var cachedIconKey: String = ""
    private var onDragBegan: (() -> Void)?
    private var onDragEnded: ((Bool) -> Void)?

    private var isHovering = false
    private var isDragging = false
    private var hasStartedDrag = false
    private var mouseDownLocation: NSPoint?
    private var trackingAreaRef: NSTrackingArea?

    /// Critical: prevents dragging the app icon from moving the floating `PermissionGuidePanel`.
    override var mouseDownCanMoveWindow: Bool { false }

    /// Allows single-motion drag directly from the non-activating panel while System Settings stays frontmost.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: iconSize + 12, height: iconSize + 12)
    }

    func configure(
        appURL: URL?,
        iconSize: CGFloat,
        isEnabled: Bool,
        previewIconOverride: NSImage?,
        onDragBegan: @escaping () -> Void,
        onDragEnded: @escaping (Bool) -> Void
    ) {
        let effectiveEnabled = isEnabled && appURL != nil
        let needsRedraw = self.appURL != appURL
            || self.iconSize != iconSize
            || self.isDragEnabled != effectiveEnabled
            || self.previewIconOverride !== previewIconOverride

        self.appURL = appURL
        self.iconSize = iconSize
        self.isDragEnabled = effectiveEnabled
        self.previewIconOverride = previewIconOverride
        self.onDragBegan = onDragBegan
        self.onDragEnded = onDragEnded

        let key = previewIconOverride != nil ? "override" : (appURL?.path ?? "fallback")
        if cachedIcon == nil || cachedIconKey != key || needsRedraw {
            cachedIconKey = key
            cachedIcon = resolvedDisplayIcon()
            needsDisplay = true
            invalidateIntrinsicContentSize()
            window?.invalidateCursorRects(for: self)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        discardCursorRects()
        guard isDragEnabled else { return }
        addCursorRect(bounds, cursor: isDragging ? .closedHand : .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovering = true
        if isDragEnabled && !isDragging {
            NSCursor.openHand.set()
        }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovering = false
        if !isDragging {
            NSCursor.arrow.set()
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isDragEnabled, appURL != nil else {
            super.mouseDown(with: event)
            return
        }
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        hasStartedDrag = false
        NSCursor.closedHand.set()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragEnabled,
              let url = appURL,
              !hasStartedDrag,
              let start = mouseDownLocation else {
            return
        }
        let current = convert(event.locationInWindow, from: nil)
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance >= Self.dragThresholdPoints else { return }

        hasStartedDrag = true
        isDragging = true
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        NSCursor.closedHand.set()

        // NSURL conforms to NSPasteboardWriting and writes BOTH `public.file-url` and legacy
        // `NSFilenamesPboardType`, matching Finder `.app` drags into macOS System Settings.
        let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
        let dragSize = NSSize(width: iconSize, height: iconSize)
        let dragImage = dragPreviewImage(for: url, size: dragSize)
        let centeredOrigin = NSPoint(
            x: current.x - dragSize.width / 2,
            y: current.y - dragSize.height / 2
        )
        draggingItem.setDraggingFrame(
            NSRect(origin: centeredOrigin, size: dragSize),
            contents: dragImage
        )

        onDragBegan?()
        let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        mouseDownLocation = nil
        hasStartedDrag = false
        if !isDragging {
            if isHovering && isDragEnabled {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let icon = cachedIcon ?? resolvedDisplayIcon() else { return }
        let drawSide = min(iconSize, min(bounds.width, bounds.height))
        let targetRect = NSRect(
            x: ((bounds.width - drawSide) / 2).rounded(),
            y: ((bounds.height - drawSide) / 2).rounded(),
            width: drawSide,
            height: drawSide
        )
        let alpha: CGFloat
        if !isDragEnabled && previewIconOverride == nil {
            alpha = 0.55
        } else if isDragging {
            alpha = 0.48
        } else {
            alpha = 1.0
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .high
        icon.draw(in: targetRect, from: .zero, operation: .sourceOver, fraction: alpha)
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: NSDraggingSource

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy, .generic, .link]
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        isDragging = false
        hasStartedDrag = false
        mouseDownLocation = nil

        // AppKit suppresses `mouseExited` during an active NSDraggingSession, so recompute
        // hover state from the live pointer coordinates before restoring the cursor.
        let pointerInScreen = NSEvent.mouseLocation
        if let win = window, win.isVisible {
            let windowPoint = win.convertPoint(fromScreen: pointerInScreen)
            let localPoint = convert(windowPoint, from: nil)
            let topWindowAtPointer = NSWindow.windowNumber(at: pointerInScreen, belowWindowWithWindowNumber: 0)
            isHovering = bounds.contains(localPoint) && topWindowAtPointer == win.windowNumber
        } else {
            isHovering = false
        }

        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        if isHovering && isDragEnabled {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
        let dropped = !operation.isEmpty
        onDragEnded?(dropped)
    }

    // MARK: Icon Loading

    private func resolvedDisplayIcon() -> NSImage? {
        if let override = previewIconOverride {
            return override
        }
        if let url = appURL {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            if let copy = icon.copy() as? NSImage {
                copy.size = NSSize(width: iconSize, height: iconSize)
                return copy
            }
            return icon
        }
        return Self.makeBrandedFallbackIcon(size: NSSize(width: iconSize, height: iconSize))
    }

    private func dragPreviewImage(for url: URL, size: NSSize) -> NSImage {
        if let override = previewIconOverride, let copy = override.copy() as? NSImage {
            copy.size = size
            return copy
        }
        let workspaceIcon = NSWorkspace.shared.icon(forFile: url.path)
        if let copy = workspaceIcon.copy() as? NSImage {
            copy.size = size
            return copy
        }
        return Self.makeBrandedFallbackIcon(size: size)
    }

    /// Clean macOS-style squircle fallback icon when running outside a `.app` bundle (e.g. `swift run`).
    static func makeBrandedFallbackIcon(size: NSSize) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            let insetRect = rect.insetBy(dx: rect.width * 0.06, dy: rect.height * 0.06)
            let radius = insetRect.width * 0.225
            let path = NSBezierPath(roundedRect: insetRect, xRadius: radius, yRadius: radius)

            let gradient = NSGradient(
                starting: NSColor(calibratedRed: 0.08, green: 0.72, blue: 0.44, alpha: 1.0),
                ending: NSColor(calibratedRed: 0.04, green: 0.48, blue: 0.32, alpha: 1.0)
            )
            gradient?.draw(in: path, angle: -55)

            NSColor.white.withAlphaComponent(0.22).setStroke()
            path.lineWidth = max(1, rect.width * 0.018)
            path.stroke()

            let symbolConfig = NSImage.SymbolConfiguration(
                pointSize: insetRect.width * 0.44,
                weight: .semibold
            )
            if let symbol = NSImage(
                systemSymbolName: "bubble.left.and.text.bubble.right.fill",
                accessibilityDescription: "WeChat for Agent"
            )?.withSymbolConfiguration(symbolConfig) {
                let tinted = NSImage(size: symbol.size, flipped: false) { sRect in
                    symbol.draw(in: sRect)
                    NSColor.white.set()
                    sRect.fill(using: .sourceAtop)
                    return true
                }
                let drawRect = NSRect(
                    x: insetRect.midX - symbol.size.width / 2,
                    y: insetRect.midY - symbol.size.height / 2,
                    width: symbol.size.width,
                    height: symbol.size.height
                )
                tinted.draw(in: drawRect)
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}

// MARK: - Floating Non-Activating Panel

/// Floating, non-activating guide panel that docks side-by-side next to macOS System Settings
/// so the user can drag `WeChat for Agent.app` directly into the Privacy table without ever
/// deactivating System Settings.
final class PermissionGuidePanel: NSPanel {
    static let panelWidth: CGFloat = 264

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onDidOrderOut: (() -> Void)?

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 240),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = .floating
        // `.canJoinAllSpaces` and `.moveToActiveSpace` are mutually exclusive in AppKit.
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

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        onDidOrderOut?()
    }
}

/// Hosting view accepting first-click interaction while leaving background window dragging intact
/// (the draggable app icon view itself sets `mouseDownCanMoveWindow = false`).
private final class PermissionGuideHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Controller (Side-by-Side Docking + 0.5s Live Permission Polling)

@MainActor
final class PermissionGuideController {
    let model = PermissionGuideModel()
    let panel: PermissionGuidePanel

    var onSelectPane: ((SystemSettingsPrivacyPane) -> Void)?
    var onOpenSystemSettings: ((SystemSettingsPrivacyPane) -> Void)?
    var onRevealInFinder: (() -> Void)?
    var onRelaunchApp: (() -> Void)?
    var onResetPermission: ((SystemSettingsPrivacyPane, @escaping @MainActor (Bool, String) -> Void) -> Void)?
    var onOpenFeedbackIssue: (() -> Void)?
    var onPollPermissions: (() -> PermissionStatus)?

    private static let pollInterval: TimeInterval = 0.5

    private final class GuideTeardown: @unchecked Sendable {
        var pollTimer: Timer?
        var moveObserver: NSObjectProtocol?
        var keyMonitor: Any?

        func stopTimer() {
            pollTimer?.invalidate()
            pollTimer = nil
        }

        func removeMoveObserver() {
            if let obs = moveObserver {
                NotificationCenter.default.removeObserver(obs)
                moveObserver = nil
            }
        }

        func removeKeyMonitor() {
            if let monitor = keyMonitor {
                keyMonitor = nil
                NSEvent.removeMonitor(monitor)
            }
        }

        func tearDown() {
            guard pollTimer != nil || moveObserver != nil || keyMonitor != nil else { return }
            if Thread.isMainThread {
                stopTimer()
                removeMoveObserver()
                removeKeyMonitor()
            } else {
                DispatchQueue.main.async { [self] in
                    stopTimer()
                    removeMoveObserver()
                    removeKeyMonitor()
                }
            }
        }
    }

    private let hostingView: PermissionGuideHostingView<PermissionGuideView>
    private let teardown = GuideTeardown()
    private var cancellables: Set<AnyCancellable> = []
    private var userManuallyMoved = false
    private var isProgrammaticMove = false
    private var lastDockedSettingsCGFrame: CGRect?
    private var pendingResize = false
    private var needsResizeAfterDrag = false
    private var resetGeneration: UInt64 = 0

    init() {
        let hosting = PermissionGuideHostingView(rootView: PermissionGuideView(model: model))
        hosting.frame = NSRect(x: 0, y: 0, width: PermissionGuidePanel.panelWidth, height: 240)
        self.hostingView = hosting
        self.panel = PermissionGuidePanel(contentView: hosting)

        panel.onDidOrderOut = { [weak self] in
            self?.stopLiveMonitors()
        }

        wireModelCallbacks()
    }

    deinit {
        teardown.tearDown()
    }

    // MARK: Public API

    func present(pane: SystemSettingsPrivacyPane, status: PermissionStatus) {
        resetGeneration &+= 1
        model.selectedPane = pane
        model.showUpgradeTip = false
        model.isResettingPermission = false
        model.resetFeedbackMessage = nil
        model.resetFeedbackIsError = false
        model.syncPermissions(status)

        let validatedURL = DraggableAppBundleValidator.validatedBundleURL(Bundle.main.bundleURL)
        model.draggableAppURL = validatedURL
        model.appDisplayName = validatedURL?.lastPathComponent ?? "WeChat for Agent.app"

        let diag = CaptureBoundary.inspectScreenCaptureDiagnostic()
        if diag.needsMoveToApplications {
            model.diagnosticWarningMessage = "当前正从安装包或临时隔离目录运行，请先拖入「应用程序」文件夹后重开。"
        } else if !diag.duplicateAppBundlePaths.isEmpty {
            model.diagnosticWarningMessage = "检测到多份 WeChat for Agent.app，请先删掉旧副本，再点下方「清理旧授权」。"
        } else {
            model.diagnosticWarningMessage = nil
        }

        if !panel.isVisible {
            userManuallyMoved = false
            lastDockedSettingsCGFrame = nil
            model.droppedPanes.removeAll()
        }

        repositionPanel(forceRealign: !userManuallyMoved)
        installMoveObserverIfNeeded()
        installKeyMonitorIfNeeded()
        startPollingIfNeeded()

        // Non-activating presentation: floats crisply above System Settings without deactivating it.
        panel.orderFrontRegardless()
    }

    func close() {
        resetGeneration &+= 1
        model.isResettingPermission = false
        stopLiveMonitors()
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    // MARK: Wiring & Monitors

    private func wireModelCallbacks() {
        model.onSelectPane = { [weak self] pane in
            guard let self else { return }
            self.resetGeneration &+= 1
            self.model.selectedPane = pane
            self.model.showUpgradeTip = false
            self.model.isResettingPermission = false
            self.model.resetFeedbackMessage = nil
            self.model.resetFeedbackIsError = false
            self.onSelectPane?(pane)
            self.scheduleResize()
        }
        model.onOpenSystemSettings = { [weak self] pane in
            self?.onOpenSystemSettings?(pane)
        }
        model.onRevealInFinder = { [weak self] in
            self?.onRevealInFinder?()
        }
        model.onRelaunchApp = { [weak self] in
            self?.onRelaunchApp?()
        }
        model.onResetPermission = { [weak self] pane in
            guard let self,
                  !self.model.isResettingPermission,
                  let resetHandler = self.onResetPermission else {
                return
            }
            self.resetGeneration &+= 1
            let generation = self.resetGeneration
            self.model.isResettingPermission = true
            self.model.resetFeedbackMessage = nil
            self.model.resetFeedbackIsError = false
            resetHandler(pane) { [weak self] ok, message in
                guard let self else { return }
                guard self.resetGeneration == generation,
                      self.panel.isVisible,
                      self.model.selectedPane == pane else {
                    return
                }
                if ok {
                    self.model.droppedPanes.remove(pane)
                }
                self.model.isResettingPermission = false
                if ok {
                    self.model.showUpgradeTip = false
                    self.onOpenSystemSettings?(pane)
                }
                self.model.resetFeedbackIsError = !ok
                self.model.resetFeedbackMessage = message
                self.scheduleResize()
            }
        }
        model.onOpenFeedbackIssue = { [weak self] in
            self?.onOpenFeedbackIssue?()
        }
        model.onClose = { [weak self] in
            self?.close()
        }
        model.onDragStateChanged = { [weak self] dragging in
            guard let self, !dragging, self.needsResizeAfterDrag else { return }
            self.needsResizeAfterDrag = false
            self.scheduleResize()
        }

        model.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleResize()
            }
            .store(in: &cancellables)
    }

    private func installMoveObserverIfNeeded() {
        guard teardown.moveObserver == nil else { return }
        teardown.moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isProgrammaticMove else { return }
                self.userManuallyMoved = true
            }
        }
    }

    private func installKeyMonitorIfNeeded() {
        guard teardown.keyMonitor == nil else { return }
        teardown.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible, event.window === self.panel else {
                return event
            }
            if event.keyCode == 53 { // Escape
                self.close()
                return nil
            }
            return event
        }
    }

    private func startPollingIfNeeded() {
        guard teardown.pollTimer == nil else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollTick() }
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        teardown.pollTimer = timer
    }

    private func stopLiveMonitors() {
        teardown.stopTimer()
        teardown.removeMoveObserver()
        teardown.removeKeyMonitor()
    }

    private func pollTick() {
        guard panel.isVisible else {
            stopLiveMonitors()
            return
        }
        // Never mutate SwiftUI hierarchy or move the panel while an NSDraggingSession is active.
        guard !model.isDragging else { return }
        if let updatedStatus = onPollPermissions?() {
            model.syncPermissions(updatedStatus)
        }
        if !userManuallyMoved {
            let currentCG = CaptureBoundary.findSystemSettingsWindowCGFrame()
            if currentCG != lastDockedSettingsCGFrame, currentCG != nil {
                repositionPanel(forceRealign: true)
            }
        }
    }

    // MARK: Layout & Side-by-Side Docking

    private func scheduleResize() {
        guard panel.isVisible else { return }
        if model.isDragging {
            needsResizeAfterDrag = true
            return
        }
        guard !pendingResize else { return }
        pendingResize = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingResize = false
            guard self.panel.isVisible else { return }
            if self.model.isDragging {
                self.needsResizeAfterDrag = true
                return
            }
            self.repositionPanel(forceRealign: !self.userManuallyMoved)
        }
    }

    private func measureContentSize() -> CGSize {
        let width = PermissionGuidePanel.panelWidth
        hostingView.frame = NSRect(x: 0, y: 0, width: width, height: hostingView.frame.height)
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let height = ceil(max(fitting.height.isFinite ? fitting.height : 240, 176))
        return CGSize(width: width, height: height)
    }

    private func repositionPanel(forceRealign: Bool) {
        guard !model.isDragging else {
            needsResizeAfterDrag = true
            return
        }
        let desiredSize = measureContentSize()

        if !forceRealign && panel.isVisible {
            // Preserve the user's manually dragged top-left origin while adapting height cleanly,
            // clamping strictly inside visible screen bounds and keeping arrow direction accurate.
            let oldFrame = panel.frame
            let screens = NSScreen.screens
            let primaryHeight = screens.first?.frame.height ?? 0
            let settingsCG = CaptureBoundary.findSystemSettingsWindowCGFrame()
            model.hasSettingsWindowTarget = (settingsCG != nil)
            if let settingsCG, primaryHeight > 0 {
                let settingsAppKit = DockLayoutGeometry.appKitWindowRect(
                    fromCoreGraphics: settingsCG,
                    primaryScreenHeight: primaryHeight
                )
                let nextDir: PermissionGuideArrowDirection = oldFrame.midX >= settingsAppKit.midX ? .left : .right
                if model.arrowDirection != nextDir {
                    model.arrowDirection = nextDir
                }
            }
            let screen = screens.first(where: { $0.frame.contains(NSPoint(x: oldFrame.midX, y: oldFrame.midY)) })
                ?? NSScreen.main
                ?? screens.first
            var newX = oldFrame.minX
            var newY = (oldFrame.maxY - desiredSize.height).rounded()
            if let visible = screen?.visibleFrame {
                let pad: CGFloat = 12
                newX = min(max(newX, visible.minX + pad), max(visible.minX + pad, visible.maxX - desiredSize.width - pad))
                newY = min(max(newY, visible.minY + pad), max(visible.minY + pad, visible.maxY - desiredSize.height - pad))
            }
            let updatedFrame = NSRect(x: newX.rounded(), y: newY.rounded(), width: desiredSize.width, height: desiredSize.height)
            applyPanelFrame(updatedFrame)
            return
        }

        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let primaryHeight = primary.frame.height

        let settingsCG = CaptureBoundary.findSystemSettingsWindowCGFrame()
        lastDockedSettingsCGFrame = settingsCG
        model.hasSettingsWindowTarget = (settingsCG != nil)

        let settingsAppKit: CGRect? = settingsCG.map {
            DockLayoutGeometry.appKitWindowRect(fromCoreGraphics: $0, primaryScreenHeight: primaryHeight)
        }

        let targetScreen: NSScreen
        if let settingsAppKit {
            let center = NSPoint(x: settingsAppKit.midX, y: settingsAppKit.midY)
            targetScreen = screens.first(where: { $0.frame.contains(center) })
                ?? screens.max(by: { $0.frame.intersection(settingsAppKit).guideArea < $1.frame.intersection(settingsAppKit).guideArea })
                ?? primary
        } else {
            let mouse = NSEvent.mouseLocation
            targetScreen = screens.first(where: { $0.frame.contains(mouse) })
                ?? NSScreen.main
                ?? primary
        }

        let placement = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: settingsAppKit,
            panelSize: desiredSize,
            visibleScreenFrame: targetScreen.visibleFrame
        )
        if model.arrowDirection != placement.arrowDirection {
            model.arrowDirection = placement.arrowDirection
        }
        applyPanelFrame(placement.frame)
    }

    private func applyPanelFrame(_ target: NSRect) {
        let contentRect = NSRect(origin: .zero, size: target.size)
        guard panel.frame != target || hostingView.frame != contentRect else { return }
        isProgrammaticMove = true
        panel.setFrame(target, display: true, animate: false)
        hostingView.frame = contentRect
        hostingView.layoutSubtreeIfNeeded()
        panel.invalidateShadow()
        isProgrammaticMove = false
    }
}

private extension NSRect {
    var guideArea: CGFloat { isNull ? 0 : width * height }
}

// MARK: - SwiftUI Guide View (264pt Minimal Native macOS Drag Companion)

struct PermissionGuideView: View {
    @ObservedObject var model: PermissionGuideModel
    @Environment(\.colorScheme) private var colorScheme

    private static let emerald = Color(red: 0.05, green: 0.49, blue: 0.28)
    private static let emeraldDeep = Color(red: 0.04, green: 0.40, blue: 0.23)
    private static let warmOrange = Color(red: 0.90, green: 0.48, blue: 0.06)

    private var cardBorderColor: Color {
        if model.isDragging {
            return Self.emerald.opacity(0.65)
        }
        return colorScheme == .dark ? Color.white.opacity(0.15) : Color.black.opacity(0.09)
    }

    private var directionWord: String {
        model.arrowDirection == .left ? "左侧" : "右侧"
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.bottom, 14)

            if model.isCurrentPermissionGranted {
                grantedBody
            } else {
                dragBody
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 13)
        .frame(width: PermissionGuidePanel.panelWidth)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: model.isDragging ? 1.2 : 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(.easeOut(duration: 0.18), value: model.selectedPane)
        .animation(.easeOut(duration: 0.18), value: model.isDragging)
        .animation(.easeOut(duration: 0.20), value: model.isCurrentPermissionGranted)
        .animation(.easeOut(duration: 0.18), value: model.hasDroppedInCurrentPane)
        .animation(.easeOut(duration: 0.16), value: model.showUpgradeTip)
        .animation(.easeOut(duration: 0.16), value: model.resetFeedbackMessage)
    }

    // MARK: Top Bar (Compact 2-Tab Switcher + Close)

    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                paneTab(.screenCapture, title: "屏幕录制", isGranted: model.hasScreenRecording)
                paneTab(.accessibility, title: "辅助功能", isGranted: model.hasAccessibility)
            }
            .padding(2.5)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055))
            )

            GuideCloseButton {
                model.onClose?()
            }
        }
    }

    private func paneTab(
        _ pane: SystemSettingsPrivacyPane,
        title: String,
        isGranted: Bool
    ) -> some View {
        let isSelected = model.selectedPane == pane
        return Button {
            model.onSelectPane?(pane)
        } label: {
            HStack(spacing: 4) {
                if isGranted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Self.emerald)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(
                        isSelected
                            ? (colorScheme == .dark ? Color.white.opacity(0.15) : Color.white)
                            : Color.clear
                    )
            )
            .shadow(
                color: isSelected ? Color.black.opacity(colorScheme == .dark ? 0.20 : 0.06) : .clear,
                radius: 1.5,
                x: 0,
                y: 0.5
            )
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("切换至系统设置「\(title)」")
    }

    // MARK: Hero Drag Body (Open Canvas, Single Gesture)

    private var dragBody: some View {
        VStack(spacing: 12) {
            // Single hero icon with directional chevrons pointing straight toward the real System Settings window.
            HStack(spacing: 10) {
                if model.hasSettingsWindowTarget && model.arrowDirection == .left {
                    AnimatedDragChevrons(
                        direction: .left,
                        isHighlighted: model.isDragging || model.hasDroppedInCurrentPane,
                        accent: Self.emerald
                    )
                    heroDraggableIcon
                    Color.clear.frame(width: 28, height: 1)
                } else if model.hasSettingsWindowTarget {
                    Color.clear.frame(width: 28, height: 1)
                    heroDraggableIcon
                    AnimatedDragChevrons(
                        direction: .right,
                        isHighlighted: model.isDragging || model.hasDroppedInCurrentPane,
                        accent: Self.emerald
                    )
                } else {
                    heroDraggableIcon
                }
            }
            .padding(.top, 4)

            // One calm line that adapts to drag state — zero nested banners or numbered steps.
            Text(instructionText)
                .font(.system(size: 12, weight: model.isDragging || model.hasDroppedInCurrentPane ? .semibold : .medium))
                .foregroundStyle(instructionColor)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            if let warning = model.diagnosticWarningMessage {
                Text(warning)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Self.warmOrange)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            // Screen Recording requires relaunch: quiet before drop, vivid emerald after drop.
            if model.selectedPane == .screenCapture {
                relaunchButton
                    .padding(.top, 2)
            }

            // Directly surface 1-click stale-TCC cleanup so users who already toggled switches ON
            // after an upgrade don't have to hunt inside a collapsed footer link.
            Button {
                model.onResetPermission?(model.selectedPane)
            } label: {
                HStack(spacing: 4) {
                    if model.isResettingPermission {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    Text(model.isResettingPermission ? "清理中…" : "已开启仍无效？一键清理旧授权")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.primary.opacity(0.88))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                            lineWidth: 0.6
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(model.isResettingPermission)
            .help("覆盖升级后即使系统设置开关显示已开，旧签名记录也会失效；点此清理旧记录后重拖并重启即可生效")

            quietFooterLinks
                .padding(.top, 2)

            if model.showUpgradeTip {
                Text("覆盖升级后 macOS 会把旧开关绑定在旧签名上，即使看到开关已打开也会拒绝采集；点上方「一键清理旧授权」后重新拖入并重启即可。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                    .padding(.horizontal, 4)
            }

            if let feedback = model.resetFeedbackMessage {
                let feedbackColor: Color = model.resetFeedbackIsError
                    ? Self.warmOrange
                    : (colorScheme == .dark ? Color(red: 0.40, green: 0.90, blue: 0.64) : Self.emeraldDeep)
                Text(feedback)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(feedbackColor)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var heroDraggableIcon: some View {
        ZStack(alignment: .bottomTrailing) {
            DraggableAppIconView(
                appURL: model.draggableAppURL,
                iconSize: 72,
                isEnabled: model.isAppBundle,
                previewIconOverride: model.previewIconOverride,
                onDragBegan: { model.markDragBegan() },
                onDragEnded: { dropped in model.markDragEnded(dropped: dropped) }
            )
            .frame(width: 80, height: 80)
            .scaleEffect(model.isDragging ? 0.96 : 1.0)
            .shadow(
                color: model.isDragging
                    ? Self.emerald.opacity(0.32)
                    : Color.black.opacity(colorScheme == .dark ? 0.42 : 0.16),
                radius: model.isDragging ? 12 : 8,
                x: 0,
                y: 4
            )

            if model.hasDroppedInCurrentPane && !model.isDragging {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Self.warmOrange)
                    .shadow(color: Color.black.opacity(0.18), radius: 2, x: 0, y: 1)
                    .offset(x: -2, y: -2)
            }
        }
        .help("按住直接拖入系统设置列表")
    }

    private var instructionText: String {
        if !model.isAppBundle {
            return "请从「应用程序」打开 App 后拖入"
        }
        if !model.hasSettingsWindowTarget {
            return "请先点击下方「打开设置」，再拖入列表"
        }
        if model.isDragging {
            return "松手放入\(directionWord)列表"
        }
        if model.hasDroppedInCurrentPane {
            return model.selectedPane == .screenCapture
                ? "待确认：请在系统设置勾选开关后重启生效"
                : "待确认：请在系统设置打开开关后自动生效"
        }
        return model.selectedPane == .screenCapture
            ? "按住图标，拖入\(directionWord)列表"
            : "拖入\(directionWord)列表，勾选即生效"
    }

    private var instructionColor: Color {
        if !model.isAppBundle {
            return Self.warmOrange
        }
        if model.isDragging || model.hasDroppedInCurrentPane {
            return colorScheme == .dark
                ? Color(red: 0.40, green: 0.90, blue: 0.64)
                : Self.emeraldDeep
        }
        return .primary.opacity(0.88)
    }

    private var relaunchButton: some View {
        let emphasized = model.hasDroppedInCurrentPane
        return Button {
            model.onRelaunchApp?()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                Text("重启 App 生效")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(emphasized ? Color.white : Color.primary.opacity(0.86))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        emphasized
                            ? AnyShapeStyle(
                                LinearGradient(
                                    colors: [Self.emerald, Self.emeraldDeep],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            : AnyShapeStyle(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        emphasized
                            ? Color.white.opacity(0.22)
                            : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)),
                        lineWidth: 0.65
                    )
            )
            .shadow(
                color: emphasized ? Self.emerald.opacity(0.32) : .clear,
                radius: 6,
                x: 0,
                y: 2
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("在系统设置勾选开关后重启，使屏幕录制权限生效")
    }

    private var quietFooterLinks: some View {
        HStack(spacing: 5) {
            quietLink("打开设置") {
                model.onOpenSystemSettings?(model.selectedPane)
            }
            Text("·")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.secondary.opacity(0.45))
            quietLink("访达") {
                model.onRevealInFinder?()
            }
            Text("·")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.secondary.opacity(0.45))
            quietLink(model.showUpgradeTip ? "收起" : "为什么失效") {
                model.showUpgradeTip.toggle()
            }
            Text("·")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.secondary.opacity(0.45))
            quietLink("反馈问题") {
                model.onOpenFeedbackIssue?()
            }
        }
    }

    private func quietLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .regular))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Granted State

    private var grantedBody: some View {
        let paneName = model.selectedPane == .screenCapture ? "屏幕录制" : "辅助功能"
        return VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 36, weight: .medium))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Self.emerald)
                .padding(.top, 8)

            Text("\(paneName)已开启")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)

            Button {
                if !model.isOtherPermissionGranted {
                    model.onSelectPane?(model.otherPane)
                } else {
                    model.onClose?()
                }
            } label: {
                Text(
                    !model.isOtherPermissionGranted
                        ? "继续配置\(model.otherPane == .screenCapture ? "屏幕录制" : "辅助功能")"
                        : "完成"
                )
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7.5)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Self.emerald)
                )
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }
}

// MARK: - Subviews

private struct AnimatedDragChevrons: View {
    let direction: PermissionGuideArrowDirection
    let isHighlighted: Bool
    let accent: Color

    @State private var pulsePhase = false

    private var symbolName: String {
        direction == .left ? "chevron.left" : "chevron.right"
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { index in
                let travelOrder = direction == .left ? (2 - index) : index
                let baseOpacity = isHighlighted
                    ? (0.45 + 0.25 * Double(travelOrder))
                    : (0.24 + 0.22 * Double(travelOrder))
                Image(systemName: symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHighlighted ? accent : Color.secondary)
                    .opacity(pulsePhase ? min(1.0, baseOpacity + 0.28) : max(0.16, baseOpacity - 0.14))
                    .animation(
                        .easeInOut(duration: 0.9)
                            .repeatForever(autoreverses: true)
                            .delay(Double(travelOrder) * 0.16),
                        value: pulsePhase
                    )
            }
        }
        .frame(width: 28)
        .onAppear { pulsePhase = true }
        .onDisappear { pulsePhase = false }
    }
}

private struct GuideCloseButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 22, height: 22)
                .background(
                    Circle().fill(Color.primary.opacity(hovering ? 0.10 : 0.05))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("关闭")
        .accessibilityLabel("关闭权限引导")
    }
}
