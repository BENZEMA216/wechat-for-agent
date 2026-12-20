import Darwin
import Foundation
import SQLite3
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

/// Permanent QA regression test suite covering PrivacyRedactor, SettingsStore, TextSanitizer,
/// MarkdownExporter, ArchiveCoordinator, RawMemoryHubReader, ExternalSourceScanner, and wechat-ctx CLI.
final class CoreCLIQARegressionTests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Privacy Redaction Regression Tests

    func testPrivacyRedactorValidAndInvalidIDCardsBankCardsAndCJKBoundaries() {
        let redactor = PrivacyRedactor()
        let draft = ChatSessionDraft(
            title: "边界测试",
            isGroup: false,
            source: .clipboardPaste,
            messages: [
                ChatMessage(
                    sender: "Alice",
                    side: .peer,
                    text: "卡号4111111111111111请查收，身份证11010519491231002x已发，无效身份证110105194912310021，订单1234567890123456"
                ),
                ChatMessage(
                    sender: "Bob",
                    side: .peer,
                    text: "手机+86 138 0013 8000 和 8613800138000 以及 138-0013-8000 都指向同一人；发给alice@example.com吧"
                ),
            ]
        )
        let (out, stats) = redactor.redact(draft, options: .allEnabled)
        XCTAssertEqual(stats.bankCards, 1)
        XCTAssertEqual(stats.idCards, 1)
        XCTAssertEqual(stats.phones, 1)
        XCTAssertEqual(stats.emails, 1)
        XCTAssertTrue(out.messages[0].text.contains("卡号[BANK_CARD_1]请查收"))
        XCTAssertTrue(out.messages[0].text.contains("身份证[ID_CARD_1]已发"))
        XCTAssertTrue(out.messages[0].text.contains("110105194912310021"))
        XCTAssertTrue(out.messages[0].text.contains("1234567890123456"))
        XCTAssertFalse(out.messages[1].text.contains("13800138000"))
        XCTAssertFalse(out.messages[1].text.contains("alice@example.com"))
        XCTAssertTrue(out.messages[1].text.contains("发给[EMAIL_1]吧"))
    }

    func testPrivacyRedactorTrailingPeriodEmailIsRedacted() {
        let redactor = PrivacyRedactor()
        let draft = ChatSessionDraft(
            title: "Email Sentence Boundary",
            isGroup: false,
            source: .clipboardPaste,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "Please contact alice@example.com."),
                ChatMessage(sender: "Bob", side: .peer, text: "Also cc bob.smith+dev@sub.example.co.uk."),
            ]
        )
        let (out, stats) = redactor.redact(draft, options: .allEnabled)
        XCTAssertEqual(stats.emails, 2)
        XCTAssertFalse(out.messages[0].text.contains("alice@example.com"))
        XCTAssertFalse(out.messages[1].text.contains("bob.smith+dev@sub.example.co.uk"))
        XCTAssertTrue(out.messages[0].text.contains("[EMAIL_1]."))
        XCTAssertTrue(out.messages[1].text.contains("[EMAIL_2]."))
    }

    func testPrivacyRedactorBankCardPrecededBySpaceSeparatedNumberIsRedacted() {
        let redactor = PrivacyRedactor()
        let draft = ChatSessionDraft(
            title: "Bank Card Boundary",
            isGroup: false,
            source: .clipboardPaste,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "2026 4111 1111 1111 1111"),
                ChatMessage(sender: "Bob", side: .peer, text: "金额 500 4111-1111-1111-1111 请核对"),
            ]
        )
        let (out, stats) = redactor.redact(draft, options: .allEnabled)
        XCTAssertEqual(stats.bankCards, 1)
        XCTAssertEqual(out.messages[0].text, "2026 [BANK_CARD_1]")
        XCTAssertEqual(out.messages[1].text, "金额 500 [BANK_CARD_1] 请核对")
    }

    func testPrivacyRedactorJWTBearerGitHubAWSAndURLQuerySecretsAreRedacted() {
        let redactor = PrivacyRedactor()
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
        let draft = ChatSessionDraft(
            title: "Secrets",
            isGroup: false,
            source: .clipboardPaste,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "Authorization: Bearer tok_live_secret_9876543210abcdef"),
                ChatMessage(sender: "Alice", side: .peer, text: "JWT is \(jwt)"),
                ChatMessage(sender: "Alice", side: .peer, text: "GitHub OAuth gho_1234567890abcdefghij1234567890 and AWS ASIA1234567890ABCDEF"),
                ChatMessage(
                    sender: "Alice",
                    side: .peer,
                    text: "Webhook: https://api.example.com/hook?api_key=secretkey_9999999999999999&token=tok_abcdef1234567890",
                    sharedURL: "https://api.example.com/hook?api_key=secretkey_9999999999999999&token=tok_abcdef1234567890"
                ),
            ]
        )
        let (out, _) = redactor.redact(draft, options: .allEnabled)
        XCTAssertFalse(out.messages[0].text.contains("tok_live_secret_9876543210abcdef"))
        XCTAssertTrue(out.messages[0].text.contains("Bearer [API_KEY_"))
        XCTAssertFalse(out.messages[1].text.contains(jwt))
        XCTAssertFalse(out.messages[2].text.contains("gho_1234567890abcdefghij1234567890"))
        XCTAssertFalse(out.messages[2].text.contains("ASIA1234567890ABCDEF"))
        XCTAssertFalse(out.messages[3].text.contains("secretkey_9999999999999999"))
        XCTAssertFalse(out.messages[3].text.contains("tok_abcdef1234567890"))
        XCTAssertFalse(out.messages[3].sharedURL?.contains("tok_abcdef1234567890") == true)
    }

    func testPrivacyRedactorSelfSenderAndInternationalPhones() {
        let redactor = PrivacyRedactor()
        let draft = ChatSessionDraft(
            title: "Phones",
            isGroup: false,
            source: .fileImport,
            messages: [
                ChatMessage(sender: "alice@example.com", side: .selfUser, text: "我的号码 008613800138000 和美国号码 +1-415-555-0199"),
                ChatMessage(sender: "我", side: .selfUser, text: "确认 +852 9123 4567 和 13800138000"),
            ]
        )
        let (out, stats) = redactor.redact(draft, options: .allEnabled)
        XCTAssertEqual(out.messages[0].sender, "[EMAIL_1]")
        XCTAssertEqual(out.messages[1].sender, "我")
        XCTAssertFalse(out.messages[0].text.contains("13800138000"))
        XCTAssertFalse(out.messages[0].text.contains("415-555-0199"))
        XCTAssertFalse(out.messages[1].text.contains("9123 4567"))
        XCTAssertEqual(stats.phones, 3) // 13800138000 (deduped across 0086/bare) + US + HK
    }

    // MARK: - 2. RawMemoryHubReader & ExternalSourceScanner Fail-Closed Stress

    func testRawMemoryHubReaderZeroDBCorruptLockedReadOnlyDirAndUnknownTiers() throws {
        let dir = try makeTempDir("wfa-qa-hub")
        defer {
            let roDir = dir.appendingPathComponent("ro-dir", isDirectory: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path)
            try? FileManager.default.removeItem(at: dir)
        }

        // Absent DB
        let missing = dir.appendingPathComponent("absent.sqlite3")
        let missingReader = RawMemoryHubReader(databasePath: missing.path)
        XCTAssertFalse(missingReader.isAvailable())
        XCTAssertFalse(missingReader.stats(includeLocalOnly: false).available)
        XCTAssertEqual(missingReader.listSessions(includeLocalOnly: false), [])
        XCTAssertEqual(missingReader.search(query: "test", includeLocalOnly: false), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))

        // Directory at DB path
        let dirAsDB = dir.appendingPathComponent("dir_as_db.sqlite3", isDirectory: true)
        try FileManager.default.createDirectory(at: dirAsDB, withIntermediateDirectories: true)
        XCTAssertFalse(RawMemoryHubReader(databasePath: dirAsDB.path).isAvailable())

        // Empty 0-byte file
        let emptyDB = dir.appendingPathComponent("empty.sqlite3")
        FileManager.default.createFile(atPath: emptyDB.path, contents: Data())
        XCTAssertFalse(RawMemoryHubReader(databasePath: emptyDB.path).isAvailable())

        // Corrupt garbage file
        let corruptDB = dir.appendingPathComponent("corrupt.sqlite3")
        try Data("NOT A VALID SQLITE DATABASE 1234567890!!!".utf8).write(to: corruptDB)
        let corruptReader = RawMemoryHubReader(databasePath: corruptDB.path)
        XCTAssertFalse(corruptReader.isAvailable())
        XCTAssertEqual(corruptReader.listSessions(includeLocalOnly: true), [])
        XCTAssertEqual(corruptReader.search(query: "hello", includeLocalOnly: true), [])
        XCTAssertFalse(corruptReader.stats(includeLocalOnly: true).available)

        // Valid SQLite DB without raw_events table
        let noTableDB = dir.appendingPathComponent("notable.sqlite3")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(noTableDB.path, &db), SQLITE_OK)
        sqlite3_exec(db, "CREATE TABLE other (id TEXT PRIMARY KEY);", nil, nil, nil)
        sqlite3_close(db)
        XCTAssertFalse(RawMemoryHubReader(databasePath: noTableDB.path).isAvailable())

        // Incomplete raw_events schema
        let badSchemaDB = dir.appendingPathComponent("badschema.sqlite3")
        db = nil
        XCTAssertEqual(sqlite3_open(badSchemaDB.path, &db), SQLITE_OK)
        sqlite3_exec(db, "CREATE TABLE raw_events (id TEXT PRIMARY KEY, body_text TEXT);", nil, nil, nil)
        sqlite3_close(db)
        let badSchemaReader = RawMemoryHubReader(databasePath: badSchemaDB.path)
        XCTAssertTrue(badSchemaReader.isAvailable())
        XCTAssertEqual(badSchemaReader.listSessions(includeLocalOnly: false), [])
        XCTAssertEqual(badSchemaReader.search(query: "x", includeLocalOnly: false), [])

        // Unknown privacy tiers fail closed + 0o444 DB in 0o555 read-only dir
        let roDir = dir.appendingPathComponent("ro-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        let validDB = roDir.appendingPathComponent("hub.sqlite3")
        db = nil
        XCTAssertEqual(sqlite3_open(validDB.path, &db), SQLITE_OK)
        let ddl = """
        CREATE TABLE raw_events (
            id TEXT PRIMARY KEY, source TEXT, connector TEXT, source_id TEXT, kind TEXT,
            t_start INTEGER, t_end INTEGER, actor TEXT, privacy_tier TEXT, title TEXT,
            body_text TEXT, event_json TEXT, deleted INTEGER DEFAULT 0
        );
        INSERT INTO raw_events VALUES
            ('e1','wechat','c','s1','message',1766120000000,1766120000000,'Alice','shareable','公开群','公开消息','{"context":{"session_name":"公开群","is_group":true}}',0),
            ('e2','wechat','c','s2','message',1766120001000,1766120001000,'Bob','vault','保险库群','极密vault内容','{"context":{"session_name":"保险库群","is_group":true}}',0),
            ('e3','wechat','c','s3','message',1766120002000,1766120002000,'Carol','secret','秘密群','极密secret内容','{"context":{"session_name":"秘密群","is_group":true}}',0);
        """
        XCTAssertEqual(sqlite3_exec(db, ddl, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: validDB.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)

        let roReader = RawMemoryHubReader(databasePath: validDB.path)
        XCTAssertTrue(roReader.isAvailable())
        let sessionsOpen = roReader.listSessions(includeLocalOnly: true)
        XCTAssertEqual(sessionsOpen.count, 1)
        XCTAssertEqual(sessionsOpen.first?.title, "公开群")
        XCTAssertTrue(roReader.search(query: "极密", includeLocalOnly: true).isEmpty)

        // Exclusively locked DB fails gracefully without crash
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: validDB.path)
        var lockDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(validDB.path, &lockDB), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(lockDB, "BEGIN EXCLUSIVE;", nil, nil, nil), SQLITE_OK)
        defer {
            sqlite3_exec(lockDB, "ROLLBACK;", nil, nil, nil)
            sqlite3_close(lockDB)
        }
        XCTAssertEqual(roReader.listSessions(includeLocalOnly: false), [])
    }

    func testExternalSourceScannerSymlinkLoopsMalformedFilesAndValidFormats() throws {
        let root = try makeTempDir("wfa-qa-ext")
        let outside = try makeTempDir("wfa-qa-ext-outside")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let sub = root.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: sub.appendingPathComponent("loop"), withDestinationURL: root)

        let secret = outside.appendingPathComponent("secret.json")
        try #"{"messages":[{"senderName":"Eve","content":"should never be read"}]}"#.write(to: secret, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: sub.appendingPathComponent("escape.json"), withDestinationURL: secret)

        try "{not valid json".write(to: root.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)
        try "sender,content\n\"Alice,unclosed quote".write(to: root.appendingPathComponent("broken.csv"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]).write(to: root.appendingPathComponent("binary.json"))
        FileManager.default.createFile(atPath: root.appendingPathComponent("empty.txt").path, contents: Data())

        let validTxt = """
        2026-12-19 10:00 Alice
        正常导出消息一条
        """
        try validTxt.write(to: sub.appendingPathComponent("good_chat.txt"), atomically: true, encoding: .utf8)

        let scanner = ExternalSourceScanner()
        let sessions = scanner.listSessions(in: [root.path])
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.title, "good_chat")
    }

    // MARK: - 3. SettingsStore Persistence, 0o600 Permissions & Fail-Closed Corruption

    func testSettingsStoreForwardCompatibilityUnknownFields() throws {
        let dir = try makeTempDir("wfa-qa-settings-fwd")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let futureJSON = """
        {
          "ambientEnabled": false,
          "excludedTitles": ["私密群"],
          "futureUnknownFlag": true,
          "futureNestedObject": { "x": 42 }
        }
        """
        try futureJSON.write(to: file, atomically: true, encoding: .utf8)
        let loaded = SettingsStore(fileURL: file).load()
        XCTAssertFalse(loaded.ambientEnabled)
        XCTAssertEqual(loaded.excludedTitles, ["私密群"])
    }

    func testSettingsStorePermissions0600AndFailClosedOnCorruptJSON() throws {
        let dir = try makeTempDir("wfa-qa-settings-sec")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let store = SettingsStore(fileURL: file)

        var custom = AppSettings()
        custom.excludedTitles = ["家人私密群"]
        custom.defaultRedaction = .allEnabled
        try store.save(custom)

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(perms & 0o077, 0, "settings.json must be 0o600, got 0o\(String(perms, radix: 8))")

        // Corrupt JSON must back up AND fail closed
        try "{corrupt json!!!".write(to: file, atomically: true, encoding: .utf8)
        let fallback = store.load()

        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(entries.contains(where: { $0.hasPrefix("settings.json.corrupt-") }))
        XCTAssertFalse(fallback.ambientEnabled)
        XCTAssertFalse(fallback.clipboardAutoArchiveEnabled)
        XCTAssertTrue(fallback.defaultRedaction.enabled)
        XCTAssertFalse(fallback.allowsAmbientCapture(forTitle: "家人私密群"))
        XCTAssertFalse(fallback.allowsAmbientCapture(forTitle: "任意普通群"))
    }

    // MARK: - 4. MarkdownExporter: Slug Collisions, 0o600 Perms, Redaction Co-reference, Chronological Merge & Scope Filter

    func testMarkdownExporterSlugCollisionSeparationPermissionsAndIdenticalTitleMerge() throws {
        let root = try makeTempDir("wfa-qa-slug")
        defer { try? FileManager.default.removeItem(at: root) }
        let exporter = MarkdownExporter()

        // Distinct punctuation-colliding titles stay separate
        let chatA = ChatSessionDraft(
            title: "Team A/B",
            isGroup: true,
            source: .clipboardPaste,
            messages: [ChatMessage(sender: "Alice", side: .peer, text: "来自 A/B 群的独立讨论", timeLabel: "2026-12-19 10:00")]
        )
        let chatB = ChatSessionDraft(
            title: "Team A:B",
            isGroup: true,
            source: .clipboardPaste,
            messages: [ChatMessage(sender: "Bob", side: .peer, text: "来自 A:B 群的完全不同会话", timeLabel: "2026-12-19 10:05")]
        )
        let resA = try exporter.export(draft: chatA, to: root, redaction: .disabled, mergeExisting: true)
        let resB = try exporter.export(draft: chatB, to: root, redaction: .disabled, mergeExisting: true)
        XCTAssertNotEqual(resA.summary.fileURL.standardizedFileURL.path, resB.summary.fileURL.standardizedFileURL.path)

        // Second export of Team A:B merges cleanly into its OWN disambiguated file
        let chatB2 = ChatSessionDraft(
            title: "Team A:B (5)",
            isGroup: true,
            source: .clipboardPaste,
            messages: [ChatMessage(sender: "Bob", side: .peer, text: "A:B 群的第二条消息", timeLabel: "2026-12-19 10:10")]
        )
        let resB2 = try exporter.export(draft: chatB2, to: root, redaction: .disabled, mergeExisting: true)
        XCTAssertEqual(resB2.summary.fileURL.path, resB.summary.fileURL.path)
        XCTAssertEqual(resB2.summary.messageCount, 2)

        // Case-insensitive APFS collision ("DevOps" vs "devops") stays separate
        let resUpper = try exporter.export(
            draft: ChatSessionDraft(title: "DevOps", isGroup: true, source: .clipboardPaste, messages: [ChatMessage(sender: "A", side: .peer, text: "第一条运维同步消息")]),
            to: root
        )
        let resLower = try exporter.export(
            draft: ChatSessionDraft(title: "devops", isGroup: true, source: .clipboardPaste, messages: [ChatMessage(sender: "B", side: .peer, text: "来自小写 devops 群的独立内容")]),
            to: root
        )
        XCTAssertNotEqual(resUpper.summary.fileURL.lastPathComponent.lowercased(), resLower.summary.fileURL.lastPathComponent.lowercased())

        // Identical normalized title ("DevOps (12)") merges into "DevOps" cleanly
        let resUpper2 = try exporter.export(
            draft: ChatSessionDraft(title: "DevOps (12)", isGroup: true, source: .clipboardPaste, messages: [ChatMessage(sender: "A", side: .peer, text: "第二条发版确认消息")]),
            to: root
        )
        XCTAssertEqual(resUpper2.summary.fileURL.path, resUpper.summary.fileURL.path)
        XCTAssertEqual(resUpper2.summary.messageCount, 2)

        // Emoji-only distinct titles remain distinct
        let resEA = try exporter.export(
            draft: ChatSessionDraft(title: "🎉", isGroup: false, source: .clipboardPaste, messages: [ChatMessage(sender: "A", side: .peer, text: "hello1")]),
            to: root
        )
        let resEB = try exporter.export(
            draft: ChatSessionDraft(title: "🔥", isGroup: false, source: .clipboardPaste, messages: [ChatMessage(sender: "B", side: .peer, text: "hello2")]),
            to: root
        )
        XCTAssertNotEqual(resEA.summary.fileURL.path, resEB.summary.fileURL.path)
        XCTAssertEqual(exporter.listExportedChats(in: root).count, 6)

        // Archived Markdown file must have 0o600 permissions
        let attrs = try FileManager.default.attributesOfItem(atPath: resA.summary.fileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(perms & 0o077, 0, "Archived chat Markdown must be 0o600, got 0o\(String(perms, radix: 8))")
    }

    func testMarkdownExporterIncrementalRedactedMergePreservesCoreference() throws {
        let root = try makeTempDir("wfa-qa-redact-merge")
        defer { try? FileManager.default.removeItem(at: root) }
        let exporter = MarkdownExporter()

        let batch1 = ChatSessionDraft(
            title: "跟进群",
            isGroup: true,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "Alice 手机 13800138000", timeLabel: "2026-12-19 10:00"),
                ChatMessage(sender: "Bob", side: .peer, text: "Bob 手机 13900139000", timeLabel: "2026-12-19 10:01"),
            ]
        )
        let res1 = try exporter.export(draft: batch1, to: root, redaction: .allEnabled, mergeExisting: true)
        XCTAssertTrue(res1.markdown.contains("Alice 手机 [PHONE_1]"))
        XCTAssertTrue(res1.markdown.contains("Bob 手机 [PHONE_2]"))

        // Second flush sees Bob's message + a new message referencing Bob's phone + a brand-new phone
        let batch2 = ChatSessionDraft(
            title: "跟进群",
            isGroup: true,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: "Bob", side: .peer, text: "Bob 手机 13900139000", timeLabel: "2026-12-19 10:01"),
                ChatMessage(sender: "我", side: .selfUser, text: "收到，稍后联系 13900139000，备用 13700137000", timeLabel: "2026-12-19 10:02"),
            ]
        )
        let res2 = try exporter.export(draft: batch2, to: root, redaction: .allEnabled, mergeExisting: true)
        XCTAssertEqual(res2.summary.messageCount, 3)
        XCTAssertFalse(res2.markdown.contains("收到，稍后联系 [PHONE_1]"))
        XCTAssertTrue(res2.markdown.contains("收到，稍后联系 [PHONE_2]"))
        XCTAssertFalse(res2.markdown.contains("13700137000"))
    }

    func testChronologicalBackfillMergeAndScopeFiltering() {
        // Stored has newer messages M3..M4; upward backfill returns older M1..M3 + genuine repeated "收到"
        let stored = [
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-19 14:00"),
            ChatMessage(sender: "我", side: .selfUser, text: "最新一条确认", timeLabel: "2026-12-19 14:05"),
        ]
        let backfill = [
            ChatMessage(sender: "Bob", side: .peer, text: "早上的背景说明", timeLabel: "2026-12-19 09:00"),
            ChatMessage(sender: "Bob", side: .peer, text: "收到", timeLabel: "2026-12-19 09:05"),
            ChatMessage(sender: "Alice", side: .peer, text: "收到", timeLabel: "2026-12-19 14:00"),
        ]

        let merged = MarkdownExporter.mergeChronologicalMessages(stored: stored, fresh: backfill, redaction: .disabled)
        XCTAssertEqual(merged.map(\.text), ["早上的背景说明", "收到", "收到", "最新一条确认"])
        XCTAssertEqual(merged[1].sender, "Bob")
        XCTAssertEqual(merged[2].sender, "Alice")

        // Unstamped historical messages must NOT leak into .today or .last7Days when stamped recent messages exist
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let refDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 18, minute: 0))!
        let mixed = [
            ChatMessage(sender: "Bob", side: .peer, text: "很久以前无时间戳的消息", timeLabel: nil),
            ChatMessage(sender: "Bob", side: .peer, text: "15 天前的旧消息", timeLabel: "2026-12-04 10:00"),
            ChatMessage(sender: "Alice", side: .peer, text: "3 天前的消息", timeLabel: "2026-12-16 12:00"),
            ChatMessage(sender: "我", side: .selfUser, text: "今天的消息", timeLabel: "2026-12-19 15:00"),
        ]
        let todayOnly = MarkdownExporter.filterMessagesByScope(.today, messages: mixed, referenceDate: refDate)
        XCTAssertEqual(todayOnly.map(\.text), ["今天的消息"])

        let last7d = MarkdownExporter.filterMessagesByScope(.last7Days, messages: mixed, referenceDate: refDate)
        XCTAssertEqual(last7d.map(\.text), ["3 天前的消息", "今天的消息"])

        // Chronological merge with redaction enabled preserves order AND co-reference without leaking PII
        let storedRedacted = [
            ChatMessage(sender: "Alice", side: .peer, text: "联系 [PHONE_1] 确认接口", timeLabel: "2026-12-19 14:00"),
        ]
        let freshRaw = [
            ChatMessage(sender: "Bob", side: .peer, text: "早上发了邮箱 bob@example.com. 请查收", timeLabel: "2026-12-19 09:00"),
            ChatMessage(sender: "Alice", side: .peer, text: "联系 13800138000 确认接口", timeLabel: "2026-12-19 14:00"),
            ChatMessage(sender: "我", side: .selfUser, text: "回拨 13800138000 没接", timeLabel: "2026-12-19 14:05"),
        ]
        let mergedRedacted = MarkdownExporter.mergeChronologicalMessages(
            stored: storedRedacted,
            fresh: freshRaw,
            redaction: .allEnabled
        )
        XCTAssertEqual(mergedRedacted.count, 3)
        XCTAssertTrue(mergedRedacted[0].text.contains("[EMAIL_1]."))
        XCTAssertFalse(mergedRedacted[0].text.contains("bob@example.com"))
        XCTAssertEqual(mergedRedacted[1].text, "联系 [PHONE_1] 确认接口")
        XCTAssertEqual(mergedRedacted[2].text, "回拨 [PHONE_1] 没接")
    }

    func testExclusionByNormalizedTitleAndSlugBlocksAmbientCaptureAndCoordinatorResurrection() async throws {
        let root = try makeTempDir("wfa-qa-excl")
        defer { try? FileManager.default.removeItem(at: root) }

        var settings = AppSettings(exportDirectoryPath: root.path)
        settings.excludedTitles = ["Raw_Context_产品_讨论群"] // Excluded via canonical filename slug
        XCTAssertFalse(settings.allowsAmbientCapture(forTitle: "Raw Context / 产品 讨论群"))
        XCTAssertFalse(settings.allowsAmbientCapture(forTitle: "Raw Context / 产品 讨论群(12)"))
        XCTAssertTrue(settings.allowsAmbientCapture(forTitle: "其他正常群"))

        let coord = ArchiveCoordinator()
        let draft = ChatSessionDraft(
            title: "Raw Context / 产品 讨论群",
            isGroup: true,
            source: .ambientOCR,
            messages: [ChatMessage(sender: "Alice", side: .peer, text: "不应落盘的私密消息")]
        )
        let epoch = await coord.currentEpoch(forTitle: draft.title)
        let persisted = await coord.persistAmbient(draft: draft, expectedEpoch: epoch, settings: settings)
        XCTAssertNil(persisted)
        let listed = await coord.listChats(in: root)
        XCTAssertTrue(listed.isEmpty)
    }

    // MARK: - 5. Timestamp Resolution & TextSanitizer Edge Cases

    func testMarkdownExporterTimestampResolutionValidInvalidAndEnglishAMPM() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.autoupdatingCurrent

        let dec19 = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 18, minute: 0))!
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("9/8 17:57", referenceDate: dec19), "2026-09-08 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2026/9/8 17:57", referenceDate: dec19), "2026-09-08 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2026-09-08 17:57:30", referenceDate: dec19), "2026-09-08 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("9月8日 17:57", referenceDate: dec19), "2026-09-08 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2026年9月8日17:57", referenceDate: dec19), "2026-09-08 17:57")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("昨天 08:05", referenceDate: dec19), "2026-12-18 08:05")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("前天 23:59", referenceDate: dec19), "2026-12-17 23:59")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("星期五 14:10", referenceDate: dec19), "2026-12-18 14:10")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("星期六 14:10", referenceDate: dec19), "2026-12-12 14:10")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("上午 12:05", referenceDate: dec19), "2026-12-19 00:05")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("下午 12:30", referenceDate: dec19), "2026-12-19 12:30")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("中午 12:30", referenceDate: dec19), "2026-12-19 12:30")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("中午 1:30", referenceDate: dec19), "2026-12-19 13:30")

        // English AM/PM & relative dates
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("3:20 PM", referenceDate: dec19), "2026-12-19 15:20")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("12:05 AM", referenceDate: dec19), "2026-12-19 00:05")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("Yesterday 14:20", referenceDate: dec19), "2026-12-18 14:20")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("Yesterday 3:20 PM", referenceDate: dec19), "2026-12-18 15:20")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("Friday 9:05 AM", referenceDate: dec19), "2026-12-18 09:05")

        // Year boundary Dec 31 <-> Jan 1
        let jan1 = cal.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 0, minute: 10))!
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("昨天 23:55", referenceDate: jan1), "2025-12-31 23:55")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("12/31 23:55", referenceDate: jan1), "2025-12-31 23:55")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("12月31日 23:55", referenceDate: jan1), "2025-12-31 23:55")

        // Feb 29 leap year rollover
        let leapDay = cal.date(from: DateComponents(year: 2028, month: 2, day: 29, hour: 10, minute: 0))!
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2/29 09:00", referenceDate: leapDay), "2028-02-29 09:00")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2/29 15:00", referenceDate: leapDay), "2024-02-29 15:00")
        let nonLeapMar1 = cal.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 10, minute: 0))!
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2/29 15:00", referenceDate: nonLeapMar1), "2024-02-29 15:00")

        // Invalid dates must never roll over or crash
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("2026/02/30 14:00", referenceDate: dec19), "2026/02/30 14:00")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("9/31 14:00", referenceDate: dec19), "9/31 14:00")
        XCTAssertEqual(MarkdownExporter.resolveCanonicalTimeLabel("25:99", referenceDate: dec19), "25:99")
    }

    func testTextSanitizerTitlesAndSystemNoiseRegressions() {
        // Legitimate titles including 1-CJK-char single-digit group counts
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("rawmemory.app"))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("AI.dev"))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("🚀 产品群"))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("todo (1)"))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("群 (2)", fromOCR: true))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("家 (4)", fromOCR: true))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("群 (12)", fromOCR: true))
        XCTAssertTrue(TextSanitizer.isPlausibleChatTitle("10086"))

        // Rejected URLs (standard + OCR-garbled), date dividers, system streams, icon artifacts
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("https://example.com"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("www.example.com"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("htts://example.com"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("htp://example.com"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("https//example.com"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("github.com/org/repo"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("14:20"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("昨天 14:20"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("9/8 17:57"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("昨天"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("2026年9月8日"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("9月8日"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("🎉🎉"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("口 (2)"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("文件 (1)"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("微信支付"))
        XCTAssertFalse(TextSanitizer.isPlausibleChatTitle("WeChat Pay"))

        // Recalled message with optional "重新编辑" suffix is filtered as system noise
        XCTAssertTrue(TextSanitizer.isSystemOrStickerNoise("张三撤回了一条消息"))
        XCTAssertTrue(TextSanitizer.isSystemOrStickerNoise("你撤回了一条消息 重新编辑"))
        XCTAssertTrue(TextSanitizer.isSystemOrStickerNoise("你撤回了一条消息重新编辑"))
    }

    // MARK: - 6. Huge Chat (>5000 msgs) & Concurrent Read/Write Stress

    func testArchiveCoordinatorHugeChat5500MessagesAndConcurrentReadWriteStress() async throws {
        let root = try makeTempDir("wfa-qa-huge-conc")
        defer { try? FileManager.default.removeItem(at: root) }

        let coord = ArchiveCoordinator()
        let repo = UnifiedWeChatRepository()
        let settings = AppSettings(exportDirectoryPath: root.path, rawMemoryHubEnabled: false)

        let initialMsgs: [ChatMessage] = (1...5500).map { i in
            ChatMessage(
                sender: i % 2 == 0 ? "我" : "Alice",
                side: i % 2 == 0 ? .selfUser : .peer,
                text: "压力测试消息序号 #\(i) 用于校验大文件合并性能",
                timeLabel: String(format: "2026-12-19 %02d:%02d", (i / 60) % 24, i % 60)
            )
        }
        let t0 = Date()
        let res1 = try await coord.exportExplicit(
            draft: ChatSessionDraft(title: "超大历史群", isGroup: true, source: .fileImport, messages: initialMsgs),
            to: root,
            redaction: .disabled,
            mergeExisting: false,
            pushRawMemory: false,
            rawMemoryEndpoint: settings.rawMemoryEndpoint
        )
        XCTAssertEqual(res1.summary.messageCount, 5500)

        let overlapAndNew = Array(initialMsgs.suffix(50)) + (5501...5520).map { i in
            ChatMessage(sender: "Bob", side: .peer, text: "新增消息 #\(i)", timeLabel: "2026-12-19 23:59")
        }
        let res2 = try await coord.exportExplicit(
            draft: ChatSessionDraft(title: "超大历史群", isGroup: true, source: .ambientOCR, messages: overlapAndNew),
            to: root,
            redaction: .disabled,
            mergeExisting: true,
            pushRawMemory: false,
            rawMemoryEndpoint: settings.rawMemoryEndpoint
        )
        let elapsed = Date().timeIntervalSince(t0)
        XCTAssertEqual(res2.summary.messageCount, 5520)
        XCTAssertEqual(res2.addedCount, 20)
        XCTAssertLessThan(elapsed, 10.0)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for w in 0..<8 {
                group.addTask {
                    let draft = ChatSessionDraft(
                        title: "并发群_\(w % 3)",
                        isGroup: true,
                        source: .ambientOCR,
                        messages: [
                            ChatMessage(sender: "User\(w)", side: .peer, text: "并发写入内容 batch \(w)", timeLabel: "2026-12-19 15:0\(w)")
                        ]
                    )
                    _ = try await coord.exportExplicit(
                        draft: draft,
                        to: root,
                        redaction: .disabled,
                        mergeExisting: true,
                        pushRawMemory: false,
                        rawMemoryEndpoint: settings.rawMemoryEndpoint
                    )
                }
            }
            for _ in 0..<8 {
                group.addTask {
                    _ = repo.listSessions(settings: settings)
                    _ = repo.search(query: "并发写入", settings: settings)
                }
            }
            try await group.waitForAll()
        }

        let listed = await coord.listChats(in: root)
        XCTAssertEqual(listed.count, 4)
    }

    // MARK: - 7. CLI Strict Zero-Raw-Memory Mode & Redaction Path Leak Guard

    func testCLIRedactJSONDoesNotLeakUnredactedPathsOrFilenamePII() throws {
        let productsDir = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
        let cliURL = productsDir.appendingPathComponent("wechat-ctx")
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: cliURL.path),
            "Build `wechat-ctx` first via `swift build --product wechat-ctx`."
        )

        let dir = try makeTempDir("wfa-qa-cli")
        defer { try? FileManager.default.removeItem(at: dir) }

        let archiveDir = dir.appendingPathComponent("archive", isDirectory: true)
        let missingHub = dir.appendingPathComponent("nonexistent_hub.sqlite3")
        let settingsFile = dir.appendingPathComponent("settings.json")

        let exporter = MarkdownExporter()
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "客户 13800138000",
                isGroup: false,
                source: .clipboardPaste,
                messages: [
                    ChatMessage(sender: "客户 13800138000", side: .peer, text: "备用电话 13900139000，邮箱 alice@example.com.", timeLabel: "2026-12-19 14:00"),
                ]
            ),
            to: archiveDir,
            redaction: .disabled,
            mergeExisting: false
        )

        func runCLI(_ args: [String]) throws -> (Int32, String, String) {
            let proc = Process()
            proc.executableURL = cliURL
            proc.arguments = [
                "--settings", settingsFile.path,
                "--data-dir", archiveDir.path,
                "--hub-db", missingHub.path,
            ] + args
            let outP = Pipe()
            let errP = Pipe()
            proc.standardOutput = outP
            proc.standardError = errP
            try proc.run()
            proc.waitUntilExit()
            return (
                proc.terminationStatus,
                String(decoding: outP.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: errP.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            )
        }

        // Strict Zero Raw Memory status succeeds with 0 crashes
        let (stCode, stOut, _) = try runCLI(["status", "--json"])
        XCTAssertEqual(stCode, 0)
        let status = try JSONDecoder().decode(RepositoryStatus.self, from: Data(stOut.utf8))
        XCTAssertFalse(status.rawMemoryHubAvailable)
        XCTAssertEqual(status.localArchiveChatCount, 1)

        // chats --redact --json omits unredacted filePath & masks relativePath
        let (cCode, cOut, _) = try runCLI(["chats", "--redact", "--json"])
        XCTAssertEqual(cCode, 0)
        XCTAssertFalse(cOut.contains("13800138000"))
        XCTAssertFalse(cOut.contains("13900139000"))
        XCTAssertFalse(cOut.contains("alice@example.com"))
        XCTAssertFalse(cOut.contains("\"filePath\""))

        // read --redact --json omits unredacted filePath & redacts trailing-period email
        let (rCode, rOut, _) = try runCLI(["read", "客户 13800138000", "--all", "--redact", "--json"])
        XCTAssertEqual(rCode, 0)
        XCTAssertFalse(rOut.contains("13800138000"))
        XCTAssertFalse(rOut.contains("13900139000"))
        XCTAssertFalse(rOut.contains("alice@example.com"))
        XCTAssertFalse(rOut.contains("\"filePath\""))

        // search --redact --json omits fileURL & recomputes hit.id from redacted title
        let (sCode, sOut, _) = try runCLI(["search", "备用电话", "--redact", "--json"])
        XCTAssertEqual(sCode, 0)
        XCTAssertFalse(sOut.contains("13800138000"))
        XCTAssertFalse(sOut.contains("13900139000"))
        XCTAssertFalse(sOut.contains("alice@example.com"))
        XCTAssertFalse(sOut.contains("\"fileURL\""))
    }

    // MARK: - 8. Verifier #47 Follow-Up Regressions (#2, #3, #4, #5, #6)

    func testPrivacyRedactorCompactE164AndMarkdownURLDelimiters() {
        let redactor = PrivacyRedactor()

        // 1. Compact E.164 international numbers without separators
        let (compactOut, compactStats) = redactor.redactText(
            "US +12125550199 UK +447911123456 HK +85291234567 JP +819012345678",
            options: .allEnabled
        )
        XCTAssertEqual(compactStats.phones, 4)
        XCTAssertEqual(compactOut, "US [PHONE_1] UK [PHONE_2] HK [PHONE_3] JP [PHONE_4]")
        XCTAssertFalse(compactOut.contains("12125550199"))
        XCTAssertFalse(compactOut.contains("447911123456"))
        XCTAssertFalse(compactOut.contains("85291234567"))
        XCTAssertFalse(compactOut.contains("819012345678"))

        // 2. +14... must NOT be partially matched as bare CN 14... leaving a stray '+'
        let (usOut, usStats) = redactor.redactText(
            "+14155550199 和 +1-415-555-0199",
            options: .allEnabled
        )
        XCTAssertEqual(usStats.phones, 1)
        XCTAssertEqual(usOut, "[PHONE_1] 和 [PHONE_1]")

        // 3. +86 compact and bare CN still share co-reference
        let (cnOut, cnStats) = redactor.redactText(
            "+8613800138000 和 13800138000",
            options: .allEnabled
        )
        XCTAssertEqual(cnStats.phones, 1)
        XCTAssertEqual(cnOut, "[PHONE_1] 和 [PHONE_1]")

        // 4. Markdown link closing ')' and CJK delimiters must NOT be swallowed into URL query secret
        let (mdOut, mdStats) = redactor.redactText(
            "[查看](https://api.example.com/hook?token=secret12345678) 和 https://api.example.com/hook?token=secret12345678",
            options: .allEnabled
        )
        XCTAssertEqual(mdStats.apiKeys, 1)
        XCTAssertEqual(
            mdOut,
            "[查看](https://api.example.com/hook?token=[API_KEY_1]) 和 https://api.example.com/hook?token=[API_KEY_1]"
        )

        let (cjkOut, cjkStats) = redactor.redactText(
            "（https://api.example.com/hook?api_key=mysecretvalue999），继续",
            options: .allEnabled
        )
        XCTAssertEqual(cjkStats.apiKeys, 1)
        XCTAssertEqual(cjkOut, "（https://api.example.com/hook?api_key=[API_KEY_1]），继续")
    }

    func testMarkdownExporterIncrementalRedactedTitleStabilityAcrossThreeBatches() throws {
        let root = try makeTempDir("wfa-qa-redacted-title-merge")
        defer { try? FileManager.default.removeItem(at: root) }

        let exporter = MarkdownExporter()

        // Batch 1: PII in title + 2 distinct phones in body
        let r1 = try exporter.export(
            draft: ChatSessionDraft(
                title: "客户 13800138000",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "客户 13800138000", side: .peer, text: "我的主号 13800138000", timeLabel: "2026-12-19 10:00"),
                    ChatMessage(sender: "客户 13800138000", side: .peer, text: "备用电话 13900139000", timeLabel: "2026-12-19 10:01"),
                ]
            ),
            to: root,
            redaction: .allEnabled,
            mergeExisting: true
        )
        XCTAssertEqual(r1.summary.title, "客户 [PHONE_1]")
        XCTAssertEqual(r1.summary.messageCount, 2)

        // Batch 2: references same title phone + introduces a 3rd phone
        let r2 = try exporter.export(
            draft: ChatSessionDraft(
                title: "客户 13800138000",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "客户 13800138000", side: .peer, text: "再次联系 13800138000 确认方案", timeLabel: "2026-12-19 11:00"),
                    ChatMessage(sender: "我", side: .selfUser, text: "新备用号 13700137000 已记下", timeLabel: "2026-12-19 11:01"),
                ]
            ),
            to: root,
            redaction: .allEnabled,
            mergeExisting: true
        )
        XCTAssertEqual(r2.summary.fileURL, r1.summary.fileURL)
        XCTAssertEqual(r2.summary.title, "客户 [PHONE_1]")
        XCTAssertEqual(r2.summary.messageCount, 4)

        // Batch 3: must still merge into the exact same single file (no fork!)
        let r3 = try exporter.export(
            draft: ChatSessionDraft(
                title: "客户 13800138000",
                isGroup: false,
                source: .ambientOCR,
                messages: [
                    ChatMessage(sender: "我", side: .selfUser, text: "第三批补充消息", timeLabel: "2026-12-19 12:00"),
                ]
            ),
            to: root,
            redaction: .allEnabled,
            mergeExisting: true
        )
        XCTAssertEqual(r3.summary.fileURL, r1.summary.fileURL)
        XCTAssertEqual(r3.summary.title, "客户 [PHONE_1]")
        XCTAssertEqual(r3.summary.messageCount, 5)
        XCTAssertEqual(exporter.listExportedChats(in: root).count, 1)

        let diskText = try String(contentsOf: r3.summary.fileURL, encoding: .utf8)
        XCTAssertFalse(diskText.contains("13800138000"))
        XCTAssertFalse(diskText.contains("13900139000"))
        XCTAssertFalse(diskText.contains("13700137000"))
        XCTAssertTrue(diskText.contains("title: \"客户 [PHONE_1]\""))
        XCTAssertTrue(diskText.contains("再次联系 [PHONE_1] 确认方案"))
        XCTAssertTrue(diskText.contains("新备用号 [PHONE_4] 已记下"))
    }

    func testUnifiedRepositoryPreservesSlugAndCaseCollidingChatsWhileMergingGroupCounts() throws {
        let dir = try makeTempDir("wfa-qa-repo-mergekey")
        defer { try? FileManager.default.removeItem(at: dir) }

        let archiveDir = dir.appendingPathComponent("archive", isDirectory: true)
        let exporter = MarkdownExporter()

        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "Team A/B",
                isGroup: true,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "Alice", side: .peer, text: "来自斜杠群的消息", timeLabel: "2026-12-19 10:00")]
            ),
            to: archiveDir,
            redaction: .disabled,
            mergeExisting: true
        )
        // Group count variant of Team A/B MUST still merge with Team A/B
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "Team A/B (5)",
                isGroup: true,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "Bob", side: .peer, text: "来自斜杠群成员数变体的消息", timeLabel: "2026-12-19 10:05")]
            ),
            to: archiveDir,
            redaction: .disabled,
            mergeExisting: true
        )
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "Team A:B",
                isGroup: true,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "Carol", side: .peer, text: "来自冒号群的消息", timeLabel: "2026-12-19 10:10")]
            ),
            to: archiveDir,
            redaction: .disabled,
            mergeExisting: true
        )
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "DevOps",
                isGroup: true,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "Dave", side: .peer, text: "大写 DevOps 频道讨论", timeLabel: "2026-12-19 10:20")]
            ),
            to: archiveDir,
            redaction: .disabled,
            mergeExisting: true
        )
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "devops",
                isGroup: true,
                source: .ambientOCR,
                messages: [ChatMessage(sender: "Eve", side: .peer, text: "小写 devops 频道讨论", timeLabel: "2026-12-19 10:30")]
            ),
            to: archiveDir,
            redaction: .disabled,
            mergeExisting: true
        )

        let settings = AppSettings(exportDirectoryPath: archiveDir.path, rawMemoryHubEnabled: false)
        let repo = UnifiedWeChatRepository()

        let status = repo.status(settings: settings)
        XCTAssertEqual(status.localArchiveChatCount, 4)
        XCTAssertEqual(status.unifiedChatCount, 4)

        let sessions = repo.listSessions(settings: settings)
        XCTAssertEqual(sessions.count, 4)

        let slash = try XCTUnwrap(repo.findSession(matchingTitle: "Team A/B", settings: settings))
        let colon = try XCTUnwrap(repo.findSession(matchingTitle: "Team A:B", settings: settings))
        let upper = try XCTUnwrap(repo.findSession(matchingTitle: "DevOps", settings: settings))
        let lower = try XCTUnwrap(repo.findSession(matchingTitle: "devops", settings: settings))

        let slashMsgs = repo.loadMessages(for: slash, settings: settings, scope: .all)
        let colonMsgs = repo.loadMessages(for: colon, settings: settings, scope: .all)
        let upperMsgs = repo.loadMessages(for: upper, settings: settings, scope: .all)
        let lowerMsgs = repo.loadMessages(for: lower, settings: settings, scope: .all)

        XCTAssertEqual(slashMsgs.map(\.text), ["来自斜杠群的消息", "来自斜杠群成员数变体的消息"])
        XCTAssertEqual(colonMsgs.map(\.text), ["来自冒号群的消息"])
        XCTAssertEqual(upperMsgs.map(\.text), ["大写 DevOps 频道讨论"])
        XCTAssertEqual(lowerMsgs.map(\.text), ["小写 devops 频道讨论"])

        // Also verify CLI `status`, `chats`, `read` preserve all 4 chats without collapsing
        let productsDir = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
        let cliURL = productsDir.appendingPathComponent("wechat-ctx")
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: cliURL.path),
            "Build `wechat-ctx` first via `swift build --product wechat-ctx`."
        )
        let settingsFile = dir.appendingPathComponent("settings.json")
        let missingHub = dir.appendingPathComponent("missing_hub.sqlite3")

        func runCLI(_ args: [String]) throws -> (Int32, String) {
            let proc = Process()
            proc.executableURL = cliURL
            proc.arguments = [
                "--settings", settingsFile.path,
                "--data-dir", archiveDir.path,
                "--hub-db", missingHub.path,
            ] + args
            let outP = Pipe()
            proc.standardOutput = outP
            proc.standardError = Pipe()
            try proc.run()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(decoding: outP.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }

        let (stCode, stOut) = try runCLI(["status", "--json"])
        XCTAssertEqual(stCode, 0)
        let cliStatus = try JSONDecoder().decode(RepositoryStatus.self, from: Data(stOut.utf8))
        XCTAssertEqual(cliStatus.unifiedChatCount, 4)

        let (rSlashCode, rSlashOut) = try runCLI(["read", "Team A/B", "--all", "--json"])
        XCTAssertEqual(rSlashCode, 0)
        XCTAssertTrue(rSlashOut.contains("来自斜杠群的消息"))
        XCTAssertFalse(rSlashOut.contains("来自冒号群的消息"))

        let (rUpperCode, rUpperOut) = try runCLI(["read", "DevOps", "--all", "--json"])
        XCTAssertEqual(rUpperCode, 0)
        XCTAssertTrue(rUpperOut.contains("大写 DevOps 频道讨论"))
        XCTAssertFalse(rUpperOut.contains("小写 devops 频道讨论"))
    }

    func testCLIChatsRedactNeverLeaksTruncatedSecretPrefixesInLatestPreview() throws {
        // Unit-check safe preview truncation avoids splitting [CATEGORY_N] placeholders
        let safePreview = MarkdownExporter.formatSafePreview(
            sender: "Alice",
            side: .peer,
            body: "01234567890123456789012345678901234567890123 [API_KEY_1] tail",
            maxChars: 48
        )
        XCTAssertFalse(safePreview.contains("[API"))
        XCTAssertTrue(safePreview.hasPrefix("Alice: "))

        let productsDir = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
        let cliURL = productsDir.appendingPathComponent("wechat-ctx")
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: cliURL.path),
            "Build `wechat-ctx` first via `swift build --product wechat-ctx`."
        )

        let dir = try makeTempDir("wfa-qa-cli-preview-leak")
        defer { try? FileManager.default.removeItem(at: dir) }

        let archiveDir = dir.appendingPathComponent("archive", isDirectory: true)
        let missingHub = dir.appendingPathComponent("missing_hub.sqlite3")
        let settingsFile = dir.appendingPathComponent("settings.json")
        let exporter = MarkdownExporter()

        // Case A: secret straddling the 48-char boundary (gho_ cut mid-token if truncated before redaction)
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "密钥边界群A",
                isGroup: true,
                source: .clipboardPaste,
                messages: [
                    ChatMessage(
                        sender: "Alice",
                        side: .peer,
                        text: "AWS ASIA1234567890ABCDEF GitHub gho_1234567890abcdefghij1234567890",
                        timeLabel: "2026-12-19 14:00"
                    ),
                ]
            ),
            to: archiveDir,
            redaction: .disabled,
            mergeExisting: false
        )

        // Case B: partially-redacted archive on disk (redactPhone=true, redactAPIKeys=false) upgraded via --redact
        let partialRedaction = RedactionOptions(
            enabled: true,
            redactPhone: true,
            redactEmail: false,
            redactIDCard: false,
            redactBankCard: false,
            redactAPIKeys: false
        )
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "部分脱敏群B",
                isGroup: true,
                source: .clipboardPaste,
                messages: [
                    ChatMessage(
                        sender: "Bob",
                        side: .peer,
                        text: "电话 13800138000 和超过四十八字符边界说明文本前缀 GitHub ghp_abcdefghijklmnopqrstuvwxyz1234567890",
                        timeLabel: "2026-12-19 14:10"
                    ),
                ]
            ),
            to: archiveDir,
            redaction: partialRedaction,
            mergeExisting: false
        )

        // Case C: multiline last message with indented fake bullet and secret on line 2
        _ = try exporter.export(
            draft: ChatSessionDraft(
                title: "多行消息群C",
                isGroup: true,
                source: .clipboardPaste,
                messages: [
                    ChatMessage(
                        sender: "Carol",
                        side: .peer,
                        text: "第一行普通内容\n- **Fake**: 缩进续行\nhttps://api.example.com/cb?token=secretvalue9876543210",
                        timeLabel: "2026-12-19 14:20"
                    ),
                ]
            ),
            to: archiveDir,
            redaction: .disabled,
            mergeExisting: false
        )

        let proc = Process()
        proc.executableURL = cliURL
        proc.arguments = [
            "--settings", settingsFile.path,
            "--data-dir", archiveDir.path,
            "--hub-db", missingHub.path,
            "chats", "--redact", "--json",
        ]
        let outP = Pipe()
        proc.standardOutput = outP
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        let out = String(decoding: outP.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

        XCTAssertEqual(proc.terminationStatus, 0)
        XCTAssertFalse(out.contains("ASIA1234567890ABCDEF"))
        XCTAssertFalse(out.contains("gho_"))
        XCTAssertFalse(out.contains("ghp_"))
        XCTAssertFalse(out.contains("1234567890"))
        XCTAssertFalse(out.contains("secretvalue9876543210"))
        XCTAssertFalse(out.contains("13800138000"))

        // Verify JSON decodes cleanly and no latestPreview contains an unclosed '[' placeholder stub
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let chats = try XCTUnwrap(payload["chats"] as? [[String: Any]])
        XCTAssertEqual(chats.count, 3)
        for item in chats {
            let preview = try XCTUnwrap(item["latestPreview"] as? String)
            if let openIdx = preview.lastIndex(of: "[") {
                XCTAssertNotNil(
                    preview[openIdx...].firstIndex(of: "]"),
                    "latestPreview must never chop a redaction placeholder: \(preview)"
                )
            }
        }
    }

    func testSettingsStoreCorruptFailClosedDefaultsToAllRedactionEnabled() throws {
        let dir = try makeTempDir("wfa-qa-corrupt-failclosed")
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsURL = dir.appendingPathComponent("settings.json")
        try "{corrupt json!!!".write(to: settingsURL, atomically: true, encoding: .utf8)

        let store = SettingsStore(fileURL: settingsURL)
        let loaded = store.load()
        XCTAssertTrue(loaded.defaultRedaction.enabled)
        XCTAssertEqual(loaded.defaultRedaction, .allEnabled)

        // Verify corrupt backup was created alongside settings.json
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(files.contains { $0.contains(".corrupt-") })

        // Verify redaction with the fail-closed default masks PII chat title before disk folder derivation
        let (safeTitle, stats) = PrivacyRedactor().redactText("客户 13800138000", options: loaded.defaultRedaction)
        XCTAssertEqual(safeTitle, "客户 [PHONE_1]")
        XCTAssertEqual(stats.phones, 1)
        XCTAssertFalse(TextSanitizer.safeFileSlug(for: safeTitle).contains("13800138000"))
    }
}
