import Foundation
import XCTest
@testable import WeChatForAgentCore

final class FeedbackDiagnosticsTests: XCTestCase {

    // MARK: - 1. Path Sanitization (Zero Username / CWD / APFS Leak)

    func testPathSanitizerScrubsHomeOtherUsersAPFSCaseVariantsTranslocationAndNonAbsolute() {
        XCTAssertEqual(
            DiagnosticPathSanitizer.sanitize(
                "/Users/alice/Downloads/WeChat for Agent.app",
                homeDirectory: "/Users/alice"
            ),
            "~/Downloads/WeChat for Agent.app"
        )
        // Defense-in-depth: scrubs another username under /Users/ even if homeDirectory differs.
        XCTAssertEqual(
            DiagnosticPathSanitizer.sanitize(
                "/Users/secret_bob/Applications/WeChat for Agent.app",
                homeDirectory: "/Users/alice"
            ),
            "~/Applications/WeChat for Agent.app"
        )
        // APFS case-insensitive & /System/Volumes/Data firmlink variants.
        XCTAssertEqual(
            DiagnosticPathSanitizer.sanitize(
                "/users/ALICE/Downloads/WeChat for Agent.app",
                homeDirectory: "/Users/alice"
            ),
            "~/Downloads/WeChat for Agent.app"
        )
        XCTAssertEqual(
            DiagnosticPathSanitizer.sanitize(
                "/System/Volumes/Data/Users/alice/Applications/WeChat for Agent.app",
                homeDirectory: "/Users/alice"
            ),
            "~/Applications/WeChat for Agent.app"
        )
        XCTAssertEqual(
            DiagnosticPathSanitizer.sanitize(
                "/System/Volumes/Data/Applications/WeChat for Agent.app",
                homeDirectory: "/Users/alice"
            ),
            "/Applications/WeChat for Agent.app"
        )
        XCTAssertEqual(
            DiagnosticPathSanitizer.sanitize(
                "/private/var/folders/jx/2fl_kv0d25/T/AppTranslocation/A1B2C3D4/d/WeChat for Agent.app",
                homeDirectory: "/Users/alice"
            ),
            "<AppTranslocation>/WeChat for Agent.app"
        )
        XCTAssertEqual(
            DiagnosticPathSanitizer.sanitize(
                "/Applications/WeChat for Agent.app",
                homeDirectory: "/Users/alice"
            ),
            "/Applications/WeChat for Agent.app"
        )
        // CRITICAL regression: non-absolute placeholder strings MUST NOT expand against CWD.
        XCTAssertEqual(
            DiagnosticPathSanitizer.sanitize(
                "(not installed in /Applications)",
                homeDirectory: "/Users/alice"
            ),
            ""
        )
        XCTAssertEqual(
            DiagnosticPathSanitizer.sanitize("relative/secret/path", homeDirectory: "/Users/alice"),
            ""
        )
    }

    // MARK: - 2. Install Location, Bundle Resolution & Codesign Classification

    func testInstallLocationClassification() {
        XCTAssertEqual(
            InstallLocationKind.classify(bundlePath: "/Applications/WeChat for Agent.app", homeDirectory: "/Users/alice"),
            .applications
        )
        XCTAssertEqual(
            InstallLocationKind.classify(
                bundlePath: "/System/Volumes/Data/Applications/WeChat for Agent.app",
                homeDirectory: "/Users/alice"
            ),
            .applications
        )
        XCTAssertEqual(
            InstallLocationKind.classify(bundlePath: "/Users/alice/Applications/WeChat for Agent.app", homeDirectory: "/Users/alice"),
            .userApplications
        )
        XCTAssertEqual(
            InstallLocationKind.classify(bundlePath: "/users/ALICE/applications/WeChat for Agent.app", homeDirectory: "/Users/alice"),
            .userApplications
        )
        XCTAssertEqual(
            InstallLocationKind.classify(bundlePath: "/Volumes/WeChat for Agent/WeChat for Agent.app", homeDirectory: "/Users/alice"),
            .diskImage
        )
        XCTAssertEqual(
            InstallLocationKind.classify(
                bundlePath: "/private/var/folders/xx/yy/T/AppTranslocation/1234/d/WeChat for Agent.app",
                homeDirectory: "/Users/alice"
            ),
            .appTranslocation
        )
        XCTAssertEqual(
            InstallLocationKind.classify(bundlePath: "/Users/alice/Downloads/WeChat for Agent.app", homeDirectory: "/Users/alice"),
            .other
        )
        XCTAssertEqual(
            InstallLocationKind.classify(bundlePath: "not-absolute", homeDirectory: "/Users/alice"),
            .other
        )
    }

