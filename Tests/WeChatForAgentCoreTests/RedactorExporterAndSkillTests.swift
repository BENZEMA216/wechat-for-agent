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

    func testRawMemoryBridgeSchemaAlignment() throws {
        // 1. defaultDeviceID aligns with Hub runtime.py (CONTEXT_HUB_DEVICE_ID -> short hostname -> mac-local)
        XCTAssertEqual(
            RawMemoryBridge.defaultDeviceID(environment: ["CONTEXT_HUB_DEVICE_ID": "  mac-studio  "], hostName: "other.local"),
            "mac-studio"
        )
        XCTAssertEqual(
            RawMemoryBridge.defaultDeviceID(environment: [:], hostName: "dev-mbp.local"),
            "dev-mbp"
        )
        XCTAssertEqual(
            RawMemoryBridge.defaultDeviceID(environment: [:], hostName: ""),
            "mac-local"
        )

        // 2. sanitizedReplyToID enforces Hub chat.py rule and rejects placeholders/path chars
        XCTAssertEqual(RawMemoryBridge.sanitizedReplyToID("srv_1001"), "srv_1001")
        XCTAssertEqual(RawMemoryBridge.sanitizedReplyToID("  12345  "), "12345")
        XCTAssertNil(RawMemoryBridge.sanitizedReplyToID(nil))
        XCTAssertNil(RawMemoryBridge.sanitizedReplyToID(""))
        XCTAssertNil(RawMemoryBridge.sanitizedReplyToID("0"))
        XCTAssertNil(RawMemoryBridge.sanitizedReplyToID("True"))
        XCTAssertNil(RawMemoryBridge.sanitizedReplyToID("false"))
        XCTAssertNil(RawMemoryBridge.sanitizedReplyToID("bad/path"))

        // 3. buildEvents emits device_id, provenance.content_hash, context.recalled, and optional reply_to_id
        let draft = ChatSessionDraft(
            title: "项目同步群",
            isGroup: true,
            source: .fileImport,
            messages: [
                ChatMessage(
                    id: "srv_1001",
                    sender: "Alice",
                    side: .peer,
                    text: "请确认今天发布窗口",
                    timestampMs: 1_791_111_111_000,
                    quoteText: "旧引用但无原生ID"
                ),
                ChatMessage(
                    id: "srv_1002",
                    sender: "我",
                    side: .selfUser,
                    text: "确认，走 21:00 窗口",
                    timestampMs: 1_791_111_112_000,
                    sharedURL: "https://example.com/release",
                    replyToId: "srv_1001"
                ),
                ChatMessage(
                    id: "srv_1003",
                    sender: "Alice",
                    side: .peer,
                    text: "Alice 撤回了一条消息",
                    timestampMs: 1_791_111_113_000,
                    sharedURL: "https://example.com/should-not-emit",
                    replyToId: "srv_1001",
                    recalled: true
                ),
                ChatMessage(sender: "系统", side: .system, text: "--- gap ---", isGapMarker: true),
            ],
            exportedAt: Date(timeIntervalSince1970: 1_791_111_100)
        )

        let events = RawMemoryBridge.buildEvents(draft: draft, deviceID: "bench-mac")
        XCTAssertEqual(events.count, 3)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(["events": events]))

        // First message: normal active message, NO fabricated reply_to_id despite quoteText
        let ev0 = events[0]
        XCTAssertEqual(ev0["device_id"] as? String, "bench-mac")
        XCTAssertEqual(ev0["source"] as? String, "wechat")
        XCTAssertEqual(ev0["kind"] as? String, "message")
        let ctx0 = try XCTUnwrap(ev0["context"] as? [String: Any])
        XCTAssertEqual(ctx0["recalled"] as? Bool, false)
        XCTAssertEqual(ctx0["message_state"] as? String, "active")
        XCTAssertNil(ctx0["reply_to_id"])
        let prov0 = try XCTUnwrap(ev0["provenance"] as? [String: Any])
        let hash0 = try XCTUnwrap(prov0["content_hash"] as? String)
        XCTAssertEqual(hash0.count, 16)
        let priv0 = try XCTUnwrap(ev0["privacy"] as? [String: Any])
        XCTAssertEqual(priv0["tier"] as? String, "local_only")
        XCTAssertEqual(priv0["locked"] as? Bool, true)

        // Second message: explicit reply_to_id preserved & reflected in deterministic content_hash
        let ev1 = events[1]
        XCTAssertEqual(ev1["actor"] as? String, "self")
        XCTAssertEqual(ev1["device_id"] as? String, "bench-mac")
        let ctx1 = try XCTUnwrap(ev1["context"] as? [String: Any])
        XCTAssertEqual(ctx1["recalled"] as? Bool, false)
        XCTAssertEqual(ctx1["reply_to_id"] as? String, "srv_1001")
        let prov1 = try XCTUnwrap(ev1["provenance"] as? [String: Any])
        let hash1 = try XCTUnwrap(prov1["content_hash"] as? String)
        XCTAssertEqual(hash1.count, 16)
        XCTAssertNotEqual(hash0, hash1)
        let content1 = try XCTUnwrap(ev1["content"] as? [String: Any])
        XCTAssertEqual(content1["url"] as? String, "https://example.com/release")

        // Third message: recalled=true, message_state="recalled", suppresses url & reply_to_id, stays local_only locked
        let ev2 = events[2]
        let ctx2 = try XCTUnwrap(ev2["context"] as? [String: Any])
        XCTAssertEqual(ctx2["recalled"] as? Bool, true)
        XCTAssertEqual(ctx2["message_state"] as? String, "recalled")
        XCTAssertNil(ctx2["reply_to_id"])
        let content2 = try XCTUnwrap(ev2["content"] as? [String: Any])
        XCTAssertNil(content2["url"])
        let priv2 = try XCTUnwrap(ev2["privacy"] as? [String: Any])
        XCTAssertEqual(priv2["tier"] as? String, "local_only")
        XCTAssertEqual(priv2["locked"] as? Bool, true)

        // 4. Legacy ChatMessage JSON without replyToId/recalled decodes backwards-compatibly
        let legacyJSON = #"{"id":"msg_legacy","sender":"Alice","side":"peer","text":"hello","isGapMarker":false}"#
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, "msg_legacy")
        XCTAssertNil(decoded.replyToId)
        XCTAssertFalse(decoded.recalled)

        // 5. ClipboardAndFileParser extracts unambiguous replyToId from JSON exports and drops conflicting IDs
        let parser = ClipboardAndFileParser()
        let weflowJSON = """
        {
          "session": {"name": "研发群", "type": "group"},
          "messages": [
            {"serverId": "1001", "senderName": "Alice", "content": "原消息内容", "timestamp": 1791111111},
            {"serverId": "1002", "senderName": "Bob", "content": "同意方案", "timestamp": 1791111112, "referMsg": {"serverId": "1001", "senderName": "Alice", "content": "原消息内容"}},
            {"serverId": "1003", "senderName": "Bob", "content": "冲突引用", "timestamp": 1791111113, "replyToMessageId": "1001", "quoteId": "9999"}
          ]
        }
        """
        let tmpJSON = FileManager.default.temporaryDirectory.appendingPathComponent("wfa-bridge-schema-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpJSON) }
        try Data(weflowJSON.utf8).write(to: tmpJSON)
        let parsedDraft = try XCTUnwrap(try parser.parseFile(at: tmpJSON).first)
        XCTAssertEqual(parsedDraft.messages.count, 3)
        XCTAssertNil(parsedDraft.messages[0].replyToId)
        XCTAssertEqual(parsedDraft.messages[1].replyToId, "1001")
        XCTAssertNil(parsedDraft.messages[2].replyToId)
    }

    func testRecognizerBubblesAndPendingSenderOrder() {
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

    @MainActor
    func testNotificationBannerParsingAndAmbientPolicy() {
        // Group notification with [2条] prefix and sender colon
        let groupMsg = WeChatNotificationSensor.parseBannerLines([
            "微信",
            "产品需求群(18)",
            "[2条] Alice: 今晚十点前确认登录页改版",
            "现在",
        ])
        XCTAssertNotNil(groupMsg)
        XCTAssertEqual(groupMsg?.sessionTitle, "产品需求群")
        XCTAssertEqual(groupMsg?.isGroup, true)
        XCTAssertEqual(groupMsg?.sender, "Alice")
        XCTAssertEqual(groupMsg?.text, "今晚十点前确认登录页改版")

        // DM prose starting with "注意：" must stay a DM from the contact, not fake sender "注意"
        let dmProse = WeChatNotificationSensor.parseBannerLines([
            "微信",
            "张三",
            "注意：明天上午十点开会",
        ])
        XCTAssertNotNil(dmProse)
        XCTAssertEqual(dmProse?.isGroup, false)
        XCTAssertEqual(dmProse?.sender, "张三")
        XCTAssertEqual(dmProse?.text, "注意：明天上午十点开会")

        // Message body starting with "微信，" must not be dropped as an app label
        let wechatBody = WeChatNotificationSensor.parseBannerLines([
            "微信",
            "张三",
            "微信，刚才那个链接打不开",
        ])
        XCTAssertNotNil(wechatBody)
        XCTAssertEqual(wechatBody?.text, "微信，刚才那个链接打不开")

        // Masked lock-screen body must be ignored
        let masked = WeChatNotificationSensor.parseBannerLines([
            "微信",
            "张三",
            "你收到了一条消息",
        ])
        XCTAssertNil(masked)

        // Ambient policy: blacklist overrides all; whitelist restricts strictly
        var settings = AppSettings()
        settings.excludedTitles = ["家人群"]
        XCTAssertTrue(settings.allowsAmbientCapture(forTitle: "产品需求群"))
        XCTAssertFalse(settings.allowsAmbientCapture(forTitle: "家人群"))

        settings.captureScopeMode = .whitelistOnly
        settings.watchedTitles = ["产品需求群"]
        XCTAssertTrue(settings.allowsAmbientCapture(forTitle: "产品需求群(18)"))
        XCTAssertFalse(settings.allowsAmbientCapture(forTitle: "闲聊群"))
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

    func testCompactClipboardScopeSlicingAndCanonicalDates() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wfa-compact-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let cal = Calendar.current
        let refDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 23, minute: 0))!
        XCTAssertNil(MarkdownExporter.resolveCanonicalTimeLabel(nil, referenceDate: refDate))
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("昨天 14:20", referenceDate: refDate), "2026-12-18 14:20")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("14:35", referenceDate: refDate), "2026-12-19 14:35")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("下午 3:20", referenceDate: refDate), "2026-12-19 15:20")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("上午 9:05", referenceDate: refDate), "2026-12-19 09:05")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("晚上 12:15", referenceDate: refDate), "2026-12-19 00:15")

        let exporter = MarkdownExporter()
        let draft = ChatSessionDraft(
            title: "核心需求群",
            isGroup: true,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: "Bob", side: .peer, text: "昨天留下的旧需求", timeLabel: "2026-12-18 18:00"),
                ChatMessage(sender: "Alice", side: .peer, text: "联系 13800138000 对齐接口", timeLabel: "2026-12-19 14:00"),
                ChatMessage(sender: "我", side: .selfUser, text: "好的，直接丢给 Codex 写", timeLabel: "2026-12-19 14:05"),
            ]
        )

        let res = try exporter.export(draft: draft, to: root, redaction: .disabled, mergeExisting: false)
        // Today slice returns ONLY 2026-12-19 messages AND applies on-the-fly redaction!
        let todayPack = try XCTUnwrap(exporter.compactClipboardText(
            fromArchivedFile: res.summary.fileURL,
            scope: .today,
            redaction: .allEnabled,
            referenceDate: refDate
        ))
        XCTAssertEqual(todayPack.count, 2)
        XCTAssertFalse(todayPack.text.contains("昨天留下的旧需求"))
        XCTAssertTrue(todayPack.text.contains("Alice: 联系 [PHONE_1] 对齐接口"))
        XCTAssertTrue(todayPack.text.contains("我: 好的，直接丢给 Codex 写"))

        // Summary includes latestPreview for Quick Picker
        let listed = exporter.listExportedChats(in: root)
        XCTAssertEqual(listed.first?.latestPreview, "我: 好的，直接丢给 Codex 写")

        // Lossless loadDraft preserves timestamps & multiline text
        let loaded = try XCTUnwrap(exporter.loadDraft(fromArchivedFile: res.summary.fileURL))
        XCTAssertEqual(loaded.messages.count, 3)
        XCTAssertEqual(loaded.messages[0].timeLabel, "2026-12-18 18:00")

        // Verify .last7Days and .last50 scopes
        let longDraft = ChatSessionDraft(
            title: "长期项目讨论",
            isGroup: true,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: "Bob", side: .peer, text: "15 天前的旧消息", timeLabel: "2026-12-01 10:00"),
                ChatMessage(sender: "Alice", side: .peer, text: "3 天前的近期消息", timeLabel: "2026-12-16 11:00"),
            ] + (1...60).map { i in
                ChatMessage(sender: "Alice", side: .peer, text: "今日第 \(i) 条", timeLabel: String(format: "2026-12-19 14:%02d", i % 60))
            }
        )
        let longRes = try exporter.export(draft: longDraft, to: root, redaction: .disabled, mergeExisting: false)
        let last50Pack = try XCTUnwrap(exporter.compactClipboardText(
            fromArchivedFile: longRes.summary.fileURL,
            scope: .last50,
            redaction: .disabled,
            referenceDate: refDate
        ))
        XCTAssertEqual(last50Pack.count, 50)
        XCTAssertFalse(last50Pack.text.contains("15 天前的旧消息"))
        XCTAssertTrue(last50Pack.text.contains("今日第 60 条"))

        let last7dPack = try XCTUnwrap(exporter.compactClipboardText(
            fromArchivedFile: longRes.summary.fileURL,
            scope: .last7Days,
            redaction: .disabled,
            referenceDate: refDate
        ))
        XCTAssertEqual(last7dPack.count, 61)
        XCTAssertFalse(last7dPack.text.contains("15 天前的旧消息"))
        XCTAssertTrue(last7dPack.text.contains("3 天前的近期消息"))
    }

    func testUpgradeAwareMergePreventsQuadraticDuplicationAndCoordinatorBlocksResurrection() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wfa-coord-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let exporter = MarkdownExporter()
        // Initial OCR flush had a clipped message and generic "群成员" sender
        let flush1 = ChatSessionDraft(
            title: "研发同步群",
            isGroup: true,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "第一条完整消息说明需求范围", timeLabel: "2026-12-19 10:00"),
                ChatMessage(sender: "群成员", side: .peer, text: "接口文档放仓库根目录", timeLabel: "2026-12-19 10:01"),
            ]
        )
        _ = try exporter.export(draft: flush1, to: root, redaction: .disabled, mergeExisting: true)

        // Second OCR flush upgraded sender ("Bob"), unclipped bubble text, and appended 1 new message
        let flush2 = ChatSessionDraft(
            title: "研发同步群",
            isGroup: true,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "第一条完整消息说明需求范围", timeLabel: "2026-12-19 10:00"),
                ChatMessage(sender: "Bob", side: .peer, text: "统一约定一下：接口文档放仓库根目录", timeLabel: "2026-12-19 10:01"),
                ChatMessage(sender: "我", side: .selfUser, text: "收到，已经按这个落盘", timeLabel: "2026-12-19 10:02"),
            ]
        )
        let res2 = try exporter.export(draft: flush2, to: root, redaction: .disabled, mergeExisting: true)
        // Must NOT duplicate flush1; exact total is 3, newlyAdded is 1!
        XCTAssertEqual(res2.summary.messageCount, 3)
        XCTAssertEqual(res2.addedCount, 1)
        XCTAssertEqual(res2.newlyAddedMessages.count, 1)
        XCTAssertTrue(res2.markdown.contains("**Bob**: 统一约定一下：接口文档放仓库根目录"))

        // ArchiveCoordinator epoch guard: stale ambient write after delete MUST NOT resurrect file
        let coord = ArchiveCoordinator()
        var settings = AppSettings(exportDirectoryPath: root.path)
        let staleEpoch = await coord.currentEpoch(forTitle: "研发同步群")
        try await coord.deleteChat(title: "研发同步群", fileURL: res2.summary.fileURL, in: root)
        let resurrected = await coord.persistAmbient(draft: flush2, expectedEpoch: staleEpoch, settings: settings)
        XCTAssertNil(resurrected)
        XCTAssertFalse(fm.fileExists(atPath: res2.summary.fileURL.path))

        // Excluded slug also blocks new epochs
        settings.excludedTitles = ["研发同步群"]
        let freshEpoch = await coord.currentEpoch(forTitle: "研发同步群")
        let blocked = await coord.persistAmbient(draft: flush2, expectedEpoch: freshEpoch, settings: settings)
        XCTAssertNil(blocked)
    }
}
