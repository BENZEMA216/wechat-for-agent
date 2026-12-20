import AppKit
import CoreFoundation
import Darwin
import Foundation
import XCTest
import zlib
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore
@testable import WeChatShareKit

final class MediaIOQARegressionTests: XCTestCase {
    private var workDir: URL!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    private let referenceDate: Date = {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 20
        comps.hour = 14
        comps.minute = 30
        comps.second = 0
        return Calendar.current.date(from: comps) ?? Date(timeIntervalSince1970: 1_797_748_200)
    }()

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-media-qa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    // MARK: - 1. Path B: Image Formats & Magic-Byte Validation

    @MainActor
    func testPathB_AllImageFormatsWebPPrecedenceAndPermissions() throws {
        let fm = FileManager.default
        let attachDir = workDir.appendingPathComponent("att-images", isDirectory: true)
        try fm.createDirectory(at: attachDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])

        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // 1. Real GIF
        pb.clearContents()
        pb.setData(Self.make1x1GIFData(), forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "媒体群", now: referenceDate))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "gif")

        // 2. WebP WITHOUT concurrent PNG
        let webp1 = Self.makeMinimalWebPData(tagByte: 0x01)
        pb.clearContents()
        pb.setData(webp1, forType: NSPasteboard.PasteboardType("org.webmproject.webp"))
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "媒体群", now: referenceDate.addingTimeInterval(2)))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "webp")

        // 3. WebP WITH concurrent PNG -> MUST prefer WebP over PNG
        let webp2 = Self.makeMinimalWebPData(tagByte: 0x02)
        pb.clearContents()
        let webpAndPngItem = NSPasteboardItem()
        webpAndPngItem.setData(webp2, forType: NSPasteboard.PasteboardType("org.webmproject.webp"))
        webpAndPngItem.setData(Self.make1x1PNGData(red: 1, green: 2, blue: 3), forType: .png)
        pb.writeObjects([webpAndPngItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "媒体群", now: referenceDate.addingTimeInterval(4)))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "webp")

        // 4. PNG
        pb.clearContents()
        pb.setData(Self.make1x1PNGData(red: 10, green: 20, blue: 30), forType: .png)
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "媒体群", now: referenceDate.addingTimeInterval(6)))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "png")

        // 5. JPEG
        pb.clearContents()
        pb.setData(Self.make2x2JPEGData(), forType: NSPasteboard.PasteboardType("public.jpeg"))
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "媒体群", now: referenceDate.addingTimeInterval(8)))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "jpg")

        // 6. HEIC (ftypheic AND ftypmif1)
        pb.clearContents()
        pb.setData(Self.makeHEICHeaderData(brand: "heic", uniqueByte: 0x11), forType: NSPasteboard.PasteboardType("public.heic"))
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "媒体群", now: referenceDate.addingTimeInterval(10)))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "heic")

        pb.clearContents()
        pb.setData(Self.makeHEICHeaderData(brand: "mif1", uniqueByte: 0x22), forType: NSPasteboard.PasteboardType("public.heic"))
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "媒体群", now: referenceDate.addingTimeInterval(12)))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "heic")

        // 7. TIFF -> converted to PNG
        pb.clearContents()
        pb.setData(Self.make2x2TIFFData(), forType: .tiff)
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "媒体群", now: referenceDate.addingTimeInterval(14)))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "png")

        XCTAssertEqual(watcher.basketAttachmentCount, 8)
        XCTAssertEqual(try posixPermissions(attachDir), 0o700, "pre-existing dir must be tightened to 0o700")
        for att in watcher.basket.allAttachments {
            XCTAssertEqual(try posixPermissions(att.fileURL), 0o600, "saved attachment must be 0o600: \(att.fileURL.lastPathComponent)")
        }
    }

    @MainActor
    func testPathB_CorruptedMislabeledAndTruncatedImageData() throws {
        let attachDir = workDir.appendingPathComponent("att-corrupt", isDirectory: true)
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // 1. Garbage bytes claiming public.png -> MUST be rejected
        pb.clearContents()
        pb.setData(Data("this is definitely not a png file".utf8), forType: .png)
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试群", now: referenceDate))
        XCTAssertEqual(watcher.basketAttachmentCount, 0)

        // 2. Garbage bytes claiming com.compuserve.gif + valid PNG on .png -> must fall through to valid PNG
        pb.clearContents()
        let mixedItem = NSPasteboardItem()
        mixedItem.setData(Data("garbage-gif-payload".utf8), forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
        mixedItem.setData(Self.make1x1PNGData(red: 99, green: 88, blue: 77), forType: .png)
        pb.writeObjects([mixedItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试群", now: referenceDate.addingTimeInterval(2)))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "png")

        // 3. Real PNG bytes mislabeled as com.compuserve.gif -> must sniff magic bytes and save as .png
        pb.clearContents()
        pb.setData(Self.make1x1PNGData(red: 11, green: 22, blue: 33), forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试群", now: referenceDate.addingTimeInterval(4)))
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "png")
    }

    @MainActor
    func testPathB_TruncatedImageMagicMustBeRejected() throws {
        let attachDir = workDir.appendingPathComponent("att-trunc", isDirectory: true)
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // Truncated 4-byte PNG header & bogus "GIF8XXXX" -> should NOT be accepted as valid images
        pb.clearContents()
        pb.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
        XCTAssertFalse(
            watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试群", now: referenceDate),
            "4-byte truncated PNG magic must not be accepted as a valid PNG"
        )
        XCTAssertEqual(watcher.basketAttachmentCount, 0)

        pb.clearContents()
        pb.setData(Data("GIF8XXXX".utf8), forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
        XCTAssertFalse(
            watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试群", now: referenceDate.addingTimeInterval(2)),
            "Invalid GIF version 'GIF8XXXX' (not GIF87a/GIF89a) must be rejected"
        )
        XCTAssertEqual(watcher.basketAttachmentCount, 0)
    }

    @MainActor
    func testPathB_OversizedImageRejected() throws {
        let attachDir = workDir.appendingPathComponent("att-oversized", isDirectory: true)
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // Oversized image (> 50 MiB cap) with valid PNG magic bytes -> MUST be rejected
        var hugePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        hugePNG.append(Data(count: 50 * 1024 * 1024 + 1024))
        pb.clearContents()
        pb.setData(hugePNG, forType: .png)
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试群", now: referenceDate))
        XCTAssertEqual(watcher.basketAttachmentCount, 0)
    }

    @MainActor
    func testPathB_DuplicateImageHashAcrossExtensionsNoOrphanOnDisk() throws {
        let fm = FileManager.default
        let attachDir = workDir.appendingPathComponent("att-dup-ext", isDirectory: true)
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // Duplicate image hash across different extensions:
        // First copied via .fileURL as mislabeled "mislabeled.jpg" (containing PNG bytes),
        // then copied via raw .png pasteboard (exact same bytes -> sniffed as .png).
        let pngBytes = Self.make1x1PNGData(red: 42, green: 142, blue: 242)
        let mislabeledJPG = workDir.appendingPathComponent("mislabeled.jpg")
        try pngBytes.write(to: mislabeledJPG)

        pb.clearContents()
        pb.writeObjects([mislabeledJPG as NSURL])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试群", now: referenceDate.addingTimeInterval(2)))
        XCTAssertEqual(watcher.basketAttachmentCount, 1)

        pb.clearContents()
        pb.setData(pngBytes, forType: .png)
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "测试群", now: referenceDate.addingTimeInterval(4)))
        XCTAssertEqual(watcher.basketAttachmentCount, 1)

        // Must NOT leave an orphaned duplicate file on disk under a second extension!
        let filesOnDisk = try fm.contentsOfDirectory(atPath: attachDir.path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(filesOnDisk.count, 1, "Duplicate image bytes across extensions leaked orphan file(s) on disk: \(filesOnDisk)")
    }

    // MARK: - 2. Path B: Web Link Cards, HTML & RTF Parsing

    @MainActor
    func testPathB_WebLinkCardsHTMLSecurityAndEntities() throws {
        let attachDir = workDir.appendingPathComponent("att-links", isDirectory: true)
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // 1. HTML comments, <head><link>, <script>, <style>, data-href, javascript:, file://, relative URL all ignored;
        //    single-quoted href + HTML entities (&amp;, &#38;, &#x2F;) decoded properly.
        pb.clearContents()
        let hostileHTML = """
        <html>
        <head>
          <link rel="stylesheet" href="https://head-bad.example.invalid/style.css">
          <script>var a = '<a href="https://script-bad.example.invalid/x">x</a>';</script>
          <style>/* <a href="https://style-bad.example.invalid/y">y</a> */</style>
        </head>
        <body>
          <!-- <a href="https://comment-bad.example.invalid/z">z</a> -->
          <div data-href="https://data-bad.example.invalid/d">
            <a href="javascript:alert(1)">js</a>
            <a href="file:///etc/passwd">file</a>
            <a href="/relative/path">rel</a>
            <a href='https://real.example.org/a&#x2F;b?x=1&amp;y=2&#38;z=3'>真实卡片标题</a>
          </div>
        </body>
        </html>
        """
        let item1 = NSPasteboardItem()
        item1.setString("真实卡片标题", forType: .string)
        item1.setString(hostileHTML, forType: .html)
        pb.writeObjects([item1])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "链接群", now: referenceDate))
        let msg1 = try XCTUnwrap(watcher.basket.allMessages.last)
        XCTAssertEqual(msg1.sharedURL, "https://real.example.org/a/b?x=1&y=2&z=3")
        XCTAssertFalse(msg1.text.contains("example.invalid"))
        XCTAssertFalse(msg1.text.contains("javascript:"))
        XCTAssertFalse(msg1.text.contains("file://"))

        // 2. HTML-only (no .string) with double-quoted href
        pb.clearContents()
        let htmlOnly = #"<div><a href="https://html-only.example.org/doc?k=1&amp;v=2">纯 HTML 链接卡</a></div>"#
        pb.setData(Data(htmlOnly.utf8), forType: .html)
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "链接群", now: referenceDate.addingTimeInterval(2)))
        let msg2 = try XCTUnwrap(watcher.basket.allMessages.last)
        XCTAssertTrue(msg2.text.contains("纯 HTML 链接卡"))
        XCTAssertEqual(msg2.sharedURL, "https://html-only.example.org/doc?k=1&v=2")

        // 3. Dangerous schemes only (javascript:, file://, https:// empty host, relative) -> no URL appended
        pb.clearContents()
        let badOnlyItem = NSPasteboardItem()
        badOnlyItem.setString("普通卡片无合法链接", forType: .string)
        badOnlyItem.setString("file:///etc/passwd", forType: .URL)
        badOnlyItem.setString(#"<a href="javascript:alert(1)">a</a><a href="file:///etc/passwd">b</a><a href="https://">c</a><a href="/rel">d</a>"#, forType: .html)
        pb.writeObjects([badOnlyItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "链接群", now: referenceDate.addingTimeInterval(4)))
        let msg3 = try XCTUnwrap(watcher.basket.allMessages.last)
        XCTAssertNil(msg3.sharedURL)
        XCTAssertEqual(msg3.text, "普通卡片无合法链接")
    }

    @MainActor
    func testPathB_WebLinkCardUnquotedHrefAndEmptyHostBeforeValidAnchor() throws {
        let attachDir = workDir.appendingPathComponent("att-links-edge", isDirectory: true)
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // 1. Unquoted href attribute: `<a href=https://unquoted.example.org/post>Title</a>`
        pb.clearContents()
        let unquotedItem = NSPasteboardItem()
        unquotedItem.setString("无引号链接卡片", forType: .string)
        unquotedItem.setString("<a href=https://unquoted.example.org/post>无引号链接卡片</a>", forType: .html)
        pb.writeObjects([unquotedItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "链接群", now: referenceDate))
        let msg1 = try XCTUnwrap(watcher.basket.allMessages.last)
        XCTAssertEqual(
            msg1.sharedURL,
            "https://unquoted.example.org/post",
            "Unquoted <a href=https://...> should be extracted"
        )

        // 2. Invalid first anchor that matches regex (`https://bad&#x0a;host`, fails validatedHTTPURLString after entity decode)
        //    followed by a valid second anchor -> must keep scanning instead of stopping at `firstMatch`
        pb.clearContents()
        let secondAnchorItem = NSPasteboardItem()
        secondAnchorItem.setString("第二个锚点才是有效链接", forType: .string)
        secondAnchorItem.setString(#"<a href="https://bad&#x0a;host">坏链接</a><a href="https://second.example.org/ok">有效</a>"#, forType: .html)
        pb.writeObjects([secondAnchorItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "链接群", now: referenceDate.addingTimeInterval(2)))
        let msg2 = try XCTUnwrap(watcher.basket.allMessages.last)
        XCTAssertEqual(
            msg2.sharedURL,
            "https://second.example.org/ok",
            "Malformed first anchor matching regex must not abort scanning subsequent valid anchors (firstMatch vs matches)"
        )
    }

    @MainActor
    func testPathB_URLOnlyAndRTFWithCompanionURL() throws {
        let attachDir = workDir.appendingPathComponent("att-url-rtf", isDirectory: true)
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // 1. public.url ONLY (no .string, no .html)
        pb.clearContents()
        pb.setString("https://url-only.example.org/spec", forType: .URL)
        let capturedURLOnly = watcher.pollPasteboardIfChanged(inferredWindowTitle: "链接群", now: referenceDate)
        XCTAssertTrue(capturedURLOnly, "Pasteboard containing only public.url should still be captured")
        XCTAssertEqual(watcher.basket.allMessages.last?.sharedURL, "https://url-only.example.org/spec")

        // 2. RTF-only text (explicit empty .string so AppKit does not synthesize .string) + companion public.url
        pb.clearContents()
        let rtfItem = NSPasteboardItem()
        rtfItem.setString("", forType: .string)
        rtfItem.setData(Data(#"{\rtf1\ansi\pard \u26550?\u26500?\u35774?\u35745?\u25991?\u26723?}"#.utf8), forType: .rtf)
        rtfItem.setString("https://rtf-link.example.org/design", forType: .URL)
        pb.writeObjects([rtfItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "链接群", now: referenceDate.addingTimeInterval(2)))
        let rtfMsg = try XCTUnwrap(watcher.basket.allMessages.last)
        XCTAssertTrue(rtfMsg.text.contains("架构设计文档"))
        XCTAssertEqual(
            rtfMsg.sharedURL,
            "https://rtf-link.example.org/design",
            "RTF fallback path must also preserve companion public.url"
        )

        // 3. Pure-Swift RTF edge cases: UTF-16 surrogate-pair emoji (🚀 = U+1F680 -> -10179, -8576), malformed negative \u, invalid hex \'zz
    }

    func testPathB_PureSwiftRTFEdgeCasesSurrogateEmojiAndMalformedEscapes() {
        let edgeRTF = #"{\rtf1\ansi\pard \u20320?\u22909? \u-10179?\u-8576? \u-70000? \'zz OK}"#
        let extractedEdgeRTF = CaptureBasket.extractPlainText(fromRTF: edgeRTF)
        XCTAssertTrue(extractedEdgeRTF.contains("你好"))
        XCTAssertTrue(extractedEdgeRTF.contains("🚀"))
        XCTAssertTrue(extractedEdgeRTF.contains("OK"))
    }

    func testPathB_WeChatMultiSelectInlineMediaTokensAndNative4xPaste() throws {
        // 1. Multi-select text with inline media tags
        let multiSelect = """
        群聊「媒体讨论群」的聊天记录
        ———— 2026-12-20 ————
        Alice 14:01
        看下这张截图 [图片] 报错在第三行

        Bob 14:02
        [动画表情]

        Bob 14:03
        [链接] 架构设计 RFC https://example.org/rfc

        Alice 14:04
        [文件] Q4评审.pdf

        Bob 14:05
        [语音]

        Alice 14:06
        [视频]

        Bob 14:07
        刚才发了 [语音] 和 [视频] 记得听一下
        """
        let basket = CaptureBasket()
        let entry = try XCTUnwrap(basket.ingestPlainText(multiSelect, fallbackChatTitle: nil, now: referenceDate))
        XCTAssertEqual(entry.inferredTitle, "媒体讨论群")
        // Inline tokens preserved; standalone [动画表情]/[语音]/[视频] filtered as noise
        XCTAssertTrue(entry.messages.contains { $0.text.contains("看下这张截图 [图片] 报错在第三行") })
        XCTAssertTrue(entry.messages.contains { $0.text.contains("[链接] 架构设计 RFC") && $0.sharedURL == "https://example.org/rfc" })
        XCTAssertTrue(entry.messages.contains { $0.text == "[文件] Q4评审.pdf" })
        XCTAssertTrue(entry.messages.contains { $0.text.contains("刚才发了 [语音] 和 [视频] 记得听一下") })
        XCTAssertFalse(entry.messages.contains { $0.text == "[动画表情]" })
    }

    func testPathB_Native4xTranscriptPastedIntoClipboardAndFileParser() throws {
        // macOS WeChat 4.x native `·Sender\n2026年12月20日 14:00\nbody` pasted via clipboard
        let native4x = """
        ·Alice
        2026年12月20日 14:10
        第一条原生 4.x 消息
        ·Bob
        2026年12月20日 14:11
        第二条回复消息
        """
        let parser = ClipboardAndFileParser()
        XCTAssertTrue(
            parser.looksLikeWeChatThread(native4x),
            "ClipboardAndFileParser should recognize macOS WeChat 4.x native `·Sender\\nYYYY年M月D日 HH:mm` transcript format"
        )
        let parsedNative = try parser.parsePastedText(native4x)
        XCTAssertEqual(parsedNative.messages.count, 2)
        XCTAssertEqual(parsedNative.messages.map(\.sender), ["Alice", "Bob"])
        XCTAssertEqual(parsedNative.messages.first?.text, "第一条原生 4.x 消息")
    }

    // MARK: - 3. Path B: File Attachments (.fileURL)

    @MainActor
    func testPathB_FileAttachmentsRegularDirsMissingMultiFileAndSpecialNames() throws {
        let fm = FileManager.default
        let attachDir = workDir.appendingPathComponent("att-files", isDirectory: true)
        let srcDir = workDir.appendingPathComponent("src-files", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // 1. Directory -> ignored
        let subDir = srcDir.appendingPathComponent("folder with spaces", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        pb.clearContents()
        pb.writeObjects([subDir as NSURL])
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "文件群", now: referenceDate))
        XCTAssertEqual(watcher.basketAttachmentCount, 0)

        // 2. Missing file -> ignored
        let missingURL = srcDir.appendingPathComponent("does_not_exist.pdf")
        pb.clearContents()
        pb.writeObjects([missingURL as NSURL])
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "文件群", now: referenceDate.addingTimeInterval(2)))
        XCTAssertEqual(watcher.basketAttachmentCount, 0)

        // 3. Multi-file copy: PDF with spaces + Unicode PNG + Swift code file + dot-dot filename
        let pdfFile = srcDir.appendingPathComponent("产品 方案 2026.pdf")
        let unicodePNG = srcDir.appendingPathComponent("设计稿🚀中文.png")
        let codeFile = srcDir.appendingPathComponent("Parser..Check.swift")
        try Data("%PDF-1.4\nhello".utf8).write(to: pdfFile)
        try Self.make1x1PNGData(red: 5, green: 6, blue: 7).write(to: unicodePNG)
        try Data("print(\"ok\")\n".utf8).write(to: codeFile)

        pb.clearContents()
        pb.writeObjects([pdfFile as NSURL, unicodePNG as NSURL, codeFile as NSURL])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "文件群", now: referenceDate.addingTimeInterval(4)))
        XCTAssertEqual(watcher.basketAttachmentCount, 3, "All 3 files in a multi-file copy must be captured")

        let atts = watcher.basket.allAttachments
        XCTAssertEqual(atts.filter(\.isImage).count, 1)
        XCTAssertEqual(atts.filter { !$0.isImage }.count, 2)
        for att in atts {
            XCTAssertTrue(att.fileURL.path.hasPrefix(attachDir.path + "/"), "Copied file must stay inside attachmentsDir")
            XCTAssertFalse(att.fileURL.lastPathComponent.contains(" "), "Saved filename must be whitespace-free for Codex @path")
            XCTAssertEqual(try posixPermissions(att.fileURL), 0o600)
        }
    }

    @MainActor
    func testPathB_FileAttachmentSymlinkPointingOutsideMustBeRejected() throws {
        let fm = FileManager.default
        let attachDir = workDir.appendingPathComponent("att-symlink", isDirectory: true)
        let outsideDir = workDir.appendingPathComponent("outside-secret", isDirectory: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let secretFile = outsideDir.appendingPathComponent("private_key.pem")
        try Data("SYNTHETIC_SECRET_KEY_MATERIAL".utf8).write(to: secretFile)

        let symlinkURL = workDir.appendingPathComponent("innocent_report.pdf")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: secretFile)

        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        pb.clearContents()
        pb.writeObjects([symlinkURL as NSURL])
        let mutated = watcher.pollPasteboardIfChanged(inferredWindowTitle: "文件群", now: referenceDate)
        XCTAssertFalse(mutated, "Symlink .fileURL pointing to external file must be rejected fail-closed (lstat/O_NOFOLLOW)")
        XCTAssertEqual(watcher.basketAttachmentCount, 0)
    }

    @MainActor
    func testPathB_ZeroByteFileWithSpacesMustNotLeakRawWhitespacePath() throws {
        let attachDir = workDir.appendingPathComponent("att-zero", isDirectory: true)
        let emptyFile = workDir.appendingPathComponent("empty report 2026.pdf")
        try Data().write(to: emptyFile)

        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        pb.clearContents()
        pb.writeObjects([emptyFile as NSURL])
        _ = watcher.pollPasteboardIfChanged(inferredWindowTitle: "文件群", now: referenceDate)

        for att in watcher.basket.allAttachments {
            XCTAssertFalse(
                att.fileURL.lastPathComponent.contains(" "),
                "Zero-byte file fell back to raw source path with spaces: \(att.fileURL.path)"
            )
        }
    }

    // MARK: - 4. Path B: Privacy & Loop Safety

    @MainActor
    func testPathB_PasswordManagerAndSensitivePasteboardMarkers() throws {
        let attachDir = workDir.appendingPathComponent("att-privacy", isDirectory: true)
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        let standardTypes = [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType",
            "app.rawmemory.vault.blind-copy",
        ]
        for t in standardTypes {
            pb.clearContents()
            let item = NSPasteboardItem()
            item.setString("secret-\(t)", forType: .string)
            item.setData(Data(), forType: NSPasteboard.PasteboardType(t))
            pb.writeObjects([item])
            XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "研发群", now: referenceDate), "Must block \(t)")
        }
        XCTAssertEqual(watcher.basketMessageCount, 0)
    }

    @MainActor
    func testPathB_LegacyPasswordManagerPasteboardMarkersBlocked() {
        // Additional well-known macOS password-manager / transient pasteboard markers
        let extraPasswordManagerTypes = [
            "com.agilebits.onepassword",
            "de.petermaurer.TransientPasteboardType",
        ]
        for t in extraPasswordManagerTypes {
            XCTAssertTrue(
                WeChatClipboardWatcher.containsSensitiveType([t]),
                "Password-manager marker \(t) should be blocked by sensitivePasteboardTypes"
            )
        }
    }

    @MainActor
    func testPathB_NonWeChatIgnoredAndExplicitCaptureAllowed() throws {
        let attachDir = workDir.appendingPathComponent("att-focus", isDirectory: true)
        let pb = makeIsolatedPasteboard()
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // Simulate non-WeChat app active (e.g. Safari)
        watcher.handleSystemResume(frontmostBundleID: "com.apple.Safari")
        XCTAssertFalse(watcher.isWeChatFrontmost)
        pb.clearContents()
        pb.setString("在 Safari 里复制的隐私笔记", forType: .string)

        // Switching to WeChat snapshots changeCount so Safari's clipboard is NOT captured
        watcher.handleSystemResume(frontmostBundleID: CaptureBoundary.chatBundleID)
        XCTAssertTrue(watcher.isWeChatFrontmost)
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "研发群", now: referenceDate))
        XCTAssertEqual(watcher.basketMessageCount, 0)

        // Explicit capture directly into CaptureBasket still works
        XCTAssertNotNil(watcher.basket.ingestPlainText("主动显式采集的消息", fallbackChatTitle: "研发群", now: referenceDate))
        XCTAssertEqual(watcher.basket.totalMessageCount, 1)
    }

    // MARK: - 5. Path A: Archive Stem, Speaker Detection, English & Mixed Media

    func testPathA_ArchiveStemsDMGroupUnnamedAndStagingPrefix() throws {
        let attRoot = workDir.appendingPathComponent("att-stems", isDirectory: true)
        let dmTranscript = Data("·张三\n2026年12月20日 10:00\n你好\n·李四\n2026年12月20日 10:01\n在的\n".utf8)
        let zipBytes = TestZipBuilder.build([.init(name: "聊天记录.txt", data: dmTranscript, method: 8)])

        // 1. 1-on-1 DM
        let dmZip = workDir.appendingPathComponent("001-张三和李四的聊天记录.zip")
        try zipBytes.write(to: dmZip)
        let dm = try WeChatNativeForwardParser().parseSharedFiles([dmZip], batchID: "dm1", attachmentsRoot: attRoot, selfNames: ["李四"])
        XCTAssertEqual(dm.title, "张三")
        XCTAssertFalse(dm.isGroup)

        // 2. 2-speaker named group with duplicate suffix `(1)` and staging prefix `001-`
        let grpZip = workDir.appendingPathComponent("001-群聊「核心」的聊天记录 (1).zip")
        try zipBytes.write(to: grpZip)
        let grp = try WeChatNativeForwardParser().parseSharedFiles([grpZip], batchID: "grp1", attachmentsRoot: attRoot, selfNames: ["李四"])
        XCTAssertEqual(grp.title, "核心")
        XCTAssertTrue(grp.isGroup, "2-speaker slice of named group must still be classified isGroup=true")

        // 3. Unnamed group with `(2)` suffix
        let unnamedZip = workDir.appendingPathComponent("002-群聊的聊天记录 (2).zip")
        try zipBytes.write(to: unnamedZip)
        let unnamed = try WeChatNativeForwardParser().parseSharedFiles([unnamedZip], batchID: "grp2", attachmentsRoot: attRoot, selfNames: ["李四"])
        XCTAssertTrue(unnamed.isGroup, "Unnamed group stem 群聊的聊天记录 (2) must be classified isGroup=true")
    }

    func testPathA_QuotedNicknameDMStripsQuotesForSelfNameResolution() throws {
        let attRoot = workDir.appendingPathComponent("att-quoted-dm", isDirectory: true)
        let dmTranscript = Data("·张三\n2026年12月20日 10:00\n你好\n·李四\n2026年12月20日 10:01\n收到\n".utf8)
        let zipBytes = TestZipBuilder.build([.init(name: "聊天记录.txt", data: dmTranscript, method: 8)])

        let quotedDMZip = workDir.appendingPathComponent("001-「张三」和「李四」的聊天记录.zip")
        try zipBytes.write(to: quotedDMZip)
        let parsed = try WeChatNativeForwardParser().parseSharedFiles(
            [quotedDMZip],
            batchID: "qdm1",
            attachmentsRoot: attRoot,
            selfNames: ["李四"]
        )
        XCTAssertFalse(parsed.isGroup)
        XCTAssertEqual(
            parsed.title,
            "张三",
            "Quoted-nickname DM stem 「张三」和「李四」的聊天记录 must strip quotes before matching selfNames"
        )
    }

    func testPathA_ExplicitArchiveStemNotOverriddenByGenericOrStaleWindowTitleHint() throws {
        let attRoot = workDir.appendingPathComponent("att-hint", isDirectory: true)
        let transcript = Data("·Alice\n2026年12月20日 10:00\n发布准备\n·Bob\n2026年12月20日 10:01\nOK\n".utf8)
        let zipURL = workDir.appendingPathComponent("001-群聊「后端架构群」的聊天记录.zip")
        try TestZipBuilder.build([.init(name: "聊天记录.txt", data: transcript, method: 8)]).write(to: zipURL)

        // Generic titleHint (e.g. "聊天记录") MUST NOT override explicit ZIP name
        let withGenericHint = try WeChatNativeForwardParser().parseSharedFiles(
            [zipURL],
            batchID: "hint-generic",
            attachmentsRoot: attRoot,
            titleHint: "聊天记录"
        )
        XCTAssertEqual(
            withGenericHint.title,
            "后端架构群",
            "Generic titleHint '聊天记录' must not override explicit archive stem '后端架构群'"
        )

        // Stale window titleHint from another chat MUST NOT override explicit archive stem
        let withStaleWindowHint = try WeChatNativeForwardParser().parseSharedFiles(
            [zipURL],
            batchID: "hint-stale",
            attachmentsRoot: attRoot,
            titleHint: "上一个打开的私聊"
        )
        XCTAssertEqual(
            withStaleWindowHint.title,
            "后端架构群",
            "Fallback window titleHint must not override an explicit non-generic archive filename"
        )
    }

    func testPathA_EnglishWeChatExportStemsAndTranscript() throws {
        let attRoot = workDir.appendingPathComponent("att-en", isDirectory: true)
        let enTranscript = Data("·Alice\n2026-12-20 14:20\nShip v0.5.3 today?\n·Bob\n2026-12-20 14:21\nYes, all checks green.\n".utf8)

        let enDMZip = workDir.appendingPathComponent("001-Chat History with Alice (1).zip")
        try TestZipBuilder.build([.init(name: "Chat History.txt", data: enTranscript, method: 8)]).write(to: enDMZip)
        let dm = try WeChatNativeForwardParser().parseSharedFiles(
            [enDMZip],
            batchID: "en-dm",
            attachmentsRoot: attRoot,
            selfNames: ["Bob"]
        )
        XCTAssertEqual(dm.title, "Alice", "English DM stem 'Chat History with Alice (1)' should resolve to 'Alice'")
        XCTAssertTrue(dm.isNativeWeChatFormat, "English WeChat native transcript (`·Sender\\nYYYY-MM-DD HH:mm`) should be recognized as native format")
        XCTAssertEqual(dm.messages.count, 2, "English WeChat transcript (`·Sender\\nYYYY-MM-DD HH:mm`) should parse into 2 messages")
        XCTAssertEqual(dm.messages.map(\.sender), ["Alice", "Bob"], "Senders must not be corrupted into '2026-12-20'")
        XCTAssertEqual(dm.messages.first?.text, "Ship v0.5.3 today?", "Next speaker line '·Bob' must not bleed into previous message body")

        let enGroupZip = workDir.appendingPathComponent("001-Group Chat \"Core Team\".zip")
        try TestZipBuilder.build([.init(name: "Chat History.txt", data: enTranscript, method: 8)]).write(to: enGroupZip)
        let grp = try WeChatNativeForwardParser().parseSharedFiles(
            [enGroupZip],
            batchID: "en-grp",
            attachmentsRoot: attRoot,
            selfNames: ["Bob"]
        )
        XCTAssertTrue(grp.isGroup, "English group stem 'Group Chat ...' should be classified isGroup=true")
        XCTAssertEqual(grp.title, "Core Team")
    }

    func testPathA_MixedAttachmentsAudioVideoPDFNestedForwardAndLinks() throws {
        let attRoot = workDir.appendingPathComponent("att-mixed", isDirectory: true)
        let transcript = """
        ·Alice
        2026年12月20日 15:00
        语音转文字：voice_01.silk 和视频 demo.mp4
        ·Bob
        2026年12月20日 15:01
        「Alice：语音转文字」
        - - - - - - - - - - - -
        收到，附上 spec.pdf 和链接 https://example.org/spec
        ·Carol
        2026年12月20日 15:02
        还有子转发记录 nested_forward.zip 以及表情 ok.gif 和原图 shot.webp
        """
        let innerZip = TestZipBuilder.build([.init(name: "聊天记录.txt", data: Data("·Inner\n2026年12月19日 09:00\n内部转发".utf8), method: 0)])
        let outerZip = TestZipBuilder.build([
            .init(name: "聊天记录.txt", data: Data(transcript.utf8), method: 8),
            .init(name: "audio/voice_01.silk", data: Data([0x02, 0x23, 0x21, 0x53, 0x49, 0x4C, 0x4B]), method: 0),
            .init(name: "video/demo.mp4", data: Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32]), method: 0),
            .init(name: "files/spec.pdf", data: Data("%PDF-1.4\nbody".utf8), method: 8),
            .init(name: "nested/nested_forward.zip", data: innerZip, method: 0),
            .init(name: "stickers/ok.gif", data: Self.make1x1GIFData(), method: 0),
            .init(name: "images/shot.webp", data: Self.makeMinimalWebPData(tagByte: 0x09), method: 0),
        ])
        let zipURL = workDir.appendingPathComponent("001-群聊「全类型媒体群」的聊天记录.zip")
        try outerZip.write(to: zipURL)

        let parsed = try WeChatNativeForwardParser().parseSharedFiles([zipURL], batchID: "mixed-01", attachmentsRoot: attRoot)
        XCTAssertEqual(parsed.title, "全类型媒体群")
        XCTAssertTrue(parsed.isGroup)
        XCTAssertEqual(parsed.messages.count, 3)
        XCTAssertEqual(parsed.messages[1].sharedURL, "https://example.org/spec")
        XCTAssertEqual(parsed.attachments.count, 6)

        let byName = Dictionary(uniqueKeysWithValues: parsed.attachments.map { ($0.displayName, $0) })
        XCTAssertEqual(byName["ok.gif"]?.isImage, true)
        XCTAssertEqual(byName["shot.webp"]?.isImage, true)
        XCTAssertEqual(byName["voice_01.silk"]?.isImage, false)
        XCTAssertEqual(byName["demo.mp4"]?.isImage, false)
        XCTAssertEqual(byName["spec.pdf"]?.isImage, false)
        XCTAssertEqual(byName["nested_forward.zip"]?.isImage, false)
        for att in parsed.attachments {
            XCTAssertEqual(try posixPermissions(att.fileURL), 0o600)
        }
    }

    // MARK: - 6. Path A: Hostile & Malformed ZIPs + Encodings

    func testPathA_HostileAndMalformedZipsRejectedFailClosed() throws {
        let attRoot = workDir.appendingPathComponent("att-hostile", isDirectory: true)
        let okTxt = TestZipBuilder.Entry(name: "聊天记录.txt", data: Data("·Alice\n2026年12月20日 10:00\nhi\n".utf8), method: 8)

        let unsafeCases: [(String, [TestZipBuilder.Entry])] = [
            ("nested-slip", [okTxt, .init(name: "sub/../../../evil.txt", data: Data("x".utf8), method: 0)]),
            ("tilde-abs", [okTxt, .init(name: "~/evil.txt", data: Data("x".utf8), method: 0)]),
            ("drive-abs", [okTxt, .init(name: "C:/evil.txt", data: Data("x".utf8), method: 0)]),
            ("fifo-entry", [okTxt, .init(name: "pipe", data: Data(), method: 0, externalAttr: UInt32(0o010644) << 16)]),
            ("case-dup", [okTxt, .init(name: "Photo.PNG", data: Data("1".utf8), method: 0),
                          .init(name: "photo.png", data: Data("2".utf8), method: 0)]),
            ("nul-name", [okTxt, .init(name: "good\0evil.png", data: Data("1".utf8), method: 0)]),
            ("ctrl-name", [okTxt, .init(name: "line\nbreak.png", data: Data("1".utf8), method: 0)]),
        ]
        for (label, entries) in unsafeCases {
            let url = workDir.appendingPathComponent("\(label).zip")
            try TestZipBuilder.build(entries).write(to: url)
            XCTAssertThrowsError(
                try WeChatNativeForwardParser().parseSharedFiles([url], batchID: label, attachmentsRoot: attRoot),
                label
            ) { err in
                guard case NativeForwardError.unsafeArchive = err else {
                    return XCTFail("\(label): expected unsafeArchive, got \(err)")
                }
            }
        }

        // Empty ZIP (0 entries) -> noContent
        let emptyZip = workDir.appendingPathComponent("empty.zip")
        try TestZipBuilder.build([]).write(to: emptyZip)
        XCTAssertThrowsError(
            try WeChatNativeForwardParser().parseSharedFiles([emptyZip], batchID: "empty", attachmentsRoot: attRoot)
        ) { XCTAssertEqual($0 as? NativeForwardError, .noContent) }

        // Junk-only ZIP (__MACOSX + .DS_Store) -> noContent
        let junkZip = workDir.appendingPathComponent("junk.zip")
        try TestZipBuilder.build([
            .init(name: "__MACOSX/._a.png", data: Data([1, 2]), method: 0),
            .init(name: ".DS_Store", data: Data([3, 4]), method: 0),
        ]).write(to: junkZip)
        XCTAssertThrowsError(
            try WeChatNativeForwardParser().parseSharedFiles([junkZip], batchID: "junk", attachmentsRoot: attRoot)
        ) { XCTAssertEqual($0 as? NativeForwardError, .noContent) }

        // ZIP without 聊天记录.txt (images-only) -> succeeds with 0 messages and 1 attachment
        let imgOnlyZip = workDir.appendingPathComponent("imgonly.zip")
        try TestZipBuilder.build([.init(name: "shot.png", data: Self.make1x1PNGData(), method: 0)]).write(to: imgOnlyZip)
        let imgOnly = try WeChatNativeForwardParser().parseSharedFiles([imgOnlyZip], batchID: "imgonly", attachmentsRoot: attRoot)
        XCTAssertTrue(imgOnly.messages.isEmpty)
        XCTAssertEqual(imgOnly.attachments.count, 1)

        // Garbage / truncated non-ZIP -> corruptArchive
        let garbageZip = workDir.appendingPathComponent("garbage.zip")
        try Data("not a zip".utf8).write(to: garbageZip)
        XCTAssertThrowsError(
            try WeChatNativeForwardParser().parseSharedFiles([garbageZip], batchID: "garbage", attachmentsRoot: attRoot)
        ) { err in
            guard case NativeForwardError.corruptArchive = err else {
                return XCTFail("expected corruptArchive, got \(err)")
            }
        }
    }

    func testPathA_DecompressionBombSpoofedSizeAndOver512MiBHeaderCap() throws {
        let attRoot = workDir.appendingPathComponent("att-bomb", isDirectory: true)

        // 1. Spoofed decompression bomb: CD claims 16 bytes uncompressed, actual deflate inflates to 2 MiB of zeros.
        //    SafeZipReader must abort on the very first 64 KiB chunk with corruptArchive.
        let twoMiB = Data(count: 2 * 1024 * 1024)
        let deflatedTwoMiB = TestZipBuilder.deflateRaw(twoMiB)
        let spoofedZip = Self.buildZipWithRawEntry(
            name: "bomb.bin",
            compressedPayload: deflatedTwoMiB,
            declaredUncompressedSize: 16,
            crc32Value: TestZipBuilder.crc32Of(twoMiB),
            method: 8
        )
        let spoofedURL = workDir.appendingPathComponent("spoofed-bomb.zip")
        try spoofedZip.write(to: spoofedURL)
        XCTAssertThrowsError(
            try WeChatNativeForwardParser().parseSharedFiles([spoofedURL], batchID: "bomb1", attachmentsRoot: attRoot)
        ) { err in
            guard case NativeForwardError.corruptArchive = err else {
                return XCTFail("Expected corruptArchive for spoofed decompression bomb, got \(err)")
            }
        }

        // 2. Declared uncompressed total > 512 MiB cap (single entry claiming 513 MiB) -> rejected in CD parse without allocating!
        let overCapZip = Self.buildZipWithRawEntry(
            name: "huge.bin",
            compressedPayload: Data([0x03, 0x00]),
            declaredUncompressedSize: UInt32(513 * 1024 * 1024),
            crc32Value: 0,
            method: 8
        )
        let overCapURL = workDir.appendingPathComponent("over-512m.zip")
        try overCapZip.write(to: overCapURL)
        XCTAssertThrowsError(
            try WeChatNativeForwardParser().parseSharedFiles([overCapURL], batchID: "bomb2", attachmentsRoot: attRoot)
        ) { err in
            guard case NativeForwardError.unsafeArchive = err else {
                return XCTFail("Expected unsafeArchive for >512 MiB cap, got \(err)")
            }
        }
    }

    func testPathA_TranscriptEncodingsGB18030UTF16AndClipboardFileParserNativeZip() throws {
        let attRoot = workDir.appendingPathComponent("att-enc", isDirectory: true)
        let transcriptText = "·张三\r\n2026年12月20日 11:00\r\n中文 GB18030 与 CRLF 测试\r\n·李四\r\n2026年12月20日 11:01\r\n收到确认\r\n"

        // 1. GB18030 + CRLF transcript inside ZIP
        let gbEncoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        let gbData = try XCTUnwrap(transcriptText.data(using: gbEncoding))
        let gbZip = workDir.appendingPathComponent("GB测试群.zip")
        try TestZipBuilder.build([.init(name: "聊天记录.txt", data: gbData, method: 8)]).write(to: gbZip)
        let parsedGB = try WeChatNativeForwardParser().parseSharedFiles([gbZip], batchID: "gb1", attachmentsRoot: attRoot)
        XCTAssertTrue(parsedGB.isNativeWeChatFormat)
        XCTAssertEqual(parsedGB.messages.count, 2)
        XCTAssertEqual(parsedGB.messages[0].text, "中文 GB18030 与 CRLF 测试")

        // 2. UTF-16LE with BOM transcript inside ZIP
        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append(try XCTUnwrap(transcriptText.data(using: .utf16LittleEndian)))
        let utf16Zip = workDir.appendingPathComponent("UTF16测试群.zip")
        try TestZipBuilder.build([.init(name: "聊天记录.txt", data: utf16Data, method: 8)]).write(to: utf16Zip)
        let parsedUTF16 = try WeChatNativeForwardParser().parseSharedFiles([utf16Zip], batchID: "utf16", attachmentsRoot: attRoot)
        XCTAssertTrue(parsedUTF16.isNativeWeChatFormat)
        XCTAssertEqual(parsedUTF16.messages.count, 2)
    }

    func testPathA_ClipboardAndFileParserZipSupportsChineseFilenamesAndNativeTranscript() throws {
        let transcriptText = "·张三\r\n2026年12月20日 11:00\r\n中文 GB18030 与 CRLF 测试\r\n·李四\r\n2026年12月20日 11:01\r\n收到确认\r\n"

        // 1. Importing a ZIP containing a Chinese-named WeFlow JSON via ClipboardAndFileParser (menu bar "导入文件")
        let weflowJSON = """
        {"session":{"displayName":"产品讨论","type":"group"},"messages":[{"senderName":"Alice","isSender":0,"createTime":1797748200,"content":"ZIP 中文文件名导入测试"}]}
        """
        let cnJsonZip = workDir.appendingPathComponent("中文导出.zip")
        try TestZipBuilder.build([.init(name: "产品讨论.json", data: Data(weflowJSON.utf8), method: 8)]).write(to: cnJsonZip)
        let importedJSONDrafts = try ClipboardAndFileParser().parseFile(at: cnJsonZip)
        XCTAssertEqual(importedJSONDrafts.first?.messages.count, 1, "ClipboardAndFileParser.parseZipArchive must not corrupt UTF-8 Chinese filenames via unzip -Z1")

        // 2. Importing a native WeChat forward ZIP via ClipboardAndFileParser (menu bar "导入文件")
        let utf8Zip = workDir.appendingPathComponent("原生转发导入测试.zip")
        try TestZipBuilder.build([.init(name: "聊天记录.txt", data: Data(transcriptText.utf8), method: 8)]).write(to: utf8Zip)
        let importedDrafts = try ClipboardAndFileParser().parseFile(at: utf8Zip)
        XCTAssertEqual(importedDrafts.first?.messages.count, 2)
        XCTAssertEqual(importedDrafts.first?.messages.map(\.sender), ["张三", "李四"])
    }

    // MARK: - 7. Path A: ShareBatchCollector Torture Tests

    func testPathA_ShareBatchCollectorMultiBatchIdempotencyAndMixedChats() throws {
        let base: Int64 = 1_797_700_000_000
        let senders = ["Alice", "Bob", "Carol"]
        let all: [ChatMessage] = (1...210).map { i in
            let h = 9 + i / 60
            let m = i % 60
            return ChatMessage(
                sender: senders[(i - 1) % 3],
                side: .peer,
                text: "第\(i)条测试消息",
                timestampMs: base + Int64(i) * 60_000,
                timeLabel: String(format: "2026-12-20 %02d:%02d", h, m)
            )
        }

        let b1 = ParsedNativeForward(title: "研发群", isGroup: true, messages: Array(all[0..<80]), attachments: [], isNativeWeChatFormat: true)
        let b2 = ParsedNativeForward(title: "研发群", isGroup: true, messages: Array(all[70..<150]), attachments: [], isNativeWeChatFormat: true)
        let b3 = ParsedNativeForward(title: "研发群", isGroup: true, messages: Array(all[140..<210]), attachments: [], isNativeWeChatFormat: true)

        let collector = ShareBatchCollector()
        // Out-of-order append: B3, B1, B2
        collector.appendBatch(b3, batchID: "b3")
        collector.appendBatch(b1, batchID: "b1")
        collector.appendBatch(b2, batchID: "b2")
        // Idempotent re-append with same batchID
        collector.appendBatch(b2, batchID: "b2")
        XCTAssertEqual(collector.batchCount, 3)

        // Duplicate batch with DIFFERENT batchID (user accidentally forwarded B1 twice)
        collector.appendBatch(b1, batchID: "b1-dup")
        // Subset batch completely inside B2
        let subset = ParsedNativeForward(title: "研发群", isGroup: true, messages: Array(all[90..<120]), attachments: [], isNativeWeChatFormat: true)
        collector.appendBatch(subset, batchID: "b2-sub")

        let merged = try XCTUnwrap(collector.buildMergedResult())
        XCTAssertEqual(merged.draft.messages.count, 210)
        XCTAssertEqual(merged.draft.messages.map(\.text), all.map(\.text))
        XCTAssertEqual(merged.deduplicatedCount, 10 + 10 + 80 + 30)
    }

    func testPathA_ShareBatchCollectorNoTimestampSubsetDeduplication() throws {
        // Subset batch WITHOUT timestampMs (fallback non-native text)
        let noTsA = (1...5).map { ChatMessage(sender: "Alice", side: .peer, text: "无时间戳消息\($0)", timestampMs: nil, timeLabel: "10:0\($0)") }
        let noTsSub = Array(noTsA[1...3])
        let cNoTs = ShareBatchCollector()
        cNoTs.appendBatch(.init(title: "测试", isGroup: false, messages: noTsA, attachments: [], isNativeWeChatFormat: false), batchID: "n1")
        cNoTs.appendBatch(.init(title: "测试", isGroup: false, messages: noTsSub, attachments: [], isNativeWeChatFormat: false), batchID: "n2")
        let mergedNoTs = try XCTUnwrap(cNoTs.buildMergedResult())
        XCTAssertEqual(
            mergedNoTs.draft.messages.count,
            5,
            "Subset duplicate batch without timestampMs should still deduplicate instead of appending duplicates"
        )

        // Mixed-chat signal helper
        let mixed = ShareBatchCollector()
        mixed.appendBatch(.init(title: "研发群", isGroup: true, messages: noTsA, attachments: [], isNativeWeChatFormat: false), batchID: "m1")
        XCTAssertFalse(mixed.hasMixedChats)
        mixed.appendBatch(.init(title: "财务群", isGroup: true, messages: noTsSub, attachments: [], isNativeWeChatFormat: false), batchID: "m2")
        XCTAssertTrue(mixed.hasMixedChats)
        XCTAssertEqual(mixed.distinctNonGenericTitles, ["研发群", "财务群"])
    }

    func testPathA_RedactedTitleRedactsAttachmentDirectorySlug() throws {
        let attRoot = workDir.appendingPathComponent("att-redacted", isDirectory: true)
        let transcript = Data("·客户\n2026年12月20日 10:00\n附上合同截图\n".utf8)
        let zipBytes = TestZipBuilder.build([
            .init(name: "聊天记录.txt", data: transcript, method: 8),
            .init(name: "images/shot.png", data: Self.make1x1PNGData(), method: 0),
        ])
        let zipURL = workDir.appendingPathComponent("001-群聊「客户 13800138000 alice@example.com」的聊天记录.zip")
        try zipBytes.write(to: zipURL)

        let parsedRedacted = try WeChatNativeForwardParser().parseSharedFiles(
            [zipURL],
            batchID: "redacted-slug-01",
            attachmentsRoot: attRoot,
            redaction: .allEnabled
        )
        let att = try XCTUnwrap(parsedRedacted.attachments.first)
        XCTAssertFalse(att.fileURL.path.contains("13800138000"), "Attachment directory slug must not leak raw phone number when redaction is enabled: \(att.fileURL.path)")
        XCTAssertFalse(att.fileURL.path.contains("alice@example.com"), "Attachment directory slug must not leak raw email when redaction is enabled: \(att.fileURL.path)")
        XCTAssertTrue(att.fileURL.path.contains("PHONE_1"))
        XCTAssertTrue(att.fileURL.path.contains("EMAIL_1"))
        XCTAssertEqual(try posixPermissions(att.fileURL), 0o600)

        // Backwards compatibility when redaction is omitted (nil)
        let parsedPlain = try WeChatNativeForwardParser().parseSharedFiles(
            [zipURL],
            batchID: "plain-slug-01",
            attachmentsRoot: attRoot
        )
        let plainAtt = try XCTUnwrap(parsedPlain.attachments.first)
        XCTAssertTrue(plainAtt.fileURL.path.contains("13800138000"))
    }

    // MARK: - 8. Path A: WeChatShareKit Security, Permissions & Entitlements Audit

    func testPathA_WeChatShareKitSecurityPermissionsAndPruning() throws {
        let fm = FileManager.default

        // 1. realUserHomeDirectory() returns a real home directory, never a sandbox container path
        let realHome = ShareInboxPaths.realUserHomeDirectory()
        XCTAssertFalse(realHome.path.contains("/Library/Containers/"))
        XCTAssertTrue(fm.fileExists(atPath: realHome.path))

        // 2. Fresh ensureDirectories() creates 0o700 subdirs
        let inboxRoot = workDir.appendingPathComponent("ShareInbox", isDirectory: true)
        let paths = ShareInboxPaths(root: inboxRoot)
        try paths.ensureDirectories()
        XCTAssertEqual(try posixPermissions(inboxRoot), 0o700)
        XCTAssertEqual(try posixPermissions(paths.stagingRoot), 0o700)
        XCTAssertEqual(try posixPermissions(paths.readyRoot), 0o700)
        XCTAssertEqual(try posixPermissions(paths.processedRoot), 0o700)

        // 3. Batch ID validation
        for badID in ["", ".", "..", ".hidden", "a/b", "a\\b", String(repeating: "a", count: 129)] {
            XCTAssertFalse(ShareInboxPaths.isValidBatchID(badID), "Must reject batchID: \(badID)")
        }

        // 4. Commit a valid batch and verify 0o600 manifest & validatedURL security checks
        let staging = try paths.createStagingBatch(batchID: "batch-sec-01")
        let itemFile = staging.appendingPathComponent("items/001-chat.zip")
        try Data("zipbytes".utf8).write(to: itemFile)
        let manifest = ShareBatchManifest(
            batchID: "batch-sec-01",
            action: .copyToCodex,
            items: [ShareManifestItem(relativePath: "items/001-chat.zip", originalFilename: "chat.zip", typeIdentifier: "public.zip-archive", byteSize: 8)]
        )
        let readyBatch = try paths.commitStagingBatch(stagingDir: staging, manifest: manifest)
        XCTAssertEqual(try posixPermissions(readyBatch.appendingPathComponent("manifest.json")), 0o600)

        let readBack = try paths.readManifest(in: readyBatch)
        let validated = try readBack.validatedURL(for: readBack.items[0], in: readyBatch)
        XCTAssertEqual(validated.lastPathComponent, "001-chat.zip")

        // Reject unsafe relative paths
        for badRel in ["../manifest.json", "items/../manifest.json", "items/sub/a.zip", "/etc/passwd", "items/.hidden", "items/a\0b", "items/a\nb", "other/a.zip"] {
            XCTAssertFalse(ShareBatchManifest.isSafeRelativeItemPath(badRel), "Must reject \(badRel)")
            let badItem = ShareManifestItem(relativePath: badRel, originalFilename: "x", typeIdentifier: "public.data", byteSize: 1)
            XCTAssertThrowsError(try readBack.validatedURL(for: badItem, in: readyBatch))
        }

        // Reject symlinked item
        let secret = workDir.appendingPathComponent("outside.txt")
        try Data("secret".utf8).write(to: secret)
        let symItemPath = readyBatch.appendingPathComponent("items/002-sym.txt")
        try fm.createSymbolicLink(at: symItemPath, withDestinationURL: secret)
        let symItem = ShareManifestItem(relativePath: "items/002-sym.txt", originalFilename: "sym.txt", typeIdentifier: "public.plain-text", byteSize: 6)
        XCTAssertThrowsError(try readBack.validatedURL(for: symItem, in: readyBatch))

        // Reject hard-linked item (st_nlink > 1)
        let hardLinkPath = readyBatch.appendingPathComponent("items/003-hard.txt")
        try fm.linkItem(at: secret, to: hardLinkPath)
        let hardItem = ShareManifestItem(relativePath: "items/003-hard.txt", originalFilename: "hard.txt", typeIdentifier: "public.plain-text", byteSize: 6)
        XCTAssertThrowsError(try readBack.validatedURL(for: hardItem, in: readyBatch))

        // Reject symlinked manifest.json
        let symBatchDir = paths.readyRoot.appendingPathComponent("batch-sym-manifest", isDirectory: true)
        try fm.createDirectory(at: symBatchDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symBatchDir.appendingPathComponent("manifest.json"), withDestinationURL: secret)
        XCTAssertThrowsError(try paths.readManifest(in: symBatchDir))

        // 5. Pruning stale Processed and abandoned Staging batches (>24h)
        let oldProcessed = paths.processedRoot.appendingPathComponent("old-proc", isDirectory: true)
        let freshProcessed = paths.processedRoot.appendingPathComponent("fresh-proc", isDirectory: true)
        let oldStaging = paths.stagingRoot.appendingPathComponent("abandoned-stage", isDirectory: true)
        for d in [oldProcessed, freshProcessed, oldStaging] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        let twoDaysAgo = Date().addingTimeInterval(-48 * 3600)
        try fm.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: oldProcessed.path)
        try fm.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: oldStaging.path)
        paths.pruneProcessed()
        XCTAssertFalse(fm.fileExists(atPath: oldProcessed.path))
        XCTAssertFalse(fm.fileExists(atPath: oldStaging.path))
        XCTAssertTrue(fm.fileExists(atPath: freshProcessed.path))
    }

    func testPathA_WeChatShareKitTightensPreExistingLooseInboxPermissions() throws {
        let fm = FileManager.default
        let inboxRoot = workDir.appendingPathComponent("ShareInboxLoose", isDirectory: true)
        try fm.createDirectory(at: inboxRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let paths = ShareInboxPaths(root: inboxRoot)
        try paths.ensureDirectories()
        XCTAssertEqual(
            try posixPermissions(inboxRoot),
            0o700,
            "ensureDirectories() should tighten pre-existing ShareInbox directory permissions to 0o700"
        )

        // Symlinked ShareInbox directory must be rejected fail-closed
        let targetDir = workDir.appendingPathComponent("real-outside-dir", isDirectory: true)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let symlinkInbox = workDir.appendingPathComponent("SymlinkInbox", isDirectory: true)
        try fm.createSymbolicLink(at: symlinkInbox, withDestinationURL: targetDir)
        XCTAssertThrowsError(try ShareInboxPaths(root: symlinkInbox).ensureDirectories())
    }

    func testPathA_AppexEntitlementsAndInfoPlistSecurityAudit() throws {
        // Locate repo root dynamically from #filePath so this works in any checkout/worktree.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // WeChatForAgentCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let entURL = repoRoot.appendingPathComponent("Resources/WeChatForAgentShare.entitlements")
        let plistURL = repoRoot.appendingPathComponent("Resources/Share-Info.plist")

        let entData = try Data(contentsOf: entURL)
        let ent = try XCTUnwrap(PropertyListSerialization.propertyList(from: entData, format: nil) as? [String: Any])
        XCTAssertEqual(ent["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertNil(ent["com.apple.security.network.client"], "Share extension must have ZERO outbound network entitlement")
        XCTAssertNil(ent["com.apple.security.network.server"], "Share extension must have ZERO inbound network entitlement")
        let exceptions = ent["com.apple.security.temporary-exception.files.home-relative-path.read-write"] as? [String]
        XCTAssertEqual(exceptions, ["/Library/Application Support/WeChatForAgent/ShareInbox/"])
        XCTAssertEqual(ent.keys.count, 2, "Entitlements must remain strictly minimal (sandbox + ShareInbox only)")

        let plistData = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, "复制给 Agent")
        let nsExt = try XCTUnwrap(plist["NSExtension"] as? [String: Any])
        XCTAssertEqual(nsExt["NSExtensionPointIdentifier"] as? String, "com.apple.share-services")
        XCTAssertEqual(nsExt["NSExtensionPrincipalClass"] as? String, "RCWeChatShareViewController")
        let attrs = try XCTUnwrap(nsExt["NSExtensionAttributes"] as? [String: Any])
        let rule = try XCTUnwrap(attrs["NSExtensionActivationRule"] as? [String: Any])
        XCTAssertEqual(rule["NSExtensionActivationSupportsFileWithMaxCount"] as? Int, 32)
        XCTAssertEqual(rule["NSExtensionActivationSupportsImageWithMaxCount"] as? Int, 32)
        XCTAssertEqual(rule["NSExtensionActivationSupportsMovieWithMaxCount"] as? Int, 32)
        XCTAssertEqual(rule["NSExtensionActivationSupportsText"] as? Bool, true)
    }

    func testPathA_RealUserHomeDirectoryConcurrentSafety() {
        let expected = ShareInboxPaths.realUserHomeDirectory().path
        XCTAssertFalse(expected.isEmpty)
        XCTAssertFalse(expected.contains("/Library/Containers/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: expected))

        final class MismatchFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func mark() { lock.withLock { value = true } }
            var isSet: Bool { lock.withLock { value } }
        }
        let mismatched = MismatchFlag()
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            let p = ShareInboxPaths.realUserHomeDirectory().path
            if p != expected {
                mismatched.mark()
            }
        }
        XCTAssertFalse(mismatched.isSet, "Concurrent getpwuid_r calls must consistently return the same valid real home path")
    }

    func testPathB_ReadBoundedDataFailsClosedOnIOErrorAndOverCap() throws {
        // 1. Valid file within cap succeeds
        let fileURL = workDir.appendingPathComponent("bounded.bin")
        let payload = Data(repeating: 0xAB, count: 4096)
        try payload.write(to: fileURL)
        let okHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? okHandle.close() }
        XCTAssertEqual(WeChatClipboardWatcher.readBoundedData(from: okHandle, maxBytes: 8192), payload)

        // 2. Exceeding maxBytes returns nil
        let overHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? overHandle.close() }
        XCTAssertNil(WeChatClipboardWatcher.readBoundedData(from: overHandle, maxBytes: 1024))

        // 3. I/O error on read (write-only descriptor -> EBADF) must return nil, NOT treat error as EOF
        let writeOnlyFD = open(fileURL.path, O_WRONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(writeOnlyFD, 0)
        let badHandle = FileHandle(fileDescriptor: writeOnlyFD, closeOnDealloc: true)
        XCTAssertNil(
            WeChatClipboardWatcher.readBoundedData(from: badHandle, maxBytes: 8192),
            "readBoundedData must fail closed (nil) when handle.read throws an I/O error"
        )
    }

    // MARK: - Helpers

    private func makeIsolatedPasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("wfa.media.qa.\(UUID().uuidString)"))
    }

    private func posixPermissions(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private static func make1x1PNGData(red: UInt8 = 255, green: UInt8 = 0, blue: UInt8 = 0) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32
        )!
        if let ptr = rep.bitmapData {
            ptr[0] = red; ptr[1] = green; ptr[2] = blue; ptr[3] = 255
        }
        return rep.representation(using: .png, properties: [:])!
    }

    private static func make1x1GIFData() -> Data {
        Data([
            0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00,
            0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00,
            0x01, 0x00, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00, 0x3B,
        ])
    }

    /// Valid 1x1 lossless WebP (VP8L) with customizable pixel byte so distinct hashes can be generated.
    private static func makeMinimalWebPData(tagByte: UInt8) -> Data {
        // Minimal RIFF WEBP VP8L container (26 bytes total)
        let vp8lPayload: [UInt8] = [0x2F, 0x00, 0x00, 0x00, 0x00, 0x07, 0x10, 0xFE, 0x8F, 0xFE, 0x07, tagByte]
        let fileSize = UInt32(4 + 8 + vp8lPayload.count)
        var d = Data("RIFF".utf8)
        d.append(contentsOf: withUnsafeBytes(of: fileSize.littleEndian, Array.init))
        d.append(Data("WEBP".utf8))
        d.append(Data("VP8L".utf8))
        let chunkLen = UInt32(vp8lPayload.count)
        d.append(contentsOf: withUnsafeBytes(of: chunkLen.littleEndian, Array.init))
        d.append(contentsOf: vp8lPayload)
        return d
    }

    private static func make2x2JPEGData() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.representation(using: .jpeg, properties: [:])!
    }

    private static func make2x2TIFFData() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.representation(using: .tiff, properties: [:])!
    }

    private static func makeHEICHeaderData(brand: String, uniqueByte: UInt8) -> Data {
        var d = Data([0x00, 0x00, 0x00, 0x18])
        d.append(Data("ftyp".utf8))
        d.append(Data(brand.utf8))
        d.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x6D, 0x69, 0x66, 0x31, 0x68, 0x65, 0x69, uniqueByte])
        return d
    }

    private static func buildZipWithRawEntry(
        name: String,
        compressedPayload: Data,
        declaredUncompressedSize: UInt32,
        crc32Value: UInt32,
        method: UInt16
    ) -> Data {
        func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        let nameBytes = Data(name.utf8)
        let flags: UInt16 = 0x0800
        var out = Data()
        out.append(contentsOf: le32(0x0403_4B50))
        out.append(contentsOf: le16(20))
        out.append(contentsOf: le16(flags))
        out.append(contentsOf: le16(method))
        out.append(contentsOf: le16(0)); out.append(contentsOf: le16(0x5A21))
        out.append(contentsOf: le32(crc32Value))
        out.append(contentsOf: le32(UInt32(compressedPayload.count)))
        out.append(contentsOf: le32(declaredUncompressedSize))
        out.append(contentsOf: le16(UInt16(nameBytes.count)))
        out.append(contentsOf: le16(0))
        out.append(nameBytes)
        out.append(compressedPayload)

        let cdOffset = UInt32(out.count)
        var cd = Data()
        cd.append(contentsOf: le32(0x0201_4B50))
        cd.append(contentsOf: le16(0x0314))
        cd.append(contentsOf: le16(20))
        cd.append(contentsOf: le16(flags))
        cd.append(contentsOf: le16(method))
        cd.append(contentsOf: le16(0)); cd.append(contentsOf: le16(0x5A21))
        cd.append(contentsOf: le32(crc32Value))
        cd.append(contentsOf: le32(UInt32(compressedPayload.count)))
        cd.append(contentsOf: le32(declaredUncompressedSize))
        cd.append(contentsOf: le16(UInt16(nameBytes.count)))
        cd.append(contentsOf: le16(0)); cd.append(contentsOf: le16(0)); cd.append(contentsOf: le16(0))
        cd.append(contentsOf: le16(0))
        cd.append(contentsOf: le32(UInt32(0o100644) << 16))
        cd.append(contentsOf: le32(0))
        cd.append(nameBytes)

        out.append(cd)
        out.append(contentsOf: le32(0x0605_4B50))
        out.append(contentsOf: le16(0)); out.append(contentsOf: le16(0))
        out.append(contentsOf: le16(1)); out.append(contentsOf: le16(1))
        out.append(contentsOf: le32(UInt32(cd.count)))
        out.append(contentsOf: le32(cdOffset))
        out.append(contentsOf: le16(0))
        return out
    }
}
