import AppKit
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

final class CaptureBasketTests: XCTestCase {
    private let referenceDate: Date = {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 19
        comps.hour = 14
        comps.minute = 25
        comps.second = 0
        return Calendar.current.date(from: comps) ?? Date(timeIntervalSince1970: 1_797_661_500)
    }()

    // MARK: - 1. Multi-Select WeChat Copy Ingestion & Title Precedence

    func testMultiSelectCopyPreservesSendersTimestampsAndTitlePrecedence() throws {
        let basket = CaptureBasket()

        // First copy: single plain bubble with window fallback title
        let singleEntry = basket.ingestPlainText(
            "先把接口文档发我一下",
            fallbackChatTitle: "临时窗口",
            now: referenceDate
        )
        XCTAssertNotNil(singleEntry)
        XCTAssertEqual(basket.inferredChatTitle, "临时窗口")

        // Second copy: merged-forward / multi-select thread with explicit group header
        let multiSelect = """
        群聊「登录改版讨论群」的聊天记录
        ———— 2026-12-19 ————
        Alice 14:02
        本周五前需要把 OAuth 回调修完

        Alex 14:05
        收到，今晚就给 Codex 跑修复分支

        Bob 14:06
        [动画表情]

        Bob 14:07
        顺便把失败重试加上
        """
        let multiEntry = try XCTUnwrap(
            basket.ingestPlainText(
                multiSelect,
                fallbackChatTitle: "临时窗口",
                selfNames: ["Alex"],
                now: referenceDate.addingTimeInterval(30)
            )
        )
        XCTAssertEqual(multiEntry.inferredTitle, "登录改版讨论群")
        XCTAssertEqual(multiEntry.messages.count, 3)
        XCTAssertEqual(multiEntry.messages[0].sender, "Alice")
        XCTAssertEqual(multiEntry.messages[0].timeLabel, "2026-12-19 14:02")
        XCTAssertEqual(multiEntry.messages[1].sender, "我")
        XCTAssertEqual(multiEntry.messages[1].side, .selfUser)
        XCTAssertEqual(multiEntry.messages[2].sender, "Bob")
        XCTAssertEqual(multiEntry.messages[2].timeLabel, "2026-12-19 14:07")

        // Third copy: another single bubble with fallback title must NOT override the explicit multi-select title
        let thirdEntry = basket.ingestPlainText(
            "好的，CI 通过后我来验收",
            fallbackChatTitle: "临时窗口",
            now: referenceDate.addingTimeInterval(60)
        )
        XCTAssertNotNil(thirdEntry)
        XCTAssertEqual(basket.inferredChatTitle, "登录改版讨论群")
        XCTAssertEqual(basket.totalMessageCount, 5)
    }

    // MARK: - 2. Single-Message Plain Copy & Incremental Multi-Copy Accumulation

