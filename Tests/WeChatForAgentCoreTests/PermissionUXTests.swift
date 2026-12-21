import CoreGraphics
import Foundation
import XCTest
@testable import WeChatCaptureEngine

final class PermissionUXTests: XCTestCase {
    // MARK: - 1. Dock Orange Warning Triangle Policy

    func testWarningTriangleVisibilityAcrossAllFourStates() {
        let none = PermissionStatus(hasScreenRecording: false, hasAccessibility: false)
        let axOnly = PermissionStatus(hasScreenRecording: false, hasAccessibility: true)
        let screenOnly = PermissionStatus(hasScreenRecording: true, hasAccessibility: false)
        let both = PermissionStatus(hasScreenRecording: true, hasAccessibility: true)

        XCTAssertTrue(DockPermissionPolicy.shouldShowWarningTriangle(for: none))
        XCTAssertTrue(DockPermissionPolicy.shouldShowWarningTriangle(for: axOnly))
        // Once required Screen Recording is granted, missing optional Accessibility must NOT show the orange warning triangle.
        XCTAssertFalse(DockPermissionPolicy.shouldShowWarningTriangle(for: screenOnly))
        XCTAssertFalse(DockPermissionPolicy.shouldShowWarningTriangle(for: both))

        // Neutral chat-bubble icon appears whenever there is no warning triangle and no short chat title.
        XCTAssertFalse(DockPermissionPolicy.shouldShowIdleChatIcon(for: none, hasShortChatTitle: false))
        XCTAssertFalse(DockPermissionPolicy.shouldShowIdleChatIcon(for: axOnly, hasShortChatTitle: false))
        XCTAssertTrue(DockPermissionPolicy.shouldShowIdleChatIcon(for: screenOnly, hasShortChatTitle: false))
        XCTAssertFalse(DockPermissionPolicy.shouldShowIdleChatIcon(for: screenOnly, hasShortChatTitle: true))
        XCTAssertTrue(DockPermissionPolicy.shouldShowIdleChatIcon(for: both, hasShortChatTitle: false))
        XCTAssertFalse(DockPermissionPolicy.shouldShowIdleChatIcon(for: both, hasShortChatTitle: true))
    }

    func testWarningTooltipAcrossAllFourStates() {
        let none = DockPermissionPolicy.warningTooltip(for: PermissionStatus(hasScreenRecording: false, hasAccessibility: false))
        let axOnly = DockPermissionPolicy.warningTooltip(for: PermissionStatus(hasScreenRecording: false, hasAccessibility: true))
        let screenOnly = DockPermissionPolicy.warningTooltip(for: PermissionStatus(hasScreenRecording: true, hasAccessibility: false))
        let both = DockPermissionPolicy.warningTooltip(for: PermissionStatus(hasScreenRecording: true, hasAccessibility: true))

        XCTAssertTrue(none.contains("屏幕录制"))
        XCTAssertTrue(none.contains("权限引导"))
        XCTAssertTrue(axOnly.contains("辅助功能已开启"))
        XCTAssertTrue(axOnly.contains("权限引导"))
        XCTAssertTrue(screenOnly.contains("「屏幕录制」已开启"))
        XCTAssertTrue(screenOnly.contains("辅助功能"))
        XCTAssertTrue(both.contains("均已开启"))

        XCTAssertEqual(DockPermissionPolicy.defaultGuidePane(for: PermissionStatus(hasScreenRecording: false, hasAccessibility: false)), .screenCapture)
        XCTAssertEqual(DockPermissionPolicy.defaultGuidePane(for: PermissionStatus(hasScreenRecording: false, hasAccessibility: true)), .screenCapture)
        XCTAssertEqual(DockPermissionPolicy.defaultGuidePane(for: PermissionStatus(hasScreenRecording: true, hasAccessibility: false)), .accessibility)
        XCTAssertEqual(DockPermissionPolicy.defaultGuidePane(for: PermissionStatus(hasScreenRecording: true, hasAccessibility: true)), .accessibility)
    }

