import Darwin
import Foundation
import WeChatForAgentCore

private struct CLIOverrides {
    var settingsPath: String? = nil
    var dataDir: String? = nil
    var hubDB: String? = nil
    var noHub: Bool = false
    var includeLocalOnly: Bool = false
    var externalDirs: [String] = []
    var jsonOutput: Bool = false
}

private struct ChatsJSONOutput: Codable {
    struct Item: Codable {
        var title: String
        var origin: String
        var source: String
        var isGroup: Bool
        var messageCount: Int
        var redacted: Bool
        var exportedAt: Date
        var dateRange: String?
        var latestPreview: String?
        var relativePath: String
        var filePath: String?
    }

    var count: Int
    var chats: [Item]
}

private struct ReadJSONOutput: Codable {
    var title: String
    var origin: String
    var filePath: String?
    var count: Int
    var lastArchivedAt: Date
    var archiveNote: String?
    var redacted: Bool
    var redactionStats: RedactionStats
    var messages: [ChatMessage]
}

private struct SearchJSONOutput: Codable {
    var query: String
    var count: Int
    var redacted: Bool
    var hits: [ChatSearchHit]
}

private enum CLIError: Error, LocalizedError {
    case usage(String)
    case notFound(String)
    case runtime(String)

    var errorDescription: String? {
        switch self {
        case .usage(let msg): return msg
        case .notFound(let msg): return msg
        case .runtime(let msg): return msg
        }
    }

    var exitCode: Int32 {
        switch self {
        case .usage: return 2
        case .notFound: return 1
        case .runtime: return 1
        }
    }
}

private enum WeChatContextCLI {
    static let version = "0.6.5"

    static func run(arguments: [String]) -> Int32 {
        let args = Array(arguments.dropFirst())
        if args.isEmpty || args.first == "-h" || args.first == "--help" || args.first == "help" {
            printUsage()
            return 0
        }
        if args.first == "-v" || args.first == "--version" {
            print("wechat-ctx \(version)")
            return 0
        }

        do {
            let (command, commandArgs, overrides) = try extractSubcommandAndGlobals(args)
            if command == "help" || command.isEmpty {
                printUsage()
                return 0
            }

            let settings = buildEffectiveSettings(overrides: overrides)
            let repo = UnifiedWeChatRepository()

            switch command {
            case "status":
                try runStatus(args: commandArgs, overrides: overrides, settings: settings, repo: repo)
            case "doctor":
                try runDoctor(args: commandArgs, overrides: overrides, settings: settings, repo: repo)
            case "chats":
                try runChats(args: commandArgs, overrides: overrides, settings: settings, repo: repo)
            case "read":
                try runRead(args: commandArgs, overrides: overrides, settings: settings, repo: repo)
            case "search":
                try runSearch(args: commandArgs, overrides: overrides, settings: settings, repo: repo)
            default:
                throw CLIError.usage("Unknown command: \(command). Run `wechat-ctx --help` for usage.")
            }
            return 0
        } catch let err as CLIError {
            writeStderr("Error: \(err.localizedDescription)\n")
            return err.exitCode
        } catch {
            writeStderr("Error: \(error.localizedDescription)\n")
            return 1
        }
    }

    // MARK: - Argument Parsing

    private static func splitFlag(_ arg: String) -> (name: String, inlineValue: String?) {
        guard arg.hasPrefix("--"), let eqIdx = arg.firstIndex(of: "=") else {
            return (arg, nil)
        }
        let name = String(arg[..<eqIdx])
        let value = String(arg[arg.index(after: eqIdx)...])
        return (name, value)
    }

