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
    @Published var isDragging: Bool = false
    @Published var droppedPanes: Set<SystemSettingsPrivacyPane> = []
    @Published var draggableAppURL: URL? = nil
    @Published var appDisplayName: String = "WeChat for Agent.app"

    /// Optional image override used exclusively for visual previews/verification snapshots.
    /// Production code leaves this `nil` so `DraggableAppIconView` always uses the live `.app` bundle icon.
    var previewIconOverride: NSImage? = nil

    var onSelectPane: ((SystemSettingsPrivacyPane) -> Void)?
    var onOpenSystemSettings: ((SystemSettingsPrivacyPane) -> Void)?
    var onRevealInFinder: (() -> Void)?
    var onRelaunchApp: (() -> Void)?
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
            hasScreenRecording = status.hasScreenRecording
        }
        if hasAccessibility != status.hasAccessibility {
            hasAccessibility = status.hasAccessibility
        }
    }

    func markDragBegan() {
        isDragging = true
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
    static let panelWidth: CGFloat = 340

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onDidOrderOut: (() -> Void)?

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 470),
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

    init() {
        let hosting = PermissionGuideHostingView(rootView: PermissionGuideView(model: model))
        hosting.frame = NSRect(x: 0, y: 0, width: PermissionGuidePanel.panelWidth, height: 470)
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
        model.selectedPane = pane
        model.syncPermissions(status)

        let validatedURL = DraggableAppBundleValidator.validatedBundleURL(Bundle.main.bundleURL)
        model.draggableAppURL = validatedURL
        model.appDisplayName = validatedURL?.lastPathComponent ?? "WeChat for Agent.app"

        if !panel.isVisible {
            userManuallyMoved = false
            lastDockedSettingsCGFrame = nil
        }

        repositionPanel(forceRealign: !userManuallyMoved)
        installMoveObserverIfNeeded()
        installKeyMonitorIfNeeded()
        startPollingIfNeeded()

        // Non-activating presentation: floats crisply above System Settings without deactivating it.
        panel.orderFrontRegardless()
    }

    func close() {
        stopLiveMonitors()
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    // MARK: Wiring & Monitors

    private func wireModelCallbacks() {
        model.onSelectPane = { [weak self] pane in
            guard let self else { return }
            self.model.selectedPane = pane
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
        let height = ceil(max(fitting.height.isFinite ? fitting.height : 460, 260))
        return CGSize(width: width, height: height)
    }

    private func repositionPanel(forceRealign: Bool) {
        guard !model.isDragging else {
            needsResizeAfterDrag = true
            return
        }
        let desiredSize = measureContentSize()

        if !forceRealign && panel.isVisible {
            // Preserve the user's manually dragged top-left origin while adapting height cleanly.
            let oldFrame = panel.frame
            let newOriginY = (oldFrame.maxY - desiredSize.height).rounded()
            let updatedFrame = NSRect(x: oldFrame.minX, y: newOriginY, width: desiredSize.width, height: desiredSize.height)
            applyPanelFrame(updatedFrame)
            return
        }

        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let primaryHeight = primary.frame.height

        let settingsCG = CaptureBoundary.findSystemSettingsWindowCGFrame()
        lastDockedSettingsCGFrame = settingsCG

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

// MARK: - SwiftUI Guide View (340pt Native macOS Card)

struct PermissionGuideView: View {
    @ObservedObject var model: PermissionGuideModel
    @Environment(\.colorScheme) private var colorScheme

    private static let emerald = Color(red: 0.08, green: 0.67, blue: 0.39)
    private static let emeraldDeep = Color(red: 0.05, green: 0.54, blue: 0.33)
    private static let warmOrange = Color(red: 0.96, green: 0.56, blue: 0.10)

    private var cardBorderColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
    }

    private var wellBackgroundColor: Color {
        if model.isDragging {
            return Self.emerald.opacity(colorScheme == .dark ? 0.16 : 0.11)
        }
        if model.hasDroppedInCurrentPane {
            return Self.emerald.opacity(colorScheme == .dark ? 0.12 : 0.08)
        }
        return colorScheme == .dark ? Color.white.opacity(0.045) : Color.black.opacity(0.028)
    }

    private var wellBorderColor: Color {
        if model.isDragging {
            return Self.emerald.opacity(0.75)
        }
        if model.hasDroppedInCurrentPane {
            return Self.emerald.opacity(0.48)
        }
        return colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar
            paneSwitcher
            if model.isCurrentPermissionGranted {
                grantedStage
            } else {
                dragHeroStage
            }
            footerActions
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 15)
        .frame(width: PermissionGuidePanel.panelWidth)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: 0.85)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(.easeOut(duration: 0.18), value: model.selectedPane)
        .animation(.easeOut(duration: 0.18), value: model.isDragging)
        .animation(.easeOut(duration: 0.22), value: model.isCurrentPermissionGranted)
        .animation(.easeOut(duration: 0.18), value: model.hasDroppedInCurrentPane)
    }

    // MARK: Header

    private var headerBar: some View {
        HStack(spacing: 9) {
            miniAppBadge

            VStack(alignment: .leading, spacing: 1) {
                Text("权限配置引导")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("拖入系统设置列表即可完成授权")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            GuideCloseButton {
                model.onClose?()
            }
        }
    }

    private var miniAppBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.08, green: 0.70, blue: 0.43), Color(red: 0.04, green: 0.50, blue: 0.34)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 26, height: 26)
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
        }
        .shadow(color: Self.emerald.opacity(0.28), radius: 3, x: 0, y: 1)
    }

    // MARK: 2-Tab Permission Switcher

    private var paneSwitcher: some View {
        HStack(spacing: 4) {
            paneTab(
                pane: .screenCapture,
                title: "屏幕录制",
                isGranted: model.hasScreenRecording,
                ungrantedTag: "必选",
                ungrantedTint: Self.warmOrange
            )
            paneTab(
                pane: .accessibility,
                title: "辅助功能",
                isGranted: model.hasAccessibility,
                ungrantedTag: "可选",
                ungrantedTint: .secondary
            )
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.055))
        )
    }

    private func paneTab(
        pane: SystemSettingsPrivacyPane,
        title: String,
        isGranted: Bool,
        ungrantedTag: String,
        ungrantedTint: Color
    ) -> some View {
        let isSelected = model.selectedPane == pane
        return Button {
            model.onSelectPane?(pane)
        } label: {
            HStack(spacing: 5) {
                if isGranted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Self.emerald)
                } else {
                    Circle()
                        .fill(ungrantedTint)
                        .frame(width: 6.5, height: 6.5)
                }

                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)

                Text(isGranted ? "已开启" : ungrantedTag)
                    .font(.system(size: 9.5, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill((isGranted ? Self.emerald : ungrantedTint).opacity(isGranted ? 0.16 : 0.14))
                    )
                    .foregroundStyle(isGranted ? Self.emerald : ungrantedTint)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(
                        isSelected
                            ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                            : Color.clear
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07))
                            : Color.clear,
                        lineWidth: 0.6
                    )
            )
            .shadow(color: isSelected ? Color.black.opacity(colorScheme == .dark ? 0.22 : 0.07) : .clear, radius: 2, x: 0, y: 1)
            .contentShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("切换并打开系统设置「\(title)」页面")
    }

    // MARK: Hero Interactive Drag Stage

    private var dragHeroStage: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 12) {
                // Spatial drag diagram mirrors real side-by-side placement relative to System Settings.
                HStack(alignment: .center, spacing: 6) {
                    if model.arrowDirection == .left {
                        miniSettingsTargetCard
                        AnimatedDragChevrons(
                            direction: .left,
                            isHighlighted: model.isDragging || model.hasDroppedInCurrentPane,
                            accent: Self.emerald
                        )
                        draggableIconPedestal
                    } else {
                        draggableIconPedestal
                        AnimatedDragChevrons(
                            direction: .right,
                            isHighlighted: model.isDragging || model.hasDroppedInCurrentPane,
                            accent: Self.emerald
                        )
                        miniSettingsTargetCard
                    }
                }
                .frame(maxWidth: .infinity)

                stageGuidanceBanner
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(wellBackgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        wellBorderColor,
                        style: StrokeStyle(
                            lineWidth: model.isDragging ? 1.5 : 1.15,
                            dash: model.hasDroppedInCurrentPane && !model.isDragging ? [] : [5, 4]
                        )
                    )
            )

            // Concise upgrade recovery tip
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "info.circle")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 1.5)
                Text("覆盖升级后若开关已亮仍无效：先选中旧条目点「-」删除，再拖入上方图标")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)
        }
    }

    private var draggableIconPedestal: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color.white.opacity(model.isDragging ? 0.11 : 0.07)
                            : Color.white.opacity(model.isDragging ? 0.96 : 0.88)
                    )
                    .frame(width: 82, height: 82)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                model.isDragging
                                    ? Self.emerald.opacity(0.75)
                                    : (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)),
                                lineWidth: model.isDragging ? 1.4 : 0.8
                            )
                    )
                    .shadow(
                        color: model.isDragging
                            ? Self.emerald.opacity(0.28)
                            : Color.black.opacity(colorScheme == .dark ? 0.30 : 0.10),
                        radius: model.isDragging ? 10 : 6,
                        x: 0,
                        y: 3
                    )

                DraggableAppIconView(
                    appURL: model.draggableAppURL,
                    iconSize: 64,
                    isEnabled: model.isAppBundle,
                    previewIconOverride: model.previewIconOverride,
                    onDragBegan: { model.markDragBegan() },
                    onDragEnded: { dropped in model.markDragEnded(dropped: dropped) }
                )
                .frame(width: 76, height: 76)
                .offset(y: -6)

                dragPillBadge
                    .offset(y: 12)
            }
            .padding(.bottom, 10)

            Text(model.appDisplayName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 118)
        }
        .frame(width: 118)
    }

    private var dragPillBadge: some View {
        let (text, symbol, bg, fg): (String, String, Color, Color) = {
            if !model.isAppBundle {
                return ("需 .app 启动", "exclamationmark.triangle.fill", Self.warmOrange, .white)
            }
            if model.isDragging {
                return ("拖动中…", "hand.raised.fill", Self.emerald, .white)
            }
            if model.hasDroppedInCurrentPane {
                return ("已拖出", "checkmark", Self.emerald, .white)
            }
            return ("按住拖出", "hand.draw.fill", colorScheme == .dark ? Color(white: 0.24) : Color(white: 0.16), .white)
        }()
        return HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .bold))
            Text(text)
                .font(.system(size: 9.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(bg))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5))
        .shadow(color: Color.black.opacity(0.18), radius: 3, x: 0, y: 1.5)
    }

    private var miniSettingsTargetCard: some View {
        let paneTitle = model.selectedPane == .screenCapture ? "录屏与系统录音" : "辅助功能"
        return VStack(alignment: .leading, spacing: 0) {
            // Mini macOS window titlebar
            HStack(spacing: 3.5) {
                Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 5.5, height: 5.5)
                Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 5.5, height: 5.5)
                Circle().fill(Color(red: 0.15, green: 0.79, blue: 0.25)).frame(width: 5.5, height: 5.5)
                Spacer(minLength: 2)
                Text("系统设置")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035))

            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("隐私与安全性")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Text(paneTitle)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                // Miniature faux privacy toggle row
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.secondary.opacity(0.22))
                        .frame(width: 11, height: 11)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.secondary.opacity(0.22))
                        .frame(width: 44, height: 5)
                    Spacer(minLength: 2)
                    Capsule()
                        .fill(Color.secondary.opacity(0.25))
                        .frame(width: 16, height: 9)
                }

                // Highlighted drop target slot with green `+` ring
                HStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .fill(Self.emerald.opacity(model.isDragging ? 0.28 : 0.16))
                            .frame(width: 18, height: 18)
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Self.emerald)
                    }
                    Text(model.isDragging ? "松手放入这里" : "拖放到列表")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Self.emerald)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Self.emerald.opacity(model.isDragging ? 0.18 : 0.09))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            Self.emerald.opacity(model.isDragging ? 0.85 : 0.45),
                            style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])
                        )
                )
            }
            .padding(7)
        }
        .frame(width: 120)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(colorScheme == .dark ? Color(white: 0.15) : Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    model.isDragging
                        ? Self.emerald.opacity(0.55)
                        : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)),
                    lineWidth: 0.85
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 5, x: 0, y: 2)
    }

    private var stageGuidanceBanner: some View {
        Group {
            if !model.isAppBundle {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Self.warmOrange)
                        .padding(.top, 1)
                    Text("当前非 .app 安装包运行，已禁用直接拖动。请从 /Applications 启动 WeChat for Agent.app，或点击下方「访达中显示」手动拖入。")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .background(Self.warmOrange.opacity(0.13), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            } else if model.isDragging {
                let liveTextColor = colorScheme == .dark
                    ? Color(red: 0.40, green: 0.92, blue: 0.65)
                    : Self.emeraldDeep
                HStack(spacing: 7) {
                    Image(systemName: "hand.point.up.left.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(liveTextColor)
                    Text("正在拖动 — 松手放入系统设置列表")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(liveTextColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .center)
                .background(Self.emerald.opacity(0.16), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            } else if model.hasDroppedInCurrentPane {
                HStack(alignment: .center, spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Self.emerald)
                    Text(
                        model.selectedPane == .screenCapture
                            ? "已拖入！勾选开关后点下方「重启 App 生效」"
                            : "已拖入！打开开关后自动生效，无需重启"
                    )
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color(red: 0.42, green: 0.90, blue: 0.65) : Self.emeraldDeep)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .background(Self.emerald.opacity(0.15), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    stepRow(
                        number: "1",
                        text: "按住上方 App 图标，直接拖入系统设置列表"
                    )
                    stepRow(
                        number: "2",
                        text: model.selectedPane == .screenCapture
                            ? "勾选开关后，点击下方「重启 App 生效」"
                            : "打开开关后自动生效，无需重启"
                    )
                }
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(.horizontal, 2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40)
    }

    private func stepRow(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text(number)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(width: 15, height: 15)
                .background(
                    Circle().fill(colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.07))
                )
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary.opacity(0.90))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Celebratory Granted Stage

    private var grantedStage: some View {
        let paneName = model.selectedPane == .screenCapture ? "屏幕录制" : "辅助功能"
        let subtitle = model.selectedPane == .screenCapture
            ? "可直接点微信贴窗条或按 ⌥⇧C 抓取当前会话"
            : "已实时生效（无需重启），条数不足时将自动向上补滚"

        return VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Self.emerald.opacity(colorScheme == .dark ? 0.22 : 0.14))
                    .frame(width: 54, height: 54)
                Circle()
                    .fill(Self.emerald.opacity(colorScheme == .dark ? 0.28 : 0.18))
                    .frame(width: 40, height: 40)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Self.emerald)
            }

            VStack(spacing: 4) {
                Text("✓「\(paneName)」已开启")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.isOtherPermissionGranted {
                let nextLabel = model.otherPane == .screenCapture ? "继续配置「屏幕录制」· 必选" : "继续配置「辅助功能」· 可选"
                Button {
                    model.onSelectPane?(model.otherPane)
                } label: {
                    HStack(spacing: 5) {
                        Text(nextLabel)
                            .font(.system(size: 11.5, weight: .semibold))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(colorScheme == .dark ? .white : Self.emeraldDeep)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(Self.emerald.opacity(colorScheme == .dark ? 0.30 : 0.14))
                    )
                    .overlay(
                        Capsule().strokeBorder(Self.emerald.opacity(0.45), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    model.onClose?()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                        Text("全部权限已就绪 · 完成")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6.5)
                    .background(Capsule().fill(Self.emerald))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Self.emerald.opacity(colorScheme == .dark ? 0.11 : 0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Self.emerald.opacity(0.32), lineWidth: 0.9)
        )
    }

    // MARK: Footer Actions

    private var footerActions: some View {
        VStack(spacing: 7) {
            if model.selectedPane == .screenCapture && !model.hasScreenRecording {
                Button {
                    model.onRelaunchApp?()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .bold))
                        Text("重启 App 生效")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Self.emerald, Self.emeraldDeep],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                Color.white.opacity(model.hasDroppedInCurrentPane ? 0.45 : 0.18),
                                lineWidth: model.hasDroppedInCurrentPane ? 1.2 : 0.6
                            )
                    )
                    .shadow(
                        color: Self.emerald.opacity(model.hasDroppedInCurrentPane ? 0.40 : 0.20),
                        radius: model.hasDroppedInCurrentPane ? 8 : 4,
                        x: 0,
                        y: 2
                    )
                }
                .buttonStyle(.plain)
                .help("在系统设置勾选「屏幕录制」开关后点击重启，使权限立即生效")
            }

            HStack(spacing: 7) {
                secondaryButton(title: "打开系统设置", symbol: "gearshape") {
                    model.onOpenSystemSettings?(model.selectedPane)
                }
                secondaryButton(title: "访达中显示", symbol: "folder") {
                    model.onRevealInFinder?()
                }
            }
        }
    }

    private func secondaryButton(
        title: String,
        symbol: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary.opacity(0.88))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08),
                        lineWidth: 0.65
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        }
        .buttonStyle(.plain)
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
        HStack(spacing: 1) {
            ForEach(0..<3, id: \.self) { index in
                // Stagger wave along the travel direction so motion flows cleanly toward System Settings.
                let travelOrder = direction == .left ? (2 - index) : index
                let baseOpacity = isHighlighted
                    ? (0.45 + 0.25 * Double(travelOrder))
                    : (0.28 + 0.22 * Double(travelOrder))
                Image(systemName: symbolName)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isHighlighted ? accent : Color.secondary)
                    .opacity(pulsePhase ? min(1.0, baseOpacity + 0.28) : max(0.18, baseOpacity - 0.14))
                    .animation(
                        .easeInOut(duration: 0.85)
                            .repeatForever(autoreverses: true)
                            .delay(Double(travelOrder) * 0.16),
                        value: pulsePhase
                    )
            }
        }
        .frame(width: 32)
        .onAppear {
            pulsePhase = true
        }
        .onDisappear {
            pulsePhase = false
        }
    }
}

private struct GuideCloseButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle().fill(Color.primary.opacity(hovering ? 0.11 : 0.05))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("关闭权限引导（Esc）")
        .accessibilityLabel("关闭权限引导")
    }
}
