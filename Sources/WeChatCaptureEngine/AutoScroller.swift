import AppKit
import CoreGraphics
import Foundation
import WeChatForAgentCore

/// Safety-first macOS automatic upward scroller for WeChat chat panes.
/// Isolated to `@MainActor` so monitor callbacks and scroll steps share state race-free.
@MainActor
public final class AutoScroller {
    public enum StopReason: Equatable, Sendable {
        case reachedTop
        case reachedStepLimit
        case userIntervened
        case windowLost
        case missingAccessibility
        case cancelled
    }

    public struct StepContext: Sendable {
        public let windowFrame: CGRect
        public let paneLeft: Double
        public let inputFloor: Double

        public init(windowFrame: CGRect, paneLeft: Double, inputFloor: Double) {
            self.windowFrame = windowFrame
            self.paneLeft = paneLeft
            self.inputFloor = inputFloor
        }

        /// Quartz top-left global screen point squarely inside the chat messages canvas.
        public var scrollPoint: CGPoint {
            let paneCenterRatio = paneLeft + (1.0 - paneLeft) * 0.55
            let chatTopRatio = 0.14
            let chatBottomRatio = max(chatTopRatio + 0.15, 1.0 - inputFloor - 0.06)
            let midYRatio = (chatTopRatio + chatBottomRatio) / 2.0
            return CGPoint(
                x: windowFrame.minX + windowFrame.width * paneCenterRatio,
                y: windowFrame.minY + windowFrame.height * midYRatio
            )
        }

        /// Scroll distance in pixels (~52% of visible message height) to guarantee ~45% frame overlap for stitching.
        public var stepScrollPixels: Int32 {
            let visibleChatRatio = max(0.25, 0.875 - inputFloor)
            let visibleHeightPx = Double(windowFrame.height) * visibleChatRatio
            return Int32(max(140.0, min(520.0, visibleHeightPx * 0.52)))
        }
    }

    public enum InterventionKind: Equatable, Sendable {
        case none
        case finishNow
        case cancelEscape
    }

    private static let syntheticEventTag: Int64 = 0x5243_5741 // 'RCWA'

    private var eventMonitors: [Any] = []
    public private(set) var interventionKind: InterventionKind = .none
    private var anchorPoint: CGPoint?
    private var suppressMoveMonitorUntil: TimeInterval = 0
    public private(set) var isInvertedSign = false
    public private(set) var hasCalibratedDirection = false
    private var hasRetriedFlippedSign = false
    public var ignoredAppKitRectProvider: (() -> CGRect?)?

    public init() {}

    public func resetCalibration() {
        isInvertedSign = false
        hasCalibratedDirection = false
        hasRetriedFlippedSign = false
        interventionKind = .none
        anchorPoint = nil
        suppressMoveMonitorUntil = 0
    }

    /// Call with the stitcher's observed direction after a scroll step; flips wheel sign if step 1 scrolled downward.
    public func observeStitchDirection(_ direction: TimelineStitcher.ScrollDirection) {
        guard !hasCalibratedDirection else { return }
        switch direction {
        case .up, .gapUp:
            hasCalibratedDirection = true
        case .down, .gapDown:
            isInvertedSign.toggle()
            hasCalibratedDirection = true
        case .initial, .unchanged:
            break
        }
    }

    /// When step 1 at the bottom of a chat produced an unchanged frame before calibration, allow one sign-flip retry.
    public func tryFlipSignForInitialProbe() -> Bool {
        guard !hasCalibratedDirection, !hasRetriedFlippedSign else { return false }
        hasRetriedFlippedSign = true
        isInvertedSign.toggle()
        return true
    }

    public var didUserIntervene: Bool {
        interventionKind != .none
    }

    public func beginMonitoringUserIntervention(at scrollPoint: CGPoint) {
        stopMonitoringUserIntervention()
        interventionKind = .none
        anchorPoint = scrollPoint
        suppressMoveMonitorUntil = ProcessInfo.processInfo.systemUptime + 0.16

        let globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            guard let self else { return }
            if let cg = event.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
                return
            }
            if event.type == .keyDown {
                // Esc (keyCode 53) cancels without copying; Space/Return/other finishes and copies immediately.
                self.interventionKind = (event.keyCode == 53) ? .cancelEscape : .finishNow
                return
            }

            // Let clicks / hover inside our own floating HUD pill be handled by HUD buttons directly.
            let mouseLoc = NSEvent.mouseLocation
            if let hudRect = self.ignoredAppKitRectProvider?(), hudRect.insetBy(dx: -8, dy: -8).contains(mouseLoc) {
                return
            }

            if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
                self.interventionKind = .finishNow
                return
            }
            if event.type == .mouseMoved {
                if ProcessInfo.processInfo.systemUptime < self.suppressMoveMonitorUntil {
                    return
                }
                guard let anchor = self.anchorPoint else { return }
                let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
                let quartzPoint = CGPoint(x: mouseLoc.x, y: primaryHeight - mouseLoc.y)
                if hypot(quartzPoint.x - anchor.x, quartzPoint.y - anchor.y) > 36 {
                    self.interventionKind = .finishNow
                }
            }
        }
        if let globalMonitor {
            eventMonitors.append(globalMonitor)
        }
    }

    public func stopMonitoringUserIntervention() {
        for monitor in eventMonitors {
            NSEvent.removeMonitor(monitor)
        }
        eventMonitors.removeAll()
        anchorPoint = nil
        suppressMoveMonitorUntil = 0
    }

    /// Performs one smooth upward scroll burst inside the WeChat chat canvas (~52% viewport height).
    public func performScrollStep(context: StepContext) async -> Bool {
        guard CaptureBoundary.hasAccessibilityPermission() else { return false }
        let target = context.scrollPoint
        let totalPixels = context.stepScrollPixels
        let pulses = 6
        let perPulseBase = max(16, totalPixels / Int32(pulses))
        let sign: Int32 = isInvertedSign ? -1 : 1

        // Update anchor & brief move suppression BEFORE posting synthetic cursor move so we never self-cancel!
        anchorPoint = target
        suppressMoveMonitorUntil = ProcessInfo.processInfo.systemUptime + 0.14

        if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left) {
            move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            move.post(tap: .cghidEventTap)
        }

        // Start global monitor only after the cursor has been placed into the chat pane on step 1.
        if eventMonitors.isEmpty {
            beginMonitoringUserIntervention(at: target)
        }

        for _ in 0..<pulses {
            if didUserIntervene { return false }
            if let scrollEvent = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 1,
                wheel1: sign * perPulseBase,
                wheel2: 0,
                wheel3: 0
            ) {
                scrollEvent.location = target
                scrollEvent.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                scrollEvent.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(nanoseconds: 28_000_000)
        }
        return !didUserIntervene
    }
}
