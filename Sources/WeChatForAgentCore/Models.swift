import Foundation

public enum ChatSource: String, Codable, CaseIterable, Sendable {
    case ocrScroll = "ocr_scroll"
    case ocrAutoScroll = "ocr_auto_scroll"
    case clipboardPaste = "clipboard_paste"
    case fileImport = "file_import"

    public var displayName: String {
        switch self {
        case .ocrScroll: return "手动滚屏"
        case .ocrAutoScroll: return "自动滚屏"
        case .clipboardPaste: return "剪贴板"
        case .fileImport: return "文件导入"
        }
    }

    public var badgeSymbol: String {
        switch self {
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

public enum AutoScrollDepth: String, Codable, CaseIterable, Identifiable, Sendable {
    case screens10 = "10"
    case screens25 = "25"
    case screens50 = "50"
    case untilTop = "top"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .screens10: return "10 屏"
        case .screens25: return "25 屏"
        case .screens50: return "50 屏"
        case .untilTop: return "直到顶部"
        }
    }

    public var maxSteps: Int {
        switch self {
        case .screens10: return 14
        case .screens25: return 35
        case .screens50: return 70
        case .untilTop: return 140
        }
    }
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

    public init(
        title: String,
        fileURL: URL,
        relativePath: String,
        messageCount: Int,
        source: ChatSource,
        isGroup: Bool,
        redacted: Bool,
        exportedAt: Date,
        dateRange: String?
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
    }
}

public struct ExportResult: Equatable, Sendable {
    public var summary: ExportedChatSummary
    public var markdown: String
    public var exportedDraft: ChatSessionDraft
    public var addedCount: Int
    public var mergedWithExisting: Bool
    public var redactionStats: RedactionStats

    public init(
        summary: ExportedChatSummary,
        markdown: String,
        exportedDraft: ChatSessionDraft,
        addedCount: Int,
        mergedWithExisting: Bool,
        redactionStats: RedactionStats
    ) {
        self.summary = summary
        self.markdown = markdown
        self.exportedDraft = exportedDraft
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

public struct AppSettings: Codable, Equatable, Sendable {
    public var exportDirectoryPath: String
    public var defaultRedaction: RedactionOptions
    public var selfNames: [String]
    public var autoScrollDepth: AutoScrollDepth
    public var clipboardOutputMode: ClipboardOutputMode
    public var playCompletionSound: Bool
    public var mergeExistingSession: Bool
    public var rawMemorySyncEnabled: Bool
    public var rawMemoryEndpoint: String

    public init(
        exportDirectoryPath: String = AppSettings.defaultExportDirectoryPath(),
        defaultRedaction: RedactionOptions = .disabled,
        selfNames: [String] = [],
        autoScrollDepth: AutoScrollDepth = .screens25,
        clipboardOutputMode: ClipboardOutputMode = .compactText,
        playCompletionSound: Bool = true,
        mergeExistingSession: Bool = true,
        rawMemorySyncEnabled: Bool = false,
        rawMemoryEndpoint: String = "http://127.0.0.1:8765"
    ) {
        self.exportDirectoryPath = exportDirectoryPath
        self.defaultRedaction = defaultRedaction
        self.selfNames = selfNames
        self.autoScrollDepth = autoScrollDepth
        self.clipboardOutputMode = clipboardOutputMode
        self.playCompletionSound = playCompletionSound
        self.mergeExistingSession = mergeExistingSession
        self.rawMemorySyncEnabled = rawMemorySyncEnabled
        self.rawMemoryEndpoint = rawMemoryEndpoint
    }

    private enum CodingKeys: String, CodingKey {
        case exportDirectoryPath, defaultRedaction, selfNames, autoScrollDepth
        case clipboardOutputMode, playCompletionSound, mergeExistingSession
        case rawMemorySyncEnabled, rawMemoryEndpoint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.exportDirectoryPath = try c.decodeIfPresent(String.self, forKey: .exportDirectoryPath) ?? AppSettings.defaultExportDirectoryPath()
        self.defaultRedaction = try c.decodeIfPresent(RedactionOptions.self, forKey: .defaultRedaction) ?? .disabled
        self.selfNames = try c.decodeIfPresent([String].self, forKey: .selfNames) ?? []
        self.autoScrollDepth = try c.decodeIfPresent(AutoScrollDepth.self, forKey: .autoScrollDepth) ?? .screens25
        self.clipboardOutputMode = try c.decodeIfPresent(ClipboardOutputMode.self, forKey: .clipboardOutputMode) ?? .compactText
        self.playCompletionSound = try c.decodeIfPresent(Bool.self, forKey: .playCompletionSound) ?? true
        self.mergeExistingSession = try c.decodeIfPresent(Bool.self, forKey: .mergeExistingSession) ?? true
        self.rawMemorySyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .rawMemorySyncEnabled) ?? false
        self.rawMemoryEndpoint = try c.decodeIfPresent(String.self, forKey: .rawMemoryEndpoint) ?? "http://127.0.0.1:8765"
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
