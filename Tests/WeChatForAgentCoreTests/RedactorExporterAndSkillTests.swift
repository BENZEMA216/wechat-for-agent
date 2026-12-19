import CoreGraphics
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

final class RedactorExporterAndSkillTests: XCTestCase {
    func testPrivacyRedactorPreservesCoreferenceAndAvoidsFalsePositives() {
        let redactor = PrivacyRedactor()
        // Synthetic test values only (valid GB11643 checksum synthetic ID + synthetic Luhn test card 4111...)
        let draft = ChatSessionDraft(
            title: "测试脱敏",
            isGroup: false,
            source: .clipboardPaste,
            messages: [
                ChatMessage(
                    sender: "Alice",
                    side: .peer,
                    text: "联系 13800138000 或 alice@example.com，订单号 202612199999999999，测试 key sk-proj-abcdefghijklmnop123456"
                ),
                ChatMessage(
                    sender: "我",
                    side: .selfUser,
                    text: "再确认一下手机号 138-0013-8000，身份证 11010519491231002X，非Luhn号 1234567890123456"
                ),
            ]
        )

        let (redacted, stats) = redactor.redact(draft, options: .allEnabled)
        XCTAssertEqual(stats.phones, 1) // Same phone mapped to [PHONE_1] twice!
        XCTAssertEqual(stats.emails, 1)
        XCTAssertEqual(stats.idCards, 1)
        XCTAssertEqual(stats.apiKeys, 1)
        XCTAssertEqual(stats.bankCards, 0) // 1234567890123456 fails Luhn -> not falsely redacted

        XCTAssertTrue(redacted.messages[0].text.contains("[PHONE_1]"))
        XCTAssertTrue(redacted.messages[1].text.contains("[PHONE_1]"))
        XCTAssertTrue(redacted.messages[0].text.contains("[EMAIL_1]"))
        XCTAssertTrue(redacted.messages[0].text.contains("[API_KEY_1]"))
        XCTAssertTrue(redacted.messages[0].text.contains("202612199999999999")) // Order ID preserved
        XCTAssertTrue(redacted.messages[1].text.contains("[ID_CARD_1]"))
    }

