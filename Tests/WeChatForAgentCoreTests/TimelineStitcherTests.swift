import XCTest
@testable import WeChatForAgentCore

final class TimelineStitcherTests: XCTestCase {
    func testUpwardScrollStitchesStrictlyChronologicalOrder() {
        let stitcher = TimelineStitcher()

        // Frame 1: bottom of chat (newest messages)
        let f1 = [
            CapturedBubble(side: .peer, senderLabel: "Alice", text: "第五条消息：登录页先保留手机号", timeLabel: "14:20"),
            CapturedBubble(side: .selfUser, text: "第六条消息：收到，我让 Codex 先改一版", isGreen: true),
            CapturedBubble(side: .peer, senderLabel: "Bob", text: "第七条消息：顺便加上单元测试"),
        ]
        let r1 = stitcher.ingestFrame(title: "产品需求群", isGroup: true, bubbles: f1)
        XCTAssertEqual(r1.direction, .initial)
        XCTAssertEqual(r1.totalMessages, 3)

        // Frame 2: user scrolled UP, bottom of Frame 2 overlaps top of Frame 1 (M5, M6)
        let f2 = [
            CapturedBubble(side: .peer, senderLabel: "Alice", text: "第三条消息：背景先同步一下", timeLabel: "14:10"),
            CapturedBubble(side: .selfUser, text: "第四条消息：好的请讲", isGreen: true),
            CapturedBubble(side: .peer, senderLabel: "Alice", text: "第五条消息：登录页先保留手机号", timeLabel: "14:20"),
            CapturedBubble(side: .selfUser, text: "第六条消息：收到，我让 Codex 先改一版", isGreen: true),
        ]
        let r2 = stitcher.ingestFrame(title: "产品需求群", isGroup: true, bubbles: f2)
        XCTAssertEqual(r2.direction, .up)
        XCTAssertEqual(r2.addedCount, 2)
        XCTAssertEqual(r2.totalMessages, 5)

        // Frame 3: user scrolled UP again
        let f3 = [
            CapturedBubble(side: .peer, senderLabel: "Bob", text: "第一条消息：开会前先对一下目标", timeLabel: "14:00"),
            CapturedBubble(side: .selfUser, text: "第二条消息：可以的", isGreen: true),
            CapturedBubble(side: .peer, senderLabel: "Alice", text: "第三条消息：背景先同步一下", timeLabel: "14:10"),
            CapturedBubble(side: .selfUser, text: "第四条消息：好的请讲", isGreen: true),
        ]
        let r3 = stitcher.ingestFrame(title: "产品需求群", isGroup: true, bubbles: f3)
        XCTAssertEqual(r3.direction, .up)
        XCTAssertEqual(r3.addedCount, 2)
        XCTAssertEqual(r3.totalMessages, 7)

        let draft = stitcher.buildDraft(source: .ocrAutoScroll)
        let texts = draft.messages.map(\.text)
        XCTAssertEqual(texts, [
            "第一条消息：开会前先对一下目标",
            "第二条消息：可以的",
            "第三条消息：背景先同步一下",
            "第四条消息：好的请讲",
            "第五条消息：登录页先保留手机号",
            "第六条消息：收到，我让 Codex 先改一版",
            "第七条消息：顺便加上单元测试",
        ])
        XCTAssertEqual(draft.gapCount, 0)
        XCTAssertEqual(draft.messages[0].timeLabel, "14:00")
        XCTAssertEqual(draft.messages[4].timeLabel, "14:20")
    }

    func testClippedTopEdgeBubbleUpgradedToCompleteBubble() {
        let stitcher = TimelineStitcher()

        let f1 = [
            CapturedBubble(side: .peer, senderLabel: "Alice", text: "然后把接口文档发到群里", isTopClipped: true),
            CapturedBubble(side: .selfUser, text: "没问题，今晚搞定", isGreen: true),
        ]
        _ = stitcher.ingestFrame(title: "研发群", isGroup: true, bubbles: f1)

        let f2 = [
            CapturedBubble(side: .peer, senderLabel: "Bob", text: "先确认一下鉴权方案"),
            CapturedBubble(side: .peer, senderLabel: "Alice", text: "我们统一用 Bearer Token 鉴权，然后把接口文档发到群里", isTopClipped: false),
            CapturedBubble(side: .selfUser, text: "没问题，今晚搞定", isGreen: true),
        ]
        let r2 = stitcher.ingestFrame(title: "研发群", isGroup: true, bubbles: f2)
        XCTAssertEqual(r2.direction, .up)
        XCTAssertEqual(r2.upgradedCount, 1)
        XCTAssertEqual(r2.totalMessages, 3)

        let draft = stitcher.buildDraft(source: .ocrScroll)
        XCTAssertEqual(draft.messages[1].text, "我们统一用 Bearer Token 鉴权，然后把接口文档发到群里")
    }

