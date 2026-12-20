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
        XCTAssertTrue(axOnly.contains("辅助功能已开启"))
        XCTAssertTrue(screenOnly.contains("「屏幕录制」已开启"))
        XCTAssertTrue(screenOnly.contains("辅助功能"))
        XCTAssertTrue(both.contains("均已开启"))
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
            [screenAction, axAction, relaunchItem, revealItem]
        )
        XCTAssertEqual(
            DockPermissionPolicy.moreMenuPermissionItems(for: PermissionStatus(hasScreenRecording: false, hasAccessibility: true)),
            [screenAction, relaunchItem, revealItem]
        )
        XCTAssertEqual(
            DockPermissionPolicy.moreMenuPermissionItems(for: PermissionStatus(hasScreenRecording: true, hasAccessibility: false)),
            [axAction, relaunchItem, revealItem]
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
}
