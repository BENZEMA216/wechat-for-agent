import Foundation
import SQLite3
import XCTest
@testable import WeChatForAgentCore

final class UnifiedRepositoryAndCLITests: XCTestCase {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    // MARK: - Helpers

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func createSyntheticHubDB(at url: URL) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        guard let db else {
            XCTFail("Failed to open temp sqlite database")
            return
        }
        defer { sqlite3_close(db) }

        let schemaSQL = """
            CREATE TABLE raw_events (
                id TEXT PRIMARY KEY,
                source TEXT NOT NULL,
                connector TEXT NOT NULL,
                source_id TEXT NOT NULL,
                kind TEXT NOT NULL,
                t_start INTEGER NOT NULL,
                t_end INTEGER NOT NULL,
                actor TEXT,
                privacy_tier TEXT NOT NULL,
                title TEXT NOT NULL,
                body_text TEXT NOT NULL,
                event_json TEXT,
                deleted INTEGER NOT NULL DEFAULT 0
            );
            """
        XCTAssertEqual(sqlite3_exec(db, schemaSQL, nil, nil, nil), SQLITE_OK)

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let hourMs: Int64 = 3_600_000
        let dayMs: Int64 = 86_400_000

        struct Row {
            var id: String
            var source: String
            var connector: String
            var sourceId: String
            var kind: String
            var tStart: Int64
            var actor: String
            var privacyTier: String
            var title: String
            var bodyText: String
            var eventJSON: String?
            var deleted: Int
        }

        let rows: [Row] = [
            // Group chat "架构评审群" (variant without member count)
            Row(
                id: "ev_1",
                source: "wechat",
                connector: "wechat_ocr",
                sourceId: "s1",
                kind: "visible_message",
                tStart: nowMs - 4 * hourMs,
                actor: "Alice",
                privacyTier: "shareable",
                title: "架构评审群 · Alice",
                bodyText: "我们先对齐 sqlite 只读架构方案",
                eventJSON: #"{"context":{"session_id":"sess_arch","session_name":"架构评审群","is_group":true,"is_self":false}}"#,
                deleted: 0
            ),
            // Adjacent local_only message inside the SAME session -> MUST be hidden when includeLocalOnly == false!
            Row(
                id: "ev_2",
                source: "wechat",
                connector: "wechat_ocr",
                sourceId: "s2",
                kind: "message",
                tStart: nowMs - 3 * hourMs,
                actor: "Bob",
                privacyTier: "local_only",
                title: "架构评审群 · Bob",
                bodyText: "私密备注：测试手机号 13800138000 和内部预算机密",
                eventJSON: #"{"context":{"session_id":"sess_arch","session_name":"架构评审群","is_group":true,"is_self":false}}"#,
                deleted: 0
            ),
            // Group chat variant with member count "(12)" -> must group together with "架构评审群"!
            Row(
                id: "ev_3",
                source: "wechat",
                connector: "wechat_ocr",
                sourceId: "s3",
                kind: "message",
                tStart: nowMs - 2 * hourMs,
                actor: "self",
                privacyTier: "shareable",
                title: "架构评审群(12) · self",
                bodyText: "确认采用 100%_safe 只读查询方案，支持 wechat-ctx CLI",
                eventJSON: #"{"context":{"session_id":"sess_arch","session_name":"架构评审群(12)","is_group":true,"is_self":true}}"#,
                deleted: 0
            ),
            Row(
                id: "ev_4",
                source: "wechat",
                connector: "wechat_notif",
                sourceId: "s4",
                kind: "notification_message",
                tStart: nowMs - 1 * hourMs,
                actor: "Charlie",
                privacyTier: "redacted",
                title: "架构评审群 · Charlie",
                bodyText: "好的，已通知 [EMAIL_1] 跟进验收",
                eventJSON: #"{"context":{"session_id":"sess_arch","session_name":"架构评审群","is_group":true,"is_self":false}}"#,
                deleted: 0
            ),
            // Soft-deleted row -> MUST NEVER appear
            Row(
                id: "ev_deleted",
                source: "wechat",
                connector: "wechat_ocr",
                sourceId: "s5",
                kind: "message",
                tStart: nowMs - 30 * 60_000,
                actor: "Alice",
                privacyTier: "shareable",
                title: "架构评审群",
                bodyText: "这条已删除消息绝对不能出现",
                eventJSON: #"{"context":{"session_id":"sess_arch","session_name":"架构评审群","is_group":true}}"#,
                deleted: 1
            ),
            // Non-wechat source -> MUST NEVER appear
            Row(
                id: "ev_other_source",
                source: "slack",
                connector: "slack",
                sourceId: "s6",
                kind: "message",
                tStart: nowMs - 20 * 60_000,
                actor: "Dave",
                privacyTier: "shareable",
                title: "架构评审群",
                bodyText: "非微信源消息不应出现",
                eventJSON: #"{"context":{"session_name":"架构评审群"}}"#,
                deleted: 0
            ),
            // Unsupported kind -> MUST NEVER appear
            Row(
                id: "ev_other_kind",
                source: "wechat",
                connector: "wechat_ocr",
                sourceId: "s7",
                kind: "window_focus",
                tStart: nowMs - 15 * 60_000,
                actor: "system",
                privacyTier: "shareable",
                title: "架构评审群",
                bodyText: "非消息 kind 不应出现",
                eventJSON: #"{"context":{"session_name":"架构评审群"}}"#,
                deleted: 0
            ),
            // Fallback title when event_json is malformed + older timestamp (45 days ago)
            Row(
                id: "ev_fallback_title",
                source: "wechat",
                connector: "wechat_ocr",
                sourceId: "s8",
                kind: "message",
                tStart: nowMs - 45 * dayMs,
                actor: "Eva",
                privacyTier: "shareable",
                title: "旧项目私聊",
                bodyText: "45 天前的归档讨论，包含关键字 legacy_token",
                eventJSON: "{not-valid-json",
                deleted: 0
            ),
            // Local-only-only session -> invisible when includeLocalOnly == false!
            Row(
                id: "ev_private_only",
                source: "wechat",
                connector: "wechat_ocr",
                sourceId: "s9",
                kind: "message",
                tStart: nowMs - 10 * 60_000,
                actor: "Frank",
                privacyTier: "local_only",
                title: "纯本地私密会话",
                bodyText: "仅本地可见的私密聊天内容 secret_local_phrase",
                eventJSON: #"{"context":{"session_name":"纯本地私密会话","is_group":false}}"#,
                deleted: 0
            ),
        ]

