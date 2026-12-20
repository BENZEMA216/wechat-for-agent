import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

final class DockUIPolicyTests: XCTestCase {
    // MARK: - 1. DockBasketCopy Formatting & Zero-"0 条" Invariant

    func testDockBasketCopyAllCombinationsAndCollapsedTooltip() {
        // Empty basket
        XCTAssertEqual(DockBasketCopy.pillLabel(messageCount: 0, imageCount: 0, fileCount: 0), "")
        XCTAssertEqual(DockBasketCopy.collapsedTooltip(messageCount: 0, imageCount: 0, fileCount: 0), "展开贴窗条")

        // 0 msg + 1 img -> NEVER "已捕 0条 +图1"
        XCTAssertEqual(DockBasketCopy.pillLabel(messageCount: 0, imageCount: 1, fileCount: 0), "已捕 1 图")
        XCTAssertEqual(DockBasketCopy.collapsedTooltip(messageCount: 0, imageCount: 1, fileCount: 0), "已捕 1 图 · 点击展开")

        // 0 msg + 2 files
        XCTAssertEqual(DockBasketCopy.pillLabel(messageCount: 0, imageCount: 0, fileCount: 2), "已捕 2 附件")
        XCTAssertEqual(DockBasketCopy.collapsedTooltip(messageCount: 0, imageCount: 0, fileCount: 2), "已捕 2 附件 · 点击展开")

        // 0 msg + 1 img + 1 file -> mixed attachments use "附件"
        XCTAssertEqual(DockBasketCopy.pillLabel(messageCount: 0, imageCount: 1, fileCount: 1), "已捕 2 附件")
        XCTAssertEqual(DockBasketCopy.collapsedTooltip(messageCount: 0, imageCount: 1, fileCount: 1), "已捕 2 附件 · 点击展开")

        // 3 msg + 0 att
        XCTAssertEqual(DockBasketCopy.pillLabel(messageCount: 3, imageCount: 0, fileCount: 0), "已捕 3 条")
        XCTAssertEqual(DockBasketCopy.collapsedTooltip(messageCount: 3, imageCount: 0, fileCount: 0), "已捕 3 条 · 点击展开")

        // 3 msg + 2 img
        XCTAssertEqual(DockBasketCopy.pillLabel(messageCount: 3, imageCount: 2, fileCount: 0), "已捕 3 条 + 2 图")
        XCTAssertEqual(DockBasketCopy.collapsedTooltip(messageCount: 3, imageCount: 2, fileCount: 0), "已捕 3 条 + 2 图 · 点击展开")

        // 3 msg + 1 file
        XCTAssertEqual(DockBasketCopy.pillLabel(messageCount: 3, imageCount: 0, fileCount: 1), "已捕 3 条 + 1 附件")
        XCTAssertEqual(DockBasketCopy.collapsedTooltip(messageCount: 3, imageCount: 0, fileCount: 1), "已捕 3 条 + 1 附件 · 点击展开")

        // 3 msg + 1 img + 1 file
        XCTAssertEqual(DockBasketCopy.pillLabel(messageCount: 3, imageCount: 1, fileCount: 1), "已捕 3 条 + 2 附件")

        // 12 msg + 3 img
        XCTAssertEqual(DockBasketCopy.pillLabel(messageCount: 12, imageCount: 3, fileCount: 0), "已捕 12 条 + 3 图")
    }

    func testDockBasketCopyNeverEmitsZeroMessagesAcrossExhaustiveGrid() {
        for messages in -1...3 {
            for images in -1...3 {
                for files in -1...3 {
                    let pill = DockBasketCopy.pillLabel(messageCount: messages, imageCount: images, fileCount: files)
                    let tooltip = DockBasketCopy.collapsedTooltip(messageCount: messages, imageCount: images, fileCount: files)
                    XCTAssertFalse(pill.contains("0 条"), "Pill must never emit '0 条': \(pill)")
                    XCTAssertFalse(pill.contains("0条"), "Pill must never emit '0条': \(pill)")
                    XCTAssertFalse(tooltip.contains("0 条"), "Tooltip must never emit '0 条': \(tooltip)")
                    XCTAssertFalse(tooltip.contains("0条"), "Tooltip must never emit '0条': \(tooltip)")
                }
            }
        }
    }

