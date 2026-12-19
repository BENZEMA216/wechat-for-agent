import CoreFoundation
import XCTest
@testable import WeChatForAgentCore

final class ParserTests: XCTestCase {
    private let parser = ClipboardAndFileParser()

    func testParseMergedForwardAndQuoteBlock() throws {
        let raw = """
        群聊「登录改版讨论群」的聊天记录
        ———— 2026-12-19 ————
        Alice 14:02
        本周五前需要把 OAuth 回调修完

        我 14:05
        「Alice：本周五前需要把 OAuth 回调修完」
        - - - - - - - - - - - - - - -
        收到，今晚就给 Codex 跑修复分支

        Bob 14:06
        [动画表情]

        Bob 14:07
        <msg><appmsg><title><![CDATA[接口设计文档]]></title><des><![CDATA[v2 鉴权说明]]></des><url>https://example.com/docs?a=1&b=2</url></appmsg></msg>

        系统 14:08
        <sysmsg type="revokemsg"><revokemsg><replacemsg>撤回了一条消息</replacemsg></revokemsg></sysmsg>
        """

        XCTAssertTrue(parser.looksLikeWeChatThread(raw))
        let draft = try parser.parsePastedText(raw)
        XCTAssertEqual(draft.title, "登录改版讨论群")
        XCTAssertTrue(draft.isGroup)
        XCTAssertEqual(draft.messages.count, 3)
        XCTAssertEqual(draft.messages[0].sender, "Alice")
        XCTAssertEqual(draft.messages[0].timeLabel, "2026-12-19 14:02")
        XCTAssertEqual(draft.messages[1].side, .selfUser)
        XCTAssertTrue(draft.messages[1].text.contains("[回复「Alice：本周五前需要把 OAuth 回调修完」]"))
        XCTAssertTrue(draft.messages[2].text.contains("接口设计文档"))
        XCTAssertEqual(draft.messages[2].sharedURL, "https://example.com/docs?a=1&b=2")
    }

    func testParseWeFlowJSONWithRichFields() throws {
        let json = """
        {
          "session": {
            "accountId": "123456@chatroom",
            "displayName": "核心研发群",
            "type": "group"
          },
          "messages": [
            {
              "serverId": "srv1001",
              "senderName": "Alice",
              "isSender": 0,
              "createTime": 1797660000,
              "content": "[语音]",
              "voiceText": "明天上午十点评审新架构"
            },
            {
              "serverId": "srv1002",
              "senderName": "MeUser",
              "isSender": 1,
              "createTime": 1797660120,
              "content": "好的，附文档链接",
              "linkCard": {
                "title": "架构 RFC",
                "url": "https://example.org/rfc-01"
              },
              "referMsg": {
                "senderName": "Alice",
                "content": "明天上午十点评审新架构"
              }
            }
          ]
        }
        """

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("weflow-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let drafts = try parser.parseFile(at: tmp)
        XCTAssertEqual(drafts.count, 1)
        let draft = drafts[0]
        XCTAssertEqual(draft.title, "核心研发群")
        XCTAssertTrue(draft.isGroup)
        XCTAssertEqual(draft.messages.count, 2)
        XCTAssertEqual(draft.messages[0].text, "[语音转写] 明天上午十点评审新架构")
        XCTAssertEqual(draft.messages[1].side, .selfUser)
        XCTAssertEqual(draft.messages[1].sender, "我")
        XCTAssertTrue(draft.messages[1].text.contains("https://example.org/rfc-01"))
        XCTAssertTrue(draft.messages[1].text.contains("[回复「Alice: 明天上午十点评审新架构」]"))
    }

    func testParseChatLabJSONFiltersSystemMessages() throws {
        let json = """
        {
          "chatlab": "1.0",
          "meta": { "name": "设计对齐群", "type": "group", "groupId": "g_01" },
          "members": [
            { "platformId": "u1", "groupNickname": "设计师小王", "isSelf": false },
            { "platformId": "u2", "groupNickname": "我自己", "isSelf": true }
          ],
          "messages": [
            { "type": 80, "sender": "sys", "content": "小王加入了群聊", "timestamp": 1797660000 },
            { "type": 1, "sender": "u1", "content": "首页按钮改成了翡翠绿", "timestamp": 1797660060 },
            { "type": 1, "sender": "u2", "content": "视觉很干净，直接合入", "timestamp": 1797660120 }
          ]
        }
        """
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("chatlab-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let drafts = try parser.parseFile(at: tmp)
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts[0].title, "设计对齐群")
        XCTAssertEqual(drafts[0].messages.count, 2)
        XCTAssertEqual(drafts[0].messages[0].sender, "设计师小王")
        XCTAssertEqual(drafts[0].messages[1].side, .selfUser)
    }

    func testParseCSVWithGB18030EncodingAndMultilineQuotes() throws {
        let csv = """
        时间,发送者,是否自己,内容
        2026-12-19 09:00,产品经理,0,"第一行需求说明
        第二行补充细节"
        2026-12-19 09:05,本人,1,收到立刻排期
        """
        let gbEncoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        let data = try XCTUnwrap(csv.data(using: gbEncoding))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("需求同步.csv")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let drafts = try parser.parseFile(at: tmp)
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts[0].messages.count, 2)
        XCTAssertTrue(drafts[0].messages[0].text.contains("第一行需求说明\n第二行补充细节"))
        XCTAssertEqual(drafts[0].messages[1].side, .selfUser)
    }