    func testSingleMessageCopyAndIncrementalAccumulation() throws {
        let basket = CaptureBasket()

        // Generic "微信" window title must be ignored and fall back to "微信消息"
        let e1 = try XCTUnwrap(
            basket.ingestPlainText(
                "注意：明天上午十点评审新架构",
                fallbackChatTitle: "微信",
                now: referenceDate
            )
        )
        XCTAssertNil(e1.inferredTitle)
        XCTAssertEqual(e1.messages.count, 1)
        XCTAssertEqual(e1.messages[0].sender, "微信消息")
        XCTAssertEqual(e1.messages[0].side, .peer)
        XCTAssertEqual(e1.messages[0].text, "注意：明天上午十点评审新架构")
        XCTAssertEqual(e1.messages[0].timeLabel, "14:25")
        XCTAssertEqual(basket.inferredChatTitle, "微信剪贴板摘录")

        // Second single-bubble copy with a real chat window title
        let e2 = try XCTUnwrap(
            basket.ingestPlainText(
                "文档链接 https://example.com/rfc-v2 请提前看",
                fallbackChatTitle: "核心研发群(18)",
                now: referenceDate.addingTimeInterval(120)
            )
        )
        XCTAssertEqual(e2.inferredTitle, "核心研发群")
        XCTAssertEqual(e2.messages[0].sender, "核心研发群")
        XCTAssertEqual(e2.messages[0].timeLabel, "14:27")
        XCTAssertEqual(e2.messages[0].sharedURL, "https://example.com/rfc-v2")
        XCTAssertEqual(basket.inferredChatTitle, "核心研发群")
        XCTAssertEqual(basket.totalMessageCount, 2)

        // Single timestamped WeChat message also parses sender & timestamp cleanly
        let e3 = try XCTUnwrap(
            basket.ingestPlainText(
                "Alice 14:28\n我已经更新了架构图",
                fallbackChatTitle: "核心研发群",
                now: referenceDate.addingTimeInterval(180)
            )
        )
        XCTAssertEqual(e3.messages.count, 1)
        XCTAssertEqual(e3.messages[0].sender, "Alice")
        XCTAssertEqual(e3.messages[0].timeLabel, "14:28")
        XCTAssertEqual(e3.messages[0].text, "我已经更新了架构图")
        XCTAssertEqual(basket.totalMessageCount, 3)

        // Converting to ChatSessionDraft for MarkdownExporter archiving
        let draft = try XCTUnwrap(basket.toDraft(now: referenceDate.addingTimeInterval(180)))
        XCTAssertEqual(draft.source, .clipboardPaste)
        XCTAssertEqual(draft.title, "核心研发群")
        XCTAssertEqual(draft.messages.count, 3)

        let fm = FileManager.default
        let exportRoot = fm.temporaryDirectory.appendingPathComponent("wfa-basket-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: exportRoot) }
        let exported = try MarkdownExporter().export(draft: draft, to: exportRoot)
        XCTAssertEqual(exported.summary.messageCount, 3)
        XCTAssertEqual(exported.summary.source, .clipboardPaste)
    }

    // MARK: - 3. Deduplication of Identical & Overlapping Copies

    func testDeduplicatesIdenticalRepeatedCopiesAndOverlappingSelections() {
        let basket = CaptureBasket()

        XCTAssertNotNil(basket.ingestPlainText("明天发布 v2.1 候选版", fallbackChatTitle: "发布群", now: referenceDate))
        // Exact repeat immediately -> ignored
        XCTAssertNil(basket.ingestPlainText("明天发布 v2.1 候选版\n", fallbackChatTitle: "发布群", now: referenceDate.addingTimeInterval(5)))
        // Different message in between
        XCTAssertNotNil(basket.ingestPlainText("已通过全部回归测试", fallbackChatTitle: "发布群", now: referenceDate.addingTimeInterval(20)))
        // Repeat of earlier message within 10 minutes -> still ignored
        XCTAssertNil(basket.ingestPlainText("明天发布 v2.1 候选版", fallbackChatTitle: "发布群", now: referenceDate.addingTimeInterval(300)))
        XCTAssertEqual(basket.entries.count, 2)
        XCTAssertEqual(basket.totalMessageCount, 2)

        // Overlapping multi-select copies deduplicate seamlessly in `allMessages`
        let basket2 = CaptureBasket()
        let chunk1 = """
        Alice 14:00
        第一条消息

        Bob 14:01
        第二条消息
        """
        let chunk2 = """
        Bob 14:01
        第二条消息

        Alice 14:02
        第三条消息
        """
        XCTAssertNotNil(basket2.ingestPlainText(chunk1, fallbackChatTitle: "研发群", now: referenceDate))
        XCTAssertNotNil(basket2.ingestPlainText(chunk2, fallbackChatTitle: "研发群", now: referenceDate.addingTimeInterval(10)))
        XCTAssertEqual(basket2.allMessages.map(\.text), ["第一条消息", "第二条消息", "第三条消息"])
        XCTAssertEqual(basket2.totalMessageCount, 3)
    }

    // MARK: - 4. Self-Export Loop Prevention

    func testIgnoresSelfExportedClipboardBundles() throws {
        let basket = CaptureBasket()

        XCTAssertNil(basket.ingestPlainText("", fallbackChatTitle: "测试群", now: referenceDate))
        XCTAssertNil(basket.ingestPlainText("   \n\t  ", fallbackChatTitle: "测试群", now: referenceDate))
        XCTAssertNil(
            basket.ingestPlainText(
                "[微信聊天 · 登录改版讨论群 · 2 条]\nAlice: 测试消息",
                fallbackChatTitle: "登录改版讨论群",
                now: referenceDate
            )
        )
        XCTAssertNil(
            basket.ingestPlainText(
                "  \n[WeChat · Release Group · 3 msgs]\nAlice: hello",
                fallbackChatTitle: "Release Group",
                now: referenceDate
            )
        )
        XCTAssertTrue(basket.isEmpty)

        // Round-trip: feeding basket's own rendered clipboard output back in MUST be ignored!
        XCTAssertNotNil(basket.ingestPlainText("准备发版了", fallbackChatTitle: "发布群", now: referenceDate))
        let rendered = try XCTUnwrap(basket.renderForClipboard())
        XCTAssertTrue(rendered.text.hasPrefix("[微信聊天 · 发布群 · 1 条]"))
        XCTAssertNil(basket.ingestPlainText(rendered.text, fallbackChatTitle: "发布群", now: referenceDate.addingTimeInterval(5)))
        XCTAssertEqual(basket.entries.count, 1)
    }

    // MARK: - 5. Pure-Swift HTML & RTF Fallback Extraction Helpers

    func testHTMLAndRTFPlainTextExtractionHelpers() throws {
        let html = """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <title>隐藏标题</title>
          <style>.bubble { color: #111; }</style>
          <script>console.log('Alice 14:00\\nshould not appear');</script>
        </head>
        <body>
          <!-- internal comment -->
          <div><p><b>Alice</b> 14:02</p><p>本周五前把 &lt;OAuth&gt; 回调修完 &amp; 补单测</p></div>
          <br/>
          <div><p>我 14:05</p><p>收到，马上&nbsp;处理 &#x4E0A;&#x7EBF;</p></div>
        </body>
        </html>
        """

        let extractedHTML = CaptureBasket.extractPlainText(fromHTML: html)
        XCTAssertFalse(extractedHTML.contains("should not appear"))
        XCTAssertFalse(extractedHTML.contains("隐藏标题"))
        XCTAssertFalse(extractedHTML.contains(".bubble"))
        XCTAssertFalse(extractedHTML.contains("internal comment"))
        XCTAssertTrue(extractedHTML.contains("Alice 14:02"))
        XCTAssertTrue(extractedHTML.contains("本周五前把 <OAuth> 回调修完 & 补单测"))
        XCTAssertTrue(extractedHTML.contains("收到，马上 处理 上线"))

        let basket = CaptureBasket()
        let entry = try XCTUnwrap(basket.ingestPlainText(extractedHTML, fallbackChatTitle: "HTML 群", now: referenceDate))
        XCTAssertEqual(entry.messages.count, 2)
        XCTAssertEqual(entry.messages[0].sender, "Alice")
        XCTAssertEqual(entry.messages[0].text, "本周五前把 <OAuth> 回调修完 & 补单测")
        XCTAssertEqual(entry.messages[1].side, .selfUser)

        // Pure-Swift RTF extraction with Chinese Unicode escapes (\uN?), fonttbl/colortbl skipping, and escaped braces
        let rtf = #"{\rtf1\ansi\ansicpg936\cocoartf2761{\fonttbl\f0\fnil PingFangSC-Regular;}{\colortbl;\red255\green255\blue255;}{\*\expandedcolortbl;;}\pard\f0\fs26 \cf0 \u20320?\u22909?\u65292?\u-28720?\u32500? OK\par \{escaped\} \\ done}"#
        let extractedRTF = CaptureBasket.extractPlainText(fromRTF: rtf)
        XCTAssertFalse(extractedRTF.contains("PingFangSC"))
        XCTAssertTrue(extractedRTF.contains("你好，运维 OK"))
        XCTAssertTrue(extractedRTF.contains("{escaped} \\ done"))
    }

    // MARK: - 6. Attachment Ingestion, Dedup & `@path` Rendering

    func testAttachmentIngestionDedupAndClipboardRendering() throws {
        let basket = CaptureBasket()
        let imgURL = URL(fileURLWithPath: "/tmp/wfa_clip_20261219_142500_abc123.png")
        let pdfURL = URL(fileURLWithPath: "/tmp/wfa_spec_v2.pdf")

        XCTAssertNotNil(basket.ingestPlainText("看下这两份材料", fallbackChatTitle: "设计评审群", now: referenceDate))

        let att1 = BasketAttachment(fileURL: imgURL, displayName: "架构截图.png", isImage: true, capturedAt: referenceDate)
        let attEntry1 = try XCTUnwrap(basket.ingestAttachment(att1, fallbackChatTitle: "设计评审群", now: referenceDate.addingTimeInterval(2)))
        XCTAssertEqual(attEntry1.attachments.count, 1)

        // Duplicate attachment with same path must be ignored
        let attDup = BasketAttachment(fileURL: imgURL, displayName: "架构截图.png", isImage: true, capturedAt: referenceDate.addingTimeInterval(4))
        XCTAssertNil(basket.ingestAttachment(attDup, fallbackChatTitle: "设计评审群", now: referenceDate.addingTimeInterval(4)))

        let att2 = BasketAttachment(fileURL: pdfURL, displayName: "需求文档.pdf", isImage: false, capturedAt: referenceDate.addingTimeInterval(6))
        XCTAssertNotNil(basket.ingestAttachment(att2, fallbackChatTitle: "设计评审群", now: referenceDate.addingTimeInterval(6)))

        XCTAssertEqual(basket.totalMessageCount, 1)
        XCTAssertEqual(basket.totalAttachmentCount, 2)

        let rendered = try XCTUnwrap(basket.renderForClipboard())
        XCTAssertEqual(rendered.messageCount, 1)
        XCTAssertEqual(rendered.attachmentCount, 2)
        XCTAssertTrue(rendered.text.hasPrefix("[微信聊天 · 设计评审群 · 1 条"))
        XCTAssertTrue(rendered.text.contains("[附件]"))
        XCTAssertTrue(rendered.text.contains("@/tmp/wfa_clip_20261219_142500_abc123.png"))
        XCTAssertTrue(rendered.text.contains("@/tmp/wfa_spec_v2.pdf"))

        // Removing an entry updates counts cleanly
        basket.removeEntry(id: attEntry1.id)
        XCTAssertEqual(basket.totalAttachmentCount, 1)

        basket.clear()
        XCTAssertTrue(basket.isEmpty)
        XCTAssertNil(basket.renderForClipboard())
    }

    // MARK: - 7. Redaction in `renderForClipboard`

    func testRenderForClipboardAppliesPrivacyRedaction() throws {
        let basket = CaptureBasket()
        let raw = """
        Alice 14:10
        联系电话 13800138000，邮箱 alice@example.com，测试 key sk-proj-abcdefghijklmnop123456

        我 14:11
        收到，再确认一下手机 138-0013-8000
        """
        XCTAssertNotNil(basket.ingestPlainText(raw, fallbackChatTitle: "客户对接 13900139000", now: referenceDate))
        let imgURL = URL(fileURLWithPath: "/tmp/clip_20261219_141200_a1b2c3d4e5f6.png")
        XCTAssertNotNil(basket.ingestAttachment(BasketAttachment(fileURL: imgURL, isImage: true), fallbackChatTitle: nil, now: referenceDate))

        let rendered = try XCTUnwrap(basket.renderForClipboard(redaction: .allEnabled))
        XCTAssertEqual(rendered.messageCount, 2)
        XCTAssertEqual(rendered.attachmentCount, 1)
        XCTAssertEqual(rendered.redactionStats.phones, 2) // 13900139000 in title + 13800138000 in body (deduped co-ref)
        XCTAssertEqual(rendered.redactionStats.emails, 1)
        XCTAssertEqual(rendered.redactionStats.apiKeys, 1)
        XCTAssertTrue(rendered.text.contains("已脱敏"))
        XCTAssertFalse(rendered.text.contains("13800138000"))
        XCTAssertFalse(rendered.text.contains("13900139000"))
        XCTAssertFalse(rendered.text.contains("alice@example.com"))
        XCTAssertFalse(rendered.text.contains("sk-proj-abcdefghijklmnop123456"))
        XCTAssertTrue(rendered.text.contains("[PHONE_1]"))
        XCTAssertTrue(rendered.text.contains("[PHONE_2]"))
        XCTAssertTrue(rendered.text.contains("[EMAIL_1]"))
        XCTAssertTrue(rendered.text.contains("[API_KEY_1]"))
        // Attachment path stays intact for Codex `@path` resolution
        XCTAssertTrue(rendered.text.contains("@/tmp/clip_20261219_141200_a1b2c3d4e5f6.png"))
    }

    // MARK: - 8. Stale Basket Expiration (`purgeIfStale`)

    func testPurgeIfStaleExpiresAfterIdleThreshold() {
        let basket = CaptureBasket()
        XCTAssertFalse(basket.purgeIfStale(olderThan: 1800, now: referenceDate))

        XCTAssertNotNil(basket.ingestPlainText("一条临时上下文", fallbackChatTitle: "产品群", now: referenceDate))
        XCTAssertEqual(basket.totalMessageCount, 1)

        // 29m59s later -> NOT stale
        XCTAssertFalse(basket.purgeIfStale(olderThan: 1800, now: referenceDate.addingTimeInterval(1799)))
        XCTAssertFalse(basket.isEmpty)

        // 30m01s later -> stale and purged!
        XCTAssertTrue(basket.purgeIfStale(olderThan: 1800, now: referenceDate.addingTimeInterval(1801)))
        XCTAssertTrue(basket.isEmpty)
        XCTAssertEqual(basket.totalMessageCount, 0)
        XCTAssertNil(basket.lastUpdatedAt)
    }

    // MARK: - 9. WeChatClipboardWatcher Isolated Pasteboard Guards & Multi-Format Capture

    @MainActor
    func testWatcherSelfWriteGuardConcealedTypesAndMultiFormatCapture() throws {
        let fm = FileManager.default
        let attachDir = fm.temporaryDirectory.appendingPathComponent("wfa-clip-att-\(UUID().uuidString)", isDirectory: true)
        // Pre-create with looser 0o755 perms to verify watcher tightens pre-existing dir to 0o700.
        try fm.createDirectory(at: attachDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        defer { try? fm.removeItem(at: attachDir) }

        // Isolated named pasteboard — NEVER touches the user's `NSPasteboard.general`!
        let pb = NSPasteboard(name: NSPasteboard.Name("wfa-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        var changedCallbacks = 0
        watcher.onBasketChanged = { changedCallbacks += 1 }
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { ["Alex"] })
        defer { watcher.stop() }

        // 1. Self-marked clipboard write MUST be ignored
        pb.clearContents()
        pb.setString("普通文本但由本应用写入", forType: .string)
        watcher.markSelfClipboardWrite(changeCount: pb.changeCount)
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "研发群", now: referenceDate))
        XCTAssertEqual(watcher.basketMessageCount, 0)

        // 2. Concealed / transient / Vault blind-copy types MUST NEVER be captured
        for sensitiveType in [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType",
            "app.rawmemory.vault.blind-copy",
        ] {
            pb.clearContents()
            let item = NSPasteboardItem()
            item.setString("super-secret-token-value", forType: .string)
            item.setData(Data(), forType: NSPasteboard.PasteboardType(sensitiveType))
            pb.writeObjects([item])
            XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "研发群", now: referenceDate.addingTimeInterval(2)))
        }
        XCTAssertEqual(watcher.basketMessageCount, 0)

