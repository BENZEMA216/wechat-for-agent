import Foundation
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore

final class V063FourBugsRegressionTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-v063-bugs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Bug 1: Live ScreenCaptureKit verification, diagnostics & actionable denial toasts

    func testLiveScreenCaptureVerificationOverridesStalePreflightCache() {
        let baselinePreflight = CGPreflightScreenCaptureAccess()
        defer { CaptureBoundary.markLiveScreenCaptureVerified(false) }

        CaptureBoundary.markLiveScreenCaptureVerified(false)
        XCTAssertFalse(CaptureBoundary.isLiveScreenCaptureVerified())
        XCTAssertEqual(CaptureBoundary.hasScreenCapturePermission(), baselinePreflight)

        // When live SCShareableContent succeeds despite a stale process-cached preflight false,
        // `hasScreenCapturePermission()` must immediately flip to true (clearing the orange warning triangle).
        CaptureBoundary.markLiveScreenCaptureVerified(true)
        XCTAssertTrue(CaptureBoundary.isLiveScreenCaptureVerified())
        XCTAssertTrue(CaptureBoundary.hasScreenCapturePermission())
        XCTAssertFalse(
            DockPermissionPolicy.shouldShowWarningTriangle(
                for: PermissionStatus(hasScreenRecording: CaptureBoundary.hasScreenCapturePermission(), hasAccessibility: false)
            )
        )

        // Resetting TCC or hitting denial clears the verified flag cleanly.
        CaptureBoundary.markLiveScreenCaptureVerified(false)
        XCTAssertFalse(CaptureBoundary.isLiveScreenCaptureVerified())
    }

    func testScreenCaptureDiagnosticAndFailureToastsSurfaceExactRootCause() {
        let deniedStatus = PermissionStatus(hasScreenRecording: false, hasAccessibility: true)

        // 1. Running directly from mounted DMG (/Volumes/...)
        let dmgDiag = ScreenCaptureDiagnostic.evaluate(
            runningBundlePath: "/Volumes/WeChat for Agent/WeChat for Agent.app",
            candidateAppPaths: ["/Applications/WeChat for Agent.app"],
            isAdHocSigned: true,
            preflightGranted: false
        )
        XCTAssertTrue(dmgDiag.isRunningFromDiskImage)
        let dmgToast = DockPermissionPolicy.captureFailureToast(
            for: .screenRecordingDenied(dmgDiag),
            status: deniedStatus
        )
        XCTAssertEqual(dmgToast.style, .warning)
        XCTAssertTrue(dmgToast.title.contains("应用程序"))
        XCTAssertTrue(dmgToast.subtitle.contains("/Applications"))

        // 1b. Gatekeeper App Translocation (/private/var/folders/.../AppTranslocation/...)
        let translocatedDiag = ScreenCaptureDiagnostic.evaluate(
            runningBundlePath: "/private/var/folders/xx/yy/T/AppTranslocation/1234/d/WeChat for Agent.app",
            candidateAppPaths: ["/Users/demo/Downloads/WeChat for Agent.app"],
            isAdHocSigned: true,
            preflightGranted: false
        )
        XCTAssertTrue(translocatedDiag.isAppTranslocated)
        XCTAssertTrue(translocatedDiag.needsMoveToApplications)
        let translocatedToast = DockPermissionPolicy.captureFailureToast(
            for: .screenRecordingDenied(translocatedDiag),
            status: deniedStatus
        )
        XCTAssertTrue(translocatedToast.title.contains("应用程序"))

        // 2. Duplicate sibling `.app` installation (e.g. both /Applications and ~/Applications)
        let dupDiag = ScreenCaptureDiagnostic.evaluate(
            runningBundlePath: "/Applications/WeChat for Agent.app",
            candidateAppPaths: [
                "/Applications/WeChat for Agent.app",
                "/Users/demo/Applications/WeChat for Agent.app",
            ],
            isAdHocSigned: true,
            preflightGranted: false
        )
        XCTAssertFalse(dupDiag.isRunningFromDiskImage)
        XCTAssertEqual(dupDiag.duplicateAppBundlePaths, ["/Users/demo/Applications/WeChat for Agent.app"])
        let dupToast = DockPermissionPolicy.captureFailureToast(
            for: .screenRecordingDenied(dupDiag),
            status: deniedStatus
        )
        XCTAssertEqual(dupToast.style, .warning)
        XCTAssertTrue(dupToast.title.contains("多份"))
        XCTAssertTrue(dupToast.subtitle.contains("清理旧授权"))

        // 3. Stale TCC signature mismatch after ad-hoc upgrade (single copy in /Applications)
        let staleDiag = ScreenCaptureDiagnostic.evaluate(
            runningBundlePath: "/Applications/WeChat for Agent.app",
            candidateAppPaths: ["/Applications/WeChat for Agent.app"],
            isAdHocSigned: true,
            preflightGranted: false
        )
        XCTAssertTrue(staleDiag.duplicateAppBundlePaths.isEmpty)
        let staleToast = DockPermissionPolicy.captureFailureToast(
            for: .screenRecordingDenied(staleDiag),
            status: deniedStatus
        )
        XCTAssertEqual(staleToast.style, .warning)
        XCTAssertTrue(staleToast.title.contains("屏幕录制"))
        XCTAssertTrue(staleToast.subtitle.contains("一键清理旧授权"))
        XCTAssertNotEqual(staleToast.title, "未获取到当前会话记录")

        // 4. SCStreamError -3801 classification
        let scDenied = NSError(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: -3801)
        XCTAssertTrue(WeChatFrameRecognizer.isScreenCapturePermissionDeniedError(scDenied))
        let unrelated = NSError(domain: NSPOSIXErrorDomain, code: 2)
        XCTAssertFalse(WeChatFrameRecognizer.isScreenCapturePermissionDeniedError(unrelated))

        // 5. Missing WeChat window vs no readable messages
        let noWinToast = DockPermissionPolicy.captureFailureToast(for: .noWeChatWindow, status: deniedStatus)
        XCTAssertTrue(noWinToast.title.contains("微信窗口"))
        let noMsgToast = DockPermissionPolicy.captureFailureToast(
            for: .noReadableMessages,
            status: PermissionStatus(hasScreenRecording: true, hasAccessibility: true)
        )
        XCTAssertEqual(noMsgToast.title, "未获取到当前会话记录")
    }

    // MARK: - Bug 2: Same-minute price edits must NEVER be erroneously merged

    func testSameMinutePriceEditDecimalAndIntegerNeverMergeAcrossDedupAndMerge() {
        // 1. normalizeForDedup must preserve decimal points between digits ("1.5万" != "15万")
        XCTAssertNotEqual(
            TextSanitizer.normalizeForDedup("1.5万"),
            TextSanitizer.normalizeForDedup("15万"),
            "Decimal point between digits must survive normalizeForDedup"
        )
        XCTAssertNotEqual(
            TextSanitizer.normalizeForDedup("报价 1.5 万"),
            TextSanitizer.normalizeForDedup("报价 15 万")
        )
        XCTAssertNotEqual(
            TextSanitizer.normalizeForDedup("１．５万"),
            TextSanitizer.normalizeForDedup("１５万")
        )
        XCTAssertNotEqual(
            TextSanitizer.normalizeForDedup("10%"),
            TextSanitizer.normalizeForDedup("10")
        )

        // 2. ChatMessage deterministic IDs in the same minute must not collide
        let msgA = ChatMessage(sender: "Alice", side: .peer, text: "报价1.5万", timeLabel: "2026-12-20 15:22")
        let msgB = ChatMessage(sender: "Alice", side: .peer, text: "报价15万", timeLabel: "2026-12-20 15:22")
        XCTAssertNotEqual(msgA.id, msgB.id)

        // 3. MarkdownExporter same-minute merge: "1.5万" stored + "15万" incoming must keep BOTH
        let mergedShort = MarkdownExporter.mergeChronologicalMessages(
            stored: [msgA],
            fresh: [msgB],
            redaction: .disabled
        )
        XCTAssertEqual(mergedShort.map(\.text), ["报价1.5万", "报价15万"])

        let mergedBothFresh = MarkdownExporter.mergeChronologicalMessages(
            stored: [msgA],
            fresh: [msgA, msgB],
            redaction: .disabled
        )
        XCTAssertEqual(mergedBothFresh.map(\.text), ["报价1.5万", "报价15万"])

        // 4. Same-minute prefix/suffix digit extension: "最终报价1500" vs "最终报价15000"
        let prefixA = ChatMessage(sender: "Alice", side: .peer, text: "最终报价1500", timeLabel: "2026-12-20 15:22")
        let prefixB = ChatMessage(sender: "Alice", side: .peer, text: "最终报价15000", timeLabel: "2026-12-20 15:22")
        let mergedPrefix = MarkdownExporter.mergeChronologicalMessages(
            stored: [prefixA],
            fresh: [prefixB],
            redaction: .disabled
        )
        XCTAssertEqual(mergedPrefix.map(\.text), ["最终报价1500", "最终报价15000"])

        // 5. Same-minute long-sentence fuzzy price edits (Dice bigram >= 0.86) must keep BOTH
        let longDecimalA = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "这个方案最终报价先按1.5万来算，明天确认一下",
            timeLabel: "2026-12-20 15:22"
        )
        let longDecimalB = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "这个方案最终报价先按15万来算，明天确认一下",
            timeLabel: "2026-12-20 15:22"
        )
        let mergedLongDecimal = MarkdownExporter.mergeChronologicalMessages(
            stored: [longDecimalA],
            fresh: [longDecimalB],
            redaction: .disabled
        )
        XCTAssertEqual(
            mergedLongDecimal.map(\.text),
            [longDecimalA.text, longDecimalB.text]
        )

        let longDigitA = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "这个方案最终报价先按12000元来算，明天确认一下",
            timeLabel: "2026-12-20 15:22"
        )
        let longDigitB = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "这个方案最终报价先按15000元来算，明天确认一下",
            timeLabel: "2026-12-20 15:22"
        )
        let mergedLongDigit = MarkdownExporter.mergeChronologicalMessages(
            stored: [longDigitA],
            fresh: [longDigitB],
            redaction: .disabled
        )
        XCTAssertEqual(mergedLongDigit.map(\.text), [longDigitA.text, longDigitB.text])

        // 6. Chinese numeral & currency unit price edits in the same minute must keep BOTH
        let zhNumA = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "这个方案最终报价先按两万来算，明天确认一下",
            timeLabel: "2026-12-20 15:22"
        )
        let zhNumB = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "这个方案最终报价先按三万来算，明天确认一下",
            timeLabel: "2026-12-20 15:22"
        )
        let mergedZhNum = MarkdownExporter.mergeChronologicalMessages(
            stored: [zhNumA],
            fresh: [zhNumB],
            redaction: .disabled
        )
        XCTAssertEqual(mergedZhNum.map(\.text), [zhNumA.text, zhNumB.text])

        let unitA = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "这个方案最终报价1500元，明天发合同确认",
            timeLabel: "2026-12-20 15:22"
        )
        let unitB = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "这个方案最终报价1500万，明天发合同确认",
            timeLabel: "2026-12-20 15:22"
        )
        let mergedUnit = MarkdownExporter.mergeChronologicalMessages(
            stored: [unitA],
            fresh: [unitB],
            redaction: .disabled
        )
        XCTAssertEqual(mergedUnit.map(\.text), [unitA.text, unitB.text])

        // 6b. Chinese round-magnitude ("十万" vs "百万"), currency prefixes ("RMB12000" vs "RMB15000",
        //     "$1500" vs "¥1500"), compound magnitude+currency ("1.5万元" vs "1.5万美元"),
        //     and space-separated English units ("1500 USD" vs "1500 RMB") must NEVER merge.
        let roundMagA = ChatMessage(sender: "Alice", side: .peer, text: "这个方案最终报价先按十万来算，明天确认一下", timeLabel: "2026-12-20 15:22")
        let roundMagB = ChatMessage(sender: "Alice", side: .peer, text: "这个方案最终报价先按百万来算，明天确认一下", timeLabel: "2026-12-20 15:22")
        XCTAssertEqual(
            MarkdownExporter.mergeChronologicalMessages(stored: [roundMagA], fresh: [roundMagB], redaction: .disabled).map(\.text),
            [roundMagA.text, roundMagB.text]
        )

        let rmbA = ChatMessage(sender: "Alice", side: .peer, text: "这个方案最终报价RMB12000，明天发合同确认", timeLabel: "2026-12-20 15:22")
        let rmbB = ChatMessage(sender: "Alice", side: .peer, text: "这个方案最终报价RMB15000，明天发合同确认", timeLabel: "2026-12-20 15:22")
        XCTAssertEqual(
            MarkdownExporter.mergeChronologicalMessages(stored: [rmbA], fresh: [rmbB], redaction: .disabled).map(\.text),
            [rmbA.text, rmbB.text]
        )

        let symA = ChatMessage(sender: "Alice", side: .peer, text: "报价$1500", timeLabel: "2026-12-20 15:22")
        let symB = ChatMessage(sender: "Alice", side: .peer, text: "报价¥1500", timeLabel: "2026-12-20 15:22")
        XCTAssertNotEqual(TextSanitizer.normalizeForDedup(symA.text), TextSanitizer.normalizeForDedup(symB.text))
        XCTAssertEqual(TextSanitizer.normalizeForDedup("报价￥1500"), TextSanitizer.normalizeForDedup("报价¥1500"))
        XCTAssertEqual(
            MarkdownExporter.mergeChronologicalMessages(stored: [symA], fresh: [symB], redaction: .disabled).map(\.text),
            [symA.text, symB.text]
        )

        let compoundA = ChatMessage(sender: "Alice", side: .peer, text: "这个方案最终报价先按1.5万元来算，明天确认一下", timeLabel: "2026-12-20 15:22")
        let compoundB = ChatMessage(sender: "Alice", side: .peer, text: "这个方案最终报价先按1.5万美元来算，明天确认一下", timeLabel: "2026-12-20 15:22")
        XCTAssertEqual(
            MarkdownExporter.mergeChronologicalMessages(stored: [compoundA], fresh: [compoundB], redaction: .disabled).map(\.text),
            [compoundA.text, compoundB.text]
        )

        let spacedEngA = ChatMessage(sender: "Alice", side: .peer, text: "这个方案最终报价1500 USD，明天发合同确认", timeLabel: "2026-12-20 15:22")
        let spacedEngB = ChatMessage(sender: "Alice", side: .peer, text: "这个方案最终报价1500 RMB，明天发合同确认", timeLabel: "2026-12-20 15:22")
        XCTAssertEqual(
            MarkdownExporter.mergeChronologicalMessages(stored: [spacedEngA], fresh: [spacedEngB], redaction: .disabled).map(\.text),
            [spacedEngA.text, spacedEngB.text]
        )

        XCTAssertTrue(TextSanitizer.splitsNumericBoundary(shorter: "报价1500", in: "报价1500w", isPrefix: true))
        XCTAssertTrue(TextSanitizer.splitsNumericBoundary(shorter: "报价1500", in: "报价1500usd", isPrefix: true))

        // 6c. Redacted placeholder alignment ([PHONE_1] vs [PHONE_2]) must NOT falsely trigger numeric conflict
        let redactedStored = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "请联系我的常用手机号 [PHONE_1]，明天下午确认方案细节！",
            timeLabel: "2026-12-20 15:22"
        )
        let redactedFresh = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "请联系我的常用手机号 [PHONE_2] 明天下午确认方案细节",
            timeLabel: "2026-12-20 15:22"
        )
        let mergedRedacted = MarkdownExporter.mergeChronologicalMessages(
            stored: [redactedStored],
            fresh: [redactedFresh],
            redaction: .allEnabled
        )
        XCTAssertEqual(mergedRedacted.count, 1, "Placeholder counter drift ([PHONE_1] vs [PHONE_2]) must still align cleanly")

        let redactedClipped = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "联系人电话 [PHONE_1] 基础费用1.5万",
            timeLabel: "2026-12-20 15:22"
        )
        let redactedFull = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "联系人电话 [PHONE_2] 基础费用1.5万\n补充附件费用0.5万",
            timeLabel: "2026-12-20 15:22"
        )
        let upgradedRedactedMulti = MarkdownExporter.mergeChronologicalMessages(
            stored: [redactedClipped],
            fresh: [redactedFull],
            redaction: .allEnabled
        )
        XCTAssertEqual(upgradedRedactedMulti.count, 1)
        XCTAssertTrue(upgradedRedactedMulti[0].text.contains("[PHONE_1]"))
        XCTAssertTrue(upgradedRedactedMulti[0].text.contains("补充附件费用0.5万"))

        // 7. TimelineStitcher must not collapse same-minute price edits across adjacent scroll frames
        //    (including slidingLineOverlap on clipped tall bubbles).
        let tallStitcher = TimelineStitcher()
        _ = tallStitcher.ingestFrame(title: "报价群", isGroup: true, bubbles: [
            CapturedBubble(
                side: .peer,
                senderLabel: "Alice",
                text: "方案说明第一部分详细背景\n本轮最终报价先按1.5万来算明天确认",
                timeLabel: "2026-12-20 15:22",
                isTopClipped: false,
                isBottomClipped: true
            ),
        ], preferredGapDirection: .down)
        _ = tallStitcher.ingestFrame(title: "报价群", isGroup: true, bubbles: [
            CapturedBubble(
                side: .peer,
                senderLabel: "Alice",
                text: "本轮最终报价先按15万来算明天确认\n后续交付排期第二部分说明",
                timeLabel: "2026-12-20 15:22",
                isTopClipped: true,
                isBottomClipped: false
            ),
        ], preferredGapDirection: .down)
        XCTAssertEqual(
            tallStitcher.buildDraft(source: .ambientOCR).messages.filter { !$0.isGapMarker }.count,
            2,
            "slidingLineOverlap must never merge lines with 1.5万 vs 15万"
        )
        let stitcher = TimelineStitcher()
        _ = stitcher.ingestFrame(title: "报价群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, senderLabel: "Alice", text: "我们先同步一下本轮方案的最终报价", timeLabel: "2026-12-20 15:22"),
            CapturedBubble(side: .peer, senderLabel: "Alice", text: longDecimalA.text, timeLabel: "2026-12-20 15:22"),
        ])
        _ = stitcher.ingestFrame(title: "报价群", isGroup: true, bubbles: [
            CapturedBubble(side: .peer, senderLabel: "Alice", text: longDecimalA.text, timeLabel: "2026-12-20 15:22"),
            CapturedBubble(side: .peer, senderLabel: "Alice", text: longDecimalB.text, timeLabel: "2026-12-20 15:22"),
        ])
        let stitchedTexts = stitcher.buildDraft(source: .ambientOCR).messages.map(\.text)
        XCTAssertEqual(stitchedTexts, [
            "我们先同步一下本轮方案的最终报价",
            longDecimalA.text,
            longDecimalB.text,
        ])

        // 8. CaptureBasket adjacent duplicate guard must not swallow "报价1.5万" -> "报价15万"
        let basket = CaptureBasket()
        basket.ingestPlainText("Alice 15:22\n报价1.5万", fallbackChatTitle: "报价群")
        basket.ingestPlainText("Alice 15:22\n报价15万", fallbackChatTitle: "报价群")
        XCTAssertEqual(basket.allMessages.map(\.text), ["报价1.5万", "报价15万"])

        // 9. Positive control: non-numeric OCR punctuation jitter, thousand-separator formatting,
        //    and genuine multi-line vertical clipped upgrades still merge cleanly.
        let punctA = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "你好，明天下午三点我们确认一下这个方案的细节！",
            timeLabel: "2026-12-20 15:22"
        )
        let punctB = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "你好明天下午三点我们确认一下这个方案的细节",
            timeLabel: "2026-12-20 15:22"
        )
        XCTAssertEqual(
            MarkdownExporter.mergeChronologicalMessages(stored: [punctA], fresh: [punctB], redaction: .disabled).count,
            1
        )

        let commaA = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "最终报价 1,500 元，明天发合同确认",
            timeLabel: "2026-12-20 15:22"
        )
        let commaB = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "最终报价 1500 元明天发合同确认",
            timeLabel: "2026-12-20 15:22"
        )
        XCTAssertEqual(
            MarkdownExporter.mergeChronologicalMessages(stored: [commaA], fresh: [commaB], redaction: .disabled).count,
            1
        )

        let clippedMultiLine = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "第一行：基础费用1.5万",
            timeLabel: "2026-12-20 15:22"
        )
        let fullMultiLine = ChatMessage(
            sender: "Alice",
            side: .peer,
            text: "第一行：基础费用1.5万\n第二行：附加模块0.5万",
            timeLabel: "2026-12-20 15:22"
        )
        let upgradedMulti = MarkdownExporter.mergeChronologicalMessages(
            stored: [clippedMultiLine],
            fresh: [fullMultiLine],
            redaction: .disabled
        )
        XCTAssertEqual(upgradedMulti.count, 1)
        XCTAssertEqual(upgradedMulti.first?.text, fullMultiLine.text)
    }

    // MARK: - Bug 3: Bounded scopes (.last30 / .last50 / .last100 / .today / .last7Days) NEVER link full history archive

    func testDeliveryFileLinkPolicyNeverLinksFullArchiveForBoundedScopes() throws {
        let boundedScopes: [CopyMessageScope] = [.last30, .last50, .last100, .today, .last7Days]
        for scope in boundedScopes {
            XCTAssertEqual(
                DeliveryFileLinkPolicy.resolveAction(
                    scope: scope,
                    hasSafeLocalArchive: true,
                    isUntitledOrExcluded: false,
                    requireFileRef: false
                ),
                .materializeScopedSnapshot,
                "Scope \(scope.rawValue) must NEVER link the cumulative full-history archive"
            )
            XCTAssertEqual(
                DeliveryFileLinkPolicy.resolveAction(
                    scope: scope,
                    hasSafeLocalArchive: true,
                    isUntitledOrExcluded: false,
                    requireFileRef: true
                ),
                .materializeScopedSnapshot,
                "Scope \(scope.rawValue) file-ref must materialize a scoped snapshot"
            )
            XCTAssertEqual(
                DeliveryFileLinkPolicy.resolveAction(
                    scope: scope,
                    hasSafeLocalArchive: true,
                    isUntitledOrExcluded: true,
                    requireFileRef: false
                ),
                .omitFileLink
            )
        }

        // Only `.all` with a safe local archive may link `chats/<slug>.md` directly
        XCTAssertEqual(
            DeliveryFileLinkPolicy.resolveAction(
                scope: .all,
                hasSafeLocalArchive: true,
                isUntitledOrExcluded: false,
                requireFileRef: false
            ),
            .linkFullArchive
        )
        XCTAssertEqual(
            DeliveryFileLinkPolicy.resolveAction(
                scope: .all,
                hasSafeLocalArchive: true,
                isUntitledOrExcluded: false,
                requireFileRef: true
            ),
            .linkFullArchive
        )
        XCTAssertEqual(
            DeliveryFileLinkPolicy.resolveAction(
                scope: .all,
                hasSafeLocalArchive: false,
                isUntitledOrExcluded: false,
                requireFileRef: true
            ),
            .materializeScopedSnapshot
        )

        // End-to-end check: a 60-message archive scoped to `.last30` delivers strictly 30 messages
        // and its scoped preview Markdown excludes messages 1...30.
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var all60: [ChatMessage] = []
        for i in 1...60 {
            let isSelf = (i % 2 == 0)
            let day = 1 + (i / 3)
            let minute = i % 60
            all60.append(
                ChatMessage(
                    sender: isSelf ? "我" : "Alice",
                    side: isSelf ? .selfUser : .peer,
                    text: String(format: "历史消息编号_%03d", i),
                    timeLabel: String(format: "2026-12-%02d 10:%02d", day, minute)
                )
            )
        }
        let exporter = MarkdownExporter()
        let fullRes = try exporter.export(
            draft: ChatSessionDraft(title: "长历史群", isGroup: true, source: .ambientOCR, messages: all60),
            to: dir,
            redaction: .disabled,
            mergeExisting: false
        )
        XCTAssertEqual(fullRes.summary.messageCount, 60)

        let last30 = MarkdownExporter.filterMessagesByScope(.last30, messages: all60)
        XCTAssertEqual(last30.count, 30)
        XCTAssertEqual(last30.first?.text, "历史消息编号_031")
        XCTAssertEqual(last30.last?.text, "历史消息编号_060")

        // Verify UnifiedWeChatRepository.loadMessages NEVER lets an upper-bound `limit` (e.g. 5000)
        // override `.last30` / `.last50` / `.last100` (and still respects `.all` + explicit `--last N`).
        var repoSettings = AppSettings()
        repoSettings.exportDirectoryPath = dir.path
        repoSettings.rawMemoryHubEnabled = false
        let repo = UnifiedWeChatRepository()
        let repoLast30WithLargeLimit = repo.loadMessages(
            for: fullRes.summary,
            settings: repoSettings,
            scope: .last30,
            limit: 5000
        )
        XCTAssertEqual(repoLast30WithLargeLimit.count, 30)
        XCTAssertEqual(repoLast30WithLargeLimit.first?.text, "历史消息编号_031")
        XCTAssertEqual(repoLast30WithLargeLimit.last?.text, "历史消息编号_060")

        let repoLast50NilLimit = repo.loadMessages(
            for: fullRes.summary,
            settings: repoSettings,
            scope: .last50,
            limit: nil
        )
        XCTAssertEqual(repoLast50NilLimit.count, 50)
        XCTAssertEqual(repoLast50NilLimit.first?.text, "历史消息编号_011")

        let repoAllWithExplicitLast = repo.loadMessages(
            for: fullRes.summary,
            settings: repoSettings,
            scope: .all,
            limit: 12
        )
        XCTAssertEqual(repoAllWithExplicitLast.count, 12)
        XCTAssertEqual(repoAllWithExplicitLast.first?.text, "历史消息编号_049")

        let (scopedMD, _) = exporter.renderPreviewMarkdown(
            draft: ChatSessionDraft(
                title: "长历史群",
                isGroup: true,
                source: .ambientOCR,
                messages: last30,
                sourceDetail: CopyMessageScope.last30.displayLabel
            ),
            redaction: .disabled
        )
        XCTAssertFalse(scopedMD.contains("历史消息编号_001"))
        XCTAssertFalse(scopedMD.contains("历史消息编号_030"))
        XCTAssertTrue(scopedMD.contains("历史消息编号_031"))
        XCTAssertTrue(scopedMD.contains("历史消息编号_060"))
    }

    // MARK: - Bug 4: Stale basket contents must NEVER hijack the global `⌥⇧C` copy shortcut

    func testHotKeyCopyShortcutAlwaysGrabsCurrentChatEvenWhenBasketHasItems() throws {
        XCTAssertEqual(
            HotKeyCopyRoutingPolicy.targetForInstantGrabShortcut(hasBasketItems: false),
            .grabCurrentChat
        )
        XCTAssertEqual(
            HotKeyCopyRoutingPolicy.targetForInstantGrabShortcut(hasBasketItems: true),
            .grabCurrentChat,
            "Passive ⌘C items in the basket must NEVER hijack ⌥⇧C"
        )

        // Verify the App entry points (`AppState.swift`, `WeChatForAgentApp.swift`, `MainPopoverView.swift`)
        // never route `⌥⇧C` back to the basket.
        let testsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appDir = testsDir.appendingPathComponent("Sources/WeChatForAgentApp", isDirectory: true)

        let appStateSrc = try String(contentsOf: appDir.appendingPathComponent("AppState.swift"), encoding: .utf8)
        XCTAssertTrue(
            appStateSrc.contains("func grabCurrentChatAndCopy(asFileRef: Bool = false, ignoreBasket: Bool = true)"),
            "grabCurrentChatAndCopy must default to ignoreBasket: true"
        )

        let appMainSrc = try String(contentsOf: appDir.appendingPathComponent("WeChatForAgentApp.swift"), encoding: .utf8)
        XCTAssertTrue(
            appMainSrc.contains("HotKeyCopyRoutingPolicy.targetForInstantGrabShortcut"),
            "Global ⌥⇧C shortcut must route through HotKeyCopyRoutingPolicy"
        )
        XCTAssertTrue(
            appMainSrc.contains("self.appState.grabCurrentChatAndCopy(ignoreBasket: true)"),
            "Global ⌥⇧C shortcut must explicitly ignore passive basket leftovers"
        )

        let popoverSrc = try String(contentsOf: appDir.appendingPathComponent("MainPopoverView.swift"), encoding: .utf8)
        XCTAssertTrue(
            popoverSrc.contains("HotKeyCopyRoutingPolicy.targetForInstantGrabShortcut"),
            "MainPopoverView ⌥⇧C button must route through HotKeyCopyRoutingPolicy"
        )
        XCTAssertTrue(
            popoverSrc.contains("state.grabCurrentChatAndCopy(ignoreBasket: true)"),
            "MainPopoverView ⌥⇧C button must explicitly ignore passive basket leftovers"
        )
        XCTAssertFalse(
            popoverSrc.contains("复制发送篮到剪贴板（⌥⇧C）"),
            "MainPopoverView ⌥⇧C tooltip must not claim ⌥⇧C copies the basket"
        )
    }
}