    func testParseHTMLStripsScriptsAndExtractsMessages() throws {
        let html = """
        <!doctype html>
        <html>
        <head><title>客户端反馈群</title><script>alert('xss')</script></head>
        <body>
          <div>[2026-12-19 10:00] Alice: 启动速度比上一版快很多</div>
          <div>[2026-12-19 10:02] 我: 感谢反馈，下一版继续优化</div>
        </body>
        </html>
        """
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-\(UUID().uuidString).html")
        try Data(html.utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let drafts = try parser.parseFile(at: tmp)
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts[0].title, "客户端反馈群")
        XCTAssertEqual(drafts[0].messages.count, 2)
        XCTAssertFalse(drafts[0].messages[0].text.contains("alert"))
    }

    func testZipArchiveValidAndBlocksZipSlip() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("wfa-ziptest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // 1. Valid ZIP archive
        let txtFile = workDir.appendingPathComponent("alpha_chat.txt")
        try """
        [2026-12-19 11:00] Alice: 第一条测试消息
        [2026-12-19 11:01] 我: 第二条回复消息
        """.write(to: txtFile, atomically: true, encoding: .utf8)

        let goodZip = workDir.appendingPathComponent("good.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = workDir
        zipProc.arguments = ["-q", goodZip.path, "alpha_chat.txt"]
        try zipProc.run()
        zipProc.waitUntilExit()
        XCTAssertEqual(zipProc.terminationStatus, 0)

        let drafts = try parser.parseFile(at: goodZip)
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts[0].messages.count, 2)

        // 2. Malicious Zip-Slip archive built via python3 stdlib zipfile (synthetic only)
        let badZip = workDir.appendingPathComponent("evil.zip")
        let py = Process()
        py.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        py.arguments = [
            "-c",
            "import zipfile, sys; z = zipfile.ZipFile(sys.argv[1], 'w'); z.writestr('../../escape.txt', '[2026-12-19 12:00] A: hi'); z.close()",
            badZip.path,
        ]
        try py.run()
        py.waitUntilExit()
        XCTAssertEqual(py.terminationStatus, 0)

        XCTAssertThrowsError(try parser.parseFile(at: badZip)) { err in
            guard case ClipboardAndFileParser.ParseError.unsafeArchive = err else {
                XCTFail("Expected unsafeArchive error, got \(err)")
                return
            }
        }

        // 3. Valid ZIP with glob brackets in filename (`聊天记录[2026].zip`) must succeed!
        let bracketZip = workDir.appendingPathComponent("聊天记录[2026].zip")
        try fm.copyItem(at: goodZip, to: bracketZip)
        let bracketDrafts = try parser.parseFile(at: bracketZip)
        XCTAssertEqual(bracketDrafts.count, 1)
        XCTAssertEqual(bracketDrafts[0].messages.count, 2)
    }

    func testDeveloperMessagesWithAngleBracketsAndDoctypeArePreserved() throws {
        let raw = """
        [2026-12-19 15:00] Alice: 执行 git commit -m <msg> 即可提交
        [2026-12-19 15:01] 我: 模板头部记得加 <!DOCTYPE html> 和 &lt;msg&gt; 转义
        """
        let draft = try parser.parsePastedText(raw)
        XCTAssertEqual(draft.messages.count, 2)
        XCTAssertTrue(draft.messages[0].text.contains("git commit -m <msg>"))
        XCTAssertTrue(draft.messages[1].text.contains("<!DOCTYPE html>"))
        XCTAssertTrue(draft.messages[1].text.contains("<msg>"))
    }
}
