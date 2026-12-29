import CoreGraphics
import Foundation
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore
import XCTest

final class WeChatMainWindowDockPolicyTests: XCTestCase {

    // MARK: - Helpers

    private func makeWin(
        id: CGWindowID,
        pid: pid_t = 1000,
        role: WeChatWindowOwnerRole = .mainApp,
        layer: Int = 0,
        alpha: Double = 1.0,
        frame: CGRect,
        title: String?,
        isOwnApp: Bool = false
    ) -> ObservedScreenWindow {
        ObservedScreenWindow(
            windowID: id,
            ownerPID: pid,
            ownerRole: role,
            layer: layer,
            alpha: alpha,
            frame: frame,
            rawTitle: title,
            isOwnApp: isOwnApp
        )
    }

    // MARK: - 1. WeChat Family Bundle Classification

    func testBundleClassificationIdentifiesMainAndHelperApps() {
        let mainPaths = ["/Applications/WeChat.app"]

        XCTAssertEqual(
            WeChatWindowMatchPolicy.classifyBundle(
                bundleIdentifier: "com.tencent.xinWeChat",
                bundlePath: "/Applications/WeChat.app",
                mainAppBundlePaths: mainPaths
            ),
            .mainApp
        )
        XCTAssertEqual(
            WeChatWindowMatchPolicy.classifyBundle(
                bundleIdentifier: "com.tencent.flue.WeChatAppEx",
                bundlePath: "/Applications/WeChat.app/Contents/MacOS/WeChatAppEx.app",
                mainAppBundlePaths: mainPaths
            ),
            .helperApp
        )
        XCTAssertEqual(
            WeChatWindowMatchPolicy.classifyBundle(
                bundleIdentifier: "com.tencent.xinWeChat.xplayer",
                bundlePath: "/Applications/WeChat.app/Contents/MacOS/XPlayer.app",
                mainAppBundlePaths: mainPaths
            ),
            .helperApp
        )
        // Future unknown helper nested inside WeChat.app bundle
        XCTAssertEqual(
            WeChatWindowMatchPolicy.classifyBundle(
                bundleIdentifier: "com.tencent.future.ChannelsRenderer",
                bundlePath: "/Applications/WeChat.app/Contents/MacOS/ChannelsRenderer.app",
                mainAppBundlePaths: mainPaths
            ),
            .helperApp
        )
        XCTAssertEqual(
            WeChatWindowMatchPolicy.classifyBundle(
                bundleIdentifier: "com.apple.Safari",
                bundlePath: "/Applications/Safari.app",
                mainAppBundlePaths: mainPaths
            ),
            .otherApp
        )
    }

    // MARK: - 2. Strict Main-Window Dock Policy (No Channels / Official Accounts / Fallthrough)

    func testDockMatchesCanonicalMainWindowInChineseAndEnglish() {
        let zhMain = makeWin(id: 1, frame: CGRect(x: 0, y: 30, width: 1200, height: 800), title: "微信")
        let resZH = WeChatWindowMatchPolicy.matchMainWindow(
            in: [zhMain],
            isWeChatFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertEqual(resZH?.window.windowID, 1)
        XCTAssertEqual(resZH?.zOrderIndex, 0)

        let enMain = makeWin(id: 2, frame: CGRect(x: 0, y: 30, width: 1200, height: 800), title: "WeChat")
        let resEN = WeChatWindowMatchPolicy.matchMainWindow(
            in: [enMain],
            isWeChatFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertEqual(resEN?.window.windowID, 2)

        // Never matches when WeChat is not frontmost
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [zhMain],
                isWeChatFrontmost: false,
                screenCaptureReadable: true
            )
        )
    }