    private static func extractSubcommandAndGlobals(_ args: [String]) throws -> (String, [String], CLIOverrides) {
        var overrides = CLIOverrides()
        var command: String? = nil
        var remaining: [String] = []
        var endOfOptions = false
        var i = 0

        func requireValue(flag: String, inlineValue: String?) throws -> String {
            if let inlineValue {
                return inlineValue
            }
            guard i + 1 < args.count else {
                throw CLIError.usage("Missing value for \(flag).")
            }
            i += 1
            return args[i]
        }

        while i < args.count {
            let arg = args[i]
            if endOfOptions {
                if command == nil {
                    command = arg
                } else {
                    remaining.append(arg)
                }
                i += 1
                continue
            }

            if arg == "--" {
                endOfOptions = true
                remaining.append(arg)
                i += 1
                continue
            }

            if arg == "-h" || arg == "--help" {
                return ("help", [], overrides)
            }

            let (flag, inlineValue) = splitFlag(arg)
            switch flag {
            case "--data-dir":
                overrides.dataDir = try requireValue(flag: flag, inlineValue: inlineValue)
            case "--hub-db":
                overrides.hubDB = try requireValue(flag: flag, inlineValue: inlineValue)
            case "--no-hub":
                overrides.noHub = true
            case "--include-local-only":
                overrides.includeLocalOnly = true
            case "--external-dir":
                overrides.externalDirs.append(try requireValue(flag: flag, inlineValue: inlineValue))
            case "--settings":
                overrides.settingsPath = try requireValue(flag: flag, inlineValue: inlineValue)
            case "--json":
                overrides.jsonOutput = true
            default:
                if command == nil && !arg.hasPrefix("-") {
                    command = arg
                } else {
                    remaining.append(arg)
                }
            }
            i += 1
        }

        return (command ?? "", remaining, overrides)
    }

    private static func buildEffectiveSettings(overrides: CLIOverrides) -> AppSettings {
        let store: SettingsStore
        if let settingsPath = overrides.settingsPath {
            let expanded = (settingsPath as NSString).expandingTildeInPath
            store = SettingsStore(fileURL: URL(fileURLWithPath: expanded))
        } else {
            store = SettingsStore()
        }

        var settings = store.load()
        if let dataDir = overrides.dataDir {
            settings.exportDirectoryPath = (dataDir as NSString).expandingTildeInPath
        }
        if let hubDB = overrides.hubDB {
            settings.rawMemoryHubPath = (hubDB as NSString).expandingTildeInPath
            settings.rawMemoryHubEnabled = true
        }
        if overrides.noHub {
            settings.rawMemoryHubEnabled = false
        }
        if overrides.includeLocalOnly {
            settings.rawMemoryIncludeLocalOnly = true
        }
        if !overrides.externalDirs.isEmpty {
            settings.externalSourceDirs = overrides.externalDirs.map { ($0 as NSString).expandingTildeInPath }
        }
        return settings
    }

    // MARK: - Subcommands

