import AppKit
import CoreGraphics
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

final class WeChatFrameRecognizerTests: XCTestCase {

    // MARK: - Synthetic macOS WeChat 4.2.1 Window Renderer (Retina 2x)

    private struct MockTheme {
        let sidebarBG: NSColor
        let canvasBG: NSColor
        let headerLine: NSColor
        let inputLine: NSColor
        let peerBubbleBG: NSColor
        let selfBubbleBG: NSColor
        let headerText: NSColor
        let peerText: NSColor
        let selfText: NSColor
        let mutedText: NSColor

        /// Exact RGB palette measured on live macOS WeChat 4.2.1 Light Mode.
        static let wechat421Light = MockTheme(
            sidebarBG: NSColor(srgbRed: 230 / 255.0, green: 230 / 255.0, blue: 232 / 255.0, alpha: 1),
            canvasBG: NSColor(srgbRed: 250 / 255.0, green: 250 / 255.0, blue: 250 / 255.0, alpha: 1),
            headerLine: NSColor(srgbRed: 238 / 255.0, green: 238 / 255.0, blue: 238 / 255.0, alpha: 1),
            inputLine: NSColor(srgbRed: 224 / 255.0, green: 224 / 255.0, blue: 224 / 255.0, alpha: 1),
            peerBubbleBG: NSColor(srgbRed: 238 / 255.0, green: 238 / 255.0, blue: 240 / 255.0, alpha: 1),
            selfBubbleBG: NSColor(srgbRed: 157 / 255.0, green: 242 / 255.0, blue: 159 / 255.0, alpha: 1),
            headerText: NSColor(srgbRed: 26 / 255.0, green: 26 / 255.0, blue: 27 / 255.0, alpha: 1),
            peerText: NSColor(srgbRed: 24 / 255.0, green: 24 / 255.0, blue: 24 / 255.0, alpha: 1),
            selfText: NSColor(srgbRed: 20 / 255.0, green: 20 / 255.0, blue: 20 / 255.0, alpha: 1),
            mutedText: NSColor(srgbRed: 145 / 255.0, green: 145 / 255.0, blue: 148 / 255.0, alpha: 1)
        )

        /// macOS WeChat 4.x Dark Mode palette.
        static let wechat421Dark = MockTheme(
            sidebarBG: NSColor(srgbRed: 34 / 255.0, green: 34 / 255.0, blue: 36 / 255.0, alpha: 1),
            canvasBG: NSColor(srgbRed: 25 / 255.0, green: 25 / 255.0, blue: 25 / 255.0, alpha: 1),
            headerLine: NSColor(srgbRed: 46 / 255.0, green: 46 / 255.0, blue: 48 / 255.0, alpha: 1),
            inputLine: NSColor(srgbRed: 46 / 255.0, green: 46 / 255.0, blue: 48 / 255.0, alpha: 1),
            peerBubbleBG: NSColor(srgbRed: 46 / 255.0, green: 46 / 255.0, blue: 48 / 255.0, alpha: 1),
            selfBubbleBG: NSColor(srgbRed: 45 / 255.0, green: 162 / 255.0, blue: 78 / 255.0, alpha: 1),
            headerText: NSColor(srgbRed: 236 / 255.0, green: 236 / 255.0, blue: 238 / 255.0, alpha: 1),
            peerText: NSColor(srgbRed: 235 / 255.0, green: 235 / 255.0, blue: 237 / 255.0, alpha: 1),
            selfText: NSColor(srgbRed: 18 / 255.0, green: 18 / 255.0, blue: 18 / 255.0, alpha: 1),
            mutedText: NSColor(srgbRed: 138 / 255.0, green: 138 / 255.0, blue: 142 / 255.0, alpha: 1)
        )
    }

    private enum MockItem {
        case timeDivider(String)
        case peerBubble(sender: String?, text: String)
        case selfBubble(String)
        case imageThumbnail(rightAligned: Bool, bg: NSColor, fg: NSColor, embeddedLines: [String])
        case plainCanvasLine(String)
    }