    func testDownwardScrollAndStationaryFrame() {
        let stitcher = TimelineStitcher()
        let f1 = [
            CapturedBubble(side: .peer, text: "消息 A 需求背景说明"),
            CapturedBubble(side: .selfUser, text: "消息 B 技术方案草稿", isGreen: true),
        ]
        _ = stitcher.ingestFrame(title: "张三", isGroup: false, bubbles: f1)

        // Exact same frame -> unchanged, 0 added
        let rSame = stitcher.ingestFrame(title: "张三", isGroup: false, bubbles: f1)
        XCTAssertEqual(rSame.direction, .unchanged)
        XCTAssertEqual(rSame.addedCount, 0)

        // Scroll down
        let f2 = [
            CapturedBubble(side: .selfUser, text: "消息 B 技术方案草稿", isGreen: true),
            CapturedBubble(side: .peer, text: "消息 C 确认开始开发"),
        ]
        let rDown = stitcher.ingestFrame(title: "张三", isGroup: false, bubbles: f2)
        XCTAssertEqual(rDown.direction, .down)
        XCTAssertEqual(rDown.totalMessages, 3)
        XCTAssertEqual(stitcher.buildDraft(source: .ocrScroll).messages.map(\.text), [
            "消息 A 需求背景说明",
            "消息 B 技术方案草稿",
            "消息 C 确认开始开发",
        ])
    }

    func testDiscontinuousJumpInsertsExplicitGapMarker() {
        let stitcher = TimelineStitcher()
        _ = stitcher.ingestFrame(title: "测试群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, text: "昨天下午讨论的完整结论在这里"),
            CapturedBubble(side: .selfUser, text: "好的我先记下来", isGreen: true),
        ])

        // Completely disjoint older frame (user scrolled way too fast)
        let rGap = stitcher.ingestFrame(title: "测试群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, text: "上周一关于项目立项的讨论记录"),
            CapturedBubble(side: .peer, text: "大家觉得第一版先聚焦单点功能"),
        ])
        XCTAssertEqual(rGap.direction, .gapUp)
        XCTAssertEqual(rGap.gapCount, 1)

        let draft = stitcher.buildDraft(source: .ocrScroll)
        XCTAssertEqual(draft.nonGapMessageCount, 4)
        XCTAssertTrue(draft.messages.contains(where: \.isGapMarker))
    }

    func testShortGenericBubbleDoesNotFalseMergeAcrossDisjointFrames() {
        let stitcher = TimelineStitcher()
        _ = stitcher.ingestFrame(title: "测试群", isGroup: true, bubbles: [
            CapturedBubble(side: .selfUser, text: "好的", isGreen: true),
            CapturedBubble(side: .peer, text: "下午三点准时上线发布"),
            CapturedBubble(side: .peer, text: "发布前记得跑一遍全量单测"),
        ])

        // Unrelated older frame that also ends with a 2-char "好的"
        let report = stitcher.ingestFrame(title: "测试群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, text: "昨天设计稿已经定版了"),
            CapturedBubble(side: .peer, text: "请尽快同步到前端仓库"),
            CapturedBubble(side: .selfUser, text: "好的", isGreen: true),
        ])
        XCTAssertEqual(report.direction, .gapUp)
        XCTAssertEqual(report.gapCount, 1)
    }

    func testTinyTopClippedSliverReplacedWithoutGapWhenInteriorMatches() {
        let stitcher = TimelineStitcher()
        // Frame 1 starts with a 2-char top-clipped sliver ("ok") followed by 2 complete bubbles
        _ = stitcher.ingestFrame(title: "技术群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, text: "可以", isTopClipped: true),
            CapturedBubble(side: .selfUser, text: "那我今天把核心引擎迁到独立仓库", isGreen: true),
            CapturedBubble(side: .peer, text: "好，记得补全自动化测试"),
        ])

        // Frame 2 scrolled up: full version of the clipped bubble + older message + matching 2 interior bubbles
        let r2 = stitcher.ingestFrame(title: "技术群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, text: "先确认导出目录就用 RawContext"),
            CapturedBubble(side: .peer, text: "完全没有问题，这样结构很清晰可以", isTopClipped: false),
            CapturedBubble(side: .selfUser, text: "那我今天把核心引擎迁到独立仓库", isGreen: true),
            CapturedBubble(side: .peer, text: "好，记得补全自动化测试"),
        ])
        XCTAssertEqual(r2.direction, .up)
        XCTAssertEqual(r2.gapCount, 0)
        XCTAssertEqual(stitcher.buildDraft(source: .ocrAutoScroll).messages.map(\.text), [
            "先确认导出目录就用 RawContext",
            "完全没有问题，这样结构很清晰可以",
            "那我今天把核心引擎迁到独立仓库",
            "好，记得补全自动化测试",
        ])
    }

    func testBidirectionalFrameExpansionKeepsBothPrefixAndSuffix() {
        let stitcher = TimelineStitcher()
        _ = stitcher.ingestFrame(title: "测试", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "中间第一条完整消息内容"),
            CapturedBubble(side: .selfUser, text: "中间第二条完整回复内容", isGreen: true),
        ])

        // Superset frame covering prefix + existing + suffix
        let r2 = stitcher.ingestFrame(title: "测试", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "头部新增的一条更早消息"),
            CapturedBubble(side: .peer, text: "中间第一条完整消息内容"),
            CapturedBubble(side: .selfUser, text: "中间第二条完整回复内容", isGreen: true),
            CapturedBubble(side: .peer, text: "尾部新增的一条更新消息"),
        ])
        XCTAssertEqual(r2.addedCount, 2)
        XCTAssertEqual(stitcher.buildDraft(source: .ocrScroll).messages.map(\.text), [
            "头部新增的一条更早消息",
            "中间第一条完整消息内容",
            "中间第二条完整回复内容",
            "尾部新增的一条更新消息",
        ])
    }
}