    private static func runDoctor(
        args: [String],
        overrides: CLIOverrides,
        settings: AppSettings,
        repo: UnifiedWeChatRepository
    ) throws {
        var markdownOutput = false
        for arg in args where arg != "--" {
            if arg == "--markdown" || arg == "--md" {
                markdownOutput = true
            } else {
                throw CLIError.usage("Unknown option for `doctor`: \(arg)")
            }
        }

        let fm = FileManager.default
        let homePath = fm.homeDirectoryForCurrentUser.path
        let discoveredApps = BundleEnvironmentInspector.discoverInstalledAppBundles(fileManager: fm)
        let primaryAppPath = resolvePrimaryAppBundlePath(discoveredApps: discoveredApps, fileManager: fm)
        let duplicatePaths = discoveredApps.filter { $0 != primaryAppPath }

        let versionInfo: (version: String, build: String)
        if let path = primaryAppPath,
           let parsed = BundleEnvironmentInspector.readBundleVersion(appBundlePath: path, fileManager: fm) {
            versionInfo = parsed
        } else {
            versionInfo = (version, "cli")
        }

        let installLoc: InstallLocationKind = primaryAppPath.map {
            InstallLocationKind.classify(bundlePath: $0, homeDirectory: homePath)
        } ?? .other

        let signingMode: AppSigningMode = primaryAppPath.map {
            BundleEnvironmentInspector.inspectCodesignMode(bundlePath: $0)
        } ?? .unknown

        let wechatVersion = BundleEnvironmentInspector.readInstalledWeChatVersion(fileManager: fm)
        let shareBundleID = "app.rawcontext.wechat-for-agent.ShareCopyCodex"
        let shareStates = ShareExtensionManager().queryStates(for: [shareBundleID])
        let shareStateStr = DiagnosticFeedbackSnapshot.formatShareExtensionState(
            shareStates[shareBundleID] ?? .notRegistered
        )

        let installer = AgentSkillInstaller()
        let cliInstalled = installer.isCLIInstalled()
        let cliBinaryPath = installer.effectiveCLIBinaryPath()
        let codexStatus = DiagnosticFeedbackSnapshot.formatSkillStatus(
            installer.status(for: .codex, exportDirectory: settings.exportDirectoryURL, cliBinaryPath: cliBinaryPath)
        )
        let claudeStatus = DiagnosticFeedbackSnapshot.formatSkillStatus(
            installer.status(for: .claudeCode, exportDirectory: settings.exportDirectoryURL, cliBinaryPath: cliBinaryPath)
        )
        let repoStatus = repo.status(settings: settings)

        let snapshot = DiagnosticFeedbackSnapshot(
            appVersion: versionInfo.version,
            appBuild: versionInfo.build,
            macOSVersion: BundleEnvironmentInspector.currentMacOSVersion(),
            architecture: BundleEnvironmentInspector.currentArchitecture(),
            wechatVersion: wechatVersion,
            installLocation: installLoc,
            runningBundlePath: primaryAppPath ?? "",
            duplicateAppBundlePaths: duplicatePaths,
            signingMode: signingMode,
            hasScreenRecordingPermission: nil,
            preflightScreenRecordingGranted: nil,
            liveScreenCaptureVerified: nil,
            hasAccessibilityPermission: nil,
            shareExtensionState: shareStateStr,
            codexSkillStatus: codexStatus,
            claudeSkillStatus: claudeStatus,
            cliInstalled: cliInstalled,
            localArchiveChatCount: repoStatus.localArchiveChatCount,
            localArchiveMessageCount: repoStatus.localArchiveMessageCount,
            latestLocalArchiveUpdatedAt: repoStatus.latestLocalArchiveUpdatedAt,
            rawMemoryHubEnabled: repoStatus.rawMemoryHubEnabled,
            rawMemoryHubAvailable: repoStatus.rawMemoryHubAvailable,
            externalSourceDirCount: repoStatus.externalSourceDirs.count,
            companionDockEnabled: settings.companionDockEnabled,
            hotKeyConflicts: [],
            lastErrorCode: nil,
            homeDirectory: homePath
        )

        if overrides.jsonOutput {
            try printJSON(snapshot)
            return
        }
        if markdownOutput {
            print(DiagnosticFeedbackFormatter.renderMarkdownBlock(snapshot))
            return
        }

        let installDisplayPath = snapshot.runningBundlePath.isEmpty
            ? "not installed in /Applications"
            : snapshot.runningBundlePath
        let summaryLines: [String] = [
            "WeChat for Agent Doctor (PII-free local check)",
            "  App:             \(snapshot.appVersion) (\(snapshot.appBuild)) [\(snapshot.signingMode.displayLabel)]",
            "  Install:         \(snapshot.installLocation.rawValue) (\(installDisplayPath))",
            "  Duplicates:      \(snapshot.duplicateAppBundlePaths.isEmpty ? "none" : snapshot.duplicateAppBundlePaths.joined(separator: ", "))",
            "  macOS:           \(snapshot.macOSVersion) (\(snapshot.architecture))",
            "  WeChat:          \(snapshot.wechatVersion ?? "not found")",
            "  Share Extension: \(snapshot.shareExtensionState)",
            "  Agent CLI/Skill: cli=\(snapshot.cliInstalled ? "installed" : "missing"), codex=\(snapshot.codexSkillStatus), claude=\(snapshot.claudeSkillStatus)",
            "  Local Archive:   \(snapshot.localArchiveChatCount) chats / \(snapshot.localArchiveMessageCount) messages",
            "  Raw Memory Hub:  \(snapshot.rawMemoryHubEnabled ? (snapshot.rawMemoryHubAvailable ? "available" : "unavailable") : "disabled")",
        ]
        print(summaryLines.joined(separator: "\n"))
        if snapshot.warnings.isEmpty {
            print("  Health:          OK (no issues detected)")
        } else {
            print("  Warnings (\(snapshot.warnings.count)):")
            for w in snapshot.warnings {
                print("    - \(w)")
            }
        }
        print("")
        print("Tip: run `wechat-ctx doctor --markdown` to copy a sanitized diagnostic block for GitHub Issues:")
        print("  \(DiagnosticFeedbackFormatter.defaultRepoURL)/issues/new?template=bug_report.yml")
    }