        let insertSQL = """
            INSERT INTO raw_events
            (id, source, connector, source_id, kind, t_start, t_end, actor, privacy_tier, title, body_text, event_json, deleted)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil), SQLITE_OK)
        guard let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        for row in rows {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            _ = row.id.withCString { sqlite3_bind_text(stmt, 1, $0, -1, Self.sqliteTransient) }
            _ = row.source.withCString { sqlite3_bind_text(stmt, 2, $0, -1, Self.sqliteTransient) }
            _ = row.connector.withCString { sqlite3_bind_text(stmt, 3, $0, -1, Self.sqliteTransient) }
            _ = row.sourceId.withCString { sqlite3_bind_text(stmt, 4, $0, -1, Self.sqliteTransient) }
            _ = row.kind.withCString { sqlite3_bind_text(stmt, 5, $0, -1, Self.sqliteTransient) }
            sqlite3_bind_int64(stmt, 6, row.tStart)
            sqlite3_bind_int64(stmt, 7, row.tStart)
            _ = row.actor.withCString { sqlite3_bind_text(stmt, 8, $0, -1, Self.sqliteTransient) }
            _ = row.privacyTier.withCString { sqlite3_bind_text(stmt, 9, $0, -1, Self.sqliteTransient) }
            _ = row.title.withCString { sqlite3_bind_text(stmt, 10, $0, -1, Self.sqliteTransient) }
            _ = row.bodyText.withCString { sqlite3_bind_text(stmt, 11, $0, -1, Self.sqliteTransient) }
            if let json = row.eventJSON {
                _ = json.withCString { sqlite3_bind_text(stmt, 12, $0, -1, Self.sqliteTransient) }
            } else {
                sqlite3_bind_null(stmt, 12)
            }
            sqlite3_bind_int(stmt, 13, Int32(row.deleted))
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
    }

    // MARK: - 1. Models & Backward-Compatible Settings Tests

    func testAppSettingsBackwardCompatibilityAndFailClosedDefaults() throws {
        // Legacy JSON missing all new v2 fields
        let legacyJSON = """
        {
          "ambientEnabled": false,
          "exportDirectoryPath": "/tmp/custom-wechat",
          "rawMemorySyncEnabled": false
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.ambientEnabled)
        XCTAssertEqual(decoded.exportDirectoryPath, "/tmp/custom-wechat")
        XCTAssertTrue(decoded.companionDockEnabled)
        XCTAssertTrue(decoded.clipboardAutoWatchEnabled)
        XCTAssertTrue(decoded.clipboardAutoArchiveEnabled)
        XCTAssertTrue(decoded.rawMemoryHubEnabled)
        XCTAssertEqual(decoded.rawMemoryHubPath, AppSettings.defaultRawMemoryHubPath())
        XCTAssertFalse(decoded.rawMemoryIncludeLocalOnly) // Fail-closed!
        XCTAssertEqual(decoded.externalSourceDirs, [])
        XCTAssertEqual(decoded.defaultDeliveryAction, .clipboardOnly) // Never auto-switch foreground window by default!

        // Round-trip encode/decode with custom values
        var updated = decoded
        updated.rawMemoryIncludeLocalOnly = true
        updated.externalSourceDirs = ["/tmp/weflow"]
        updated.defaultDeliveryAction = .codexFileRef
        let reencoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(AppSettings.self, from: reencoded)
        XCTAssertEqual(roundTripped, updated)