    func testDockBasketCopyUnclassifiedAttachmentFallbackAndHeadlines() {
        // Callers with only aggregate attachmentCount still format cleanly as "附件", never blank or "0 条".
        XCTAssertEqual(
            DockBasketCopy.pillLabel(messageCount: 0, totalAttachments: 1, imageCount: 0, fileCount: 0),
            "已捕 1 附件"
        )
        XCTAssertEqual(
            DockBasketCopy.collapsedTooltip(messageCount: 0, totalAttachments: 2, imageCount: 0, fileCount: 0),
            "已捕 2 附件 · 点击展开"
        )

        XCTAssertEqual(
            DockBasketCopy.popoverHeadline(
                title: "产品讨论群",
                messageCount: 0,
                totalAttachments: 1,
                imageCount: 1,
                fileCount: 0
            ),
            "已收入「产品讨论群」· 1 图"
        )
        XCTAssertEqual(
            DockBasketCopy.popoverHeadline(
                title: "",
                messageCount: 3,
                totalAttachments: 2,
                imageCount: 2,
                fileCount: 0
            ),
            "已收入「微信剪贴板摘录」· 3 条 + 2 图"
        )
        XCTAssertEqual(
            DockBasketCopy.basketToastTitle(
                title: "设计评审",
                messageCount: 0,
                totalAttachments: 1,
                imageCount: 1,
                fileCount: 0
            ),
            "已复制「设计评审」· 1 图"
        )
    }

    func testCaptureBasketTracksImageAndFileAttachmentBreakdown() {
        let basket = CaptureBasket()
        let imgURL = URL(fileURLWithPath: "/tmp/wfa-test-sample-image.png")
        let pdfURL = URL(fileURLWithPath: "/tmp/wfa-test-sample-doc.pdf")

        basket.ingestAttachment(BasketAttachment(fileURL: imgURL), fallbackChatTitle: "测试会话")
        XCTAssertEqual(basket.totalMessageCount, 0)
        XCTAssertEqual(basket.totalAttachmentCount, 1)
        XCTAssertEqual(basket.totalImageAttachmentCount, 1)
        XCTAssertEqual(basket.totalFileAttachmentCount, 0)
        XCTAssertEqual(
            DockBasketCopy.pillLabel(
                messageCount: basket.totalMessageCount,
                totalAttachments: basket.totalAttachmentCount,
                imageCount: basket.totalImageAttachmentCount,
                fileCount: basket.totalFileAttachmentCount
            ),
            "已捕 1 图"
        )

        basket.ingestAttachment(BasketAttachment(fileURL: pdfURL), fallbackChatTitle: "测试会话")
        XCTAssertEqual(basket.totalAttachmentCount, 2)
        XCTAssertEqual(basket.totalImageAttachmentCount, 1)
        XCTAssertEqual(basket.totalFileAttachmentCount, 1)
        XCTAssertEqual(
            DockBasketCopy.pillLabel(
                messageCount: basket.totalMessageCount,
                totalAttachments: basket.totalAttachmentCount,
                imageCount: basket.totalImageAttachmentCount,
                fileCount: basket.totalFileAttachmentCount
            ),
            "已捕 2 附件"
        )

        basket.ingestPlainText("Alice 10:01\n请帮我看下这个接口变更", fallbackChatTitle: "测试会话")
        XCTAssertEqual(basket.totalMessageCount, 1)
        XCTAssertEqual(
            DockBasketCopy.pillLabel(
                messageCount: basket.totalMessageCount,
                totalAttachments: basket.totalAttachmentCount,
                imageCount: basket.totalImageAttachmentCount,
                fileCount: basket.totalFileAttachmentCount
            ),
            "已捕 1 条 + 2 附件"
        )
    }

    // MARK: - 2. DockLayoutGeometry (Right-Edge Clearance, Vertical Centering, Traffic Lights, Screen Clamping)

