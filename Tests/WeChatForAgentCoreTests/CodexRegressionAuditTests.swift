import AppKit
import CoreGraphics
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

final class CodexRegressionAuditTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-codex-qa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: 1. Corrupt settings remain fail-closed across consecutive loads / sibling processes

    func testSettingsStoreCorruptConfigRemainsFailClosedAcrossConsecutiveLoads() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsURL = dir.appendingPathComponent("settings.json")
        try Data("{corrupt json!!!".utf8).write(to: settingsURL)

        let store1 = SettingsStore(fileURL: settingsURL)
        let first = store1.load()
        XCTAssertTrue(first.defaultRedaction.enabled)
        XCTAssertFalse(first.ambientEnabled)
        XCTAssertFalse(first.clipboardAutoWatchEnabled)

        // Second process / second launch MUST remain strictly fail-closed!
        let store2 = SettingsStore(fileURL: settingsURL)
        let second = store2.load()
        XCTAssertTrue(second.defaultRedaction.enabled)
        XCTAssertFalse(second.ambientEnabled)
        XCTAssertFalse(second.clipboardAutoWatchEnabled)

        // Even if the persisted fail-closed settings.json were removed while sentinel exists, stay fail-closed.
        try? FileManager.default.removeItem(at: settingsURL)
        let third = SettingsStore(fileURL: settingsURL).load()
        XCTAssertTrue(third.defaultRedaction.enabled)
        XCTAssertFalse(third.ambientEnabled)

        // Explicit save clears the corrupt sentinel and restores user's chosen config.
        var recovered = AppSettings()
        recovered.ambientEnabled = true
        try store1.save(recovered)
        XCTAssertTrue(SettingsStore(fileURL: settingsURL).load().ambientEnabled)
    }

    // MARK: 2. Malformed bullet markers never crash Swift Range across listing / reading / searching

    func testMalformedSenderMarkerNeverCrashesParsingOrRepositorySearch() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let chatsDir = dir.appendingPathComponent("chats", isDirectory: true)
        try FileManager.default.createDirectory(at: chatsDir, withIntermediateDirectories: true)

        let badMD = """
        ---
        title: "Broken"
        chat_type: dm
        source: ambient_ocr
        ---

        ### 2026-12-22 01:00
        - **: malformed empty sender with overlapping marker
        - **:
        - **Alice**: valid surviving message
        """
        let badURL = chatsDir.appendingPathComponent("broken.md")
        try badMD.write(to: badURL, atomically: true, encoding: .utf8)

        let exporter = MarkdownExporter()
        let chats = exporter.listExportedChats(in: dir)
        XCTAssertEqual(chats.count, 1)
        let latest = exporter.loadLatestMessage(fromArchivedFile: badURL)
        XCTAssertEqual(latest?.sender, "Alice")
        XCTAssertEqual(latest?.text, "valid surviving message")

        let draft = exporter.loadDraft(fromArchivedFile: badURL)
        XCTAssertEqual(draft?.messages.count, 1)
        XCTAssertEqual(draft?.messages.first?.text, "valid surviving message")

        var settings = AppSettings()
        settings.exportDirectoryPath = dir.path
        settings.rawMemoryHubEnabled = false
        let repo = UnifiedWeChatRepository()
        let hits = repo.search(query: "surviving", settings: settings)
        XCTAssertEqual(hits.count, 1)
    }

    // MARK: 3. Distinct redacted email titles never merge into one file; exact lookup never substring-matches

    func testDistinctRedactedTitlesStayIsolatedAndExactLookupRejectsSubstrings() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exporter = MarkdownExporter()

        let draftA = ChatSessionDraft(
            title: "alice@example.com",
            isGroup: false,
            source: .ambientOCR,
            messages: [ChatMessage(sender: "Alice", side: .peer, text: "来自 A 的消息", timeLabel: "2026-12-22 01:00")]
        )
        let draftB = ChatSessionDraft(
            title: "bob@example.com",
            isGroup: false,
            source: .ambientOCR,
            messages: [ChatMessage(sender: "Bob", side: .peer, text: "来自 B 的消息", timeLabel: "2026-12-22 01:05")]
        )

        let resA = try exporter.export(draft: draftA, to: dir, redaction: .allEnabled, mergeExisting: true)
        let resB = try exporter.export(draft: draftB, to: dir, redaction: .allEnabled, mergeExisting: true)

        XCTAssertNotEqual(resA.summary.fileURL.path, resB.summary.fileURL.path, "Two distinct redacted email chats MUST NOT collapse into one file")
        XCTAssertNotEqual(resA.summary.sessionKey, resB.summary.sessionKey)
        XCTAssertEqual(resA.summary.messageCount, 1)
        XCTAssertEqual(resB.summary.messageCount, 1)

        // Exact lookup must never match `"项目"` against `"项目组"`
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "项目组",
                isGroup: true,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "Carol", side: .peer, text: "讨论排期", timeLabel: "2026-12-22 01:10")]
            ),
            to: dir,
            redaction: .disabled,
            mergeExisting: true
        )
        var settings = AppSettings()
        settings.exportDirectoryPath = dir.path
        settings.rawMemoryHubEnabled = false
        let repo = UnifiedWeChatRepository()
        XCTAssertNil(repo.findSessionExact(matchingTitle: "项目", settings: settings))
        XCTAssertEqual(repo.findSessionExact(matchingTitle: "项目组", settings: settings)?.title, "项目组")
    }

    // MARK: 4. Date scopes (.today / .last7Days) return empty instead of stale fallback

    func testDateScopesNeverFallBackToStaleHistory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let oldMsgs = [
            ChatMessage(sender: "Alice", side: .peer, text: "十天前的旧记录", timeLabel: "2026-12-01 10:00"),
            ChatMessage(sender: "我", side: .selfUser, text: "无时间戳的老消息", timeLabel: nil),
        ]
        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 22; comps.hour = 12; comps.minute = 0
        let refDate = Calendar.current.date(from: comps)!

        XCTAssertTrue(MarkdownExporter.filterMessagesByScope(.today, messages: oldMsgs, referenceDate: refDate).isEmpty)
        XCTAssertTrue(MarkdownExporter.filterMessagesByScope(.last7Days, messages: oldMsgs, referenceDate: refDate).isEmpty)

        let exporter = MarkdownExporter()
        let res = try exporter.export(
            draft: ChatSessionDraft(title: "旧项目群", isGroup: true, source: .ambientOCR, messages: oldMsgs),
            to: dir,
            redaction: .disabled,
            mergeExisting: true
        )
        var settings = AppSettings()
        settings.exportDirectoryPath = dir.path
        settings.rawMemoryHubEnabled = false
        let repo = UnifiedWeChatRepository()
        XCTAssertTrue(repo.loadMessages(for: res.summary, settings: settings, scope: .today).isEmpty)
        XCTAssertTrue(repo.loadMessages(for: res.summary, settings: settings, scope: .last7Days).isEmpty)
    }

    // MARK: 5. Tightening redaction categories invalidates reuse of partially redacted archive

    func testRedactionCategoryUpgradeRejectsReuseOfPartiallyRedactedFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exporter = MarkdownExporter()

        let phoneOnly = RedactionOptions(
            enabled: true,
            redactPhone: true,
            redactEmail: false,
            redactIDCard: false,
            redactBankCard: false,
            redactAPIKeys: false
        )
        let draft = ChatSessionDraft(
            title: "客户沟通",
            isGroup: false,
            source: .ambientOCR,
            messages: [ChatMessage(sender: "Alice", side: .peer, text: "电话 13800138000 邮箱 test@example.com", timeLabel: "2026-12-22 01:00")]
        )
        let res = try exporter.export(draft: draft, to: dir, redaction: phoneOnly, mergeExisting: true)
        let reloaded = try XCTUnwrap(exporter.listExportedChats(in: dir).first)

        XCTAssertTrue(res.summary.satisfiesRedaction(phoneOnly))
        XCTAssertTrue(reloaded.satisfiesRedaction(phoneOnly))
        XCTAssertFalse(reloaded.satisfiesRedaction(.allEnabled), "Archive redacted for phone-only MUST NOT satisfy email redaction")
    }

    // MARK: 6. Merge preserves distinct timestamps, Step 5 anchor order, conflicting URLs & gap boundaries

    func testMergeInvariantsTimestampsAnchorsURLsAndGaps() throws {
        // 1) Distinct comparable timestamps with identical reply text stay distinct & ordered
        let existing = [
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-22 10:00"),
        ]
        let incoming = [
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-22 11:00"),
        ]
        let merged = MarkdownExporter.mergeChronologicalMessages(stored: existing, fresh: incoming, redaction: .disabled)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.map(\.timeLabel), ["2026-12-22 10:00", "2026-12-22 11:00"])

        // 2) Step 5 unstamped message sandwiched between matched anchors A and B lands between A and B!
        let storedABC = [
            ChatMessage(sender: "Alice", side: .peer, text: "第一条锚点消息内容", timeLabel: "2026-12-22 10:00"),
            ChatMessage(sender: "Bob", side: .peer, text: "第二条锚点消息内容", timeLabel: "2026-12-22 10:05"),
            ChatMessage(sender: "Carol", side: .peer, text: "第三条锚点消息内容", timeLabel: "2026-12-22 10:10"),
        ]
        let incomingWithMid = [
            ChatMessage(sender: "Alice", side: .peer, text: "第一条锚点消息内容", timeLabel: "2026-12-22 10:00"),
            ChatMessage(sender: "Dave", side: .peer, text: "中间插入的无时间消息", timeLabel: nil),
            ChatMessage(sender: "Bob", side: .peer, text: "第二条锚点消息内容", timeLabel: "2026-12-22 10:05"),
        ]
        let placed = MarkdownExporter.mergeChronologicalMessages(stored: storedABC, fresh: incomingWithMid, redaction: .disabled)
        XCTAssertEqual(
            placed.map(\.text),
            ["第一条锚点消息内容", "中间插入的无时间消息", "第二条锚点消息内容", "第三条锚点消息内容"]
        )

        // 3) Conflicting sharedURLs on same-title cards must NEVER merge into one!
        let cardA = ChatMessage(sender: "Alice", side: .peer, text: "每周精选文章\nhttps://a.example.com/1", timeLabel: "2026-12-22 10:00", sharedURL: "https://a.example.com/1")
        let cardB = ChatMessage(sender: "Alice", side: .peer, text: "每周精选文章\nhttps://b.example.com/2", timeLabel: "2026-12-22 10:00", sharedURL: "https://b.example.com/2")
        let cardMerged = MarkdownExporter.mergeChronologicalMessages(stored: [cardA], fresh: [cardB], redaction: .disabled)
        XCTAssertEqual(cardMerged.count, 2)
        XCTAssertEqual(Set(cardMerged.compactMap(\.sharedURL)), ["https://a.example.com/1", "https://b.example.com/2"])

        // 4) Gap marker breaks contiguous scope satisfaction: 15 + gap + 15 != 30 contiguous!
        var split30: [ChatMessage] = (1...15).map { ChatMessage(sender: "Alice", side: .peer, text: "早段消息_\($0)") }
        split30.append(ChatMessage(sender: "系统", side: .system, text: "省略部分消息", isGapMarker: true))
        split30.append(contentsOf: (16...30).map { ChatMessage(sender: "Alice", side: .peer, text: "晚段消息_\($0)") })
        XCTAssertFalse(AmbientWeChatCollector.isScopeSatisfied(scope: .last30, messages: split30))
    }

    // MARK: 7. UnifiedWeChatRepository preserves same-batch repeats, distinct senders & leading nil-time order

    func testRepositoryPreservesSameBatchRepeatsSendersAndLeadingUnstampedOrder() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exporter = MarkdownExporter()
        let msgs = [
            ChatMessage(sender: "Alice", side: .peer, text: "先发一条无时间开场白", timeLabel: nil),
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-22 01:00"),
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-22 01:00"),
            ChatMessage(sender: "Bob", side: .peer, text: "收到", timeLabel: "2026-12-22 01:00"),
        ]
        let res = try exporter.export(
            draft: ChatSessionDraft(title: "测试群", isGroup: true, source: .ambientOCR, messages: msgs),
            to: dir,
            redaction: .disabled,
            mergeExisting: true
        )
        var settings = AppSettings()
        settings.exportDirectoryPath = dir.path
        settings.rawMemoryHubEnabled = false
        let repo = UnifiedWeChatRepository()

        let all = repo.loadMessages(for: res.summary, settings: settings, scope: .all)
        XCTAssertEqual(all.count, 4, "Same-source repeated replies and distinct senders must all be preserved")
        let last1 = repo.loadMessages(for: res.summary, settings: settings, scope: .all, limit: 1)
        XCTAssertEqual(last1.first?.sender, "Bob")
        XCTAssertEqual(last1.first?.text, "收到")

        let hits = repo.search(query: "收到", settings: settings)
        XCTAssertEqual(Set(hits.map(\.match.sender)), ["Alice", "Bob"])
    }

    // MARK: 8. Color-aware shift-tolerant header fingerprint rejects empty & separates subtle emojis

    func testHeaderFingerprintRejectsEmptyAndSeparatesSubtleEmojisWithShiftTolerance() throws {
        XCTAssertFalse(WeChatFrameRecognizer.headerFingerprintsMatch([], []))

        func renderHeader(emoji: String, width: Int, height: Int, xOffset: CGFloat = 0) -> CGImage {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: width * 4,
                bitsPerPixel: 32
            )!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            let scale = CGFloat(width) / 1440.0
            let fontSize = 18.0 * scale
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize)]
            // Draw emoji inside WeChat's real top header bar (top ~6.5% of window height, left of chat pane).
            let drawX = CGFloat(width) * 0.27 + xOffset * scale
            let drawY = CGFloat(height) - 44.0 * scale
            NSAttributedString(string: emoji, attributes: attrs).draw(at: NSPoint(x: drawX, y: drawY))
            NSGraphicsContext.restoreGraphicsState()
            return rep.cgImage!
        }

        let rec = WeChatFrameRecognizer()
        for (w, h) in [(1440, 900), (2880, 1800)] {
            let imgSmile = renderHeader(emoji: "🙂", width: w, height: h, xOffset: 0)
            let imgSmileShifted = renderHeader(emoji: "🙂", width: w, height: h, xOffset: 2)
            let imgWink = renderHeader(emoji: "😉", width: w, height: h, xOffset: 0)

            let fpSmile = rec.computeHeaderFingerprint(cgImage: imgSmile, paneLeft: 0.25, paneRight: 1.0, headerBottom: 0.075)
            let fpSmileShifted = rec.computeHeaderFingerprint(cgImage: imgSmileShifted, paneLeft: 0.25, paneRight: 1.0, headerBottom: 0.075)
            let fpWink = rec.computeHeaderFingerprint(cgImage: imgWink, paneLeft: 0.25, paneRight: 1.0, headerBottom: 0.075)

            XCTAssertEqual(fpSmile.first, 1, "Foreground emoji bbox must be detected at \(w)x\(h)")
            XCTAssertTrue(WeChatFrameRecognizer.headerFingerprintsMatch(fpSmile, fpSmileShifted), "2pt horizontal jitter on same emoji must match at \(w)x\(h)")
            XCTAssertFalse(WeChatFrameRecognizer.headerFingerprintsMatch(fpSmile, fpWink), "Subtle emoji switch 🙂 -> 😉 must be detected at \(w)x\(h)")
        }
    }

    // MARK: 9. Late-callback quarantine & cancelled buffered await

    @MainActor
    func testRichMediaLateCallbackQuarantineAndCancelledBuffer() async {
        let receiver = RichMediaLinkReceiver()
        let token = receiver.armCaptureWindow()
        receiver.handleIncomingURLs([URL(string: "https://example.com/card-a")!])
        // Cancelled caller MUST NOT consume the buffered URL
        let cancelled = await receiver.awaitArmedURL(token: token, timeoutNanoseconds: 200_000_000, shouldCancel: { true })
        XCTAssertNil(cancelled)

        receiver.suppressManualDelivery(forNanoseconds: 500_000_000)
        XCTAssertTrue(receiver.isInLateCallbackQuarantine)
    }

    // MARK: 10. Stale epoch rejection, attachment path PII redaction, and INDEX.md self-heal

    func testStaleEpochRejectionAttachmentRedactionAndIndexSelfHeal() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let coord = ArchiveCoordinator()
        let draft = ChatSessionDraft(
            title: "研发讨论",
            isGroup: true,
            source: .ambientOCR,
            messages: [ChatMessage(sender: "Alice", side: .peer, text: "同步进度", timeLabel: "2026-12-22 01:00")]
        )
        let ep = await coord.currentEpoch(forTitle: draft.title)
        _ = await coord.invalidate(title: draft.title)
        do {
            _ = try await coord.exportExplicit(
                draft: draft,
                to: dir,
                redaction: .disabled,
                mergeExisting: true,
                pushRawMemory: false,
                rawMemoryEndpoint: "",
                expectedEpoch: ep
            )
            XCTFail("Expected staleSessionEpoch error")
        } catch {
            // Expected
        }

        // INDEX.md self-heal when missing on identical re-export
        let exporter = MarkdownExporter()
        _ = try exporter.export(draft: draft, to: dir, redaction: .disabled, mergeExisting: true)
        let indexURL = dir.appendingPathComponent("INDEX.md")
        try FileManager.default.removeItem(at: indexURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: indexURL.path))
        _ = try exporter.export(draft: draft, to: dir, redaction: .disabled, mergeExisting: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexURL.path), "Missing INDEX.md must self-heal on re-export")

        // Attachment path containing phone PII must be masked when redaction is enabled
        let piiAttachment = dir.appendingPathComponent("report_13800138000.pdf")
        let bundle = CodexDeliveryHelper.formatClipboardBundle(
            title: "客户沟通",
            messages: [ChatMessage(sender: "Alice", side: .peer, text: "见附件")],
            attachments: [piiAttachment],
            redaction: .allEnabled
        )
        XCTAssertFalse(bundle.text.contains("13800138000"), "Redacted bundle must not leak PII inside attachment filenames")
    }

    // MARK: 11. Concurrent corrupt-settings recovery, redacted-key repository isolation, unified exclusion/epoch & P1 invariants

    func testConcurrentCorruptSettingsZeroPermissiveRaceAndRedactedSessionIsolation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // A) 64 concurrent loads on a corrupt settings.json MUST produce 0 permissive fallbacks!
        let settingsURL = dir.appendingPathComponent("settings.json")
        try Data("{corrupt".utf8).write(to: settingsURL)
        let results: [AppSettings] = await withTaskGroup(of: AppSettings.self) { group in
            for _ in 0..<64 {
                group.addTask {
                    SettingsStore(fileURL: settingsURL).load()
                }
            }
            var out: [AppSettings] = []
            for await r in group { out.append(r) }
            return out
        }
        XCTAssertEqual(results.count, 64)
        for s in results {
            XCTAssertTrue(s.defaultRedaction.enabled, "Concurrent corrupt load MUST never drop to unredacted default")
            XCTAssertFalse(s.ambientEnabled, "Concurrent corrupt load MUST never enable ambient capture")
        }

        // B) Two redacted email archives MUST remain completely isolated in UnifiedWeChatRepository
        let archiveDir = dir.appendingPathComponent("archive", isDirectory: true)
        let exporter = MarkdownExporter()
        let resA = try exporter.export(
            draft: ChatSessionDraft(
                title: "alice@example.com",
                isGroup: false,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "Alice", side: .peer, text: "A 独有消息", timeLabel: "2026-12-22 01:00")]
            ),
            to: archiveDir,
            redaction: .allEnabled,
            mergeExisting: true
        )
        let resB = try exporter.export(
            draft: ChatSessionDraft(
                title: "bob@example.com",
                isGroup: false,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "Bob", side: .peer, text: "B 独有消息", timeLabel: "2026-12-22 01:05")]
            ),
            to: archiveDir,
            redaction: .allEnabled,
            mergeExisting: true
        )
        var repoSettings = AppSettings()
        repoSettings.exportDirectoryPath = archiveDir.path
        repoSettings.rawMemoryHubEnabled = false
        let repo = UnifiedWeChatRepository()
        let sessions = repo.listSessions(settings: repoSettings)
        XCTAssertEqual(sessions.count, 2, "Distinct sessionKey redacted archives MUST NOT merge in listSessions")
        let msgsA = repo.loadMessages(for: resA.summary, settings: repoSettings, scope: .all)
        let msgsB = repo.loadMessages(for: resB.summary, settings: repoSettings, scope: .all)
        XCTAssertEqual(msgsA.map(\.text), ["A 独有消息"])
        XCTAssertEqual(msgsB.map(\.text), ["B 独有消息"])
        XCTAssertEqual(repo.findSessionExact(matchingTitle: "alice@example.com", settings: repoSettings)?.sessionKey, resA.summary.sessionKey)

        // C) Re-saving an already-redacted file via loadDraft keeps the same sessionKey & file (no fork!)
        let loadedA = try XCTUnwrap(exporter.loadDraft(fromArchivedFile: resA.summary.fileURL))
        let resAResaved = try exporter.export(draft: loadedA, to: archiveDir, redaction: .allEnabled, mergeExisting: true)
        XCTAssertEqual(resAResaved.summary.fileURL.path, resA.summary.fileURL.path)
        XCTAssertEqual(repo.listSessions(settings: repoSettings).count, 2)

        // D) Excluding & invalidating redacted summary blocks raw title epoch AND allowsAmbientCapture!
        let coord = ArchiveCoordinator()
        let rawEpochBefore = await coord.currentEpoch(forTitle: "alice@example.com")
        _ = await coord.invalidate(title: resA.summary.title, sessionKey: resA.summary.sessionKey)
        let rawEpochAfter = await coord.currentEpoch(forTitle: "alice@example.com")
        XCTAssertGreaterThan(rawEpochAfter, rawEpochBefore, "Invalidating redacted sessionKey MUST advance raw title epoch")
        repoSettings.ambientEnabled = true
        repoSettings.excludedSessionKeys = [try XCTUnwrap(resA.summary.sessionKey)]
        XCTAssertFalse(repoSettings.allowsAmbientCapture(forTitle: "alice@example.com"))
        XCTAssertTrue(repoSettings.allowsAmbientCapture(forTitle: "bob@example.com"))

        // E) moveToTrash confinement rejects path traversal outside chats/
        let outsideFile = dir.appendingPathComponent("outside.md")
        try Data("keep".utf8).write(to: outsideFile)
        do {
            try await coord.deleteChat(title: "outside", fileURL: outsideFile, in: archiveDir, moveToTrash: true)
            XCTFail("Expected invalidTargetPath for file outside chats/")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
        }

        // F) Step 4b preserves 2 consecutive identical replies in same minute; --since excludes undated; search returns all 3 hits
        let twoSame = [
            ChatMessage(sender: "Alice", side: .peer, text: "背景消息", timeLabel: "2026-12-22 10:00"),
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-22 10:00"),
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-22 10:00"),
        ]
        let backfillOne = [
            ChatMessage(sender: "Alice", side: .peer, text: "更早的回溯消息", timeLabel: "2026-12-22 09:55"),
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-22 10:00"),
        ]
        let mergedTwo = MarkdownExporter.mergeChronologicalMessages(stored: twoSame, fresh: backfillOne, redaction: .disabled)
        XCTAssertEqual(mergedTwo.filter { $0.text == "收到" }.count, 2, "Step 4b must NOT collapse 2 identical replies in the same minute into 1")

        let undatedDir = dir.appendingPathComponent("since-test", isDirectory: true)
        let sinceRes = try exporter.export(
            draft: ChatSessionDraft(
                title: "群聊测试",
                isGroup: true,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "无时间老消息", timeLabel: nil),
                    ChatMessage(sender: "Alice", side: .peer, text: "同句", timeLabel: "2026-12-22 01:00"),
                    ChatMessage(sender: "Alice", side: .peer, text: "同句", timeLabel: "2026-12-22 01:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "同句", timeLabel: "2026-12-22 01:00"),
                ]
            ),
            to: undatedDir,
            redaction: .disabled,
            mergeExisting: true
        )
        var sinceSettings = AppSettings()
        sinceSettings.exportDirectoryPath = undatedDir.path
        sinceSettings.rawMemoryHubEnabled = false
        let loadedSince = repo.loadMessages(for: sinceRes.summary, settings: sinceSettings, scope: .all, sinceDays: 7)
        XCTAssertFalse(loadedSince.contains { $0.text == "无时间老消息" }, "--since must not leak undated rows")
        let searchedSince = repo.search(query: "无时间老消息", sinceDays: 7, settings: sinceSettings)
        XCTAssertTrue(searchedSince.isEmpty, "search --since must not leak undated rows")
        let searchAll3 = repo.search(query: "同句", settings: sinceSettings)
        XCTAssertEqual(searchAll3.count, 3, "search must preserve all 3 same-file occurrences matching read count")

        // G) Unbridged gap markers survive merge & markdown round-trip without letting post-gap messages inherit old timestamps
        let gappedFresh = [
            ChatMessage(sender: "Alice", side: .peer, text: "旧日期消息", timeLabel: "2026-12-10 09:00"),
            ChatMessage(sender: "系统", side: .system, text: "此处跳过部分未滚动到的消息", isGapMarker: true),
            ChatMessage(sender: "Bob", side: .peer, text: "跳滚后的无时间消息", timeLabel: nil),
        ]
        let gapMergedFirst = MarkdownExporter.mergeChronologicalMessages(stored: [], fresh: gappedFresh, redaction: .disabled)
        XCTAssertTrue(gapMergedFirst.contains(where: \.isGapMarker), "First merge must preserve unbridged gap marker")
        let gapContinuation = [
            ChatMessage(sender: "Bob", side: .peer, text: "跳滚后的无时间消息", timeLabel: nil),
            ChatMessage(sender: "Alice", side: .peer, text: "最新回复", timeLabel: "2026-12-22 10:30"),
        ]
        let gapMergedSecond = MarkdownExporter.mergeChronologicalMessages(stored: gapMergedFirst, fresh: gapContinuation, redaction: .disabled)
        XCTAssertTrue(gapMergedSecond.contains(where: \.isGapMarker), "Subsequent non-bridging merge must preserve unbridged gap marker")
        let gapExportDir = dir.appendingPathComponent("gap-roundtrip", isDirectory: true)
        let gapExport = try exporter.export(
            draft: ChatSessionDraft(title: "断层会话", isGroup: false, source: .ambientOCR, messages: gapMergedSecond),
            to: gapExportDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedGap = try XCTUnwrap(exporter.loadDraft(fromArchivedFile: gapExport.summary.fileURL))
        XCTAssertTrue(reloadedGap.messages.contains(where: \.isGapMarker), "Archived markdown must preserve gap marker on disk")
        let postGapMsg = try XCTUnwrap(reloadedGap.messages.first(where: { $0.text == "跳滚后的无时间消息" }))
        XCTAssertNil(postGapMsg.timeLabel, "Post-gap unstamped message must NEVER inherit the pre-gap 2026-12-10 timestamp")
    }

    // MARK: 12. Round-3 Codex QA & UI fixes: redacted delete-only cache eviction, zero fallback backups,
    //           keyed global search parity, raw --chat filter, unmounted-source guard, symlink trash guard,
    //           and O(N+M) identical-text gap preservation
    @MainActor
    func testRound3RedactedCacheEvictionSearchParityCorruptBackupDedupAndSymlinkTrashGuard() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exporter = MarkdownExporter()
        let repo = UnifiedWeChatRepository()

        // A) Concurrent corrupt settings recovery produces AT MOST 1 backup and ZERO fallback-content backups
        let cfgDir = dir.appendingPathComponent("cfg-r3", isDirectory: true)
        try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let cfgURL = cfgDir.appendingPathComponent("settings.json")
        let corruptPayload = Data("{broken-round3-json".utf8)
        try corruptPayload.write(to: cfgURL)
        await withTaskGroup(of: AppSettings.self) { group in
            for _ in 0..<48 {
                group.addTask {
                    SettingsStore(fileURL: cfgURL).load()
                }
            }
            for await loaded in group {
                XCTAssertTrue(loaded.defaultRedaction.enabled)
                XCTAssertFalse(loaded.ambientEnabled)
            }
        }
        let backups = try FileManager.default.contentsOfDirectory(atPath: cfgDir.path)
            .filter { $0.hasPrefix("settings.json.corrupt-") }
        XCTAssertEqual(backups.count, 1, "Concurrent corrupt recovery must produce at most 1 backup per unique corrupt payload")
        let savedBackup = try Data(contentsOf: cfgDir.appendingPathComponent(backups[0]))
        XCTAssertEqual(savedBackup, corruptPayload, "Backup must hold original corrupt bytes, NEVER fallback JSON")

        // B) Delete-only redacted session evicts collector stitcher cache by canonical sessionKey (no deleted-row resurrection)
        let archiveDir = dir.appendingPathComponent("redacted-cache", isDirectory: true)
        let coord = ArchiveCoordinator()
        var liveSettings = AppSettings()
        liveSettings.exportDirectoryPath = archiveDir.path
        liveSettings.defaultRedaction = .allEnabled
        liveSettings.ambientEnabled = true
        liveSettings.ambientOCREnabled = true
        liveSettings.rawMemoryHubEnabled = false

        let collector = AmbientWeChatCollector(coordinator: coord, settingsProvider: { liveSettings })
        let rawTitle = "delete-cache-probe@example.com"
        // Populate live collector stitcher cache with an initial raw-title frame:
        let frame1 = RecognizedChatFrame(
            title: rawTitle,
            isGroup: false,
            bubbles: [CapturedBubble(side: .peer, senderLabel: rawTitle, text: "已删除的历史旧消息", timeLabel: "2026-12-22 01:00")],
            paneLeft: 0.3,
            paneRight: 0.95,
            inputFloor: 0.85,
            frameHash: "h1"
        )
        collector.ingestRecognizedOCRFrame(frame1, settings: liveSettings)
        let cachedBeforeDelete = collector.sessionStitcher(forTitle: rawTitle)
            .buildDraft(source: .ambientOCR, fallbackTitle: rawTitle)
            .messages.map(\.text)
        XCTAssertEqual(cachedBeforeDelete, ["已删除的历史旧消息"])

        let firstDraft = ChatSessionDraft(
            title: rawTitle,
            isGroup: false,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: rawTitle, side: .peer, text: "已删除的历史旧消息", timeLabel: "2026-12-22 01:00")
            ]
        )
        let exported = try await coord.exportExplicit(
            draft: firstDraft,
            to: archiveDir,
            redaction: .allEnabled,
            mergeExisting: true,
            pushRawMemory: false,
            rawMemoryEndpoint: ""
        )
        let summary = exported.summary
        let sk = try XCTUnwrap(summary.sessionKey)
        XCTAssertEqual(summary.title, "[EMAIL_1]")
        // Delete using redacted display title + sessionKey (the exact AppState.deleteChat path):
        collector.forgetSession(title: summary.title, sessionKey: sk)
        try await coord.deleteChat(
            title: summary.title,
            fileURL: summary.fileURL,
            in: archiveDir,
            sessionKey: sk,
            moveToTrash: true
        )
        let epochAfterDelete = await coord.currentEpoch(forTitle: rawTitle)
        XCTAssertEqual(epochAfterDelete, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: summary.fileURL.path))

        // Ingest a fresh frame for the same raw title AFTER redacted deletion -> deleted row MUST NOT return!
        let frame2 = RecognizedChatFrame(
            title: rawTitle,
            isGroup: false,
            bubbles: [CapturedBubble(side: .peer, senderLabel: rawTitle, text: "删除后的全新消息", timeLabel: "2026-12-22 01:05")],
            paneLeft: 0.3,
            paneRight: 0.95,
            inputFloor: 0.85,
            frameHash: "h2"
        )
        collector.ingestRecognizedOCRFrame(frame2, settings: liveSettings)
        let cachedAfterFreshFrame = collector.sessionStitcher(forTitle: rawTitle)
            .buildDraft(source: .ambientOCR, fallbackTitle: rawTitle)
            .messages.map(\.text)
        XCTAssertEqual(cachedAfterFreshFrame, ["删除后的全新消息"], "Evicted redacted collector cache must NEVER resurrect deleted rows")

        // C) Two distinct keyed redacted archives with identical same-minute replies yield 2 global search hits
        //    AND raw `--chat` filter matches the corresponding redacted archive!
        let searchDir = dir.appendingPathComponent("keyed-search", isDirectory: true)
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "alpha@example.com",
                isGroup: false,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "我", side: .selfUser, text: "同意方案", timeLabel: "2026-12-22 02:00")]
            ),
            to: searchDir,
            redaction: .allEnabled,
            mergeExisting: true
        )
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "beta@example.com",
                isGroup: false,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "我", side: .selfUser, text: "同意方案", timeLabel: "2026-12-22 02:00")]
            ),
            to: searchDir,
            redaction: .allEnabled,
            mergeExisting: true
        )
        var searchSettings = AppSettings()
        searchSettings.exportDirectoryPath = searchDir.path
        searchSettings.rawMemoryHubEnabled = false
        let globalHits = repo.search(query: "同意方案", settings: searchSettings)
        XCTAssertEqual(globalHits.count, 2, "Two distinct keyed redacted archives with same-minute identical text must yield 2 search hits")
        let alphaOnly = repo.search(query: "同意方案", chatFilter: "alpha@example.com", settings: searchSettings)
        XCTAssertEqual(alphaOnly.count, 1, "Raw --chat filter must match redacted archive via canonical sessionKey")
        XCTAssertEqual(alphaOnly.first?.sessionKey, MarkdownExporter.computeSessionKey(forRawTitle: "alpha@example.com"))

        // D) Unmounted external source row returns empty in loadMessages
        let extDir = dir.appendingPathComponent("ext-mounted", isDirectory: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let extFile = extDir.appendingPathComponent("外接群.md")
        try "# 外接群\n- **Alice**: 外部机密消息\n".write(to: extFile, atomically: true, encoding: .utf8)
        let staleExtSummary = ExportedChatSummary(
            title: "外接群",
            fileURL: extFile,
            relativePath: "外接群.md",
            messageCount: 1,
            source: .fileImport,
            isGroup: false,
            redacted: false,
            exportedAt: Date(),
            dateRange: nil,
            origin: .externalFolder
        )
        var unmountedSettings = AppSettings()
        unmountedSettings.exportDirectoryPath = dir.appendingPathComponent("empty-export", isDirectory: true).path
        unmountedSettings.rawMemoryHubEnabled = false
        unmountedSettings.externalSourceDirs = []
        XCTAssertTrue(
            repo.loadMessages(for: staleExtSummary, settings: unmountedSettings, scope: .all).isEmpty,
            "Unmounted external source row must NOT be readable after directory is unmounted"
        )

        // E) Symlink `evil.md -> chats/secret.txt` is rejected by deleteChat(moveToTrash: true)
        let symRoot = dir.appendingPathComponent("sym-trash", isDirectory: true)
        let symChats = symRoot.appendingPathComponent("chats", isDirectory: true)
        try FileManager.default.createDirectory(at: symChats, withIntermediateDirectories: true)
        let secretTxt = symChats.appendingPathComponent("secret.txt")
        try Data("do-not-trash".utf8).write(to: secretTxt)
        let evilLink = symChats.appendingPathComponent("evil.md")
        try FileManager.default.createSymbolicLink(at: evilLink, withDestinationURL: secretTxt)
        do {
            try await coord.deleteChat(title: "evil", fileURL: evilLink, in: symRoot, moveToTrash: true)
            XCTFail("Expected symlink trash target to be rejected")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: secretTxt.path))
        }

        // F) Adjacent identical-text messages across an unbridged gap preserve the gap boundary
        let dupAcrossGap = [
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-10 09:00"),
            ChatMessage(sender: "系统", side: .system, text: "此处跳过部分消息", isGapMarker: true),
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: nil),
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: nil),
        ]
        let nextMsg = [
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: nil),
            ChatMessage(sender: "Bob", side: .peer, text: "继续讨论", timeLabel: "2026-12-22 11:00"),
        ]
        let mergedDupGap = MarkdownExporter.mergeChronologicalMessages(stored: dupAcrossGap, fresh: nextMsg, redaction: .disabled)
        XCTAssertTrue(
            mergedDupGap.contains(where: \.isGapMarker),
            "Identical adjacent post-gap messages in the same list must NOT erase the earlier unbridged gap"
        )
    }

    // MARK: 13. Round-4 in-flight passive OCR completion after redacted delete (both hint & nil-hint states),
    //           cross-sender & duplicate-pair gap preservation, and concurrent corrupt recovery vs valid save
    @MainActor
    func testRound4InFlightPassiveOCRAfterRedactedDeleteGapBudgetAndConcurrentValidSave() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // A) Delayed in-flight passive OCR completion MUST NOT resurrect deleted redacted rows
        //    under BOTH `hintTitle == rawTitle` AND `hintTitle == nil`!
        for hintPresent in [true, false] {
            let subDir = dir.appendingPathComponent("inflight-\(hintPresent ? "hint" : "nil")", isDirectory: true)
            let coord = ArchiveCoordinator()
            var liveSettings = AppSettings()
            liveSettings.exportDirectoryPath = subDir.path
            liveSettings.defaultRedaction = .allEnabled
            liveSettings.ambientEnabled = true
            liveSettings.ambientOCREnabled = true
            liveSettings.rawMemoryHubEnabled = false

            let collector = AmbientWeChatCollector(coordinator: coord, settingsProvider: { liveSettings })
            collector.isRunning = true
            let rawTitle = "inflight-\(hintPresent ? "a" : "b")@example.com"
            let oldFrame = RecognizedChatFrame(
                title: rawTitle,
                isGroup: false,
                bubbles: [CapturedBubble(side: .peer, senderLabel: rawTitle, text: "已删敏感记录", timeLabel: "2026-12-22 03:00")],
                paneLeft: 0.3,
                paneRight: 0.95,
                inputFloor: 0.85,
                frameHash: "pre-delete-hash"
            )
            // Control check: verify `completePassiveOCRFrame` populates cache normally before deletion (non-vacuous!)
            collector.completePassiveOCRFrame(
                oldFrame,
                hash: "pre-delete-hash",
                axFallbackTitle: nil,
                windowID: 42,
                startForgetGenerations: collector.snapshotForgetGenerations(),
                hintTitle: hintPresent ? rawTitle : nil,
                preEpoch: 0
            )
            XCTAssertEqual(
                collector.sessionStitcher(forTitle: rawTitle).buildDraft(source: .ambientOCR, fallbackTitle: rawTitle).messages.map(\.text),
                ["已删敏感记录"],
                "Pre-delete control frame must populate collector stitcher cache"
            )
            // Give any background persistDraft Task a brief turn to settle, then export explicitly to guarantee file exists.
            try await Task.sleep(nanoseconds: 50_000_000)
            let exported = try await coord.exportExplicit(
                draft: ChatSessionDraft(
                    title: rawTitle,
                    isGroup: false,
                    source: .ambientOCR,
                    messages: [ChatMessage(sender: rawTitle, side: .peer, text: "已删敏感记录", timeLabel: "2026-12-22 03:00")]
                ),
                to: subDir,
                redaction: .allEnabled,
                mergeExisting: true,
                pushRawMemory: false,
                rawMemoryEndpoint: ""
            )
            let summary = exported.summary
            let sk = try XCTUnwrap(summary.sessionKey)

            // Snapshot forget generations & epoch BEFORE deletion (simulating in-flight OCR start):
            let startForgetGens = collector.snapshotForgetGenerations()
            let preEpoch: UInt64? = hintPresent ? (await coord.currentEpoch(forTitle: rawTitle)) : nil

            // User deletes the redacted archive mid-OCR:
            collector.forgetSession(title: summary.title, sessionKey: sk)
            try await coord.deleteChat(
                title: summary.title,
                fileURL: summary.fileURL,
                in: subDir,
                sessionKey: sk,
                moveToTrash: true
            )

            // Now the stale pre-delete OCR completes! Must be dropped BEFORE mutating cache or archiving!
            collector.completePassiveOCRFrame(
                oldFrame,
                hash: "pre-delete-hash",
                axFallbackTitle: nil,
                windowID: 42,
                startForgetGenerations: startForgetGens,
                hintTitle: hintPresent ? rawTitle : nil,
                preEpoch: preEpoch
            )
            try await Task.sleep(nanoseconds: 50_000_000)
            let afterStale = collector.sessionStitcher(forTitle: rawTitle)
                .buildDraft(source: .ambientOCR, fallbackTitle: rawTitle)
                .messages
            XCTAssertTrue(afterStale.isEmpty, "Stale in-flight OCR (hint=\(hintPresent)) must NOT repopulate stitcher cache after redacted delete")
            XCTAssertFalse(FileManager.default.fileExists(atPath: summary.fileURL.path), "Stale in-flight OCR must NOT recreate deleted file")

            // A subsequent brand-new frame started AFTER deletion must contain ONLY the new message:
            let freshStartGens = collector.snapshotForgetGenerations()
            let freshEpoch = await coord.currentEpoch(forTitle: rawTitle)
            let freshFrame = RecognizedChatFrame(
                title: rawTitle,
                isGroup: false,
                bubbles: [CapturedBubble(side: .peer, senderLabel: rawTitle, text: "删除后新消息", timeLabel: "2026-12-22 03:10")],
                paneLeft: 0.3,
                paneRight: 0.95,
                inputFloor: 0.85,
                frameHash: "post-delete-hash"
            )
            collector.completePassiveOCRFrame(
                freshFrame,
                hash: "post-delete-hash",
                axFallbackTitle: nil,
                windowID: 42,
                startForgetGenerations: freshStartGens,
                hintTitle: hintPresent ? rawTitle : nil,
                preEpoch: freshEpoch
            )
            try await Task.sleep(nanoseconds: 50_000_000)
            let afterFresh = collector.sessionStitcher(forTitle: rawTitle)
                .buildDraft(source: .ambientOCR, fallbackTitle: rawTitle)
                .messages.map(\.text)
            XCTAssertEqual(afterFresh, ["删除后新消息"], "Fresh post-delete frame (hint=\(hintPresent)) must NEVER resurrect deleted rows")
            if let diskDraft = MarkdownExporter().loadDraft(fromArchivedFile: summary.fileURL) {
                XCTAssertEqual(diskDraft.messages.map(\.text), ["删除后新消息"], "Disk archive after fresh frame must NEVER contain deleted row")
            }
        }

        // B) Positional gap preservation:
        //    1) Cross-sender identical texts do NOT falsely bridge a gap
        //    2) Upgrading a post-gap unstamped message (`B(nil) -> B(t)`) preserves the gap
        //    3) Duplicate `(A, B)` pairs keep the gap at the exact original position (never shifting early)
        let crossSenderStored = [
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-10 09:00"),
            ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
            ChatMessage(sender: "Bob", side: .peer, text: "收到", timeLabel: nil),
        ]
        let crossSenderIncoming = [
            ChatMessage(sender: "Carol", side: .peer, text: "收到", timeLabel: "2026-12-10 09:00"),
            ChatMessage(sender: "Dave", side: .peer, text: "收到", timeLabel: nil),
        ]
        let crossMerged = MarkdownExporter.mergeChronologicalMessages(stored: crossSenderStored, fresh: crossSenderIncoming, redaction: .disabled)
        XCTAssertEqual(crossMerged.filter(\.isGapMarker).count, 1, "Different senders must NOT falsely bridge Alice->Bob gap")

        let upgradeGapStored = [
            ChatMessage(sender: "Alice", side: .peer, text: "前文", timeLabel: "2026-12-10 09:00"),
            ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
            ChatMessage(sender: "Bob", side: .peer, text: "后文", timeLabel: nil),
        ]
        let upgradeGapIncoming = [
            ChatMessage(sender: "Bob", side: .peer, text: "后文", timeLabel: "2026-12-22 10:00"),
        ]
        let upgradeMerged = MarkdownExporter.mergeChronologicalMessages(stored: upgradeGapStored, fresh: upgradeGapIncoming, redaction: .disabled)
        XCTAssertEqual(upgradeMerged.count, 3, "Upgrading B(nil) -> B(t) must preserve the gap marker in place")
        XCTAssertTrue(upgradeMerged[1].isGapMarker, "Gap marker must remain strictly between A and upgraded B")

        let dupPairStored = [
            ChatMessage(sender: "Alice", side: .peer, text: "好的", timeLabel: "2026-12-10 09:00"),
            ChatMessage(sender: "Bob", side: .peer, text: "收到", timeLabel: "2026-12-10 09:00"),
            ChatMessage(sender: "Alice", side: .peer, text: "好的", timeLabel: "2026-12-10 09:00"),
            ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
            ChatMessage(sender: "Bob", side: .peer, text: "收到", timeLabel: nil),
        ]
        let dupPairIncoming = [
            ChatMessage(sender: "Bob", side: .peer, text: "收到", timeLabel: nil),
            ChatMessage(sender: "Alice", side: .peer, text: "结尾消息", timeLabel: "2026-12-22 12:00"),
        ]
        let dupPairMerged = MarkdownExporter.mergeChronologicalMessages(stored: dupPairStored, fresh: dupPairIncoming, redaction: .disabled)
        XCTAssertEqual(dupPairMerged.filter(\.isGapMarker).count, 1)
        XCTAssertEqual(dupPairMerged.firstIndex(where: \.isGapMarker), 3, "Gap must stay at index 3 (second A->B), NEVER shift to index 1")

        // C) Nested directory switch `R/old -> R` must NOT allow reading `R/old/chats/x.md` as a local archive of `R`
        let nestedParent = dir.appendingPathComponent("nested-root", isDirectory: true)
        let nestedOld = nestedParent.appendingPathComponent("old", isDirectory: true)
        let nestedOldRes = try MarkdownExporter().export(
            draft: ChatSessionDraft(
                title: "旧目录会话",
                isGroup: false,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "Alice", side: .peer, text: "旧目录私密消息", timeLabel: "2026-12-22 03:00")]
            ),
            to: nestedOld,
            redaction: .disabled,
            mergeExisting: true
        )
        var switchedParentSettings = AppSettings()
        switchedParentSettings.exportDirectoryPath = nestedParent.path
        switchedParentSettings.rawMemoryHubEnabled = false
        XCTAssertTrue(
            UnifiedWeChatRepository().loadMessages(for: nestedOldRes.summary, settings: switchedParentSettings, scope: .all).isEmpty,
            "Switching exportDirectoryPath from R/old to R must NOT read R/old/chats/*.md"
        )

        // D) Truly concurrent corrupt `load()` vs valid non-default `save(custom)` preserves custom settings & zero stale sentinel
        let cfgDir = dir.appendingPathComponent("cfg-save-race", isDirectory: true)
        try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let cfgURL = cfgDir.appendingPathComponent("settings.json")
        try Data("{corrupt-concurrent".utf8).write(to: cfgURL)
        var custom = AppSettings()
        custom.ambientEnabled = false
        custom.defaultRedaction = .allEnabled
        custom.selfNames = ["CustomUser"]
        let customSnapshot = custom
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<24 {
                group.addTask {
                    if i == 12 {
                        try SettingsStore(fileURL: cfgURL).save(customSnapshot)
                    } else {
                        let loaded = SettingsStore(fileURL: cfgURL).load()
                        XCTAssertTrue(loaded.defaultRedaction.enabled, "Concurrent load must NEVER return permissive settings")
                        XCTAssertFalse(loaded.ambientEnabled)
                    }
                }
            }
            try await group.waitForAll()
        }
        // Final save guarantees custom survives even if task 12 ran before corrupt write or after all loads;
        // verify the sentinel is cleared and custom settings are intact:
        let finalLoaded = SettingsStore(fileURL: cfgURL).load()
        XCTAssertEqual(finalLoaded.selfNames, ["CustomUser"], "Concurrent corrupt recovery must NEVER overwrite a valid concurrent save")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cfgDir.appendingPathComponent(".settings.json.corrupt-lock").path))

        // E) Round-5 symlink confinement, unbridged middle-insert gap, post-gap unstamped run order, and on-disk gap healing!
        //    1) `.md` symlink inside `chats/` pointing to an old directory is ignored by listExportedChats and loadMessages
        let symParentChats = nestedParent.appendingPathComponent("chats", isDirectory: true)
        try FileManager.default.createDirectory(at: symParentChats, withIntermediateDirectories: true)
        let plantedSymlink = symParentChats.appendingPathComponent("linked_old.md")
        try FileManager.default.createSymbolicLink(at: plantedSymlink, withDestinationURL: nestedOldRes.summary.fileURL)
        XCTAssertTrue(
            MarkdownExporter().listExportedChats(in: nestedParent).isEmpty,
            "Symlink inside chats/ pointing to an external/old directory must NEVER be enumerated"
        )
        let symFakeSummary = ExportedChatSummary(
            title: "旧目录会话",
            fileURL: plantedSymlink,
            relativePath: "chats/linked_old.md",
            messageCount: 1,
            source: .ambientOCR,
            isGroup: false,
            redacted: false,
            exportedAt: Date(),
            dateRange: nil,
            origin: .localArchive
        )
        XCTAssertTrue(
            UnifiedWeChatRepository().loadMessages(for: symFakeSummary, settings: switchedParentSettings, scope: .all).isEmpty,
            "Symlink archive inside chats/ must NEVER be read by UnifiedWeChatRepository.loadMessages"
        )

        //    2) Inserting unbridged `[X@10]` into `[A@09, GAP, B@11]` MUST preserve the gap
        let gapMiddleStored = [
            ChatMessage(sender: "Alice", side: .peer, text: "早安", timeLabel: "2026-12-22 09:00"),
            ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
            ChatMessage(sender: "Bob", side: .peer, text: "中午好", timeLabel: "2026-12-22 11:00"),
        ]
        let gapMiddleIncoming = [
            ChatMessage(sender: "Carol", side: .peer, text: "十点插播", timeLabel: "2026-12-22 10:00"),
        ]
        let gapMiddleMerged = MarkdownExporter.mergeChronologicalMessages(stored: gapMiddleStored, fresh: gapMiddleIncoming, redaction: .disabled)
        XCTAssertTrue(gapMiddleMerged.contains(where: \.isGapMarker), "Inserting unbridged X@10 between A@09 and B@11 must NOT erase the gap")

        //    3) `[X@10, GAP, Y(nil), Z(nil)]` merged onto earlier history MUST stay `[Earlier, X@10, GAP, Y, Z]` (NEVER `[X, Z, GAP, Y]`)
        let earlierOnly = [
            ChatMessage(sender: "Alice", side: .peer, text: "昨天旧消息", timeLabel: "2026-12-21 08:00"),
        ]
        let gappedTail = [
            ChatMessage(sender: "Alice", side: .peer, text: "十点消息", timeLabel: "2026-12-22 10:00"),
            ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
            ChatMessage(sender: "Bob", side: .peer, text: "断层后第一句", timeLabel: nil),
            ChatMessage(sender: "Bob", side: .peer, text: "断层后第二句", timeLabel: nil),
        ]
        let gappedTailMerged = MarkdownExporter.mergeChronologicalMessages(stored: earlierOnly, fresh: gappedTail, redaction: .disabled)
        let nonGapOrder = gappedTailMerged.filter { !$0.isGapMarker }.map(\.text)
        XCTAssertEqual(nonGapOrder, ["昨天旧消息", "十点消息", "断层后第一句", "断层后第二句"], "Post-gap unstamped run [Y, Z] must preserve exact order")
        let gapIdx = try XCTUnwrap(gappedTailMerged.firstIndex(where: \.isGapMarker))
        XCTAssertEqual(gappedTailMerged[gapIdx + 1].text, "断层后第一句", "Gap marker must stay directly before Y")

        //    4) Healing `[A, GAP, B]` with contiguous `[A, B]` MUST write healed archive to disk (no stale gap on reload!)
        let healDir = dir.appendingPathComponent("heal-gap-disk", isDirectory: true)
        let healExporter = MarkdownExporter()
        let firstWithGap = try healExporter.export(
            draft: ChatSessionDraft(
                title: "断层愈合测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "第一句", timeLabel: "2026-12-22 09:00"),
                    ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
                    ChatMessage(sender: "Bob", side: .peer, text: "第二句", timeLabel: "2026-12-22 09:00"),
                ]
            ),
            to: healDir,
            redaction: .disabled,
            mergeExisting: true
        )
        XCTAssertTrue(try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: firstWithGap.summary.fileURL)).messages.contains(where: \.isGapMarker))
        let secondBridged = try healExporter.export(
            draft: ChatSessionDraft(
                title: "断层愈合测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "第一句", timeLabel: "2026-12-22 09:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "第二句", timeLabel: "2026-12-22 09:00"),
                ]
            ),
            to: healDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedHealed = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: secondBridged.summary.fileURL))
        XCTAssertFalse(reloadedHealed.messages.contains(where: \.isGapMarker), "Bridging [A, GAP, B] with [A, B] MUST persist healed gap to disk")
        XCTAssertEqual(reloadedHealed.messages.map(\.text), ["第一句", "第二句"])

        // F) Round-6 hardening:
        //    1) Symlinked `chats/` directory itself is rejected by list/export/trash
        let symDirRoot = dir.appendingPathComponent("sym-chats-root", isDirectory: true)
        try FileManager.default.createDirectory(at: symDirRoot, withIntermediateDirectories: true)
        let extTargetDir = dir.appendingPathComponent("ext-target", isDirectory: true)
        try FileManager.default.createDirectory(at: extTargetDir, withIntermediateDirectories: true)
        let extTargetFile = extTargetDir.appendingPathComponent("external.md")
        try "# External\n- **Alice**: 外部文件\n".write(to: extTargetFile, atomically: true, encoding: .utf8)
        let symlinkChats = symDirRoot.appendingPathComponent("chats")
        try FileManager.default.createSymbolicLink(at: symlinkChats, withDestinationURL: extTargetDir)
        XCTAssertTrue(MarkdownExporter().listExportedChats(in: symDirRoot).isEmpty, "Symlinked chats/ directory must NEVER be enumerated")
        let symDirCoord = ArchiveCoordinator()
        do {
            try await symDirCoord.deleteChat(title: "External", fileURL: symlinkChats.appendingPathComponent("external.md"), in: symDirRoot, moveToTrash: true)
            XCTFail("Expected invalidTargetPath when chats/ itself is a symlink")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: extTargetFile.path))
        }
        do {
            _ = try MarkdownExporter().export(
                draft: ChatSessionDraft(title: "Test", isGroup: false, source: .ambientOCR, messages: [ChatMessage(sender: "我", side: .selfUser, text: "hi")]),
                to: symDirRoot,
                redaction: .disabled,
                mergeExisting: true
            )
            XCTFail("Expected invalidTargetPath when exporting into symlinked chats/")
        } catch {}

        //    2) Exporting into a directory with a planted same-name `.md` symlink MUST disambiguate & NOT merge/overwrite symlink target
        let symMergeRoot = dir.appendingPathComponent("sym-merge-root", isDirectory: true)
        let symMergeChats = symMergeRoot.appendingPathComponent("chats", isDirectory: true)
        try FileManager.default.createDirectory(at: symMergeChats, withIntermediateDirectories: true)
        let oldSecret = extTargetDir.appendingPathComponent("old_secret.md")
        try "---\ntitle: \"同名测试\"\n---\n# 同名测试\n- **Alice**: 旧机密\n".write(to: oldSecret, atomically: true, encoding: .utf8)
        let sameNameLink = symMergeChats.appendingPathComponent("同名测试.md")
        try FileManager.default.createSymbolicLink(at: sameNameLink, withDestinationURL: oldSecret)
        let safeExport = try MarkdownExporter().export(
            draft: ChatSessionDraft(title: "同名测试", isGroup: false, source: .ambientOCR, messages: [ChatMessage(sender: "我", side: .selfUser, text: "新消息")]),
            to: symMergeRoot,
            redaction: .disabled,
            mergeExisting: true
        )
        XCTAssertNotEqual(safeExport.summary.fileURL.lastPathComponent, "同名测试.md", "Export must disambiguate past same-name symlink")
        XCTAssertEqual(safeExport.exportedDraft.messages.map(\.text), ["新消息"], "Export must NOT read or merge from same-name symlink target")
        XCTAssertTrue((try String(contentsOf: oldSecret, encoding: .utf8)).contains("旧机密"), "Symlink target must remain untouched")

        //    3) `[A, X, B, C]` + `[A, GAP, B]` MUST NOT inject a fake gap onto disk!
        let fakeGapDir = dir.appendingPathComponent("no-fake-gap", isDirectory: true)
        _ = try healExporter.export(
            draft: ChatSessionDraft(
                title: "连续防假断层",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "A消息", timeLabel: "2026-12-22 09:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "X消息", timeLabel: "2026-12-22 09:01"),
                    ChatMessage(sender: "Alice", side: .peer, text: "B消息", timeLabel: "2026-12-22 09:02"),
                    ChatMessage(sender: "Bob", side: .peer, text: "C消息", timeLabel: "2026-12-22 09:03"),
                ]
            ),
            to: fakeGapDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let fakeGapRes = try healExporter.export(
            draft: ChatSessionDraft(
                title: "连续防假断层",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "A消息", timeLabel: "2026-12-22 09:00"),
                    ChatMessage(sender: "系统", side: .system, text: "跳过", isGapMarker: true),
                    ChatMessage(sender: "Alice", side: .peer, text: "B消息", timeLabel: "2026-12-22 09:02"),
                ]
            ),
            to: fakeGapDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedNoFakeGap = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: fakeGapRes.summary.fileURL))
        XCTAssertFalse(reloadedNoFakeGap.messages.contains(where: \.isGapMarker), "Existing contiguous [A,X,B,C] must bridge [A,GAP,B] without writing a fake gap")

        //    4) `[A@09, D@09:30]` + `[A@09, X@10, GAP, Y(nil), Z(nil)]` MUST preserve `[A, D, X, GAP, Y, Z]` order!
        let orderExisting = [
            ChatMessage(sender: "Alice", side: .peer, text: "A九点", timeLabel: "2026-12-22 09:00"),
            ChatMessage(sender: "Bob", side: .peer, text: "D九点半", timeLabel: "2026-12-22 09:30"),
        ]
        let orderIncoming = [
            ChatMessage(sender: "Alice", side: .peer, text: "A九点", timeLabel: "2026-12-22 09:00"),
            ChatMessage(sender: "Alice", side: .peer, text: "X十点", timeLabel: "2026-12-22 10:00"),
            ChatMessage(sender: "系统", side: .system, text: "跳过", isGapMarker: true),
            ChatMessage(sender: "Bob", side: .peer, text: "Y无时间", timeLabel: nil),
            ChatMessage(sender: "Bob", side: .peer, text: "Z无时间", timeLabel: nil),
        ]
        let orderMerged = MarkdownExporter.mergeChronologicalMessages(stored: orderExisting, fresh: orderIncoming, redaction: .disabled)
        XCTAssertEqual(
            orderMerged.filter { !$0.isGapMarker }.map(\.text),
            ["A九点", "D九点半", "X十点", "Y无时间", "Z无时间"],
            "[Y, Z] after X@10 must NEVER jump back to anchor after A@09 ahead of X@10"
        )
        let orderGapIdx = try XCTUnwrap(orderMerged.firstIndex(where: \.isGapMarker))
        XCTAssertEqual(orderMerged[orderGapIdx + 1].text, "Y无时间")

        // G) Round-7 hardening (disk-reload verified):
        //    1) Occupied base + hash6 + hash12 belonging to another session MUST allocate a separate file (never overwrite!)
        let occDir = dir.appendingPathComponent("occupied-candidates", isDirectory: true)
        let occChats = occDir.appendingPathComponent("chats", isDirectory: true)
        try FileManager.default.createDirectory(at: occChats, withIntermediateDirectories: true)
        let targetTitle = "冲突测试群"
        let targetKey = MarkdownExporter.computeSessionKey(forRawTitle: targetTitle)
        let baseSlug = TextSanitizer.safeFileSlug(for: targetTitle)
        let otherFrontmatter = "---\ntitle: \"别的群\"\nsession_key: \"deadbeefcafebabe\"\n---\n# 别的群\n- **Alice**: 别人的私密记录\n"
        for name in ["\(baseSlug).md", "\(baseSlug)_\(targetKey.prefix(6)).md", "\(baseSlug)_\(targetKey.prefix(12)).md"] {
            try otherFrontmatter.write(to: occChats.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let isolatedExport = try healExporter.export(
            draft: ChatSessionDraft(
                title: targetTitle,
                isGroup: true,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "我", side: .selfUser, text: "我的独有消息", timeLabel: "2026-12-22 10:00")]
            ),
            to: occDir,
            redaction: .disabled,
            mergeExisting: true
        )
        XCTAssertEqual(isolatedExport.summary.fileURL.lastPathComponent, "\(baseSlug)_\(targetKey).md")
        let reloadedIsolated = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: isolatedExport.summary.fileURL))
        XCTAssertEqual(reloadedIsolated.messages.map(\.text), ["我的独有消息"], "Must NEVER mix with another chat occupying hash12")
        let hash12Content = try String(contentsOf: occChats.appendingPathComponent("\(baseSlug)_\(targetKey.prefix(12)).md"), encoding: .utf8)
        XCTAssertTrue(hash12Content.contains("别人的私密记录"), "Existing hash12 file owned by another chat must remain untouched")

        //    2) `[B@11, C@12]` + `[X@10, GAP, B@11, Y(nil)]` MUST split across matched B -> `[X@10, GAP, B@11, Y(nil), C@12]` on disk reload!
        let splitGapDir = dir.appendingPathComponent("split-across-matched", isDirectory: true)
        _ = try healExporter.export(
            draft: ChatSessionDraft(
                title: "跨匹配分段测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "B十一点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "C十二点", timeLabel: "2026-12-22 12:00"),
                ]
            ),
            to: splitGapDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let splitGapRes = try healExporter.export(
            draft: ChatSessionDraft(
                title: "跨匹配分段测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "X十点", timeLabel: "2026-12-22 10:00"),
                    ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
                    ChatMessage(sender: "Alice", side: .peer, text: "B十一点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "Y紧跟B", timeLabel: nil),
                ]
            ),
            to: splitGapDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedSplit = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: splitGapRes.summary.fileURL))
        XCTAssertEqual(
            reloadedSplit.messages.filter { !$0.isGapMarker }.map(\.text),
            ["X十点", "B十一点", "Y紧跟B", "C十二点"],
            "Y(nil) after matched B@11 must stay right after B@11 (NEVER jump behind X@10!)"
        )
        let reloadedY = try XCTUnwrap(reloadedSplit.messages.first(where: { $0.text == "Y紧跟B" }))
        XCTAssertEqual(reloadedY.timeLabel, "2026-12-22 11:00", "Reloaded Y must inherit B's 11:00 section, NOT X's 10:00")

        //    3) `[B@11, C@12]` + `[Y(nil), GAP, X@10]` MUST keep `[Y(nil), GAP, X@10, B@11, C@12]` on disk reload (Y.timeLabel == nil)!
        let preGapLeadDir = dir.appendingPathComponent("pre-gap-leading", isDirectory: true)
        _ = try healExporter.export(
            draft: ChatSessionDraft(
                title: "前导断层锚定测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "B十一点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "C十二点", timeLabel: "2026-12-22 12:00"),
                ]
            ),
            to: preGapLeadDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let preGapLeadRes = try healExporter.export(
            draft: ChatSessionDraft(
                title: "前导断层锚定测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "Y前导无时间", timeLabel: nil),
                    ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
                    ChatMessage(sender: "Bob", side: .peer, text: "X十点", timeLabel: "2026-12-22 10:00"),
                ]
            ),
            to: preGapLeadDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedLead = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: preGapLeadRes.summary.fileURL))
        XCTAssertEqual(
            reloadedLead.messages.filter { !$0.isGapMarker }.map(\.text),
            ["Y前导无时间", "X十点", "B十一点", "C十二点"],
            "Leading Y(nil) before GAP+X@10 must anchor before X@10 (NEVER move to end after C@12!)"
        )
        XCTAssertEqual(reloadedLead.messages.firstIndex(where: \.isGapMarker), 1, "GAP must remain strictly between Y and X@10")
        XCTAssertNil(reloadedLead.messages.first?.timeLabel, "Leading Y(nil) before GAP+X@10 must stay nil on reload")

        //    4) `[A@09, GAP, B@11]` + `[A@09, Y(nil), GAP, X@12]` MUST keep Y anchored right after matched A@09:
        //       `[A@09, Y(nil), GAP, B@11, GAP, X@12]` with Y inheriting 09:00 on reload!
        let matchedPrevDir = dir.appendingPathComponent("matched-prev-pre-gap", isDirectory: true)
        _ = try healExporter.export(
            draft: ChatSessionDraft(
                title: "紧邻前项锚定测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "A九点", timeLabel: "2026-12-22 09:00"),
                    ChatMessage(sender: "系统", side: .system, text: "跳过旧消息", isGapMarker: true),
                    ChatMessage(sender: "Bob", side: .peer, text: "B十一点", timeLabel: "2026-12-22 11:00"),
                ]
            ),
            to: matchedPrevDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let matchedPrevRes = try healExporter.export(
            draft: ChatSessionDraft(
                title: "紧邻前项锚定测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "A九点", timeLabel: "2026-12-22 09:00"),
                    ChatMessage(sender: "Alice", side: .peer, text: "Y紧跟A", timeLabel: nil),
                    ChatMessage(sender: "系统", side: .system, text: "跳过新消息", isGapMarker: true),
                    ChatMessage(sender: "Bob", side: .peer, text: "X十二点", timeLabel: "2026-12-22 12:00"),
                ]
            ),
            to: matchedPrevDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedMatchedPrev = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: matchedPrevRes.summary.fileURL))
        XCTAssertEqual(
            reloadedMatchedPrev.messages.filter { !$0.isGapMarker }.map(\.text),
            ["A九点", "Y紧跟A", "B十一点", "X十二点"],
            "Y(nil) contiguous after matched A@09 must stay right after A@09 (NEVER jump after B@11!)"
        )
        XCTAssertEqual(reloadedMatchedPrev.messages.map(\.isGapMarker), [false, false, true, false, true, false])
        let reloadedYAfterA = try XCTUnwrap(reloadedMatchedPrev.messages.first(where: { $0.text == "Y紧跟A" }))
        XCTAssertEqual(reloadedYAfterA.timeLabel, "2026-12-22 09:00", "Y contiguous after matched A@09 must inherit 09:00 on reload")

        //    5) `[B@11, C@12]` + `[Y(nil), GAP, B@11, Z(nil)]` MUST use matched B@11 as upper bound for Y:
        //       `[Y(nil), GAP, B@11, Z@11, C@12]` on disk reload!
        let rightBoundDir = dir.appendingPathComponent("right-matched-upper-bound", isDirectory: true)
        _ = try healExporter.export(
            draft: ChatSessionDraft(
                title: "右侧上界锚定测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "B十一点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "C十二点", timeLabel: "2026-12-22 12:00"),
                ]
            ),
            to: rightBoundDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let rightBoundRes = try healExporter.export(
            draft: ChatSessionDraft(
                title: "右侧上界锚定测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "Y断层前无时间", timeLabel: nil),
                    ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
                    ChatMessage(sender: "Alice", side: .peer, text: "B十一点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "Z紧跟B", timeLabel: nil),
                ]
            ),
            to: rightBoundDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedRightBound = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: rightBoundRes.summary.fileURL))
        XCTAssertEqual(
            reloadedRightBound.messages.filter { !$0.isGapMarker }.map(\.text),
            ["Y断层前无时间", "B十一点", "Z紧跟B", "C十二点"],
            "Y(nil) before GAP+matched B@11 must stay before B@11 (NEVER move after C@12!)"
        )
        XCTAssertEqual(reloadedRightBound.messages.map(\.isGapMarker), [false, true, false, false, false])
        XCTAssertNil(reloadedRightBound.messages.first?.timeLabel, "Y before GAP+B@11 must remain nil on reload")
        let reloadedZAfterB = try XCTUnwrap(reloadedRightBound.messages.first(where: { $0.text == "Z紧跟B" }))
        XCTAssertEqual(reloadedZAfterB.timeLabel, "2026-12-22 11:00", "Z contiguous after B@11 must inherit 11:00 on reload")

        //    6) `[B@11, C@12]` + `[X@11, GAP, Y(nil), GAP, B@11, Z(nil)]` MUST clamp same-minute X@11 before matched B@11:
        //       `[X@11, GAP, Y(nil), GAP, B@11, Z@11, C@12]` on disk reload!
        let sameMinBoundDir = dir.appendingPathComponent("same-minute-upper-bound", isDirectory: true)
        _ = try healExporter.export(
            draft: ChatSessionDraft(
                title: "同分钟上界测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "B十一点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "C十二点", timeLabel: "2026-12-22 12:00"),
                ]
            ),
            to: sameMinBoundDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let sameMinBoundRes = try healExporter.export(
            draft: ChatSessionDraft(
                title: "同分钟上界测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "X同十一点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "系统", side: .system, text: "跳过1", isGapMarker: true),
                    ChatMessage(sender: "Bob", side: .peer, text: "Y双断层中", timeLabel: nil),
                    ChatMessage(sender: "系统", side: .system, text: "跳过2", isGapMarker: true),
                    ChatMessage(sender: "Alice", side: .peer, text: "B十一点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "Z紧跟B", timeLabel: nil),
                ]
            ),
            to: sameMinBoundDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedSameMin = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: sameMinBoundRes.summary.fileURL))
        XCTAssertEqual(
            reloadedSameMin.messages.filter { !$0.isGapMarker }.map(\.text),
            ["X同十一点", "Y双断层中", "B十一点", "Z紧跟B", "C十二点"],
            "Same-minute X@11 before matched B@11 must stay strictly before B@11"
        )
        XCTAssertEqual(reloadedSameMin.messages.map(\.isGapMarker), [false, true, false, true, false, false, false])
        let reloadedYMid = try XCTUnwrap(reloadedSameMin.messages.first(where: { $0.text == "Y双断层中" }))
        XCTAssertNil(reloadedYMid.timeLabel, "Y between two gaps must stay nil on reload")
        let reloadedZSameMin = try XCTUnwrap(reloadedSameMin.messages.first(where: { $0.text == "Z紧跟B" }))
        XCTAssertEqual(reloadedZSameMin.timeLabel, "2026-12-22 11:00", "Z after B@11 must inherit 11:00 on reload")

        //    7) `[B@11, A@11, B@11, C@12]` + `[A@11, X@11, GAP, B@11, Z(nil)]` MUST match the second B@11
        //       monotonically -> `[B@11, A@11, X@11, GAP, B@11, Z@11, C@12]` on disk reload!
        let monoDupDir = dir.appendingPathComponent("monotonic-dup-match", isDirectory: true)
        _ = try healExporter.export(
            draft: ChatSessionDraft(
                title: "单调重复匹配测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: "B重复", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "A锚点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Alice", side: .peer, text: "B重复", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "C十二点", timeLabel: "2026-12-22 12:00"),
                ]
            ),
            to: monoDupDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let monoDupRes = try healExporter.export(
            draft: ChatSessionDraft(
                title: "单调重复匹配测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Bob", side: .peer, text: "A锚点", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Alice", side: .peer, text: "X插播", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "系统", side: .system, text: "跳过消息", isGapMarker: true),
                    ChatMessage(sender: "Alice", side: .peer, text: "B重复", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "Z紧跟第二B", timeLabel: nil),
                ]
            ),
            to: monoDupDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedMonoDup = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: monoDupRes.summary.fileURL))
        XCTAssertEqual(
            reloadedMonoDup.messages.filter { !$0.isGapMarker }.map(\.text),
            ["B重复", "A锚点", "X插播", "B重复", "Z紧跟第二B", "C十二点"],
            "Monotonic candidate selection must match the second B@11 after A@11"
        )
        XCTAssertEqual(reloadedMonoDup.messages.map(\.isGapMarker), [false, false, false, true, false, false, false])
        let reloadedZMono = try XCTUnwrap(reloadedMonoDup.messages.first(where: { $0.text == "Z紧跟第二B" }))
        XCTAssertEqual(reloadedZMono.timeLabel, "2026-12-22 11:00", "Z after second B@11 must inherit 11:00 on reload")

        //    8) `[B@11, A@11, GAP, B(nil), C@12]` + `[A@11, X@11, B@11, Z(nil)]` (B >= 8 chars):
        //       Must defer earlier Path-A fallback so Path C matches forward B(nil) at index 2 ->
        //       `[B@11, A@11, X@11, B@11, Z@11, C@12]` with gap healed and second B upgraded to 11:00!
        let crossPathDir = dir.appendingPathComponent("cross-path-forward-match", isDirectory: true)
        let longB = "这是一条超过八个字的重复回复消息"
        _ = try healExporter.export(
            draft: ChatSessionDraft(
                title: "跨路径前向匹配测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Alice", side: .peer, text: longB, timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "A锚点消息", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "系统", side: .system, text: "旧断层", isGapMarker: true),
                    ChatMessage(sender: "Alice", side: .peer, text: longB, timeLabel: nil),
                    ChatMessage(sender: "Bob", side: .peer, text: "C十二点消息", timeLabel: "2026-12-22 12:00"),
                ]
            ),
            to: crossPathDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let crossPathRes = try healExporter.export(
            draft: ChatSessionDraft(
                title: "跨路径前向匹配测试",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "Bob", side: .peer, text: "A锚点消息", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Alice", side: .peer, text: "X中间插播", timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Alice", side: .peer, text: longB, timeLabel: "2026-12-22 11:00"),
                    ChatMessage(sender: "Bob", side: .peer, text: "Z紧跟补齐B", timeLabel: nil),
                ]
            ),
            to: crossPathDir,
            redaction: .disabled,
            mergeExisting: true
        )
        let reloadedCrossPath = try XCTUnwrap(healExporter.loadDraft(fromArchivedFile: crossPathRes.summary.fileURL))
        XCTAssertFalse(reloadedCrossPath.messages.contains(where: \.isGapMarker), "Bridging [A, X, B] must heal the old gap on disk")
        XCTAssertEqual(
            reloadedCrossPath.messages.map(\.text),
            [longB, "A锚点消息", "X中间插播", longB, "Z紧跟补齐B", "C十二点消息"],
            "Forward candidate in Path C must beat earlier Path-A fallback"
        )
        XCTAssertEqual(reloadedCrossPath.messages[3].timeLabel, "2026-12-22 11:00", "Second B must be upgraded to 11:00 on disk")
        XCTAssertEqual(reloadedCrossPath.messages[4].timeLabel, "2026-12-22 11:00", "Z after upgraded B must inherit 11:00 on disk")
    }
}
