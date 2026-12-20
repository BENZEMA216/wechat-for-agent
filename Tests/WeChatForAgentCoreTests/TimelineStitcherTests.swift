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

    func testTallMultiScreenBubbleStitchesWithoutDuplicateOrGap() {
        let stitcher = TimelineStitcher()
        let allLines = (1...12).map { "超长单条气泡第\($0)行用于测试跨屏向上滚动拼接完整正文" }

        // Frame 0: bottom slice (lines 7..12, top-clipped)
        let r0 = stitcher.ingestFrame(title: "长消息测试", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: allLines[6...11].joined(separator: "\n"), isTopClipped: true, isBottomClipped: false),
        ], preferredGapDirection: .down)
        XCTAssertEqual(r0.direction, .initial)

        // Frame 1: scrolled UP -> middle slice (lines 4..9, clipped both ends)
        let r1 = stitcher.ingestFrame(title: "长消息测试", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: allLines[3...8].joined(separator: "\n"), isTopClipped: true, isBottomClipped: true),
        ], preferredGapDirection: .up)
        XCTAssertEqual(r1.gapCount, 0)
        XCTAssertEqual(r1.totalMessages, 1)

        // Frame 2: scrolled UP -> top slice (lines 1..6, bottom-clipped) plus earlier message above it
        let r2 = stitcher.ingestFrame(title: "长消息测试", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "长消息前面的一条正常提问"),
            CapturedBubble(side: .peer, text: allLines[0...5].joined(separator: "\n"), isTopClipped: false, isBottomClipped: true),
        ], preferredGapDirection: .up)
        XCTAssertEqual(r2.gapCount, 0)
        XCTAssertEqual(r2.totalMessages, 2)

        let draft = stitcher.buildDraft(source: .ambientOCR)
        XCTAssertEqual(draft.gapCount, 0)
        XCTAssertEqual(draft.messages.count, 2)
        XCTAssertEqual(draft.messages[0].text, "长消息前面的一条正常提问")
        XCTAssertEqual(draft.messages[1].text, allLines.joined(separator: "\n"))
    }

    func testTallBubbleDownwardScrollWithRepeatedLineAndOneLinePeek() {
        let stitcher = TimelineStitcher()
        let divider = "==================== 阶段汇总分隔线 ===================="
        let allLines = [
            divider,
            "第一部分：需求边界与验收清单全部核对完成",
            "第二部分：客户端界面交互细节逐项确认无误",
            "第三部分：后端接口超时重试策略补充说明",
            "第四部分：自动化回归用例覆盖率已达标",
            "第五部分：灰度发布回滚预案演练完毕",
            "第六部分：值班告警阈值配置检查完毕",
            "第七部分：版本发布说明文档终稿定版",
            divider,
            "第八部分：最终上线结论与后续跟进安排",
        ]

        // Frame 0: 1-line peek at the top of the tall bubble (bottom-clipped, NOT top-clipped)
        _ = stitcher.ingestFrame(title: "向下滚动测试", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "前置普通短消息"),
            CapturedBubble(side: .peer, text: allLines[0], isTopClipped: false, isBottomClipped: true),
        ], preferredGapDirection: .down)

        // Frame 1: scrolled DOWN -> top slice [0..5] (still unclipped top, bottom-clipped)
        _ = stitcher.ingestFrame(title: "向下滚动测试", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "前置普通短消息"),
            CapturedBubble(side: .peer, text: allLines[0...5].joined(separator: "\n"), isTopClipped: false, isBottomClipped: true),
        ], preferredGapDirection: .down)

        // Frame 2: scrolled DOWN -> middle slice [3..8] ending with repeated `divider == allLines[0]`
        // Must append downward (NOT prepend above the unclipped top!)
        let r2 = stitcher.ingestFrame(title: "向下滚动测试", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: allLines[3...8].joined(separator: "\n"), isTopClipped: true, isBottomClipped: true),
        ], preferredGapDirection: .down)
        XCTAssertEqual(r2.gapCount, 0)

        // Frame 3: scrolled DOWN -> bottom slice [6..9] + trailing message
        let r3 = stitcher.ingestFrame(title: "向下滚动测试", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: allLines[6...9].joined(separator: "\n"), isTopClipped: true, isBottomClipped: false),
            CapturedBubble(side: .selfUser, text: "收到，按这个版本推进", isGreen: true),
        ], preferredGapDirection: .down)
        XCTAssertEqual(r3.gapCount, 0)

        let draft = stitcher.buildDraft(source: .ambientOCR)
        XCTAssertEqual(draft.gapCount, 0)
        XCTAssertEqual(draft.messages.count, 3)
        XCTAssertEqual(draft.messages[0].text, "前置普通短消息")
        XCTAssertEqual(draft.messages[1].text, allLines.joined(separator: "\n"))
        XCTAssertEqual(draft.messages[2].text, "收到，按这个版本推进")
    }

    func testBottomClippedMessageNeverMergesWithDistinctUnclippedMessageSharingBoilerplateLine() {
        let stitcher = TimelineStitcher()
        let sharedLine = "请各位负责人于今日下午六点前同步最新进展"

        // Frame 0: bottom-clipped Message 1 ending with `sharedLine`
        _ = stitcher.ingestFrame(title: "边界防误合并", isGroup: false, bubbles: [
            CapturedBubble(side: .peer, text: "项目排期同步开头说明消息"),
            CapturedBubble(
                side: .peer,
                text: "第一条独立长消息的开头说明内容\n中间补充一条关于测试环境的细节\n\(sharedLine)",
                isTopClipped: false,
                isBottomClipped: true
            ),
        ], preferredGapDirection: .down)

        // Frame 1: scrolled DOWN -> full Message 1 + distinct UNCLIPPED Message 2 starting with `sharedLine`
        _ = stitcher.ingestFrame(title: "边界防误合并", isGroup: false, bubbles: [
            CapturedBubble(
                side: .peer,
                text: "第一条独立长消息的开头说明内容\n中间补充一条关于测试环境的细节\n\(sharedLine)\n第一条消息的完整结尾段落",
                isTopClipped: false,
                isBottomClipped: false
            ),
            CapturedBubble(
                side: .peer,
                text: "\(sharedLine)\n第二条完全独立的后续通知事项\n请确认排期没有冲突谢谢",
                isTopClipped: false,
                isBottomClipped: false
            ),
        ], preferredGapDirection: .down)

        let draft = stitcher.buildDraft(source: .ambientOCR)
        XCTAssertEqual(draft.messages.count, 3)
        XCTAssertTrue(draft.messages[1].text.contains("第一条消息的完整结尾段落"))
        XCTAssertTrue(draft.messages[2].text.contains("第二条完全独立的后续通知事项"))

        // Also verify: if Frame 1 has ONLY the distinct unclipped Message 2 (without Message 1),
        // slidingLineOverlap (which requires `&&` on clip flags) MUST NOT merge/overwrite Message 1!
        let stitcher2 = TimelineStitcher()
        _ = stitcher2.ingestFrame(title: "防覆盖", isGroup: false, bubbles: [
            CapturedBubble(
                side: .peer,
                text: "第一条被底边截断的消息开头内容\n中间还有一行独立上下文\n\(sharedLine)",
                isTopClipped: false,
                isBottomClipped: true
            ),
        ], preferredGapDirection: .down)
        _ = stitcher2.ingestFrame(title: "防覆盖", isGroup: false, bubbles: [
            CapturedBubble(
                side: .peer,
                text: "\(sharedLine)\n第二条未截断且字数更长的全新消息体内容\n补充更多完整业务说明细节",
                isTopClipped: false,
                isBottomClipped: false
            ),
        ], preferredGapDirection: .down)
        let draft2 = stitcher2.buildDraft(source: .ambientOCR)
        let texts2 = draft2.messages.map(\.text)
        XCTAssertTrue(texts2.contains { $0.contains("第一条被底边截断的消息开头内容") }, "Distinct bottom-clipped message must NEVER be overwritten by unclipped next message: \(texts2)")
        XCTAssertTrue(texts2.contains { $0.contains("第二条未截断且字数更长的全新消息体内容") })
    }
}
