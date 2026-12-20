import Darwin
import XCTest
import zlib
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

final class WeChatNativeForwardAndBatchTests: XCTestCase {
    private var workDir: URL!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-native-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private var attachmentsRoot: URL { workDir.appendingPathComponent("attachments", isDirectory: true) }

    private static let sampleTranscript = """
    \u{FEFF}·张三\r
    2026年12月19日 14:20\r
    登录页改版今天能提测吗？\r
    ·李四\r
    2026年12月19日 14:22\r
    可以，设计稿在这里 https://example.com/design?id=42\r
    另外回调地址还要再确认\r
    ·王五\r
    2026年12月19日 14:25:08\r
    截图 1.png 里是报错现场\r

    """

    // MARK: - Native transcript

    func testParseNativeTranscriptHandlesBOMCRLFMultilineURLAndSelfName() throws {
        let messages = try XCTUnwrap(
            WeChatNativeForwardParser.parseNativeTranscript(Self.sampleTranscript, selfNames: ["李四"], timeZone: shanghai)
        )
        XCTAssertEqual(messages.count, 3)

        XCTAssertEqual(messages[0].sender, "张三")
        XCTAssertEqual(messages[0].side, .peer)
        XCTAssertEqual(messages[0].text, "登录页改版今天能提测吗？")
        XCTAssertEqual(messages[0].timeLabel, "2026-12-19 14:20")

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghai
        let expected = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 14, minute: 20))!
        XCTAssertEqual(messages[0].timestampMs, Int64(expected.timeIntervalSince1970 * 1000))

        XCTAssertEqual(messages[1].sender, "李四")
        XCTAssertEqual(messages[1].side, .selfUser)
        XCTAssertEqual(messages[1].text, "可以，设计稿在这里 https://example.com/design?id=42\n另外回调地址还要再确认")
        XCTAssertEqual(messages[1].sharedURL, "https://example.com/design?id=42")

        XCTAssertEqual(messages[2].timeLabel, "2026-12-19 14:25")
        let withSeconds = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 14, minute: 25, second: 8))!
        XCTAssertEqual(messages[2].timestampMs, Int64(withSeconds.timeIntervalSince1970 * 1000))
        XCTAssertNil(messages[2].sharedURL)
    }

    func testParseNativeTranscriptRejectsNonNativeText() {
        XCTAssertNil(WeChatNativeForwardParser.parseNativeTranscript("Alice 14:02\n本周五前修完\nBob 14:03\n好"))
        XCTAssertNil(WeChatNativeForwardParser.parseNativeTranscript(""))
    }

    // MARK: - Real deflated ZIP

    func testRealDeflatedZipExtractsAttachmentWithPrivatePermissions() throws {
        let png = Self.fakePNG
        let zip = TestZipBuilder.build([
            .init(name: "images/", data: Data(), method: 0),
            .init(name: "聊天记录.txt", data: Data(Self.sampleTranscript.utf8), method: 8),
            .init(name: "images/截图 1.png", data: png, method: 8),
            .init(name: "__MACOSX/images/._截图 1.png", data: Data([0, 1, 2]), method: 0),
            .init(name: ".DS_Store", data: Data([9, 9]), method: 0),
        ])
        let zipURL = workDir.appendingPathComponent("项目讨论群.zip")
        try zip.write(to: zipURL)

        let parsed = try WeChatNativeForwardParser().parseSharedFiles(
            [zipURL], batchID: "batch-001", attachmentsRoot: attachmentsRoot, selfNames: ["李四"]
        )
        XCTAssertTrue(parsed.isNativeWeChatFormat)
        XCTAssertEqual(parsed.title, "项目讨论群")
        XCTAssertTrue(parsed.isGroup)
        XCTAssertEqual(parsed.messages.count, 3)
        XCTAssertEqual(parsed.sourceArchiveURL, zipURL)
        XCTAssertEqual(parsed.attachments.count, 1)

        let att = try XCTUnwrap(parsed.attachments.first)
        XCTAssertEqual(att.displayName, "截图 1.png")
        XCTAssertEqual(att.relativeZipPath, "images/截图 1.png")
        XCTAssertTrue(att.isImage)
        XCTAssertEqual(att.byteSize, Int64(png.count))
        XCTAssertFalse(att.fileURL.lastPathComponent.contains(" "), "attachment names must stay Codex-tokenizable")
        XCTAssertEqual(try Data(contentsOf: att.fileURL), png)

        let batchDir = att.fileURL.deletingLastPathComponent()
        XCTAssertEqual(batchDir.lastPathComponent, "batch-001")
        XCTAssertEqual(batchDir.deletingLastPathComponent().lastPathComponent, TextSanitizer.safeFileSlug(for: "项目讨论群"))
        XCTAssertEqual(try posixPermissions(att.fileURL), 0o600)
        XCTAssertEqual(try posixPermissions(batchDir), 0o700)
        XCTAssertEqual(try posixPermissions(batchDir.deletingLastPathComponent()), 0o700)

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: batchDir.path)
        XCTAssertEqual(leftovers, [att.fileURL.lastPathComponent], "no temp files, __MACOSX or .DS_Store may leak")

        let bundle = CodexDeliveryHelper(homeDirectory: workDir).formatClipboardBundle(
            title: parsed.title, messages: parsed.messages, attachments: parsed.attachments.map(\.fileURL)
        )
        XCTAssertTrue(bundle.text.contains("[附件]"))
        XCTAssertTrue(bundle.text.contains("@~/attachments/"))
    }

    func testGenericArchiveNameFallsBackToPeerNameForDM() throws {
        let transcript = "·张三\n2026年12月19日 09:00\n早\n·李四\n2026年12月19日 09:01\n早上好\n"
        let zipURL = workDir.appendingPathComponent("聊天记录.zip")
        try TestZipBuilder.build([.init(name: "聊天记录.txt", data: Data(transcript.utf8), method: 8)]).write(to: zipURL)

        let parsed = try WeChatNativeForwardParser().parseSharedFiles(
            [zipURL], batchID: "b1", attachmentsRoot: attachmentsRoot, selfNames: ["李四"]
        )
        XCTAssertEqual(parsed.title, "张三")
        XCTAssertFalse(parsed.isGroup)
        XCTAssertTrue(parsed.attachments.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachmentsRoot.path), "no dirs without attachments")

        let hinted = try WeChatNativeForwardParser().parseSharedFiles(
            [zipURL], batchID: "b2", attachmentsRoot: attachmentsRoot, titleHint: "周会群"
        )
        XCTAssertEqual(hinted.title, "周会群")
    }

    func testLooseTranscriptAndImageShare() throws {
        let txtURL = workDir.appendingPathComponent("聊天记录.txt")
        try Data(Self.sampleTranscript.utf8).write(to: txtURL)
        let imgURL = workDir.appendingPathComponent("photo.jpg")
        try Self.fakePNG.write(to: imgURL)

        let parsed = try WeChatNativeForwardParser().parseSharedFiles(
            [txtURL, imgURL], batchID: "loose", attachmentsRoot: attachmentsRoot
        )
        XCTAssertTrue(parsed.isNativeWeChatFormat)
        XCTAssertEqual(parsed.messages.count, 3)
        XCTAssertNil(parsed.sourceArchiveURL)
        XCTAssertEqual(parsed.attachments.map(\.displayName), ["photo.jpg"])
        XCTAssertEqual(try posixPermissions(parsed.attachments[0].fileURL), 0o600)
    }

    func testNonNativeTextInZipFallsBackToClipboardParser() throws {
        let legacy = """
        群聊「登录改版讨论群」的聊天记录
        ———— 2026-12-19 ————
        Alice 14:02
        本周五前需要把 OAuth 回调修完

        Bob 14:06
        收到
        """
        let zipURL = workDir.appendingPathComponent("export.zip")
        try TestZipBuilder.build([.init(name: "chat.txt", data: Data(legacy.utf8), method: 8)]).write(to: zipURL)

        let parsed = try WeChatNativeForwardParser().parseSharedFiles(
            [zipURL], batchID: "fallback", attachmentsRoot: attachmentsRoot
        )
        XCTAssertFalse(parsed.isNativeWeChatFormat)
        XCTAssertEqual(parsed.messages.map(\.sender), ["Alice", "Bob"])
        XCTAssertEqual(parsed.title, "登录改版讨论群")
        XCTAssertTrue(parsed.attachments.isEmpty)
    }

    // MARK: - Security

    func testZipSlipAbsoluteSymlinkAndCorruptCRCAreRejected() throws {
        let transcript = TestZipBuilder.Entry(name: "聊天记录.txt", data: Data(Self.sampleTranscript.utf8), method: 8)
        let cases: [(String, [TestZipBuilder.Entry])] = [
            ("zip-slip", [transcript, .init(name: "../../evil.txt", data: Data("x".utf8), method: 0)]),
            ("absolute", [transcript, .init(name: "/etc/passwd", data: Data("x".utf8), method: 0)]),
            ("backslash", [transcript, .init(name: "..\\evil.txt", data: Data("x".utf8), method: 0)]),
            ("symlink", [transcript, .init(name: "link.png", data: Data("/etc/passwd".utf8), method: 0,
                                           externalAttr: UInt32(0o120777) << 16)]),
            ("encrypted", [transcript, .init(name: "secret.png", data: Data("x".utf8), method: 0, flags: 0x0001)]),
            ("method", [transcript, .init(name: "bz.png", data: Data("x".utf8), method: 12)]),
            ("duplicate", [transcript, .init(name: "a.png", data: Data("1".utf8), method: 0),
                           .init(name: "a.png", data: Data("2".utf8), method: 0)]),
        ]
        for (label, entries) in cases {
            let url = workDir.appendingPathComponent("\(label).zip")
            try TestZipBuilder.build(entries).write(to: url)
            XCTAssertThrowsError(
                try WeChatNativeForwardParser().parseSharedFiles([url], batchID: label, attachmentsRoot: attachmentsRoot),
                label
            ) { error in
                guard case NativeForwardError.unsafeArchive = error else {
                    return XCTFail("\(label): unexpected error \(error)")
                }
            }
        }

        // Corrupted CRC on the media entry: rejected and the partially extracted batch dir is rolled back.
        let crcURL = workDir.appendingPathComponent("crc.zip")
        try TestZipBuilder.build([
            transcript,
            .init(name: "shot.png", data: Self.fakePNG, method: 8, crcOverride: 0xDEAD_BEEF),
        ]).write(to: crcURL)
        XCTAssertThrowsError(
            try WeChatNativeForwardParser().parseSharedFiles([crcURL], batchID: "crc", attachmentsRoot: attachmentsRoot)
        ) { error in
            guard case NativeForwardError.corruptArchive = error else { return XCTFail("unexpected \(error)") }
        }
        let slugDir = attachmentsRoot.appendingPathComponent(TextSanitizer.safeFileSlug(for: "crc"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: slugDir.appendingPathComponent("crc").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: workDir.appendingPathComponent("evil.txt").path))
    }

    func testSymlinkedAndNonRegularInputsAreRejected() throws {
        let fm = FileManager.default
        let outside = workDir.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = outside.appendingPathComponent("secret.txt")
        try Data(Self.sampleTranscript.utf8).write(to: secret)
        let realZip = outside.appendingPathComponent("real.zip")
        try TestZipBuilder.build([.init(name: "聊天记录.txt", data: Data(Self.sampleTranscript.utf8), method: 8)])
            .write(to: realZip)

        let inbox = workDir.appendingPathComponent("inbox/items", isDirectory: true)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let links: [(String, URL)] = [("聊天记录.txt", secret), ("photo.png", secret), ("forward.zip", realZip)]
        for (name, target) in links {
            let link = inbox.appendingPathComponent(name)
            try fm.createSymbolicLink(at: link, withDestinationURL: target)
            XCTAssertThrowsError(
                try WeChatNativeForwardParser().parseSharedFiles(
                    [link], batchID: "sym", attachmentsRoot: attachmentsRoot
                ),
                name
            ) { error in
                guard case NativeForwardError.unsafeArchive = error else {
                    return XCTFail("\(name): unexpected error \(error)")
                }
            }
        }
        // A symlink mixed into an otherwise valid share still fails closed (nothing is extracted).
        let goodTxt = inbox.appendingPathComponent("ok.txt")
        try Data(Self.sampleTranscript.utf8).write(to: goodTxt)
        XCTAssertThrowsError(try WeChatNativeForwardParser().parseSharedFiles(
            [goodTxt, inbox.appendingPathComponent("photo.png")], batchID: "mixed", attachmentsRoot: attachmentsRoot
        ))
        XCTAssertFalse(fm.fileExists(atPath: attachmentsRoot.path))

        // Directories are not regular files.
        XCTAssertThrowsError(try WeChatNativeForwardParser().parseSharedFiles(
            [outside], batchID: "dir", attachmentsRoot: attachmentsRoot
        )) { error in
            guard case NativeForwardError.unsafeArchive = error else { return XCTFail("unexpected \(error)") }
        }
    }

    func testTooManyEntriesAndInvalidBatchIDAreRejected() throws {
        let entries = (0...1000).map { TestZipBuilder.Entry(name: "f\($0).bin", data: Data(), method: 0) }
        let url = workDir.appendingPathComponent("many.zip")
        try TestZipBuilder.build(entries).write(to: url)
        XCTAssertThrowsError(try SafeZipReader(url: url))

        XCTAssertThrowsError(
            try WeChatNativeForwardParser().parseSharedFiles([url], batchID: "../x", attachmentsRoot: attachmentsRoot)
        ) { XCTAssertEqual($0 as? NativeForwardError, .invalidBatchID) }
    }

    // MARK: - Multi-batch collector

    func testMultiBatchCollectorMergesOverlappingBatchesInto115UniqueMessages() throws {
        let all = Self.makeMessages(1...115)
        let batch1 = ParsedNativeForward(
            title: "聊天记录", isGroup: true, messages: Array(all[0..<60]), attachments: [], isNativeWeChatFormat: true
        )
        let batch2 = ParsedNativeForward(
            title: "产品周会群", isGroup: true, messages: Array(all[52..<115]), attachments: [], isNativeWeChatFormat: true
        )
        XCTAssertEqual(batch2.messages.count, 63)

        let collector = ShareBatchCollector()
        // Deliberately append out of order: merge must still be chronological.
        let collected2 = collector.appendBatch(batch2, batchID: "b2")
        let collected1 = collector.appendBatch(batch1, batchID: "b1")

        XCTAssertEqual(collected1.firstMessagePreview, "09:01 张三: 第1条消息")
        XCTAssertEqual(collected1.lastMessagePreview, "10:00 王五: 第60条消息")
        XCTAssertEqual(collected2.firstMessagePreview, "09:53 李四: 第53条消息")
        XCTAssertEqual(collected2.lastMessagePreview, "10:55 张三: 第115条消息")

        XCTAssertEqual(collector.batchCount, 2)
        XCTAssertEqual(collector.rawTotalMessageCount, 123)
        XCTAssertEqual(collector.effectiveTitle, "产品周会群")

        let merged = try XCTUnwrap(collector.buildMergedResult())
        XCTAssertEqual(merged.deduplicatedCount, 8)
        XCTAssertEqual(merged.draft.messages.count, 115)
        XCTAssertEqual(merged.draft.messages.map(\.text), all.map(\.text))
        XCTAssertEqual(Set(merged.draft.messages.map(\.id)).count, 115)
        XCTAssertTrue(merged.draft.isGroup)
        XCTAssertEqual(merged.draft.title, "产品周会群")

        collector.setSessionTitle("  自定义会话  ")
        XCTAssertEqual(collector.effectiveTitle, "自定义会话")
        collector.removeBatch(id: "b2")
        XCTAssertEqual(collector.buildMergedResult()?.draft.messages.count, 60)
        collector.clear()
        XCTAssertTrue(collector.isEmpty)
        XCTAssertNil(collector.sessionTitleOverride)
        XCTAssertNil(collector.buildMergedResult())
        XCTAssertEqual(ShareBatchCollector().effectiveTitle, "微信分批聊天记录")
    }

    func testCollectorKeepsGenuineRepeatsAndDedupsAttachments() throws {
        let t = 1_800_000_000_000 as Int64
        func msg(_ sender: String, _ text: String, _ minute: Int64) -> ChatMessage {
            ChatMessage(sender: sender, side: .peer, text: text, timestampMs: t + minute * 60_000,
                        timeLabel: String(format: "2026-12-19 10:%02d", minute))
        }
        // "好的" legitimately appears twice in the same minute; batch 2 overlaps only the last two messages.
        let a = [msg("张三", "方案定了吗", 0), msg("李四", "好的", 1), msg("李四", "好的", 1), msg("张三", "发我", 2)]
        let b = [msg("李四", "好的", 1), msg("张三", "发我", 2), msg("李四", "已发", 3)]

        let fileA = workDir.appendingPathComponent("a.png")
        let fileB = workDir.appendingPathComponent("b.png")
        try Self.fakePNG.write(to: fileA)
        try Self.fakePNG.write(to: fileB)
        let attA = ExtractedForwardAttachment(id: "1", relativeZipPath: "a.png", fileURL: fileA, displayName: "a.png",
                                              isImage: true, byteSize: Int64(Self.fakePNG.count))
        let attB = ExtractedForwardAttachment(id: "2", relativeZipPath: "b.png", fileURL: fileB, displayName: "b.png",
                                              isImage: true, byteSize: Int64(Self.fakePNG.count))

        let collector = ShareBatchCollector()
        collector.appendBatch(.init(title: "x", isGroup: false, messages: a, attachments: [attA], isNativeWeChatFormat: true), batchID: "1")
        collector.appendBatch(.init(title: "x", isGroup: false, messages: b, attachments: [attB], isNativeWeChatFormat: true), batchID: "2")
        XCTAssertEqual(collector.totalAttachmentCount, 2)

        let merged = try XCTUnwrap(collector.buildMergedResult())
        XCTAssertEqual(merged.draft.messages.map(\.text), ["方案定了吗", "好的", "好的", "发我", "已发"])
        XCTAssertEqual(merged.deduplicatedCount, 2)
        XCTAssertEqual(merged.attachments.count, 1, "identical bytes are deduplicated by SHA-256")
    }

    // MARK: - Scene presets

    func testScenePresetCompositionAndStore() throws {
        let plain = try XCTUnwrap(ScenePreset.defaults.first { $0.id == "plain" })
        XCTAssertEqual(plain.composePrompt(for: "@~/RawContext/WeChat/chats/x.md"), "@~/RawContext/WeChat/chats/x.md")
        let summary = try XCTUnwrap(ScenePreset.defaults.first { $0.id == "summary" })
        XCTAssertEqual(summary.composePrompt(for: "BODY"), "\(summary.prompt)\n\nBODY")
        XCTAssertEqual(ScenePreset.defaults.map(\.id), ["plain", "summary", "prd", "debug", "minutes"])
        XCTAssertTrue(ScenePreset.defaults.allSatisfy(\.isBuiltIn))

        let storeURL = workDir.appendingPathComponent("support/WeChatForAgent/scenes.json")
        let store = ScenePresetStore(fileURL: storeURL)
        XCTAssertEqual(store.load(), ScenePreset.defaults)

        try store.upsert(ScenePreset(id: "custom_review", name: "代码评审", icon: "eye", prompt: "请评审："))
        var edited = summary
        edited.prompt = "只列待办："
        try store.upsert(edited)
        XCTAssertEqual(try posixPermissions(storeURL), 0o600)

        let reloaded = ScenePresetStore(fileURL: storeURL).load()
        XCTAssertEqual(reloaded.count, 6)
        XCTAssertEqual(reloaded.first { $0.id == "summary" }?.prompt, "只列待办：")
        XCTAssertEqual(reloaded.first { $0.id == "custom_review" }?.isBuiltIn, false)

        try store.delete(id: "summary")
        XCTAssertEqual(store.load().first { $0.id == "summary" }, summary)

        try Data("{ not json".utf8).write(to: storeURL)
        XCTAssertEqual(store.load(), ScenePreset.defaults)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: storeURL.deletingLastPathComponent().path)
        XCTAssertTrue(siblings.contains { $0.hasPrefix("scenes.json.corrupt-") })
    }

    // MARK: - pluginkit

    func testParsePluginkitOutput() {
        let output = """
        +    com.apple.share.Mail.compose(871)
        +    app.rawcontext.wechat-for-agent.share.codex(0.4.0)
        -    app.rawcontext.wechat-for-agent.share.clipboard(0.4.0)
             app.rawcontext.wechat-for-agent.share.archive(0.4.0)
        """
        let ids = [
            "app.rawcontext.wechat-for-agent.share.codex",
            "app.rawcontext.wechat-for-agent.share.clipboard",
            "app.rawcontext.wechat-for-agent.share.archive",
            "app.rawcontext.wechat-for-agent.share.claude",
        ]
        let states = ShareExtensionManager.parsePluginkitOutput(output, bundleIDs: ids)
        XCTAssertEqual(states[ids[0]], .enabled)
        XCTAssertEqual(states[ids[1]], .disabled)
        XCTAssertEqual(states[ids[2]], .disabled)
        XCTAssertEqual(states[ids[3]], .notRegistered)
        XCTAssertEqual(states.count, 4)

        let verbose = "-    app.x.share(1.0)\n+    app.x.share(1.1)\t1234-ABCD\t/Applications/X.app/Contents/PlugIns/S.appex\n"
        XCTAssertEqual(ShareExtensionManager.parsePluginkitOutput(verbose, bundleIDs: ["app.x.share"])["app.x.share"], .enabled)
        XCTAssertFalse(ShareExtensionManager(hostBundleID: "app.x").setEnabled(true, bundleID: "-rm"))
    }

    // MARK: - Helpers

    private static let fakePNG: Data = {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        for i in 0..<2048 { bytes.append(UInt8((i * 31) % 251)) }
        return Data(bytes)
    }()

    private static func makeMessages(_ range: ClosedRange<Int>) -> [ChatMessage] {
        let senders = ["张三", "李四", "王五"]
        let base: Int64 = 1_797_642_000_000 // fixed synthetic epoch, no real data
        return range.map { i in
            let hour = 9 + i / 60
            let minute = i % 60
            return ChatMessage(
                sender: senders[(i - 1) % 3],
                side: .peer,
                text: "第\(i)条消息",
                timestampMs: base + Int64(i) * 60_000,
                timeLabel: String(format: "2026-12-19 %02d:%02d", hour, minute)
            )
        }
    }

    func testStripsShareInboxStagingPrefixFromArchiveTitle() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-prefix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let txt = Data("·Alice\n2026年12月20日 02:10\n你好\n·Bob\n2026年12月20日 02:11\n收到\n".utf8)
        let zipData = TestZipBuilder.build([.init(name: "聊天记录.txt", data: txt, method: 8)])

        let groupZip = dir.appendingPathComponent("001-产品需求群的聊天记录.zip")
        try zipData.write(to: groupZip)
        let parsedGroup = try WeChatNativeForwardParser().parseSharedFiles(
            [groupZip],
            batchID: "b-prefix-group",
            attachmentsRoot: dir.appendingPathComponent("att1", isDirectory: true),
            selfNames: ["Alice"]
        )
        XCTAssertEqual(parsedGroup.title, "产品需求群")

        let genericZip = dir.appendingPathComponent("001-聊天记录.zip")
        try zipData.write(to: genericZip)
        let parsedDM = try WeChatNativeForwardParser().parseSharedFiles(
            [genericZip],
            batchID: "b-prefix-dm",
            attachmentsRoot: dir.appendingPathComponent("att2", isDirectory: true),
            selfNames: ["Alice"]
        )
        XCTAssertEqual(parsedDM.title, "Bob")
    }

    func testBackfillScopeSatisfactionAndClipboardArchiveFileAddress() throws {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 20; comps.hour = 15; comps.minute = 0
        let refDate = Calendar.current.date(from: comps)!

        let todayOnly = (1...12).map { i in
            ChatMessage(sender: "Alice", side: .peer, text: "今日第 \(i) 条", timeLabel: String(format: "2026-12-20 10:%02d", i))
        }
        XCTAssertFalse(AmbientWeChatCollector.isScopeSatisfied(scope: .last30, messages: todayOnly, referenceDate: refDate))
        XCTAssertFalse(AmbientWeChatCollector.isScopeSatisfied(scope: .last50, messages: todayOnly, referenceDate: refDate))
        XCTAssertFalse(AmbientWeChatCollector.isScopeSatisfied(scope: .today, messages: todayOnly, referenceDate: refDate))

        let crossedMidnight = [
            ChatMessage(sender: "Bob", side: .peer, text: "昨晚的消息", timeLabel: "2026-12-19 23:40"),
        ] + todayOnly
        XCTAssertTrue(AmbientWeChatCollector.isScopeSatisfied(scope: .today, messages: crossedMidnight, referenceDate: refDate))
        XCTAssertFalse(AmbientWeChatCollector.isScopeSatisfied(scope: .last7Days, messages: crossedMidnight, referenceDate: refDate))

        let crossed7Days = [
            ChatMessage(sender: "Bob", side: .peer, text: "十天前消息", timeLabel: "2026-12-10 09:00"),
        ] + crossedMidnight
        XCTAssertTrue(AmbientWeChatCollector.isScopeSatisfied(scope: .last7Days, messages: crossed7Days, referenceDate: refDate))

        let fiftyMsgs = (1...50).map { i in
            ChatMessage(sender: "Alice", side: .peer, text: "消息 \(i)", timeLabel: "2026-12-20 11:00")
        }
        XCTAssertTrue(AmbientWeChatCollector.isScopeSatisfied(scope: .last50, messages: fiftyMsgs, referenceDate: refDate))
        XCTAssertFalse(AmbientWeChatCollector.isScopeSatisfied(scope: .last100, messages: fiftyMsgs, referenceDate: refDate))

        let home = URL(fileURLWithPath: "/Users/testuser", isDirectory: true)
        let helper = CodexDeliveryHelper(homeDirectory: home)
        let archiveURL = home.appendingPathComponent("RawContext/WeChat/chats/产品讨论.md")
        let bundle = helper.formatClipboardBundle(
            title: "产品讨论",
            messages: [todayOnly[0]],
            archiveFileURL: archiveURL,
            redaction: .disabled
        )
        XCTAssertTrue(bundle.text.hasPrefix("[微信聊天 · 产品讨论 · 1 条]"))
        XCTAssertTrue(bundle.text.contains("文件地址: @~/RawContext/WeChat/chats/产品讨论.md"))
        XCTAssertTrue(CaptureBasket.isSelfExportedBundle(bundle.text))
    }

    func testNativeForwardPreservesEmojiStickersTextImagesWebLinksAndFileAttachmentsEndToEnd() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-rich-native-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let transcript = """
        ·Alice
        2026年12月20日 15:01
        收到👍 [旺柴] 马上看

        ·Bob
        2026年12月20日 15:02
        [动画表情] meme_ok.gif

        ·Alice
        2026年12月20日 15:03
        [图片] error_screenshot.png

        ·Bob
        2026年12月20日 15:04
        [链接] Agent Context Design
        https://example.org/agent-context

        ·Alice
        2026年12月20日 15:05
        [文件] Q4架构评审.pdf
        """
        let gifData = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x3B])
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let pdfData = Data("%PDF-1.4\n%spec\n".utf8)
        let zipData = TestZipBuilder.build([
            .init(name: "聊天记录.txt", data: Data(transcript.utf8), method: 8),
            .init(name: "files/Q4架构评审.pdf", data: pdfData, method: 8),
            .init(name: "images/error_screenshot.png", data: pngData, method: 0),
            .init(name: "stickers/meme_ok.gif", data: gifData, method: 0),
        ])
        let zipURL = dir.appendingPathComponent("001-群聊「全媒体测试群」的聊天记录.zip")
        try zipData.write(to: zipURL)

        let attachmentsRoot = dir.appendingPathComponent("attachments", isDirectory: true)
        let parser = WeChatNativeForwardParser()
        let parsed = try parser.parseSharedFiles([zipURL], batchID: "rich-batch-01", attachmentsRoot: attachmentsRoot)

        XCTAssertEqual(parsed.title, "全媒体测试群")
        XCTAssertTrue(parsed.isGroup)
        XCTAssertEqual(parsed.messages.count, 5)
        XCTAssertEqual(parsed.messages[0].text, "收到👍 [旺柴] 马上看")
        XCTAssertEqual(parsed.messages[3].sharedURL, "https://example.org/agent-context")
        XCTAssertEqual(parsed.attachments.count, 3)
        XCTAssertEqual(parsed.attachments.map(\.displayName), ["meme_ok.gif", "error_screenshot.png", "Q4架构评审.pdf"])
        XCTAssertTrue(parsed.attachments[0].isImage)
        XCTAssertTrue(parsed.attachments[1].isImage)
        XCTAssertFalse(parsed.attachments[2].isImage)
        for att in parsed.attachments {
            XCTAssertEqual(try posixPermissions(att.fileURL), 0o600)
        }

        let exportRoot = dir.appendingPathComponent("export", isDirectory: true)
        let draft = ChatSessionDraft(
            title: parsed.title,
            isGroup: parsed.isGroup,
            source: .fileImport,
            messages: parsed.messages
        )
        let exported = try MarkdownExporter().export(draft: draft, to: exportRoot)
        let (bundle, _) = CodexDeliveryHelper(homeDirectory: dir).formatClipboardBundle(
            title: parsed.title,
            messages: parsed.messages,
            attachments: parsed.attachments.map(\.fileURL),
            archiveFileURL: exported.summary.fileURL
        )
        XCTAssertTrue(bundle.contains("文件地址: @~/export/chats/全媒体测试群.md"))
        XCTAssertTrue(bundle.contains("收到👍 [旺柴] 马上看"))
        XCTAssertTrue(bundle.contains("https://example.org/agent-context"))
        XCTAssertTrue(bundle.contains("[文件] Q4架构评审.pdf"))
        XCTAssertTrue(bundle.contains("[附件]"))
        XCTAssertTrue(bundle.contains("meme_ok.gif"))
        XCTAssertTrue(bundle.contains("error_screenshot.png"))
        XCTAssertTrue(bundle.contains("Q4架构评审.pdf"))

        // Group vs quoted-nickname DM stem classification
        XCTAssertTrue(WeChatNativeForwardParser.isGroupArchiveStem("001-群聊「全媒体测试群」的聊天记录 (1)"))
        XCTAssertTrue(WeChatNativeForwardParser.isGroupArchiveStem("群聊的聊天记录"))
        XCTAssertFalse(WeChatNativeForwardParser.isGroupArchiveStem("「张三」和「李四」的聊天记录"))
    }

    private func posixPermissions(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}