    /// Renders a 2x Retina CGImage of a mock macOS WeChat 4.2.1 window (1200x800pt -> 2400x1600px).
    private func renderWeChatWindow(
        title: String,
        theme: MockTheme,
        items: [MockItem],
        logicalWidth: CGFloat = 1200,
        logicalHeight: CGFloat = 800,
        sidebarWidth: CGFloat = 300,
        headerHeight: CGFloat = 66,
        inputHeight: CGFloat = 185,
        inputDraftText: String? = nil
    ) -> CGImage {
        let scale: CGFloat = 2
        let pixW = Int(logicalWidth * scale)
        let pixH = Int(logicalHeight * scale)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixW,
            pixelsHigh: pixH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = NSSize(width: logicalWidth, height: logicalHeight)

        NSGraphicsContext.saveGraphicsState()
        let gfx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = gfx

        // Flip helper: convert top-down logical pt rect to AppKit bottom-up coordinates.
        func topRect(_ x: CGFloat, _ yTop: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
            NSRect(x: x, y: logicalHeight - yTop - h, width: w, height: h)
        }

        // 1. Sidebar & chat pane canvas
        theme.sidebarBG.setFill()
        topRect(0, 0, sidebarWidth, logicalHeight).fill()

        theme.canvasBG.setFill()
        topRect(sidebarWidth, 0, logicalWidth - sidebarWidth, logicalHeight).fill()

        // 2. Header hairline (1pt = 2px) & header title (starts 16pt right of sidebar border, matching live WeChat 4.2.1!)
        theme.headerLine.setFill()
        topRect(sidebarWidth, headerHeight, logicalWidth - sidebarWidth, 1.5).fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: theme.headerText,
        ]
        let titleSize = (title as NSString).size(withAttributes: titleAttrs)
        (title as NSString).draw(
            in: topRect(sidebarWidth + 16, (headerHeight - titleSize.height) / 2, titleSize.width + 8, titleSize.height + 2),
            withAttributes: titleAttrs
        )