    private static func resolvePrimaryAppBundlePath(
        discoveredApps: [String],
        fileManager: FileManager
    ) -> String? {
        // Resolve the real binary path via `_NSGetExecutablePath` (never `argv[0]`, which breaks
        // `$PATH` invocation and can hijack unrelated `.app` bundles in CWD), and require an exact
        // `Contents/MacOS/<exe>` bundle matching WeChat for Agent's CFBundleIdentifier.
        if let enclosing = BundleEnvironmentInspector.enclosingAppBundlePath(
            forExecutablePath: BundleEnvironmentInspector.currentExecutablePath(),
            fileManager: fileManager
        ) {
            return enclosing
        }
        return discoveredApps.first
    }

    private static func runStatus(
        args: [String],
        overrides: CLIOverrides,
        settings: AppSettings,
        repo: UnifiedWeChatRepository
    ) throws {
        let unexpected = args.filter { $0 != "--" }
        if !unexpected.isEmpty {
            throw CLIError.usage("Unexpected argument(s) for `status`: \(unexpected.joined(separator: " "))")
        }

        let status = repo.status(settings: settings)
        if overrides.jsonOutput {
            try printJSON(status)
            return
        }

        let hubState: String
        if !status.rawMemoryHubEnabled {
            hubState = "disabled"
        } else if status.rawMemoryHubAvailable {
            let privacyMode = status.rawMemoryIncludeLocalOnly ? "include_local_only" : "fail_closed(shareable+redacted)"
            hubState = "available (\(status.rawMemoryAccessibleMessageCount) msgs across \(status.rawMemorySessionCount) sessions; shareable=\(status.rawMemoryShareableCount), local_only=\(status.rawMemoryLocalOnlyCount), mode=\(privacyMode))"
        } else {
            hubState = "unavailable (not found at \(abbreviateTilde(status.rawMemoryHubPath)))"
        }

        let localFreshness = status.latestLocalArchiveUpdatedAt ?? "none"
        let lines: [String] = [
            "WeChat Context Status",
            "- Unified chats: \(status.unifiedChatCount)",
            "- Local archive: \(abbreviateTilde(status.localArchivePath)) (\(status.localArchiveChatCount) chats, \(status.localArchiveMessageCount) msgs, latest update: \(localFreshness))",
            "- Raw Memory Hub: \(hubState)",
            "- External dirs: \(status.externalSourceDirs.isEmpty ? "none" : "\(status.externalSourceDirs.count) dir(s), \(status.externalChatCount) file(s)")",
        ]
        print(lines.joined(separator: "\n"))
    }