    func testDockHidesWhenWeChatAppExChannelsWindowSitsAboveMainWindow() {
        // Exact WeChat 4.2.2 telemetry: WeChatAppEx (Accessory policy=1) sits at index 0 above Main Window.
        let channels = makeWin(
            id: 114404,
            pid: 62687,
            role: .helperApp,
            frame: CGRect(x: 0, y: 33, width: 1512, height: 949),
            title: ""
        )
        let main = makeWin(
            id: 30579,
            pid: 62615,
            role: .mainApp,
            frame: CGRect(x: 0, y: 30, width: 2560, height: 1410),
            title: "微信"
        )

        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [channels, main],
                isWeChatFrontmost: true,
                screenCaptureReadable: true
            ),
            "Dock MUST hide and NOT fall through to occluded main window behind WeChatAppEx Channels."
        )
        // Same guarantee even before Screen Recording permission is granted (titles nil)
        let channelsNoTitle = makeWin(
            id: 114404,
            pid: 62687,
            role: .helperApp,
            frame: CGRect(x: 0, y: 33, width: 1512, height: 949),
            title: nil
        )
        let mainNoTitle = makeWin(
            id: 30579,
            pid: 62615,
            role: .mainApp,
            frame: CGRect(x: 0, y: 30, width: 2560, height: 1410),
            title: nil
        )
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [channelsNoTitle, mainNoTitle],
                isWeChatFrontmost: true,
                screenCaptureReadable: false
            )
        )
    }

    func testDockHidesOnPairedWeChatAppExContainerWindowWithAndWithoutScreenRecording() {
        // Exact WeChat 4.2.2 telemetry: WeChat wrapper wid=33693 paired 1:1 with WeChatAppEx wid=33692 (700x640).
        let wrapper = makeWin(
            id: 33693,
            pid: 62615,
            role: .mainApp,
            frame: CGRect(x: 930, y: 415, width: 700, height: 640),
            title: ""
        )
        let appEx = makeWin(
            id: 33692,
            pid: 62687,
            role: .helperApp,
            frame: CGRect(x: 930, y: 415, width: 700, height: 640),
            title: ""
        )
        let main = makeWin(
            id: 30579,
            pid: 62615,
            role: .mainApp,
            frame: CGRect(x: 0, y: 30, width: 2560, height: 1410),
            title: "微信"
        )

        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [wrapper, appEx, main],
                isWeChatFrontmost: true,
                screenCaptureReadable: true
            )
        )

        // Even WITHOUT Screen Recording (all titles nil), frame-paired WeChat + WeChatAppEx container MUST be rejected.
        let wrapperNil = makeWin(id: 33693, pid: 62615, role: .mainApp, frame: wrapper.frame, title: nil)
        let appExNil = makeWin(id: 33692, pid: 62687, role: .helperApp, frame: appEx.frame, title: nil)
        let mainNil = makeWin(id: 30579, pid: 62615, role: .mainApp, frame: main.frame, title: nil)
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [wrapperNil, appExNil, mainNil],
                isWeChatFrontmost: true,
                screenCaptureReadable: false
            )
        )
    }

    func testDockHidesOnOfficialAccountArticlesChannelsMomentsPopoutsAndMiniPopups() {
        let main = makeWin(id: 100, frame: CGRect(x: 0, y: 30, width: 1400, height: 900), title: "微信")
        let nonMainTitles = [
            "视频号",
            "微信视频号",
            "公众号",
            "订阅号消息",
            "深度解析：为什么本地优先 Agent 需要不可变原始日志",
            "朋友圈",
            "小程序",
            "图片查看 - IMG_001.png",
            "设置",
            "张三", // detached single-chat popout window — dock stays strictly on Main Window
        ]
        for title in nonMainTitles {
            let subWindow = makeWin(id: 200, frame: CGRect(x: 120, y: 80, width: 820, height: 680), title: title)
            XCTAssertNil(
                WeChatWindowMatchPolicy.matchMainWindow(
                    in: [subWindow, main],
                    isWeChatFrontmost: true,
                    screenCaptureReadable: true
                ),
                "Dock must NOT appear on or penetrate through non-main window titled '\(title)'."
            )
        }

        // Small login / QR popup titled "微信" (280x380, observed live as wid=30564) must also be rejected.
        let miniPopup = makeWin(id: 30564, frame: CGRect(x: 1140, y: 515, width: 280, height: 380), title: "微信")
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [miniPopup, main],
                isWeChatFrontmost: true,
                screenCaptureReadable: true
            )
        )
    }

    func testDockShowsWhenUserClicksBackToMainWindowBesideOrInFrontOfChannels() {
        let main = makeWin(id: 10, pid: 62615, role: .mainApp, frame: CGRect(x: 0, y: 30, width: 900, height: 860), title: "微信")
        let sideChannels = makeWin(id: 11, pid: 62687, role: .helperApp, frame: CGRect(x: 920, y: 30, width: 600, height: 860), title: "")

        let resSide = WeChatWindowMatchPolicy.matchMainWindow(
            in: [main, sideChannels],
            isWeChatFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertEqual(resSide?.window.windowID, 10)

        // Maximized 14" MacBook screen: Main Window (1512x949, title="微信") brought IN FRONT OF maximized WeChatAppEx (1512x949).
        let maxMain = makeWin(id: 20, pid: 62615, role: .mainApp, frame: CGRect(x: 0, y: 33, width: 1512, height: 949), title: "微信")
        let maxChannels = makeWin(id: 21, pid: 62687, role: .helperApp, frame: CGRect(x: 0, y: 33, width: 1512, height: 949), title: "")
        let resMax = WeChatWindowMatchPolicy.matchMainWindow(
            in: [maxMain, maxChannels],
            isWeChatFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertEqual(resMax?.window.windowID, 20)

        // Even without Screen Recording, if Accessibility confirms focusedAXTitle == "微信" AND matching frame,
        // maximized Main Window still shows even with maximized background WeChatAppEx.
        let maxMainNil = makeWin(id: 20, pid: 62615, role: .mainApp, frame: maxMain.frame, title: nil)
        let maxChannelsNil = makeWin(id: 21, pid: 62687, role: .helperApp, frame: maxChannels.frame, title: nil)
        let resAX = WeChatWindowMatchPolicy.matchMainWindow(
            in: [maxMainNil, maxChannelsNil],
            isWeChatFrontmost: true,
            screenCaptureReadable: false,
            focusedAXTitle: "微信",
            focusedAXFrame: maxMain.frame
        )
        XCTAssertEqual(resAX?.window.windowID, 20)

        // Finding #1 regression: if AX focus stayed on the underlying Main Window (2560x1410) while a
        // 700x640 WeChat + WeChatAppEx wrapper popped in front, mismatched AX frame MUST NOT bypass helper pairing!
        let wrapperNil = makeWin(id: 33693, pid: 62615, role: .mainApp, frame: CGRect(x: 930, y: 415, width: 700, height: 640), title: nil)
        let appExNil = makeWin(id: 33692, pid: 62687, role: .helperApp, frame: CGRect(x: 930, y: 415, width: 700, height: 640), title: nil)
        let bgMainNil = makeWin(id: 30579, pid: 62615, role: .mainApp, frame: CGRect(x: 0, y: 30, width: 2560, height: 1410), title: nil)
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [wrapperNil, appExNil, bgMainNil],
                isWeChatFrontmost: true,
                screenCaptureReadable: false,
                focusedAXTitle: "微信",
                focusedAXFrame: bgMainNil.frame
            ),
            "Underlying Main Window's AX focus must never bleed onto a frontmost paired Channels/Official-Account wrapper."
        )
        // Even if AX couldn't supply focusedAXFrame (nil), an unverified AX title must NEVER bypass helper pairing.
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [wrapperNil, appExNil, bgMainNil],
                isWeChatFrontmost: true,
                screenCaptureReadable: false,
                focusedAXTitle: "微信",
                focusedAXFrame: nil
            )
        )

        // Conversely, if AX reports a non-main title ("公众号"), hide even without Screen Recording.
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [maxMainNil],
                isWeChatFrontmost: true,
                screenCaptureReadable: false,
                focusedAXTitle: "公众号",
                focusedAXFrame: maxMain.frame
            )
        )
    }

    func testDockRemainsVisibleBeforeScreenRecordingOrRestartWhenMainWindowHasNilTitle() {
        let mainNoTitle = makeWin(id: 50, frame: CGRect(x: 100, y: 80, width: 1100, height: 760), title: nil)
        let ghostLayer3 = makeWin(id: 51, layer: 3, alpha: 0.0, frame: CGRect(x: 100, y: 80, width: 550, height: 719), title: nil)

        // Even if screenCaptureReadable is true (e.g. live ScreenCaptureKit verified before restart)
        // while CoreGraphics still omits kCGWindowName (rawTitle == nil), Main Window still matches.
        let res = WeChatWindowMatchPolicy.matchMainWindow(
            in: [ghostLayer3, mainNoTitle],
            isWeChatFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertEqual(res?.window.windowID, 50)
    }

    // MARK: - 3. Z-Order Occlusion Guard & Coordinate Round-Trip

    func testZOrderOcclusionHidesPillOnlyWhenHigherNormalWindowCoversPill() {
        let overlappingOther = makeWin(
            id: 1,
            pid: 9999,
            role: .otherApp,
            frame: CGRect(x: 750, y: 40, width: 420, height: 300),
            title: "Floating Terminal"
        )
        let distantPiP = makeWin(
            id: 2,
            pid: 8888,
            role: .otherApp,
            frame: CGRect(x: 40, y: 650, width: 280, height: 180),
            title: "PiP"
        )
        let ownDockPanel = makeWin(
            id: 3,
            pid: 7777,
            role: .otherApp,
            frame: CGRect(x: 780, y: 45, width: 220, height: 36),
            title: "",
            isOwnApp: true
        )
        let main = makeWin(
            id: 4,
            pid: 62615,
            role: .mainApp,
            frame: CGRect(x: 100, y: 30, width: 1000, height: 760),
            title: "微信"
        )

        let pillCG = CGRect(x: 780, y: 45, width: 210, height: 36)

        // Overlapping third-party window at index 0 occludes the pill.
        let occludedRes = WeChatWindowMatchPolicy.matchMainWindow(
            in: [overlappingOther, ownDockPanel, main],
            isWeChatFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertNotNil(occludedRes)
        XCTAssertTrue(occludedRes!.isPillOccluded(pillCGRect: pillCG))

        // Distant bottom-left PiP + our own panel do NOT occlude the pill.
        let clearRes = WeChatWindowMatchPolicy.matchMainWindow(
            in: [distantPiP, ownDockPanel, main],
            isWeChatFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertNotNil(clearRes)
        XCTAssertFalse(clearRes!.isPillOccluded(pillCGRect: pillCG))

        // Coordinate conversion round-trip: CoreGraphics <-> AppKit (primary, above-primary, below-primary displays)
        let primaryHeight: CGFloat = 1080
        for rect in [
            pillCG,
            CGRect(x: 420, y: -820, width: 210, height: 36), // secondary display stacked ABOVE primary (cg.minY < 0)
            CGRect(x: 420, y: 1240, width: 210, height: 36), // secondary display stacked BELOW primary (cg.minY > primaryHeight)
        ] {
            let appKit = DockLayoutGeometry.appKitWindowRect(fromCoreGraphics: rect, primaryScreenHeight: primaryHeight)
            let backToCG = DockLayoutGeometry.coreGraphicsRect(fromAppKit: appKit, primaryScreenHeight: primaryHeight)
            XCTAssertEqual(backToCG, rect)
        }
    }

    func testZOrderOcclusionEdgeBoundariesAndHelperContainerGeometry() {
        let pillCG = CGRect(x: 780, y: 45, width: 210, height: 36)
        let main = makeWin(id: 10, pid: 62615, role: .mainApp, frame: CGRect(x: 100, y: 30, width: 1000, height: 760), title: "微信")

        // Non-occluding windows above main: tiny (<40x24), non-zero layer (3 / 101), transparent (alpha <= 0.05), 1pt grazing touch.
        let tinyTooltip = makeWin(id: 1, pid: 9000, role: .otherApp, frame: CGRect(x: 800, y: 50, width: 32, height: 20), title: "")
        let menuLayer = makeWin(id: 2, pid: 9000, role: .otherApp, layer: 101, frame: CGRect(x: 750, y: 30, width: 260, height: 200), title: "")
        let ghostLayer3 = makeWin(id: 3, pid: 9000, role: .otherApp, layer: 3, frame: CGRect(x: 750, y: 30, width: 260, height: 200), title: "")
        let invisibleWin = makeWin(id: 4, pid: 9000, role: .otherApp, alpha: 0.04, frame: CGRect(x: 750, y: 30, width: 260, height: 200), title: "")
        let grazingTouch = makeWin(id: 5, pid: 9000, role: .otherApp, frame: CGRect(x: 989, y: 45, width: 200, height: 100), title: "")
        let windowBelowMain = makeWin(id: 11, pid: 9000, role: .otherApp, frame: CGRect(x: 750, y: 30, width: 300, height: 200), title: "")

        let res = WeChatWindowMatchPolicy.matchMainWindow(
            in: [tinyTooltip, menuLayer, ghostLayer3, invisibleWin, grazingTouch, main, windowBelowMain],
            isWeChatFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertEqual(res?.window.windowID, 10)
        XCTAssertFalse(res!.isPillOccluded(pillCGRect: pillCG))

        // Secondary display above primary occlusion (negative Y in CoreGraphics)
        let upperMain = makeWin(id: 20, pid: 62615, role: .mainApp, frame: CGRect(x: 100, y: -900, width: 1000, height: 760), title: "微信")
        let upperOccluder = makeWin(id: 21, pid: 9000, role: .otherApp, frame: CGRect(x: 760, y: -890, width: 320, height: 200), title: "Browser")
        let upperPill = CGRect(x: 780, y: -885, width: 210, height: 36)
        let upperRes = WeChatWindowMatchPolicy.matchMainWindow(
            in: [upperOccluder, upperMain],
            isWeChatFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertTrue(upperRes?.isPillOccluded(pillCGRect: upperPill) == true)

        // Helper container geometry branches:
        // 1) Wrapper with 38pt native titlebar hosting WeChatAppEx WebView (>= 90% helper enclosed, >= 75% wrapper filled)
        XCTAssertTrue(
            WeChatWindowMatchPolicy.framesMatchHelperContainer(
                mainRect: CGRect(x: 100, y: 100, width: 900, height: 700),
                helperRect: CGRect(x: 100, y: 138, width: 900, height: 662)
            )
        )
        // 2) Edge tolerance boundary (within 16pt vs exceeding 16pt with low IoU)
        XCTAssertTrue(
            WeChatWindowMatchPolicy.framesMatchHelperContainer(
                mainRect: CGRect(x: 100, y: 100, width: 700, height: 640),
                helperRect: CGRect(x: 116, y: 116, width: 684, height: 624)
            )
        )
        // 3) Smaller centered WeChatAppEx (700x640) inside a much larger Main Window (1400x900) must NOT match as wrapper!
        XCTAssertFalse(
            WeChatWindowMatchPolicy.framesMatchHelperContainer(
                mainRect: CGRect(x: 0, y: 30, width: 1400, height: 900),
                helperRect: CGRect(x: 350, y: 160, width: 700, height: 640)
            )
        )
        // 4) Minimized main window absent + only empty-titled wrapper on screen with Screen Recording granted -> nil
        let loneEmptyWrapper = makeWin(id: 30, pid: 62615, role: .mainApp, frame: CGRect(x: 200, y: 120, width: 900, height: 700), title: "")
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchMainWindow(
                in: [loneEmptyWrapper],
                isWeChatFrontmost: true,
                screenCaptureReadable: true
            )
        )
        // 5) Helper owner-name fallback classification
        XCTAssertTrue(WeChatWindowMatchPolicy.isHelperOwnerName("WeChatAppEx"))
        XCTAssertTrue(WeChatWindowMatchPolicy.isHelperOwnerName("WeChat Helper"))
        XCTAssertTrue(WeChatWindowMatchPolicy.isHelperOwnerName("XPlayer"))
        XCTAssertFalse(WeChatWindowMatchPolicy.isHelperOwnerName("WeChat"))
    }

    // MARK: - 4. Chat-Window Capture Policy (`matchChatWindow`)

    func testChatWindowLookupRejectsFrontmostHelperAndPrefersMainOverBackgroundWrapper() {
        let wrapper = makeWin(
            id: 33693,
            pid: 62615,
            role: .mainApp,
            frame: CGRect(x: 930, y: 415, width: 700, height: 640),
            title: ""
        )
        let appEx = makeWin(
            id: 33692,
            pid: 62687,
            role: .helperApp,
            frame: CGRect(x: 930, y: 415, width: 700, height: 640),
            title: ""
        )
        let main = makeWin(
            id: 30579,
            pid: 62615,
            role: .mainApp,
            frame: CGRect(x: 0, y: 30, width: 2560, height: 1410),
            title: "微信"
        )

        // When frontmost is required and Channels/Official Account wrapper is on top -> nil (no fallthrough).
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchChatWindow(
                in: [wrapper, appEx, main],
                isWeChatFrontmost: true,
                requireFrontmost: true,
                screenCaptureReadable: true
            )
        )

        // When WeChat is in background (`⌥⇧C` from Codex, requireFrontmost: false) -> skips wrapper, picks real Main Window!
        let bgMatch = WeChatWindowMatchPolicy.matchChatWindow(
            in: [wrapper, appEx, main],
            isWeChatFrontmost: false,
            requireFrontmost: false,
            screenCaptureReadable: true
        )
        XCTAssertEqual(bgMatch?.windowID, 30579)

        // Detached single-chat popout (non-ignored, non-helper-paired) remains capturable via matchChatWindow.
        let popout = makeWin(id: 400, frame: CGRect(x: 200, y: 120, width: 620, height: 520), title: "公众号运营讨论")
        let popoutMatch = WeChatWindowMatchPolicy.matchChatWindow(
            in: [popout, main],
            isWeChatFrontmost: true,
            requireFrontmost: true,
            screenCaptureReadable: true
        )
        XCTAssertEqual(popoutMatch?.windowID, 400)

        // Expanded ignored titles block exact system/feed titles while keeping group names intact.
        XCTAssertTrue(CaptureBoundary.isIgnoredWindowTitle("公众号"))
        XCTAssertTrue(CaptureBoundary.isIgnoredWindowTitle("订阅号消息"))
        XCTAssertTrue(CaptureBoundary.isIgnoredWindowTitle("微信视频号"))
        XCTAssertTrue(CaptureBoundary.isIgnoredWindowTitle("看一看"))
        XCTAssertTrue(CaptureBoundary.isIgnoredWindowTitle("搜一搜"))
        XCTAssertFalse(CaptureBoundary.isIgnoredWindowTitle("公众号运营讨论"))
        XCTAssertFalse(CaptureBoundary.isIgnoredWindowTitle("视频号增长组"))

        // Finding #2 regression: dock-vs-grab parity when CoreGraphics omits titles pre-restart
        // while Accessibility confirms focused window title & frame.
        let maxMainNil = makeWin(id: 501, pid: 62615, role: .mainApp, frame: CGRect(x: 0, y: 33, width: 1512, height: 949), title: nil)
        let maxHelperNil = makeWin(id: 502, pid: 62687, role: .helperApp, frame: CGRect(x: 0, y: 33, width: 1512, height: 949), title: nil)
        let chatParity = WeChatWindowMatchPolicy.matchChatWindow(
            in: [maxMainNil, maxHelperNil],
            isWeChatFrontmost: true,
            requireFrontmost: true,
            screenCaptureReadable: false,
            focusedAXTitle: "微信",
            focusedAXFrame: maxMainNil.frame
        )
        XCTAssertEqual(chatParity?.windowID, 501)

        // Pre-restart with AX reporting "朋友圈" or "设置": both dock and matchChatWindow MUST reject it.
        let momentsNil = makeWin(id: 503, pid: 62615, role: .mainApp, frame: CGRect(x: 120, y: 80, width: 760, height: 680), title: nil)
        XCTAssertNil(
            WeChatWindowMatchPolicy.matchChatWindow(
                in: [momentsNil, maxMainNil],
                isWeChatFrontmost: true,
                requireFrontmost: true,
                screenCaptureReadable: false,
                focusedAXTitle: "朋友圈",
                focusedAXFrame: momentsNil.frame
            )
        )
    }

    // MARK: - 5. Archive Freshness Metadata in RepositoryStatus & CLI Read

    func testRepositoryStatusReportsLatestLocalArchiveUpdatedAtAndDecodesWithDefaultDecoder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wfa-freshness-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var settings = AppSettings()
        settings.exportDirectoryPath = dir.path
        settings.rawMemoryHubEnabled = false
        let repo = UnifiedWeChatRepository()

        let emptyStatus = repo.status(settings: settings)
        XCTAssertNil(emptyStatus.latestLocalArchiveUpdatedAt)

        let olderDate = Date(timeIntervalSince1970: 1_766_200_000) // ~2025-12-20
        let draft = ChatSessionDraft(
            title: "项目沟通",
            isGroup: false,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "方案确认", timeLabel: "2025-12-20 10:00"),
            ],
            exportedAt: olderDate
        )
        _ = try MarkdownExporter().export(draft: draft, to: dir)

        let populatedStatus = repo.status(settings: settings)
        XCTAssertNotNil(populatedStatus.latestLocalArchiveUpdatedAt)

        // Ensure JSON round-trip works with default JSONDecoder (no custom dateDecodingStrategy required).
        let encoded = try JSONEncoder().encode(populatedStatus)
        let decoded = try JSONDecoder().decode(RepositoryStatus.self, from: encoded)
        XCTAssertEqual(decoded.latestLocalArchiveUpdatedAt, populatedStatus.latestLocalArchiveUpdatedAt)
    }

    func testWeChatContextCLIReadEmptyDateRangeIncludesArchiveNoteAndWatermark() throws {
        let productsDir = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
        let cliURL = productsDir.appendingPathComponent("wechat-ctx")
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: cliURL.path),
            "Run `swift build --product wechat-ctx` before `swift test` to execute CLI archiveNote test."
        )

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wfa-cli-freshness-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let archiveDir = dir.appendingPathComponent("archive", isDirectory: true)
        let settingsFile = dir.appendingPathComponent("settings.json")

        let staleDate = Date().addingTimeInterval(-10 * 86_400)
        let draft = ChatSessionDraft(
            title: "历史对接群",
            isGroup: true,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: "Bob", side: .peer, text: "十天前的历史记录", timeLabel: "2020-01-05 09:00"),
            ],
            exportedAt: staleDate
        )
        _ = try MarkdownExporter().export(draft: draft, to: archiveDir)

        let proc = Process()
        proc.executableURL = cliURL
        proc.arguments = [
            "--settings", settingsFile.path,
            "--data-dir", archiveDir.path,
            "--no-hub",
            "read", "历史对接群", "--today", "--json",
        ]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: outData) as? [String: Any])
        XCTAssertEqual(json["count"] as? Int, 0)
        XCTAssertNotNil(json["lastArchivedAt"] as? String)
        let note = try XCTUnwrap(json["archiveNote"] as? String)
        XCTAssertTrue(note.contains("最新更新于"))
        XCTAssertTrue(note.contains("不代表未聊天"))

        func runCLI(_ extraArgs: [String]) throws -> String {
            let p = Process()
            p.executableURL = cliURL
            p.arguments = ["--settings", settingsFile.path, "--data-dir", archiveDir.path, "--no-hub"] + extraArgs
            let pipe = Pipe()
            p.standardOutput = pipe
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        }

        // Plain-text `status` includes `latest update:` timestamp
        let statusText = try runCLI(["status"])
        XCTAssertTrue(statusText.contains("latest update:"))

        // Plain-text `read --today` appends `archiveNote`
        let emptyReadText = try runCLI(["read", "历史对接群", "--today"])
        XCTAssertTrue(emptyReadText.contains("不代表未聊天"))

        // Non-empty `read --all --json` omits `archiveNote` while still exposing `lastArchivedAt`
        let fullReadJSONText = try runCLI(["read", "历史对接群", "--all", "--json"])
        let fullJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fullReadJSONText.utf8)) as? [String: Any])
        XCTAssertEqual(fullJSON["count"] as? Int, 1)
        XCTAssertNotNil(fullJSON["lastArchivedAt"] as? String)
        XCTAssertNil(fullJSON["archiveNote"])

        // Redacted empty read (`--today --redact --json`) leaks zero PII in `archiveNote`
        let piiDraft = ChatSessionDraft(
            title: "客户 13800138000",
            isGroup: false,
            source: .ambientOCR,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "联系 13900139000", timeLabel: "2020-01-05 09:00"),
            ],
            exportedAt: staleDate
        )
        _ = try MarkdownExporter().export(draft: piiDraft, to: archiveDir)
        let redactedRead = try runCLI(["read", "客户 13800138000", "--today", "--redact", "--json"])
        XCTAssertFalse(redactedRead.contains("13800138000"))
        XCTAssertFalse(redactedRead.contains("13900139000"))
    }
}