    func testDockLayoutGeometryRightHeaderClearanceAndVerticalCentering() {
        XCTAssertGreaterThanOrEqual(DockLayoutGeometry.defaultRightInset, 100)
        XCTAssertEqual(DockLayoutGeometry.defaultRightInset, 104)
        XCTAssertEqual(DockLayoutGeometry.defaultTopInset, 15)
        XCTAssertEqual(DockLayoutGeometry.pillHeight, 36)

        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1080)
        let weChatWin = CGRect(x: 200, y: 120, width: 1100, height: 760)
        let pillSize = CGSize(width: 340, height: 36)

        let frame = DockLayoutGeometry.frame(
            weChatAppKitFrame: weChatWin,
            pillSize: pillSize,
            visibleScreenFrame: screen
        )

        // Zero overlap with WeChat 4.2.1's top-right header icons (`···` + `👤` / call controls, ~96pt wide).
        let rightHeaderIcons = CGRect(
            x: weChatWin.maxX - 96,
            y: weChatWin.maxY - 67,
            width: 96,
            height: 67
        )
        XCTAssertFalse(frame.intersects(rightHeaderIcons), "Dock pill must not overlap WeChat's right header icons")
        XCTAssertGreaterThanOrEqual(weChatWin.maxX - frame.maxX, 100, "Right-edge clearance must be >= 100pt")
        XCTAssertEqual(weChatWin.maxX - frame.maxX, 104)

        // Centered vertically inside WeChat 4.2.1's 67pt header bar (top gap 15pt, bottom gap 16pt).
        let topGap = weChatWin.maxY - frame.maxY
        let bottomGapInsideHeader = frame.minY - (weChatWin.maxY - 67)
        XCTAssertEqual(topGap, 15)
        XCTAssertEqual(bottomGapInsideHeader, 16)
        XCTAssertLessThanOrEqual(abs(topGap - bottomGapInsideHeader), 1)