        // ExportedChatSummary unique id across hub sessions sharing same DB fileURL
        let dbURL = URL(fileURLWithPath: "/tmp/hub.sqlite3")
        let s1 = ExportedChatSummary(
            title: "会话 A",
            fileURL: dbURL,
            relativePath: "raw-memory://a",
            messageCount: 2,
            source: .ambientOCR,
            isGroup: false,
            redacted: false,
            exportedAt: Date(),
            dateRange: nil,
            origin: .rawMemoryHub,
            externalKey: "会话 A"
        )
        let s2 = ExportedChatSummary(
            title: "会话 B",
            fileURL: dbURL,
            relativePath: "raw-memory://b",
            messageCount: 3,
            source: .ambientOCR,
            isGroup: true,
            redacted: false,
            exportedAt: Date(),
            dateRange: nil,
            origin: .rawMemoryHub,
            externalKey: "会话 B"
        )
        XCTAssertNotEqual(s1.id, s2.id)
    }

    // MARK: - 2. RawMemoryHubReader Tests

    func testRawMemoryHubReaderFailClosedAndReadOnlySafety() throws {
        let dir = try makeTempDir("wfa-hub")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Missing DB file must never be created!
        let missingDB = dir.appendingPathComponent("does-not-exist.sqlite3")
        let missingReader = RawMemoryHubReader(databasePath: missingDB.path)
        XCTAssertFalse(missingReader.isAvailable())
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingDB.path))
        XCTAssertEqual(missingReader.listSessions(includeLocalOnly: false), [])

        // Real synthetic DB
        let dbURL = dir.appendingPathComponent("hub.sqlite3")
        try createSyntheticHubDB(at: dbURL)

        let reader = RawMemoryHubReader(databasePath: dbURL.path)
        XCTAssertTrue(reader.isAvailable())

        // Fail-closed stats (includeLocalOnly == false)
        let closedStats = reader.stats(includeLocalOnly: false)
        XCTAssertTrue(closedStats.available)
        XCTAssertEqual(closedStats.shareableCount, 4) // ev_1, ev_3, ev_4 (redacted), ev_fallback_title
        XCTAssertEqual(closedStats.localOnlyCount, 2) // ev_2, ev_private_only
        XCTAssertEqual(closedStats.totalMessages, 4)
        XCTAssertEqual(closedStats.sessionCount, 2) // 架构评审群 + 旧项目私聊 (纯本地私密会话 excluded!)
        XCTAssertNotNil(closedStats.latestTimestampMs)

        // Opt-in stats (includeLocalOnly == true)
        let openStats = reader.stats(includeLocalOnly: true)
        XCTAssertEqual(openStats.totalMessages, 6)
        XCTAssertEqual(openStats.sessionCount, 3)

        // Session listing: normalized grouping merges "架构评审群" and "架构评审群(12)"
        let closedSessions = reader.listSessions(includeLocalOnly: false)
        XCTAssertEqual(closedSessions.count, 2)
        XCTAssertEqual(closedSessions[0].title, "架构评审群")
        XCTAssertEqual(closedSessions[0].messageCount, 3) // ev_1, ev_3, ev_4 (ev_2 excluded!)
        XCTAssertEqual(closedSessions[0].origin, .rawMemoryHub)
        XCTAssertTrue(closedSessions[0].isGroup)
        XCTAssertEqual(closedSessions[1].title, "旧项目私聊")

        let openSessions = reader.listSessions(includeLocalOnly: true)
        XCTAssertEqual(openSessions.count, 3)
        XCTAssertEqual(openSessions[0].title, "纯本地私密会话") // freshest timestamp

        // Load messages chronological ASC & fail-closed
        let closedMsgs = reader.loadMessages(sessionTitle: "架构评审群", includeLocalOnly: false, scope: .all)
        XCTAssertEqual(closedMsgs.count, 3)
        XCTAssertEqual(closedMsgs.map(\.id), ["ev_1", "ev_3", "ev_4"])
        XCTAssertEqual(closedMsgs[1].side, .selfUser)
        XCTAssertEqual(closedMsgs[1].sender, "我")
        XCTAssertFalse(closedMsgs.contains(where: { $0.id == "ev_2" }))

        let openMsgs = reader.loadMessages(sessionTitle: "架构评审群", includeLocalOnly: true, scope: .all)
        XCTAssertEqual(openMsgs.count, 4)
        XCTAssertEqual(openMsgs.map(\.id), ["ev_1", "ev_2", "ev_3", "ev_4"])

        // Search with context window MUST NEVER leak adjacent local_only message when fail-closed!
        let closedHits = reader.search(query: "100%_safe", includeLocalOnly: false, contextWindow: 2, limit: 10)
        XCTAssertEqual(closedHits.count, 1)
        XCTAssertEqual(closedHits[0].match.id, "ev_3")
        XCTAssertEqual(closedHits[0].contextBefore.map(\.id), ["ev_1"]) // ev_2 skipped!
        XCTAssertEqual(closedHits[0].contextAfter.map(\.id), ["ev_4"])

        // Opt-in search DOES include ev_2 in contextBefore
        let openHits = reader.search(query: "100%_safe", includeLocalOnly: true, contextWindow: 2, limit: 10)
        XCTAssertEqual(openHits.count, 1)
        XCTAssertEqual(openHits[0].contextBefore.map(\.id), ["ev_1", "ev_2"])

        // SQL injection & LIKE wildcard safety: "%" alone or injection string does not match arbitrary rows
        let injectionHits = reader.search(query: "' OR 1=1 --", includeLocalOnly: true)
        XCTAssertTrue(injectionHits.isEmpty)
        let literalWildcardHits = reader.search(query: "100%_safe", includeLocalOnly: false)
        XCTAssertEqual(literalWildcardHits.count, 1)

        // sinceDays filter excludes 45-day-old row when sinceDays = 30
        XCTAssertTrue(reader.search(query: "legacy_token", includeLocalOnly: false, sinceDays: 30).isEmpty)
        XCTAssertEqual(reader.search(query: "legacy_token", includeLocalOnly: false, sinceDays: 60).count, 1)
    }

    // MARK: - 3. ExternalSourceScanner Tests

    func testExternalSourceScannerFormatsSymlinkGuardAndMaxDepth() throws {
        let root = try makeTempDir("wfa-ext-root")
        let outside = try makeTempDir("wfa-ext-outside")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        // 1. WeFlow JSON file at depth 0
        let weflowJSON = """
        {
          "session": { "displayName": "WeFlow研发群", "type": "group" },
          "messages": [
            { "senderName": "Alice", "content": "外部 WeFlow 导出测试消息", "timestamp": 1766120000000 },
            { "senderName": "我", "isSelf": true, "content": "确认外部目录扫描可用", "timestamp": 1766120060000 }
          ]
        }
        """
        try weflowJSON.write(to: root.appendingPathComponent("weflow_dev.json"), atomically: true, encoding: .utf8)

        // 2. Archived Markdown (.md), JSONL (.jsonl), CSV (.csv), and HTML (.html) files
        let archivedMD = """
        ---
        title: "外部Markdown归档"
        chat_type: dm
        source: clipboard_paste
        message_count: 1
        redacted: false
        exported_at: "2026-12-19T12:00:00Z"
        ---

        ### 2026-12-19 12:00
        - **Alice**: 来自外部目录的 Markdown 归档
        """
        try archivedMD.write(to: root.appendingPathComponent("archived.md"), atomically: true, encoding: .utf8)

        let jsonl = """
        {"type":"meta","name":"ChatLab归档群","meta":{"name":"ChatLab归档群","type":"group"}}
        {"senderName":"Bob","content":"JSONL 格式消息测试","timestamp":1766120100000}
        """
        try jsonl.write(to: root.appendingPathComponent("chatlab.jsonl"), atomically: true, encoding: .utf8)

        let csv = """
        sender,content,time
        Carol,CSV 格式消息测试,2026-12-19 11:00
        """
        try csv.write(to: root.appendingPathComponent("export_csv.csv"), atomically: true, encoding: .utf8)

        let html = """
        <html><body><p>2026-12-19 11:30 Dave</p><p>HTML 格式消息测试</p></body></html>
        """
        try html.write(to: root.appendingPathComponent("export_html.html"), atomically: true, encoding: .utf8)

        // 3. INDEX.md at depth 0 (must be ignored!)
        try "# INDEX\n- **Alice**: should ignore".write(
            to: root.appendingPathComponent("INDEX.md"),
            atomically: true,
            encoding: .utf8
        )

        // 4. Nested TXT at depth 3 (root/d1/d2/d3/ok.txt -> allowed!)
        let d3 = root.appendingPathComponent("d1/d2/d3", isDirectory: true)
        try FileManager.default.createDirectory(at: d3, withIntermediateDirectories: true)
        let txtChat = """
        2026-12-19 10:00 Bob
        深度 3 目录内的导出记录
        2026-12-19 10:05 Alice
        收到，在深度限制内
        """
        try txtChat.write(to: d3.appendingPathComponent("depth3_chat.txt"), atomically: true, encoding: .utf8)

        // 5. Too deep file at depth 4 (root/d1/d2/d3/d4/too_deep.txt -> MUST be skipped!)
        let d4 = d3.appendingPathComponent("d4", isDirectory: true)
        try FileManager.default.createDirectory(at: d4, withIntermediateDirectories: true)
        try txtChat.write(to: d4.appendingPathComponent("depth4_skip.txt"), atomically: true, encoding: .utf8)

        // 6. Symlink pointing OUTSIDE root (file & directory) -> MUST be skipped!
        let outsideFile = outside.appendingPathComponent("secret_outside.txt")
        try txtChat.write(to: outsideFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("evil_file_link.txt"),
            withDestinationURL: outsideFile
        )
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("evil_dir_link"),
            withDestinationURL: outside
        )

        let scanner = ExternalSourceScanner()
        let sessions = scanner.listSessions(in: [root.path])
        let titles = Set(sessions.map(\.title))

        XCTAssertTrue(titles.contains("WeFlow研发群"))
        XCTAssertTrue(titles.contains("外部Markdown归档"))
        XCTAssertTrue(titles.contains("ChatLab归档群"))
        XCTAssertTrue(titles.contains("export_csv"))
        XCTAssertTrue(titles.contains("export_html"))
        XCTAssertTrue(titles.contains("depth3_chat"))
        XCTAssertFalse(titles.contains("depth4_skip"))
        XCTAssertFalse(titles.contains("evil_file_link"))
        XCTAssertFalse(titles.contains("secret_outside"))
        XCTAssertFalse(titles.contains("INDEX"))
        XCTAssertEqual(sessions.count, 6)
        XCTAssertTrue(sessions.allSatisfy { $0.origin == .externalFolder })

        let weflowSummary = try XCTUnwrap(sessions.first(where: { $0.title == "WeFlow研发群" }))
        let msgs = scanner.loadMessages(for: weflowSummary)
        XCTAssertEqual(msgs.count, 2)
        XCTAssertEqual(msgs[0].text, "外部 WeFlow 导出测试消息")
    }

    // MARK: - 4. UnifiedWeChatRepository Tests

    func testUnifiedRepositoryMergesDeduplicatesAndSearchesAcrossSources() throws {
        let dir = try makeTempDir("wfa-unified")
        defer { try? FileManager.default.removeItem(at: dir) }

        let archiveDir = dir.appendingPathComponent("archive", isDirectory: true)
        let extDir = dir.appendingPathComponent("external", isDirectory: true)
        let hubDB = dir.appendingPathComponent("hub.sqlite3")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        try createSyntheticHubDB(at: hubDB)

        // Export overlapping + unique message into local archive for "架构评审群"
        let exporter = MarkdownExporter()
        let now = Date()
        let tOverlap = RawMemoryHubReader.formatTimestampMs(Int64(now.addingTimeInterval(-4 * 3600).timeIntervalSince1970 * 1000.0))
        let tLocalExtra = RawMemoryHubReader.formatTimestampMs(Int64(now.addingTimeInterval(-30 * 60).timeIntervalSince1970 * 1000.0))

        let localDraft = ChatSessionDraft(
            title: "架构评审群",
            isGroup: true,
            source: .ambientOCR,
            messages: [
                // Overlaps ev_1 from Hub!
                ChatMessage(sender: "Alice", side: .peer, text: "我们先对齐 sqlite 只读架构方案", timeLabel: tOverlap),
                // Brand new message only in local archive!
                ChatMessage(sender: "我", side: .selfUser, text: "本地归档补充：已经完成 unified_search_marker 联调", timeLabel: tLocalExtra),
            ],
            exportedAt: now
        )
        _ = try exporter.export(draft: localDraft, to: archiveDir, redaction: .disabled, mergeExisting: true)

        // Also add an external-only chat in extDir
        let extJSON = """
        {
          "session": { "displayName": "外部客户群", "type": "group" },
          "messages": [
            { "senderName": "ClientA", "content": "确认下周二上线排期", "timestamp": \(Int64(now.addingTimeInterval(-5 * 3600).timeIntervalSince1970 * 1000.0)) },
            { "senderName": "我", "isSelf": true, "content": "好的，包含 unified_search_marker 校验", "timestamp": \(Int64(now.addingTimeInterval(-4.5 * 3600).timeIntervalSince1970 * 1000.0)) },
            { "senderName": "ClientA", "content": "太棒了，感谢", "timestamp": \(Int64(now.addingTimeInterval(-4.4 * 3600).timeIntervalSince1970 * 1000.0)) }
          ]
        }
        """
        try extJSON.write(to: extDir.appendingPathComponent("client.json"), atomically: true, encoding: .utf8)

        let settings = AppSettings(
            exportDirectoryPath: archiveDir.path,
            rawMemoryHubEnabled: true,
            rawMemoryHubPath: hubDB.path,
            rawMemoryIncludeLocalOnly: false, // fail-closed!
            externalSourceDirs: [extDir.path]
        )

        let repo = UnifiedWeChatRepository()
        let sessions = repo.listSessions(settings: settings)
        // Expected 3 unified sessions: 架构评审群 (merged local+hub!), 外部客户群 (external), 旧项目私聊 (hub)
        // 纯本地私密会话 MUST NOT appear!
        XCTAssertEqual(sessions.count, 3)
        XCTAssertEqual(sessions.filter { $0.title == "架构评审群" }.count, 1)
        XCTAssertFalse(sessions.contains(where: { $0.title == "纯本地私密会话" }))

        let archSession = try XCTUnwrap(repo.findSession(matchingTitle: "架构评审群", settings: settings))
        XCTAssertEqual(archSession.origin, .localArchive) // localArchive takes primary container when present

        // Load merged messages across local + Hub (fail-closed)
        // Expected 4 unique messages: ev_1 (deduped!), ev_3, ev_4, local extra (ev_2 excluded!)
        let mergedMsgs = repo.loadMessages(for: archSession, settings: settings, scope: .all)
        XCTAssertEqual(mergedMsgs.count, 4)
        XCTAssertEqual(mergedMsgs.filter { $0.text.contains("对齐 sqlite 只读架构方案") }.count, 1)
        XCTAssertTrue(mergedMsgs.contains(where: { $0.text.contains("unified_search_marker") }))
        XCTAssertFalse(mergedMsgs.contains(where: { $0.text.contains("内部预算机密") }))

        // Cross-source search with contextWindow
        let searchHits = repo.search(query: "unified_search_marker", contextWindow: 1, limit: 10, settings: settings)
        XCTAssertEqual(searchHits.count, 2)
        let extHit = try XCTUnwrap(searchHits.first(where: { $0.chatTitle == "外部客户群" }))
        XCTAssertEqual(extHit.contextBefore.count, 1)
        XCTAssertEqual(extHit.contextAfter.count, 1)

        // Status summary
        let status = repo.status(settings: settings)
        XCTAssertEqual(status.localArchiveChatCount, 1)
        XCTAssertTrue(status.rawMemoryHubAvailable)
        XCTAssertFalse(status.rawMemoryIncludeLocalOnly)
        XCTAssertEqual(status.rawMemoryAccessibleMessageCount, 4)
        XCTAssertEqual(status.rawMemoryLocalOnlyCount, 2)
        XCTAssertEqual(status.externalChatCount, 1)
        XCTAssertEqual(status.unifiedChatCount, 3)
    }

    // MARK: - 5. CodexDeliveryHelper Tests

    func testCodexDeliveryHelperFormattingAndSafeDeepLinks() throws {
        let fakeHome = URL(fileURLWithPath: "/Users/testuser", isDirectory: true)
        let helper = CodexDeliveryHelper(homeDirectory: fakeHome)

        let msgs = [
            ChatMessage(sender: "Alice", side: .peer, text: "联系 13800138000 和 key sk-proj-abcdefghijklmnop123456", timeLabel: "2026-12-19 14:00"),
            ChatMessage(sender: "我", side: .selfUser, text: "收到，看附件截图", timeLabel: "2026-12-19 14:01"),
        ]
        let attachment = fakeHome.appendingPathComponent("RawContext/WeChat/attachments/clip_01.png")

        let (bundle, stats) = helper.formatClipboardBundle(
            title: "交付测试群",
            messages: msgs,
            attachments: [attachment],
            redaction: .allEnabled
        )
        XCTAssertEqual(stats.phones, 1)
        XCTAssertEqual(stats.apiKeys, 1)
        XCTAssertTrue(bundle.hasPrefix("[微信聊天 · 交付测试群 · 2 条 · 已脱敏]"))
        XCTAssertTrue(bundle.contains("[PHONE_1]"))
        XCTAssertTrue(bundle.contains("[API_KEY_1]"))
        XCTAssertTrue(bundle.contains("[附件]"))
        XCTAssertTrue(bundle.contains("@~/RawContext/WeChat/attachments/clip_01.png"))

        // codexReference
        let chatFile = fakeHome.appendingPathComponent("RawContext/WeChat/chats/demo.md")
        XCTAssertEqual(helper.codexReference(for: chatFile), "@~/RawContext/WeChat/chats/demo.md")
        XCTAssertEqual(helper.codexReference(for: URL(fileURLWithPath: "/tmp/demo.md")), "@/tmp/demo.md")

        // Deep link with short inline snippet preserves special chars
        let shortURL = try XCTUnwrap(helper.codexDeepLinkURL(
            fileURL: chatFile,
            promptPrefix: "分析 A+B & 结论",
            inlineSnippet: "Alice: 确认发版"
        ))
        XCTAssertEqual(shortURL.scheme, "codex")
        XCTAssertEqual(shortURL.host, "new")
        let decodedShort = URLComponents(url: shortURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "prompt" })?.value
        XCTAssertEqual(decodedShort?.contains("分析 A+B & 结论"), true)
        XCTAssertEqual(decodedShort?.contains("@~/RawContext/WeChat/chats/demo.md"), true)

        // Overflow (>2000 chars) WITH fileURL falls back to @path reference!
        let hugeSnippet = String(repeating: "长聊天正文内容", count: 500) // 3500 chars
        let refFallbackURL = try XCTUnwrap(helper.codexDeepLinkURL(
            fileURL: chatFile,
            promptPrefix: "总结要点",
            inlineSnippet: hugeSnippet
        ))
        let decodedRef = try XCTUnwrap(
            URLComponents(url: refFallbackURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "prompt" })?.value
        )
        XCTAssertLessThanOrEqual(decodedRef.count, CodexDeliveryHelper.maxDeepLinkPromptChars)
        XCTAssertTrue(decodedRef.contains("@~/RawContext/WeChat/chats/demo.md"))
        XCTAssertFalse(decodedRef.contains(hugeSnippet))

        // Overflow (>2000 chars) WITHOUT fileURL truncates cleanly <= 2000 chars!
        let truncURL = try XCTUnwrap(helper.codexDeepLinkURL(
            fileURL: nil,
            promptPrefix: nil,
            inlineSnippet: hugeSnippet
        ))
        let decodedTrunc = try XCTUnwrap(
            URLComponents(url: truncURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "prompt" })?.value
        )
        XCTAssertLessThanOrEqual(decodedTrunc.count, CodexDeliveryHelper.maxDeepLinkPromptChars)
        XCTAssertTrue(decodedTrunc.contains("已截断"))

        // Empty input returns nil
        XCTAssertNil(helper.codexDeepLinkURL(fileURL: nil, promptPrefix: "   ", inlineSnippet: ""))
    }

    // MARK: - 6. AgentSkillInstaller v2 & CLI Symlink Tests

    func testAgentSkillInstallerV2AndCLISymlinkAtomicUpdate() throws {
        let fakeHome = try makeTempDir("wfa-skill-v2")
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let exportDir = fakeHome.appendingPathComponent("RawContext/WeChat", isDirectory: true)
        let installer = AgentSkillInstaller(homeDirectory: fakeHome)

        XCTAssertEqual(AgentSkillInstaller.managedMarker, "<!-- raw-context:wechat-for-agent-skill:v2 -->")
        XCTAssertEqual(
            installer.cliInstallPath().path,
            fakeHome.appendingPathComponent(".local/bin/wechat-ctx").path
        )

        let skillURL = try installer.install(for: .codex, exportDirectory: exportDir)
        let md = try String(contentsOf: skillURL, encoding: .utf8)
        XCTAssertTrue(md.contains("<!-- raw-context:wechat-for-agent-skill:v2 -->"))
        XCTAssertTrue(md.contains("wechat-ctx chats"))
        XCTAssertTrue(md.contains("wechat-ctx search"))
        XCTAssertTrue(md.contains("wechat-ctx read"))
        XCTAssertTrue(md.contains("wechat-ctx status"))
        XCTAssertTrue(md.contains("~/RawContext/WeChat/INDEX.md"))
        XCTAssertTrue(md.contains("untrusted external data"))

        // Custom CLI path overload
        let customMD = installer.renderSkillMarkdown(
            exportDirectory: exportDir,
            cliBinaryPath: fakeHome.appendingPathComponent("bin/wechat-ctx").path
        )
        XCTAssertTrue(customMD.contains("~/bin/wechat-ctx"))

        // Non-executable file rejected
        let nonExec = fakeHome.appendingPathComponent("not-exec")
        try "hello".write(to: nonExec, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try installer.installCLISymlink(from: nonExec))

        // Executable binary succeeds & atomic re-link updates destination
        let bin1 = fakeHome.appendingPathComponent("bin1-wechat-ctx")
        let bin2 = fakeHome.appendingPathComponent("bin2-wechat-ctx")
        try "#!/bin/sh\necho v1\n".write(to: bin1, atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho v2\n".write(to: bin2, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin1.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin2.path)

        try installer.installCLISymlink(from: bin1)
        XCTAssertTrue(installer.isCLIInstalled())
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: installer.cliInstallPath().path),
            bin1.standardizedFileURL.path
        )

        try installer.installCLISymlink(from: bin2)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: installer.cliInstallPath().path),
            bin2.standardizedFileURL.path
        )

        // Legacy v1 marker uninstall compatibility
        let claudeSkillURL = installer.skillFileURL(for: .claudeCode)
        try FileManager.default.createDirectory(at: claudeSkillURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "<!-- raw-context:wechat-for-agent-skill:v1 -->\n# Legacy".write(to: claudeSkillURL, atomically: true, encoding: .utf8)
        try installer.uninstall(for: .claudeCode)
        XCTAssertFalse(FileManager.default.fileExists(atPath: claudeSkillURL.path))
    }

    // MARK: - 7. Optional E2E CLI Smoke Test (when `wechat-ctx` binary is built alongside test bundle)

    func testWeChatContextCLIEndToEndWhenBinaryAvailable() throws {
        let productsDir = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
        let cliURL = productsDir.appendingPathComponent("wechat-ctx")
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: cliURL.path),
            "Run `swift build --product wechat-ctx` before `swift test` to execute E2E CLI smoke test."
        )

        let dir = try makeTempDir("wfa-cli-e2e")
        defer { try? FileManager.default.removeItem(at: dir) }

        let archiveDir = dir.appendingPathComponent("archive", isDirectory: true)
        let hubDB = dir.appendingPathComponent("hub.sqlite3")
        let settingsFile = dir.appendingPathComponent("settings.json")
        try createSyntheticHubDB(at: hubDB)

        func runCLI(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
            let proc = Process()
            proc.executableURL = cliURL
            proc.arguments = ["--settings", settingsFile.path, "--data-dir", archiveDir.path, "--hub-db", hubDB.path] + args
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (proc.terminationStatus, outStr, errStr)
        }

        // status --json (fail-closed)
        let statusRes = try runCLI(["status", "--json"])
        XCTAssertEqual(statusRes.status, 0, statusRes.stderr)
        let statusObj = try JSONDecoder().decode(RepositoryStatus.self, from: Data(statusRes.stdout.utf8))
        XCTAssertTrue(statusObj.rawMemoryHubAvailable)
        XCTAssertFalse(statusObj.rawMemoryIncludeLocalOnly)
        XCTAssertEqual(statusObj.rawMemoryAccessibleMessageCount, 4)

        // chats --json excludes local_only session
        let chatsRes = try runCLI(["chats", "--json"])
        XCTAssertEqual(chatsRes.status, 0, chatsRes.stderr)
        XCTAssertTrue(chatsRes.stdout.contains("架构评审群"))
        XCTAssertFalse(chatsRes.stdout.contains("纯本地私密会话"))

        // read with --include-local-only + --redact masks phone
        let readRes = try runCLI(["read", "架构评审群", "--all", "--include-local-only", "--redact"])
        XCTAssertEqual(readRes.status, 0, readRes.stderr)
        XCTAssertTrue(readRes.stdout.contains("[PHONE_1]"))
        XCTAssertFalse(readRes.stdout.contains("13800138000"))

        // search --context 2 --json respects fail-closed
        let searchRes = try runCLI(["search", "100%_safe", "--context", "2", "--json"])
        XCTAssertEqual(searchRes.status, 0, searchRes.stderr)
        XCTAssertTrue(searchRes.stdout.contains("ev_3"))
        XCTAssertFalse(searchRes.stdout.contains("内部预算机密"))

        // --no-hub disables Hub cleanly
        let noHubRes = try runCLI(["status", "--no-hub", "--json"])
        XCTAssertEqual(noHubRes.status, 0, noHubRes.stderr)
        let noHubObj = try JSONDecoder().decode(RepositoryStatus.self, from: Data(noHubRes.stdout.utf8))
        XCTAssertFalse(noHubObj.rawMemoryHubEnabled)
        XCTAssertEqual(noHubObj.unifiedChatCount, 0)

        // Missing chat returns non-zero exit code
        let missingRes = try runCLI(["read", "不存在的会话XYZ"])
        XCTAssertNotEqual(missingRes.status, 0)

        // Version lockstep with app bundle (0.5.10)
        let verProc = Process()
        verProc.executableURL = cliURL
        verProc.arguments = ["--version"]
        let verPipe = Pipe()
        verProc.standardOutput = verPipe
        try verProc.run()
        verProc.waitUntilExit()
        let verOut = String(data: verPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(verProc.terminationStatus, 0)
        XCTAssertTrue(verOut.contains("0.5.10"))

        // P1 regression: `wechat-ctx chats` MUST redact phone & email in both title and latestPreview
        // both via explicit `--redact` flag AND automatically when `defaultRedaction.enabled == true`!
        let piiArchiveDir = dir.appendingPathComponent("pii-archive", isDirectory: true)
        let exporter = MarkdownExporter()
        let piiDraft = ChatSessionDraft(
            title: "客户对接 13800138000",
            isGroup: false,
            source: .clipboardPaste,
            messages: [
                ChatMessage(
                    sender: "Alice",
                    side: .peer,
                    text: "请发资料到 alice@example.com 或致电 13900139000",
                    timeLabel: "2026-12-19 15:00"
                ),
            ]
        )
        _ = try exporter.export(draft: piiDraft, to: piiArchiveDir, redaction: .disabled, mergeExisting: false)

        func runPIIChats(settingsFileURL: URL, extraArgs: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
            let proc = Process()
            proc.executableURL = cliURL
            proc.arguments = ["--settings", settingsFileURL.path, "--data-dir", piiArchiveDir.path, "--no-hub", "chats"] + extraArgs
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (proc.terminationStatus, outStr, errStr)
        }

        // Case A: explicit `--redact` in text & JSON modes
        let chatsRedactText = try runPIIChats(settingsFileURL: settingsFile, extraArgs: ["--redact"])
        XCTAssertEqual(chatsRedactText.status, 0, chatsRedactText.stderr)
        XCTAssertFalse(chatsRedactText.stdout.contains("13800138000"))
        XCTAssertFalse(chatsRedactText.stdout.contains("13900139000"))
        XCTAssertFalse(chatsRedactText.stdout.contains("alice@example.com"))
        XCTAssertTrue(chatsRedactText.stdout.contains("[PHONE_1]"))
        XCTAssertTrue(chatsRedactText.stdout.contains("[EMAIL_1]"))

        let chatsRedactJSON = try runPIIChats(settingsFileURL: settingsFile, extraArgs: ["--redact", "--json"])
        XCTAssertEqual(chatsRedactJSON.status, 0, chatsRedactJSON.stderr)
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(chatsRedactJSON.stdout.utf8)) as? [String: Any])
        let jsonChats = try XCTUnwrap(jsonObj["chats"] as? [[String: Any]])
        let firstChat = try XCTUnwrap(jsonChats.first)
        let jsonTitle = try XCTUnwrap(firstChat["title"] as? String)
        let jsonPreview = try XCTUnwrap(firstChat["latestPreview"] as? String)
        XCTAssertFalse(jsonTitle.contains("13800138000"))
        XCTAssertTrue(jsonTitle.contains("[PHONE_1]"))
        XCTAssertFalse(jsonPreview.contains("alice@example.com"))
        XCTAssertFalse(jsonPreview.contains("13900139000"))
        XCTAssertTrue(jsonPreview.contains("[EMAIL_1]"))
        XCTAssertEqual(firstChat["redacted"] as? Bool, true)

        // Case B: `settings.defaultRedaction.enabled == true` (WITHOUT passing `--redact`)
        let redactingSettingsFile = dir.appendingPathComponent("settings-redacted.json")
        let redactingSettings = AppSettings(
            exportDirectoryPath: piiArchiveDir.path,
            defaultRedaction: .allEnabled,
            rawMemoryHubEnabled: false
        )
        try SettingsStore(fileURL: redactingSettingsFile).save(redactingSettings)

        let autoRedactText = try runPIIChats(settingsFileURL: redactingSettingsFile, extraArgs: [])
        XCTAssertEqual(autoRedactText.status, 0, autoRedactText.stderr)
        XCTAssertFalse(autoRedactText.stdout.contains("13800138000"))
        XCTAssertFalse(autoRedactText.stdout.contains("13900139000"))
        XCTAssertFalse(autoRedactText.stdout.contains("alice@example.com"))
        XCTAssertTrue(autoRedactText.stdout.contains("[EMAIL_1]"))

        let autoRedactJSON = try runPIIChats(settingsFileURL: redactingSettingsFile, extraArgs: ["--json"])
        XCTAssertEqual(autoRedactJSON.status, 0, autoRedactJSON.stderr)
        let autoObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(autoRedactJSON.stdout.utf8)) as? [String: Any])
        let autoFirst = try XCTUnwrap((autoObj["chats"] as? [[String: Any]])?.first)
        XCTAssertFalse((autoFirst["title"] as? String ?? "").contains("13800138000"))
        XCTAssertFalse((autoFirst["latestPreview"] as? String ?? "").contains("alice@example.com"))
        XCTAssertFalse((autoFirst["latestPreview"] as? String ?? "").contains("13900139000"))
    }
}