    func testEnclosingAppBundleRequiresExactLayoutAndMatchingBundleID() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-enclosing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func makeApp(name: String, bundleID: String) throws -> (appURL: URL, exeURL: URL) {
            let appURL = dir.appendingPathComponent(name, isDirectory: true)
            let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
            try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": bundleID,
                "CFBundleShortVersionString": "0.6.5",
                "CFBundleVersion": "605",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: appURL.appendingPathComponent("Contents/Info.plist"))
            let exeURL = macOSDir.appendingPathComponent("wechat-ctx")
            try Data("#!/bin/sh\n".utf8).write(to: exeURL)
            return (appURL, exeURL)
        }

        let valid = try makeApp(name: "WeChat for Agent.app", bundleID: BundleEnvironmentInspector.defaultAppBundleIdentifier)
        let other = try makeApp(name: "Safari.app", bundleID: "com.apple.Safari")

        XCTAssertEqual(
            BundleEnvironmentInspector.enclosingAppBundlePath(forExecutablePath: valid.exeURL.path),
            valid.appURL.resolvingSymlinksInPath().standardizedFileURL.path
        )
        // Symlinked binary in another directory still resolves to the real bundle.
        let symlinkURL = dir.appendingPathComponent("wechat-ctx-link")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: valid.exeURL)
        XCTAssertEqual(
            BundleEnvironmentInspector.enclosingAppBundlePath(forExecutablePath: symlinkURL.path),
            valid.appURL.resolvingSymlinksInPath().standardizedFileURL.path
        )
        // Unrelated app bundle ID MUST be rejected.
        XCTAssertNil(BundleEnvironmentInspector.enclosingAppBundlePath(forExecutablePath: other.exeURL.path))
        // Relative paths and non-Contents/MacOS paths MUST be rejected.
        XCTAssertNil(BundleEnvironmentInspector.enclosingAppBundlePath(forExecutablePath: "wechat-ctx"))
        XCTAssertNil(BundleEnvironmentInspector.enclosingAppBundlePath(forExecutablePath: valid.appURL.appendingPathComponent("Contents/Info.plist").path))
    }

    func testCodesignOutputParserDoesNotLeakTeamIDAndClassifiesModes() {
        let devIDOutput = """
        Executable=/Applications/WeChat for Agent.app/Contents/MacOS/WeChatForAgent
        Identifier=app.rawcontext.wechat-for-agent
        Authority=Developer ID Application: Example Software Ltd (ABC123XYZ9)
        TeamIdentifier=ABC123XYZ9
        """
        XCTAssertEqual(AppSigningMode.parseCodesignOutput(devIDOutput), .developerID)

        let adHocOutput = """
        Executable=/Applications/WeChat for Agent.app/Contents/MacOS/WeChatForAgent
        Signature=adhoc
        TeamIdentifier=not set
        """
        XCTAssertEqual(AppSigningMode.parseCodesignOutput(adHocOutput), .adHoc)

        XCTAssertEqual(
            AppSigningMode.parseCodesignOutput("/tmp/Test.app: code object is not signed at all"),
            .unsigned
        )
        XCTAssertEqual(AppSigningMode.parseCodesignOutput(""), .unknown)
    }

    func testInspectCodesignModeHandlesMissingUnsignedAndTimeoutSafely() throws {
        XCTAssertEqual(
            BundleEnvironmentInspector.inspectCodesignMode(bundlePath: "/nonexistent/path/DoesNotExist.app"),
            .unknown
        )
        XCTAssertEqual(
            BundleEnvironmentInspector.inspectCodesignMode(bundlePath: "relative/path.app"),
            .unknown
        )

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-codesign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let unsignedFile = dir.appendingPathComponent("plain.txt")
        try Data("unsigned".utf8).write(to: unsignedFile)
        XCTAssertEqual(
            BundleEnvironmentInspector.inspectCodesignMode(bundlePath: unsignedFile.path),
            .unsigned
        )

        // Synthetic hanging codesign stub: must terminate promptly on timeout and return `.unknown`
        // even if partial output was written before SIGTERM.
        let slowStub = dir.appendingPathComponent("slow-codesign.sh")
        let script = """
        #!/bin/sh
        echo "Signature=adhoc" >&2
        sleep 10
        """
        try Data(script.utf8).write(to: slowStub)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowStub.path)

        let started = Date()
        let mode = BundleEnvironmentInspector.inspectCodesignMode(
            bundlePath: unsignedFile.path,
            codesignPath: slowStub.path,
            timeout: 0.25
        )
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(mode, .unknown)
        XCTAssertLessThan(elapsed, 3.0)
    }

    // MARK: - 3. Installed WeChat Info.plist Reader

    func testReadInstalledWeChatVersionFromSyntheticBundle() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-wechat-plist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let appDir = dir.appendingPathComponent("WeChat.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleShortVersionString": "4.2.2",
            "CFBundleVersion": "32128",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: appDir.appendingPathComponent("Info.plist"))

        let parsed = BundleEnvironmentInspector.readInstalledWeChatVersion(
            candidateAppPaths: [dir.appendingPathComponent("WeChat.app").path]
        )
        XCTAssertEqual(parsed, "4.2.2 (32128)")

        let missing = BundleEnvironmentInspector.readInstalledWeChatVersion(
            candidateAppPaths: [dir.appendingPathComponent("Missing.app").path]
        )
        XCTAssertNil(missing)
    }

    // MARK: - 4. Warnings, Markdown Block, URL Encoding/Truncation & Category Inference

    private func makeBaseSnapshot(
        installLocation: InstallLocationKind = .applications,
        runningBundlePath: String = "/Applications/WeChat for Agent.app",
        duplicateAppBundlePaths: [String] = [],
        signingMode: AppSigningMode = .developerID,
        hasScreenRecordingPermission: Bool? = true,
        shareExtensionState: String = "enabled",
        codexSkillStatus: String = "installed",
        claudeSkillStatus: String = "not_detected",
        cliInstalled: Bool = true,
        hotKeyConflicts: [String] = [],
        lastErrorCode: DiagnosticErrorCode? = nil,
        warnings: [String]? = nil,
        homeDirectory: String = "/Users/alice"
    ) -> DiagnosticFeedbackSnapshot {
        DiagnosticFeedbackSnapshot(
            appVersion: "0.6.5",
            appBuild: "605",
            macOSVersion: "Version 15.4 (Build 24E248)",
            architecture: "arm64",
            wechatVersion: "4.2.2 (32128)",
            installLocation: installLocation,
            runningBundlePath: runningBundlePath,
            duplicateAppBundlePaths: duplicateAppBundlePaths,
            signingMode: signingMode,
            hasScreenRecordingPermission: hasScreenRecordingPermission,
            preflightScreenRecordingGranted: hasScreenRecordingPermission,
            liveScreenCaptureVerified: hasScreenRecordingPermission,
            hasAccessibilityPermission: true,
            shareExtensionState: shareExtensionState,
            codexSkillStatus: codexSkillStatus,
            claudeSkillStatus: claudeSkillStatus,
            cliInstalled: cliInstalled,
            localArchiveChatCount: 12,
            localArchiveMessageCount: 480,
            latestLocalArchiveUpdatedAt: "2026-12-29T16:30:00Z",
            rawMemoryHubEnabled: false,
            rawMemoryHubAvailable: false,
            externalSourceDirCount: 0,
            companionDockEnabled: true,
            hotKeyConflicts: hotKeyConflicts,
            lastErrorCode: lastErrorCode,
            warnings: warnings,
            homeDirectory: homeDirectory
        )
    }

    func testHealthySnapshotHasNoWarningsAndCleanMarkdown() throws {
        let snapshot = makeBaseSnapshot()
        XCTAssertTrue(snapshot.warnings.isEmpty)
        XCTAssertNil(DiagnosticFeedbackFormatter.inferCategory(from: snapshot))

        let md = DiagnosticFeedbackFormatter.renderMarkdownBlock(snapshot)
        XCTAssertTrue(md.contains("0.6.5 (605)"))
        XCTAssertTrue(md.contains("Developer ID"))
        XCTAssertTrue(md.contains("ScreenRecording=`granted`"))
        XCTAssertTrue(md.contains("Share Extension: `enabled`"))
        XCTAssertFalse(md.contains("alice"))

        let url = try XCTUnwrap(DiagnosticFeedbackFormatter.buildGitHubIssueURL(snapshot: snapshot))
        let comps = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(comps.host, "github.com")
        XCTAssertEqual(comps.path, "/BENZEMA216/wechat-for-agent/issues/new")
        let queryMap = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(queryMap["template"], "bug_report.yml")
        XCTAssertTrue((queryMap["diagnostics"] ?? "").contains("0.6.5 (605)"))
        XCTAssertNil(queryMap["category"])
    }

    func testInferCategoryMatrixCoversAllBranches() {
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(installLocation: .diskImage)),
            .install
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(installLocation: .appTranslocation)),
            .install
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(lastErrorCode: .screenRecordingDenied)),
            .permissions
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(lastErrorCode: .shareExtensionNotRegistered)),
            .shareExtension
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(lastErrorCode: .cliInstallFailed)),
            .skillOrCLI
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(lastErrorCode: .noWeChatWindow)),
            .dock
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(lastErrorCode: .sessionUnavailable)),
            .dock
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(lastErrorCode: .noReadableMessages)),
            .dock
        )
        // Non-error state fallbacks
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(hasScreenRecordingPermission: false)),
            .permissions
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(shareExtensionState: "disabled")),
            .shareExtension
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(cliInstalled: false)),
            .skillOrCLI
        )
        XCTAssertEqual(
            DiagnosticFeedbackFormatter.inferCategory(from: makeBaseSnapshot(codexSkillStatus: "needs_update")),
            .skillOrCLI
        )
    }

    func testBuildGitHubIssueURLEncodesPlusAndCapsCJKByteLength() throws {
        let heavyCJKWarnings = (0..<40).map { idx in
            "中文告警条目\(idx)+测试加号编码：检测到重复安装包或权限异常需要清理并重授"
        }
        let snapshot = makeBaseSnapshot(
            runningBundlePath: "/Applications/WeChat+Agent.app",
            warnings: heavyCJKWarnings
        )

        let url = try XCTUnwrap(
            DiagnosticFeedbackFormatter.buildGitHubIssueURL(
                snapshot: snapshot,
                category: .permissions
            )
        )
        XCTAssertLessThanOrEqual(
            url.absoluteString.utf8.count,
            DiagnosticFeedbackFormatter.maxPrefillEncodedURLBytes,
            "Encoded GitHub Issue URL must stay under Fastly/GitHub 8KB limit even with CJK expansion"
        )
        // Raw `+` inside query string must be encoded as `%2B` so GitHub does not turn it into space.
        let rawQuery = try XCTUnwrap(url.query)
        XCTAssertFalse(rawQuery.contains("+"), "Query string should encode '+' as '%2B'")
        XCTAssertTrue(rawQuery.contains("%2B"))
    }

    func testUnhealthySnapshotSanitizesDuplicatesInfersCategoryAndPrefillsQuery() throws {
        let snapshot = DiagnosticFeedbackSnapshot(
            appVersion: "0.6.5",
            appBuild: "605",
            macOSVersion: "Version 15.4",
            architecture: "arm64",
            wechatVersion: "4.2.2",
            installLocation: .applications,
            runningBundlePath: "/Applications/WeChat for Agent.app",
            duplicateAppBundlePaths: ["/Users/alice_private/Downloads/WeChat for Agent.app"],
            signingMode: .adHoc,
            hasScreenRecordingPermission: false,
            preflightScreenRecordingGranted: false,
            liveScreenCaptureVerified: false,
            hasAccessibilityPermission: false,
            shareExtensionState: "disabled",
            codexSkillStatus: "needs_update",
            claudeSkillStatus: "not_installed",
            cliInstalled: false,
            localArchiveChatCount: 0,
            localArchiveMessageCount: 0,
            latestLocalArchiveUpdatedAt: nil,
            rawMemoryHubEnabled: true,
            rawMemoryHubAvailable: false,
            externalSourceDirCount: 2,
            companionDockEnabled: true,
            hotKeyConflicts: ["⌥⇧C"],
            lastErrorCode: .screenRecordingDenied,
            homeDirectory: "/Users/alice_private"
        )

        XCTAssertEqual(snapshot.duplicateAppBundlePaths, ["~/Downloads/WeChat for Agent.app"])
        XCTAssertEqual(DiagnosticFeedbackFormatter.inferCategory(from: snapshot), .permissions)
        XCTAssertGreaterThanOrEqual(snapshot.warnings.count, 6)

        let md = DiagnosticFeedbackFormatter.renderMarkdownBlock(snapshot)
        XCTAssertFalse(md.contains("alice_private"), "Username must never appear in diagnostic output")
        XCTAssertTrue(md.contains("~/Downloads/WeChat for Agent.app"))
        XCTAssertTrue(md.contains("Last Error Code: `screen_recording_denied`"))
        XCTAssertTrue(md.contains("HotKey Conflicts: `⌥⇧C`"))
        XCTAssertTrue(md.contains("ExternalDirs=`2`"))

        let url = try XCTUnwrap(DiagnosticFeedbackFormatter.buildGitHubIssueURL(snapshot: snapshot))
        XCTAssertFalse(url.absoluteString.contains("alice_private"))
        let comps = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let queryMap = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(queryMap["category"], FeedbackCategory.permissions.issueFormOptionLabel)
    }

    func testIssueTemplateOptionsStayInSyncWithFeedbackCategory() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let templateURL = repoRoot.appendingPathComponent(".github/ISSUE_TEMPLATE/bug_report.yml")
        XCTAssertTrue(FileManager.default.fileExists(atPath: templateURL.path), "Missing .github/ISSUE_TEMPLATE/bug_report.yml")
        let yaml = try String(contentsOf: templateURL, encoding: .utf8)
        XCTAssertTrue(yaml.contains("id: category"))
        XCTAssertTrue(yaml.contains("id: diagnostics"))
        for category in FeedbackCategory.allCases {
            XCTAssertTrue(
                yaml.contains(category.issueFormOptionLabel),
                "bug_report.yml must contain option '\(category.issueFormOptionLabel)' for \(category)"
            )
        }
    }

    // MARK: - 5. App <-> CLI Skill Status Parity

    func testEffectiveCLIBinaryPathMatchesInstalledSkillStatus() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-skill-parity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fakeBin = dir.appendingPathComponent("wechat-ctx")
        try Data("#!/bin/sh\n".utf8).write(to: fakeBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)

        let exportDir = dir.appendingPathComponent("WeChat", isDirectory: true)
        let installer = AgentSkillInstaller(homeDirectory: dir)
        try installer.installCLISymlink(from: fakeBin)
        let cliPath = installer.effectiveCLIBinaryPath()
        XCTAssertEqual(cliPath, installer.cliInstallPath().path)

        try installer.install(for: .codex, exportDirectory: exportDir, cliBinaryPath: cliPath)
        try installer.install(for: .claudeCode, exportDirectory: exportDir, cliBinaryPath: cliPath)

        XCTAssertEqual(
            installer.status(for: .codex, exportDirectory: exportDir, cliBinaryPath: installer.effectiveCLIBinaryPath()),
            .installed
        )
        XCTAssertEqual(
            installer.status(for: .claudeCode, exportDirectory: exportDir, cliBinaryPath: installer.effectiveCLIBinaryPath()),
            .installed
        )
    }

    // MARK: - 6. E2E `wechat-ctx doctor` CLI Test (Including $PATH & Unrelated .app CWD Isolation)

    func testWeChatCtxDoctorSubcommandIsolatesCWDAndScrubsUsername() throws {
        let productsDir = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
        let cliURL = productsDir.appendingPathComponent("wechat-ctx")
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: cliURL.path),
            "Run `swift build --product wechat-ctx` before `swift test` to execute E2E CLI doctor test."
        )

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wfa-cli-doctor-secretcwd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create a synthetic unrelated `.app/Contents` directory as CWD and invoke `wechat-ctx`
        // via `$PATH` (`argv[0] == "wechat-ctx"`) to prove CWD can neither hijack appVersion nor leak!
        let decoyContents = dir.appendingPathComponent("DecoyBrowser.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: decoyContents, withIntermediateDirectories: true)
        let decoyPlist: [String: Any] = [
            "CFBundleIdentifier": "com.example.decoy",
            "CFBundleShortVersionString": "99.9.9",
            "CFBundleVersion": "99999",
        ]
        let decoyData = try PropertyListSerialization.data(fromPropertyList: decoyPlist, format: .xml, options: 0)
        try decoyData.write(to: decoyContents.appendingPathComponent("Info.plist"))

        let settingsFile = dir.appendingPathComponent("settings.json")
        let archiveDir = dir.appendingPathComponent("archive", isDirectory: true)

        func runDoctorViaPATH(_ extraArgs: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.currentDirectoryURL = decoyContents
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "\(productsDir.path):\(env["PATH"] ?? "/usr/bin:/bin")"
            proc.environment = env
            proc.arguments = ["wechat-ctx", "--settings", settingsFile.path, "--data-dir", archiveDir.path, "--no-hub", "doctor"] + extraArgs
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            return (
                proc.terminationStatus,
                String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "",
                String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            )
        }

        let homeUser = FileManager.default.homeDirectoryForCurrentUser.lastPathComponent

        let jsonRes = try runDoctorViaPATH(["--json"])
        XCTAssertEqual(jsonRes.status, 0, jsonRes.stderr)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(DiagnosticFeedbackSnapshot.self, from: Data(jsonRes.stdout.utf8))
        XCTAssertNotEqual(decoded.appVersion, "99.9.9", "Doctor must never hijack an unrelated .app in CWD")
        XCTAssertFalse(jsonRes.stdout.contains("DecoyBrowser"), "Doctor JSON must never leak CWD")
        XCTAssertFalse(jsonRes.stdout.contains("secretcwd"), "Doctor JSON must never leak CWD folder name")
        if !homeUser.isEmpty {
            XCTAssertFalse(jsonRes.stdout.contains("/Users/\(homeUser)"), "Doctor JSON must never expose /Users/<username>")
        }

        let mdRes = try runDoctorViaPATH(["--markdown"])
        XCTAssertEqual(mdRes.status, 0, mdRes.stderr)
        XCTAssertTrue(mdRes.stdout.contains("WeChat for Agent 脱敏诊断"))
        XCTAssertTrue(mdRes.stdout.contains("- App:"))
        XCTAssertFalse(mdRes.stdout.contains("DecoyBrowser"))
        XCTAssertFalse(mdRes.stdout.contains("secretcwd"))
        if !homeUser.isEmpty {
            XCTAssertFalse(mdRes.stdout.contains("/Users/\(homeUser)"))
        }

        let plainRes = try runDoctorViaPATH([])
        XCTAssertEqual(plainRes.status, 0, plainRes.stderr)
        XCTAssertTrue(plainRes.stdout.contains("WeChat for Agent Doctor"))
        XCTAssertTrue(plainRes.stdout.contains("bug_report.yml"))
        XCTAssertFalse(plainRes.stdout.contains("DecoyBrowser"))
        XCTAssertFalse(plainRes.stdout.contains("secretcwd"))
        if !homeUser.isEmpty {
            XCTAssertFalse(plainRes.stdout.contains("/Users/\(homeUser)"))
        }
    }
}