        // Zero overlap with top-left traffic lights.
        let trafficLights = DockLayoutGeometry.trafficLightRect(inWeChatAppKitFrame: weChatWin)
        XCTAssertFalse(frame.intersects(trafficLights))
    }

    func testDockLayoutGeometryAvoidsTrafficLightsOnNarrowWindows() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Narrow WeChat window where `win.maxX - 104 - 320` would intrude into top-left traffic lights (84x34pt).
        let narrowWin = CGRect(x: 100, y: 150, width: 420, height: 600)
        let pillSize = CGSize(width: 320, height: 36)

        let frame = DockLayoutGeometry.frame(
            weChatAppKitFrame: narrowWin,
            pillSize: pillSize,
            visibleScreenFrame: screen
        )
        let trafficLights = DockLayoutGeometry.trafficLightRect(inWeChatAppKitFrame: narrowWin)

        XCTAssertFalse(frame.intersects(trafficLights), "Narrow window dock pill must never overlap traffic lights")
        XCTAssertGreaterThanOrEqual(frame.minX, trafficLights.maxX + DockLayoutGeometry.trafficLightClearance)
        XCTAssertTrue(screen.contains(frame))
    }

    func testDockLayoutGeometryClampsInsideScreenBoundsAndConvertsCGCoordinates() {
        let visibleScreen = CGRect(x: 0, y: 40, width: 1440, height: 835)
        let primaryHeight: CGFloat = 900

        // CoreGraphics rect (top-left origin): y=100, height=600 -> AppKit y = 900 - 700 = 200.
        let cgWin = CGRect(x: 1200, y: 100, width: 900, height: 600)
        let converted = DockLayoutGeometry.appKitWindowRect(fromCoreGraphics: cgWin, primaryScreenHeight: primaryHeight)
        XCTAssertEqual(converted, CGRect(x: 1200, y: 200, width: 900, height: 600))

        // Window extends off right edge of screen -> pill must clamp inside visible screen bounds.
        let pillSize = CGSize(width: 310, height: 36)
        let clampedRight = DockLayoutGeometry.frame(
            weChatCGFrame: cgWin,
            primaryScreenHeight: primaryHeight,
            pillSize: pillSize,
            visibleScreenFrame: visibleScreen
        )
        XCTAssertLessThanOrEqual(clampedRight.maxX, visibleScreen.maxX - DockLayoutGeometry.screenEdgePadding)
        XCTAssertGreaterThanOrEqual(clampedRight.minX, visibleScreen.minX + DockLayoutGeometry.screenEdgePadding)
        XCTAssertLessThanOrEqual(clampedRight.maxY, visibleScreen.maxY - DockLayoutGeometry.screenEdgePadding)
        XCTAssertGreaterThanOrEqual(clampedRight.minY, visibleScreen.minY + DockLayoutGeometry.screenEdgePadding)

        // Large negative drag offset -> clamped to bottom-left screen padding.
        let clampedOffset = DockLayoutGeometry.frame(
            weChatAppKitFrame: CGRect(x: 200, y: 150, width: 900, height: 600),
            pillSize: pillSize,
            visibleScreenFrame: visibleScreen,
            offset: CGVector(dx: -5000, dy: -5000)
        )
        XCTAssertEqual(clampedOffset.minX, visibleScreen.minX + DockLayoutGeometry.screenEdgePadding)
        XCTAssertEqual(clampedOffset.minY, visibleScreen.minY + DockLayoutGeometry.screenEdgePadding)
    }

    @MainActor
    func testNormalizedPillSizeHandlesInvalidAndUnconstrainedMetrics() {
        XCTAssertEqual(
            DockLayoutGeometry.normalizedPillSize(
                intrinsicSize: CGSize(width: 322.2, height: 36),
                fittingSize: CGSize(width: 322.2, height: 36)
            ),
            CGSize(width: 323, height: 36)
        )
        XCTAssertEqual(
            DockLayoutGeometry.normalizedPillSize(
                intrinsicSize: CGSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric),
                fittingSize: CGSize(width: 280.4, height: 36)
            ),
            CGSize(width: 281, height: 36)
        )
        XCTAssertEqual(
            DockLayoutGeometry.normalizedPillSize(
                intrinsicSize: CGSize(width: 0, height: -5),
                fittingSize: CGSize(width: CGFloat.nan, height: CGFloat.infinity)
            ),
            CGSize(width: 36, height: 36)
        )
    }

    // MARK: - 3. Basket Overflow Menu Policy & Canonical CTA Copy

    func testBasketMenuPolicyPutsGrabCurrentChatFirstAndRespectsPermissions() {
        XCTAssertEqual(DockCopyStrings.copyToAgentButtonTitle, "复制给 Agent")
        XCTAssertEqual(DockCopyStrings.clearBasketHelp, "清空已捕内容")

        let allGranted = PermissionStatus(hasScreenRecording: true, hasAccessibility: true)
        let grantedItems = DockBasketMenuPolicy.moreMenuItems(scopeShortLabel: "30 条", permissionStatus: allGranted)

        XCTAssertEqual(
            grantedItems,
            [
                .action(title: "复制当前会话（30 条）", symbol: "doc.on.doc", action: .grabCurrentChat),
                .action(title: "复制篮子 @文件路径", symbol: "at", action: .copyBasketAsFileRef),
                .action(title: "打开速选 (⌥⇧W)", symbol: "magnifyingglass", action: .openQuickPicker),
                .action(title: "在 Codex 中打开 (codex://)", symbol: "arrow.up.forward.app", action: .openBasketInCodex),
                .separator,
                .action(title: "清空已捕内容", symbol: "trash", action: .clearBasket),
                .action(title: "折叠胶囊", symbol: "chevron.right.circle", action: .collapseDock),
                .action(title: "关闭贴窗条", symbol: "xmark.circle", action: .disableDock),
            ]
        )

        let missingBoth = PermissionStatus(hasScreenRecording: false, hasAccessibility: false)
        let missingItems = DockBasketMenuPolicy.moreMenuItems(scopeShortLabel: "今日", permissionStatus: missingBoth)
        XCTAssertEqual(
            missingItems.first,
            .action(title: "复制当前会话（今日）", symbol: "doc.on.doc", action: .grabCurrentChat)
        )
        XCTAssertTrue(missingItems.contains(.action(
            title: "打开权限引导（拖入图标授权）…",
            symbol: "hand.draw",
            action: .permission(.openPermissionGuide)
        )))
        XCTAssertTrue(missingItems.contains(.action(
            title: "开启「屏幕录制」权限（必选 · 抓当前屏）",
            symbol: "lock.shield",
            action: .permission(.openScreenRecordingSettings)
        )))
        XCTAssertTrue(missingItems.contains(.action(
            title: "开启「辅助功能」权限（自动上滚抓齐）",
            symbol: "arrow.up.and.down.text.horizontal",
            action: .permission(.openAccessibilitySettings)
        )))
        XCTAssertEqual(
            Array(missingItems.suffix(3)),
            [
                .action(title: "清空已捕内容", symbol: "trash", action: .clearBasket),
                .action(title: "折叠胶囊", symbol: "chevron.right.circle", action: .collapseDock),
                .action(title: "关闭贴窗条", symbol: "xmark.circle", action: .disableDock),
            ]
        )
    }

    // MARK: - 4. Real SwiftUI + AppKit NSHostingView Intrinsic Width Regression Test

    @MainActor
    func testNSHostingViewUnconstrainedWidthNeverTruncatesAcrossStateTransitions() {
        _ = NSApplication.shared

        final class LayoutTestModel: ObservableObject {
            enum Mode {
                case collapsed
                case empty
                case basket(messages: Int, images: Int, files: Int)
                case grabbing(progress: String)
            }
            @Published var mode: Mode = .collapsed
        }

        struct LayoutTestPillView: View {
            @ObservedObject var model: LayoutTestModel
            private static let pillHeight = DockLayoutGeometry.pillHeight

            var body: some View {
                Group {
                    switch model.mode {
                    case .collapsed:
                        Circle()
                            .frame(width: Self.pillHeight, height: Self.pillHeight)
                            .fixedSize()
                    case .empty:
                        expandedShell {
                            HStack(spacing: 7) {
                                Image(systemName: "text.bubble")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .frame(width: 16)
                                HStack(spacing: 0) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "doc.on.doc")
                                        Text(DockCopyStrings.grabCurrentChatButtonTitle)
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.leading, 11)
                                    .padding(.trailing, 9)
                                    .frame(height: 26)

                                    Rectangle().frame(width: 1, height: 14)

                                    HStack(spacing: 3) {
                                        Text("30 条")
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 8.5, weight: .bold))
                                    }
                                    .font(.system(size: 11, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.leading, 7)
                                    .padding(.trailing, 10)
                                    .frame(height: 26)
                                }
                                .fixedSize(horizontal: true, vertical: false)

                                trailingThreeIcons
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    case let .basket(messages, images, files):
                        expandedShell {
                            HStack(spacing: 7) {
                                HStack(spacing: 5) {
                                    Circle().frame(width: 12, height: 12)
                                    Text(DockBasketCopy.pillLabel(messageCount: messages, imageCount: images, fileCount: files))
                                        .font(.system(size: 11.5, weight: .medium))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .fixedSize(horizontal: true, vertical: false)

                                HStack(spacing: 5) {
                                    Image(systemName: "doc.on.doc")
                                    Text(DockCopyStrings.copyToAgentButtonTitle)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 12)
                                .frame(height: 26)
                                .fixedSize(horizontal: true, vertical: false)

                                trailingThreeIcons
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    case let .grabbing(progress):
                        expandedShell {
                            HStack(spacing: 7) {
                                HStack(spacing: 0) {
                                    HStack(spacing: 5) {
                                        Circle().frame(width: 12, height: 12)
                                        Text(progress)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.leading, 11)
                                    .padding(.trailing, 9)
                                    .frame(height: 26)

                                    Rectangle().frame(width: 1, height: 14)

                                    Text("停")
                                        .font(.system(size: 11, weight: .bold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 9)
                                        .frame(height: 26)
                                }
                                .fixedSize(horizontal: true, vertical: false)

                                trailingThreeIcons
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .fixedSize()
            }

            private func expandedShell<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
                HStack(spacing: 7) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 12, height: Self.pillHeight)
                    content()
                }
                .padding(.leading, 6)
                .padding(.trailing, 6)
                .frame(height: Self.pillHeight)
                .fixedSize(horizontal: true, vertical: false)
            }

            private var trailingThreeIcons: some View {
                HStack(spacing: 2) {
                    Color.clear.frame(width: 24, height: 24)
                    Color.clear.frame(width: 24, height: 24)
                    Color.clear.frame(width: 24, height: 24)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }

        // Measure standalone natural single-line widths of the critical texts so we verify zero truncation.
        func naturalWidth<V: View>(of view: V) -> CGFloat {
            let hv = NSHostingView(rootView: view.fixedSize())
            hv.sizingOptions = [.intrinsicContentSize]
            hv.layoutSubtreeIfNeeded()
            return hv.intrinsicContentSize.width
        }

        let longBasketStatus = DockBasketCopy.pillLabel(messageCount: 12, imageCount: 3, fileCount: 0)
        XCTAssertEqual(longBasketStatus, "已捕 12 条 + 3 图")
        let statusNaturalWidth = naturalWidth(
            of: Text(longBasketStatus)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
        )
        let ctaNaturalWidth = naturalWidth(
            of: HStack(spacing: 5) {
                Image(systemName: "doc.on.doc")
                Text(DockCopyStrings.copyToAgentButtonTitle).lineLimit(1)
            }
            .font(.system(size: 11.5, weight: .semibold))
        )

        // Start in the narrowest possible 36x36 collapsed panel (reproducing narrow -> wide transitions).
        let model = LayoutTestModel()
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 36, height: 36),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: LayoutTestPillView(model: model))
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView

        func measureAndApply() -> CGSize {
            hostingView.layoutSubtreeIfNeeded()
            let size = DockLayoutGeometry.normalizedPillSize(
                intrinsicSize: hostingView.intrinsicContentSize,
                fittingSize: hostingView.fittingSize
            )
            let target = NSRect(x: 200, y: 200, width: size.width, height: size.height)
            panel.setFrame(target, display: true, animate: false)
            hostingView.frame = NSRect(origin: .zero, size: size)
            hostingView.layoutSubtreeIfNeeded()
            return size
        }

        // 1. Collapsed orb: exact 36x36
        let collapsedSize = measureAndApply()
        XCTAssertEqual(collapsedSize, CGSize(width: 36, height: 36))

        // 2. Empty state: wider than 220pt
        model.mode = .empty
        let emptySize = measureAndApply()
        XCTAssertGreaterThan(emptySize.width, 220)
        XCTAssertEqual(emptySize.height, 36)

        // 3. Basket with "已捕 12 条 + 3 图" + "复制给 Agent": must fit ALL natural text + fixed chrome with zero truncation.
        // Fixed chrome: outer padding (12) + dragHandle (12) + dot (12) + CTA padding (24) + 3 icons (76) + spacings (5+7+7+7=26) = 162pt.
        let minimumExpectedBasketWidth = statusNaturalWidth + ctaNaturalWidth + 160
        model.mode = .basket(messages: 12, images: 3, files: 0)
        let basketSize = measureAndApply()
        XCTAssertGreaterThanOrEqual(
            basketSize.width,
            floor(minimumExpectedBasketWidth),
            "Basket pill width (\(basketSize.width)) must accommodate full '\(longBasketStatus)' (\(statusNaturalWidth)) + '\(DockCopyStrings.copyToAgentButtonTitle)' (\(ctaNaturalWidth)) + chrome without truncation"
        )
        XCTAssertEqual(panel.frame.size, basketSize)

        // 4. Collapse back to 36x36 (verifies shrinking cleanly from wide state)
        model.mode = .collapsed
        let recollapsedSize = measureAndApply()
        XCTAssertEqual(recollapsedSize, CGSize(width: 36, height: 36))

        // 5. Expand directly from 36x36 -> wide basket state (must NOT clamp to 36pt!)
        model.mode = .basket(messages: 12, images: 3, files: 0)
        let reexpandedBasketSize = measureAndApply()
        XCTAssertEqual(reexpandedBasketSize, basketSize)

        // 6. Backfill grabbing progress state fits full progress text
        let progressText = "上滚 42/100 条"
        let progressNaturalWidth = naturalWidth(
            of: Text(progressText)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
        )
        model.mode = .grabbing(progress: progressText)
        let grabbingSize = measureAndApply()
        XCTAssertGreaterThanOrEqual(grabbingSize.width, floor(progressNaturalWidth + 130))
        XCTAssertEqual(grabbingSize.height, 36)
    }
}