        // 3. Bottom input-box hairline & optional draft text (should NEVER be captured as chat messages!)
        let inputTop = logicalHeight - inputHeight
        theme.inputLine.setFill()
        topRect(sidebarWidth, inputTop, logicalWidth - sidebarWidth, 1.5).fill()
        if let draft = inputDraftText {
            let draftAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14),
                .foregroundColor: theme.peerText,
            ]
            (draft as NSString).draw(
                in: topRect(sidebarWidth + 24, inputTop + 44, 420, 26),
                withAttributes: draftAttrs
            )
        }

        // 4. Draw chat items from top to bottom inside chat pane
        let paneX = sidebarWidth
        let paneW = logicalWidth - sidebarWidth
        var cursorY = headerHeight + 18

        let bodyFont = NSFont.systemFont(ofSize: 14.5)
        let senderFont = NSFont.systemFont(ofSize: 11.5)
        let timeFont = NSFont.systemFont(ofSize: 12)

        for item in items {
            switch item {
            case .timeDivider(let label):
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: timeFont,
                    .foregroundColor: theme.mutedText,
                ]
                let sz = (label as NSString).size(withAttributes: attrs)
                (label as NSString).draw(
                    in: topRect(paneX + (paneW - sz.width) / 2, cursorY, sz.width + 6, sz.height + 2),
                    withAttributes: attrs
                )
                cursorY += sz.height + 18

            case .peerBubble(let sender, let text):
                // Peer avatar square on far left
                let avatarRect = topRect(paneX + 20, cursorY, 34, 34)
                NSColor(srgbRed: 0.35, green: 0.55, blue: 0.78, alpha: 1).setFill()
                NSBezierPath(roundedRect: avatarRect, xRadius: 5, yRadius: 5).fill()

                let bubbleLeft = paneX + 66
                if let sender {
                    let sAttrs: [NSAttributedString.Key: Any] = [
                        .font: senderFont,
                        .foregroundColor: theme.mutedText,
                    ]
                    let sSz = (sender as NSString).size(withAttributes: sAttrs)
                    (sender as NSString).draw(
                        in: topRect(bubbleLeft + 2, cursorY, sSz.width + 6, sSz.height + 2),
                        withAttributes: sAttrs
                    )
                    cursorY += sSz.height + 6
                }

                let tAttrs: [NSAttributedString.Key: Any] = [
                    .font: bodyFont,
                    .foregroundColor: theme.peerText,
                ]
                let tSz = (text as NSString).size(withAttributes: tAttrs)
                let padX: CGFloat = 14
                let padY: CGFloat = 10
                let bW = tSz.width + padX * 2
                let bH = tSz.height + padY * 2
                theme.peerBubbleBG.setFill()
                NSBezierPath(roundedRect: topRect(bubbleLeft, cursorY, bW, bH), xRadius: 6, yRadius: 6).fill()
                (text as NSString).draw(
                    in: topRect(bubbleLeft + padX, cursorY + padY, tSz.width + 4, tSz.height + 2),
                    withAttributes: tAttrs
                )
                cursorY += bH + 14

            case .selfBubble(let text):
                let avatarRect = topRect(paneX + paneW - 54, cursorY, 34, 34)
                NSColor(srgbRed: 0.25, green: 0.45, blue: 0.65, alpha: 1).setFill()
                NSBezierPath(roundedRect: avatarRect, xRadius: 5, yRadius: 5).fill()

                let tAttrs: [NSAttributedString.Key: Any] = [
                    .font: bodyFont,
                    .foregroundColor: theme.selfText,
                ]
                let tSz = (text as NSString).size(withAttributes: tAttrs)
                let padX: CGFloat = 14
                let padY: CGFloat = 10
                let bW = tSz.width + padX * 2
                let bH = tSz.height + padY * 2
                let bubbleLeft = paneX + paneW - 66 - bW
                theme.selfBubbleBG.setFill()
                NSBezierPath(roundedRect: topRect(bubbleLeft, cursorY, bW, bH), xRadius: 6, yRadius: 6).fill()
                (text as NSString).draw(
                    in: topRect(bubbleLeft + padX, cursorY + padY, tSz.width + 4, tSz.height + 2),
                    withAttributes: tAttrs
                )
                cursorY += bH + 14

            case .imageThumbnail(let rightAligned, let bg, let fg, let embeddedLines):
                let thumbW: CGFloat = 240
                let thumbH: CGFloat = 110
                let thumbX = rightAligned ? (paneX + paneW - 66 - thumbW) : (paneX + 66)
                bg.setFill()
                NSBezierPath(roundedRect: topRect(thumbX, cursorY, thumbW, thumbH), xRadius: 6, yRadius: 6).fill()
                let imgFont = NSFont.systemFont(ofSize: 12)
                var iy = cursorY + 18
                for line in embeddedLines {
                    let attrs: [NSAttributedString.Key: Any] = [.font: imgFont, .foregroundColor: fg]
                    let sz = (line as NSString).size(withAttributes: attrs)
                    (line as NSString).draw(in: topRect(thumbX + 18, iy, sz.width + 8, sz.height + 2), withAttributes: attrs)
                    iy += sz.height + 10
                }
                cursorY += thumbH + 16

            case .plainCanvasLine(let text):
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: bodyFont,
                    .foregroundColor: theme.peerText,
                ]
                let sz = (text as NSString).size(withAttributes: attrs)
                (text as NSString).draw(
                    in: topRect(paneX + 80, cursorY, sz.width + 8, sz.height + 2),
                    withAttributes: attrs
                )
                cursorY += sz.height + 16
            }
        }

        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    // MARK: - Tests

    func testTodoSingleMemberGroupIgnoresDarkScreenshotThumbnailAndPreservesGreenBubbles() throws {
        let img = renderWeChatWindow(
            title: "todo (1)",
            theme: .wechat421Light,
            items: [
                .imageThumbnail(
                    rightAligned: true,
                    bg: NSColor(srgbRed: 28 / 255.0, green: 30 / 255.0, blue: 35 / 255.0, alpha: 1),
                    fg: NSColor(srgbRed: 210 / 255.0, green: 212 / 255.0, blue: 218 / 255.0, alpha: 1),
                    embeddedLines: ["订单已上线。", "点击查看运行状态"]
                ),
                .selfBubble("重构发布流程并补充自动化测试"),
                .timeDivider("9/8 17:57"),
                .selfBubble("确认今日核心指标数据"),
                .selfBubble("周五前提交架构评审稿"),
            ],
            inputDraftText: "输入框里的草稿不应该被抓取"
        )

        let recognizer = WeChatFrameRecognizer()
        let geo = recognizer.inspectGeometryAndHash(cgImage: img, windowFrameWidth: 1200, windowTitle: "微信")
        let frame = try XCTUnwrap(recognizer.recognizeFrame(
            cgImage: img,
            paneLeft: geo.paneLeft,
            headerBottom: geo.headerBottom,
            inputFloor: geo.inputFloor,
            frameHash: geo.frameHash,
            windowTitleHint: nil,
            fallbackSessionTitle: nil
        ))

        XCTAssertEqual(frame.title, "todo")
        XCTAssertFalse(frame.isGroup, "1-person group (1) should not be treated as multi-member group with 群成员")

        let allText = frame.bubbles.map(\.text).joined(separator: "\n")
        XCTAssertFalse(allText.contains("订单已上线"), "Dark screenshot thumbnail text must not be OCR'd as a chat message")
        XCTAssertFalse(allText.contains("点击查看运行状态"), "Dark screenshot thumbnail text must not be OCR'd as a chat message")
        XCTAssertFalse(allText.contains("草稿不应该被抓取"), "Input box draft must not leak into chat bubbles")
        XCTAssertFalse(allText.contains("9/8 17:57"), "Centered timestamp divider must not be emitted as a message body")

        XCTAssertEqual(frame.bubbles.count, 3, "Expected exactly 3 green self bubbles, got: \(frame.bubbles.map { "\($0.side):\($0.text)" })")
        XCTAssertTrue(frame.bubbles.allSatisfy { $0.side == .selfUser && $0.isGreen })
        XCTAssertEqual(frame.bubbles[1].timeLabel, "9/8 17:57")

        let stitcher = TimelineStitcher()
        let refDate = ISO8601DateFormatter().date(from: "2026-12-20T07:00:00Z")!
        let canonical = frame.bubbles.map { b -> CapturedBubble in
            var copy = b
            copy.timeLabel = MarkdownExporter.resolveCanonicalTimeLabel(b.timeLabel, referenceDate: refDate)
            return copy
        }
        stitcher.ingestFrame(title: frame.title, isGroup: frame.isGroup, bubbles: canonical)
        let draft = stitcher.buildDraft(source: .ambientOCR)
        let (bundle, _) = CodexDeliveryHelper.formatClipboardBundle(
            title: draft.title,
            messages: draft.messages,
            archiveFileURL: URL(fileURLWithPath: "/tmp/todo.md")
        )
        XCTAssertFalse(bundle.contains("群成员:"), "Clipboard bundle must not fabricate 群成员 in todo (1): \(bundle)")
        XCTAssertTrue(bundle.contains("--- 2026-09-08 17:57 ---"), "Canonicalized 9/8 17:57 divider missing: \(bundle)")
        XCTAssertTrue(bundle.contains("我: 重构发布流程并补充自动化测试"))
    }

    func testWeChat421LightModeGroupChatSeparatesPeerBubblesAndSenderNames() throws {
        let img = renderWeChatWindow(
            title: "产品研发群 (8)",
            theme: .wechat421Light,
            items: [
                // Sits near the top right below the 66pt header bar — must NOT be mistaken for the header title!
                .peerBubble(sender: "张明", text: "https://example.com/spec"),
                // Short punctuation-free peer bubble immediately followed by another peer bubble — must stay TWO separate bubbles, NEVER treated as a sender label!
                .peerBubble(sender: nil, text: "下午三点同步接口方案"),
                .peerBubble(sender: nil, text: "我先发一份草稿到群里"),
                .selfBubble("好的收到我马上看"),
                .peerBubble(sender: "李华", text: "接口文档已更新请查收"),
            ]
        )

        let recognizer = WeChatFrameRecognizer()
        let geo = recognizer.inspectGeometryAndHash(cgImage: img, windowFrameWidth: 1200, windowTitle: "微信")
        let frame = try XCTUnwrap(recognizer.recognizeFrame(
            cgImage: img,
            paneLeft: geo.paneLeft,
            headerBottom: geo.headerBottom,
            inputFloor: geo.inputFloor,
            frameHash: geo.frameHash,
            windowTitleHint: nil,
            fallbackSessionTitle: nil
        ))

        XCTAssertEqual(frame.title, "产品研发群")
        XCTAssertTrue(frame.isGroup)
        XCTAssertEqual(frame.bubbles.count, 5, "Expected 5 distinct bubbles, got: \(frame.bubbles.map { "[\($0.side)|\($0.senderLabel ?? "-")] \($0.text)" })")

        XCTAssertEqual(frame.bubbles[0].senderLabel, "张明")
        XCTAssertTrue(frame.bubbles[0].text.contains("example.com/spec"))

        XCTAssertEqual(frame.bubbles[1].side, .peer)
        XCTAssertEqual(frame.bubbles[1].text, "下午三点同步接口方案")

        XCTAssertEqual(frame.bubbles[2].side, .peer)
        XCTAssertNil(frame.bubbles[2].senderLabel, "Previous bubble inside #EEEEF0 must never become next bubble's senderLabel")
        XCTAssertEqual(frame.bubbles[2].text, "我先发一份草稿到群里")

        XCTAssertEqual(frame.bubbles[3].side, .selfUser)
        XCTAssertTrue(frame.bubbles[3].isGreen)

        XCTAssertEqual(frame.bubbles[4].side, .peer)
        XCTAssertEqual(frame.bubbles[4].senderLabel, "李华")
        XCTAssertEqual(frame.bubbles[4].text, "接口文档已更新请查收")
    }

    func testDarkModeWeChatChatHeaderPrecisionAndBrightThumbnailRejection() throws {
        let img = renderWeChatWindow(
            title: "SlnTeam (5)",
            theme: .wechat421Dark,
            items: [
                .timeDivider("昨天 14:20"),
                .peerBubble(sender: "Alex", text: "明早十点评审新版本"),
                // Place bright screenshot thumbnail right in the middle of the chat viewport so it tests
                // Dark Mode surface rejection rather than top-edge cropping.
                .imageThumbnail(
                    rightAligned: false,
                    bg: NSColor(srgbRed: 235 / 255.0, green: 236 / 255.0, blue: 240 / 255.0, alpha: 1),
                    fg: NSColor(srgbRed: 25 / 255.0, green: 25 / 255.0, blue: 28 / 255.0, alpha: 1),
                    embeddedLines: ["亮色截图里的按钮文字"]
                ),
                .selfBubble("没问题我会准时参加"),
            ]
        )

        let recognizer = WeChatFrameRecognizer()
        let geo = recognizer.inspectGeometryAndHash(cgImage: img, windowFrameWidth: 1200, windowTitle: "微信")
        let frame = try XCTUnwrap(recognizer.recognizeFrame(
            cgImage: img,
            paneLeft: geo.paneLeft,
            headerBottom: geo.headerBottom,
            inputFloor: geo.inputFloor,
            frameHash: geo.frameHash,
            windowTitleHint: nil,
            fallbackSessionTitle: nil
        ))

        XCTAssertEqual(frame.title, "SlnTeam", "Header first character must not be clipped by paneLeft")
        XCTAssertTrue(frame.isGroup)
        let joined = frame.bubbles.map(\.text).joined(separator: "\n")
        XCTAssertFalse(joined.contains("亮色截图里的按钮文字"), "Bright image thumbnail must be rejected in Dark Mode")
        XCTAssertEqual(frame.bubbles.count, 2, "Expected 2 real messages, got: \(frame.bubbles.map { "[\($0.side)|\($0.senderLabel ?? "-")] \($0.text)" })")
        XCTAssertEqual(frame.bubbles[0].senderLabel, "Alex")
        XCTAssertEqual(frame.bubbles[0].timeLabel, "昨天 14:20")
        XCTAssertEqual(frame.bubbles[1].side, .selfUser)
    }

    func testNonChatPlainCanvasPageProducesNoBubbles() throws {
        let img = renderWeChatWindow(
            title: "说明文档",
            theme: .wechat421Light,
            items: [
                .plainCanvasLine("这是一段没有气泡背景的纯页面文本"),
                .plainCanvasLine("用于模拟文章详情或搜索结果列表"),
                .plainCanvasLine("第三行普通列表项文字"),
                .plainCanvasLine("第四行普通列表项文字"),
            ]
        )
        let recognizer = WeChatFrameRecognizer()
        let geo = recognizer.inspectGeometryAndHash(cgImage: img, windowFrameWidth: 1200, windowTitle: "微信")
        let frame = try recognizer.recognizeFrame(
            cgImage: img,
            paneLeft: geo.paneLeft,
            headerBottom: geo.headerBottom,
            inputFloor: geo.inputFloor,
            frameHash: geo.frameHash
        )
        XCTAssertNil(frame, "Non-chat canvas page without chat bubbles must produce nil frame")
    }

    func testMixedScriptGroupTitleTallAndWideDisplayPreservesSendersTimestampsAndShortReplies() throws {
        // Tall 1300pt + wide 1800pt window with mixed-script title & tech messages (where Vision returns conf=0.30).
        let img = renderWeChatWindow(
            title: "Codex 内测群 (23)",
            theme: .wechat421Light,
            items: [
                .timeDivider("9/8 17:57"),
                .peerBubble(sender: "张明", text: "PR #128 已合并"),
                .selfBubble("收到"),
            ],
            logicalWidth: 1800,
            logicalHeight: 1300,
            sidebarWidth: 340,
            headerHeight: 66,
            inputHeight: 200
        )
        let recognizer = WeChatFrameRecognizer()
        let geo = recognizer.inspectGeometryAndHash(
            cgImage: img,
            windowFrameWidth: 1800,
            windowFrameHeight: 1300,
            windowTitle: "微信"
        )
        let frame = try XCTUnwrap(recognizer.recognizeFrame(
            cgImage: img,
            paneLeft: geo.paneLeft,
            headerBottom: geo.headerBottom,
            inputFloor: geo.inputFloor,
            frameHash: geo.frameHash,
            windowTitleHint: nil,
            fallbackSessionTitle: nil,
            windowFrameSize: CGSize(width: 1800, height: 1300)
        ))
        XCTAssertTrue(frame.title.contains("Codex"), "Mixed-script group title must not be dropped by conf threshold: \(frame.title)")
        XCTAssertTrue(frame.isGroup)
        XCTAssertEqual(frame.bubbles.count, 2, "Expected 2 bubbles on 1800x1300 display, got: \(frame.bubbles)")
        XCTAssertEqual(frame.bubbles[0].senderLabel, "张明")
        XCTAssertEqual(frame.bubbles[0].timeLabel, "9/8 17:57")
        XCTAssertEqual(frame.bubbles[1].side, .selfUser)
        XCTAssertEqual(frame.bubbles[1].text, "收到")
    }

    func testLargePeerBubbleAndStandalonePopoutWindowAndWhiteCards() throws {
        // 1. Standalone popped-out window (width=760 >= 680, NO sidebar, non-generic window title)
        let popoutImg = renderWeChatWindow(
            title: "架构设计组",
            theme: .wechat421Light,
            items: [
                .peerBubble(sender: nil, text: "独立弹窗左侧文字不能被裁切"),
                .selfBubble("确认独立弹窗正常识别"),
            ],
            logicalWidth: 760,
            logicalHeight: 700,
            sidebarWidth: 0,
            headerHeight: 64,
            inputHeight: 170
        )
        let recognizer = WeChatFrameRecognizer()
        let popGeo = recognizer.inspectGeometryAndHash(
            cgImage: popoutImg,
            windowFrameWidth: 760,
            windowFrameHeight: 700,
            windowTitle: "架构设计组"
        )
        XCTAssertLessThan(popGeo.paneLeft, 0.05, "Pop-out window without sidebar must not crop left 22-38%: \(popGeo.paneLeft)")
        let popFrame = try XCTUnwrap(recognizer.recognizeFrame(
            cgImage: popoutImg,
            paneLeft: popGeo.paneLeft,
            headerBottom: popGeo.headerBottom,
            inputFloor: popGeo.inputFloor,
            frameHash: popGeo.frameHash,
            windowTitleHint: "架构设计组",
            fallbackSessionTitle: nil,
            windowFrameSize: CGSize(width: 760, height: 700)
        ))
        XCTAssertEqual(popFrame.bubbles.count, 2)
        XCTAssertEqual(popFrame.bubbles[0].text, "独立弹窗左侧文字不能被裁切")

        // 2. Huge peer bubble (>50% area) does NOT hijack canvasLuma, and white #FFFFFF right-aligned card stays selfUser
        let scale: CGFloat = 2
        let logW: CGFloat = 1000, logH: CGFloat = 700
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(logW * scale), pixelsHigh: Int(logH * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.size = NSSize(width: logW, height: logH)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
        func topRect(_ x: CGFloat, _ yTop: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
            NSRect(x: x, y: logH - yTop - h, width: w, height: h)
        }
        MockTheme.wechat421Light.canvasBG.setFill()
        topRect(0, 0, logW, logH).fill()
        MockTheme.wechat421Light.headerLine.setFill()
        topRect(0, 64, logW, 1.5).fill()
        MockTheme.wechat421Light.inputLine.setFill()
        topRect(0, logH - 150, logW, 1.5).fill()
        ("设计评审" as NSString).draw(in: topRect(20, 22, 200, 26), withAttributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: MockTheme.wechat421Light.headerText,
        ])
        // Giant #EEEEF0 peer bubble covering ~60% of the chat pane area!
        MockTheme.wechat421Light.peerBubbleBG.setFill()
        NSBezierPath(roundedRect: topRect(66, 86, 760, 320), xRadius: 6, yRadius: 6).fill()
        ("第一段很长的背景说明文字用于覆盖超过一半聊天画布面积" as NSString).draw(
            in: topRect(84, 108, 720, 26),
            withAttributes: [.font: NSFont.systemFont(ofSize: 14.5), .foregroundColor: MockTheme.wechat421Light.peerText]
        )
        // Right-aligned 2-line white #FFFFFF self-sent link card
        NSColor.white.setFill()
        NSBezierPath(roundedRect: topRect(610, 428, 320, 74), xRadius: 6, yRadius: 6).fill()
        ("架构设计文档链接卡片第一行" as NSString).draw(
            in: topRect(626, 440, 288, 22),
            withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: MockTheme.wechat421Light.peerText]
        )
        ("卡片摘要说明文字第二行" as NSString).draw(
            in: topRect(626, 466, 288, 22),
            withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: MockTheme.wechat421Light.peerText]
        )
        NSGraphicsContext.restoreGraphicsState()

        let cardCG = rep.cgImage!
        let cardGeo = recognizer.inspectGeometryAndHash(
            cgImage: cardCG, windowFrameWidth: logW, windowFrameHeight: logH, windowTitle: "设计评审"
        )
        let cardFrame = try XCTUnwrap(recognizer.recognizeFrame(
            cgImage: cardCG,
            paneLeft: cardGeo.paneLeft,
            headerBottom: cardGeo.headerBottom,
            inputFloor: cardGeo.inputFloor,
            frameHash: cardGeo.frameHash,
            windowTitleHint: "设计评审",
            fallbackSessionTitle: nil,
            windowFrameSize: CGSize(width: logW, height: logH)
        ))
        XCTAssertEqual(cardFrame.bubbles.count, 2, "Expected giant peer bubble + single merged white self card, got: \(cardFrame.bubbles)")
        XCTAssertEqual(cardFrame.bubbles[0].side, .peer)
        XCTAssertEqual(cardFrame.bubbles[1].side, .selfUser, "Right-aligned white card must remain selfUser")
        XCTAssertTrue(cardFrame.bubbles[1].text.contains("架构设计文档链接卡片第一行"))
        XCTAssertTrue(cardFrame.bubbles[1].text.contains("卡片摘要说明文字第二行"))
    }

    func testCanonicalTimeLabelAndOCRTitleGuards() {
        let ref = ISO8601DateFormatter().date(from: "2026-12-20T07:00:00Z")!
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("9/8 17:57", referenceDate: ref), "2026-09-08 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("12/25 09:05", referenceDate: ref), "2025-12-25 09:05")
        // Next-day message (+23h) rolls back to previous year instead of staying in the future
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("12/21 06:00", referenceDate: ref), "2025-12-21 06:00")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2026/9/8 17:57", referenceDate: ref), "2026-09-08 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2026-09-08 17:57:30", referenceDate: ref), "2026-09-08 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("9月8日 17:57", referenceDate: ref), "2026-09-08 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2026年9月8日 17:57", referenceDate: ref), "2026-09-08 17:57")
        // Leap day resolves to previous valid leap year (2024), never invalid 2026-02-29
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2/29 17:57", referenceDate: ref), "2024-02-29 17:57")
        // Invalid calendar dates & spaceless OCR are preserved unchanged rather than silently corrupted
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2/30 17:57", referenceDate: ref), "2/30 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2026-99-99 25:99", referenceDate: ref), "2026-99-99 25:99")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("12/115:30", referenceDate: ref), "12/115:30")
        // Weekday relative date (2026-12-20 is Sunday -> Friday is 2026-12-18)
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("星期五 10:30", referenceDate: ref), "2026-12-18 10:30")

        // URLs & timestamps rejected as titles, while bare-domain group/contact names are preserved
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("httos://www.screenmd.app/", fromOCR: true))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("www.example.com", fromOCR: true))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("docs.github.com/en", fromOCR: true))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("9/8 17:57", fromOCR: true))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("todo (1)", fromOCR: true))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("SlnTeam (5)", fromOCR: true))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("rawmemory.app (6)", fromOCR: true))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("AI.dev", fromOCR: false))
    }
}
