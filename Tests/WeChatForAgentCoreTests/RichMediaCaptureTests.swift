import AppKit
import CoreGraphics
import ImageIO
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

final class RichMediaCaptureTests: XCTestCase {

    // MARK: - Helper Synthetic Renderer (Light & Dark)

    private struct SimpleTheme {
        let name: String
        let sidebarBG: NSColor
        let canvasBG: NSColor
        let hairline: NSColor
        let peerBG: NSColor
        let selfBG: NSColor
        let peerText: NSColor
        let selfText: NSColor
        let mutedText: NSColor
        let isDark: Bool

        static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
            NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: 1.0)
        }

        static let light = SimpleTheme(
            name: "Light",
            sidebarBG: rgb(230, 230, 232),
            canvasBG: rgb(250, 250, 250),
            hairline: rgb(228, 228, 228),
            peerBG: rgb(238, 238, 240),
            selfBG: rgb(157, 242, 159),
            peerText: rgb(24, 24, 24),
            selfText: rgb(20, 20, 20),
            mutedText: rgb(142, 142, 146),
            isDark: false
        )

        static let dark = SimpleTheme(
            name: "Dark",
            sidebarBG: rgb(34, 34, 36),
            canvasBG: rgb(25, 25, 25),
            hairline: rgb(46, 46, 48),
            peerBG: rgb(44, 44, 44),
            selfBG: rgb(62, 181, 117),
            peerText: rgb(232, 232, 234),
            selfText: rgb(18, 18, 18),
            mutedText: rgb(138, 138, 142),
            isDark: true
        )
    }

    private func renderRichChatWindow(theme: SimpleTheme) throws -> (image: CGImage, size: CGSize) {
        let w: CGFloat = 1280
        let h: CGFloat = 1120
        let scale: CGFloat = 2.0
        let sidebarW: CGFloat = 300
        let headerH: CGFloat = 66
        let inputH: CGFloat = 170
        let paneX = sidebarW
        let paneW = w - sidebarW

        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(w * scale),
            pixelsHigh: Int(h * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = NSSize(width: w, height: h)

        func topRect(_ x: CGFloat, _ yTop: CGFloat, _ rw: CGFloat, _ rh: CGFloat) -> NSRect {
            NSRect(x: x, y: h - yTop - rh, width: rw, height: rh)
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        // Canvas + Sidebar + Hairlines + Header Title
        theme.canvasBG.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        theme.sidebarBG.setFill()
        topRect(0, 0, sidebarW, h).fill()
        theme.hairline.setFill()
        topRect(sidebarW, 0, 1, h).fill()
        topRect(sidebarW, headerH, paneW, 1).fill()
        topRect(sidebarW, h - inputH, paneW, 1).fill()

        ("产品设计讨论" as NSString).draw(
            in: topRect(paneX + 20, 20, 300, 28),
            withAttributes: [.font: NSFont.systemFont(ofSize: 16, weight: .semibold), .foregroundColor: theme.peerText]
        )

        var y: CGFloat = headerH + 22

        // Time divider
        let timeStr = "14:20"
        let timeAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme.mutedText]
        let tSz = (timeStr as NSString).size(withAttributes: timeAttrs)
        (timeStr as NSString).draw(in: topRect(paneX + (paneW - tSz.width) / 2, y, tSz.width + 6, 18), withAttributes: timeAttrs)
        y += 28

        // 1) Peer text bubble + avatar
        do {
            let txt = "先看下这张新界面方案图"
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: theme.peerText]
            let sz = (txt as NSString).size(withAttributes: attrs)
            let bW = sz.width + 28, bH: CGFloat = 40
            NSColor(srgbRed: 0.36, green: 0.56, blue: 0.78, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(paneX + 20, y, 34, 34), xRadius: 5, yRadius: 5).fill()
            theme.peerBG.setFill()
            NSBezierPath(roundedRect: topRect(paneX + 64, y, bW, bH), xRadius: 6, yRadius: 6).fill()
            (txt as NSString).draw(in: topRect(paneX + 78, y + 10, sz.width + 6, 22), withAttributes: attrs)
            y += bH + 18
        }

        // 2) Peer ZERO-TEXT colorful photo bubble (180x130pt) + avatar
        do {
            let pW: CGFloat = 180, pH: CGFloat = 130
            let px = paneX + 64
            NSColor(srgbRed: 0.36, green: 0.56, blue: 0.78, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(paneX + 20, y, 34, 34), xRadius: 5, yRadius: 5).fill()
            let rect = topRect(px, y, pW, pH)
            let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            let grad = NSGradient(
                starting: NSColor(srgbRed: 0.12, green: 0.48, blue: 0.88, alpha: 1),
                ending: NSColor(srgbRed: 0.92, green: 0.42, blue: 0.24, alpha: 1)
            )
            grad?.draw(in: rect, angle: 35)
            // High-contrast geometric motif inside photo so dHash is non-trivial
            NSColor.white.withAlphaComponent(0.90).setFill()
            NSBezierPath(ovalIn: topRect(px + 28, y + 24, 48, 48)).fill()
            NSColor(srgbRed: 0.08, green: 0.24, blue: 0.36, alpha: 1).setFill()
            topRect(px + 92, y + 58, 66, 48).fill()
            NSGraphicsContext.restoreGraphicsState()
            y += pH + 18
        }

        // 3) Peer web link card (280x128pt) — MUST be tagged `.linkCard` with `windowNormalizedRect`
        do {
            let cW: CGFloat = 280, cH: CGFloat = 128
            let cx = paneX + 64
            NSColor(srgbRed: 0.36, green: 0.56, blue: 0.78, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(paneX + 20, y, 34, 34), xRadius: 5, yRadius: 5).fill()
            let cardBG = theme.isDark ? SimpleTheme.rgb(44, 44, 46) : NSColor.white
            cardBG.setFill()
            let cardPath = NSBezierPath(roundedRect: topRect(cx, y, cW, cH), xRadius: 6, yRadius: 6)
            cardPath.fill()
            if !theme.isDark {
                SimpleTheme.rgb(236, 236, 238).setStroke()
                cardPath.lineWidth = 0.5
                cardPath.stroke()
            }
            ("架构演进复盘笔记" as NSString).draw(
                in: topRect(cx + 14, y + 12, 180, 24),
                withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: theme.peerText]
            )
            ("本地优先设计细节拆解" as NSString).draw(
                in: topRect(cx + 14, y + 42, 180, 20),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme.mutedText]
            )
            NSColor(srgbRed: 0.86, green: 0.24, blue: 0.32, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(cx + cW - 64, y + 36, 48, 48), xRadius: 6, yRadius: 6).fill()
            theme.hairline.setFill()
            topRect(cx + 12, y + cH - 30, cW - 24, 1).fill()
            ("小红书" as NSString).draw(
                in: topRect(cx + 14, y + cH - 24, 90, 18),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: theme.mutedText]
            )
            y += cH + 18
        }

        // 4) Self green text reply + avatar
        do {
            let txt = "收到，我也发一张对比图"
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: theme.selfText]
            let sz = (txt as NSString).size(withAttributes: attrs)
            let bW = sz.width + 28, bH: CGFloat = 40
            let bx = paneX + paneW - 64 - bW
            NSColor(srgbRed: 0.25, green: 0.45, blue: 0.65, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(paneX + paneW - 54, y, 34, 34), xRadius: 5, yRadius: 5).fill()
            theme.selfBG.setFill()
            NSBezierPath(roundedRect: topRect(bx, y, bW, bH), xRadius: 6, yRadius: 6).fill()
            (txt as NSString).draw(in: topRect(bx + 14, y + 10, sz.width + 6, 22), withAttributes: attrs)
            y += bH + 18
        }

        // 5) Self right-anchored ZERO-TEXT chart/image bubble (170x118pt) + avatar
        do {
            let pW: CGFloat = 170, pH: CGFloat = 118
            let px = paneX + paneW - 64 - pW
            NSColor(srgbRed: 0.25, green: 0.45, blue: 0.65, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(paneX + paneW - 54, y, 34, 34), xRadius: 5, yRadius: 5).fill()
            NSColor(srgbRed: 0.14, green: 0.18, blue: 0.24, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(px, y, pW, pH), xRadius: 8, yRadius: 8).fill()
            NSColor(srgbRed: 0.18, green: 0.80, blue: 0.52, alpha: 1).setFill()
            topRect(px + 22, y + 66, 26, 36).fill()
            NSColor(srgbRed: 0.96, green: 0.64, blue: 0.16, alpha: 1).setFill()
            topRect(px + 68, y + 36, 26, 66).fill()
            NSColor(srgbRed: 0.36, green: 0.62, blue: 0.98, alpha: 1).setFill()
            topRect(px + 114, y + 22, 26, 80).fill()
            y += pH + 18
        }

        // 6) Peer mobile WeChat-in-WeChat screenshot (220x150pt with embedded green bubble!) + avatar
        //    Text inside MUST stay filtered, while Plan A crops the whole screenshot bubble cleanly!
        do {
            let sW: CGFloat = 220, sH: CGFloat = 150
            let sx = paneX + 64
            NSColor(srgbRed: 0.36, green: 0.56, blue: 0.78, alpha: 1).setFill()
            NSBezierPath(roundedRect: topRect(paneX + 20, y, 34, 34), xRadius: 5, yRadius: 5).fill()
            SimpleTheme.rgb(237, 237, 237).setFill()
            NSBezierPath(roundedRect: topRect(sx, y, sW, sH), xRadius: 6, yRadius: 6).fill()
            SimpleTheme.rgb(218, 218, 218).setFill()
            topRect(sx, y + 26, sW, 1).fill()
            NSColor.white.setFill()
            NSBezierPath(roundedRect: topRect(sx + 16, y + 38, 128, 32), xRadius: 4, yRadius: 4).fill()
            ("截图里的假群消息" as NSString).draw(
                in: topRect(sx + 22, y + 46, 116, 18),
                withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: SimpleTheme.rgb(30, 30, 30)]
            )
            SimpleTheme.rgb(149, 236, 105).setFill()
            NSBezierPath(roundedRect: topRect(sx + 84, y + 84, 120, 32), xRadius: 4, yRadius: 4).fill()
            ("截图里假绿色回复" as NSString).draw(
                in: topRect(sx + 90, y + 92, 108, 18),
                withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: SimpleTheme.rgb(20, 20, 20)]
            )
        }

        NSGraphicsContext.restoreGraphicsState()
        return (try XCTUnwrap(rep.cgImage), CGSize(width: w, height: h))
    }

    // MARK: - 1. Plan A End-to-End Image Cropping & Link Card Tagging

    func testPlanACropsZeroTextPhotoSelfImageAndScreenshotInChronologicalOrder_LightAndDark() throws {
        let rec = WeChatFrameRecognizer()
        for theme in [SimpleTheme.light, SimpleTheme.dark] {
            let tmpDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("wfa-plana-\(theme.name)-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let (cg, size) = try renderRichChatWindow(theme: theme)
            let geo = rec.inspectGeometryAndHash(
                cgImage: cg,
                windowFrameWidth: size.width,
                windowFrameHeight: size.height,
                windowTitle: "微信"
            )

            // Passive mode (`captureMediaRoot: nil`) MUST NOT create any attachment files on disk.
            let passiveFrame = try XCTUnwrap(rec.recognizeFrame(
                cgImage: cg,
                paneLeft: geo.paneLeft,
                paneRight: geo.paneRight,
                headerBottom: geo.headerBottom,
                inputFloor: geo.inputFloor,
                frameHash: geo.frameHash,
                windowTitleHint: "微信",
                windowFrameSize: size,
                captureMediaRoot: nil
            ))
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("attachments").path),
                "[\(theme.name)] passive OCR must never write attachments"
            )
            XCTAssertFalse(passiveFrame.bubbles.contains { $0.kind == .image })

            // Explicit mode (`captureMediaRoot: tmpDir`) MUST crop all 3 images in chronological order + tag link card!
            let frame = try XCTUnwrap(rec.recognizeFrame(
                cgImage: cg,
                paneLeft: geo.paneLeft,
                paneRight: geo.paneRight,
                headerBottom: geo.headerBottom,
                inputFloor: geo.inputFloor,
                frameHash: geo.frameHash,
                windowTitleHint: "微信",
                windowFrameSize: size,
                captureMediaRoot: tmpDir
            ))

            let joinedText = frame.bubbles.map(\.text).joined(separator: "\n")
            XCTAssertFalse(joinedText.contains("截图里的假群消息"), "[\(theme.name)] screenshot text must remain filtered")
            XCTAssertFalse(joinedText.contains("截图里假绿色回复"), "[\(theme.name)] screenshot green bubble text must remain filtered")

            XCTAssertEqual(frame.bubbles.count, 6, "[\(theme.name)] expected 6 chronological bubbles (text, photo, linkCard, selfText, selfChart, screenshot), got: \(frame.bubbles)")
            guard frame.bubbles.count == 6 else { continue }

            XCTAssertEqual(frame.bubbles[0].kind, .text)
            XCTAssertEqual(frame.bubbles[0].side, .peer)
            XCTAssertTrue(frame.bubbles[0].text.contains("新界面方案图"))

            // Bubble 1: peer zero-text photo
            XCTAssertEqual(frame.bubbles[1].kind, .image)
            XCTAssertEqual(frame.bubbles[1].side, .peer)
            XCTAssertEqual(frame.bubbles[1].timeLabel, "14:20")
            XCTAssertTrue(frame.bubbles[1].text.hasPrefix("[图片] @"))
            XCTAssertNotNil(frame.bubbles[1].mediaHash)
            XCTAssertNotNil(frame.bubbles[1].windowNormalizedRect)
            let p1 = try XCTUnwrap(frame.bubbles[1].mediaPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: p1))

            // Bubble 2: peer web link card tagged `.linkCard` with windowNormalizedRect
            XCTAssertEqual(frame.bubbles[2].kind, .linkCard, "[\(theme.name)] bubble[2]=\(frame.bubbles[2])")
            XCTAssertEqual(frame.bubbles[2].side, .peer, "[\(theme.name)]")
            XCTAssertTrue(frame.bubbles[2].text.contains("架构演进复盘笔记"), "[\(theme.name)] text=\(frame.bubbles[2].text)")
            XCTAssertNotNil(frame.bubbles[2].windowNormalizedRect, "[\(theme.name)]")

            // Bubble 3: self green text
            XCTAssertEqual(frame.bubbles[3].kind, .text)
            XCTAssertEqual(frame.bubbles[3].side, .selfUser)

            // Bubble 4: self right-anchored image
            XCTAssertEqual(frame.bubbles[4].kind, .image)
            XCTAssertEqual(frame.bubbles[4].side, .selfUser)
            let p4 = try XCTUnwrap(frame.bubbles[4].mediaPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: p4))

            // Bubble 5: peer filtered screenshot cropped as image
            XCTAssertEqual(frame.bubbles[5].kind, .image)
            XCTAssertEqual(frame.bubbles[5].side, .peer)
            let p5 = try XCTUnwrap(frame.bubbles[5].mediaPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: p5))

            // Distinct cropped files + strict 0o700 dir / 0o600 file permissions
            XCTAssertEqual(Set([p1, p4, p5]).count, 3)
            let dirAttrs = try FileManager.default.attributesOfItem(atPath: tmpDir.appendingPathComponent("attachments").path)
            XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            let fileAttrs = try FileManager.default.attributesOfItem(atPath: p1)
            XCTAssertEqual((fileAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
    }

    // MARK: - 2. TimelineStitcher Image dHash Dedup, Original Upgrade & Link Card URL Merge

    func testTimelineStitcherImageDHashDedupOriginalUpgradeAndLinkCardURLMerge() throws {
        let stitcher = TimelineStitcher()
        let imgHashA: UInt64 = 0x1234_5678_9ABC_DEF0
        let imgHashANear: UInt64 = 0x1234_5678_9ABC_DEF3 // Hamming distance = 2 (<= 6)
        let imgHashB: UInt64 = 0xFEDC_BA98_7654_3210     // Distinct photo

        // Frame 0: clipped Plan A crop + unenriched link card
        _ = stitcher.ingestFrame(title: "富媒体拼接", isGroup: false, bubbles: [
            CapturedBubble(
                side: .peer,
                text: "[图片] @~/RawContext/WeChat/attachments/img_aaaaaaaaaaaa.png",
                isTopClipped: true,
                kind: .image,
                mediaPath: "/tmp/img_aaaaaaaaaaaa.png",
                mediaHash: imgHashA,
                isOriginalMedia: false
            ),
            CapturedBubble(
                side: .peer,
                text: "深度技术分享文章标题\n小红书",
                kind: .linkCard
            ),
        ], preferredGapDirection: .down)

        // Frame 1 (scrolled up): earlier distinct photo B + full Plan B original of photo A + URL-enriched link card
        let r1 = stitcher.ingestFrame(title: "富媒体拼接", isGroup: false, bubbles: [
            CapturedBubble(
                side: .peer,
                text: "[图片] @~/RawContext/WeChat/attachments/img_bbbbbbbbbbbb.png",
                kind: .image,
                mediaPath: "/tmp/img_bbbbbbbbbbbb.png",
                mediaHash: imgHashB,
                isOriginalMedia: false
            ),
            CapturedBubble(
                side: .peer,
                text: "[图片] @~/RawContext/WeChat/attachments/orig_cccccccccccc.jpg",
                isTopClipped: false,
                kind: .image,
                mediaPath: "/tmp/orig_cccccccccccc.jpg",
                mediaHash: imgHashANear,
                isOriginalMedia: true
            ),
            CapturedBubble(
                side: .peer,
                text: "深度技术分享文章标题\n小红书\nhttps://example.com/note/42",
                kind: .linkCard,
                sharedURL: "https://example.com/note/42"
            ),
        ], preferredGapDirection: .up)

        XCTAssertEqual(r1.gapCount, 0)
        let draft = stitcher.buildDraft(source: .ambientOCR)
        XCTAssertEqual(draft.messages.count, 3, "Distinct photo B + upgraded photo A + enriched link card = 3 messages")
        XCTAssertEqual(draft.messages[0].text, "[图片] @~/RawContext/WeChat/attachments/img_bbbbbbbbbbbb.png")
        XCTAssertEqual(draft.messages[1].text, "[图片] @~/RawContext/WeChat/attachments/orig_cccccccccccc.jpg")
        XCTAssertEqual(draft.messages[2].sharedURL, "https://example.com/note/42")
        XCTAssertTrue(draft.messages[2].text.contains("https://example.com/note/42"))

        // MarkdownExporter incremental merge MUST preserve both distinct image paths (never fuzzy-collapse by prefix!)
        let merged = MarkdownExporter.mergeChronologicalMessages(
            stored: [draft.messages[0], draft.messages[1]],
            fresh: [draft.messages[1], draft.messages[2]],
            redaction: .disabled
        )
        XCTAssertEqual(merged.count, 3)
        XCTAssertTrue(merged[0].text.contains("img_bbbbbbbbbbbb.png"))
        XCTAssertTrue(merged[1].text.contains("orig_cccccccccccc.jpg"))
        XCTAssertEqual(merged[2].sharedURL, "https://example.com/note/42")
    }

    // MARK: - 3. Plan B RichMediaMenuPolicy Allowlist & Safety

    func testRichMediaMenuPolicyAllowlistAndDestructiveRejection() {
        let pt = { (y: CGFloat) in CGPoint(x: 400, y: y) }

        // Link card prefers "复制链接" over "复制", never picks destructive actions
        let linkMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "复制 ⌘C", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "转发", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "复制链接", screenPoint: pt(160)),
            RichMediaMenuPolicy.MenuCandidate(label: "删除", screenPoint: pt(190)),
        ]
        XCTAssertEqual(
            RichMediaMenuPolicy.selectBestMenuItem(candidates: linkMenu, for: .linkCard)?.label,
            "复制链接"
        )

        // Falls back to "复制 ⌘C" / "Copy" when "复制链接" is absent
        let simpleLinkMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "转发", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "Copy ⌘C", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "Delete", screenPoint: pt(160)),
        ]
        XCTAssertEqual(
            RichMediaMenuPolicy.selectBestMenuItem(candidates: simpleLinkMenu, for: .linkCard)?.label,
            "Copy ⌘C"
        )

        // Image prefers "复制图片" over "复制"
        let imgMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "另存为…", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "复制图片", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "复制", screenPoint: pt(160)),
        ]
        XCTAssertEqual(
            RichMediaMenuPolicy.selectBestMenuItem(candidates: imgMenu, for: .image)?.label,
            "复制图片"
        )

        // Strictly returns nil when only non-allowlisted / destructive items exist
        let dangerousMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "删除", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "撤回", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "转发", screenPoint: pt(160)),
            RichMediaMenuPolicy.MenuCandidate(label: "多选", screenPoint: pt(190)),
            RichMediaMenuPolicy.MenuCandidate(label: "收藏", screenPoint: pt(220)),
            RichMediaMenuPolicy.MenuCandidate(label: "Forward", screenPoint: pt(250)),
            RichMediaMenuPolicy.MenuCandidate(label: "Delete", screenPoint: pt(280)),
        ]
        XCTAssertNil(RichMediaMenuPolicy.selectBestMenuItem(candidates: dangerousMenu, for: .linkCard))
        XCTAssertNil(RichMediaMenuPolicy.selectBestMenuItem(candidates: dangerousMenu, for: .image))
        XCTAssertNil(RichMediaMenuPolicy.selectBestMenuItem(candidates: linkMenu, for: .text))

        // URL formatting avoids duplication
        XCTAssertEqual(
            RichMediaMenuPolicy.formatEnrichedCardText(existingText: "标题\n小红书", url: "https://example.com/a"),
            "标题\n小红书\nhttps://example.com/a"
        )
        XCTAssertEqual(
            RichMediaMenuPolicy.formatEnrichedCardText(existingText: "标题\nhttps://example.com/a", url: "https://example.com/a"),
            "标题\nhttps://example.com/a"
        )
    }

    // MARK: - 4. PasteboardGuard, Clipboard Extraction & Watcher Suppression

    @MainActor
    func testPasteboardGuardLosslessRestoreSensitiveFailClosedAndWatcherSuppression() throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("wfa.test.richmedia.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        // 1) Normal multi-type snapshot -> overwrite -> exact restore
        pb.clearContents()
        let origItem = NSPasteboardItem()
        origItem.setString("original-user-clipboard", forType: .string)
        origItem.setString("https://example.com/original", forType: .URL)
        pb.writeObjects([origItem])

        let guardSnap = try XCTUnwrap(PasteboardGuard.capture(from: pb))
        pb.clearContents()
        pb.setString("temporary-enriched-url https://example.com/new", forType: .string)
        XCTAssertEqual(WeChatClipboardWatcher.extractHTTPURL(from: pb), "https://example.com/new")

        _ = guardSnap.restore()
        XCTAssertEqual(pb.string(forType: .string), "original-user-clipboard")
        XCTAssertEqual(pb.string(forType: .URL), "https://example.com/original")

        // 2) Sensitive / Vault pasteboard MUST fail closed (capture returns nil)
        pb.clearContents()
        let secretItem = NSPasteboardItem()
        secretItem.setString("super-secret-token", forType: .string)
        secretItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.writeObjects([secretItem])
        XCTAssertNil(PasteboardGuard.capture(from: pb), "Sensitive pasteboards must never be captured or overwritten")
        XCTAssertNil(WeChatClipboardWatcher.extractHTTPURL(from: pb))

        // 3) Watcher suppression blocks internal temporary copies from entering Capture Basket
        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        pb.clearContents()
        pb.setString("baseline", forType: .string)
        _ = watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试")
        let countBefore = watcher.basketMessageCount

        watcher.setInternalCopySuppressed(true)
        pb.clearContents()
        pb.setString("https://example.com/temp-card", forType: .string)
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试"))
        XCTAssertEqual(watcher.basketMessageCount, countBefore)

        watcher.setInternalCopySuppressed(false)
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试"))
        XCTAssertEqual(watcher.basketMessageCount, countBefore)
    }

    // MARK: - 5. AppSettings Backward Compatibility & Fail-Closed Defaults

    func testAppSettingsRichMediaDefaultsAndFailClosed() throws {
        let legacyJSON = #"{"quickCopyScope":"last_50"}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertTrue(decoded.captureImagesInOCR)
        XCTAssertTrue(decoded.enrichLinksAndOriginalMedia)

        let failClosed = SettingsStore.failClosedFallback()
        XCTAssertFalse(failClosed.captureImagesInOCR)
        XCTAssertFalse(failClosed.enrichLinksAndOriginalMedia)
    }

    // MARK: - 6. Regression Guards (dHash Bounds/Entropy, Pasteboard Uncontested, FileURL Fallback, Markdown URL Dedup)

    @MainActor
    func testHardeningGuardsForDHashPasteboardFileURLMarkdownAndStep0Monitor() throws {
        // 1) computeDHash edge-sliver bounds safety (right/bottom 1px sliver must NEVER crash OOB)
        let tinyRep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let tinyCG = try XCTUnwrap(tinyRep.cgImage)
        let rgba = try XCTUnwrap(WeChatFrameRecognizer.RGBABuffer(cgImage: tinyCG, displayScale: 1.0))
        XCTAssertEqual(rgba.computeDHash(boxL: 7, boxR: 8, boxT: 7, boxB: 8), 0)
        XCTAssertEqual(rgba.computeDHash(boxL: 6, boxR: 8, boxT: 6, boxB: 8), 0)
        _ = rgba.computeDHash(boxL: 0, boxR: 8, boxT: 0, boxB: 8)

        // 2) Low-entropy dHashes (<= 5 bits set) must NOT falsely collide in TimelineStitcher
        XCTAssertFalse(PerceptualHash.hasUsableEntropy(0x0000_0000_0000_0007))
        XCTAssertFalse(PerceptualHash.matches(0x0000_0000_0000_0001, 0x0000_0000_0000_0003))
        let stitcher = TimelineStitcher()
        // Frame 0: [text, img_1] ; Frame 1 (scrolled up): [img_2, text] -> overlaps on text, keeps BOTH distinct low-entropy images
        _ = stitcher.ingestFrame(title: "低熵图表", isGroup: false, bubbles: [
            CapturedBubble(
                side: .peer,
                text: "中间分隔消息避免单锚点歧义",
                kind: .text
            ),
            CapturedBubble(
                side: .peer,
                text: "[图片] @~/RawContext/WeChat/attachments/img_111111111111.png",
                kind: .image,
                mediaPath: "/tmp/img_111111111111.png",
                mediaHash: 0x0000_0000_0000_0001
            ),
        ], preferredGapDirection: .down)
        _ = stitcher.ingestFrame(title: "低熵图表", isGroup: false, bubbles: [
            CapturedBubble(
                side: .peer,
                text: "[图片] @~/RawContext/WeChat/attachments/img_222222222222.png",
                kind: .image,
                mediaPath: "/tmp/img_222222222222.png",
                mediaHash: 0x0000_0000_0000_0003
            ),
            CapturedBubble(
                side: .peer,
                text: "中间分隔消息避免单锚点歧义",
                kind: .text
            ),
        ], preferredGapDirection: .up)
        let lowEntropyDraft = stitcher.buildDraft(source: .ambientOCR)
        XCTAssertEqual(lowEntropyDraft.messages.count, 3, "Two distinct low-entropy diagrams must NOT collapse into one")
        XCTAssertTrue(lowEntropyDraft.messages.contains { $0.text.contains("img_111111111111.png") })
        XCTAssertTrue(lowEntropyDraft.messages.contains { $0.text.contains("img_222222222222.png") })

        // 3) PasteboardGuard skips restore when unmodified or externally overwritten, and enforces byte cap
        let pb = NSPasteboard(name: NSPasteboard.Name("wfa.test.guard.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("user-text", forType: .string)
        let g1 = try XCTUnwrap(PasteboardGuard.capture(from: pb))
        let ccBefore = pb.changeCount
        XCTAssertNil(g1.restoreIfUncontested(didMutate: false, expectedChangeCount: g1.initialChangeCount))
        XCTAssertEqual(pb.changeCount, ccBefore, "Unmodified pasteboard must not be rewritten")

        // External write bumps changeCount -> restoreIfUncontested MUST NOT clobber user's new clipboard
        pb.clearContents()
        pb.setString("external-user-copy", forType: .string)
        XCTAssertNil(g1.restoreIfUncontested(didMutate: true, expectedChangeCount: ccBefore))
        XCTAssertEqual(pb.string(forType: .string), "external-user-copy")

        // Oversized pasteboard fails closed under maxBytes cap
        pb.clearContents()
        pb.setData(Data(repeating: 0xAB, count: 1024), forType: .png)
        XCTAssertNil(PasteboardGuard.capture(from: pb, maxBytes: 512))

        // 4) WeChatClipboardWatcher.extractImagePayload handles direct `.fileURL` string fallback
        let tmpPNG = FileManager.default.temporaryDirectory.appendingPathComponent("wfa-fileurl-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpPNG) }
        let pngData = try XCTUnwrap(MediaAttachmentStore.encodePNG(cgImage: tinyCG))
        try pngData.write(to: tmpPNG)
        pb.clearContents()
        let urlItem = NSPasteboardItem()
        urlItem.setString(tmpPNG.absoluteString, forType: .fileURL)
        pb.writeObjects([urlItem])
        let extracted = try XCTUnwrap(WeChatClipboardWatcher.extractImagePayload(from: pb))
        XCTAssertEqual(extracted.ext, "png")
        XCTAssertEqual(extracted.data, pngData)

        // 5) MarkdownExporter parses archived sharedURL and merges URL-enriched card even with 1-char OCR jitter
        let exporter = MarkdownExporter()
        let archivedMD = """
        ---
        title: 卡片去重测试
        ---
        ### 14:20
        - **对方**: 架构演进复盘笔记总结正文
          小红书
          https://example.com/note/99
        """
        let parsed = exporter.parseExistingMessages(from: archivedMD)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].sharedURL, "https://example.com/note/99")

        let unenriched = [ChatMessage(sender: "对方", side: .peer, text: "架构演进复盘笔记总结正文\n小红书", timeLabel: "14:20")]
        let enrichedJitter = [ChatMessage(
            sender: "对方",
            side: .peer,
            text: "架构演进复盘笔记总结正丈\n小红书\nhttps://example.com/note/99",
            timeLabel: "14:20",
            sharedURL: "https://example.com/note/99"
        )]
        let mergedCards = MarkdownExporter.mergeChronologicalMessages(
            stored: unenriched,
            fresh: enrichedJitter,
            redaction: .disabled
        )
        XCTAssertEqual(mergedCards.count, 1, "Enriched link card with 1-char OCR jitter must merge with archived card")
        XCTAssertEqual(mergedCards[0].sharedURL, "https://example.com/note/99")

        // 6) AutoScroller.ensureMonitoringUserIntervention activates global monitoring on Step 0
        let scroller = AutoScroller()
        scroller.resetForSession()
        XCTAssertFalse(scroller.isMonitoringUserIntervention)
        scroller.ensureMonitoringUserIntervention(at: CGPoint(x: 400, y: 400), suppressDuration: 0.2)
        XCTAssertTrue(scroller.isMonitoringUserIntervention)
        scroller.stopMonitoringUserIntervention()
        XCTAssertFalse(scroller.isMonitoringUserIntervention)
    }

    // MARK: - 7. WeChat 4.x Custom Pasteboard Flavors (appmsg XML, Binary Plist, RTF) & TIFF/Legacy File Image

    @MainActor
    func testExtractHTTPURLFromWeChatAppMsgXMLBinaryPlistAndCustomFlavors() throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("wfa.test.appmsg.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        // 1) WeChat 4.x `appmsg` XML inside custom pasteboard flavor (`com.tencent.xinWeChat.msg`) with
        //    thumbnail CDN tags BEFORE `<url><![CDATA[...&amp;...]]></url>` and title-only `.string`.
        let appMsgXML = """
        <msg>
          <appmsg appid="" sdkver="0">
            <title>示例笔记标题</title>
            <des>卡片摘要</des>
            <cdnthumburl>https://sns-webpic-qc.xhscdn.com/thumb.jpg</cdnthumburl>
            <thumburl>https://mmbiz.qpic.cn/mmbiz_jpg/thumb/0</thumburl>
            <headimgurl>https://wx.qlogo.cn/mmhead/avatar/0</headimgurl>
            <url><![CDATA[https://www.xiaohongshu.com/user/profile/abc?xsec_token=1&amp;source=share]]></url>
          </appmsg>
        </msg>
        """
        pb.clearContents()
        let xmlItem = NSPasteboardItem()
        xmlItem.setString("示例笔记标题", forType: .string)
        xmlItem.setData(Data(appMsgXML.utf8), forType: NSPasteboard.PasteboardType("com.tencent.xinWeChat.msg"))
        pb.writeObjects([xmlItem])
        XCTAssertEqual(
            WeChatClipboardWatcher.extractHTTPURL(from: pb),
            "https://www.xiaohongshu.com/user/profile/abc?xsec_token=1&source=share",
            "Must extract decoded <url> CDATA and ignore <cdnthumburl>/<thumburl>/<headimgurl>"
        )

        // 2) UTF-16LE custom flavor with empty `<url />` and populated `<weburl>`
        let webURLXML = "<msg><appmsg><url /><weburl>https://example.org/docs/design?v=2&amp;lang=zh</weburl></appmsg></msg>"
        let utf16Data = try XCTUnwrap(webURLXML.data(using: .utf16LittleEndian))
        pb.clearContents()
        let utf16Item = NSPasteboardItem()
        utf16Item.setData(utf16Data, forType: NSPasteboard.PasteboardType("com.tencent.xinWeChat.msg"))
        pb.writeObjects([utf16Item])
        XCTAssertEqual(
            WeChatClipboardWatcher.extractHTTPURL(from: pb),
            "https://example.org/docs/design?v=2&lang=zh"
        )

        // 3) Thumbnail-only custom flavor must NEVER return thumbnail CDN URLs
        let thumbOnlyXML = """
        <msg><appmsg>
          <cdnthumburl>https://sns-webpic-qc.xhscdn.com/thumb.jpg</cdnthumburl>
          <thumburl>https://mmbiz.qpic.cn/mmbiz_png/abc/0</thumburl>
          <iconurl>https://ci.xiaohongshu.com/icon.png</iconurl>
        </appmsg></msg>
        """
        pb.clearContents()
        let thumbItem = NSPasteboardItem()
        thumbItem.setData(Data(thumbOnlyXML.utf8), forType: NSPasteboard.PasteboardType("com.tencent.xinWeChat.msg"))
        pb.writeObjects([thumbItem])
        XCTAssertNil(WeChatClipboardWatcher.extractHTTPURL(from: pb))

        // 4) Binary plist custom pasteboard flavor prioritizing link keys and ignoring thumb/icon/cover keys
        let plistDict: [String: Any] = [
            "thumbUrl": "https://sns-webpic-qc.xhscdn.com/cover.webp",
            "iconHref": "https://ci.xiaohongshu.com/app.png",
            "avatar_url": "https://wx.qlogo.cn/mmhead/ver_1/abc/0",
            "meta": [
                "coverLink": "https://example.com/banner.jpg",
                "weburl": "https://example.com/articles/42?ref=card",
            ],
        ]
        let bplistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .binary, options: 0)
        pb.clearContents()
        let plistItem = NSPasteboardItem()
        plistItem.setData(bplistData, forType: NSPasteboard.PasteboardType("com.tencent.xinWeChat.card.plist"))
        pb.writeObjects([plistItem])
        XCTAssertEqual(
            WeChatClipboardWatcher.extractHTTPURL(from: pb),
            "https://example.com/articles/42?ref=card"
        )

        // 5) General non-thumbnail fallback in RTF flavor skips image/CDN thumbnails and picks real page URL
        let rtfPayload = #"{\rtf1\ansi preview https://sns-webpic-qc.xhscdn.com/pic.webp and https://cdn.example.net/img.png link https://example.org/read/99\par}"#
        pb.clearContents()
        let rtfItem = NSPasteboardItem()
        rtfItem.setData(Data(rtfPayload.utf8), forType: .rtf)
        pb.writeObjects([rtfItem])
        XCTAssertEqual(
            WeChatClipboardWatcher.extractHTTPURL(from: pb),
            "https://example.org/read/99"
        )

        // 6) Sensitive pasteboards still fail closed even when custom flavors carry valid appmsg XML
        pb.clearContents()
        let concealedItem = NSPasteboardItem()
        concealedItem.setData(Data(appMsgXML.utf8), forType: NSPasteboard.PasteboardType("com.tencent.xinWeChat.msg"))
        concealedItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.writeObjects([concealedItem])
        XCTAssertNil(WeChatClipboardWatcher.extractHTTPURL(from: pb))

        // 7) XML PropertyList without a real URL MUST return nil (NEVER leak `apple.com/DTDs/PropertyList-1.0.dtd`)
        let xmlPlistWithoutURL: [String: Any] = [
            "type": "sticker",
            "thumbUrl": "https://sns-webpic-qc.xhscdn.com/sticker.webp",
            "title": "无链接卡片",
        ]
        let xmlPlistData = try PropertyListSerialization.data(fromPropertyList: xmlPlistWithoutURL, format: .xml, options: 0)
        XCTAssertTrue(String(decoding: xmlPlistData, as: UTF8.self).contains("apple.com/DTDs/PropertyList-1.0.dtd"))
        pb.clearContents()
        let xmlPlistItem = NSPasteboardItem()
        xmlPlistItem.setData(xmlPlistData, forType: NSPasteboard.PasteboardType("com.tencent.xinWeChat.card.xmlplist"))
        pb.writeObjects([xmlPlistItem])
        XCTAssertNil(
            WeChatClipboardWatcher.extractHTTPURL(from: pb),
            "XML plist without a real content URL must never leak Apple DTD URL"
        )

        // 8) Plist with `cdnurl` / `mmbiz.qpic.cn` before `weburl` MUST skip thumbnail CDN and pick `weburl`
        let cdnBeforeWebURL: [String: Any] = [
            "cdnurl": "https://mmbiz.qpic.cn/mmbiz_jpg/thumb/0?wx_fmt=jpeg",
            "picUrl": "https://sns-webpic-qc.xhscdn.com/pic.webp",
            "media": [
                "url": "https://mmbiz.qpic.cn/mmbiz_png/nested/0",
            ],
            "weburl": "https://mp.weixin.qq.com/s/real-article-42",
        ]
        let cdnPlistData = try PropertyListSerialization.data(fromPropertyList: cdnBeforeWebURL, format: .binary, options: 0)
        pb.clearContents()
        let cdnPlistItem = NSPasteboardItem()
        cdnPlistItem.setData(cdnPlistData, forType: NSPasteboard.PasteboardType("com.tencent.xinWeChat.card.plist"))
        pb.writeObjects([cdnPlistItem])
        XCTAssertEqual(
            WeChatClipboardWatcher.extractHTTPURL(from: pb),
            "https://mp.weixin.qq.com/s/real-article-42"
        )

        // 9) Nested thumbnail CDN `<url>` before real `<weburl>` in XML picks `<weburl>`
        let xmlThumbURLBeforeWebURL = """
        <msg><appmsg>
          <url>https://mmbiz.qpic.cn/mmbiz_jpg/thumb/0</url>
          <weburl>https://example.org/real-post/7</weburl>
        </appmsg></msg>
        """
        pb.clearContents()
        let thumbBeforeWebItem = NSPasteboardItem()
        thumbBeforeWebItem.setData(Data(xmlThumbURLBeforeWebURL.utf8), forType: NSPasteboard.PasteboardType("com.tencent.xinWeChat.msg"))
        pb.writeObjects([thumbBeforeWebItem])
        XCTAssertEqual(
            WeChatClipboardWatcher.extractHTTPURL(from: pb),
            "https://example.org/real-post/7"
        )

        // 10) 50 KB adversarial repeated `<url>` ReDoS payload completes in linear time (< 50ms)
        let redosPayload = String(repeating: "<url>", count: 10_000) + "</url>"
        pb.clearContents()
        let redosItem = NSPasteboardItem()
        redosItem.setData(Data(redosPayload.utf8), forType: NSPasteboard.PasteboardType("com.tencent.xinWeChat.msg"))
        pb.writeObjects([redosItem])
        let start = CFAbsoluteTimeGetCurrent()
        let redosResult = WeChatClipboardWatcher.extractHTTPURL(from: pb)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        XCTAssertNil(redosResult)
        XCTAssertLessThan(elapsedMs, 50.0, "Linear appmsg tag scanner must complete 50 KB adversarial payload in < 50ms, took \(elapsedMs)ms")
    }

    @MainActor
    func testExtractImagePayloadTIFFToPNGAndLegacyNSFilenamesPboardType() throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("wfa.test.tiff.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        // 1) `public.tiff` only -> decoded via ImageIO and re-encoded as valid PNG (`ext == "png"`)
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 4,
            pixelsHigh: 4,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let tiffData = try XCTUnwrap(rep.representation(using: .tiff, properties: [:]))
        pb.clearContents()
        let tiffItem = NSPasteboardItem()
        tiffItem.setData(tiffData, forType: .tiff)
        pb.writeObjects([tiffItem])

        let extractedTIFF = try XCTUnwrap(WeChatClipboardWatcher.extractImagePayload(from: pb))
        XCTAssertEqual(extractedTIFF.ext, "png")
        XCTAssertTrue(extractedTIFF.data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        let imgSrc = try XCTUnwrap(CGImageSourceCreateWithData(extractedTIFF.data as CFData, nil))
        let decodedCG = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imgSrc, 0, nil))
        XCTAssertEqual(decodedCG.width, 4)
        XCTAssertEqual(decodedCG.height, 4)

        // 2) Legacy `NSFilenamesPboardType` regular file -> extracted; symlink -> rejected fail-closed
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-legacy-filenames-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let realPNG = tmpDir.appendingPathComponent("sample.png")
        try extractedTIFF.data.write(to: realPNG)
        let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

        pb.clearContents()
        XCTAssertTrue(pb.setPropertyList([realPNG.path], forType: filenamesType))
        let extractedFile = try XCTUnwrap(WeChatClipboardWatcher.extractImagePayload(from: pb))
        XCTAssertEqual(extractedFile.ext, "png")
        XCTAssertEqual(extractedFile.data, extractedTIFF.data)

        let symlinkPNG = tmpDir.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: symlinkPNG, withDestinationURL: realPNG)
        pb.clearContents()
        XCTAssertTrue(pb.setPropertyList([symlinkPNG.path], forType: filenamesType))
        XCTAssertNil(WeChatClipboardWatcher.extractImagePayload(from: pb), "Symlink in NSFilenamesPboardType must fail closed")
    }

    func testRichMediaMenuPolicyMatchesSimplifiedChineseKaobeiLabelsAndRejectsDestructive() {
        let pt = { (y: CGFloat) in CGPoint(x: 320, y: y) }

        let linkMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "拷贝 ⌘C", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "转发", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "拷贝链接", screenPoint: pt(160)),
            RichMediaMenuPolicy.MenuCandidate(label: "删除", screenPoint: pt(190)),
        ]
        XCTAssertEqual(
            RichMediaMenuPolicy.selectBestMenuItem(candidates: linkMenu, for: .linkCard)?.label,
            "拷贝链接"
        )

        let linkAddrMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "拷贝", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "拷贝链接地址", screenPoint: pt(130)),
        ]
        XCTAssertEqual(
            RichMediaMenuPolicy.selectBestMenuItem(candidates: linkAddrMenu, for: .linkCard)?.label,
            "拷贝链接地址"
        )

        let linkFallbackMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "收藏", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "拷贝 ⌘C", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "撤回", screenPoint: pt(160)),
        ]
        XCTAssertEqual(
            RichMediaMenuPolicy.selectBestMenuItem(candidates: linkFallbackMenu, for: .linkCard)?.label,
            "拷贝 ⌘C"
        )

        let imageMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "拷贝", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "拷贝图片", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "多选", screenPoint: pt(160)),
        ]
        XCTAssertEqual(
            RichMediaMenuPolicy.selectBestMenuItem(candidates: imageMenu, for: .image)?.label,
            "拷贝图片"
        )

        let imageFallbackMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "转发", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "拷贝", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "删除", screenPoint: pt(160)),
        ]
        XCTAssertEqual(
            RichMediaMenuPolicy.selectBestMenuItem(candidates: imageFallbackMenu, for: .image)?.label,
            "拷贝"
        )

        let destructiveOnly = [
            RichMediaMenuPolicy.MenuCandidate(label: "删除", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "撤回", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "转发", screenPoint: pt(160)),
            RichMediaMenuPolicy.MenuCandidate(label: "多选", screenPoint: pt(190)),
            RichMediaMenuPolicy.MenuCandidate(label: "收藏", screenPoint: pt(220)),
            RichMediaMenuPolicy.MenuCandidate(label: "另存为…", screenPoint: pt(250)),
            RichMediaMenuPolicy.MenuCandidate(label: "Delete", screenPoint: pt(280)),
        ]
        XCTAssertNil(RichMediaMenuPolicy.selectBestMenuItem(candidates: destructiveOnly, for: .linkCard))
        XCTAssertNil(RichMediaMenuPolicy.selectBestMenuItem(candidates: destructiveOnly, for: .image))
        XCTAssertNil(RichMediaMenuPolicy.selectBestMenuItem(candidates: linkMenu, for: .text))
    }

    func testAXHeaderTitleSanitizationAndDiscardedSessionCropCleanup() throws {
        // Pure-emoji contact & emoji group names are accepted; generic chrome is rejected.
        XCTAssertEqual(AmbientWeChatCollector.sanitizedAXHeaderTitle("🔥🎉"), "🔥🎉")
        XCTAssertEqual(AmbientWeChatCollector.sanitizedAXHeaderTitle("☀️ (6)"), "☀️ (6)")
        XCTAssertEqual(AmbientWeChatCollector.extractGroupMemberCount(from: "☀️ (6)"), 6)
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("微信"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("WeChat"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("当前微信会话"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("微信会话"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("聊天信息"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("全屏"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("缩放"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("进入全屏"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("Full Screen"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("窗口置顶"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("收藏详情"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("消息详情"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("资料设置"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("朋友权限"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("发现"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("新建群聊"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("选择联系人"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("..."))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("14:20"))
        XCTAssertNil(AmbientWeChatCollector.sanitizedAXHeaderTitle("(12)"))

        // Standard macOS window-control button subroles are ignored in AX header lookup.
        XCTAssertTrue(AmbientWeChatCollector.isIgnoredAXHeaderSubrole("AXCloseButton"))
        XCTAssertTrue(AmbientWeChatCollector.isIgnoredAXHeaderSubrole("AXMinimizeButton"))
        XCTAssertTrue(AmbientWeChatCollector.isIgnoredAXHeaderSubrole("AXZoomButton"))
        XCTAssertTrue(AmbientWeChatCollector.isIgnoredAXHeaderSubrole("AXFullScreenButton"))
        XCTAssertFalse(AmbientWeChatCollector.isIgnoredAXHeaderSubrole("AXStaticText"))
        XCTAssertFalse(AmbientWeChatCollector.isIgnoredAXHeaderSubrole(nil))

        // Discarded newly-created `img_` crops are removed while retained crops & `orig_` files survive.
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-crop-cleanup-\(UUID().uuidString)", isDirectory: true)
        let attachDir = tmpRoot.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let discardedCrop = attachDir.appendingPathComponent("img_111111111111.png")
        let retainedCrop = attachDir.appendingPathComponent("img_222222222222.png")
        let originalImg = attachDir.appendingPathComponent("orig_333333333333.png")
        try Data([0x01]).write(to: discardedCrop)
        try Data([0x02]).write(to: retainedCrop)
        try Data([0x03]).write(to: originalImg)

        let retainedMessages = [
            ChatMessage(sender: "对方", side: .peer, text: "[图片] @\(retainedCrop.path)"),
            ChatMessage(sender: "我", side: .selfUser, text: "[图片] @\(originalImg.path)"),
        ]
        AmbientWeChatCollector.cleanupDiscardedSessionCrops(
            createdPaths: [discardedCrop.path, retainedCrop.path, originalImg.path],
            retainedMessages: retainedMessages
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: discardedCrop.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: retainedCrop.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalImg.path))
    }

    @MainActor
    func testOpenWithMenuPolicyAndLinkReceiverZeroFlashDelivery() async throws {
        let pt = { (y: CGFloat) in CGPoint(x: 420, y: y) }

        // 1) WeChat 4.2.1 link-card context menu selects ONLY `打开方式 >`, rejecting `在微信中打开` / `删除` / etc.
        let wechat421CardMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "转发...", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "收藏", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "多选", screenPoint: pt(160)),
            RichMediaMenuPolicy.MenuCandidate(label: "提醒", screenPoint: pt(190)),
            RichMediaMenuPolicy.MenuCandidate(label: "引用", screenPoint: pt(220)),
            RichMediaMenuPolicy.MenuCandidate(label: "在微信中打开", screenPoint: pt(260)),
            RichMediaMenuPolicy.MenuCandidate(label: "打开方式 >", screenPoint: pt(290)),
            RichMediaMenuPolicy.MenuCandidate(label: "删除", screenPoint: pt(330)),
        ]
        XCTAssertNil(RichMediaMenuPolicy.selectBestMenuItem(candidates: wechat421CardMenu, for: .linkCard))
        XCTAssertEqual(RichMediaMenuPolicy.selectOpenWithTrigger(candidates: wechat421CardMenu)?.label, "打开方式 >")

        let enMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "Open in WeChat", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "Open With ›", screenPoint: pt(130)),
        ]
        XCTAssertEqual(RichMediaMenuPolicy.selectOpenWithTrigger(candidates: enMenu)?.label, "Open With ›")

        let noOpenWithMenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "在微信中打开", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "使用默认浏览器打开", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "转发...", screenPoint: pt(160)),
            RichMediaMenuPolicy.MenuCandidate(label: "删除", screenPoint: pt(190)),
        ]
        XCTAssertNil(RichMediaMenuPolicy.selectOpenWithTrigger(candidates: noOpenWithMenu))

        // 2) Submenu target matching selects ONLY `WeChat for Agent` (never Safari/Chrome/Arc/iTerm/WeChat)
        let submenu = [
            RichMediaMenuPolicy.MenuCandidate(label: "Safari", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "Google Chrome (默认)", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "Arc", screenPoint: pt(160)),
            RichMediaMenuPolicy.MenuCandidate(label: "WeChat for Agent (0.6.2)", screenPoint: pt(190)),
            RichMediaMenuPolicy.MenuCandidate(label: "iTerm.app", screenPoint: pt(220)),
        ]
        XCTAssertEqual(
            RichMediaMenuPolicy.selectOpenWithAppTarget(candidates: submenu)?.label,
            "WeChat for Agent (0.6.2)"
        )

        let browsersOnly = [
            RichMediaMenuPolicy.MenuCandidate(label: "Safari.app", screenPoint: pt(100)),
            RichMediaMenuPolicy.MenuCandidate(label: "WeChat", screenPoint: pt(130)),
            RichMediaMenuPolicy.MenuCandidate(label: "Google Chrome", screenPoint: pt(160)),
        ]
        XCTAssertNil(RichMediaMenuPolicy.selectOpenWithAppTarget(candidates: browsersOnly))

        // 3) RichMediaLinkReceiver: pre-armed buffered arrival (race-free) + async arrival + timeout + manual callback
        let receiver = RichMediaLinkReceiver()
        var manualReceived: [String] = []
        receiver.onManualLinkReceived = { manualReceived.append($0) }

        // 3a) Pre-armed buffered delivery before awaitArmedURL is called
        let t1 = receiver.armCaptureWindow()
        receiver.handleIncomingURLs([
            URL(string: "file:///etc/passwd")!,
            URL(string: "https://example.com/note/42?src=openwith")!,
        ])
        let got1 = await receiver.awaitArmedURL(token: t1, timeoutNanoseconds: 500_000_000)
        XCTAssertEqual(got1, "https://example.com/note/42?src=openwith")
        XCTAssertTrue(manualReceived.isEmpty, "Armed capture must not trigger manual toast/clipboard callback")

        // 3b) Async delivery while awaiting
        let t2 = receiver.armCaptureWindow()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 40_000_000)
            receiver.handleIncomingURLs([URL(string: "https://example.org/profile/abc")!])
        }
        let got2 = await receiver.awaitArmedURL(token: t2, timeoutNanoseconds: 500_000_000)
        XCTAssertEqual(got2, "https://example.org/profile/abc")

        // 3c) Timeout / cancellation cleanly returns nil and disarms
        let t3 = receiver.armCaptureWindow()
        let got3 = await receiver.awaitArmedURL(token: t3, timeoutNanoseconds: 80_000_000)
        XCTAssertNil(got3)

        // 3d) Unarmed delivery invokes manual callback (only for validated http/https URLs <= 8192 chars)
        receiver.handleIncomingURLs([URL(string: "javascript:alert(1)")!])
        let overlongURL = URL(string: "https://example.com/" + String(repeating: "a", count: 8200))!
        receiver.handleIncomingURLs([overlongURL])
        XCTAssertTrue(manualReceived.isEmpty)
        receiver.handleIncomingURLs([URL(string: "https://example.com/manual")!])
        XCTAssertEqual(manualReceived, ["https://example.com/manual"])

        // 3e) Normalization edge cases: `.app (0.6.2)` and empty target guard
        XCTAssertEqual(RichMediaMenuPolicy.normalizedAppTargetLabel("WeChat for Agent.app (0.6.2)"), "wechatforagent")
        XCTAssertNil(RichMediaMenuPolicy.selectOpenWithAppTarget(
            candidates: [RichMediaMenuPolicy.MenuCandidate(label: ">", screenPoint: pt(100))],
            targetNormalizedName: ""
        ))

        // 3f) Re-arming while a waiter is suspended cleanly resumes stale waiter with nil (no leak)
        let staleToken = receiver.armCaptureWindow()
        let staleTask = Task { @MainActor in
            await receiver.awaitArmedURL(token: staleToken, timeoutNanoseconds: 2_000_000_000)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        let freshToken = receiver.armCaptureWindow()
        let staleResult = await staleTask.value
        XCTAssertNil(staleResult)
        receiver.disarmCaptureWindow(token: freshToken)

        // 3g) Swift Task cancellation immediately cancels awaitArmedURL without hanging until timeout
        let cancelToken = receiver.armCaptureWindow()
        let cancelTask = Task { @MainActor in
            await receiver.awaitArmedURL(token: cancelToken, timeoutNanoseconds: 5_000_000_000)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        cancelTask.cancel()
        let cancelledResult = await cancelTask.value
        XCTAssertNil(cancelledResult)

        // 3h) Late openURL during active enrichment OR suppression grace window MUST NOT fire manual clipboard callback
        let manualCountBefore = manualReceived.count
        receiver.beginAutomatedEnrichment()
        receiver.handleIncomingURLs([URL(string: "https://example.com/late-during-enrichment")!])
        receiver.endAutomatedEnrichment()
        XCTAssertEqual(manualReceived.count, manualCountBefore)

        receiver.suppressManualDelivery(forNanoseconds: 3_000_000_000)
        receiver.handleIncomingURLs([URL(string: "https://example.com/late-after-timeout")!])
        XCTAssertEqual(manualReceived.count, manualCountBefore)
    }
}