    // MARK: - 2. Warning Triangle Menu Builder (All 4 States)

    func testWarningMenuItemsAcrossAllFourStates() {
        let relaunchItem: PermissionMenuItem = .action(
            title: "已开启但仍提示？重启 App 生效",
            symbol: "arrow.clockwise",
            action: .relaunchApp
        )
        let revealItem: PermissionMenuItem = .action(
            title: "在访达中显示 App（升级覆盖后请先点「-」删旧再拖入）",
            symbol: "folder",
            action: .revealAppInFinder
        )
        let screenAction: PermissionMenuItem = .action(
            title: "开启「屏幕录制」权限（必选 · 抓当前屏）",
            symbol: "lock.shield",
            action: .openScreenRecordingSettings
        )
        let axAction: PermissionMenuItem = .action(
            title: "开启「辅助功能」权限（可选 · 自动上滚抓齐）",
            symbol: "arrow.up.and.down.text.horizontal",
            action: .openAccessibilitySettings
        )
        let screenGrantedInfo: PermissionMenuItem = .info(
            title: "✓ 屏幕录制（抓当前屏）已开启",
            symbol: nil
        )
        let axGrantedInfo: PermissionMenuItem = .info(
            title: "✓ 辅助功能（自动上滚）已开启",
            symbol: nil
        )

        XCTAssertEqual(
            DockPermissionPolicy.warningMenuItems(for: PermissionStatus(hasScreenRecording: false, hasAccessibility: false)),
            [screenAction, axAction, .separator, relaunchItem, revealItem]
        )
        XCTAssertEqual(
            DockPermissionPolicy.warningMenuItems(for: PermissionStatus(hasScreenRecording: false, hasAccessibility: true)),
            [screenAction, axGrantedInfo, .separator, relaunchItem, revealItem]
        )
        XCTAssertEqual(
            DockPermissionPolicy.warningMenuItems(for: PermissionStatus(hasScreenRecording: true, hasAccessibility: false)),
            [screenGrantedInfo, axAction, .separator, relaunchItem, revealItem]
        )
        XCTAssertEqual(
            DockPermissionPolicy.warningMenuItems(for: PermissionStatus(hasScreenRecording: true, hasAccessibility: true)),
            [screenGrantedInfo, axGrantedInfo, .separator, relaunchItem, revealItem]
        )
    }

    // MARK: - 3. Dock `···` ("更多") Menu Permission Items (All 4 States)

    func testMoreMenuPermissionItemsAcrossAllFourStates() {
        let guideAction: PermissionMenuItem = .action(
            title: "打开权限引导（拖入图标授权）…",
            symbol: "hand.draw",
            action: .openPermissionGuide
        )
        let screenAction: PermissionMenuItem = .action(
            title: "开启「屏幕录制」权限（必选 · 抓当前屏）",
            symbol: "lock.shield",
            action: .openScreenRecordingSettings
        )
        let axAction: PermissionMenuItem = .action(
            title: "开启「辅助功能」权限（自动上滚抓齐）",
            symbol: "arrow.up.and.down.text.horizontal",
            action: .openAccessibilitySettings
        )
        let relaunchItem: PermissionMenuItem = .action(
            title: "重启 App 生效",
            symbol: "arrow.clockwise",
            action: .relaunchApp
        )
        let revealItem: PermissionMenuItem = .action(
            title: "在访达中显示 App…",
            symbol: "folder",
            action: .revealAppInFinder
        )

        XCTAssertEqual(
            DockPermissionPolicy.moreMenuPermissionItems(for: PermissionStatus(hasScreenRecording: false, hasAccessibility: false)),
            [guideAction, screenAction, axAction, relaunchItem, revealItem]
        )
        XCTAssertEqual(
            DockPermissionPolicy.moreMenuPermissionItems(for: PermissionStatus(hasScreenRecording: false, hasAccessibility: true)),
            [guideAction, screenAction, relaunchItem, revealItem]
        )
        XCTAssertEqual(
            DockPermissionPolicy.moreMenuPermissionItems(for: PermissionStatus(hasScreenRecording: true, hasAccessibility: false)),
            [guideAction, axAction, relaunchItem, revealItem]
        )
        XCTAssertEqual(
            DockPermissionPolicy.moreMenuPermissionItems(for: PermissionStatus(hasScreenRecording: true, hasAccessibility: true)),
            []
        )
    }