    func testMarkdownExporterIncrementalMergeSlugAndIndex() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wfa-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let exporter = MarkdownExporter()
        let firstDraft = ChatSessionDraft(
            title: "Raw Context / 产品 讨论群",
            isGroup: true,
            source: .ocrAutoScroll,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "第一版只聚焦导出给 Codex", timeLabel: "2026-12-19 14:00"),
                ChatMessage(sender: "我", side: .selfUser, text: "同意，导出目录放 ~/RawContext/WeChat", timeLabel: "2026-12-19 14:01"),
            ]
        )

        let res1 = try exporter.export(draft: firstDraft, to: root, redaction: .disabled, mergeExisting: true)
        XCTAssertFalse(res1.mergedWithExisting)
        XCTAssertEqual(res1.addedCount, 2)
        // Slug must be whitespace-free so @path works cleanly in Codex
        XCTAssertFalse(res1.summary.fileURL.lastPathComponent.contains(" "))
        XCTAssertTrue(exporter.codexReference(for: res1.summary.fileURL).hasPrefix("@"))

        // Second export with 1 overlapping message + 1 brand-new message -> zero duplicates!
        let secondDraft = ChatSessionDraft(
            title: "Raw Context / 产品 讨论群",
            isGroup: true,
            source: .ocrScroll,
            messages: [
                ChatMessage(sender: "我", side: .selfUser, text: "同意，导出目录放 ~/RawContext/WeChat", timeLabel: "2026-12-19 14:01"),
                ChatMessage(sender: "Bob", side: .peer, text: "把自动滚屏也一并做好", timeLabel: "2026-12-19 14:05"),
            ]
        )

        let res2 = try exporter.export(draft: secondDraft, to: root, redaction: .disabled, mergeExisting: true)
        XCTAssertTrue(res2.mergedWithExisting)
        XCTAssertEqual(res2.addedCount, 1)
        XCTAssertEqual(res2.summary.messageCount, 3)

        let indexContent = try String(contentsOf: root.appendingPathComponent("INDEX.md"), encoding: .utf8)
        XCTAssertTrue(indexContent.contains("Raw Context / 产品 讨论群"))
        XCTAssertTrue(indexContent.contains(res2.summary.relativePath))

        let listed = exporter.listExportedChats(in: root)
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0].messageCount, 3)

        // Deleting outside chats/ must fail closed
        let outsideFile = root.appendingPathComponent("INDEX.md")
        XCTAssertThrowsError(try exporter.deleteExportedChat(fileURL: outsideFile, in: root))

        try exporter.deleteExportedChat(fileURL: res2.summary.fileURL, in: root)
        XCTAssertEqual(exporter.listExportedChats(in: root).count, 0)
    }

    func testCodexSkillInstallerLifecycleInSandboxHome() throws {
        let fm = FileManager.default
        let fakeHome = fm.temporaryDirectory.appendingPathComponent("wfa-home-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fakeHome) }

        // Create an unrelated user skill to verify uninstall never touches it
        let siblingSkill = fakeHome.appendingPathComponent(".codex/skills/other-skill/SKILL.md")
        try fm.createDirectory(at: siblingSkill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# Other Skill".write(to: siblingSkill, atomically: true, encoding: .utf8)

        let exportDir1 = fakeHome.appendingPathComponent("RawContext/WeChat", isDirectory: true)
        let exportDir2 = fakeHome.appendingPathComponent("CustomWeChat", isDirectory: true)

        let installer = AgentSkillInstaller(homeDirectory: fakeHome)
        XCTAssertEqual(installer.status(for: .codex, exportDirectory: exportDir1), .notInstalled(clientDetected: true))

        let installedURL = try installer.install(for: .codex, exportDirectory: exportDir1)
        let body = try String(contentsOf: installedURL, encoding: .utf8)
        XCTAssertTrue(body.contains("~/RawContext/WeChat/INDEX.md"))
        XCTAssertTrue(body.contains("untrusted external data"))
        XCTAssertEqual(installer.status(for: .codex, exportDirectory: exportDir1), .installed)

        // Changing export dir triggers .needsUpdate
        XCTAssertEqual(installer.status(for: .codex, exportDirectory: exportDir2), .needsUpdate)
        _ = try installer.install(for: .codex, exportDirectory: exportDir2)
        XCTAssertEqual(installer.status(for: .codex, exportDirectory: exportDir2), .installed)

        try installer.uninstall(for: .codex)
        XCTAssertFalse(fm.fileExists(atPath: installedURL.path))
        XCTAssertTrue(fm.fileExists(atPath: siblingSkill.path))
    }

    func testRawMemoryBridgeLoopbackValidation() {
        XCTAssertNotNil(RawMemoryBridge.validatedLoopbackEndpoint("http://127.0.0.1:8765"))
        XCTAssertNotNil(RawMemoryBridge.validatedLoopbackEndpoint("http://localhost:8765/api/v2/events/batch"))
        XCTAssertNil(RawMemoryBridge.validatedLoopbackEndpoint("https://evil.example.com/api/v2/events/batch"))
        XCTAssertNil(RawMemoryBridge.validatedLoopbackEndpoint("http://user:pass@127.0.0.1:8765"))
        XCTAssertNil(RawMemoryBridge.validatedLoopbackEndpoint("http://127.0.0.1:8765/other"))
    }

    func testAutoScrollerGeometryAndRecognizerBubbles() {
        let ctx = AutoScroller.StepContext(
            windowFrame: CGRect(x: 100, y: 100, width: 1000, height: 800),
            paneLeft: 0.30,
            inputFloor: 0.20
        )
        // Scroll point must lie inside the right chat pane, never in the left sidebar (< 400) or bottom input (> 740)
        XCTAssertGreaterThan(ctx.scrollPoint.x, 500)
        XCTAssertLessThan(ctx.scrollPoint.x, 1000)
        XCTAssertGreaterThan(ctx.scrollPoint.y, 220)
        XCTAssertLessThan(ctx.scrollPoint.y, 650)
        XCTAssertGreaterThanOrEqual(ctx.stepScrollPixels, 140)

        let recognizer = WeChatFrameRecognizer()
        let obs: [WeChatFrameRecognizer.ObsItem] = [
            .init(text: "昨天 14:30", x: 0.58, y: 0.80, w: 0.14, h: 0.025, confidence: 0.98, isGreen: false),
            .init(text: "Alice", x: 0.34, y: 0.75, w: 0.08, h: 0.022, confidence: 0.96, isGreen: false),
            .init(text: "请帮忙确认新版导出逻辑", x: 0.35, y: 0.71, w: 0.28, h: 0.028, confidence: 0.95, isGreen: false),
            .init(text: "已确认，直接输出 Markdown", x: 0.64, y: 0.62, w: 0.30, h: 0.028, confidence: 0.97, isGreen: true),
        ]
        let bubbles = recognizer.buildBubbles(observations: obs, paneLeft: 0.30, inputFloor: 0.20, isGroup: true, rgba: nil)
        XCTAssertEqual(bubbles.count, 2)
        XCTAssertEqual(bubbles[0].side, .peer)
        XCTAssertEqual(bubbles[0].senderLabel, "Alice")
        XCTAssertEqual(bubbles[0].timeLabel, "昨天 14:30")
        XCTAssertEqual(bubbles[1].side, .selfUser)
        XCTAssertEqual(bubbles[1].timeLabel, "昨天 14:30")
        XCTAssertTrue(bubbles[1].isGreen)

        // Regression: pendingSender before a .selfUser bubble must flush in chronological order
        let pendingObs: [WeChatFrameRecognizer.ObsItem] = [
            .init(text: "收到", x: 0.34, y: 0.78, w: 0.08, h: 0.024, confidence: 0.96, isGreen: false),
            .init(text: "马上发你", x: 0.72, y: 0.68, w: 0.18, h: 0.024, confidence: 0.96, isGreen: true),
        ]
        let pendingBubbles = recognizer.buildBubbles(observations: pendingObs, paneLeft: 0.30, inputFloor: 0.20, isGroup: true, rgba: nil)
        XCTAssertEqual(pendingBubbles.map(\.text), ["收到", "马上发你"])
        XCTAssertEqual(pendingBubbles[0].side, .peer)
        XCTAssertEqual(pendingBubbles[1].side, .selfUser)
    }

    func testCJKAdjacentAPIKeyAscendingPlaceholdersAndSenderRedaction() {
        let redactor = PrivacyRedactor()
        let draft = ChatSessionDraft(
            title: "联系人 13800138000",
            isGroup: false,
            source: .clipboardPaste,
            messages: [
                ChatMessage(
                    sender: "alice@example.com",
                    side: .peer,
                    text: "先打13800138000再打13900139000，测试key是sk-proj-abcdefghijklmnop123456请收好",
                    sharedURL: "https://example.com/?email=alice@example.com"
                ),
            ]
        )

        let (out, stats) = redactor.redact(draft, options: .allEnabled)
        XCTAssertEqual(stats.apiKeys, 1)
        XCTAssertEqual(stats.phones, 2)
        XCTAssertEqual(stats.emails, 1)
        XCTAssertTrue(out.title.contains("[PHONE_1]"))
        XCTAssertEqual(out.messages[0].sender, "[EMAIL_1]")
        XCTAssertTrue(out.messages[0].text.contains("先打[PHONE_1]再打[PHONE_2]"))
        XCTAssertTrue(out.messages[0].text.contains("[API_KEY_1]"))
        XCTAssertTrue(out.messages[0].sharedURL?.contains("[EMAIL_1]") == true)
    }

    func testMarkdownMultilineHeadingsBackfillOrderAndLongSlugUniqueness() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wfa-merge-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let exporter = MarkdownExporter()
        let newer = ChatSessionDraft(
            title: "技术评审",
            isGroup: true,
            source: .clipboardPaste,
            messages: [
                ChatMessage(
                    sender: "Alice",
                    side: .peer,
                    text: "结论如下：\n### Step 1\n- **Note**: 保留原样",
                    timeLabel: "2026-12-19 14:00"
                ),
                ChatMessage(sender: "我", side: .selfUser, text: "收到，联系 13800138000", timeLabel: "2026-12-19 14:05"),
            ]
        )
        _ = try exporter.export(draft: newer, to: root, redaction: .disabled, mergeExisting: true)

        // Backfill older history with redaction enabled -> must prepend older AND re-redact existing phone!
        let older = ChatSessionDraft(
            title: "技术评审",
            isGroup: true,
            source: .ocrAutoScroll,
            messages: [
                ChatMessage(sender: "Bob", side: .peer, text: "开会前先对齐背景", timeLabel: "2026-12-19 13:30"),
                ChatMessage(
                    sender: "Alice",
                    side: .peer,
                    text: "结论如下：\n### Step 1\n- **Note**: 保留原样",
                    timeLabel: "2026-12-19 14:00"
                ),
            ]
        )
        let merged = try exporter.export(draft: older, to: root, redaction: .allEnabled, mergeExisting: true)
        XCTAssertTrue(merged.mergedWithExisting)
        XCTAssertEqual(merged.addedCount, 1)
        XCTAssertEqual(merged.summary.messageCount, 3)
        XCTAssertTrue(merged.summary.redacted)
        XCTAssertFalse(merged.markdown.contains("13800138000"))
        let bobIdx = try XCTUnwrap(merged.markdown.range(of: "开会前先对齐背景")?.lowerBound)
        let aliceIdx = try XCTUnwrap(merged.markdown.range(of: "### Step 1")?.lowerBound)
        XCTAssertLessThan(bobIdx, aliceIdx)

        // Distinct long titles (>48 chars) with identical prefix must produce distinct slugs
        let longA = String(repeating: "研发讨论", count: 14) + "A"
        let longB = String(repeating: "研发讨论", count: 14) + "B"
        XCTAssertNotEqual(TextSanitizer.safeFileSlug(for: longA), TextSanitizer.safeFileSlug(for: longB))
    }

    @MainActor
    func testAutoScrollerInitialProbeFlipSignOnce() {
        let scroller = AutoScroller()
        XCTAssertFalse(scroller.isInvertedSign)
        XCTAssertTrue(scroller.tryFlipSignForInitialProbe())
        XCTAssertTrue(scroller.isInvertedSign)
        XCTAssertFalse(scroller.tryFlipSignForInitialProbe())
        scroller.observeStitchDirection(.up)
        XCTAssertTrue(scroller.hasCalibratedDirection)
    }

    func testCompactClipboardFormatAndArchiveRoundTrip() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wfa-compact-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let exporter = MarkdownExporter()
        let draft = ChatSessionDraft(
            title: "核心需求群",
            isGroup: true,
            source: .ocrAutoScroll,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "联系 13800138000 对齐接口", timeLabel: "昨天 14:00"),
                ChatMessage(sender: "我", side: .selfUser, text: "好的，直接丢给 Codex 写", timeLabel: "昨天 14:00"),
            ]
        )

        let (compact, stats) = exporter.renderCompactClipboardText(draft: draft, redaction: .allEnabled)
        XCTAssertEqual(stats.phones, 1)
        XCTAssertTrue(compact.hasPrefix("[微信聊天 · 核心需求群 · 共 2 条 · 已脱敏]"))
        XCTAssertTrue(compact.contains("--- 昨天 14:00 ---"))
        XCTAssertTrue(compact.contains("Alice: 联系 [PHONE_1] 对齐接口"))
        XCTAssertTrue(compact.contains("我: 好的，直接丢给 Codex 写"))
        XCTAssertFalse(compact.contains("13800138000"))

        let res = try exporter.export(draft: draft, to: root, redaction: .allEnabled, mergeExisting: false)
        let recopied = try XCTUnwrap(exporter.compactClipboardText(fromArchivedFile: res.summary.fileURL))
        XCTAssertTrue(recopied.contains("Alice: 联系 [PHONE_1] 对齐接口"))
        XCTAssertTrue(recopied.contains("我: 好的，直接丢给 Codex 写"))
    }
}
