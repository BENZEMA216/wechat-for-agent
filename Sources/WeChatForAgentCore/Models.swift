import Foundation

public enum ChatSource: String, Codable, CaseIterable, Sendable {
    case ambientOCR = "ambient_ocr"
    case ambientNotif = "ambient_notif"
    case ocrScroll = "ocr_scroll"
    case ocrAutoScroll = "ocr_auto_scroll"
    case clipboardPaste = "clipboard_paste"
    case fileImport = "file_import"

    public var displayName: String {
        switch self {
        case .ambientOCR: return "浏览收录"
        case .ambientNotif: return "通知收录"
        case .ocrScroll: return "抓屏"
        case .ocrAutoScroll: return "自动滚屏"
        case .clipboardPaste: return "剪贴板"
        case .fileImport: return "文件导入"
        }
    }

    public var badgeSymbol: String {
        switch self {
        case .ambientOCR: return "eye"
        case .ambientNotif: return "bell.badge"
        case .ocrScroll: return "viewfinder"
        case .ocrAutoScroll: return "arrow.up.and.down.text.horizontal"
        case .clipboardPaste: return "doc.on.clipboard"
        case .fileImport: return "tray.and.arrow.down"
        }
    }
}

public enum BubbleSide: String, Codable, Sendable {
    case selfUser = "self"
    case peer = "peer"
    case system = "system"
}

public struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var sender: String
    public var side: BubbleSide
    public var text: String
    public var timestampMs: Int64?
    public var timeLabel: String?
    public var quoteText: String?
    public var sharedURL: String?
    public var isGapMarker: Bool

    public init(
        id: String? = nil,
        sender: String,
        side: BubbleSide,
        text: String,
        timestampMs: Int64? = nil,
        timeLabel: String? = nil,
        quoteText: String? = nil,
        sharedURL: String? = nil,
        isGapMarker: Bool = false
    ) {
        self.sender = sender
        self.side = side
        self.text = text
        self.timestampMs = timestampMs
        self.timeLabel = timeLabel
        self.quoteText = quoteText
        self.sharedURL = sharedURL
        self.isGapMarker = isGapMarker
        if let id, !id.isEmpty {
            self.id = id
        } else {
            let norm = TextSanitizer.normalizeForDedup(text)
            let rawKey = "\(side.rawValue)|\(sender.lowercased())|\(timeLabel ?? "")|\(norm)"
            self.id = "msg_" + TextSanitizer.sha256Prefix(rawKey, length: 16)
        }
    }
}

public struct CapturedBubble: Equatable, Sendable {
    public var side: BubbleSide
    public var senderLabel: String?
    public var text: String
    public var timeLabel: String?
    public var isGreen: Bool
    public var isTopClipped: Bool
    public var isBottomClipped: Bool

    public init(
        side: BubbleSide,
        senderLabel: String? = nil,
        text: String,
        timeLabel: String? = nil,
        isGreen: Bool = false,
        isTopClipped: Bool = false,
        isBottomClipped: Bool = false
    ) {
        self.side = side
        self.senderLabel = senderLabel
        self.text = text
        self.timeLabel = timeLabel
        self.isGreen = isGreen
        self.isTopClipped = isTopClipped
        self.isBottomClipped = isBottomClipped
    }
}

public struct ChatSessionDraft: Equatable, Sendable {
    public var title: String
    public var isGroup: Bool
    public var source: ChatSource
    public var messages: [ChatMessage]
    public var exportedAt: Date
    public var gapCount: Int
    public var sourceDetail: String?

    public init(
        title: String,
        isGroup: Bool,
        source: ChatSource,
        messages: [ChatMessage],
        exportedAt: Date = Date(),
        gapCount: Int = 0,
        sourceDetail: String? = nil
    ) {
        self.title = title
        self.isGroup = isGroup
        self.source = source
        self.messages = messages
        self.exportedAt = exportedAt
        self.gapCount = gapCount
        self.sourceDetail = sourceDetail
    }

    public var nonGapMessageCount: Int {
        messages.filter { !$0.isGapMarker }.count
    }
}

public struct RedactionOptions: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var redactPhone: Bool
    public var redactEmail: Bool
    public var redactIDCard: Bool
    public var redactBankCard: Bool
    public var redactAPIKeys: Bool

    public init(
        enabled: Bool = false,
        redactPhone: Bool = true,
        redactEmail: Bool = true,
        redactIDCard: Bool = true,
        redactBankCard: Bool = true,
        redactAPIKeys: Bool = true
    ) {
        self.enabled = enabled
        self.redactPhone = redactPhone
        self.redactEmail = redactEmail
        self.redactIDCard = redactIDCard
        self.redactBankCard = redactBankCard
        self.redactAPIKeys = redactAPIKeys
    }

    public static let allEnabled = RedactionOptions(enabled: true)
    public static let disabled = RedactionOptions(enabled: false)
}