    // MARK: - 4. System Settings Pane Switching Planner

    func testSystemSettingsNavigatorWhenNotRunningOpensTargetDirectly() {
        XCTAssertEqual(SystemSettingsNavigator.systemSettingsBundleID, "com.apple.systempreferences")

        let screenSteps = SystemSettingsNavigator.navigationSteps(for: .screenCapture, isSystemSettingsRunning: false)
        XCTAssertEqual(screenSteps, [
            SystemSettingsNavigationStep(
                url: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!,
                delayMilliseconds: 0
            ),
        ])

        let axSteps = SystemSettingsNavigator.navigationSteps(for: .accessibility, isSystemSettingsRunning: false)
        XCTAssertEqual(axSteps, [
            SystemSettingsNavigationStep(
                url: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!,
                delayMilliseconds: 0
            ),
        ])
    }

    func testSystemSettingsNavigatorWhenAlreadyRunningResetsToSecurityRootFirst() {
        let rootURL = URL(string: "x-apple.systempreferences:com.apple.preference.security")!

        let screenSteps = SystemSettingsNavigator.navigationSteps(for: .screenCapture, isSystemSettingsRunning: true)
        XCTAssertEqual(screenSteps, [
            SystemSettingsNavigationStep(url: rootURL, delayMilliseconds: 0),
            SystemSettingsNavigationStep(
                url: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!,
                delayMilliseconds: SystemSettingsNavigator.runningResetDelayMs
            ),
        ])

        let axSteps = SystemSettingsNavigator.navigationSteps(for: .accessibility, isSystemSettingsRunning: true)
        XCTAssertEqual(axSteps, [
            SystemSettingsNavigationStep(url: rootURL, delayMilliseconds: 0),
            SystemSettingsNavigationStep(
                url: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!,
                delayMilliseconds: SystemSettingsNavigator.runningResetDelayMs
            ),
        ])
        XCTAssertGreaterThanOrEqual(SystemSettingsNavigator.runningResetDelayMs, 200)
        XCTAssertLessThanOrEqual(SystemSettingsNavigator.runningResetDelayMs, 500)
    }

    // MARK: - 5. Safe Relaunch Argument Builder & Shell-Injection Resistance

    func testAppRelaunchPlanAcceptsValidAppBundlesAndRejectsNonAppURLs() {
        let standardURL = URL(fileURLWithPath: "/Applications/WeChat for Agent.app")
        let plan = AppRelaunchPlan.make(bundleURL: standardURL)
        XCTAssertNotNil(plan)
        XCTAssertEqual(plan?.executablePath, "/bin/sh")
        XCTAssertEqual(plan?.arguments, [
            "-c",
            AppRelaunchPlan.relaunchScript,
            AppRelaunchPlan.scriptArgv0,
            "/Applications/WeChat for Agent.app",
        ])

        let uppercasePlan = AppRelaunchPlan.make(bundleURL: URL(fileURLWithPath: "/Applications/TestApp.APP"))
        XCTAssertNotNil(uppercasePlan)

        let trailingSlashPlan = AppRelaunchPlan.make(bundleURL: URL(fileURLWithPath: "/Applications/WeChat for Agent.app/", isDirectory: true))
        XCTAssertEqual(trailingSlashPlan?.arguments.last, "/Applications/WeChat for Agent.app")

        // Non-`.app` binaries, non-file URLs, and dot-only names must fail closed (`nil`).
        XCTAssertNil(AppRelaunchPlan.make(bundleURL: URL(fileURLWithPath: "/usr/local/bin/WeChatForAgent")))
        XCTAssertNil(AppRelaunchPlan.make(bundleURL: URL(fileURLWithPath: "/Applications/WeChat for Agent.app/Contents/MacOS/WeChatForAgent")))
        XCTAssertNil(AppRelaunchPlan.make(bundleURL: URL(fileURLWithPath: "/tmp/notes.txt")))
        XCTAssertNil(AppRelaunchPlan.make(bundleURL: URL(fileURLWithPath: "/Applications/.app")))
        XCTAssertNil(AppRelaunchPlan.make(bundleURL: URL(fileURLWithPath: "/Applications/..app")))
        XCTAssertNil(AppRelaunchPlan.make(bundleURL: URL(string: "https://example.com/WeChat.app")!))
    }

