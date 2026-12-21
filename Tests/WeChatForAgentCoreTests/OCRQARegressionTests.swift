import AppKit
import CoreGraphics
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

/// Permanent regression test suite covering visual OCR scale/theme matrices, rich-media & adversarial
/// screenshot/sticker filtering, window geometry extremes (ultra-wide, compact, popout, right drawer),
/// TimelineStitcher invariants, AmbientWeChatCollector backfill math, AutoScroller calibration, and CaptureBoundary.
final class OCRQARegressionTests: XCTestCase {

    // MARK: - Synthetic Multi-Theme, Multi-Scale macOS WeChat Window Renderer

    private struct QATheme {
        let name: String
        let sidebarBG: NSColor
        let canvasBG: NSColor
        let headerLine: NSColor
        let inputLine: NSColor
        let peerBubbleBG: NSColor
        let selfBubbleBG: NSColor
        let cardBG: NSColor
        let quoteBG: NSColor
        let drawerBG: NSColor
        let drawerDivider: NSColor
        let headerText: NSColor
        let peerText: NSColor
        let selfText: NSColor
        let mutedText: NSColor
        let linkBlue: NSColor
        let isDark: Bool

        static let wechat421Light = QATheme(
            name: "4.2.1-Light",
            sidebarBG: rgb(230, 230, 232),
            canvasBG: rgb(250, 250, 250),      // #FAFAFA
            headerLine: rgb(238, 238, 238),
            inputLine: rgb(224, 224, 224),
            peerBubbleBG: rgb(238, 238, 240),  // #EEEEF0
            selfBubbleBG: rgb(157, 242, 159),  // #9DF29F
            cardBG: rgb(255, 255, 255),        // #FFFFFF
            quoteBG: rgb(232, 232, 234),       // #E8E8EA
            drawerBG: rgb(255, 255, 255),      // #FFFFFF
            drawerDivider: rgb(230, 230, 230),
            headerText: rgb(26, 26, 27),
            peerText: rgb(24, 24, 24),
            selfText: rgb(20, 20, 20),
            mutedText: rgb(145, 145, 148),
            linkBlue: rgb(87, 107, 149),       // #576B95
            isDark: false
        )

        static let wechat421Dark = QATheme(
            name: "4.2.1-Dark",
            sidebarBG: rgb(34, 34, 36),
            canvasBG: rgb(25, 25, 25),         // #191919
            headerLine: rgb(46, 46, 48),
            inputLine: rgb(46, 46, 48),
            peerBubbleBG: rgb(44, 44, 44),     // #2C2C2C
            selfBubbleBG: rgb(62, 181, 117),   // #3EB575
            cardBG: rgb(44, 44, 44),           // #2C2C2C
            quoteBG: rgb(38, 38, 38),          // #262626
            drawerBG: rgb(36, 36, 38),         // #242426
            drawerDivider: rgb(52, 52, 54),
            headerText: rgb(236, 236, 238),
            peerText: rgb(232, 232, 234),
            selfText: rgb(18, 18, 18),
            mutedText: rgb(138, 138, 142),
            linkBlue: rgb(82, 139, 255),       // #528BFF
            isDark: true
        )

        static let wechat3xLight = QATheme(
            name: "3.x-Light",
            sidebarBG: rgb(232, 231, 230),
            canvasBG: rgb(245, 245, 245),      // #F5F5F5
            headerLine: rgb(231, 231, 231),
            inputLine: rgb(224, 224, 224),
            peerBubbleBG: rgb(255, 255, 255),  // #FFFFFF
            selfBubbleBG: rgb(149, 236, 105),  // #95EC69
            cardBG: rgb(255, 255, 255),
            quoteBG: rgb(230, 230, 230),       // #E6E6E6
            drawerBG: rgb(255, 255, 255),
            drawerDivider: rgb(230, 230, 230),
            headerText: rgb(24, 24, 24),
            peerText: rgb(24, 24, 24),
            selfText: rgb(20, 20, 20),
            mutedText: rgb(150, 150, 150),
            linkBlue: rgb(87, 107, 149),
            isDark: false
        )