    private static func runChats(
        args: [String],
        overrides: CLIOverrides,
        settings: AppSettings,
        repo: UnifiedWeChatRepository
    ) throws {
        var query: String? = nil
        var limit = 50
        var forceRedact = false
        var i = 0
        var endOfOptions = false

        while i < args.count {
            let arg = args[i]
            if !endOfOptions && arg == "--" {
                endOfOptions = true
                i += 1
                continue
            }
            if !endOfOptions && arg.hasPrefix("-") {
                let (flag, inlineValue) = splitFlag(arg)
                switch flag {
                case "--query", "-q":
                    query = try requireOptionValue(args: args, index: &i, flag: flag, inlineValue: inlineValue)
                case "--limit", "-n":
                    let raw = try requireOptionValue(args: args, index: &i, flag: flag, inlineValue: inlineValue)
                    limit = try parsePositiveInt(raw, flag: flag)
                case "--redact":
                    forceRedact = true
                default:
                    throw CLIError.usage("Unknown option for `chats`: \(arg)")
                }
            } else {
                if query == nil {
                    query = arg
                } else {
                    throw CLIError.usage("Unexpected positional argument for `chats`: \(arg)")
                }
            }
            i += 1
        }

        let rawSessions = repo.listSessions(settings: settings, query: query, limit: limit)
        let effectiveRedaction: RedactionOptions = forceRedact ? .allEnabled : settings.defaultRedaction
        let sessions: [(summary: ExportedChatSummary, safeToExposePath: Bool)]
        if effectiveRedaction.enabled {
            let redactor = PrivacyRedactor()
            let exporter = MarkdownExporter()
            sessions = rawSessions.map { s in
                var messages: [ChatMessage] = []
                // Always load and redact the FULL untrimmed last message before truncating to 48 chars,
                // preventing truncated secret prefixes (e.g. `gho_...` cut mid-token) from leaking,
                // including when an archive was previously exported with partial redaction options.
                let fullLast: ChatMessage?
                if s.origin == .localArchive && !settings.rawMemoryHubEnabled && settings.externalSourceDirs.isEmpty {
                    fullLast = exporter.loadLatestMessage(fromArchivedFile: s.fileURL)
                } else {
                    fullLast = repo.loadMessages(for: s, settings: settings, scope: .all, limit: 1).last
                }
                if let fullLast {
                    messages.append(fullLast)
                }
                let draft = ChatSessionDraft(
                    title: s.title,
                    isGroup: s.isGroup,
                    source: s.source,
                    messages: messages,
                    exportedAt: s.exportedAt
                )
                let (redactedDraft, stats) = redactor.redact(draft, options: effectiveRedaction)
                let (_, pathStats) = redactor.redactText(s.relativePath, options: effectiveRedaction)
                var copy = s
                copy.title = redactedDraft.title
                if let first = redactedDraft.messages.first {
                    copy.latestPreview = MarkdownExporter.formatSafePreview(
                        sender: first.sender,
                        side: first.side,
                        body: first.text
                    )
                } else {
                    // Fail closed: never expose a pre-truncated preview when the full message couldn't be read.
                    copy.latestPreview = nil
                }
                let safePath = (s.origin == .localArchive) && s.redacted && stats.total == 0 && pathStats.total == 0
                if stats.total > 0 {
                    copy.redacted = true
                }
                if !safePath {
                    let prefix = copy.origin == .rawMemoryHub ? "raw-memory://" : "redacted://"
                    copy.relativePath = "\(prefix)\(TextSanitizer.safeFileSlug(for: copy.title))"
                }
                return (copy, safePath)
            }
        } else {
            sessions = rawSessions.map { ($0, $0.origin != .rawMemoryHub) }
        }

        if overrides.jsonOutput {
            let items = sessions.map { entry in
                let s = entry.summary
                return ChatsJSONOutput.Item(
                    title: s.title,
                    origin: s.origin.rawValue,
                    source: s.source.rawValue,
                    isGroup: s.isGroup,
                    messageCount: s.messageCount,
                    redacted: s.redacted,
                    exportedAt: s.exportedAt,
                    dateRange: s.dateRange,
                    latestPreview: s.latestPreview,
                    relativePath: s.relativePath,
                    filePath: entry.safeToExposePath ? s.fileURL.path : nil
                )
            }
            try printJSON(ChatsJSONOutput(count: items.count, chats: items))
            return
        }

        if sessions.isEmpty {
            print("No WeChat chats found.")
            return
        }

        var lines: [String] = ["Found \(sessions.count) chat(s):"]
        for (idx, entry) in sessions.enumerated() {
            let chat = entry.summary
            let kind = chat.isGroup ? "群聊" : "私聊"
            let ts = formatDisplayDate(chat.exportedAt)
            let preview = chat.latestPreview.map { " — \($0)" } ?? ""
            lines.append("\(idx + 1). [\(chat.origin.displayName)] \(chat.title) (\(kind) · \(chat.messageCount) 条 · \(ts))\(preview)")
        }
        print(lines.joined(separator: "\n"))
    }