    func testAppRelaunchPlanNeverInterpolatesShellMetacharacters() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-relaunch-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let marker = tmpDir.appendingPathComponent("pwned-marker").path
        let evilName = "WeChat's \"App\" $(touch \(marker)) `touch \(marker)`; $HOME | cat\n.app"
        let evilURL = tmpDir.appendingPathComponent(evilName, isDirectory: true)

        guard let plan = AppRelaunchPlan.make(bundleURL: evilURL) else {
            return XCTFail("Expected valid .app bundle plan for path with special characters")
        }

        // Script argument must remain the exact static constant with zero bundle path interpolation.
        XCTAssertEqual(plan.arguments.count, 4)
        XCTAssertEqual(plan.arguments[0], "-c")
        XCTAssertEqual(plan.arguments[1], AppRelaunchPlan.relaunchScript)
        XCTAssertFalse(plan.arguments[1].contains("touch"))
        XCTAssertFalse(plan.arguments[1].contains(marker))
        XCTAssertEqual(plan.arguments[2], AppRelaunchPlan.scriptArgv0)
        XCTAssertEqual(plan.arguments[3], evilURL.standardizedFileURL.path)

        // Verify live via `/bin/sh` that passing `plan.arguments[3]` as `$1` preserves every byte
        // verbatim and executes ZERO embedded shell metacharacters.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: plan.executablePath)
        proc.arguments = ["-c", "printf '%s' \"$1\"", plan.arguments[2], plan.arguments[3]]
        let pipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()