public struct RedactionStats: Equatable, Sendable {
    public var phones: Int = 0
    public var emails: Int = 0
    public var idCards: Int = 0
    public var bankCards: Int = 0
    public var apiKeys: Int = 0

    public var total: Int {
        phones + emails + idCards + bankCards + apiKeys
    }

    public init(phones: Int = 0, emails: Int = 0, idCards: Int = 0, bankCards: Int = 0, apiKeys: Int = 0) {
        self.phones = phones
        self.emails = emails
        self.idCards = idCards
        self.bankCards = bankCards
        self.apiKeys = apiKeys
    }
}

public struct ExportedChatSummary: Identifiable, Equatable, Sendable {
    public var id: String { fileURL.path }
    public var title: String
    public var fileURL: URL
    public var relativePath: String
    public var messageCount: Int
    public var source: ChatSource
    public var isGroup: Bool
    public var redacted: Bool
    public var exportedAt: Date
    public var dateRange: String?
    public var latestPreview: String?

    public init(
        title: String,
        fileURL: URL,
        relativePath: String,
        messageCount: Int,
        source: ChatSource,
        isGroup: Bool,
        redacted: Bool,
        exportedAt: Date,
        dateRange: String?,
        latestPreview: String? = nil
    ) {
        self.title = title
        self.fileURL = fileURL
        self.relativePath = relativePath
        self.messageCount = messageCount
        self.source = source
        self.isGroup = isGroup
        self.redacted = redacted
        self.exportedAt = exportedAt
        self.dateRange = dateRange
        self.latestPreview = latestPreview
    }
}

public struct ExportResult: Equatable, Sendable {
    public var summary: ExportedChatSummary
    public var markdown: String
    public var exportedDraft: ChatSessionDraft
    public var newlyAddedMessages: [ChatMessage]
    public var addedCount: Int
    public var mergedWithExisting: Bool
    public var redactionStats: RedactionStats

    public init(
        summary: ExportedChatSummary,
        markdown: String,
        exportedDraft: ChatSessionDraft,
        newlyAddedMessages: [ChatMessage] = [],
        addedCount: Int,
        mergedWithExisting: Bool,
        redactionStats: RedactionStats
    ) {
        self.summary = summary
        self.markdown = markdown
        self.exportedDraft = exportedDraft
        self.newlyAddedMessages = newlyAddedMessages
        self.addedCount = addedCount
        self.mergedWithExisting = mergedWithExisting
        self.redactionStats = redactionStats
    }
}

public enum ClipboardOutputMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case compactText = "compact_text"
    case codexFileRef = "codex_file_ref"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .compactText: return "直接复制正文"
        case .codexFileRef: return "复制 @路径"
        }
    }
}

public enum CaptureScopeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case allExceptExcluded = "all_except_excluded"
    case whitelistOnly = "whitelist_only"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .allExceptExcluded: return "自动收录所有聊过的会话（可屏蔽私密聊天）"
        case .whitelistOnly: return "仅收录指定会话（白名单模式）"
        }
    }
}