/// Tiny pure-Swift ZIP writer producing REAL stored/raw-deflate entries via zlib, with knobs for hostile archives.
enum TestZipBuilder {
    struct Entry {
        var name: String
        var data: Data
        var method: UInt16
        var flags: UInt16 = 0
        var externalAttr: UInt32 = UInt32(0o100644) << 16
        var crcOverride: UInt32? = nil
    }

    static func build(_ entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let crc = entry.crcOverride ?? crc32Of(entry.data)
            let payload = entry.method == 8 ? deflateRaw(entry.data) : entry.data
            let flags = entry.flags | 0x0800
            let offset = UInt32(out.count)

            out.appendLE(UInt32(0x0403_4B50))
            out.appendLE(UInt16(20))
            out.appendLE(flags)
            out.appendLE(entry.method)
            out.appendLE(UInt16(0)); out.appendLE(UInt16(0x5A21))
            out.appendLE(crc)
            out.appendLE(UInt32(payload.count))
            out.appendLE(UInt32(entry.data.count))
            out.appendLE(UInt16(nameBytes.count))
            out.appendLE(UInt16(0))
            out.append(nameBytes)
            out.append(payload)

            central.appendLE(UInt32(0x0201_4B50))
            central.appendLE(UInt16(0x0314)) // made by Unix, v2.0
            central.appendLE(UInt16(20))
            central.appendLE(flags)
            central.appendLE(entry.method)
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0x5A21))
            central.appendLE(crc)
            central.appendLE(UInt32(payload.count))
            central.appendLE(UInt32(entry.data.count))
            central.appendLE(UInt16(nameBytes.count))
            central.appendLE(UInt16(0)) // extra
            central.appendLE(UInt16(0)) // comment
            central.appendLE(UInt16(0)) // disk start
            central.appendLE(UInt16(0)) // internal attr
            central.appendLE(entry.externalAttr)
            central.appendLE(offset)
            central.append(nameBytes)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.appendLE(UInt32(0x0605_4B50))
        out.appendLE(UInt16(0)); out.appendLE(UInt16(0))
        out.appendLE(UInt16(entries.count)); out.appendLE(UInt16(entries.count))
        out.appendLE(UInt32(central.count))
        out.appendLE(cdOffset)
        out.appendLE(UInt16(0))
        return out
    }

    static func crc32Of(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw -> UInt32 in
            let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self)
            return UInt32(crc32(crc32(0, nil, 0), base, uInt(data.count)))
        }
    }

    static func deflateRaw(_ data: Data) -> Data {
        var stream = z_stream()
        precondition(deflateInit2_(&stream, Z_BEST_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                                   ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK)
        defer { deflateEnd(&stream) }
        let bound = Int(deflateBound(&stream, uLong(data.count))) + 64
        var output = Data(count: bound)
        var input = data
        let produced: Int = input.withUnsafeMutableBytes { inRaw in
            output.withUnsafeMutableBytes { outRaw in
                stream.next_in = inRaw.baseAddress?.assumingMemoryBound(to: Bytef.self)
                stream.avail_in = uInt(data.count)
                stream.next_out = outRaw.baseAddress!.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = uInt(bound)
                precondition(deflate(&stream, Z_FINISH) == Z_STREAM_END)
                return bound - Int(stream.avail_out)
            }
        }
        return output.prefix(produced)
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF)); append(UInt8(value >> 8))
    }

    mutating func appendLE(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { append(UInt8((value >> UInt32(shift)) & 0xFF)) }
    }
}