        XCTAssertEqual(proc.terminationStatus, 0)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8)
        XCTAssertEqual(output, plan.arguments[3])
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "Shell metacharacters in bundle path must never execute")
    }

    // MARK: - 6. PermissionGuideLayout Side-by-Side Docking Geometry

    func testPermissionGuideLayoutDocksRightOfSystemSettingsWhenSpacePermits() {
        let visible = CGRect(x: 0, y: 40, width: 1728, height: 1040)
        let settings = CGRect(x: 320, y: 220, width: 715, height: 660)
        let panelSize = CGSize(width: 340, height: 470)

        let placement = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: settings,
            panelSize: panelSize,
            visibleScreenFrame: visible
        )

        XCTAssertEqual(placement.arrowDirection, .left)
        XCTAssertEqual(placement.frame.minX, settings.maxX + PermissionGuideLayout.defaultGap)
        XCTAssertEqual(placement.frame.maxY, settings.maxY)
        XCTAssertEqual(placement.frame.size, panelSize)
        XCTAssertFalse(placement.frame.intersects(settings), "Side-by-side guide must not overlap System Settings")
        XCTAssertTrue(visible.contains(placement.frame))
    }

    func testPermissionGuideLayoutFlipsLeftWhenSystemSettingsIsNearRightEdge() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)
        // System Settings sits near the right edge (maxX = 1400 -> only 40pt right room, plenty of room on left).
        let settings = CGRect(x: 685, y: 180, width: 715, height: 640)
        let panelSize = CGSize(width: 340, height: 460)

        let placement = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: settings,
            panelSize: panelSize,
            visibleScreenFrame: visible
        )

        XCTAssertEqual(placement.arrowDirection, .right)
        XCTAssertEqual(placement.frame.maxX, settings.minX - PermissionGuideLayout.defaultGap)
        XCTAssertEqual(placement.frame.maxY, settings.maxY)
        XCTAssertFalse(placement.frame.intersects(settings), "Left-docked guide must not overlap System Settings")
        XCTAssertTrue(visible.contains(placement.frame))
    }

    func testPermissionGuideLayoutFallbackWhenSystemSettingsNotOpenAndOnTightDisplay() {
        let visible = CGRect(x: 0, y: 36, width: 1440, height: 840)
        let panelSize = CGSize(width: 340, height: 460)

        // When System Settings is not open yet, park gracefully on the right side inside visible screen bounds.
        let noSettings = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: nil,
            panelSize: panelSize,
            visibleScreenFrame: visible
        )
        XCTAssertEqual(noSettings.arrowDirection, .left)
        XCTAssertEqual(noSettings.frame.maxX, visible.maxX - PermissionGuideLayout.screenEdgePadding)
        XCTAssertTrue(visible.contains(noSettings.frame))

        // Very wide System Settings window where neither side has full 340+12+16pt room:
        // clamps inside visible screen without covering System Settings' center.
        let wideRightBiased = CGRect(x: 280, y: 100, width: 1130, height: 700) // left=280 > right=30
        let tightLeftFallback = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: wideRightBiased,
            panelSize: panelSize,
            visibleScreenFrame: visible
        )
        XCTAssertEqual(tightLeftFallback.arrowDirection, .right)
        XCTAssertEqual(tightLeftFallback.frame.minX, visible.minX + PermissionGuideLayout.screenEdgePadding)
        XCTAssertTrue(visible.contains(tightLeftFallback.frame))
        XCTAssertFalse(
            tightLeftFallback.frame.contains(CGPoint(x: wideRightBiased.midX, y: wideRightBiased.midY)),
            "Fallback placement must never cover the center of System Settings"
        )

        let wideCentered = CGRect(x: 120, y: 100, width: 1200, height: 700) // left=120 == right=120
        let tightRightFallback = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: wideCentered,
            panelSize: panelSize,
            visibleScreenFrame: visible
        )
        XCTAssertEqual(tightRightFallback.arrowDirection, .left)
        XCTAssertEqual(tightRightFallback.frame.maxX, visible.maxX - PermissionGuideLayout.screenEdgePadding)
        XCTAssertTrue(visible.contains(tightRightFallback.frame))
        XCTAssertFalse(
            tightRightFallback.frame.contains(CGPoint(x: wideCentered.midX, y: wideCentered.midY)),
            "Fallback placement must never cover the center of System Settings"
        )
    }

    func testPermissionGuideLayoutSupportsSecondaryMultiMonitorCoordinates() {
        let panelSize = CGSize(width: 340, height: 470)

        // Secondary display positioned to the LEFT of the primary display (negative X origin).
        let leftMonitor = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        let settingsOnLeftMonitor = CGRect(x: -1600, y: 240, width: 715, height: 640)
        let rightDockedOnLeftMon = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: settingsOnLeftMonitor,
            panelSize: panelSize,
            visibleScreenFrame: leftMonitor
        )
        XCTAssertEqual(rightDockedOnLeftMon.arrowDirection, .left)
        XCTAssertEqual(rightDockedOnLeftMon.frame.minX, settingsOnLeftMonitor.maxX + PermissionGuideLayout.defaultGap)
        XCTAssertTrue(leftMonitor.contains(rightDockedOnLeftMon.frame))

        // Near right edge of the left secondary monitor -> flips left onto the same monitor (never spills into x >= 0).
        let settingsNearRightOfLeftMon = CGRect(x: -760, y: 240, width: 715, height: 640)
        let leftDockedOnLeftMon = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: settingsNearRightOfLeftMon,
            panelSize: panelSize,
            visibleScreenFrame: leftMonitor
        )
        XCTAssertEqual(leftDockedOnLeftMon.arrowDirection, .right)
        XCTAssertEqual(leftDockedOnLeftMon.frame.maxX, settingsNearRightOfLeftMon.minX - PermissionGuideLayout.defaultGap)
        XCTAssertTrue(leftMonitor.contains(leftDockedOnLeftMon.frame))

        // Secondary display positioned to the RIGHT of the primary display (positive offset X & Y).
        let rightMonitor = CGRect(x: 1728, y: 80, width: 2560, height: 1360)
        let settingsOnRightMonitor = CGRect(x: 2400, y: 420, width: 720, height: 680)
        let dockedOnRightMon = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: settingsOnRightMonitor,
            panelSize: panelSize,
            visibleScreenFrame: rightMonitor
        )
        XCTAssertEqual(dockedOnRightMon.arrowDirection, .left)
        XCTAssertEqual(dockedOnRightMon.frame.minX, settingsOnRightMonitor.maxX + PermissionGuideLayout.defaultGap)
        XCTAssertEqual(dockedOnRightMon.frame.maxY, settingsOnRightMonitor.maxY)
        XCTAssertTrue(rightMonitor.contains(dockedOnRightMon.frame))
    }

    // MARK: - 7. DraggableAppBundleValidator

    func testDraggableAppBundleValidatorAcceptsExistingAppBundlesAndRejectsInvalidPaths() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("wfa-drag-bundle-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let validBundle = tmpDir.appendingPathComponent("WeChat for Agent.app", isDirectory: true)
        try fm.createDirectory(at: validBundle, withIntermediateDirectories: true)

        let uppercaseBundle = tmpDir.appendingPathComponent("HelperTool.APP", isDirectory: true)
        try fm.createDirectory(at: uppercaseBundle, withIntermediateDirectories: true)

        // Plain file masquerading with `.app` suffix (not a directory bundle) must be rejected.
        let fakeFileBundle = tmpDir.appendingPathComponent("FakeFile.app", isDirectory: false)
        try Data("not a bundle".utf8).write(to: fakeFileBundle)

        let plainBinary = tmpDir.appendingPathComponent("WeChatForAgent", isDirectory: false)
        try Data("bin".utf8).write(to: plainBinary)

        let missingBundle = tmpDir.appendingPathComponent("DoesNotExist.app", isDirectory: true)

        // Syntactic validation
        XCTAssertTrue(DraggableAppBundleValidator.isValidAppBundleURL(validBundle))
        XCTAssertTrue(DraggableAppBundleValidator.isValidAppBundleURL(uppercaseBundle))
        XCTAssertFalse(DraggableAppBundleValidator.isValidAppBundleURL(plainBinary))
        XCTAssertFalse(DraggableAppBundleValidator.isValidAppBundleURL(URL(string: "https://example.com/App.app")!))
        XCTAssertFalse(DraggableAppBundleValidator.isValidAppBundleURL(URL(fileURLWithPath: "/Applications/.app")))
        XCTAssertFalse(DraggableAppBundleValidator.isValidAppBundleURL(URL(fileURLWithPath: "/Applications/..app")))

        // Full filesystem-backed validation
        XCTAssertEqual(
            DraggableAppBundleValidator.validatedBundleURL(validBundle),
            validBundle.standardizedFileURL
        )
        XCTAssertEqual(
            DraggableAppBundleValidator.validatedBundleURL(uppercaseBundle),
            uppercaseBundle.standardizedFileURL
        )
        XCTAssertNil(DraggableAppBundleValidator.validatedBundleURL(missingBundle))
        XCTAssertNil(DraggableAppBundleValidator.validatedBundleURL(fakeFileBundle))
        XCTAssertNil(DraggableAppBundleValidator.validatedBundleURL(plainBinary))
        XCTAssertNil(DraggableAppBundleValidator.validatedBundleURL(URL(string: "https://example.com/App.app")!))
    }

    // MARK: - 8. ToastOverlayStyle & No-Current-Chat Warning Toast

    func testToastOverlayStyleAndNoCurrentChatWarningToast() {
        XCTAssertEqual(ToastOverlayStyle.success.symbolName, "checkmark.circle.fill")
        XCTAssertEqual(ToastOverlayStyle.warning.symbolName, "exclamationmark.triangle.fill")
        XCTAssertEqual(ToastOverlayStyle.error.symbolName, "exclamationmark.circle.fill")

        XCTAssertEqual(ToastOverlayStyle.from(isError: false), .success)
        XCTAssertEqual(ToastOverlayStyle.from(isError: true), .error)

        let missingScreen = DockPermissionPolicy.noCurrentChatToast(
            for: PermissionStatus(hasScreenRecording: false, hasAccessibility: false)
        )
        XCTAssertEqual(missingScreen.title, "未获取到当前会话记录")
        XCTAssertEqual(missingScreen.style, .warning, "Must show an orange warning icon, NEVER a green checkmark")
        XCTAssertEqual(missingScreen.style.symbolName, "exclamationmark.triangle.fill")
        XCTAssertTrue(missingScreen.subtitle.contains("权限引导"))

        let withScreen = DockPermissionPolicy.noCurrentChatToast(
            for: PermissionStatus(hasScreenRecording: true, hasAccessibility: false)
        )
        XCTAssertEqual(withScreen.title, "未获取到当前会话记录")
        XCTAssertEqual(withScreen.style, .warning, "Must show an orange warning icon, NEVER a green checkmark")
        XCTAssertTrue(withScreen.subtitle.contains("微信聊天窗口"))
    }

    // MARK: - 9. TCCResetPlan & Compact 264pt Panel Layout

    func testTCCResetPlanValidatesBundleIDAndMapsServices() {
        let screenPlan = TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "app.rawcontext.wechat-for-agent")
        XCTAssertEqual(screenPlan?.executablePath, "/usr/bin/tccutil")
        XCTAssertEqual(screenPlan?.serviceName, "ScreenCapture")
        XCTAssertEqual(screenPlan?.arguments, ["reset", "ScreenCapture", "app.rawcontext.wechat-for-agent"])

        let axPlan = TCCResetPlan.make(for: .accessibility, bundleIdentifier: "app.rawcontext.wechat-for-agent")
        XCTAssertEqual(axPlan?.executablePath, "/usr/bin/tccutil")
        XCTAssertEqual(axPlan?.serviceName, "Accessibility")
        XCTAssertEqual(axPlan?.arguments, ["reset", "Accessibility", "app.rawcontext.wechat-for-agent"])

        // Reject nil, empty, raw whitespace, malformed dot/hyphen segments, flag-like, and shell metacharacter strings.
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: nil))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: ""))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "   "))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: " app.rawcontext.wechat-for-agent "))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "All"))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "."))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: ".."))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: ".foo"))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "foo."))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "foo..bar"))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "foo.-bar"))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "foo.bar-"))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "-app.test"))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "app.test; rm -rf /"))
        XCTAssertNil(TCCResetPlan.make(for: .screenCapture, bundleIdentifier: "app.test$(id)"))
    }

    func testPermissionGuideLayoutSupportsCompact264ptPanel() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 840)
        let settings = CGRect(x: 260, y: 180, width: 715, height: 640)
        let compactSize = CGSize(width: 264, height: 250)

        let placement = PermissionGuideLayout.frame(
            systemSettingsAppKitFrame: settings,
            panelSize: compactSize,
            visibleScreenFrame: visible
        )
        XCTAssertEqual(placement.arrowDirection, .left)
        XCTAssertEqual(placement.frame.size, compactSize)
        XCTAssertEqual(placement.frame.minX, settings.maxX + PermissionGuideLayout.defaultGap)
        XCTAssertTrue(visible.contains(placement.frame))
    }
}