    private static func runRead(
        args: [String],
        overrides: CLIOverrides,
        settings: AppSettings,
        repo: UnifiedWeChatRepository
    ) throws {
        var chatParts: [String] = []
        var scope: CopyMessageScope = .last30
        var explicitLast: Int? = nil
        var sinceDays: Int? = nil
        var forceRedact = false
        var endOfOptions = false
        var i = 0

        while i < args.count {
            let arg = args[i]
            if !endOfOptions && arg == "--" {
                endOfOptions = true
                i += 1
                continue
            }
            if !endOfOptions && arg.hasPrefix("-") {
                let (flag, inlineValue) = splitFlag(arg)
                switch flag {
                case "--last", "-n":
                    let raw = try requireOptionValue(args: args, index: &i, flag: flag, inlineValue: inlineValue)
                    explicitLast = try parsePositiveInt(raw, flag: flag)
                    scope = .all
                case "--today":
                    scope = .today
                    explicitLast = nil
                case "--all":
                    scope = .all
                    explicitLast = nil
                case "--since":
                    let raw = try requireOptionValue(args: args, index: &i, flag: flag, inlineValue: inlineValue)
                    sinceDays = try parseSinceDays(raw)
                case "--redact":
                    forceRedact = true
                default:
                    throw CLIError.usage("Unknown option for `read`: \(arg)")
                }
            } else {
                chatParts.append(arg)
            }
            i += 1
        }

        let chatQuery = chatParts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chatQuery.isEmpty else {
            throw CLIError.usage("Usage: wechat-ctx read <chat> [--last <n> | --today | --all] [--since <Nd>] [--redact] [--json]")
        }

        guard let session = repo.findSession(matchingTitle: chatQuery, settings: settings) else {
            throw CLIError.notFound("Chat not found: \(chatQuery)")
        }

        let rawMessages = repo.loadMessages(
            for: session,
            settings: settings,
            scope: scope,
            sinceDays: sinceDays,
            limit: explicitLast
        )

        let redaction: RedactionOptions = forceRedact ? .allEnabled : settings.defaultRedaction
        let draft = ChatSessionDraft(
            title: session.title,
            isGroup: session.isGroup,
            source: session.source,
            messages: rawMessages,
            exportedAt: session.exportedAt
        )
        let (processedDraft, redactionStats) = PrivacyRedactor().redact(draft, options: redaction)

        let rangeDescription = (scope == .all && sinceDays == nil) ? "当前归档中" : "所选时间范围内"
        let archiveNote: String? = processedDraft.messages.isEmpty
            ? "该会话\(session.origin.displayName)最新更新于 \(formatDisplayDate(session.exportedAt))；\(rangeDescription)暂无已归档消息（不代表未聊天，请在微信主窗口触发「复制当前会话」或检查屏幕录制权限）。"
            : nil

        if overrides.jsonOutput {
            let (_, pathStats) = redaction.enabled
                ? PrivacyRedactor().redactText(session.fileURL.lastPathComponent, options: redaction)
                : ("", RedactionStats())
            let safeFilePath: String? = (session.origin == .rawMemoryHub
                || (redaction.enabled && (!session.redacted || redactionStats.total > 0 || pathStats.total > 0)))
                ? nil
                : session.fileURL.path
            let payload = ReadJSONOutput(
                title: processedDraft.title,
                origin: session.origin.rawValue,
                filePath: safeFilePath,
                count: processedDraft.messages.count,
                lastArchivedAt: session.exportedAt,
                archiveNote: archiveNote,
                redacted: redaction.enabled && redactionStats.total > 0,
                redactionStats: redactionStats,
                messages: processedDraft.messages
            )
            try printJSON(payload)
            return
        }

        let (formatted, _) = CodexDeliveryHelper.formatClipboardBundle(
            title: session.title,
            messages: rawMessages,
            redaction: redaction
        )
        if let archiveNote {
            print("\(formatted)\n\(archiveNote)")
        } else {
            print(formatted)
        }
    }