public enum CopyMessageScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case last30 = "last_30"
    case last100 = "last_100"
    case today = "today"
    case all = "all"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .last30: return "最近 30 条"
        case .last100: return "最近 100 条"
        case .today: return "今天"
        case .all: return "全部"
        }
    }

    public var shortLabel: String {
        switch self {
        case .last30: return "30 条"
        case .last100: return "100 条"
        case .today: return "今天"
        case .all: return "全部"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var exportDirectoryPath: String
    public var defaultRedaction: RedactionOptions
    public var selfNames: [String]
    public var ambientEnabled: Bool
    public var ambientOCREnabled: Bool
    public var ambientNotifEnabled: Bool
    public var captureScopeMode: CaptureScopeMode
    public var watchedTitles: [String]
    public var excludedTitles: [String]
    public var quickCopyScope: CopyMessageScope
    public var clipboardOutputMode: ClipboardOutputMode
    public var playCompletionSound: Bool
    public var mergeExistingSession: Bool
    public var rawMemorySyncEnabled: Bool
    public var rawMemoryEndpoint: String

    public init(
        exportDirectoryPath: String = AppSettings.defaultExportDirectoryPath(),
        defaultRedaction: RedactionOptions = .disabled,
        selfNames: [String] = [],
        ambientEnabled: Bool = true,
        ambientOCREnabled: Bool = true,
        ambientNotifEnabled: Bool = true,
        captureScopeMode: CaptureScopeMode = .allExceptExcluded,
        watchedTitles: [String] = [],
        excludedTitles: [String] = [],
        quickCopyScope: CopyMessageScope = .last30,
        clipboardOutputMode: ClipboardOutputMode = .compactText,
        playCompletionSound: Bool = true,
        mergeExistingSession: Bool = true,
        rawMemorySyncEnabled: Bool = false,
        rawMemoryEndpoint: String = "http://127.0.0.1:8765"
    ) {
        self.exportDirectoryPath = exportDirectoryPath
        self.defaultRedaction = defaultRedaction
        self.selfNames = selfNames
        self.ambientEnabled = ambientEnabled
        self.ambientOCREnabled = ambientOCREnabled
        self.ambientNotifEnabled = ambientNotifEnabled
        self.captureScopeMode = captureScopeMode
        self.watchedTitles = watchedTitles
        self.excludedTitles = excludedTitles
        self.quickCopyScope = quickCopyScope
        self.clipboardOutputMode = clipboardOutputMode
        self.playCompletionSound = playCompletionSound
        self.mergeExistingSession = mergeExistingSession
        self.rawMemorySyncEnabled = rawMemorySyncEnabled
        self.rawMemoryEndpoint = rawMemoryEndpoint
    }

    private enum CodingKeys: String, CodingKey {
        case exportDirectoryPath, defaultRedaction, selfNames
        case ambientEnabled, ambientOCREnabled, ambientNotifEnabled
        case captureScopeMode, watchedTitles, excludedTitles, quickCopyScope
        case clipboardOutputMode, playCompletionSound, mergeExistingSession
        case rawMemorySyncEnabled, rawMemoryEndpoint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.exportDirectoryPath = try c.decodeIfPresent(String.self, forKey: .exportDirectoryPath) ?? AppSettings.defaultExportDirectoryPath()
        self.defaultRedaction = try c.decodeIfPresent(RedactionOptions.self, forKey: .defaultRedaction) ?? .disabled
        self.selfNames = try c.decodeIfPresent([String].self, forKey: .selfNames) ?? []
        self.ambientEnabled = try c.decodeIfPresent(Bool.self, forKey: .ambientEnabled) ?? true
        self.ambientOCREnabled = try c.decodeIfPresent(Bool.self, forKey: .ambientOCREnabled) ?? true
        self.ambientNotifEnabled = try c.decodeIfPresent(Bool.self, forKey: .ambientNotifEnabled) ?? true
        self.captureScopeMode = try c.decodeIfPresent(CaptureScopeMode.self, forKey: .captureScopeMode) ?? .allExceptExcluded
        self.watchedTitles = try c.decodeIfPresent([String].self, forKey: .watchedTitles) ?? []
        self.excludedTitles = try c.decodeIfPresent([String].self, forKey: .excludedTitles) ?? []
        self.quickCopyScope = try c.decodeIfPresent(CopyMessageScope.self, forKey: .quickCopyScope) ?? .last30
        self.clipboardOutputMode = try c.decodeIfPresent(ClipboardOutputMode.self, forKey: .clipboardOutputMode) ?? .compactText
        self.playCompletionSound = try c.decodeIfPresent(Bool.self, forKey: .playCompletionSound) ?? true
        self.mergeExistingSession = try c.decodeIfPresent(Bool.self, forKey: .mergeExistingSession) ?? true
        self.rawMemorySyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .rawMemorySyncEnabled) ?? false
        self.rawMemoryEndpoint = try c.decodeIfPresent(String.self, forKey: .rawMemoryEndpoint) ?? "http://127.0.0.1:8765"
    }

    /// Evaluates whether a WeChat session title is eligible for passive ambient collection.
    public func allowsAmbientCapture(forTitle rawTitle: String) -> Bool {
        guard ambientEnabled else { return false }
        let norm = TextSanitizer.normalizeTitle(rawTitle).lowercased()
        let slug = TextSanitizer.safeFileSlug(for: rawTitle).lowercased()
        guard !norm.isEmpty else { return false }
        let isExcluded = excludedTitles.contains { entry in
            let entryNorm = TextSanitizer.normalizeTitle(entry).lowercased()
            let entrySlug = TextSanitizer.safeFileSlug(for: entry).lowercased()
            return entryNorm == norm || entrySlug == slug
        }
        if isExcluded { return false }

        switch captureScopeMode {
        case .allExceptExcluded:
            return true
        case .whitelistOnly:
            return watchedTitles.contains { entry in
                let entryNorm = TextSanitizer.normalizeTitle(entry).lowercased()
                let entrySlug = TextSanitizer.safeFileSlug(for: entry).lowercased()
                return entryNorm == norm || entrySlug == slug
            }
        }
    }

    public static func defaultExportDirectoryPath(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        homeDirectory
            .appendingPathComponent("RawContext", isDirectory: true)
            .appendingPathComponent("WeChat", isDirectory: true)
            .path
    }

    public var exportDirectoryURL: URL {
        URL(fileURLWithPath: (exportDirectoryPath as NSString).expandingTildeInPath, isDirectory: true)
    }

    public var displayExportPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if exportDirectoryPath == home {
            return "~"
        }
        if exportDirectoryPath.hasPrefix(home + "/") {
            return "~" + exportDirectoryPath.dropFirst(home.count)
        }
        return exportDirectoryPath
    }
}