        static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
            NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: 1)
        }
    }

    private struct RenderConfig {
        var title: String
        var theme: QATheme = .wechat421Light
        var scale: CGFloat = 2.0
        var logicalWidth: CGFloat = 1200
        var logicalHeight: CGFloat = 800
        var sidebarWidth: CGFloat = 300
        var headerHeight: CGFloat = 66
        var inputHeight: CGFloat = 180
        var rightDrawerWidth: CGFloat = 0
        var inputDraftText: String? = nil
        var drawSidebarText: Bool = true
        var titleSuffixBell: Bool = false
    }

    private final class CanvasDrawer {
        let cfg: RenderConfig
        let paneX: CGFloat
        let paneW: CGFloat
        let chatTopY: CGFloat
        let chatBottomY: CGFloat
        var cursorY: CGFloat

        init(cfg: RenderConfig) {
            self.cfg = cfg
            self.paneX = cfg.sidebarWidth
            self.paneW = cfg.logicalWidth - cfg.sidebarWidth - cfg.rightDrawerWidth
            self.chatTopY = cfg.headerHeight
            self.chatBottomY = cfg.logicalHeight - cfg.inputHeight
            self.cursorY = cfg.headerHeight + 18
        }

        func topRect(_ x: CGFloat, _ yTop: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
            NSRect(x: x, y: cfg.logicalHeight - yTop - h, width: w, height: h)
        }

        func drawTimeDivider(_ label: String) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: cfg.theme.mutedText,
            ]
            let sz = (label as NSString).size(withAttributes: attrs)
            (label as NSString).draw(
                in: topRect(paneX + (paneW - sz.width) / 2, cursorY, sz.width + 6, sz.height + 2),
                withAttributes: attrs
            )
            cursorY += sz.height + 16
        }

        func drawSystemNotice(_ text: String, leftAlignedNearEdge: Bool = false) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: cfg.theme.mutedText,
            ]
            let sz = (text as NSString).size(withAttributes: attrs)
            let x = leftAlignedNearEdge ? (paneX + 80) : (paneX + (paneW - sz.width) / 2)
            (text as NSString).draw(
                in: topRect(x, cursorY, sz.width + 8, sz.height + 2),
                withAttributes: attrs
            )
            cursorY += sz.height + 14
        }

        @discardableResult
        func drawPeerBubble(
            sender: String? = nil,
            text: String,
            textColor: NSColor? = nil,
            fontSize: CGFloat = 14.5,
            maxWidth: CGFloat? = nil,
            atY: CGFloat? = nil,
            gapAfter: CGFloat = 14
        ) -> CGRect {
            let startY = atY ?? cursorY
            var y = startY
            let avatarRect = topRect(paneX + 20, y, 34, 34)
            NSColor(srgbRed: 0.35, green: 0.55, blue: 0.78, alpha: 1).setFill()
            NSBezierPath(roundedRect: avatarRect, xRadius: 5, yRadius: 5).fill()

            let bubbleLeft = paneX + 66
            if let sender {
                let sAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11.5),
                    .foregroundColor: cfg.theme.mutedText,
                ]
                let sSz = (sender as NSString).size(withAttributes: sAttrs)
                (sender as NSString).draw(
                    in: topRect(bubbleLeft + 2, y, sSz.width + 8, sSz.height + 2),
                    withAttributes: sAttrs
                )
                y += sSz.height + 5
            }

            let para = NSMutableParagraphStyle()
            para.lineSpacing = 3
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize),
                .foregroundColor: textColor ?? cfg.theme.peerText,
                .paragraphStyle: para,
            ]
            let wrapW = maxWidth ?? min(480, paneW - 180)
            let rect = (text as NSString).boundingRect(
                with: NSSize(width: wrapW, height: 1000),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs
            )
            let padX: CGFloat = 14, padY: CGFloat = 10
            let extraLinePad: CGFloat = text.contains("\n") ? 8 : 0
            let bW = ceil(rect.width) + padX * 2
            let bH = ceil(rect.height) + padY * 2 + extraLinePad
            cfg.theme.peerBubbleBG.setFill()
            NSBezierPath(roundedRect: topRect(bubbleLeft, y, bW, bH), xRadius: 6, yRadius: 6).fill()
            (text as NSString).draw(
                in: topRect(bubbleLeft + padX, y + padY, ceil(rect.width) + 4, ceil(rect.height) + 4 + extraLinePad),
                withAttributes: attrs
            )
            let box = CGRect(x: bubbleLeft, y: y, width: bW, height: bH)
            if atY == nil { cursorY = y + bH + gapAfter }
            return box
        }

        @discardableResult
        func drawSelfBubble(
            text: String,
            textColor: NSColor? = nil,
            fontSize: CGFloat = 14.5,
            maxWidth: CGFloat? = nil,
            atY: CGFloat? = nil,
            gapAfter: CGFloat = 14,
            withPointerTail: Bool = false
        ) -> CGRect {
            let y = atY ?? cursorY
            let avatarRect = topRect(paneX + paneW - 54, y, 34, 34)
            NSColor(srgbRed: 0.25, green: 0.45, blue: 0.65, alpha: 1).setFill()
            NSBezierPath(roundedRect: avatarRect, xRadius: 5, yRadius: 5).fill()

            let para = NSMutableParagraphStyle()
            para.lineSpacing = 3
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize),
                .foregroundColor: textColor ?? cfg.theme.selfText,
                .paragraphStyle: para,
            ]
            let wrapW = maxWidth ?? min(480, paneW - 180)
            let rect = (text as NSString).boundingRect(
                with: NSSize(width: wrapW, height: 1000),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs
            )
            let padX: CGFloat = 14, padY: CGFloat = 10
            let bW = ceil(rect.width) + padX * 2
            let bH = ceil(rect.height) + padY * 2
            let bubbleLeft = paneX + paneW - 66 - bW
            cfg.theme.selfBubbleBG.setFill()
            NSBezierPath(roundedRect: topRect(bubbleLeft, y, bW, bH), xRadius: 6, yRadius: 6).fill()
            if withPointerTail {
                let tail = NSBezierPath()
                let ty = cfg.logicalHeight - (y + 14)
                tail.move(to: NSPoint(x: bubbleLeft + bW, y: ty + 5))
                tail.line(to: NSPoint(x: bubbleLeft + bW + 6, y: ty))
                tail.line(to: NSPoint(x: bubbleLeft + bW, y: ty - 5))
                tail.close()
                tail.fill()
            }
            (text as NSString).draw(
                in: topRect(bubbleLeft + padX, y + padY, ceil(rect.width) + 4, ceil(rect.height) + 4),
                withAttributes: attrs
            )
            let box = CGRect(x: bubbleLeft, y: y, width: bW, height: bH)
            if atY == nil { cursorY = y + bH + gapAfter }
            return box
        }

        func drawQuoteChip(rightAligned: Bool, text: String, gapAbove: CGFloat = 4, maxWidth: CGFloat? = nil) {
            cursorY = cursorY - 14 + gapAbove
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: cfg.theme.mutedText,
            ]
            let wrapW = maxWidth ?? min(440, paneW - 190)
            let rect = (text as NSString).boundingRect(
                with: NSSize(width: wrapW, height: 100),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs
            )
            let padX: CGFloat = 10, padY: CGFloat = 6
            let cW = ceil(rect.width) + padX * 2
            let cH = max(27, ceil(rect.height) + padY * 2)
            let x = rightAligned ? (paneX + paneW - 66 - cW) : (paneX + 66)
            cfg.theme.quoteBG.setFill()
            NSBezierPath(roundedRect: topRect(x, cursorY, cW, cH), xRadius: 4, yRadius: 4).fill()
            (text as NSString).draw(
                in: topRect(x + padX, cursorY + padY, ceil(rect.width) + 4, ceil(rect.height) + 4),
                withAttributes: attrs
            )
            cursorY += cH + 14
        }

        func drawLinkCard(
            rightAligned: Bool,
            title: String,
            summary: String,
            domain: String,
            thumbColor: NSColor = NSColor(srgbRed: 0.16, green: 0.56, blue: 0.88, alpha: 1),
            atY: CGFloat? = nil
        ) {
            let y = atY ?? cursorY
            let cW: CGFloat = 276, cH: CGFloat = 114
            let cx = rightAligned ? (paneX + paneW - 66 - cW) : (paneX + 66)
            cfg.theme.cardBG.setFill()
            NSBezierPath(roundedRect: topRect(cx, y, cW, cH), xRadius: 6, yRadius: 6).fill()
            (title as NSString).draw(
                in: topRect(cx + 14, y + 12, cW - 28, 22),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: cfg.theme.peerText]
            )
            (summary as NSString).draw(
                in: topRect(cx + 14, y + 40, cW - 80, 38),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: cfg.theme.mutedText]
            )
            thumbColor.setFill()
            NSBezierPath(roundedRect: topRect(cx + cW - 58, y + 38, 44, 44), xRadius: 4, yRadius: 4).fill()
            cfg.theme.headerLine.setFill()
            topRect(cx + 12, y + 88, cW - 24, 1).fill()
            (domain as NSString).draw(
                in: topRect(cx + 14, y + 93, 180, 16),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: cfg.theme.mutedText]
            )
            if atY == nil { cursorY = y + cH + 14 }
        }

        func drawFileCard(
            rightAligned: Bool,
            filename: String,
            sizeText: String,
            iconColor: NSColor,
            badgeText: String? = nil
        ) {
            let cW: CGFloat = 270, cH: CGFloat = 86
            let cx = rightAligned ? (paneX + paneW - 66 - cW) : (paneX + 66)
            cfg.theme.cardBG.setFill()
            NSBezierPath(roundedRect: topRect(cx, cursorY, cW, cH), xRadius: 6, yRadius: 6).fill()
            (filename as NSString).draw(
                in: topRect(cx + 14, cursorY + 14, 190, 24),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: cfg.theme.peerText]
            )
            (sizeText as NSString).draw(
                in: topRect(cx + 14, cursorY + 46, 120, 18),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: cfg.theme.mutedText]
            )
            iconColor.setFill()
            NSBezierPath(roundedRect: topRect(cx + cW - 56, cursorY + 18, 42, 48), xRadius: 4, yRadius: 4).fill()
            if let badgeText {
                (badgeText as NSString).draw(
                    in: topRect(cx + cW - 50, cursorY + 36, 32, 16),
                    withAttributes: [.font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: NSColor.white]
                )
            }
            cursorY += cH + 14
        }

        func drawMergedForwardCard(rightAligned: Bool, title: String, lines: [String]) {
            let cW: CGFloat = 266
            let cH: CGFloat = CGFloat(58 + lines.count * 20)
            let cx = rightAligned ? (paneX + paneW - 66 - cW) : (paneX + 66)
            cfg.theme.cardBG.setFill()
            NSBezierPath(roundedRect: topRect(cx, cursorY, cW, cH), xRadius: 6, yRadius: 6).fill()
            (title as NSString).draw(
                in: topRect(cx + 14, cursorY + 12, cW - 28, 22),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: cfg.theme.peerText]
            )
            var ly = cursorY + 38
            for ln in lines {
                (ln as NSString).draw(
                    in: topRect(cx + 14, ly, cW - 28, 18),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: cfg.theme.mutedText]
                )
                ly += 19
            }
            cfg.theme.headerLine.setFill()
            topRect(cx + 12, cursorY + cH - 24, cW - 24, 1).fill()
            ("聊天记录" as NSString).draw(
                in: topRect(cx + 14, cursorY + cH - 20, 90, 16),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: cfg.theme.mutedText]
            )
            cursorY += cH + 14
        }

        func drawRedPacketOrTransfer(rightAligned: Bool, mainText: String, subText: String, footer: String) {
            let cW: CGFloat = 240, cH: CGFloat = 92
            let cx = rightAligned ? (paneX + paneW - 66 - cW) : (paneX + 66)
            NSColor(srgbRed: 250 / 255.0, green: 157 / 255.0, blue: 59 / 255.0, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(cx, cursorY, cW, cH), xRadius: 6, yRadius: 6).fill()
            cfg.theme.cardBG.setFill()
            topRect(cx, cursorY + cH - 24, cW, 24).fill()
            (mainText as NSString).draw(
                in: topRect(cx + 56, cursorY + 14, cW - 68, 22),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white]
            )
            (subText as NSString).draw(
                in: topRect(cx + 56, cursorY + 38, cW - 68, 18),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white.withAlphaComponent(0.9)]
            )
            (footer as NSString).draw(
                in: topRect(cx + 14, cursorY + cH - 20, 100, 16),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: cfg.theme.mutedText]
            )
            cursorY += cH + 14
        }
    }

    private func renderWindow(_ cfg: RenderConfig, drawContent: (CanvasDrawer) -> Void) -> CGImage {
        let pixW = Int(cfg.logicalWidth * cfg.scale)
        let pixH = Int(cfg.logicalHeight * cfg.scale)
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
        rep.size = NSSize(width: cfg.logicalWidth, height: cfg.logicalHeight)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
        let d = CanvasDrawer(cfg: cfg)

        if cfg.sidebarWidth > 0 {
            cfg.theme.sidebarBG.setFill()
            d.topRect(0, 0, cfg.sidebarWidth, cfg.logicalHeight).fill()
            cfg.theme.headerLine.setFill()
            d.topRect(cfg.sidebarWidth - 1, 0, 1, cfg.logicalHeight).fill()
            if cfg.drawSidebarText {
                let sAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 13),
                    .foregroundColor: cfg.theme.peerText,
                ]
                ("左侧会话列表项" as NSString).draw(in: d.topRect(76, 90, 180, 22), withAttributes: sAttrs)
                ("另一条侧栏预览" as NSString).draw(in: d.topRect(76, 150, 180, 22), withAttributes: sAttrs)
            }
        }

        cfg.theme.canvasBG.setFill()
        d.topRect(d.paneX, 0, d.paneW, cfg.logicalHeight).fill()

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: d.topRect(d.paneX, cfg.headerHeight + 1.5, d.paneW, d.chatBottomY - cfg.headerHeight - 1.5)).addClip()
        drawContent(d)
        NSGraphicsContext.restoreGraphicsState()

        cfg.theme.canvasBG.setFill()
        d.topRect(d.paneX, 0, d.paneW, cfg.headerHeight).fill()
        cfg.theme.headerLine.setFill()
        d.topRect(d.paneX, cfg.headerHeight, d.paneW, 1.5).fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: cfg.theme.headerText,
        ]
        let titleDisplay = cfg.titleSuffixBell ? "\(cfg.title) 🔕" : cfg.title
        if !titleDisplay.isEmpty {
            let tSz = (titleDisplay as NSString).size(withAttributes: titleAttrs)
            (titleDisplay as NSString).draw(
                in: d.topRect(d.paneX + 16, (cfg.headerHeight - tSz.height) / 2, tSz.width + 10, tSz.height + 4),
                withAttributes: titleAttrs
            )
        }

        cfg.theme.canvasBG.setFill()
        d.topRect(d.paneX, d.chatBottomY, d.paneW, cfg.inputHeight).fill()
        cfg.theme.inputLine.setFill()
        d.topRect(d.paneX, d.chatBottomY, d.paneW, 1.5).fill()
        if let draft = cfg.inputDraftText {
            (draft as NSString).draw(
                in: d.topRect(d.paneX + 24, d.chatBottomY + 42, 420, 26),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: cfg.theme.peerText]
            )
        }

        if cfg.rightDrawerWidth > 0 {
            let rx = cfg.logicalWidth - cfg.rightDrawerWidth
            cfg.theme.drawerBG.setFill()
            d.topRect(rx, 0, cfg.rightDrawerWidth, cfg.logicalHeight).fill()
            cfg.theme.drawerDivider.setFill()
            d.topRect(rx, 0, 1.5, cfg.logicalHeight).fill()

            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: cfg.theme.peerText,
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5),
                .foregroundColor: cfg.theme.mutedText,
            ]
            ("聊天信息" as NSString).draw(in: d.topRect(rx + 18, 22, 120, 22), withAttributes: titleAttrs)
            for i in 0..<3 {
                let ax = rx + 20 + CGFloat(i) * 72
                NSColor(srgbRed: 0.3, green: 0.5, blue: 0.7, alpha: 1).setFill()
                NSBezierPath(roundedRect: d.topRect(ax, 78, 38, 38), xRadius: 5, yRadius: 5).fill()
                ("成员\(i + 1)" as NSString).draw(in: d.topRect(ax, 120, 48, 16), withAttributes: subAttrs)
            }
            ("查找聊天内容" as NSString).draw(in: d.topRect(rx + 18, 180, 160, 22), withAttributes: labelAttrs)
            ("消息免打扰" as NSString).draw(in: d.topRect(rx + 18, 230, 160, 22), withAttributes: labelAttrs)
            ("置顶聊天" as NSString).draw(in: d.topRect(rx + 18, 280, 160, 22), withAttributes: labelAttrs)
            ("群公告" as NSString).draw(in: d.topRect(rx + 18, 330, 160, 22), withAttributes: labelAttrs)
            ("每周五下午同步进度" as NSString).draw(in: d.topRect(rx + 18, 356, 200, 20), withAttributes: subAttrs)
        }

        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    private func recognize(
        _ img: CGImage,
        cfg: RenderConfig,
        windowTitle: String = "微信",
        windowTitleHint: String? = nil,
        fallbackTitle: String? = nil,
        passWindowSize: Bool = true
    ) throws -> (geo: (paneLeft: Double, paneRight: Double, headerBottom: Double, inputFloor: Double, frameHash: String), frame: RecognizedChatFrame?) {
        let rec = WeChatFrameRecognizer()
        let geo = rec.inspectGeometryAndHash(
            cgImage: img,
            windowFrameWidth: cfg.logicalWidth,
            windowFrameHeight: cfg.logicalHeight,
            windowTitle: windowTitle
        )
        let frame = try rec.recognizeFrame(
            cgImage: img,
            paneLeft: geo.paneLeft,
            paneRight: geo.paneRight,
            headerBottom: geo.headerBottom,
            inputFloor: geo.inputFloor,
            frameHash: geo.frameHash,
            windowTitleHint: windowTitleHint,
            fallbackSessionTitle: fallbackTitle,
            windowFrameSize: passWindowSize ? CGSize(width: cfg.logicalWidth, height: cfg.logicalHeight) : nil
        )
        return (geo, frame)
    }

    // MARK: - 1. Scale & Theme Matrix (1x vs 2x x 3 Themes)

    func testScaleAndThemeMatrix_AllSixCombinations() throws {
        let themes: [QATheme] = [.wechat421Light, .wechat421Dark, .wechat3xLight]
        let scales: [CGFloat] = [1.0, 2.0]

        for theme in themes {
            for scale in scales {
                let tag = "\(theme.name)@\(Int(scale))x"
                let cfg = RenderConfig(
                    title: "研发同步群 (12)",
                    theme: theme,
                    scale: scale,
                    logicalWidth: 1200,
                    logicalHeight: 800,
                    sidebarWidth: 300,
                    headerHeight: 66,
                    inputHeight: 180,
                    inputDraftText: "未发送的草稿绝对不能混入"
                )
                let img = renderWindow(cfg) { d in
                    d.drawTimeDivider("昨天 14:20")
                    d.drawPeerBubble(sender: "张明", text: "今天下午三点评审新架构方案")
                    d.drawSelfBubble(text: "好的我提前准备好压测数据", withPointerTail: true)
                    d.drawPeerBubble(sender: "李华", text: "接口文档已经更新到仓库了")
                }

                let (geo, frameOpt) = try recognize(img, cfg: cfg)
                let frame = try XCTUnwrap(frameOpt, "[\(tag)] recognizeFrame returned nil (geo=\(geo))")
                XCTAssertEqual(frame.title, "研发同步群", "[\(tag)] title mismatch")
                XCTAssertTrue(frame.isGroup, "[\(tag)] isGroup should be true")
                XCTAssertEqual(frame.bubbles.count, 3, "[\(tag)] expected 3 bubbles, got: \(frame.bubbles)")
                if frame.bubbles.count == 3 {
                    XCTAssertEqual(frame.bubbles[0].side, .peer, "[\(tag)] b0 side")
                    XCTAssertEqual(frame.bubbles[0].senderLabel, "张明", "[\(tag)] b0 sender")
                    XCTAssertEqual(frame.bubbles[0].timeLabel, "昨天 14:20", "[\(tag)] b0 timeLabel")
                    XCTAssertEqual(frame.bubbles[1].side, .selfUser, "[\(tag)] b1 side")
                    XCTAssertTrue(frame.bubbles[1].isGreen, "[\(tag)] b1 isGreen")
                    XCTAssertEqual(frame.bubbles[2].side, .peer, "[\(tag)] b2 side")
                    XCTAssertEqual(frame.bubbles[2].senderLabel, "李华", "[\(tag)] b2 sender")
                }
                let joined = frame.bubbles.map(\.text).joined(separator: "\n")
                XCTAssertFalse(joined.contains("未发送的草稿"), "[\(tag)] leaked draft text")
                XCTAssertFalse(joined.contains("左侧会话列表"), "[\(tag)] leaked sidebar text")
            }
        }
    }

    // MARK: - 2a. Short Emoji, Lowercase, Single-Char CJK & Blue URLs

    func testShortEmojiLowercaseSingleCJKAndBlueURLs() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            for scale in [CGFloat(1.0), CGFloat(2.0)] {
                let tag = "\(theme.name)@\(Int(scale))x"
                let cfg = RenderConfig(title: "短消息测试", theme: theme, scale: scale, logicalHeight: 920)
                let img = renderWindow(cfg) { d in
                    d.drawSelfBubble(text: "收到👍")
                    d.drawPeerBubble(text: "OK🔥")
                    d.drawPeerBubble(text: "ok")
                    d.drawSelfBubble(text: "no")
                    d.drawPeerBubble(text: "嗯")
                    d.drawPeerBubble(text: "x.com", textColor: theme.linkBlue)
                    d.drawPeerBubble(text: "https://github.com/example/repo", textColor: theme.linkBlue)
                    d.drawSelfBubble(text: "https://docs.example.org/v5", textColor: theme.isDark ? QATheme.rgb(22, 62, 130) : theme.linkBlue)
                    if theme.isDark {
                        d.drawPeerBubble(text: "https://status.example.net/api", textColor: QATheme.rgb(125, 144, 169))
                    }
                }
                let (_, frameOpt) = try recognize(img, cfg: cfg)
                let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil")
                let joined = frame.bubbles.map(\.text).joined(separator: " | ")
                XCTAssertTrue(joined.contains("收到"), "[\(tag)] missing 收到👍: \(joined)")
                XCTAssertTrue(joined.lowercased().contains("ok"), "[\(tag)] missing ok/OK🔥: \(joined)")
                XCTAssertTrue(joined.contains("嗯"), "[\(tag)] missing single-char CJK '嗯': \(joined)")
                XCTAssertTrue(joined.lowercased().contains(".com"), "[\(tag)] missing 'x.com': \(joined)")
                XCTAssertTrue(joined.contains("github.com/example/"), "[\(tag)] missing peer blue URL: \(joined)")
                XCTAssertTrue(joined.contains("docs.example.org/v5"), "[\(tag)] missing self green blue URL: \(joined)")
                if theme.isDark {
                    XCTAssertTrue(joined.contains("status.example.net/api"), "[\(tag)] missing #7D90A9 dark blue URL: \(joined)")
                }
                // On 2x Retina, verify exact bubble count including tiny lowercase "no"
                if scale >= 2.0 {
                    let expectedCount = theme.isDark ? 9 : 8
                    XCTAssertEqual(frame.bubbles.count, expectedCount, "[\(tag)] expected \(expectedCount) bubbles, got: \(joined)")
                }
            }
        }
    }

    // MARK: - 2b. Stickers with Text (Colorful, Monochrome Panda-Head, Pastel, Transparent Big-Text)

    func testStickersWithText_FilteredAcrossLightAndDark_1xAnd2x() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            for scale in [CGFloat(1.0), CGFloat(2.0)] {
                let tag = "\(theme.name)@\(Int(scale))x"
                let cfg = RenderConfig(title: "表情包测试群 (5)", theme: theme, scale: scale, logicalHeight: 1180)
                let img = renderWindow(cfg) { d in
                    d.drawPeerBubble(sender: "Alice", text: "今天上线顺利吗")

                    // 1. Colorful cartoon sticker (left)
                    do {
                        let sx = d.paneX + 66, sW: CGFloat = 128, sH: CGFloat = 116
                        NSColor(srgbRed: 1.0, green: 0.93, blue: 0.72, alpha: 1).setFill()
                        NSBezierPath(roundedRect: d.topRect(sx, d.cursorY, sW, sH), xRadius: 12, yRadius: 12).fill()
                        NSColor(srgbRed: 0.92, green: 0.45, blue: 0.25, alpha: 1).setFill()
                        NSBezierPath(ovalIn: d.topRect(sx + 28, d.cursorY + 10, 72, 60)).fill()
                        ("马上改！" as NSString).draw(
                            in: d.topRect(sx + 20, d.cursorY + 76, 94, 28),
                            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 20), .foregroundColor: NSColor.black]
                        )
                        d.cursorY += sH + 14
                    }

                    // 2. Monochrome B&W "Panda-head / 熊猫头" sticker
                    do {
                        let sx = d.paneX + 66, sW: CGFloat = 136, sH: CGFloat = 136
                        NSColor.white.setFill()
                        NSBezierPath(roundedRect: d.topRect(sx, d.cursorY, sW, sH), xRadius: 6, yRadius: 6).fill()
                        NSColor.black.setFill()
                        NSBezierPath(ovalIn: d.topRect(sx + 26, d.cursorY + 12, 24, 22)).fill()
                        NSBezierPath(ovalIn: d.topRect(sx + 86, d.cursorY + 12, 24, 22)).fill()
                        NSColor.black.setStroke()
                        let face = NSBezierPath(ovalIn: d.topRect(sx + 34, d.cursorY + 20, 68, 62))
                        face.lineWidth = 3.0
                        face.stroke()
                        NSBezierPath(ovalIn: d.topRect(sx + 50, d.cursorY + 42, 8, 8)).fill()
                        NSBezierPath(ovalIn: d.topRect(sx + 78, d.cursorY + 42, 8, 8)).fill()
                        ("黑白熊猫头" as NSString).draw(
                            in: d.topRect(sx + 18, d.cursorY + 94, 108, 28),
                            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: NSColor.black]
                        )
                        d.cursorY += sH + 14
                    }

                    // 3. Soft pastel sticker (low chroma = 15) on right
                    do {
                        let sW: CGFloat = 128, sH: CGFloat = 112
                        let sx = d.paneX + d.paneW - 66 - sW
                        NSColor(srgbRed: 245 / 255.0, green: 230 / 255.0, blue: 238 / 255.0, alpha: 1).setFill()
                        NSBezierPath(roundedRect: d.topRect(sx, d.cursorY, sW, sH), xRadius: 10, yRadius: 10).fill()
                        ("粉彩贴纸冲鸭" as NSString).draw(
                            in: d.topRect(sx + 10, d.cursorY + 42, 112, 26),
                            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: NSColor(srgbRed: 90/255, green: 40/255, blue: 70/255, alpha: 1)]
                        )
                        d.cursorY += sH + 14
                    }

                    // 4. Transparent big-text meme sticker directly on canvas (left, 28pt)
                    do {
                        ("收到！" as NSString).draw(
                            in: d.topRect(d.paneX + 74, d.cursorY, 120, 38),
                            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 28), .foregroundColor: theme.peerText]
                        )
                        d.cursorY += 48
                    }

                    // 5. Transparent medium-big meme sticker directly above a peer bubble
                    do {
                        ("牛逼" as NSString).draw(
                            in: d.topRect(d.paneX + 74, d.cursorY, 80, 26),
                            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 19), .foregroundColor: theme.peerText]
                        )
                        d.cursorY += 32
                    }

                    d.drawPeerBubble(sender: nil, text: "已确认发布版本没问题")

                    // 6. Transparent big-text meme sticker on right (self)
                    do {
                        ("好耶" as NSString).draw(
                            in: d.topRect(d.paneX + d.paneW - 180, d.cursorY, 100, 38),
                            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 28), .foregroundColor: theme.peerText]
                        )
                        d.cursorY += 48
                    }

                    d.drawSelfBubble(text: "辛苦各位明天复盘")
                }

                let (_, frameOpt) = try recognize(img, cfg: cfg)
                let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil")
                let joined = frame.bubbles.map(\.text).joined(separator: "\n")
                let senders = frame.bubbles.compactMap(\.senderLabel)

                XCTAssertFalse(joined.contains("马上改"), "[\(tag)] colorful cartoon sticker leaked: \(joined)")
                XCTAssertFalse(joined.contains("黑白熊猫头"), "[\(tag)] monochrome B&W panda-head sticker leaked: \(joined)")
                XCTAssertFalse(joined.contains("粉彩贴纸"), "[\(tag)] pastel sticker leaked: \(joined)")
                XCTAssertFalse(joined.contains("收到！"), "[\(tag)] transparent big-text sticker leaked: \(joined)")
                XCTAssertFalse(joined.contains("好耶"), "[\(tag)] right transparent big-text sticker leaked: \(joined)")
                XCTAssertFalse(senders.contains("牛逼"), "[\(tag)] transparent meme sticker hijacked senderLabel: \(senders)")
                XCTAssertEqual(frame.bubbles.count, 3, "[\(tag)] expected 3 real messages, got: \(frame.bubbles)")
            }
        }
    }

    // MARK: - 2c. Adversarial Images (Pure-White B&W Doc, Dark Terminal, WeChat-in-WeChat 7.5pt & 10pt, Photo Meme)

    func testAdversarialScreenshotsFiltered_LightAndDark_1xAnd2x() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            for scale in [CGFloat(1.0), CGFloat(2.0)] {
                let tag = "\(theme.name)@\(Int(scale))x"
                let cfg = RenderConfig(title: "对抗图片测试", theme: theme, scale: scale, logicalHeight: 1240)
                let img = renderWindow(cfg) { d in
                    d.drawPeerBubble(text: "真实文本基准线")

                    // A. Pure-white B&W document/table screenshot (no dark topbar)
                    do {
                        let x = d.paneX + 66, w: CGFloat = 280, h: CGFloat = 150
                        NSColor.white.setFill()
                        NSBezierPath(roundedRect: d.topRect(x, d.cursorY, w, h), xRadius: 4, yRadius: 4).fill()
                        NSColor(srgbRed: 210/255, green: 210/255, blue: 210/255, alpha: 1).setStroke()
                        NSBezierPath(rect: d.topRect(x + 12, d.cursorY + 40, w - 24, 90)).stroke()
                        ("季度财务核算明细表" as NSString).draw(
                            in: d.topRect(x + 16, d.cursorY + 12, 220, 20),
                            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.black]
                        )
                        ("项目编号 预算金额 审批状态" as NSString).draw(
                            in: d.topRect(x + 18, d.cursorY + 52, 240, 18),
                            withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black]
                        )
                        ("白底文档截图噪点文字" as NSString).draw(
                            in: d.topRect(x + 18, d.cursorY + 86, 240, 18),
                            withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black]
                        )
                        d.cursorY += h + 14
                    }

                    // B. Dark monochrome terminal screenshot with macOS traffic-light dots
                    do {
                        let w: CGFloat = 290, h: CGFloat = 130
                        let x = d.paneX + d.paneW - 66 - w
                        NSColor(srgbRed: 40/255, green: 40/255, blue: 42/255, alpha: 1).setFill()
                        NSBezierPath(roundedRect: d.topRect(x, d.cursorY, w, h), xRadius: 6, yRadius: 6).fill()
                        NSColor(srgbRed: 0.95, green: 0.35, blue: 0.32, alpha: 1).setFill()
                        NSBezierPath(ovalIn: d.topRect(x + 10, d.cursorY + 8, 8, 8)).fill()
                        NSColor(srgbRed: 0.96, green: 0.75, blue: 0.25, alpha: 1).setFill()
                        NSBezierPath(ovalIn: d.topRect(x + 22, d.cursorY + 8, 8, 8)).fill()
                        NSColor(srgbRed: 0.35, green: 0.80, blue: 0.38, alpha: 1).setFill()
                        NSBezierPath(ovalIn: d.topRect(x + 34, d.cursorY + 8, 8, 8)).fill()
                        ("$ swift test --parallel" as NSString).draw(
                            in: d.topRect(x + 14, d.cursorY + 34, 260, 18),
                            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor(srgbRed: 0.88, green: 0.88, blue: 0.90, alpha: 1)]
                        )
                        ("暗色终端截图噪点输出" as NSString).draw(
                            in: d.topRect(x + 14, d.cursorY + 62, 260, 18),
                            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor(srgbRed: 0.88, green: 0.88, blue: 0.90, alpha: 1)]
                        )
                        d.cursorY += h + 14
                    }

                    // C. Same-theme WeChat-in-WeChat shrunk screenshots (7.5pt AND 10pt mini-bubbles)
                    do {
                        let w: CGFloat = 270, h: CGFloat = 140
                        let x = d.paneX + 66
                        theme.canvasBG.setFill()
                        d.topRect(x, d.cursorY, w, h).fill()
                        theme.headerLine.setStroke()
                        NSBezierPath(roundedRect: d.topRect(x, d.cursorY, w, h), xRadius: 4, yRadius: 4).stroke()
                        theme.peerBubbleBG.setFill()
                        NSBezierPath(roundedRect: d.topRect(x + 18, d.cursorY + 14, 145, 21), xRadius: 3, yRadius: 3).fill()
                        ("套娃七号对方文字" as NSString).draw(
                            in: d.topRect(x + 24, d.cursorY + 18, 130, 14),
                            withAttributes: [.font: NSFont.systemFont(ofSize: 7.5), .foregroundColor: theme.peerText]
                        )
                        theme.selfBubbleBG.setFill()
                        NSBezierPath(roundedRect: d.topRect(x + w - 152, d.cursorY + 46, 136, 21), xRadius: 3, yRadius: 3).fill()
                        ("套娃七号绿色文字" as NSString).draw(
                            in: d.topRect(x + w - 146, d.cursorY + 50, 124, 14),
                            withAttributes: [.font: NSFont.systemFont(ofSize: 7.5), .foregroundColor: theme.selfText]
                        )
                        theme.peerBubbleBG.setFill()
                        NSBezierPath(roundedRect: d.topRect(x + 18, d.cursorY + 84, 170, 28), xRadius: 4, yRadius: 4).fill()
                        ("套娃十号放大截图文字" as NSString).draw(
                            in: d.topRect(x + 26, d.cursorY + 90, 155, 16),
                            withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: theme.peerText]
                        )
                        d.cursorY += h + 14
                    }

                    // D. Photo-with-caption meme
                    do {
                        let w: CGFloat = 220, h: CGFloat = 160
                        let x = d.paneX + d.paneW - 66 - w
                        NSColor(srgbRed: 0.15, green: 0.45, blue: 0.78, alpha: 1).setFill()
                        d.topRect(x, d.cursorY, w, 108).fill()
                        NSColor(srgbRed: 0.92, green: 0.65, blue: 0.20, alpha: 1).setFill()
                        NSBezierPath(ovalIn: d.topRect(x + 60, d.cursorY + 20, 100, 70)).fill()
                        NSColor.white.setFill()
                        d.topRect(x, d.cursorY + 108, w, 52).fill()
                        ("配图梗图底部字幕" as NSString).draw(
                            in: d.topRect(x + 26, d.cursorY + 122, 170, 24),
                            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: NSColor.black]
                        )
                        d.cursorY += h + 14
                    }

                    d.drawSelfBubble(text: "结尾真实确认消息")
                }

                let (_, frameOpt) = try recognize(img, cfg: cfg)
                let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil")
                let joined = frame.bubbles.map(\.text).joined(separator: "\n")
                XCTAssertFalse(joined.contains("季度财务核算"), "[\(tag)] pure-white B&W doc screenshot leaked: \(joined)")
                XCTAssertFalse(joined.contains("暗色终端截图"), "[\(tag)] dark monochrome terminal screenshot leaked: \(joined)")
                XCTAssertFalse(joined.contains("套娃七号"), "[\(tag)] WeChat-in-WeChat 7.5pt mini-bubble leaked: \(joined)")
                XCTAssertFalse(joined.contains("套娃十号"), "[\(tag)] WeChat-in-WeChat 10pt mini-bubble leaked: \(joined)")
                XCTAssertFalse(joined.contains("配图梗图"), "[\(tag)] photo-with-caption meme leaked: \(joined)")
                XCTAssertEqual(frame.bubbles.count, 2, "[\(tag)] expected only 2 real messages, got: \(frame.bubbles)")
            }
        }
    }

    // MARK: - 2d. Link Cards & File Cards (PDF/DOCX/XLSX/ZIP, Light & Dark, 1x & 2x)

    func testLinkCardsAndFileAttachmentCardsStayMergedAcross1xAnd2x() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            for scale in [CGFloat(1.0), CGFloat(2.0)] {
                let tag = "\(theme.name)@\(Int(scale))x"
                let cfg = RenderConfig(title: "卡片测试", theme: theme, scale: scale, logicalHeight: 1100)
                let img = renderWindow(cfg) { d in
                    d.drawLinkCard(
                        rightAligned: false,
                        title: "多智能体记忆架构白皮书",
                        summary: "深入对比本地证据链与向量检索的延迟差异",
                        domain: "rawmemory.app"
                    )
                    d.drawLinkCard(
                        rightAligned: true,
                        title: "发布上线核验清单汇总",
                        summary: "包含端到端测试指标与回滚预案说明",
                        domain: "docs.example.com"
                    )
                    d.drawFileCard(
                        rightAligned: false,
                        filename: "系统架构评审报告.pdf",
                        sizeText: "2.4 MB",
                        iconColor: NSColor(srgbRed: 0.86, green: 0.22, blue: 0.20, alpha: 1),
                        badgeText: "PDF"
                    )
                    d.drawFileCard(
                        rightAligned: true,
                        filename: "接口需求说明文档.docx",
                        sizeText: "842 KB",
                        iconColor: NSColor(srgbRed: 0.18, green: 0.44, blue: 0.82, alpha: 1),
                        badgeText: "DOC"
                    )
                    d.drawFileCard(
                        rightAligned: false,
                        filename: "季度性能压测数据.xlsx",
                        sizeText: "1.6 MB",
                        iconColor: NSColor(srgbRed: 0.16, green: 0.62, blue: 0.34, alpha: 1),
                        badgeText: "XLS"
                    )
                    d.drawFileCard(
                        rightAligned: true,
                        filename: "日志归档快照包.zip",
                        sizeText: "18.5 MB",
                        iconColor: NSColor(srgbRed: 0.52, green: 0.42, blue: 0.72, alpha: 1),
                        badgeText: "ZIP"
                    )
                }

                let (_, frameOpt) = try recognize(img, cfg: cfg)
                let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil")
                let joined = frame.bubbles.map(\.text).joined(separator: "\n")
                XCTAssertEqual(frame.bubbles.count, 6, "[\(tag)] expected 6 merged cards, got \(frame.bubbles.count): \(frame.bubbles)")
                XCTAssertTrue(joined.contains("多智能体记忆架构白皮书"), "[\(tag)] peer link card missing")
                XCTAssertTrue(joined.contains("发布上线核验清单汇总"), "[\(tag)] self link card missing")
                XCTAssertTrue(joined.contains("系统架构评审报告") && joined.contains("2.4 MB"), "[\(tag)] PDF card missing")
                XCTAssertTrue(joined.contains("接口需求说明文档") && joined.contains("842 KB"), "[\(tag)] DOCX card missing")
                XCTAssertTrue(joined.contains("性能压测数据") && joined.contains("1.6 MB"), "[\(tag)] XLSX card missing")
                XCTAssertTrue(joined.contains("日志归档快照包") && joined.contains("18.5 MB"), "[\(tag)] ZIP card missing")
                if frame.bubbles.count == 6 {
                    XCTAssertEqual(frame.bubbles[0].side, .peer, "[\(tag)] link0 side")
                    XCTAssertEqual(frame.bubbles[1].side, .selfUser, "[\(tag)] link1 side")
                    XCTAssertEqual(frame.bubbles[2].side, .peer, "[\(tag)] pdf side")
                    XCTAssertEqual(frame.bubbles[3].side, .selfUser, "[\(tag)] docx side")
                    XCTAssertEqual(frame.bubbles[4].side, .peer, "[\(tag)] xlsx side")
                    XCTAssertEqual(frame.bubbles[5].side, .selfUser, "[\(tag)] zip side")
                }
            }
        }
    }

    // MARK: - 2e. Complex Elements (Quotes, 10-Line Wrapped, Merged-Forward, Voice-to-Text, System Notices, Red-Packet/Transfer)

    func testComplexChatElementsAndSystemNoticeSenderGuard() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            for scale in [CGFloat(1.0), CGFloat(2.0)] {
                let tag = "\(theme.name)@\(Int(scale))x"
                let cfg = RenderConfig(title: "复杂元素测试群 (9)", theme: theme, scale: scale, logicalHeight: 1450)
                let longWrapped = """
                第一行先确认整体发布节奏和关键依赖项
                第二行数据库迁移脚本需要在灰度环境先验证
                第三行客户端缓存清理策略要兼容旧版本配置
                第四行监控告警阈值同步调整到五分钟窗口
                第五行文档和变更日志统一放到发行说明里
                第六行安全审计重点检查本地接口访问控制
                第七行压测报告需要覆盖高并发写入场景
                第八行回滚预案必须能在两分钟内完成切换
                第九行验收通过后由值班同学负责正式切流
                第十行全部完成后在群里同步最终结果通知
                """

                let img = renderWindow(cfg) { d in
                    d.drawPeerBubble(sender: "张明", text: "这个方案我觉得可以推进")
                    d.drawQuoteChip(rightAligned: false, text: "李华: 建议把鉴权逻辑抽到公共模块", gapAbove: 3)

                    d.drawSelfBubble(text: "同意我今晚先把接口改好")
                    d.drawQuoteChip(rightAligned: true, text: "张明: 这个方案我觉得可以推进并且同步补齐全部单测用例覆盖边界情况", gapAbove: 2, maxWidth: 560)

                    d.drawPeerBubble(sender: "王五", text: longWrapped, maxWidth: 380)

                    d.drawMergedForwardCard(
                        rightAligned: false,
                        title: "群聊的聊天记录",
                        lines: [
                            "Alice: 先确定核心指标口径",
                            "Bob: 建议按日活和留存拆分",
                            "Charlie: 我下午整理完发出来",
                        ]
                    )

                    d.drawPeerBubble(sender: "赵六", text: "12\"", gapAfter: 4)
                    d.drawPeerBubble(sender: nil, text: "刚开完会大家对下周上线节奏没有异议")

                    d.drawSystemNotice("以下为新消息")
                    d.drawSystemNotice("你撤回了一条消息 重新编辑")
                    d.drawSystemNotice("张明拍了拍李四的肩膀说干得漂亮", leftAlignedNearEdge: true)
                    d.drawPeerBubble(sender: nil, text: "系统通知后面紧跟的正常消息")

                    d.drawRedPacketOrTransfer(rightAligned: false, mainText: "恭喜发财，大吉大利", subText: "已被领完", footer: "微信红包")
                    d.drawRedPacketOrTransfer(rightAligned: true, mainText: "¥100.00", subText: "已被接收", footer: "微信转账")
                }

                let (_, frameOpt) = try recognize(img, cfg: cfg)
                let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil")
                let joined = frame.bubbles.map(\.text).joined(separator: "\n")
                let senders = frame.bubbles.compactMap(\.senderLabel)

                XCTAssertTrue(joined.contains("这个方案我觉得可以推进"), "[\(tag)] peer bubble with quote missing")
                XCTAssertTrue(joined.contains("同意我今晚先把接口改好"), "[\(tag)] self green bubble with tight quote chip dropped")

                let longBubbles = frame.bubbles.filter { $0.text.contains("第一行") || $0.text.contains("第十行") }
                XCTAssertEqual(longBubbles.count, 1, "[\(tag)] 10-line wrapped bubble fragmented")
                if let lb = longBubbles.first {
                    XCTAssertTrue(lb.text.contains("第一行") && lb.text.contains("第十行"), "[\(tag)] 10-line bubble lost lines")
                }

                XCTAssertTrue(joined.contains("群聊的聊天记录") && joined.contains("先确定核心指标口径"), "[\(tag)] merged-forward card missing")
                XCTAssertTrue(joined.contains("刚开完会大家对下周上线节奏没有异议"), "[\(tag)] voice-to-text missing")
                XCTAssertFalse(joined.contains("撤回了一条消息"), "[\(tag)] recall notice leaked")
                XCTAssertFalse(joined.contains("以下为新消息"), "[\(tag)] new-messages notice leaked")
                XCTAssertFalse(joined.contains("微信红包") || joined.contains("微信转账"), "[\(tag)] red packet/transfer footer leaked")
                XCTAssertFalse(senders.contains { $0.contains("拍了拍") }, "[\(tag)] system notice hijacked senderLabel: \(senders)")
                XCTAssertTrue(joined.contains("系统通知后面紧跟的正常消息"), "[\(tag)] peer bubble after system notice missing")
            }
        }
    }

    // MARK: - 2f. Viewport-Clipped Bubbles & Tall Window Clip Threshold

    func testViewportClippedBubblesTopAndBottomAndTallWindowNoFalsePositive() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            for scale in [CGFloat(1.0), CGFloat(2.0)] {
                let tag = "\(theme.name)@\(Int(scale))x"
                let cfg = RenderConfig(title: "裁切边界测试", theme: theme, scale: scale, logicalHeight: 720, headerHeight: 66, inputHeight: 180)
                let img = renderWindow(cfg) { d in
                    d.drawPeerBubble(text: "被顶部导航栏遮挡的上半行内容\n露在顶部的下半行完整文字", atY: cfg.headerHeight - 20)
                    d.drawSelfBubble(text: "中间完全可见的绿色消息", atY: cfg.headerHeight + 130)
                    d.drawPeerBubble(text: "露在底部的上半行完整文字\n被底部输入框遮挡的下半行内容", atY: d.chatBottomY - 30)
                }

                let (_, frameOpt) = try recognize(img, cfg: cfg)
                let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil")
                XCTAssertEqual(frame.bubbles.count, 3, "[\(tag)] expected 3 bubbles")
                if frame.bubbles.count == 3 {
                    XCTAssertTrue(frame.bubbles[0].isTopClipped, "[\(tag)] top bubble must be flagged isTopClipped")
                    XCTAssertFalse(frame.bubbles[1].isTopClipped || frame.bubbles[1].isBottomClipped, "[\(tag)] middle bubble must not be clipped")
                    XCTAssertTrue(frame.bubbles[2].isBottomClipped, "[\(tag)] bottom bubble must be flagged isBottomClipped")
                }
            }
        }

        // Tall 1300pt window: unclipped bubble 12pt below header must NOT false-positive isTopClipped
        let cfgTall = RenderConfig(title: "高屏裁切误判", theme: .wechat421Light, scale: 2.0, logicalWidth: 1200, logicalHeight: 1300, headerHeight: 66, inputHeight: 180)
        let imgTall = renderWindow(cfgTall) { d in
            d.drawPeerBubble(text: "顶部完全可见未裁切气泡", atY: cfgTall.headerHeight + 12)
            d.drawSelfBubble(text: "第二条回复消息", atY: cfgTall.headerHeight + 90)
        }
        let (_, frameTall) = try recognize(imgTall, cfg: cfgTall)
        XCTAssertEqual(frameTall?.bubbles.first?.isTopClipped, false)
    }

    // MARK: - 3. Window Geometry & Layout Extremes

    func testUltraWideCompactPopoutAndRightDrawerLayouts() throws {
        // 1. Ultra-wide 2000x900 (1x & 2x) with 300pt sidebar (0.15)
        for scale in [CGFloat(1.0), CGFloat(2.0)] {
            let tag = "2000x900@\(Int(scale))x"
            let cfg = RenderConfig(title: "超宽屏技术群 (15)", theme: .wechat421Light, scale: scale, logicalWidth: 2000, logicalHeight: 900, sidebarWidth: 300, headerHeight: 66, inputHeight: 190)
            let img = renderWindow(cfg) { d in
                d.drawTimeDivider("10:30")
                d.drawPeerBubble(sender: "陈工", text: "超宽屏左侧气泡首字不能被裁切")
                d.drawSelfBubble(text: "收到我这边核验一下显示效果")
            }
            let (geo, frameOpt) = try recognize(img, cfg: cfg)
            XCTAssertLessThan(abs(geo.paneLeft - 0.15), 0.02, "[\(tag)] paneLeft=\(geo.paneLeft) missed 300pt sidebar")
            let frame = try XCTUnwrap(frameOpt, "[\(tag)] ultra-wide window returned nil")
            XCTAssertEqual(frame.title, "超宽屏技术群")
            XCTAssertEqual(frame.bubbles.count, 2)
            XCTAssertTrue(frame.bubbles[0].text.contains("超宽屏左侧气泡首字不能被裁切"))
        }

        // 2. Standalone popout window (no sidebar) with both named AND empty CGWindowName
        let cfgPop = RenderConfig(title: "独立弹窗联调", theme: .wechat421Light, scale: 2.0, logicalWidth: 760, logicalHeight: 700, sidebarWidth: 0)
        let imgPop = renderWindow(cfgPop) { d in
            d.drawPeerBubble(text: "弹窗没有侧边栏左侧文字应完整保留", maxWidth: 420)
            d.drawSelfBubble(text: "确认弹窗模式识别正常")
        }
        let (geoPopNamed, fPopNamed) = try recognize(imgPop, cfg: cfgPop, windowTitle: "独立弹窗联调", windowTitleHint: "独立弹窗联调")
        XCTAssertLessThan(geoPopNamed.paneLeft, 0.05)
        XCTAssertEqual(fPopNamed?.bubbles.count, 2)

        let (geoPopEmpty, fPopEmpty) = try recognize(imgPop, cfg: cfgPop, windowTitle: "", windowTitleHint: nil)
        XCTAssertLessThan(geoPopEmpty.paneLeft, 0.05)
        XCTAssertEqual(fPopEmpty?.title, "独立弹窗联调")
        XCTAssertEqual(fPopEmpty?.bubbles.count, 2)

        // 3. Right-side "聊天信息" drawer (~260pt) open in BOTH Light & Dark Mode
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            let tag = "Drawer-\(theme.name)"
            let cfgD = RenderConfig(
                title: "项目核心群 (18)",
                theme: theme,
                scale: 2.0,
                logicalWidth: 1120,
                logicalHeight: 800,
                sidebarWidth: 280,
                headerHeight: 66,
                inputHeight: 180,
                rightDrawerWidth: 260,
                inputDraftText: "抽屉打开时草稿不能泄露"
            )
            let imgD = renderWindow(cfgD) { d in
                d.drawTimeDivider("15:40")
                d.drawPeerBubble(sender: "Alice", text: "右侧聊天信息抽屉打开时消息要干净")
                d.drawSelfBubble(text: "好的收到我马上确认")
                d.drawLinkCard(rightAligned: true, title: "右侧抽屉下的自发链接卡片", summary: "验证自发卡片不会被判成对方", domain: "example.com")
            }
            let (geoD, frameOpt) = try recognize(imgD, cfg: cfgD)
            XCTAssertLessThan(geoD.paneRight, 0.80, "[\(tag)] paneRight must exclude 260pt right drawer: \(geoD.paneRight)")
            let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil")
            let joined = frame.bubbles.map(\.text).joined(separator: "\n")
            XCTAssertFalse(joined.contains("查找聊天内容"), "[\(tag)] leaked drawer text")
            XCTAssertFalse(joined.contains("消息免打扰"), "[\(tag)] leaked drawer text")
            XCTAssertFalse(joined.contains("每周五下午同步进度"), "[\(tag)] leaked drawer announcement")
            XCTAssertFalse(joined.contains("草稿不能泄露"), "[\(tag)] leaked input draft")
            XCTAssertEqual(frame.bubbles.count, 3, "[\(tag)] expected 3 real messages, got: \(frame.bubbles)")
            if frame.bubbles.count == 3 {
                XCTAssertEqual(frame.bubbles[0].side, .peer)
                XCTAssertEqual(frame.bubbles[0].senderLabel, "Alice")
                XCTAssertEqual(frame.bubbles[0].timeLabel, "15:40")
                XCTAssertEqual(frame.bubbles[1].side, .selfUser)
                XCTAssertEqual(frame.bubbles[2].side, .selfUser)
            }
        }

        // 4. Compact 800x460 window with tall 200pt input box + quoted-reply pill inside input box
        let cfgIn = RenderConfig(title: "输入栏泄漏测试", theme: .wechat421Light, scale: 2.0, logicalWidth: 800, logicalHeight: 460, sidebarWidth: 230, headerHeight: 60, inputHeight: 200)
        let imgIn = renderWindow(cfgIn) { d in
            d.drawPeerBubble(text: "正常聊天消息一条")
        }
        let pixW = Int(cfgIn.logicalWidth * cfgIn.scale), pixH = Int(cfgIn.logicalHeight * cfgIn.scale)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixW, pixelsHigh: pixH,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.size = NSSize(width: cfgIn.logicalWidth, height: cfgIn.logicalHeight)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current!.cgContext.draw(imgIn, in: CGRect(x: 0, y: 0, width: cfgIn.logicalWidth, height: cfgIn.logicalHeight))
        let pillRect = NSRect(x: 254, y: cfgIn.logicalHeight - 290 - 34, width: 260, height: 34)
        QATheme.wechat421Light.peerBubbleBG.setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: 5, yRadius: 5).fill()
        ("回复张三: 输入框待发引用条" as NSString).draw(
            in: NSRect(x: 266, y: cfgIn.logicalHeight - 298 - 20, width: 236, height: 20),
            withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: QATheme.wechat421Light.peerText]
        )
        NSGraphicsContext.restoreGraphicsState()
        let (geoIn, frameIn) = try recognize(rep.cgImage!, cfg: cfgIn)
        XCTAssertGreaterThan(geoIn.inputFloor, 0.40)
        XCTAssertFalse(frameIn?.bubbles.map(\.text).joined().contains("输入框待发引用条") ?? false)
    }

    func testHeaders_BoxGlyphFallback_Emoji_GroupCounts_SpecialStreams_WideSelfQuote() throws {
        // 1. Box-glyph / icon-artifact header ("口口") must fall back instead of returning .rejectedNonChat
        let cfgBox = RenderConfig(title: "口口", theme: .wechat421Light, scale: 2.0)
        let imgBox = renderWindow(cfgBox) { d in
            d.drawPeerBubble(text: "图标昵称联系人消息不能被误当成非聊天页")
            d.drawSelfBubble(text: "好的收到")
        }
        let (_, frameBox) = try recognize(imgBox, cfg: cfgBox, fallbackTitle: "当前微信会话")
        let unwrappedBox = try XCTUnwrap(frameBox)
        XCTAssertTrue(unwrappedBox.usedFallbackTitle)
        XCTAssertEqual(unwrappedBox.bubbles.count, 2)

        // 2. Pure-emoji headers fall back cleanly
        for emoji in ["🐧", "🐧🐱"] {
            let cfg = RenderConfig(title: emoji, theme: .wechat421Light, scale: 2.0)
            let img = renderWindow(cfg) { d in
                d.drawPeerBubble(text: "企鹅联系人消息")
                d.drawSelfBubble(text: "确认回复")
            }
            let (_, f) = try recognize(img, cfg: cfg, fallbackTitle: "当前微信会话")
            XCTAssertEqual(f?.usedFallbackTitle, true)
            XCTAssertEqual(f?.bubbles.count, 2)
        }

        // 3. Group (1) vs (23) + muted bell
        let cfg1 = RenderConfig(title: "备忘录 (1)", theme: .wechat421Light, scale: 2.0, titleSuffixBell: true)
        let (_, f1) = try recognize(renderWindow(cfg1) { $0.drawSelfBubble(text: "单人群测试") }, cfg: cfg1)
        XCTAssertEqual(f1?.title, "备忘录")
        XCTAssertEqual(f1?.isGroup, false)

        let cfg23 = RenderConfig(title: "核心研发群 (23)", theme: .wechat421Light, scale: 2.0, titleSuffixBell: true)
        let (_, f23) = try recognize(renderWindow(cfg23) { $0.drawPeerBubble(sender: "李四", text: "二十三人群测试") }, cfg: cfg23)
        XCTAssertEqual(f23?.title, "核心研发群")
        XCTAssertEqual(f23?.isGroup, true)

        // 4. Special system streams vs 文件传输助手
        for (hdr, shouldCapture) in [("服务通知", false), ("订阅号消息", false), ("微信支付", false), ("文件传输助手", true)] {
            let cfg = RenderConfig(title: hdr, theme: .wechat421Light, scale: 2.0)
            let (_, frame) = try recognize(renderWindow(cfg) { $0.drawPeerBubble(text: "测试消息内容一条") }, cfg: cfg, fallbackTitle: "当前微信会话")
            if shouldCapture {
                XCTAssertEqual(frame?.title, hdr)
            } else {
                XCTAssertNil(frame, "Non-chat stream '\(hdr)' must return nil even with fallbackTitle")
            }
        }

        // 5. Wide right-aligned quote chip under self green bubble stays .selfUser
        let cfgQ = RenderConfig(title: "引用归属测试", theme: .wechat421Light, scale: 2.0, logicalWidth: 900, logicalHeight: 700, sidebarWidth: 300)
        let imgQ = renderWindow(cfgQ) { d in
            d.drawSelfBubble(text: "好的我马上改")
            d.drawQuoteChip(rightAligned: true, text: "张明: 这是一段非常长的被引用原文用于验证右侧宽引用条归属不会翻转", gapAbove: 4, maxWidth: 440)
        }
        let (_, frameQ) = try recognize(imgQ, cfg: cfgQ)
        let quoteBubble = try XCTUnwrap(frameQ?.bubbles.first(where: { $0.text.contains("被引用原文") }))
        XCTAssertEqual(quoteBubble.side, .selfUser)
    }

    func testBuildBubbles_VerticalOverlapMergeAndHorizontalRowSortAndRecallReedit() {
        let rec = WeChatFrameRecognizer()

        // Vertical 0.002 bounding-box overlap stays 1 bubble
        let wrappedObs: [WeChatFrameRecognizer.ObsItem] = [
            .init(text: "深入对比本地证据链与向量检索的延", x: 0.32, y: 0.600, w: 0.22, h: 0.022, confidence: 0.9, isGreen: false, surface: .peerBubble),
            .init(text: "迟差异与成本曲线", x: 0.32, y: 0.580, w: 0.14, h: 0.022, confidence: 0.9, isGreen: false, surface: .peerBubble),
        ]
        let wrappedBubbles = rec.buildBubbles(observations: wrappedObs, paneLeft: 0.25, inputFloor: 0.20, isGroup: false, rgba: nil)
        XCTAssertEqual(wrappedBubbles.count, 1)

        // Same-line horizontal fragments with 0.0016 y jitter stay ordered left-to-right and merged
        let horizObs: [WeChatFrameRecognizer.ObsItem] = [
            .init(text: "左半句内容", x: 0.32, y: 0.5004, w: 0.10, h: 0.020, confidence: 0.9, isGreen: false, surface: .peerBubble),
            .init(text: "右半句内容", x: 0.43, y: 0.5020, w: 0.10, h: 0.020, confidence: 0.9, isGreen: false, surface: .peerBubble),
        ]
        let horizBubbles = rec.buildBubbles(observations: horizObs, paneLeft: 0.25, inputFloor: 0.20, isGroup: false, rgba: nil)
        XCTAssertEqual(horizBubbles.count, 1)
        XCTAssertEqual(horizBubbles.first?.text, "左半句内容 右半句内容")

        // Recall notice with "重新编辑" is filtered out
        let recallObs: [WeChatFrameRecognizer.ObsItem] = [
            .init(text: "你撤回了一条消息 重新编辑", x: 0.45, y: 0.50, w: 0.20, h: 0.020, confidence: 0.9, isGreen: false, surface: .peerBubble),
            .init(text: "正常消息保留一条", x: 0.32, y: 0.40, w: 0.15, h: 0.020, confidence: 0.9, isGreen: false, surface: .peerBubble),
        ]
        let recallBubbles = rec.buildBubbles(observations: recallObs, paneLeft: 0.25, inputFloor: 0.20, isGroup: false, rgba: nil)
        XCTAssertEqual(recallBubbles.map(\.text), ["正常消息保留一条"])
    }

    // MARK: - 4. TimelineStitcher, Scope Backfill, HeaderHash, AutoScroller & CaptureBoundary

    func testTimelineStitcher_RepeatedMessages_GapTimeReset_PostGapBackfill_ClippedSliverPreserved() {
        // 1. Repeated short tokens ["收到", "收到"] must NOT beat strong unique anchor and invert direction
        let sRep = TimelineStitcher()
        _ = sRep.ingestFrame(title: "群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, text: "讨论方案细节一条较长消息"),
            CapturedBubble(side: .selfUser, text: "收到", isGreen: true),
            CapturedBubble(side: .selfUser, text: "收到", isGreen: true),
        ], preferredGapDirection: .up)
        let rRep = sRep.ingestFrame(title: "群", isGroup: true, bubbles: [
            CapturedBubble(side: .selfUser, text: "收到", isGreen: true),
            CapturedBubble(side: .selfUser, text: "收到", isGreen: true),
            CapturedBubble(side: .peer, text: "讨论方案细节一条较长消息"),
        ], preferredGapDirection: .up)
        XCTAssertEqual(rRep.direction, .up)
        let dRep = sRep.buildDraft(source: .ocrAutoScroll)
        XCTAssertEqual(dRep.messages.map(\.text), [
            "收到", "收到", "讨论方案细节一条较长消息", "收到", "收到",
        ])
        XCTAssertEqual(Set(dRep.messages.map(\.id)).count, 5)

        // 2. activeTimeLabel resets across a gap marker (no old timestamp bleed)
        let sGap = TimelineStitcher()
        _ = sGap.ingestFrame(title: "群", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "今天下午最新的消息没有带时间戳"),
            CapturedBubble(side: .selfUser, text: "今天下午最新的第二条回复消息", isGreen: true),
        ], preferredGapDirection: .up)
        _ = sGap.ingestFrame(title: "群", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "上周一的历史讨论第一条消息", timeLabel: "2026-12-10 09:00"),
            CapturedBubble(side: .peer, text: "上周一的历史讨论第二条消息"),
        ], preferredGapDirection: .up)
        XCTAssertNil(sGap.buildDraft(source: .ocrAutoScroll).messages.last?.timeLabel)

        // 3. Post-gap upward stitching aligns against trailing segment (no order scramble or duplicate M20)
        let stale = TimelineStitcher()
        _ = stale.ingestFrame(title: "产品群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, text: "历史第一条很长的消息内容M1"),
            CapturedBubble(side: .peer, text: "历史第二条很长的消息内容M2"),
        ], preferredGapDirection: .down)
        _ = stale.ingestFrame(title: "产品群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, text: "底部最新消息内容M20"),
            CapturedBubble(side: .selfUser, text: "底部最新回复内容M21", isGreen: true),
        ], preferredGapDirection: .down)
        let rSeg = stale.ingestFrame(title: "产品群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, text: "倒数第四条消息内容M18"),
            CapturedBubble(side: .peer, text: "倒数第三条消息内容M19"),
            CapturedBubble(side: .peer, text: "底部最新消息内容M20"),
        ], preferredGapDirection: .up)
        XCTAssertEqual(rSeg.direction, .up)
        XCTAssertEqual(rSeg.gapCount, 1)
        let segTexts = stale.buildDraft(source: .ambientOCR).messages.filter { !$0.isGapMarker }.map(\.text)
        XCTAssertEqual(segTexts, [
            "历史第一条很长的消息内容M1",
            "历史第二条很长的消息内容M2",
            "倒数第四条消息内容M18",
            "倒数第三条消息内容M19",
            "底部最新消息内容M20",
            "底部最新回复内容M21",
        ])

        // 4. Clipped top entry is NOT silently deleted when replacementPrefix is empty
        let sClip = TimelineStitcher()
        _ = sClip.ingestFrame(title: "群", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "顶部裁切露出的第一条尾部", isTopClipped: true),
            CapturedBubble(side: .peer, text: "第二条完整锚点消息内容"),
            CapturedBubble(side: .selfUser, text: "第三条完整锚点回复内容", isGreen: true),
            CapturedBubble(side: .peer, text: "第四条完整尾部消息内容"),
        ])
        _ = sClip.ingestFrame(title: "群", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "第二条完整锚点消息内容"),
            CapturedBubble(side: .selfUser, text: "第三条完整锚点回复内容", isGreen: true),
            CapturedBubble(side: .peer, text: "底部微弱", isBottomClipped: true),
        ], preferredGapDirection: .up)
        XCTAssertTrue(sClip.buildDraft(source: .ocrAutoScroll).messages.map(\.text).contains("顶部裁切露出的第一条尾部"))
    }

    func testAmbientBackfillSatisfactionDoesNotShortCircuitOnDisconnectedArchive() {
        let ref = ISO8601DateFormatter().date(from: "2026-12-20T08:00:00Z")!

        // Disconnected yesterday archive MUST NOT short-circuit `.today` backfill on step 0!
        let storedYesterday = [ChatMessage(sender: "Alice", side: .peer, text: "昨天存盘的旧消息完整内容", timeLabel: "2026-12-19 18:00")]
        let currentScreenToday = (1...5).map {
            ChatMessage(sender: "Alice", side: .peer, text: "今天底部第\($0)条消息内容", timeLabel: "2026-12-20 15:5\($0)")
        }
        XCTAssertFalse(
            AmbientWeChatCollector.isBackfillSatisfied(
                scope: .today,
                freshMessages: currentScreenToday,
                storedMessages: storedYesterday,
                referenceDate: ref
            )
        )

        // Once fresh scroll connects to yesterday's stored message, `.today` IS satisfied!
        let connectedFresh = [storedYesterday[0]] + currentScreenToday
        XCTAssertTrue(
            AmbientWeChatCollector.isBackfillSatisfied(
                scope: .today,
                freshMessages: connectedFresh,
                storedMessages: storedYesterday,
                referenceDate: ref
            )
        )

        // Disconnected old 50-message archive MUST NOT short-circuit `.last30`!
        let oldArchive50 = (1...50).map { ChatMessage(sender: "Alice", side: .peer, text: "上个月归档的第\($0)条完整消息") }
        XCTAssertFalse(
            AmbientWeChatCollector.isBackfillSatisfied(
                scope: .last30,
                freshMessages: currentScreenToday,
                storedMessages: oldArchive50,
                referenceDate: ref
            )
        )

        // mergeUniqueCountMessages preserves genuinely repeated identical messages ("收到" x3)
        let storedOne = [ChatMessage(id: "s1", sender: "我", side: .selfUser, text: "收到")]
        let capturedThree = [
            ChatMessage(id: "c1", sender: "我", side: .selfUser, text: "收到"),
            ChatMessage(id: "c2", sender: "我", side: .selfUser, text: "收到"),
            ChatMessage(id: "c3", sender: "我", side: .selfUser, text: "收到"),
        ]
        let mergedCount = AmbientWeChatCollector.mergeUniqueCountMessages(stored: storedOne, captured: capturedThree)
        XCTAssertEqual(mergedCount.count, 3, "Genuine repeated '收到' messages must not collapse to 1")
    }

    @MainActor
    func testHeaderHashAutoScrollerCalibrationGeometryAndCaptureBoundary() {
        let rec = WeChatFrameRecognizer()
        var hashes: [String: String] = [:]
        for emoji in ["🐧", "🐱", "🔥"] {
            let cfg = RenderConfig(title: emoji, theme: .wechat421Light, scale: 2.0)
            let img = renderWindow(cfg) { $0.drawPeerBubble(text: "测试消息") }
            let geo = rec.inspectGeometryAndHash(cgImage: img, windowFrameWidth: cfg.logicalWidth, windowFrameHeight: cfg.logicalHeight, windowTitle: "微信")
            hashes[emoji] = rec.computeHeaderHash(cgImage: img, paneLeft: geo.paneLeft, paneRight: geo.paneRight, headerBottom: geo.headerBottom)
        }
        XCTAssertEqual(Set(hashes.values).count, 3)

        // AutoScroller: .gapUp must NOT prematurely lock hasCalibratedDirection
        let scroller = AutoScroller()
        scroller.resetForSession()
        scroller.observeStitchDirection(.gapUp)
        XCTAssertFalse(scroller.hasCalibratedDirection)
        scroller.observeStitchDirection(.down)
        XCTAssertTrue(scroller.hasCalibratedDirection)
        XCTAssertTrue(scroller.isInvertedSign)

        // Compact 800x460 scroll distance leaves >= 45% overlap
        let compactCtx = AutoScroller.StepContext(
            windowFrame: CGRect(x: 100, y: 100, width: 800, height: 460),
            paneLeft: 230.0 / 800.0,
            inputFloor: 190.0 / 460.0
        )
        let scrollFrac = Double(compactCtx.stepScrollPixels) / 210.0
        XCTAssertLessThanOrEqual(scrollFrac, 0.55)

        // Right-drawer scrollPoint stays centered inside chat pane (well left of 260pt drawer)
        let drawerCtx = AutoScroller.StepContext(
            windowFrame: CGRect(x: 100, y: 100, width: 860, height: 700),
            paneLeft: 240.0 / 860.0,
            paneRight: 600.0 / 860.0,
            inputFloor: 180.0 / 700.0
        )
        XCTAssertLessThan(drawerCtx.scrollPoint.x, 600.0)
        XCTAssertGreaterThan(drawerCtx.scrollPoint.x, 400.0)

        // CaptureBoundary: system windows ignored, popout chat names containing keywords preserved
        XCTAssertTrue(CaptureBoundary.isIgnoredWindowTitle("朋友圈"))
        XCTAssertTrue(CaptureBoundary.isIgnoredWindowTitle("小程序"))
        XCTAssertTrue(CaptureBoundary.isIgnoredWindowTitle("图片查看 - photo.png"))
        XCTAssertTrue(CaptureBoundary.isIgnoredWindowTitle("Settings"))
        XCTAssertFalse(CaptureBoundary.isIgnoredWindowTitle("小程序研发群"))
        XCTAssertFalse(CaptureBoundary.isIgnoredWindowTitle("视频号增长组"))
        XCTAssertFalse(CaptureBoundary.isIgnoredWindowTitle("朋友圈运营讨论"))
        XCTAssertFalse(CaptureBoundary.isIgnoredWindowTitle("AI Settings Discussion"))
    }

    // MARK: - 5. v0.5.9 Multi-Message Garble & Screenshot Leakage Regressions

    func testMobileAndDesktopWeChatInWeChatScreenshotsFiltered_LightAndDark() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            let tag = "\(theme.name)@2x"
            let cfg = RenderConfig(title: "套娃截图专项测试", theme: theme, scale: 2.0, logicalHeight: 1520)
            let img = renderWindow(cfg) { d in
                d.drawPeerBubble(text: "前置真实对话基准消息")

                // 1) Portrait iOS Light-Mode WeChat group screenshot (#EDEDED canvas + header (24) + hairline
                //    + gray invite notice + white peer bubbles + green bubble + avatars + "群聊的聊天记录" inside)
                do {
                    let w: CGFloat = 280, h: CGFloat = 340
                    let x = d.paneX + 66
                    let bg = theme.isDark
                        ? NSColor(srgbRed: 25/255, green: 25/255, blue: 25/255, alpha: 1)
                        : NSColor(srgbRed: 237/255, green: 237/255, blue: 237/255, alpha: 1)
                    let innerPeer = theme.isDark
                        ? NSColor(srgbRed: 44/255, green: 44/255, blue: 46/255, alpha: 1)
                        : NSColor.white
                    let innerText = theme.isDark ? NSColor(white: 0.9, alpha: 1) : NSColor(white: 0.12, alpha: 1)
                    bg.setFill()
                    NSBezierPath(roundedRect: d.topRect(x, d.cursorY, w, h), xRadius: 6, yRadius: 6).fill()
                    // Group header + horizontal nav hairline
                    ("项目讨论组 (24)" as NSString).draw(
                        in: d.topRect(x + 74, d.cursorY + 12, 150, 20),
                        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: innerText]
                    )
                    NSColor(white: theme.isDark ? 0.22 : 0.82, alpha: 1).setFill()
                    d.topRect(x, d.cursorY + 38, w, 1.5).fill()
                    // Centered gray group invite notice
                    ("“张三”邀请你和“李四、王五、赵六”加入了群聊" as NSString).draw(
                        in: d.topRect(x + 24, d.cursorY + 50, w - 48, 32),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 9.5), .foregroundColor: NSColor.gray]
                    )
                    // Left colorful avatar + multi-line white peer bubble inside screenshot
                    NSColor(srgbRed: 0.85, green: 0.35, blue: 0.25, alpha: 1).setFill()
                    NSBezierPath(roundedRect: d.topRect(x + 12, d.cursorY + 98, 24, 24), xRadius: 4, yRadius: 4).fill()
                    innerPeer.setFill()
                    NSBezierPath(roundedRect: d.topRect(x + 42, d.cursorY + 98, 185, 58), xRadius: 4, yRadius: 4).fill()
                    ("先拉个同步群统一部署\n可按需转发群聊的聊天记录" as NSString).draw(
                        in: d.topRect(x + 50, d.cursorY + 104, 170, 46),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: innerText]
                    )
                    // Inner green self bubble inside peer-sent screenshot
                    theme.selfBubbleBG.setFill()
                    NSBezierPath(roundedRect: d.topRect(x + w - 160, d.cursorY + 174, 118, 34), xRadius: 4, yRadius: 4).fill()
                    ("套娃绿色内嵌回复" as NSString).draw(
                        in: d.topRect(x + w - 152, d.cursorY + 182, 104, 18),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: theme.selfText]
                    )
                    // Bottom input bar of mobile screenshot
                    (theme.isDark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
                    d.topRect(x, d.cursorY + h - 38, w, 38).fill()
                    d.cursorY += h + 16
                }

                // 2) Self-sent same-theme macOS WeChat screenshot with multi-line (> 45pt tall) floating inner peer bubbles
                do {
                    let w: CGFloat = 310, h: CGFloat = 210
                    let x = d.paneX + d.paneW - 66 - w
                    theme.canvasBG.setFill()
                    d.topRect(x, d.cursorY, w, h).fill()
                    theme.headerLine.setStroke()
                    NSBezierPath(roundedRect: d.topRect(x, d.cursorY, w, h), xRadius: 4, yRadius: 4).stroke()
                    // Floating multi-line inner peer bubble (tall > 48pt, NOT anchored to outer left or right gutter!)
                    theme.peerBubbleBG.setFill()
                    NSBezierPath(roundedRect: d.topRect(x + 36, d.cursorY + 24, 165, 56), xRadius: 4, yRadius: 4).fill()
                    ("同主题套娃多行气泡第一行\n同主题套娃多行气泡第二行" as NSString).draw(
                        in: d.topRect(x + 44, d.cursorY + 32, 150, 40),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: theme.peerText]
                    )
                    // Inner green bubble shifted away from right gutter
                    theme.selfBubbleBG.setFill()
                    NSBezierPath(roundedRect: d.topRect(x + 90, d.cursorY + 100, 120, 44), xRadius: 4, yRadius: 4).fill()
                    ("套娃偏左绿色气泡" as NSString).draw(
                        in: d.topRect(x + 98, d.cursorY + 112, 104, 20),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: theme.selfText]
                    )
                    d.cursorY += h + 16
                }

                // 3) Real self message
                d.drawSelfBubble(text: "后置真实确认收到消息")

                // 4) Bottom-clipped tall small-print screenshot containing "聊天记录" (must NOT bypass via clipping or keyword!)
                do {
                    let w: CGFloat = 300, h: CGFloat = 260
                    let x = d.paneX + 66
                    let topY = d.chatBottomY - 170
                    let bg = theme.isDark
                        ? NSColor(srgbRed: 46/255, green: 46/255, blue: 48/255, alpha: 1)
                        : NSColor.white
                    let fg = theme.isDark ? NSColor(white: 0.9, alpha: 1) : NSColor.black
                    bg.setFill()
                    NSBezierPath(roundedRect: d.topRect(x, topY, w, h), xRadius: 6, yRadius: 6).fill()
                    let lines = [
                        "底部裁切长截图第一行小字测试内容",
                        "底部裁切长截图里包含聊天记录关键词",
                        "底部裁切长截图第三行压缩文字内容",
                        "底部裁切长截图第四行不应泄漏输出",
                        "底部裁切长截图第五行继续延伸测试",
                    ]
                    for (idx, line) in lines.enumerated() {
                        (line as NSString).draw(
                            in: d.topRect(x + 14, topY + 14 + CGFloat(idx) * 22, w - 28, 15),
                            withAttributes: [.font: NSFont.systemFont(ofSize: 9.5), .foregroundColor: fg]
                        )
                    }
                }
            }

            let (geo, frameOpt) = try recognize(img, cfg: cfg)
            let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil, geo=\(geo)")
            let joined = frame.bubbles.map(\.text).joined(separator: "\n")
            XCTAssertTrue(joined.contains("前置真实对话基准消息"), "[\(tag)] leading real bubble missing")
            XCTAssertTrue(joined.contains("后置真实确认收到消息"), "[\(tag)] trailing real bubble missing")
            XCTAssertFalse(joined.contains("项目讨论组") || joined.contains("统一部署") || joined.contains("套娃绿色内嵌"), "[\(tag)] mobile WeChat group screenshot leaked: \(joined)")
            XCTAssertFalse(joined.contains("同主题套娃多行") || joined.contains("套娃偏左绿色"), "[\(tag)] desktop same-theme WeChat screenshot leaked: \(joined)")
            XCTAssertFalse(joined.contains("底部裁切长截图"), "[\(tag)] bottom-clipped tall small-print screenshot leaked: \(joined)")
            XCTAssertEqual(frame.bubbles.count, 2, "[\(tag)] expected exactly 2 real bubbles, got: \(frame.bubbles)")
        }
    }

    func testSlackAndWebThreadScreenshotsFiltered_LightAndDark() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            let tag = "\(theme.name)@2x"
            let cfg = RenderConfig(title: "Slack截图测试", theme: theme, scale: 2.0, logicalHeight: 1120)
            let img = renderWindow(cfg) { d in
                d.drawSelfBubble(text: "先发一段正常文字消息")

                // White/Dark Slack thread screenshot with left avatars + vertical URL unfurl accent bar + small English lines
                do {
                    let w: CGFloat = 380, h: CGFloat = 250
                    let x = d.paneX + 66
                    let bg = theme.isDark
                        ? NSColor(srgbRed: 38/255, green: 40/255, blue: 44/255, alpha: 1)
                        : NSColor.white
                    let fg = theme.isDark ? NSColor(white: 0.88, alpha: 1) : NSColor(white: 0.14, alpha: 1)
                    bg.setFill()
                    NSBezierPath(roundedRect: d.topRect(x, d.cursorY, w, h), xRadius: 6, yRadius: 6).fill()

                    // Left user avatar #1 (orange) + message + Slack URL unfurl bar
                    NSColor(srgbRed: 0.90, green: 0.45, blue: 0.15, alpha: 1).setFill()
                    NSBezierPath(roundedRect: d.topRect(x + 12, d.cursorY + 14, 24, 24), xRadius: 4, yRadius: 4).fill()
                    ("https://example.org/interoperability-spec" as NSString).draw(
                        in: d.topRect(x + 46, d.cursorY + 14, 310, 16),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: theme.linkBlue]
                    )
                    // Slack vertical accent bar next to URL unfurl
                    NSColor(white: theme.isDark ? 0.45 : 0.72, alpha: 1).setFill()
                    d.topRect(x + 48, d.cursorY + 38, 3, 52).fill()
                    ("example.org specification proceedings\nInteroperability guidelines for services" as NSString).draw(
                        in: d.topRect(x + 58, d.cursorY + 40, 290, 44),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: fg]
                    )

                    // Left user avatar #2 (teal) + Slack thread discussion
                    NSColor(srgbRed: 0.15, green: 0.65, blue: 0.72, alpha: 1).setFill()
                    NSBezierPath(roundedRect: d.topRect(x + 12, d.cursorY + 114, 24, 24), xRadius: 4, yRadius: 4).fill()
                    ("We should prepare a watch app (Edited)\nRight now developers cannot access wake word\nOnly system assistants can stay always on" as NSString).draw(
                        in: d.topRect(x + 46, d.cursorY + 114, 315, 72),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: fg]
                    )
                    d.cursorY += h + 16
                }

                d.drawPeerBubble(text: "看完了这个截图我同意")
            }

            let (geo, frameOpt) = try recognize(img, cfg: cfg)
            let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil, geo=\(geo)")
            let joined = frame.bubbles.map(\.text).joined(separator: "\n")
            XCTAssertFalse(joined.contains("watch app") || joined.contains("specification proceedings") || joined.contains("wake word"), "[\(tag)] Slack screenshot leaked: \(joined)")
            XCTAssertEqual(frame.bubbles.count, 2, "[\(tag)] expected only 2 real bubbles, got: \(frame.bubbles)")
            XCTAssertTrue(joined.contains("先发一段正常文字消息"))
            XCTAssertTrue(joined.contains("看完了这个截图我同意"))
        }
    }

    func testCompactWindowMergedForwardCardAndWidePeerBubbleNeverFlipSpeaker() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            let tag = "\(theme.name)@2x"
            // Compact window (740pt wide, 280pt sidebar -> 460pt chat pane) where a long line inside a peer
            // card or wide peer bubble reaches relRight > 0.80. Previously per-line `relRight >= 0.80` flipped
            // the longest line inside a peer card to `.selfUser`, shattering one card into peer/self/peer!
            let cfg = RenderConfig(
                title: "紧凑窗口防串边",
                theme: theme,
                scale: 2.0,
                logicalWidth: 740,
                logicalHeight: 920,
                sidebarWidth: 280
            )
            let img = renderWindow(cfg) { d in
                // Wide peer bubble stretching past 80% of the 460pt pane
                d.drawPeerBubble(
                    text: "这是一条在紧凑窗口里特别长的对方消息并且第一行会一直延伸到右侧八成以上位置\n第二行短一点",
                    maxWidth: 335
                )

                // Peer merged-forward card with mixed long and short preview lines + English "Chat History" footer
                do {
                    let cW: CGFloat = 310, cH: CGFloat = 136
                    let cx = d.paneX + 66
                    let cardBG = theme.isDark ? QATheme.rgb(44, 44, 46) : NSColor.white
                    cardBG.setFill()
                    NSBezierPath(roundedRect: d.topRect(cx, d.cursorY, cW, cH), xRadius: 6, yRadius: 6).fill()
                    ("群聊的聊天记录" as NSString).draw(
                        in: d.topRect(cx + 14, d.cursorY + 12, cW - 28, 22),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: theme.peerText]
                    )
                    let previewLines = [
                        "Alice: 确认下周三下午三点整正式发布上线检查清单",
                        "1.1晚上",
                        "Bob: 三场活动流程已经全部核对完成",
                    ]
                    var ly = d.cursorY + 40
                    for line in previewLines {
                        (line as NSString).draw(
                            in: d.topRect(cx + 14, ly, cW - 28, 18),
                            withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme.mutedText]
                        )
                        ly += 20
                    }
                    theme.headerLine.setFill()
                    d.topRect(cx + 12, d.cursorY + cH - 28, cW - 24, 1).fill()
                    ("Chat History" as NSString).draw(
                        in: d.topRect(cx + 14, d.cursorY + cH - 22, 120, 16),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: theme.mutedText]
                    )
                    d.cursorY += cH + 16
                }

                // Self right-anchored link card -> must remain .selfUser
                d.drawLinkCard(
                    rightAligned: true,
                    title: "己方右侧链接卡片核验",
                    summary: "紧凑窗口下右侧卡片归属保持己方",
                    domain: "example.com"
                )
            }

            let (geo, frameOpt) = try recognize(img, cfg: cfg)
            let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil, geo=\(geo)")
            XCTAssertEqual(frame.bubbles.count, 3, "[\(tag)] expected 3 intact bubbles (no mid-card speaker split), got: \(frame.bubbles)")
            if frame.bubbles.count == 3 {
                XCTAssertEqual(frame.bubbles[0].side, .peer, "[\(tag)] wide peer bubble must stay .peer")
                XCTAssertEqual(frame.bubbles[1].side, .peer, "[\(tag)] merged-forward card must stay single .peer bubble")
                XCTAssertTrue(frame.bubbles[1].text.contains("群聊的聊天记录") && frame.bubbles[1].text.contains("1.1晚上"))
                XCTAssertEqual(frame.bubbles[2].side, .selfUser, "[\(tag)] self right link card must stay .selfUser")
            }
        }
    }

    func testZoomedFontWeChatPreservesRealLongBubbleAndCardWhileFilteringShrunkScreenshot() throws {
        // Simulates macOS WeChat with enlarged font (~22pt body text, ~50pt single-line bubbles, ~300x181pt link card)
        // plus a tall pure-fill multi-line peer bubble and a shrunk 11pt screenshot that exceeds 12.6pt in Vision bbox.
        let theme = QATheme.wechat421Dark
        let cfg = RenderConfig(title: "大字号深色实测", theme: theme, scale: 2.0, logicalWidth: 1400, logicalHeight: 1360, sidebarWidth: 340)
        let img = renderWindow(cfg) { d in
            let bigFont = NSFont.systemFont(ofSize: 22)
            let bigPeerAttrs: [NSAttributedString.Key: Any] = [.font: bigFont, .foregroundColor: theme.peerText]
            let bigSelfAttrs: [NSAttributedString.Key: Any] = [.font: bigFont, .foregroundColor: theme.selfText]

            // Real zoomed self green bubble (~52pt tall)
            do {
                let txt = "大字号己方真实消息"
                let sz = (txt as NSString).size(withAttributes: bigSelfAttrs)
                let bW = sz.width + 32, bH = max(52, sz.height + 22)
                let bx = d.paneX + d.paneW - 76 - bW
                theme.selfBubbleBG.setFill()
                NSBezierPath(roundedRect: d.topRect(bx, d.cursorY, bW, bH), xRadius: 8, yRadius: 8).fill()
                (txt as NSString).draw(in: d.topRect(bx + 16, d.cursorY + 11, sz.width + 8, sz.height + 4), withAttributes: bigSelfAttrs)
                d.cursorY += bH + 16
            }

            // Real zoomed 8-line tall pure-fill peer bubble (~340pt tall) -> MUST be preserved!
            do {
                let lines = (1...8).map { "第\($0)行大字号真实长文本对话内容完整保留测试" }
                let bW: CGFloat = 620, bH: CGFloat = 310
                let bx = d.paneX + 76
                theme.peerBubbleBG.setFill()
                NSBezierPath(roundedRect: d.topRect(bx, d.cursorY, bW, bH), xRadius: 8, yRadius: 8).fill()
                for (i, line) in lines.enumerated() {
                    (line as NSString).draw(
                        in: d.topRect(bx + 18, d.cursorY + 16 + CGFloat(i) * 35, bW - 36, 30),
                        withAttributes: bigPeerAttrs
                    )
                }
                d.cursorY += bH + 16
            }

            // Real zoomed 300x181pt Dark Mode link card -> MUST be preserved!
            do {
                let cW: CGFloat = 300, cH: CGFloat = 181
                let cx = d.paneX + 76
                theme.peerBubbleBG.setFill()
                NSBezierPath(roundedRect: d.topRect(cx, d.cursorY, cW, cH), xRadius: 8, yRadius: 8).fill()
                ("@测试作者主页" as NSString).draw(
                    in: d.topRect(cx + 16, d.cursorY + 16, 220, 32),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .medium), .foregroundColor: theme.peerText]
                )
                ("Followers: 1303" as NSString).draw(
                    in: d.topRect(cx + 16, d.cursorY + 62, 180, 24),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: theme.mutedText]
                )
                ("Likes: 32.3k" as NSString).draw(
                    in: d.topRect(cx + 16, d.cursorY + 92, 180, 24),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: theme.mutedText]
                )
                // Colorful right thumbnail
                NSColor(srgbRed: 0.85, green: 0.25, blue: 0.30, alpha: 1).setFill()
                NSBezierPath(roundedRect: d.topRect(cx + cW - 72, d.cursorY + 56, 56, 56), xRadius: 6, yRadius: 6).fill()
                theme.headerLine.setFill()
                d.topRect(cx + 14, d.cursorY + 138, cW - 28, 1).fill()
                ("小红书" as NSString).draw(
                    in: d.topRect(cx + 18, d.cursorY + 146, 120, 24),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: theme.mutedText]
                )
                d.cursorY += cH + 16
            }

            // Shrunk 11.5pt dark screenshot (text height ~13-14pt, smaller than 68% of 27pt zoomed body text!)
            do {
                let sW: CGFloat = 360, sH: CGFloat = 210
                let sx = d.paneX + 76
                theme.peerBubbleBG.setFill()
                NSBezierPath(roundedRect: d.topRect(sx, d.cursorY, sW, sH), xRadius: 6, yRadius: 6).fill()
                let smallAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11.5),
                    .foregroundColor: theme.peerText,
                ]
                for i in 0..<6 {
                    ("大字号窗口里被缩小截屏的第\(i + 1)行噪点文本" as NSString).draw(
                        in: d.topRect(sx + 16, d.cursorY + 14 + CGFloat(i) * 28, sW - 32, 18),
                        withAttributes: smallAttrs
                    )
                }
            }
        }

        let (_, frameOpt) = try recognize(img, cfg: cfg)
        let frame = try XCTUnwrap(frameOpt, "Zoomed dark frame is nil")
        let joined = frame.bubbles.map(\.text).joined(separator: "\n")
        XCTAssertTrue(joined.contains("大字号己方真实消息"), "Zoomed self bubble missing")
        XCTAssertTrue(joined.contains("第1行大字号真实长文本") && joined.contains("第8行大字号真实长文本"), "Zoomed 310pt real peer bubble missing")
        XCTAssertTrue(joined.contains("测试作者主页") && joined.contains("小红书"), "Zoomed 300x181 link card missing")
        XCTAssertFalse(joined.contains("缩小截屏"), "Shrunk screenshot leaked inside zoomed-font window: \(joined)")
        XCTAssertEqual(frame.bubbles.count, 3, "Expected exactly 3 real zoomed bubbles/cards, got: \(frame.bubbles)")
    }

    func testEdgeSlicedHalfGlyphLinesDroppedAndTinyCardIconDeduplicated() throws {
        // 1) Directly verify edge-sliced half-glyph line filtering + tiny icon-badge prefix dedup in buildBubbles
        //    with a real Dark Mode RGBA buffer (preserving container isTopClipped / isBotClipped flags!).
        let cfg = RenderConfig(title: "边缘裁切与角标去重", theme: .wechat421Dark, scale: 2.0, logicalHeight: 900)
        let img = renderWindow(cfg) { d in
            d.drawPeerBubble(text: "完整基准消息内容")
            // Draw a matching bottom-clipped dark card background where the synthetic card observations sit
            cfg.theme.peerBubbleBG.setFill()
            NSBezierPath(roundedRect: d.topRect(d.paneX + 72, d.chatBottomY - 125, 300, 140), xRadius: 6, yRadius: 6).fill()
        }
        let rec = WeChatFrameRecognizer()
        let paneLeft = Double(cfg.sidebarWidth / cfg.logicalWidth)
        let inputFloor = Double(cfg.inputHeight / cfg.logicalHeight)
        let chatTopY = 1.0 - Double(cfg.headerHeight / cfg.logicalHeight) - 0.002
        let area = CGRect(x: paneLeft, y: inputFloor, width: 1.0 - paneLeft, height: chatTopY - inputFloor)
        let cropRect = CGRect(
            x: ceil(area.minX * CGFloat(img.width)),
            y: ceil((1.0 - area.maxY) * CGFloat(img.height)),
            width: floor(area.maxX * CGFloat(img.width)) - ceil(area.minX * CGFloat(img.width)),
            height: floor((1.0 - area.minY) * CGFloat(img.height)) - ceil((1.0 - area.maxY) * CGFloat(img.height))
        )
        let cropped = try XCTUnwrap(img.cropping(to: cropRect))
        let rgba = try XCTUnwrap(WeChatFrameRecognizer.RGBABuffer(cgImage: cropped, area: area, displayScale: 2.0))

        let topClippedContainer = WeChatFrameRecognizer.ContainerMetrics(
            boxL: 160, boxR: 600, boxT: 0, boxB: 90,
            isTopClipped: true, isBotClipped: false,
            hasRightAccent: false, hasInteriorVLine: false,
            targetLuma: 47, displayScale: 2.0
        )
        let cardTopPx = Int((1.0 - ((inputFloor + 0.125 - Double(area.minY)) / Double(area.height))) * Double(rgba.height))
        let botClippedCard = WeChatFrameRecognizer.ContainerMetrics(
            boxL: 144, boxR: 744, boxT: max(0, cardTopPx), boxB: rgba.height - 1,
            isTopClipped: false, isBotClipped: true,
            hasRightAccent: true, hasInteriorVLine: false,
            targetLuma: 47, displayScale: 2.0
        )
        let normalBubble = WeChatFrameRecognizer.ContainerMetrics(
            boxL: 160, boxR: 680, boxT: 260, boxB: 364,
            isTopClipped: false, isBotClipped: false,
            hasRightAccent: false, hasInteriorVLine: false,
            targetLuma: 47, displayScale: 2.0
        )

        let paneW = 1.0 - paneLeft
        let obs: [WeChatFrameRecognizer.ObsItem] = [
            // Physically flush top-sliced half-glyph gibberish (1pt from chatTopY, conf=0.40) -> MUST be dropped!
            WeChatFrameRecognizer.ObsItem(
                text: "也都才」也里后」",
                x: paneLeft + paneW * 0.08, y: chatTopY - 0.020, w: paneW * 0.20, h: 0.019,
                confidence: 0.40, isGreen: false, surface: .peerBubble, container: topClippedContainer
            ),
            // Intact reference body bubble (~28pt tall, conf=1.00)
            WeChatFrameRecognizer.ObsItem(
                text: "正常未裁切正文消息",
                x: paneLeft + paneW * 0.08, y: 0.58, w: paneW * 0.25, h: 0.031,
                confidence: 1.00, isGreen: false, surface: .peerBubble, container: normalBubble
            ),
            // Bottom-clipped card with intact title + tiny 10pt app-icon badge "小红书" left of 23pt footer "小红书"
            // + flush bottom-sliced "00" sliver -> sliver dropped, icon deduplicated, isBottomClipped preserved!
            WeChatFrameRecognizer.ObsItem(
                text: "测试卡片标题",
                x: paneLeft + paneW * 0.08, y: inputFloor + 0.080, w: paneW * 0.18, h: 0.030,
                confidence: 1.00, isGreen: false, surface: .peerBubble, container: botClippedCard
            ),
            WeChatFrameRecognizer.ObsItem(
                text: "小红书",
                x: paneLeft + paneW * 0.08, y: inputFloor + 0.044, w: paneW * 0.018, h: 0.011,
                confidence: 0.30, isGreen: false, surface: .peerBubble, container: botClippedCard
            ),
            WeChatFrameRecognizer.ObsItem(
                text: "小红书",
                x: paneLeft + paneW * 0.102, y: inputFloor + 0.038, w: paneW * 0.060, h: 0.026,
                confidence: 1.00, isGreen: false, surface: .peerBubble, container: botClippedCard
            ),
            WeChatFrameRecognizer.ObsItem(
                text: "00",
                x: paneLeft + paneW * 0.18, y: inputFloor + 0.001, w: paneW * 0.02, h: 0.010,
                confidence: 0.30, isGreen: false, surface: .peerBubble, container: botClippedCard
            ),
        ]

        let bubbles = rec.buildBubbles(
            observations: obs,
            paneLeft: paneLeft,
            paneRight: 1.0,
            inputFloor: inputFloor,
            chatTopY: chatTopY,
            isGroup: false,
            rgba: rgba,
            logicalWindowSize: CGSize(width: cfg.logicalWidth, height: cfg.logicalHeight)
        )
        let joined = bubbles.map(\.text).joined(separator: "\n")
        XCTAssertFalse(joined.contains("也都才"), "Flush top-sliced half-glyph gibberish must be dropped: \(joined)")
        XCTAssertFalse(joined.contains("00"), "Flush bottom-sliced '00' sliver must be dropped: \(joined)")
        XCTAssertFalse(joined.contains("小红书 小红书"), "Tiny app-icon micro-badge must deduplicate cleanly: \(joined)")
        XCTAssertTrue(joined.contains("小红书"), "Real card footer label must be preserved")
        XCTAssertEqual(bubbles.count, 2, "Expected 2 clean bubbles, got: \(bubbles)")
        XCTAssertEqual(bubbles.last?.isBottomClipped, true, "Container bottom-clip flag must survive even after dropping bottom sliver")
    }

    func testWideBubbleAndQuoteChipGapNeverTriggersInputFloorTruncation() throws {
        // Regression for P0 #1: a wide peer bubble followed by a wide quote/reply chip separated by a 4pt
        // canvas gap in the lower half of the chat pane (y > 48%) MUST NOT trigger findHorizontalHairline's
        // 58% fallback and truncate all messages below it.
        for scale in [1.0, 2.0] {
            for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
                let tag = "\(theme.name)@\(Int(scale))x"
                let cfg = RenderConfig(
                    title: "引用间距防误切",
                    theme: theme,
                    scale: scale,
                    logicalWidth: 1200,
                    logicalHeight: 920,
                    sidebarWidth: 280
                )
                let img = renderWindow(cfg) { d in
                    d.drawPeerBubble(text: "先发几条正常消息把引用气泡推到窗口下半区")
                    d.drawSelfBubble(text: "好的，继续往下看")
                    d.drawPeerBubble(text: "第三条铺垫消息确保气泡落在下半区")
                    d.drawSelfBubble(text: "第四条铺垫消息继续往下占位")
                    d.drawPeerBubble(text: "第五条铺垫消息确保下方跨过中线")
                    // Wide peer bubble (65% of 920pt pane = ~600pt) + 4pt canvas gap + wide quote chip
                    let wideW: CGFloat = 600
                    let bx = d.paneX + 64
                    let topH: CGFloat = 44
                    theme.peerBubbleBG.setFill()
                    NSBezierPath(roundedRect: d.topRect(bx, d.cursorY, wideW, topH), xRadius: 6, yRadius: 6).fill()
                    ("这是一条横跨对话区超过六成宽度的长引用回复消息正文" as NSString).draw(
                        in: d.topRect(bx + 14, d.cursorY + 12, wideW - 28, 22),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: theme.peerText]
                    )
                    // 4pt canvas gap between main bubble and quote chip
                    let chipY = d.cursorY + topH + 4
                    let chipH: CGFloat = 32
                    let chipBG = theme.isDark ? QATheme.rgb(38, 38, 40) : QATheme.rgb(232, 232, 234)
                    chipBG.setFill()
                    NSBezierPath(roundedRect: d.topRect(bx, chipY, wideW, chipH), xRadius: 5, yRadius: 5).fill()
                    ("引用：此前讨论的接口规范与交付时间节点说明" as NSString).draw(
                        in: d.topRect(bx + 12, chipY + 7, wideW - 24, 18),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme.mutedText]
                    )
                    d.cursorY = chipY + chipH + 14

                    // Messages BELOW the 4pt gap — MUST NOT be truncated!
                    d.drawSelfBubble(text: "引用下方的真实己方回复必须完整保留")
                    d.drawPeerBubble(text: "最底部的真实对方确认消息也不能被截断")
                }

                let (geo, frameOpt) = try recognize(img, cfg: cfg)
                let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil, geo=\(geo)")
                let joined = frame.bubbles.map(\.text).joined(separator: "\n")
                XCTAssertTrue(joined.contains("引用下方的真实己方回复必须完整保留"), "[\(tag)] lower messages truncated by 4pt quote gap! geo=\(geo), joined=\(joined)")
                XCTAssertTrue(joined.contains("最底部的真实对方确认消息也不能被截断"), "[\(tag)] bottom message truncated! geo=\(geo), joined=\(joined)")
            }
        }
    }

    func testCompactSelfCardTopClippedCardAndRealProseDecorationsPreserved() throws {
        // 1) Compact pane (460pt wide, 1x & 2x): self-sent 310pt merged-forward card (boxLeftPt=84, boxRightInsetPt=66)
        //    must stay `.selfUser` (regression for P0 #3 `boxLeftPt > 96` vs `max(76, boxRightInsetPt + 12)`).
        for scale in [1.0, 2.0] {
            for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
                let tag = "\(theme.name)@\(Int(scale))x"
                let cfg = RenderConfig(
                    title: "紧凑己方卡片",
                    theme: theme,
                    scale: scale,
                    logicalWidth: 740,
                    logicalHeight: 720,
                    sidebarWidth: 280
                )
                let img = renderWindow(cfg) { d in
                    d.drawPeerBubble(text: "帮我把群里纪要转一下")
                    let cW: CGFloat = 310, cH: CGFloat = 128
                    let cx = d.paneX + d.paneW - 66 - cW // boxLeftPt = 84, boxRightInsetPt = 66
                    let cardBG = theme.isDark ? QATheme.rgb(44, 44, 46) : NSColor.white
                    cardBG.setFill()
                    NSBezierPath(roundedRect: d.topRect(cx, d.cursorY, cW, cH), xRadius: 6, yRadius: 6).fill()
                    ("项目群的聊天记录" as NSString).draw(
                        in: d.topRect(cx + 14, d.cursorY + 12, cW - 28, 22),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: theme.peerText]
                    )
                    ("张三: 本周五前完成联调验收" as NSString).draw(
                        in: d.topRect(cx + 14, d.cursorY + 42, cW - 28, 18),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme.mutedText]
                    )
                    ("李四: 收到已同步排期表" as NSString).draw(
                        in: d.topRect(cx + 14, d.cursorY + 64, cW - 28, 18),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme.mutedText]
                    )
                    theme.headerLine.setFill()
                    d.topRect(cx + 12, d.cursorY + cH - 28, cW - 24, 1).fill()
                    ("Chat History" as NSString).draw(
                        in: d.topRect(cx + 14, d.cursorY + cH - 22, 120, 16),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: theme.mutedText]
                    )
                    d.cursorY += cH + 16
                }

                let (geo, frameOpt) = try recognize(img, cfg: cfg)
                let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil, geo=\(geo)")
                XCTAssertEqual(frame.bubbles.count, 2, "[\(tag)] expected 2 bubbles, got: \(frame.bubbles)")
                if frame.bubbles.count == 2 {
                    XCTAssertEqual(frame.bubbles[0].side, .peer)
                    XCTAssertEqual(frame.bubbles[1].side, .selfUser, "[\(tag)] self 310pt card in 460pt pane must stay .selfUser")
                    XCTAssertTrue(frame.bubbles[1].text.contains("项目群的聊天记录"))
                }
            }
        }

        // 2) Real content preservation against false positives (P0 #2, P1 #4, P1 #8):
        //    - Top-clipped zoomed link card (divider near boxB - 43pt)
        //    - Real peer bubble with typed "────────────" divider & emoji-bulleted checklist
        //    - Real green bubble starting with short prefix "no 我不同意这个修改方案"
        //    - B&W link card (no colorful right thumbnail) with footer "Chat History"
        let theme = QATheme.wechat421Dark
        let cfg = RenderConfig(title: "真实内容防误杀", theme: theme, scale: 2.0, logicalWidth: 1360, logicalHeight: 1160, sidebarWidth: 320)
        let img = renderWindow(cfg) { d in
            // Top-clipped zoomed link card starting right at chatTopY (top 36pt clipped above viewport!)
            do {
                let cW: CGFloat = 300, visH: CGFloat = 148
                let cx = d.paneX + 76
                let cardTop = cfg.headerHeight - 6 // flush top-clipped against header
                theme.peerBubbleBG.setFill()
                NSBezierPath(roundedRect: d.topRect(cx, cardTop, cW, visH), xRadius: 6, yRadius: 6).fill()
                ("顶边裁切的专栏标题" as NSString).draw(
                    in: d.topRect(cx + 16, cardTop + 26, cW - 92, 28),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 18, weight: .medium), .foregroundColor: theme.peerText]
                )
                ("摘要说明内容保留完整" as NSString).draw(
                    in: d.topRect(cx + 16, cardTop + 62, cW - 92, 22),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: theme.mutedText]
                )
                NSColor(srgbRed: 0.20, green: 0.55, blue: 0.88, alpha: 1).setFill()
                NSBezierPath(roundedRect: d.topRect(cx + cW - 68, cardTop + 34, 52, 52), xRadius: 6, yRadius: 6).fill()
                theme.headerLine.setFill()
                d.topRect(cx + 14, cardTop + visH - 42, cW - 28, 1).fill()
                ("小红书" as NSString).draw(
                    in: d.topRect(cx + 18, cardTop + visH - 34, 100, 22),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: theme.mutedText]
                )
                d.cursorY = cardTop + visH + 18
            }

            // Real peer message with typed horizontal rule + emoji-bulleted checklist
            d.drawPeerBubble(
                text: "发版前最后核对清单：\n────────────────────\n🔴 第一项：接口回归测试已全部通过\n📌 第二项：灰度开关默认配置已核对",
                maxWidth: 460
            )

            // Real green self bubble starting with short prefix "no" (must NOT be swallowed by card icon dedup!)
            d.drawSelfBubble(text: "no 我不同意这个修改方案")

            // B&W peer merged-forward card (no colorful thumbnail) with small footer "Chat History"
            do {
                let cW: CGFloat = 290, cH: CGFloat = 132
                let cx = d.paneX + 76
                theme.peerBubbleBG.setFill()
                NSBezierPath(roundedRect: d.topRect(cx, d.cursorY, cW, cH), xRadius: 6, yRadius: 6).fill()
                ("黑白卡片聊天记录" as NSString).draw(
                    in: d.topRect(cx + 14, d.cursorY + 12, cW - 28, 22),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: theme.peerText]
                )
                ("甲: 确认上线窗口在明晚八点" as NSString).draw(
                    in: d.topRect(cx + 14, d.cursorY + 42, cW - 28, 18),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme.mutedText]
                )
                ("乙: 监控大盘已就绪" as NSString).draw(
                    in: d.topRect(cx + 14, d.cursorY + 64, cW - 28, 18),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme.mutedText]
                )
                theme.headerLine.setFill()
                d.topRect(cx + 14, d.cursorY + cH - 30, cW - 28, 1).fill()
                ("Chat History" as NSString).draw(
                    in: d.topRect(cx + 14, d.cursorY + cH - 24, 120, 16),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: theme.mutedText]
                )
                d.cursorY += cH + 16
            }
        }

        let (_, frameOpt) = try recognize(img, cfg: cfg)
        let frame = try XCTUnwrap(frameOpt, "Real content preservation frame is nil")
        let joined = frame.bubbles.map(\.text).joined(separator: "\n")
        XCTAssertTrue(joined.contains("顶边裁切的专栏标题"), "Top-clipped real link card dropped: \(joined)")
        XCTAssertTrue(joined.contains("接口回归测试已全部通过") && joined.contains("灰度开关默认配置已核对"), "Real checklist bubble dropped: \(joined)")
        XCTAssertTrue(joined.contains("no 我不同意这个修改方案") || joined.contains("no我不同意这个修改方案"), "Green bubble short prefix 'no' was eaten: \(joined)")
        XCTAssertTrue(joined.contains("黑白卡片聊天记录"), "B&W link card dropped: \(joined)")
    }

    func testFullViewportTallBubbleClippedAtBothEndsSetsBothClipFlags() throws {
        // Regression caught on live WeChat 4.2.1: a single >1-viewport tall peer bubble spanning the entire
        // chat pane height from above headerBottom to below inputFloor MUST set BOTH `isTopClipped` and
        // `isBottomClipped` to `true` (previously `maxScanY = (height * 3) / 4` truncated downward scan from
        // Line 1 at 75% viewport height and falsely left `isBottomClipped == false`).
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            let tag = "\(theme.name)@2x"
            let cfg = RenderConfig(
                title: "超一屏全高气泡裁切",
                theme: theme,
                scale: 2.0,
                logicalWidth: 1400,
                logicalHeight: 920,
                sidebarWidth: 320
            )
            let img = renderWindow(cfg) { d in
                let bx = d.paneX + 76
                let bW: CGFloat = 680
                let topY = cfg.headerHeight - 8
                let botY = d.chatBottomY + 12
                theme.peerBubbleBG.setFill()
                NSBezierPath(roundedRect: d.topRect(bx, topY, bW, botY - topY), xRadius: 8, yRadius: 8).fill()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 18),
                    .foregroundColor: theme.peerText,
                ]
                let sampleLines = [
                    "第一阶段：梳理现有接口调用链路并标注核心耗时节点",
                    "第二阶段：补齐数据库索引并验证慢查询执行计划改善",
                    "第三阶段：压测峰值并发写入与缓存击穿降级预案表现",
                    "第四阶段：客户端增量同步协议兼容老版本数据格式",
                    "第五阶段：灰度发布首批百分之十流量并观察错误率曲线",
                    "第六阶段：核对监控大盘关键指标与告警通知触达时效",
                    "第七阶段：整理复盘文档记录根因分析及后续预防清单",
                    "", // Blank paragraph line inside the same bubble (must NOT split the bubble!)
                    "补充一：回归测试需覆盖深浅色主题与不同缩放倍率",
                    "补充二：权限引导卡片需支持拖拽安装与实时状态轮询",
                    "补充三：导出文档保持本地存储且不包含任何外部上传",
                    "补充四：长消息跨屏滚动时需准确标记上下视口裁切位",
                    "补充五：遇到转发卡片与外链摘要应保留完整标题来源",
                    "补充六：最终发版前须完成构建校验并归档签名安装包",
                ]
                var ly = cfg.headerHeight + 24
                for line in sampleLines where ly + 28 < d.chatBottomY - 24 {
                    if !line.isEmpty {
                        (line as NSString).draw(
                            in: d.topRect(bx + 18, ly, bW - 36, 26),
                            withAttributes: attrs
                        )
                    }
                    ly += 38
                }
            }

            let (geo, frameOpt) = try recognize(img, cfg: cfg)
            let frame = try XCTUnwrap(frameOpt, "[\(tag)] frame is nil, geo=\(geo)")
            XCTAssertEqual(frame.bubbles.count, 1, "[\(tag)] expected 1 intact tall bubble, got: \(frame.bubbles)")
            if let b = frame.bubbles.first {
                XCTAssertEqual(b.side, .peer)
                XCTAssertTrue(b.isTopClipped, "[\(tag)] full-viewport tall bubble MUST have isTopClipped == true")
                XCTAssertTrue(b.isBottomClipped, "[\(tag)] full-viewport tall bubble MUST have isBottomClipped == true")
                XCTAssertTrue(b.text.contains("第一阶段") && b.text.contains("补充六"), "[\(tag)] both paragraphs across blank line must merge into one bubble: \(b.text)")
                XCTAssertGreaterThanOrEqual(b.text.split(separator: "\n").count, 10, "[\(tag)] expected >=10 visible lines, got: \(b.text)")
            }
        }
    }

    func testCompactCardPlatformBadgeDedupStripsMicroIconTextAndPreservesProse() {
        let rec = WeChatFrameRecognizer()
        let paneLeft = 0.25
        let paneW = 0.75
        let inputFloor = 0.20
        let chatTopY = 0.925

        let compactCard = WeChatFrameRecognizer.ContainerMetrics(
            boxL: 140, boxR: 680, boxT: 120, boxB: 360,
            isTopClipped: false, isBotClipped: false,
            hasRightAccent: true, hasInteriorVLine: false,
            targetLuma: 47, displayScale: 2.0
        )
        let wideProseBubble = WeChatFrameRecognizer.ContainerMetrics(
            boxL: 140, boxR: 980, boxT: 420, boxB: 520,
            isTopClipped: false, isBotClipped: false,
            hasRightAccent: false, hasInteriorVLine: false,
            targetLuma: 47, displayScale: 2.0
        )

        let obs: [WeChatFrameRecognizer.ObsItem] = [
            // Card 1: Xiaohongshu card with high-confidence icon OCR "小书" (~0.72x height) beside "小红书"
            .init(
                text: "本地优先记忆引擎架构拆解",
                x: paneLeft + paneW * 0.08, y: 0.76, w: paneW * 0.26, h: 0.026,
                confidence: 0.95, isGreen: false, surface: .peerBubble, container: compactCard
            ),
            .init(
                text: "小书",
                x: paneLeft + paneW * 0.08, y: 0.722, w: paneW * 0.032, h: 0.018,
                confidence: 0.80, isGreen: false, surface: .peerBubble, container: compactCard
            ),
            .init(
                text: "小红书",
                x: paneLeft + paneW * 0.128, y: 0.718, w: paneW * 0.062, h: 0.025,
                confidence: 0.92, isGreen: false, surface: .peerBubble, container: compactCard
            ),
            // Prose bubble (non-card wide bubble): "去 小红书" at matching line height MUST stay intact
            .init(
                text: "去",
                x: paneLeft + paneW * 0.08, y: 0.48, w: paneW * 0.022, h: 0.025,
                confidence: 0.90, isGreen: false, surface: .peerBubble, container: wideProseBubble
            ),
            .init(
                text: "小红书",
                x: paneLeft + paneW * 0.112, y: 0.48, w: paneW * 0.062, h: 0.025,
                confidence: 0.95, isGreen: false, surface: .peerBubble, container: wideProseBubble
            ),
        ]

        let bubbles = rec.buildBubbles(
            observations: obs,
            paneLeft: paneLeft,
            paneRight: 1.0,
            inputFloor: inputFloor,
            chatTopY: chatTopY,
            isGroup: false,
            rgba: nil,
            logicalWindowSize: CGSize(width: 1200, height: 800)
        )
        XCTAssertEqual(bubbles.count, 2, "Expected 1 link card + 1 prose bubble, got: \(bubbles)")
        if bubbles.count == 2 {
            XCTAssertFalse(bubbles[0].text.contains("小书"), "Compact card icon micro-text '小书' must be stripped: \(bubbles[0].text)")
            XCTAssertEqual(bubbles[0].text, "本地优先记忆引擎架构拆解\n小红书")
            XCTAssertEqual(bubbles[1].text, "去 小红书")
        }
    }

    func testSoftWrapUnwrapsBrokenURLsAndCJKSentencesWhilePreservingParagraphsAndCards() {
        let rec = WeChatFrameRecognizer()
        let paneLeft = 0.25
        let paneW = 0.75
        let windowSize = CGSize(width: 1200, height: 800)

        // 1) Broken URL wrapped at "-" with trailing space + text unwraps into intact URL + sharedURL
        let urlObs: [WeChatFrameRecognizer.ObsItem] = [
            .init(
                text: "Latest Release: https://github.com/example/wechat-",
                x: 0.30, y: 0.74, w: 0.36, h: 0.022,
                confidence: 0.95, isGreen: false, surface: .peerBubble
            ),
            .init(
                text: "for-agent/releases/latest 说明",
                x: 0.30, y: 0.714, w: 0.22, h: 0.022,
                confidence: 0.95, isGreen: false, surface: .peerBubble
            ),
        ]
        let urlBubbles = rec.buildBubbles(
            observations: urlObs,
            paneLeft: paneLeft,
            paneRight: 1.0,
            inputFloor: 0.20,
            chatTopY: 0.925,
            isGroup: false,
            rgba: nil,
            logicalWindowSize: windowSize
        )
        XCTAssertEqual(urlBubbles.count, 1)
        XCTAssertEqual(
            urlBubbles.first?.text,
            "Latest Release: https://github.com/example/wechat-for-agent/releases/latest 说明"
        )
        XCTAssertEqual(
            urlBubbles.first?.sharedURL,
            "https://github.com/example/wechat-for-agent/releases/latest"
        )

        // 2) 3-line URL continuation + two distinct URLs on consecutive lines
        let threeLineURL = WeChatFrameRecognizer.joinBubbleLines(
            lines: [
                "https://github.com/example/wechat-",
                "for-agent/releases/download/v0.6.0/",
                "bundle.dmg v0.6",
            ],
            lineBoxes: [
                CGRect(x: 0.30, y: 0.74, width: 0.34, height: 0.022),
                CGRect(x: 0.30, y: 0.714, width: 0.34, height: 0.022),
                CGRect(x: 0.30, y: 0.688, width: 0.16, height: 0.022),
            ],
            paneWidth: paneW,
            logicalWindowWidthPt: 1200
        )
        XCTAssertEqual(threeLineURL, "https://github.com/example/wechat-for-agent/releases/download/v0.6.0/bundle.dmg v0.6")

        let twoSeparateURLs = WeChatFrameRecognizer.joinBubbleLines(
            lines: [
                "https://github.com/example/repo-one",
                "https://github.com/example/repo-two",
            ],
            lineBoxes: [
                CGRect(x: 0.30, y: 0.74, width: 0.34, height: 0.022),
                CGRect(x: 0.30, y: 0.714, width: 0.34, height: 0.022),
            ],
            paneWidth: paneW,
            logicalWindowWidthPt: 1200
        )
        XCTAssertEqual(twoSeparateURLs, "https://github.com/example/repo-one\nhttps://github.com/example/repo-two")

        // 2b) Short unwrapped URLs followed by ASCII/mixed-case/version prose MUST stay split with "\n"
        //     (in both narrow bubbles AND wide bubbles)
        let unwrappedURLProseCases: [(String, String, CGFloat)] = [
            ("https://rawmemory.app", "macOS 客户端官网", 0.16),
            ("https://rawmemory.app", "macOS 客户端官网", 0.34),
            ("https://github.com/org/repo", "v0.6.1 已发布", 0.20),
            ("https://github.com/org/repo", "v0.6.1 已发布", 0.34),
            ("https://example.com", "API 价格降了", 0.16),
            ("https://example.com", "API 价格降了", 0.34),
        ]
        for (urlLine, proseLine, lineW) in unwrappedURLProseCases {
            let joined = WeChatFrameRecognizer.joinBubbleLines(
                lines: [urlLine, proseLine],
                lineBoxes: [
                    CGRect(x: 0.30, y: 0.74, width: lineW, height: 0.022),
                    CGRect(x: 0.30, y: 0.714, width: 0.14, height: 0.022),
                ],
                paneWidth: paneW,
                logicalWindowWidthPt: 1200
            )
            XCTAssertEqual(joined, "\(urlLine)\n\(proseLine)", "Unwrapped URL must not glue onto prose '\(proseLine)'")
        }

        // 2c) URL `#anchor` continuation and delimiter-ended URL before `<word>：` unwrap cleanly,
        //     while markdown heading `# 标题` and genuine single-word speaker `Alice: ...` keep "\n"
        let anchorJoined = WeChatFrameRecognizer.joinBubbleLines(
            lines: ["https://example.com/doc", "#install"],
            lineBoxes: [
                CGRect(x: 0.30, y: 0.74, width: 0.22, height: 0.022),
                CGRect(x: 0.30, y: 0.714, width: 0.08, height: 0.022),
            ],
            paneWidth: paneW,
            logicalWindowWidthPt: 1200
        )
        XCTAssertEqual(anchorJoined, "https://example.com/doc#install")

        let headingAfterURL = WeChatFrameRecognizer.joinBubbleLines(
            lines: ["https://example.com/doc", "# 安装说明"],
            lineBoxes: [
                CGRect(x: 0.30, y: 0.74, width: 0.34, height: 0.022),
                CGRect(x: 0.30, y: 0.714, width: 0.12, height: 0.022),
            ],
            paneWidth: paneW,
            logicalWindowWidthPt: 1200
        )
        XCTAssertEqual(headingAfterURL, "https://example.com/doc\n# 安装说明")

        let delimURLBeforeColonLabel = WeChatFrameRecognizer.joinBubbleLines(
            lines: ["https://github.com/org/wechat-", "for-agent 说明：详情"],
            lineBoxes: [
                CGRect(x: 0.30, y: 0.74, width: 0.30, height: 0.022),
                CGRect(x: 0.30, y: 0.714, width: 0.18, height: 0.022),
            ],
            paneWidth: paneW,
            logicalWindowWidthPt: 1200
        )
        XCTAssertEqual(delimURLBeforeColonLabel, "https://github.com/org/wechat-for-agent 说明：详情")

        let delimURLBeforeSpeaker = WeChatFrameRecognizer.joinBubbleLines(
            lines: ["https://github.com/org/wechat-", "Alice: 明天开会"],
            lineBoxes: [
                CGRect(x: 0.30, y: 0.74, width: 0.30, height: 0.022),
                CGRect(x: 0.30, y: 0.714, width: 0.14, height: 0.022),
            ],
            paneWidth: paneW,
            logicalWindowWidthPt: 1200
        )
        XCTAssertEqual(delimURLBeforeSpeaker, "https://github.com/org/wechat-\nAlice: 明天开会")

        // 3) Soft-wrapped CJK sentence unwraps cleanly with zero inserted space or newline
        let cjkObs: [WeChatFrameRecognizer.ObsItem] = [
            .init(
                text: "然后我在弄个自动化获取链接的功能 这样一来 就能复制全部内容",
                x: 0.30, y: 0.62, w: 0.36, h: 0.022,
                confidence: 0.95, isGreen: false, surface: .peerBubble
            ),
            .init(
                text: "了除了视频号",
                x: 0.30, y: 0.594, w: 0.10, h: 0.022,
                confidence: 0.95, isGreen: false, surface: .peerBubble
            ),
        ]
        let cjkBubbles = rec.buildBubbles(
            observations: cjkObs,
            paneLeft: paneLeft,
            paneRight: 1.0,
            inputFloor: 0.20,
            chatTopY: 0.925,
            isGroup: false,
            rgba: nil,
            logicalWindowSize: windowSize
        )
        XCTAssertEqual(cjkBubbles.count, 1)
        XCTAssertEqual(
            cjkBubbles.first?.text,
            "然后我在弄个自动化获取链接的功能 这样一来 就能复制全部内容了除了视频号"
        )

        // 4) Explicit vertical paragraph break (gapNorm > avgLineH * 1.15) preserves "\n"
        let paraJoined = WeChatFrameRecognizer.joinBubbleLines(
            lines: [
                "第一段内容写到右边边缘没有加标点符号继续往下",
                "第二段隔了一行空白段距必须保留换行符",
            ],
            lineBoxes: [
                CGRect(x: 0.30, y: 0.62, width: 0.36, height: 0.022),
                CGRect(x: 0.30, y: 0.562, width: 0.32, height: 0.022), // gap = 0.036 > 0.022 * 1.15
            ],
            paneWidth: paneW,
            logicalWindowWidthPt: 1200
        )
        XCTAssertEqual(
            paraJoined,
            "第一段内容写到右边边缘没有加标点符号继续往下\n第二段隔了一行空白段距必须保留换行符"
        )

        // 5) Structured markers & sentence-final punctuation preserve "\n"
        let structuredJoined = WeChatFrameRecognizer.joinBubbleLines(
            lines: [
                "这次版本整理涵盖以下模块说明。",
                "接下来同步详细排期安排",
                "- 第一项完成底层索引优化",
                "2. 补齐全部回归测试用例",
                "补充：明早九点前提交验证结果",
                "Alice: 收到我会按时跟进",
            ],
            lineBoxes: [
                CGRect(x: 0.30, y: 0.70, width: 0.36, height: 0.022),
                CGRect(x: 0.30, y: 0.674, width: 0.36, height: 0.022),
                CGRect(x: 0.30, y: 0.648, width: 0.30, height: 0.022),
                CGRect(x: 0.30, y: 0.622, width: 0.30, height: 0.022),
                CGRect(x: 0.30, y: 0.596, width: 0.32, height: 0.022),
                CGRect(x: 0.30, y: 0.570, width: 0.28, height: 0.022),
            ],
            paneWidth: paneW,
            logicalWindowWidthPt: 1200
        )
        XCTAssertEqual(structuredJoined.split(separator: "\n").count, 6, "Structured lines must preserve newlines: \(structuredJoined)")

        // 6) Compact link card always preserves "\n" even when consecutive CJK lines align at the right edge
        let compactCard = WeChatFrameRecognizer.ContainerMetrics(
            boxL: 140, boxR: 680, boxT: 100, boxB: 320,
            isTopClipped: false, isBotClipped: false,
            hasRightAccent: true, hasInteriorVLine: false,
            targetLuma: 47, displayScale: 2.0
        )
        let cardObs: [WeChatFrameRecognizer.ObsItem] = [
            .init(
                text: "深入拆解多智能体本地记忆引擎设计",
                x: 0.30, y: 0.74, w: 0.22, h: 0.024,
                confidence: 0.95, isGreen: false, surface: .peerBubble, container: compactCard
            ),
            .init(
                text: "全面覆盖索引构建与增量更新实践",
                x: 0.30, y: 0.710, w: 0.22, h: 0.020,
                confidence: 0.92, isGreen: false, surface: .peerBubble, container: compactCard
            ),
            .init(
                text: "小红书",
                x: 0.30, y: 0.678, w: 0.06, h: 0.018,
                confidence: 0.95, isGreen: false, surface: .peerBubble, container: compactCard
            ),
        ]
        let cardBubbles = rec.buildBubbles(
            observations: cardObs,
            paneLeft: paneLeft,
            paneRight: 1.0,
            inputFloor: 0.20,
            chatTopY: 0.925,
            isGroup: false,
            rgba: nil,
            logicalWindowSize: windowSize
        )
        XCTAssertEqual(cardBubbles.count, 1)
        XCTAssertEqual(
            cardBubbles.first?.text,
            "深入拆解多智能体本地记忆引擎设计\n全面覆盖索引构建与增量更新实践\n小红书"
        )
    }

    func testDetectMediaRegionsSkipsClippedMonochromePeerTextSliverWhileKeepingPhotosAndScreenshots() throws {
        for theme in [QATheme.wechat421Light, QATheme.wechat421Dark] {
            let tag = "\(theme.name)@2x"
            let cfg = RenderConfig(
                title: "裁切文字残片防误裁",
                theme: theme,
                scale: 2.0,
                logicalWidth: 1200,
                logicalHeight: 800,
                sidebarWidth: 300,
                headerHeight: 66,
                inputHeight: 180
            )
            let img = renderWindow(cfg) { d in
                // 1) Top-clipped monochrome peer text bubble sliver (~52pt visible below header)
                let sliverW: CGFloat = 340
                let sliverH: CGFloat = 72
                let sliverX = d.paneX + 66
                let sliverTopY = cfg.headerHeight - 16
                theme.peerBubbleBG.setFill()
                NSBezierPath(roundedRect: d.topRect(sliverX, sliverTopY, sliverW, sliverH), xRadius: 6, yRadius: 6).fill()
                ("顶部被裁切的黑白文字残片第一行测试" as NSString).draw(
                    in: d.topRect(sliverX + 16, cfg.headerHeight + 6, sliverW - 32, 22),
                    withAttributes: [.font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: theme.peerText]
                )
                ("顶部被裁切的黑白文字残片第二行测试" as NSString).draw(
                    in: d.topRect(sliverX + 16, cfg.headerHeight + 28, sliverW - 32, 22),
                    withAttributes: [.font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: theme.peerText]
                )

                // 2) Bottom-clipped colorful photo bubble (~56pt visible above input box) -> MUST still be detected!
                let photoW: CGFloat = 180
                let photoH: CGFloat = 80
                let photoX = d.paneX + d.paneW - 66 - photoW
                let photoTopY = d.chatBottomY - 56
                let rect = d.topRect(photoX, photoTopY, photoW, photoH)
                let grad = NSGradient(
                    starting: NSColor(srgbRed: 0.14, green: 0.50, blue: 0.88, alpha: 1),
                    ending: NSColor(srgbRed: 0.94, green: 0.42, blue: 0.22, alpha: 1)
                )
                grad?.draw(in: rect, angle: 35)
            }

            let paneLeft = Double(cfg.sidebarWidth / cfg.logicalWidth)
            let inputFloor = Double(cfg.inputHeight / cfg.logicalHeight) + 0.004
            let chatTopY = 1.0 - Double(cfg.headerHeight / cfg.logicalHeight) - 0.004
            let area = CGRect(x: paneLeft, y: inputFloor, width: 1.0 - paneLeft, height: chatTopY - inputFloor)
            let cropRect = CGRect(
                x: ceil(area.minX * CGFloat(img.width)),
                y: ceil((1.0 - area.maxY) * CGFloat(img.height)),
                width: floor(area.maxX * CGFloat(img.width)) - ceil(area.minX * CGFloat(img.width)),
                height: floor((1.0 - area.minY) * CGFloat(img.height)) - ceil((1.0 - area.maxY) * CGFloat(img.height))
            )
            let cropped = try XCTUnwrap(img.cropping(to: cropRect))
            let rgba = try XCTUnwrap(WeChatFrameRecognizer.RGBABuffer(cgImage: cropped, area: area, displayScale: 2.0))

            // Without droppedMediaBoxes: top-clipped monochrome peer sliver is skipped; colorful clipped photo is kept!
            let regionsNoDrop = rgba.detectMediaRegions(
                occupiedBoxes: [],
                excludedYRanges: [],
                droppedMediaBoxes: []
            )
            XCTAssertEqual(regionsNoDrop.count, 1, "[\(tag)] clipped monochrome peer text sliver must not be cropped as image, got: \(regionsNoDrop)")
            XCTAssertEqual(regionsNoDrop.first?.isBottomClipped, true, "[\(tag)] bottom-clipped colorful photo must still be detected")
            XCTAssertEqual(regionsNoDrop.first?.side, .selfUser, "[\(tag)] colorful photo side")

            // When the same top-clipped monochrome box overlaps a filtered screenshot (`droppedMediaBoxes`), it IS still cropped!
            let droppedBox = (boxL: 120, boxR: 820, boxT: 0, boxB: 110)
            let regionsWithDrop = rgba.detectMediaRegions(
                occupiedBoxes: [],
                excludedYRanges: [],
                droppedMediaBoxes: [droppedBox]
            )
            XCTAssertEqual(regionsWithDrop.count, 2, "[\(tag)] filtered clipped screenshot overlapping droppedMediaBoxes must still be cropped, got: \(regionsWithDrop)")
            XCTAssertTrue(regionsWithDrop.contains(where: { $0.isTopClipped && $0.side == .peer }), "[\(tag)] expected top-clipped dropped screenshot region")
        }
    }

    // MARK: - 6. Enlarged-Font Group Nicknames, Bottom-Seek Calibration & Anti-Duplication Merge

    func testEnlargedFontGroupChatPreservesScaledNicknamesPunctuationAndTruncatedHeaderInference() throws {
        // Real macOS WeChat 4.2.1 with enlarged Font Size slider (body ~26-30pt, group nicknames ~20-24pt)
        // in Dark Mode & Light Mode, including bilingual names, nickname punctuation ("!"), and a truncated
        // header lacking "(N)". All peer bubbles must keep real nicknames while huge stickers stay rejected.
        let rec = WeChatFrameRecognizer()
        for (tag, theme, headerTitle) in [
            ("DarkZoomedNamed", QATheme.wechat421Dark, "架构讨论组 (12)"),
            ("LightZoomedTruncated", QATheme.wechat421Light, "这是一个超长群名被截断"),
        ] {
            let cfg = RenderConfig(
                title: headerTitle,
                theme: theme,
                scale: 2.0,
                logicalWidth: 1400,
                logicalHeight: 960,
                sidebarWidth: 320,
                headerHeight: 66,
                inputHeight: 160
            )
            let img = renderWindow(cfg) { d in
                let nickFont = NSFont.systemFont(ofSize: 21)
                let bodyFont = NSFont.systemFont(ofSize: 27)
                var y = cfg.headerHeight + 24

                func drawZoomedPeer(sender: String, body: String) {
                    let avRect = d.topRect(d.paneX + 16, y, 40, 40)
                    NSColor(srgbRed: 0.30, green: 0.52, blue: 0.78, alpha: 1).setFill()
                    NSBezierPath(roundedRect: avRect, xRadius: 6, yRadius: 6).fill()

                    (sender as NSString).draw(
                        in: d.topRect(d.paneX + 64, y, 360, 28),
                        withAttributes: [.font: nickFont, .foregroundColor: theme.mutedText]
                    )
                    y += 32

                    let attrs: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: theme.peerText]
                    let sz = (body as NSString).size(withAttributes: attrs)
                    let bW = sz.width + 28
                    let bH = sz.height + 22
                    theme.peerBubbleBG.setFill()
                    NSBezierPath(roundedRect: d.topRect(d.paneX + 64, y, bW, bH), xRadius: 8, yRadius: 8).fill()
                    (body as NSString).draw(
                        in: d.topRect(d.paneX + 78, y + 11, sz.width + 8, sz.height + 4),
                        withAttributes: attrs
                    )
                    y += bH + 22
                }

                drawZoomedPeer(sender: "Alice Chen", body: "今天把群昵称放大字号测一下")
                drawZoomedPeer(sender: "产品小明！", body: "带感叹号的昵称也要保留")

                // Giant bold transparent sticker (> 36pt) directly on canvas -> must NEVER become a fake sender!
                ("冲鸭" as NSString).draw(
                    in: d.topRect(d.paneX + 68, y, 140, 52),
                    withAttributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: theme.peerText]
                )
                y += 58

                drawZoomedPeer(sender: "研发_Bob", body: "第三条消息确认大字号识别正常")
            }

            let geo = rec.inspectGeometryAndHash(
                cgImage: img,
                windowFrameWidth: cfg.logicalWidth,
                windowFrameHeight: cfg.logicalHeight,
                windowTitle: "微信"
            )
            let frame = try XCTUnwrap(rec.recognizeFrame(
                cgImage: img,
                paneLeft: geo.paneLeft,
                paneRight: geo.paneRight,
                headerBottom: geo.headerBottom,
                inputFloor: geo.inputFloor,
                frameHash: geo.frameHash,
                windowTitleHint: nil,
                fallbackSessionTitle: nil,
                windowFrameSize: CGSize(width: cfg.logicalWidth, height: cfg.logicalHeight)
            ))

            XCTAssertTrue(frame.isGroup, "[\(tag)] should recognize/infer group membership")
            XCTAssertEqual(frame.bubbles.count, 3, "[\(tag)] expected 3 peer bubbles, got: \(frame.bubbles.map { "[\($0.senderLabel ?? "-")] \($0.text)" })")
            XCTAssertEqual(frame.bubbles[0].senderLabel, "Alice Chen", "[\(tag)] enlarged bilingual nickname must be preserved")
            XCTAssertTrue(frame.bubbles[1].senderLabel?.contains("产品小明") == true, "[\(tag)] nickname with punctuation must be preserved, got: \(frame.bubbles[1].senderLabel ?? "nil")")
            XCTAssertEqual(frame.bubbles[2].senderLabel, "研发_Bob", "[\(tag)] 3rd enlarged nickname must be preserved and not overwritten by big sticker")
            XCTAssertFalse(frame.bubbles.contains { $0.senderLabel == "冲鸭" || $0.text.contains("冲鸭") }, "[\(tag)] giant transparent sticker must not leak")
        }
    }

    @MainActor
    func testAutoScrollerBottomSeekCalibrationAndGroupBoundaryPeek() {
        let scroller = AutoScroller()
        scroller.resetForSession()

        // StepContext provides fast bottom-seek step size >= 420px
        let ctx = AutoScroller.StepContext(
            windowFrame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            paneLeft: 0.25,
            inputFloor: 0.18
        )
        XCTAssertGreaterThanOrEqual(ctx.bottomSeekStepPixels, 420)

        // Downward probe producing `.gapDown` must NOT prematurely lock calibration
        XCTAssertEqual(scroller.observeBottomSeekStitchDirection(.gapDown), .movedUnknown)
        XCTAssertFalse(scroller.hasCalibratedDirection)
        XCTAssertFalse(scroller.isInvertedSign)

        // Downward probe that accidentally moved `.up` flips sign & locks calibration
        XCTAssertEqual(scroller.observeBottomSeekStitchDirection(.up), .movedUpFlippedSign)
        XCTAssertTrue(scroller.hasCalibratedDirection)
        XCTAssertTrue(scroller.isInvertedSign)

        // Fresh session: downward probe moving `.down` locks calibration without flipping
        scroller.resetForSession()
        XCTAssertEqual(scroller.observeBottomSeekStitchDirection(.down), .movedDown)
        XCTAssertTrue(scroller.hasCalibratedDirection)
        XCTAssertFalse(scroller.isInvertedSign)

        // Sparse stored archive of 50 messages MUST NEVER short-circuit live `.last30` backfill
        let sparseStored = (1...50).map { i in
            ChatMessage(sender: "Alice", side: .peer, text: "旧存档第\(i)条消息完整正文", timeLabel: "2026-12-20 02:43")
        }
        let connectedTail = Array(sparseStored.suffix(8))
        XCTAssertFalse(
            AmbientWeChatCollector.isBackfillSatisfied(
                scope: .last30,
                freshMessages: connectedTail,
                storedMessages: sparseStored
            ),
            "Even when Step 0 overlaps a 50-message sparse archive, explicit .last30 backfill must continue scrolling until freshMessages itself has 30 messages"
        )

        // Group boundary sender peek triggers ONLY when earliest included message sits at top edge with fallback "群成员"
        var msgs30 = (1...30).map { i in
            ChatMessage(sender: i == 1 ? "群成员" : "Alice", side: .peer, text: "第\(i)条消息", timeLabel: "2026-12-21 23:42")
        }
        XCTAssertTrue(AmbientWeChatCollector.needsGroupBoundarySenderPeek(scope: .last30, isGroup: true, messages: msgs30))
        XCTAssertFalse(AmbientWeChatCollector.needsGroupBoundarySenderPeek(scope: .last30, isGroup: false, messages: msgs30))
        msgs30[0].sender = "Bob"
        XCTAssertFalse(AmbientWeChatCollector.needsGroupBoundarySenderPeek(scope: .last30, isGroup: true, messages: msgs30))
    }

    func testMarkdownExporterMergeEliminatesRepeatedFlushDuplicationAndMaintainsChronologicalOrder() {
        // 1) Repeated passive OCR flushes of >30 messages (45 msgs) must be 100% idempotent (ZERO growth/duplication!)
        let base45: [ChatMessage] = (1...45).map { i in
            let minute = 10 + (i / 10)
            return ChatMessage(
                sender: i % 3 == 0 ? "群成员" : "Alice",
                side: .peer,
                text: "群聊高活跃度消息编号_\(i)_完整内容",
                timeLabel: String(format: "2026-12-21 23:%02d", minute)
            )
        }
        var archive = base45
        for tick in 1...4 {
            var incoming = base45
            // Simulate a newly named sender upgrade on tick 2 and a brand-new message at the tail on tick 3
            if tick == 2 {
                incoming[2].sender = "Bob"
            }
            if tick >= 3 {
                incoming.append(ChatMessage(
                    sender: "Carol",
                    side: .peer,
                    text: "最新一条到达的群消息内容",
                    timeLabel: "2026-12-21 23:55"
                ))
            }
            archive = MarkdownExporter.mergeChronologicalMessages(stored: archive, fresh: incoming, redaction: .disabled)
        }
        XCTAssertEqual(archive.count, 46, "Repeated 45-msg flushes must NEVER duplicate messages >30 entries back")
        XCTAssertEqual(archive[2].sender, "Bob", "In-place merge should upgrade fallback 群成员 -> Bob")
        XCTAssertEqual(archive.last?.timeLabel, "2026-12-21 23:55")

        // 2) Tail-anchored contiguous backfill replaces sparse gap cleanly & upgrades 群成员 -> real names
        let sparseArchive: [ChatMessage] = [
            ChatMessage(sender: "Alice", side: .peer, text: "昨天凌晨的一条老消息", timeLabel: "2026-12-20 02:43"),
            ChatMessage(sender: "Bob", side: .peer, text: "今天傍晚的一条消息", timeLabel: "2026-12-21 18:32"),
            ChatMessage(sender: "群成员", side: .peer, text: "晚上最新第一条消息内容", timeLabel: "2026-12-21 23:42"),
            ChatMessage(sender: "群成员", side: .peer, text: "晚上最新第二条消息内容", timeLabel: "2026-12-21 23:42"),
        ]
        let contiguousBackfill: [ChatMessage] = [
            ChatMessage(sender: "Carol", side: .peer, text: "晚上十点半补滚抓到的消息", timeLabel: "2026-12-21 22:30"),
            ChatMessage(sender: "Dave", side: .peer, text: "晚上十一点补滚抓到的消息", timeLabel: "2026-12-21 23:00"),
            ChatMessage(sender: "Alice", side: .peer, text: "晚上最新第一条消息内容", timeLabel: "2026-12-21 23:42"),
            ChatMessage(sender: "Bob", side: .peer, text: "晚上最新第二条消息内容", timeLabel: "2026-12-21 23:42"),
        ]
        let mergedBackfill = MarkdownExporter.mergeChronologicalMessages(
            stored: sparseArchive,
            fresh: contiguousBackfill,
            redaction: .disabled
        )
        XCTAssertEqual(mergedBackfill.count, 6)
        XCTAssertEqual(
            mergedBackfill.compactMap(\.timeLabel),
            ["2026-12-20 02:43", "2026-12-21 18:32", "2026-12-21 22:30", "2026-12-21 23:00", "2026-12-21 23:42", "2026-12-21 23:42"]
        )
        XCTAssertEqual(mergedBackfill[4].sender, "Alice")
        XCTAssertEqual(mergedBackfill[5].sender, "Bob")

        // 3) Disjoint older timestamp block MUST insert chronologically before newer messages, never backwards at the end!
        let existingNewer: [ChatMessage] = [
            ChatMessage(sender: "Alice", side: .peer, text: "最早存盘的消息", timeLabel: "2026-12-20 02:28"),
            ChatMessage(sender: "Bob", side: .peer, text: "今晚十一点四十二分消息", timeLabel: "2026-12-21 23:42"),
            ChatMessage(sender: "Carol", side: .peer, text: "今晚十一点五十五分消息", timeLabel: "2026-12-21 23:55"),
        ]
        let olderDisjoint: [ChatMessage] = [
            ChatMessage(sender: "Dave", side: .peer, text: "今晚十一点三十七分错过的消息", timeLabel: "2026-12-21 23:37"),
        ]
        let chronological = MarkdownExporter.mergeChronologicalMessages(
            stored: existingNewer,
            fresh: olderDisjoint,
            redaction: .disabled
        )
        XCTAssertEqual(
            chronological.compactMap(\.timeLabel),
            ["2026-12-20 02:28", "2026-12-21 23:37", "2026-12-21 23:42", "2026-12-21 23:55"]
        )

        // 4) Cross-day false anchoring guard: common tail replies 10 days apart must NOT splice today before 10 days ago
        let tenDaysAgo: [ChatMessage] = [
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-10 09:00"),
            ChatMessage(sender: "Bob", side: .peer, text: "好的", timeLabel: "2026-12-10 09:01"),
        ]
        let todayBackfill: [ChatMessage] = [
            ChatMessage(sender: "Carol", side: .peer, text: "今天早上的需求同步", timeLabel: "2026-12-21 10:00"),
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-21 10:01"),
            ChatMessage(sender: "Bob", side: .peer, text: "好的", timeLabel: "2026-12-21 10:02"),
        ]
        let crossDayMerged = MarkdownExporter.mergeChronologicalMessages(stored: tenDaysAgo, fresh: todayBackfill, redaction: .disabled)
        XCTAssertEqual(crossDayMerged.count, 5)
        XCTAssertEqual(
            crossDayMerged.compactMap(\.timeLabel),
            ["2026-12-10 09:00", "2026-12-10 09:01", "2026-12-21 10:00", "2026-12-21 10:01", "2026-12-21 10:02"]
        )

        // 5) Step 5 protects short stamped replies from collapsing into older unstamped replies, places leading
        //    nil-timestamp messages BEFORE the following timestamp, and aligns redaction placeholders with `alignedFresh`.
        let storedWithUnstampedAndPhone: [ChatMessage] = [
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: nil),
            ChatMessage(sender: "Alice", side: .peer, text: "联系 [PHONE_1] 处理", timeLabel: "2026-12-21 12:00"),
        ]
        let incomingStep5: [ChatMessage] = [
            ChatMessage(sender: "Dave", side: .peer, text: "中午前的未标时间铺垫消息", timeLabel: nil),
            ChatMessage(sender: "Alice", side: .peer, text: "联系 13800138000 处理", timeLabel: "2026-12-21 12:00"),
            ChatMessage(sender: "Bob", side: .peer, text: "收到", timeLabel: "2026-12-21 15:00"),
        ]
        let aligned = MarkdownExporter.mergeChronologicalMessagesWithAlignedFresh(
            stored: storedWithUnstampedAndPhone,
            fresh: incomingStep5,
            redaction: .allEnabled
        )
        // Older unstamped "收到" must keep timeLabel == nil, new 15:00 "收到" must NOT be dropped!
        XCTAssertEqual(aligned.merged.first?.text, "收到")
        XCTAssertNil(aligned.merged.first?.timeLabel)
        XCTAssertTrue(aligned.merged.contains { $0.text == "收到" && $0.timeLabel == "2026-12-21 15:00" })
        // Placeholder numbering in `alignedFresh` must match `merged` (`[PHONE_1]`, never drifted to `[PHONE_2]`)
        XCTAssertTrue(aligned.alignedFresh.contains { $0.text == "联系 [PHONE_1] 处理" })
        // Leading nil-time message in a disjoint Step-5 batch must be inserted BEFORE the 12:00 anchor, not after!
        let storedAnchorOnly = [
            ChatMessage(sender: "Alice", side: .peer, text: "十二点准时开会讨论", timeLabel: "2026-12-21 12:00"),
        ]
        let disjointLeadingNil = [
            ChatMessage(sender: "Bob", side: .peer, text: "十二点前的背景说明文字", timeLabel: nil),
            ChatMessage(sender: "Carol", side: .peer, text: "十二点补充的第二条发言", timeLabel: "2026-12-21 12:00"),
        ]
        let placed = MarkdownExporter.mergeChronologicalMessages(stored: storedAnchorOnly, fresh: disjointLeadingNil, redaction: .disabled)
        XCTAssertEqual(placed.map(\.text), ["十二点前的背景说明文字", "十二点准时开会讨论", "十二点补充的第二条发言"])

        // 6) Full-archive (>500 msgs) Step 5 dedup: a non-contiguous scroll-back 500+ messages deep (which
        //    bypasses Step 1 containment and genuinely exercises Step 5 `exactStampedByKey`/`indicesByEffectiveTime`)
        //    must produce 0 duplicates, AND an early nil-timestamped entry at index 0 must NEVER steal/drop a
        //    brand-new stamped occurrence of the same >=8-char recurring message!
        let recurringText = "每天早上十点同步一下进度"
        var huge600: [ChatMessage] = [
            ChatMessage(sender: "Alice", side: .peer, text: recurringText, timeLabel: nil),
        ]
        huge600.append(contentsOf: (1..<600).map { i in
            let day = 20 + (i / 300)
            let hour = (i % 300) / 30
            let min = (i % 30) * 2
            return ChatMessage(
                sender: "Alice",
                side: .peer,
                text: "高频群聊历史归档消息序号_\(i)_完整内容",
                timeLabel: String(format: "2026-12-%02d %02d:%02d", day, hour, min)
            )
        })
        // Non-contiguous slice (skips index 50) + one brand-new stamped recurring message -> forces Step 5!
        let nonContiguousScrollBack = Array(huge600[40..<50])
            + Array(huge600[51..<65])
            + [ChatMessage(sender: "Alice", side: .peer, text: recurringText, timeLabel: "2026-12-22 10:00")]
        var hugeArchive = huge600
        for _ in 1...4 {
            hugeArchive = MarkdownExporter.mergeChronologicalMessages(
                stored: hugeArchive,
                fresh: nonContiguousScrollBack,
                redaction: .disabled
            )
        }
        XCTAssertEqual(hugeArchive.count, 601, "Step 5 full-archive dedup must add only the 1 genuinely new recurring message and duplicate 0 historical entries")
        XCTAssertTrue(hugeArchive.contains { $0.text == recurringText && $0.timeLabel == "2026-12-22 10:00" }, "Early nil-time entry at index 0 must NEVER steal or drop a newer stamped recurring message")
        XCTAssertNil(hugeArchive.first?.timeLabel, "Early nil-time entry at index 0 must remain unstamped")

        // 7) Perceptual header fingerprint tolerates minor vibrancy shimmer while catching single-emoji chat switches.
        let rec = WeChatFrameRecognizer()
        let cfgPenguin = RenderConfig(title: "🐧", theme: .wechat421Dark, scale: 2.0)
        let cfgCat = RenderConfig(title: "🐱", theme: .wechat421Dark, scale: 2.0)
        let imgPenguin = renderWindow(cfgPenguin) { $0.drawPeerBubble(text: "测试企鹅窗口") }
        let imgCat = renderWindow(cfgCat) { $0.drawPeerBubble(text: "测试猫咪窗口") }
        let geoP = rec.inspectGeometryAndHash(cgImage: imgPenguin, windowFrameWidth: cfgPenguin.logicalWidth, windowFrameHeight: cfgPenguin.logicalHeight, windowTitle: "微信")
        let fpPenguin = rec.computeHeaderFingerprint(cgImage: imgPenguin, paneLeft: geoP.paneLeft, paneRight: geoP.paneRight, headerBottom: geoP.headerBottom)
        let fpCat = rec.computeHeaderFingerprint(cgImage: imgCat, paneLeft: geoP.paneLeft, paneRight: geoP.paneRight, headerBottom: geoP.headerBottom)
        var fpPenguinShimmer = fpPenguin
        for i in fpPenguinShimmer.indices {
            fpPenguinShimmer[i] = UInt8(min(255, Int(fpPenguinShimmer[i]) + (i % 3)))
        }
        XCTAssertTrue(WeChatFrameRecognizer.headerFingerprintsMatch(fpPenguin, fpPenguinShimmer), "Minor 0-2 luma vibrancy shimmer must still match same pure-emoji chat")
        XCTAssertFalse(WeChatFrameRecognizer.headerFingerprintsMatch(fpPenguin, fpCat), "Switching pure-emoji chat 🐧 -> 🐱 must be detected as different chat")
    }
}