    private static func runSearch(
        args: [String],
        overrides: CLIOverrides,
        settings: AppSettings,
        repo: UnifiedWeChatRepository
    ) throws {
        var queryParts: [String] = []
        var chatFilter: String? = nil
        var sinceDays: Int? = nil
        var contextWindow = 3
        var limit = 20
        var forceRedact = false
        var endOfOptions = false
        var i = 0

        while i < args.count {
            let arg = args[i]
            if !endOfOptions && arg == "--" {
                endOfOptions = true
                i += 1
                continue
            }
            if !endOfOptions && arg.hasPrefix("-") {
                let (flag, inlineValue) = splitFlag(arg)
                switch flag {
                case "--chat":
                    chatFilter = try requireOptionValue(args: args, index: &i, flag: flag, inlineValue: inlineValue)
                case "--since":
                    let raw = try requireOptionValue(args: args, index: &i, flag: flag, inlineValue: inlineValue)
                    sinceDays = try parseSinceDays(raw)
                case "--context", "-C":
                    let raw = try requireOptionValue(args: args, index: &i, flag: flag, inlineValue: inlineValue)
                    contextWindow = try parseNonNegativeInt(raw, flag: flag)
                case "--limit", "-n":
                    let raw = try requireOptionValue(args: args, index: &i, flag: flag, inlineValue: inlineValue)
                    limit = try parsePositiveInt(raw, flag: flag)
                case "--redact":
                    forceRedact = true
                default:
                    throw CLIError.usage("Unknown option for `search`: \(arg)")
                }
            } else {
                queryParts.append(arg)
            }
            i += 1
        }

        let query = queryParts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw CLIError.usage("Usage: wechat-ctx search <query> [--chat <name>] [--since <Nd>] [--context <n>] [--limit <n>] [--redact] [--json]")
        }

        let rawHits = repo.search(
            query: query,
            chatFilter: chatFilter,
            sinceDays: sinceDays,
            contextWindow: contextWindow,
            limit: limit,
            settings: settings
        )

        let redaction: RedactionOptions = forceRedact ? .allEnabled : settings.defaultRedaction
        var anyRedacted = false
        let displayQuery: String
        let hits: [ChatSearchHit]
        if redaction.enabled {
            let redactor = PrivacyRedactor()
            let (redactedQ, qStats) = redactor.redactText(query, options: redaction)
            displayQuery = redactedQ
            if qStats.total > 0 { anyRedacted = true }
            hits = rawHits.map { hit in
                let combined = hit.contextBefore + [hit.match] + hit.contextAfter
                let draft = ChatSessionDraft(
                    title: hit.chatTitle,
                    isGroup: false,
                    source: .clipboardPaste,
                    messages: combined
                )
                let (redactedDraft, stats) = redactor.redact(draft, options: redaction)
                if stats.total > 0 { anyRedacted = true }
                let beforeCount = hit.contextBefore.count
                let msgs = redactedDraft.messages
                let newBefore = Array(msgs.prefix(beforeCount))
                let newMatch = msgs[beforeCount]
                let newAfter = Array(msgs.dropFirst(beforeCount + 1))
                let keyPart = (hit.sessionKey?.isEmpty == false)
                    ? hit.sessionKey!
                    : TextSanitizer.safeFileSlug(for: redactedDraft.title)
                return ChatSearchHit(
                    id: "\(hit.origin.rawValue):\(keyPart):\(newMatch.id)",
                    chatTitle: redactedDraft.title,
                    origin: hit.origin,
                    fileURL: nil,
                    sessionKey: hit.sessionKey,
                    match: newMatch,
                    contextBefore: newBefore,
                    contextAfter: newAfter
                )
            }
        } else {
            displayQuery = query
            hits = rawHits
        }