        // 3. HTML fallback when `.string` is empty
        pb.clearContents()
        let htmlBytes = Data("<div><b>Alice</b> 14:30</div><div>这条来自 HTML 剪贴板</div>".utf8)
        pb.setData(htmlBytes, forType: .html)
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "前端讨论群", now: referenceDate.addingTimeInterval(5)))
        XCTAssertEqual(watcher.basketMessageCount, 1)
        XCTAssertEqual(watcher.basketTitle, "前端讨论群")
        XCTAssertTrue(watcher.lastCapturedPreview.contains("HTML 剪贴板"))

        // 3b. RTF fallback when `.string` is empty
        pb.clearContents()
        let rtfBytes = Data(#"{\rtf1\ansi\pard \u26469?\u33258? RTF \u21098?\u36148?\u26495?}"#.utf8)
        pb.setData(rtfBytes, forType: .rtf)
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "前端讨论群", now: referenceDate.addingTimeInterval(7)))
        XCTAssertEqual(watcher.basketMessageCount, 2)
        XCTAssertTrue(watcher.lastCapturedPreview.contains("来自 RTF 剪贴板"))

        // 4. Raw PNG image copied from WeChat -> saved to attachmentsDir with 0o600 permissions
        let tinyPNG = Self.make1x1PNGData()
        pb.clearContents()
        pb.setData(tinyPNG, forType: .png)
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "前端讨论群", now: referenceDate.addingTimeInterval(10)))
        XCTAssertEqual(watcher.basketAttachmentCount, 1)
        let savedAtt = try XCTUnwrap(watcher.basket.allAttachments.first)
        XCTAssertTrue(savedAtt.fileURL.lastPathComponent.hasPrefix("clip_"))
        XCTAssertEqual(savedAtt.fileURL.pathExtension, "png")
        let attrs = try fm.attributesOfItem(atPath: savedAtt.fileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)
        let dirAttrs = try fm.attributesOfItem(atPath: attachDir.path)
        let dirPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dirPerms, 0o700)

        // Copying the exact same PNG again deduplicates
        pb.clearContents()
        pb.setData(tinyPNG, forType: .png)
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "前端讨论群", now: referenceDate.addingTimeInterval(12)))
        XCTAssertEqual(watcher.basketAttachmentCount, 1)

        // 5. File URL copy (e.g., WeChat .pic image + filename echo in `.string` must NOT create bogus text message)
        let sourcePic = attachDir.deletingLastPathComponent().appendingPathComponent("wechat_cache_\(UUID().uuidString).pic")
        try Self.make1x1PNGData(red: 10, green: 200, blue: 80).write(to: sourcePic)
        defer { try? fm.removeItem(at: sourcePic) }

        pb.clearContents()
        let fileItem = NSPasteboardItem()
        fileItem.setString(sourcePic.absoluteString, forType: .fileURL)
        fileItem.setString(sourcePic.lastPathComponent, forType: .string)
        pb.writeObjects([fileItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "微信", now: referenceDate.addingTimeInterval(15)))
        XCTAssertEqual(watcher.basketAttachmentCount, 2)
        // Filename echo was ignored, so message count remains 2!
        XCTAssertEqual(watcher.basketMessageCount, 2)
        let picAtt = try XCTUnwrap(watcher.basket.allAttachments.last)
        XCTAssertTrue(picAtt.isImage)
        XCTAssertEqual(picAtt.fileURL.pathExtension, "png") // sniffed from PNG magic bytes!

        // 6. Export snapshot, removeEntry, and clearBasket
        let snap = try XCTUnwrap(watcher.exportBasketSnapshot(redaction: .disabled))
        XCTAssertEqual(snap.messageCount, 2)
        XCTAssertEqual(snap.attachmentCount, 2)
        XCTAssertTrue(snap.text.contains("[附件]"))
        XCTAssertGreaterThanOrEqual(changedCallbacks, 4)

        watcher.clearBasket()
        XCTAssertEqual(watcher.basketMessageCount, 0)
        XCTAssertEqual(watcher.basketAttachmentCount, 0)
        XCTAssertEqual(watcher.basketTitle, "")
        XCTAssertEqual(watcher.lastCapturedPreview, "")

        // 7. Sleep/wake resume: resumes polling if WeChat stays frontmost across wake, without capturing stale sleep clipboard
        watcher.handleSystemInterrupt()
        XCTAssertFalse(watcher.isWeChatFrontmost)
        pb.clearContents()
        pb.setString("休眠期间的旧剪贴板内容", forType: .string)
        watcher.handleSystemResume(frontmostBundleID: CaptureBoundary.chatBundleID)
        XCTAssertTrue(watcher.isWeChatFrontmost)
        // Pre-wake clipboard changeCount was snapshotted on resume -> must NOT capture stale item
        XCTAssertFalse(watcher.pollPasteboardIfChanged(inferredWindowTitle: "前端讨论群", now: referenceDate.addingTimeInterval(20)))
        XCTAssertEqual(watcher.basketMessageCount, 0)

        // Fresh copy after wake IS captured cleanly
        pb.clearContents()
        pb.setString("唤醒后新复制的消息", forType: .string)
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "前端讨论群", now: referenceDate.addingTimeInterval(25)))
        XCTAssertEqual(watcher.basketMessageCount, 1)
    }

    @MainActor
    func testWatcherCapturesGIFStickerJPEGPhotoWebLinkCardURLAndPDFFileAttachment() throws {
        let fm = FileManager.default
        let attachDir = fm.temporaryDirectory.appendingPathComponent("wfa-rich-edge-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: attachDir) }

        let pbName = NSPasteboard.Name("wfa.rich.edge.\(UUID().uuidString)")
        let pb = NSPasteboard(name: pbName)
        defer { pb.releaseGlobally() }

        let watcher = WeChatClipboardWatcher(pasteboard: pb)
        watcher.start(attachmentsDirectory: attachDir, selfNamesProvider: { [] })
        defer { watcher.stop() }

        // 1. Animated / text-bearing GIF sticker copied in WeChat (`com.compuserve.gif`)
        let gifBytes = Data([
            0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00,
            0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00,
            0x01, 0x00, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00, 0x3B,
        ])
        pb.clearContents()
        pb.setData(gifBytes, forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "产品群", now: referenceDate))
        XCTAssertEqual(watcher.basketAttachmentCount, 1)
        let gifAtt = try XCTUnwrap(watcher.basket.allAttachments.last)
        XCTAssertTrue(gifAtt.isImage)
        XCTAssertEqual(gifAtt.fileURL.pathExtension, "gif")

        // 2. JPEG screenshot/photo copied via `public.jpeg`
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let jpegBytes = try XCTUnwrap(rep.representation(using: .jpeg, properties: [:]))
        pb.clearContents()
        pb.setData(jpegBytes, forType: NSPasteboard.PasteboardType("public.jpeg"))
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "产品群", now: referenceDate.addingTimeInterval(5)))
        XCTAssertEqual(watcher.basketAttachmentCount, 2)
        XCTAssertEqual(watcher.basket.allAttachments.last?.fileURL.pathExtension, "jpg")

        // 3. Web link card copy where `.string` only carries the card title while `.html` has `<head><link>` boilerplate AND `<a href="https://...">`
        pb.clearContents()
        let linkItem = NSPasteboardItem()
        linkItem.setString("深入理解 Agent 上下文工程", forType: .string)
        linkItem.setString(#"<html><head><link rel="stylesheet" href="https://cdn.example.invalid/app.css"></head><body><div data-href="https://bad.example.invalid"><a href="https://example.org/posts/context-engineering">深入理解 Agent 上下文工程</a></div></body></html>"#, forType: .html)
        pb.writeObjects([linkItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "产品群", now: referenceDate.addingTimeInterval(10)))
        let linkMsg = try XCTUnwrap(watcher.basket.allMessages.last)
        XCTAssertTrue(linkMsg.text.contains("深入理解 Agent 上下文工程"))
        XCTAssertTrue(linkMsg.text.contains("https://example.org/posts/context-engineering"))
        XCTAssertEqual(linkMsg.sharedURL, "https://example.org/posts/context-engineering")

        // 4. Web link card copy where `.URL` (`public.url`) carries the link alongside plain title `.string`
        pb.clearContents()
        let urlItem = NSPasteboardItem()
        urlItem.setString("API 变更说明文档", forType: .string)
        urlItem.setString("https://docs.example.com/api-v3", forType: .URL)
        pb.writeObjects([urlItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "产品群", now: referenceDate.addingTimeInterval(15)))
        let urlMsg = try XCTUnwrap(watcher.basket.allMessages.last)
        XCTAssertTrue(urlMsg.text.contains("https://docs.example.com/api-v3"))
        XCTAssertEqual(urlMsg.sharedURL, "https://docs.example.com/api-v3")

        // 5. PDF file attachment copied via `.fileURL`
        let pdfURL = attachDir.deletingLastPathComponent().appendingPathComponent("Q4方案_\(UUID().uuidString).pdf")
        try Data("%PDF-1.4\n%test\n".utf8).write(to: pdfURL)
        defer { try? fm.removeItem(at: pdfURL) }
        pb.clearContents()
        let pdfItem = NSPasteboardItem()
        pdfItem.setString(pdfURL.absoluteString, forType: .fileURL)
        pdfItem.setString(pdfURL.lastPathComponent, forType: .string)
        pb.writeObjects([pdfItem])
        XCTAssertTrue(watcher.pollPasteboardIfChanged(inferredWindowTitle: "产品群", now: referenceDate.addingTimeInterval(20)))
        XCTAssertEqual(watcher.basketAttachmentCount, 3)
        let pdfAtt = try XCTUnwrap(watcher.basket.allAttachments.last)
        XCTAssertFalse(pdfAtt.isImage)
        XCTAssertEqual(pdfAtt.fileURL.pathExtension, "pdf")

        // Verify final rendered clipboard bundle has all URLs + all 3 attachments (`@path`)
        let rendered = try XCTUnwrap(watcher.exportBasketSnapshot(redaction: .disabled))
        XCTAssertEqual(rendered.attachmentCount, 3)
        XCTAssertTrue(rendered.text.contains("https://example.org/posts/context-engineering"))
        XCTAssertTrue(rendered.text.contains("https://docs.example.com/api-v3"))
        XCTAssertTrue(rendered.text.contains(".gif"))
        XCTAssertTrue(rendered.text.contains(".jpg"))
        XCTAssertTrue(rendered.text.contains(".pdf"))
    }

    private static func make1x1PNGData(red: UInt8 = 255, green: UInt8 = 0, blue: UInt8 = 0) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1,
            pixelsHigh: 1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 4,
            bitsPerPixel: 32
        )!
        if let ptr = rep.bitmapData {
            ptr[0] = red
            ptr[1] = green
            ptr[2] = blue
            ptr[3] = 255
        }
        return rep.representation(using: .png, properties: [:])!
    }
}
