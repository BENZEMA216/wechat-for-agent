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

    func testLightModeMultiColorScreenshotInsideChatIsFilteredOnBothSidesWhilePreservingLinkCard() throws {
        // Synthesizes a light-mode UI screenshot (with a light-gray header, green banner, mint gradient,
        // dark sub-panel, and gray footer — mimicking a screenshot of WeChat/QuickPicker sent in chat)
        // embedded both left-aligned and right-aligned inside a WeChat 4.2.1 Light Mode chat.
        for rightAlignThumb in [false, true] {
            let scale: CGFloat = 2
            let logW: CGFloat = 1200, logH: CGFloat = 860
            let sidebarW: CGFloat = 300, headerH: CGFloat = 66, inputH: CGFloat = 180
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

            MockTheme.wechat421Light.sidebarBG.setFill()
            topRect(0, 0, sidebarW, logH).fill()
            MockTheme.wechat421Light.canvasBG.setFill()
            topRect(sidebarW, 0, logW - sidebarW, logH).fill()
            MockTheme.wechat421Light.headerLine.setFill()
            topRect(sidebarW, headerH, logW - sidebarW, 1.5).fill()
            MockTheme.wechat421Light.inputLine.setFill()
            topRect(sidebarW, logH - inputH, logW - sidebarW, 1.5).fill()
            ("联调测试" as NSString).draw(in: topRect(sidebarW + 16, 22, 200, 26), withAttributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: MockTheme.wechat421Light.headerText,
            ])

            let paneX = sidebarW, paneW = logW - sidebarW
            var y = headerH + 18
            let bodyFont = NSFont.systemFont(ofSize: 14.5)

            func drawSelf(_ text: String) {
                let attrs: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: MockTheme.wechat421Light.selfText]
                let sz = (text as NSString).size(withAttributes: attrs)
                let bW = sz.width + 28, bH = sz.height + 20
                let bx = paneX + paneW - 66 - bW
                MockTheme.wechat421Light.selfBubbleBG.setFill()
                NSBezierPath(roundedRect: topRect(bx, y, bW, bH), xRadius: 6, yRadius: 6).fill()
                (text as NSString).draw(in: topRect(bx + 14, y + 10, sz.width + 4, sz.height + 2), withAttributes: attrs)
                y += bH + 14
            }
            func drawPeer(_ text: String) {
                let attrs: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: MockTheme.wechat421Light.peerText]
                let sz = (text as NSString).size(withAttributes: attrs)
                let bW = sz.width + 28, bH = sz.height + 20
                let bx = paneX + 66
                MockTheme.wechat421Light.peerBubbleBG.setFill()
                NSBezierPath(roundedRect: topRect(bx, y, bW, bH), xRadius: 6, yRadius: 6).fill()
                (text as NSString).draw(in: topRect(bx + 14, y + 10, sz.width + 4, sz.height + 2), withAttributes: attrs)
                y += bH + 14
            }

            drawSelf("在线吗")
            drawPeer("在的请说")

            // Legitimate #FFFFFF link card with a colorful 42x42 icon on the right (MUST be preserved!)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: topRect(paneX + 66, y, 250, 74), xRadius: 6, yRadius: 6).fill()
            ("技术方案评审文档标题" as NSString).draw(
                in: topRect(paneX + 80, y + 12, 175, 22),
                withAttributes: [.font: NSFont.systemFont(ofSize: 13.5), .foregroundColor: NSColor.black]
            )
            ("点击查看详细接口设计" as NSString).draw(
                in: topRect(paneX + 80, y + 38, 175, 20),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.darkGray]
            )
            NSColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(paneX + 66 + 196, y + 20, 42, 42), xRadius: 4, yRadius: 4).fill()
            y += 88

            // Synthetic light-mode multi-color UI screenshot thumbnail (MUST be 100% filtered out!)
            let thumbW: CGFloat = 280, thumbH: CGFloat = 195
            let thumbX = rightAlignThumb ? (paneX + paneW - 66 - thumbW) : (paneX + 66)
            // Outer light gray frame
            NSColor(srgbRed: 236 / 255.0, green: 237 / 255.0, blue: 239 / 255.0, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(thumbX, y, thumbW, thumbH), xRadius: 6, yRadius: 6).fill()
            // Top search bar inside screenshot (light gray)
            ("搜索微信会话 50条 100条" as NSString).draw(
                in: topRect(thumbX + 12, y + 10, 220, 16),
                withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.darkGray]
            )
            // Bright green selected row inside screenshot (would previously fool isGreenBubble!)
            NSColor(srgbRed: 22 / 255.0, green: 160 / 255.0, blue: 98 / 255.0, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(thumbX + 10, y + 36, thumbW - 20, 38), xRadius: 4, yRadius: 4).fill()
            ("群成员: 截图里的伪消息" as NSString).draw(
                in: topRect(thumbX + 20, y + 46, 210, 16),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white]
            )
            // Mint-tinted lower panel + nested light-green mini bubble + dark corner box
            NSColor(srgbRed: 210 / 255.0, green: 238 / 255.0, blue: 218 / 255.0, alpha: 1).setFill()
            topRect(thumbX + 10, y + 82, 160, 72).fill()
            NSColor(srgbRed: 30 / 255.0, green: 32 / 255.0, blue: 38 / 255.0, alpha: 1).setFill()
            topRect(thumbX + 178, y + 82, 92, 34).fill()
            MockTheme.wechat421Light.selfBubbleBG.setFill()
            NSBezierPath(roundedRect: topRect(thumbX + 178, y + 122, 92, 30), xRadius: 4, yRadius: 4).fill()
            ("缩略图绿气泡" as NSString).draw(
                in: topRect(thumbX + 184, y + 130, 80, 14),
                withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black]
            )
            // Light gray footer inside screenshot (#EEEEF0-like!)
            NSColor(srgbRed: 238 / 255.0, green: 238 / 255.0, blue: 240 / 255.0, alpha: 1).setFill()
            topRect(thumbX + 8, y + 162, thumbW - 16, 26).fill()
            ("截图底部状态栏文字" as NSString).draw(
                in: topRect(thumbX + 16, y + 168, 180, 14),
                withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.darkGray]
            )
            y += thumbH + 14

            drawPeer("这张截图不应该被识别成文字")
            NSGraphicsContext.restoreGraphicsState()

            let cg = rep.cgImage!
            let rec = WeChatFrameRecognizer()
            let geo = rec.inspectGeometryAndHash(cgImage: cg, windowFrameWidth: logW, windowFrameHeight: logH, windowTitle: "微信")
            let frame = try XCTUnwrap(rec.recognizeFrame(
                cgImage: cg,
                paneLeft: geo.paneLeft,
                headerBottom: geo.headerBottom,
                inputFloor: geo.inputFloor,
                frameHash: geo.frameHash,
                windowTitleHint: nil,
                fallbackSessionTitle: nil,
                windowFrameSize: CGSize(width: logW, height: logH)
            ))

            let joined = frame.bubbles.map(\.text).joined(separator: "\n")
            XCTAssertFalse(joined.contains("截图里的伪消息"), "rightAlign=\(rightAlignThumb) leaked green banner from screenshot: \(joined)")
            XCTAssertFalse(joined.contains("缩略图绿气泡"), "rightAlign=\(rightAlignThumb) leaked nested green bubble from screenshot: \(joined)")
            XCTAssertFalse(joined.contains("截图底部状态栏"), "rightAlign=\(rightAlignThumb) leaked light-gray footer from screenshot: \(joined)")
            XCTAssertFalse(joined.contains("搜索微信会话"), "rightAlign=\(rightAlignThumb) leaked header from screenshot: \(joined)")
            XCTAssertEqual(frame.bubbles.count, 4, "rightAlign=\(rightAlignThumb) expected 3 text bubbles + 1 link card, got: \(frame.bubbles)")
            XCTAssertTrue(joined.contains("技术方案评审文档标题"), "Legitimate link card must still be preserved")
            XCTAssertTrue(joined.contains("这张截图不应该被识别成文字"))
        }
    }

    func testEmojiOnlyHeaderUsesExplicitFallbackTitle() throws {
        // Simulates a DM with a pure-emoji contact where Vision OCR returns 0 header observations.
        let img = renderWeChatWindow(
            title: "",
            theme: .wechat421Light,
            items: [
                .peerBubble(sender: nil, text: "纯表情昵称联系人也能正常抓取"),
                .selfBubble("确认可以正常复制"),
            ]
        )
        let rec = WeChatFrameRecognizer()
        let geo = rec.inspectGeometryAndHash(cgImage: img, windowFrameWidth: 1200, windowFrameHeight: 800, windowTitle: "微信")
        // Passive scan (no fallback title) skips untitled frame cleanly
        XCTAssertNil(try rec.recognizeFrame(cgImage: img, paneLeft: geo.paneLeft, headerBottom: geo.headerBottom, inputFloor: geo.inputFloor, frameHash: geo.frameHash))
        // Explicit grab (with fallback title) captures all messages cleanly
        let explicit = try XCTUnwrap(rec.recognizeFrame(
            cgImage: img,
            paneLeft: geo.paneLeft,
            headerBottom: geo.headerBottom,
            inputFloor: geo.inputFloor,
            frameHash: geo.frameHash,
            fallbackSessionTitle: "当前微信会话"
        ))
        XCTAssertEqual(explicit.title, "当前微信会话")
        XCTAssertTrue(explicit.usedFallbackTitle)
        XCTAssertEqual(explicit.bubbles.count, 2)

        // Explicit non-chat headers (e.g. "服务通知") must NEVER fall back to "当前微信会话"
        let nonChat = renderWeChatWindow(
            title: "服务通知",
            theme: .wechat421Light,
            items: [.peerBubble(sender: nil, text: "支付成功通知")]
        )
        let ncGeo = rec.inspectGeometryAndHash(cgImage: nonChat, windowFrameWidth: 1200, windowFrameHeight: 800, windowTitle: "微信")
        XCTAssertNil(try rec.recognizeFrame(
            cgImage: nonChat,
            paneLeft: ncGeo.paneLeft,
            headerBottom: ncGeo.headerBottom,
            inputFloor: ncGeo.inputFloor,
            frameHash: ncGeo.frameHash,
            fallbackSessionTitle: "当前微信会话"
        ))

        // Blue hyperlink bubbles (#576B95 in Light Mode) must pass `isCoherentBubbleContainer` cleanly
        let scale: CGFloat = 2
        let logW: CGFloat = 1000, logH: CGFloat = 650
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
        ("链接测试" as NSString).draw(in: topRect(20, 22, 160, 24), withAttributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: MockTheme.wechat421Light.headerText,
        ])
        let linkBlue = NSColor(srgbRed: 87 / 255.0, green: 107 / 255.0, blue: 149 / 255.0, alpha: 1)
        MockTheme.wechat421Light.peerBubbleBG.setFill()
        NSBezierPath(roundedRect: topRect(66, 92, 310, 42), xRadius: 6, yRadius: 6).fill()
        ("https://github.com/example/repo" as NSString).draw(
            in: topRect(80, 102, 280, 22),
            withAttributes: [.font: NSFont.systemFont(ofSize: 14.5), .foregroundColor: linkBlue]
        )
        MockTheme.wechat421Light.selfBubbleBG.setFill()
        NSBezierPath(roundedRect: topRect(logW - 66 - 310, 154, 310, 42), xRadius: 6, yRadius: 6).fill()
        ("https://docs.example.org/guide" as NSString).draw(
            in: topRect(logW - 66 - 296, 164, 280, 22),
            withAttributes: [.font: NSFont.systemFont(ofSize: 14.5), .foregroundColor: linkBlue]
        )
        NSGraphicsContext.restoreGraphicsState()

        let linkCG = rep.cgImage!
        let lGeo = rec.inspectGeometryAndHash(cgImage: linkCG, windowFrameWidth: logW, windowFrameHeight: logH, windowTitle: "链接测试")
        let lFrame = try XCTUnwrap(rec.recognizeFrame(
            cgImage: linkCG, paneLeft: lGeo.paneLeft, headerBottom: lGeo.headerBottom,
            inputFloor: lGeo.inputFloor, frameHash: lGeo.frameHash, windowTitleHint: "链接测试",
            windowFrameSize: CGSize(width: logW, height: logH)
        ))
        XCTAssertEqual(lFrame.bubbles.count, 2, "Blue hyperlink bubbles in both peer and green self bubbles must be preserved: \(lFrame.bubbles)")
    }

    func testRichMediaEdgeCasesEmojiBubblesTextStickersBWScreenshotWeChatInWeChatLinkAndFileCards() throws {
        // Tests ALL 4 user-requested visual edge cases in one realistic WeChat 4.2.1 Light Mode chat:
        // 1) Short bubbles with colorful emojis ("好👍", "收到🔥") -> MUST be preserved
        // 2) Text-bearing stickers (colorful cartoon meme + transparent-bg big bold text sticker) -> MUST NOT leak or become fake sender
        // 3) Monochrome B&W document/terminal screenshot + same-theme WeChat-in-WeChat shrunk screenshot -> MUST NOT leak
        // 4) Full web link card (title + desc + thumbnail + bottom divider + source) & file attachment card (PDF + size + red icon) -> MUST be preserved as 1 merged bubble each!
        let scale: CGFloat = 2
        let logW: CGFloat = 1200, logH: CGFloat = 1180
        let sidebarW: CGFloat = 300, headerH: CGFloat = 66, inputH: CGFloat = 160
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

        MockTheme.wechat421Light.sidebarBG.setFill()
        topRect(0, 0, sidebarW, logH).fill()
        MockTheme.wechat421Light.canvasBG.setFill()
        topRect(sidebarW, 0, logW - sidebarW, logH).fill()
        MockTheme.wechat421Light.headerLine.setFill()
        topRect(sidebarW, headerH, logW - sidebarW, 1.5).fill()
        MockTheme.wechat421Light.inputLine.setFill()
        topRect(sidebarW, logH - inputH, logW - sidebarW, 1.5).fill()
        ("综合边缘测试群 (6)" as NSString).draw(in: topRect(sidebarW + 16, 22, 260, 26), withAttributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: MockTheme.wechat421Light.headerText,
        ])

        let paneX = sidebarW, paneW = logW - sidebarW
        var y = headerH + 18
        let bodyFont = NSFont.systemFont(ofSize: 14.5)

        // (1) Short bubbles with colorful emojis (self green + peer gray)
        do {
            let txt = "收到👍"
            let attrs: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: MockTheme.wechat421Light.selfText]
            let sz = (txt as NSString).size(withAttributes: attrs)
            let bW = sz.width + 26, bH = sz.height + 18
            let bx = paneX + paneW - 66 - bW
            MockTheme.wechat421Light.selfBubbleBG.setFill()
            NSBezierPath(roundedRect: topRect(bx, y, bW, bH), xRadius: 6, yRadius: 6).fill()
            (txt as NSString).draw(in: topRect(bx + 13, y + 9, sz.width + 6, sz.height + 2), withAttributes: attrs)
            y += bH + 14
        }
        do {
            let txt = "太棒了🔥"
            let attrs: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: MockTheme.wechat421Light.peerText]
            let sz = (txt as NSString).size(withAttributes: attrs)
            let bW = sz.width + 26, bH = sz.height + 18
            let bx = paneX + 66
            MockTheme.wechat421Light.peerBubbleBG.setFill()
            NSBezierPath(roundedRect: topRect(bx, y, bW, bH), xRadius: 6, yRadius: 6).fill()
            (txt as NSString).draw(in: topRect(bx + 13, y + 9, sz.width + 6, sz.height + 2), withAttributes: attrs)
            y += bH + 16
        }

        // (2a) Colorful cartoon meme sticker with baked-in text ("马上改！") -> MUST be filtered out!
        do {
            let sx = paneX + 66, sW: CGFloat = 128, sH: CGFloat = 120
            NSColor(srgbRed: 255 / 255.0, green: 243 / 255.0, blue: 196 / 255.0, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(sx, y, sW, sH), xRadius: 12, yRadius: 12).fill()
            NSColor(srgbRed: 235 / 255.0, green: 120 / 255.0, blue: 60 / 255.0, alpha: 1).setFill()
            NSBezierPath(ovalIn: topRect(sx + 28, y + 10, 72, 62)).fill()
            ("马上改！" as NSString).draw(
                in: topRect(sx + 22, y + 78, 90, 28),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 20), .foregroundColor: NSColor.black]
            )
            y += sH + 16
        }

        // (2b) Transparent-background big bold meme sticker text ("冲鸭") directly on #FAFAFA canvas right above a peer bubble
        // -> MUST NOT become the next peer bubble's senderLabel!
        do {
            ("冲鸭" as NSString).draw(
                in: topRect(paneX + 74, y, 100, 38),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 28), .foregroundColor: NSColor(srgbRed: 30/255, green: 30/255, blue: 30/255, alpha: 1)]
            )
            y += 46
        }

        // (3a) Full Web Link Card (#FFFFFF card with bold title, 2-line gray desc, colorful 46x46 thumbnail, bottom hairline & source)
        do {
            let cx = paneX + 66, cW: CGFloat = 270, cH: CGFloat = 112
            NSColor.white.setFill()
            NSBezierPath(roundedRect: topRect(cx, y, cW, cH), xRadius: 6, yRadius: 6).fill()
            ("深度解析多智能体架构实践" as NSString).draw(
                in: topRect(cx + 14, y + 12, 240, 22),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.black]
            )
            ("总结生产环境落地的关键经验与踩坑" as NSString).draw(
                in: topRect(cx + 14, y + 40, 186, 20),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.darkGray]
            )
            NSColor(srgbRed: 0.16, green: 0.56, blue: 0.88, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(cx + cW - 60, y + 36, 46, 46), xRadius: 4, yRadius: 4).fill()
            NSColor(srgbRed: 238/255, green: 238/255, blue: 238/255, alpha: 1).setFill()
            topRect(cx + 12, y + 86, cW - 24, 1).fill()
            ("工程技术博客" as NSString).draw(
                in: topRect(cx + 14, y + 91, 140, 16),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.gray]
            )
            y += cH + 16
        }

        // (3b) File Attachment Card (#FFFFFF card with filename, file size, and red PDF icon on right)
        do {
            let cx = paneX + 66, cW: CGFloat = 266, cH: CGFloat = 86
            NSColor.white.setFill()
            NSBezierPath(roundedRect: topRect(cx, y, cW, cH), xRadius: 6, yRadius: 6).fill()
            ("Q4产品架构评审方案.pdf" as NSString).draw(
                in: topRect(cx + 14, y + 14, 186, 22),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black]
            )
            ("2.4 MB" as NSString).draw(
                in: topRect(cx + 14, y + 44, 100, 18),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor.gray]
            )
            NSColor(srgbRed: 0.86, green: 0.22, blue: 0.20, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(cx + cW - 56, y + 18, 42, 48), xRadius: 4, yRadius: 4).fill()
            y += cH + 16
        }

        // (4a) Monochrome B&W document/terminal screenshot (white page + dark gray topbar & sidebar -> MUST be filtered!)
        do {
            let mx = paneX + 66, mW: CGFloat = 270, mH: CGFloat = 156
            NSColor.white.setFill()
            NSBezierPath(roundedRect: topRect(mx, y, mW, mH), xRadius: 6, yRadius: 6).fill()
            // Dark gray topbar + dark gray left sidebar (monochrome low chroma!)
            NSColor(srgbRed: 34/255, green: 34/255, blue: 36/255, alpha: 1).setFill()
            topRect(mx, y, mW, 34).fill()
            NSColor(srgbRed: 48/255, green: 48/255, blue: 50/255, alpha: 1).setFill()
            topRect(mx, y + 34, 72, mH - 34).fill()
            ("黑白截图里的文档正文" as NSString).draw(
                in: topRect(mx + 84, y + 58, 170, 18),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black]
            )
            ("黑白截图第二行噪点" as NSString).draw(
                in: topRect(mx + 84, y + 90, 170, 18),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black]
            )
            y += mH + 16
        }

        // (4b) Same-theme WeChat-in-WeChat screenshot (inner #FAFAFA canvas + tiny shrunk 7pt mini bubbles -> MUST be filtered!)
        do {
            let wx = paneX + paneW - 66 - 250, wW: CGFloat = 250, wH: CGFloat = 115
            // Subtle light border around inner WeChat screenshot
            MockTheme.wechat421Light.canvasBG.setFill()
            topRect(wx, y, wW, wH).fill()
            NSColor(srgbRed: 222/255, green: 222/255, blue: 224/255, alpha: 1).setStroke()
            NSBezierPath(roundedRect: topRect(wx, y, wW, wH), xRadius: 4, yRadius: 4).stroke()
            // Shrunk mini peer bubble (7pt font) & mini green bubble (7pt font) inside the screenshot
            MockTheme.wechat421Light.peerBubbleBG.setFill()
            NSBezierPath(roundedRect: topRect(wx + 18, y + 16, 130, 22), xRadius: 3, yRadius: 3).fill()
            ("套娃截图里的对方文字" as NSString).draw(
                in: topRect(wx + 24, y + 20, 120, 14),
                withAttributes: [.font: NSFont.systemFont(ofSize: 7.5), .foregroundColor: NSColor.black]
            )
            MockTheme.wechat421Light.selfBubbleBG.setFill()
            NSBezierPath(roundedRect: topRect(wx + wW - 140, y + 52, 122, 22), xRadius: 3, yRadius: 3).fill()
            ("套娃截图里的绿色文字" as NSString).draw(
                in: topRect(wx + wW - 134, y + 56, 112, 14),
                withAttributes: [.font: NSFont.systemFont(ofSize: 7.5), .foregroundColor: NSColor.black]
            )
            y += wH + 16
        }

        NSGraphicsContext.restoreGraphicsState()

        let cg = rep.cgImage!
        let rec = WeChatFrameRecognizer()
        let geo = rec.inspectGeometryAndHash(cgImage: cg, windowFrameWidth: logW, windowFrameHeight: logH, windowTitle: "微信")
        let frame = try XCTUnwrap(rec.recognizeFrame(
            cgImage: cg, paneLeft: geo.paneLeft, headerBottom: geo.headerBottom,
            inputFloor: geo.inputFloor, frameHash: geo.frameHash,
            windowFrameSize: CGSize(width: logW, height: logH)
        ))

        let joined = frame.bubbles.map(\.text).joined(separator: "\n")
        // Verify real bubbles + emoji bubbles + web link card + file card are ALL preserved!
        XCTAssertTrue(joined.contains("收到"), "Short green emoji bubble must be preserved: \(joined)")
        XCTAssertTrue(joined.contains("太棒了"), "Short peer emoji bubble must be preserved: \(joined)")
        XCTAssertTrue(joined.contains("深度解析多智能体架构实践"), "Web link card title must be preserved: \(joined)")
        XCTAssertTrue(joined.contains("工程技术博客"), "Web link card source footer must be preserved: \(joined)")
        XCTAssertTrue(joined.contains("Q4产品架构评审方案.pdf"), "File attachment card filename must be preserved: \(joined)")
        XCTAssertTrue(joined.contains("2.4 MB"), "File attachment card size must be preserved: \(joined)")
        // Verify meme stickers + monochrome B&W screenshot + WeChat-in-WeChat shrunk screenshot did NOT leak!
        XCTAssertFalse(joined.contains("马上改"), "Cartoon text sticker must not leak: \(joined)")
        XCTAssertFalse(joined.contains("冲鸭"), "Transparent bold meme sticker must not leak: \(joined)")
        XCTAssertFalse(frame.bubbles.contains { $0.senderLabel == "冲鸭" }, "Transparent bold meme sticker must NEVER become a fake senderLabel")
        XCTAssertFalse(joined.contains("黑白截图"), "Monochrome B&W screenshot with dark sidebar/topbar must not leak: \(joined)")
        XCTAssertFalse(joined.contains("套娃截图"), "Same-theme WeChat-in-WeChat shrunk mini-bubbles must not leak: \(joined)")
        // Expected exactly 4 clean bubbles: 2 emoji bubbles + 1 merged link card + 1 merged file card!
        XCTAssertEqual(frame.bubbles.count, 4, "Expected 4 merged bubbles (2 emoji + 1 link card + 1 file card), got: \(frame.bubbles.map { "[\($0.side)|\($0.senderLabel ?? "-")] \($0.text)" })")
        XCTAssertGreaterThan(frame.skippedMediaCount, 0, "Should record skipped image/sticker regions for subtle UI guidance")
    }
}