        if overrides.jsonOutput {
            let payload = SearchJSONOutput(
                query: displayQuery,
                count: hits.count,
                redacted: anyRedacted,
                hits: hits
            )
            try printJSON(payload)
            return
        }

        if hits.isEmpty {
            print("No matches found for \"\(displayQuery)\".")
            return
        }

        var lines: [String] = ["Found \(hits.count) match(es) for \"\(displayQuery)\":"]
        for (idx, hit) in hits.enumerated() {
            lines.append("")
            lines.append("[\(idx + 1)] \(hit.chatTitle) (\(hit.origin.displayName))")
            for msg in hit.contextBefore {
                lines.append("    \(formatCompactLine(msg))")
            }
            lines.append(">>> \(formatCompactLine(hit.match))")
            for msg in hit.contextAfter {
                lines.append("    \(formatCompactLine(msg))")
            }
        }
        print(lines.joined(separator: "\n"))
    }

    // MARK: - Helpers

    private static func requireOptionValue(
        args: [String],
        index: inout Int,
        flag: String,
        inlineValue: String?
    ) throws -> String {
        if let inlineValue {
            return inlineValue
        }
        guard index + 1 < args.count else {
            throw CLIError.usage("Missing value for \(flag).")
        }
        index += 1
        return args[index]
    }

    private static func parsePositiveInt(_ raw: String, flag: String) throws -> Int {
        guard let value = Int(raw), value > 0 else {
            throw CLIError.usage("Invalid value for \(flag): '\(raw)' (expected a positive integer).")
        }
        return value
    }

    private static func parseNonNegativeInt(_ raw: String, flag: String) throws -> Int {
        guard let value = Int(raw), value >= 0 else {
            throw CLIError.usage("Invalid value for \(flag): '\(raw)' (expected a non-negative integer).")
        }
        return value
    }

    private static func parseSinceDays(_ raw: String) throws -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let numberPart = trimmed.hasSuffix("d") ? String(trimmed.dropLast()) : trimmed
        guard let days = Int(numberPart), days > 0 else {
            throw CLIError.usage("Invalid --since value: '\(raw)' (expected e.g. 7d or 30d).")
        }
        return days
    }

    private static func formatCompactLine(_ msg: ChatMessage) -> String {
        let sender = msg.side == .selfUser ? "我" : msg.sender
        let tsPrefix = msg.timeLabel.map { "[\($0)] " } ?? ""
        return "\(tsPrefix)\(sender): \(msg.text)"
    }

    private static func formatDisplayDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    private static func abbreviateTilde(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        guard let json = String(data: data, encoding: .utf8) else {
            throw CLIError.runtime("Failed to encode JSON output.")
        }
        print(json)
    }

    private static func writeStderr(_ text: String) {
        if let data = text.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }

    private static func printUsage() {
        print(
            """
            wechat-ctx \(version) — Query local WeChat context (Markdown archives, read-only Raw Memory Hub, external exports)

            USAGE:
              wechat-ctx status [--json]
              wechat-ctx doctor [--json | --markdown]
              wechat-ctx chats [--query <q>] [--limit <n>] [--redact] [--json]
              wechat-ctx read <chat> [--last <n> | --today | --all] [--since <Nd>] [--redact] [--json]
              wechat-ctx search <query> [--chat <name>] [--since <Nd>] [--context <n>] [--limit <n>] [--redact] [--json]

            GLOBAL OVERRIDES:
              --data-dir <path>         Override local Markdown archive directory
              --hub-db <path>           Override Raw Memory hub.sqlite3 path (read-only)
              --no-hub                  Disable reading Raw Memory Hub
              --include-local-only      Opt in to Raw Memory local_only records (fail-closed by default)
              --external-dir <path>     External export directory to scan (repeatable)
              --settings <path>         Override settings.json path
              --json                    Output structured JSON
              -h, --help                Show help
              -v, --version             Show version
            """
        )
    }
}

Darwin.exit(WeChatContextCLI.run(arguments: CommandLine.arguments))
