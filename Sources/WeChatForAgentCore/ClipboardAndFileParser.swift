import CoreFoundation
import Foundation

/// Zero-permission parser for WeChat clipboard copy/merged-forward threads and exported files:
/// WeFlow JSON, ChatLab JSON/JSONL, generic JSON/JSONL, TXT, HTML, CSV, and Zip-Slip-safe ZIP bundles.
public final class ClipboardAndFileParser {
    public enum ParseError: Error, LocalizedError {
        case unsupportedFormat(String)
        case unsafeArchive(String)
        case fileTooLarge(Int64)
        case noMessagesFound

        public var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let ext): return "暂不支持的文件格式：\(ext)"
            case .unsafeArchive(let reason): return "压缩包安全校验未通过：\(reason)"
            case .fileTooLarge(let mb): return "文件过大（超过 \(mb) MB 上限）"
            case .noMessagesFound: return "未在内容中识别到有效的微信聊天记录。"
            }
        }
    }

    private static let maxSingleFileBytes: Int64 = 50 * 1024 * 1024 // 50 MB
    private static let maxZipEntries = 80
    private static let maxZipUncompressedBytes: Int64 = 100 * 1024 * 1024 // 100 MB

    private static let mergedGroupHeaderRE = try! NSRegularExpression(
        pattern: #"^(?:群聊)?[「\"“'](.+?)[」\"”'](?:的聊天记录|聊天记录)$"#
    )
    private static let mergedDMHeaderRE = try! NSRegularExpression(
        pattern: #"^(.+?)(?:和|与)(.+?)的聊天记录$"#
    )
    private static let dateDividerRE = try! NSRegularExpression(
        pattern: #"^[—\-=\s]*(20\d{2})[-/年](\d{1,2})[-/月](\d{1,2})日?[—\-=\s]*$"#
    )
    private static let senderFirstHeaderRE = try! NSRegularExpression(
        pattern: #"^([^\n:：]{1,64}?)\s+(?:((?:20\d{2}[-/])?\d{1,2}[-/]\d{1,2})\s+)?(\d{1,2}:\d{2}(?::\d{2})?)\s*[:：]?$"#
    )
    private static let weflowTxtHeaderRE = try! NSRegularExpression(
        pattern: #"^((?:20\d{2}[-/])?\d{1,2}[-/]\d{1,2})\s+(\d{1,2}:\d{2}(?::\d{2})?)\s+([^\n:：]{1,64}?)\s*$"#
    )
    private static let inlineTsFirstRE = try! NSRegularExpression(
        pattern: #"^\[?((?:20\d{2}[-/])?\d{1,2}[-/]\d{1,2})?\s*(\d{1,2}:\d{2}(?::\d{2})?)\]?\s+([^\n:：]{1,64}?)\s*[:：]\s*(.*)$"#
    )
    private static let inlineSenderFirstRE = try! NSRegularExpression(
        pattern: #"^([^\n:：]{1,48}?)\s+((?:20\d{2}[-/])?\d{1,2}[-/]\d{1,2})\s+(\d{1,2}:\d{2}(?::\d{2})?)\s*[:：]?\s+(.+)$"#
    )
    private static let quoteBlockRE = try! NSRegularExpression(
        pattern: #"^[「\"“]([\s\S]+?)[」\"”]\s*\n[-—\s]{6,}\n([\s\S]+)$"#
    )

    private static let displayTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static let tsFormatterLock = NSLock()
    private static let cachedDateFormatters: [DateFormatter] = [
        "yyyy-MM-dd HH:mm:ss",
        "yyyy/MM/dd HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "yyyy/MM/dd HH:mm",
    ].map { fmt in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = fmt
        return f
    }
    private static let cachedISOFormatter = ISO8601DateFormatter()

    public init() {}

    // MARK: - Encoding

    public static func decodeBytes(_ data: Data) -> String {
        // UTF-8 BOM or clean UTF-8
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let s = String(data: data.dropFirst(3), encoding: .utf8) {
            return s
        }
        if let s = String(data: data, encoding: .utf8) {
            return s
        }
        // UTF-16 with explicit BOM
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let s = String(data: data, encoding: .utf16) {
            return s
        }
        // GB18030 (common for Chinese Windows/WeChat CSV/TXT exports)
        let gbEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let s = String(data: data, encoding: String.Encoding(rawValue: gbEncoding)) {
            return s
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Clipboard Detection & Paste Parsing

    public func looksLikeWeChatThread(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 14 else { return false }
        let lines = trimmed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n")
            .map { TextSanitizer.sanitize(String($0), as: .body) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else { return false }

        if firstMatch(Self.mergedGroupHeaderRE, in: lines[0]) != nil
            || firstMatch(Self.mergedDMHeaderRE, in: lines[0]) != nil {
            return true
        }
        var headerHits = 0
        for line in lines.prefix(40) {
            if firstMatch(Self.senderFirstHeaderRE, in: line) != nil
                || firstMatch(Self.weflowTxtHeaderRE, in: line) != nil
                || firstMatch(Self.inlineTsFirstRE, in: line) != nil
                || firstMatch(Self.inlineSenderFirstRE, in: line) != nil
            {
                headerHits += 1
                if headerHits >= 2 { return true }
            }
        }
        return false
    }

    public func parsePastedText(
        _ rawText: String,
        fallbackTitle: String = "剪贴板微信聊天",
        selfNames: [String] = [],
        source: ChatSource = .clipboardPaste
    ) throws -> ChatSessionDraft {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        // If user copied JSON/WeFlow payload directly to clipboard, parse as JSON first.
        if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
           let data = trimmed.data(using: .utf8),
           let jsonDraft = try? parseJSONBytes(data, fallbackTitle: fallbackTitle, selfNames: selfNames, source: source)
        {
            return jsonDraft
        }

        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        let selfSet = buildSelfSet(selfNames)
        var detectedTitle = ""
        var detectedGroup: Bool? = nil
        var currentDatePrefix = ""

        struct RawMsg {
            var sender: String
            var timeLabel: String?
            var bodyLines: [String]
        }

        var parsed: [RawMsg] = []
        var active: RawMsg? = nil

        func flushActive() {
            guard let item = active else { return }
            let joined = item.bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                var finalized = item
                finalized.bodyLines = [joined]
                parsed.append(finalized)
            }
            active = nil
        }

        func formatTime(dateStr: String?, timeStr: String) -> String {
            if let d = dateStr, !d.isEmpty {
                let normDate = d.replacingOccurrences(of: "/", with: "-")
                currentDatePrefix = normDate
                return "\(normDate) \(timeStr)"
            }
            return currentDatePrefix.isEmpty ? timeStr : "\(currentDatePrefix) \(timeStr)"
        }

        for rawLine in lines {
            let cleanLine = TextSanitizer.sanitize(rawLine, as: .body)
            if cleanLine.isEmpty {
                if active != nil && !(active?.bodyLines.isEmpty ?? true) {
                    active?.bodyLines.append("")
                }
                continue
            }

            if parsed.isEmpty && active == nil {
                if let g = captureGroups(Self.mergedGroupHeaderRE, in: cleanLine), g.count >= 2 {
                    detectedTitle = g[1].trimmingCharacters(in: .whitespaces)
                    detectedGroup = true
                    continue
                }
                if let dm = captureGroups(Self.mergedDMHeaderRE, in: cleanLine), dm.count >= 3 {
                    detectedTitle = "\(dm[1].trimmingCharacters(in: .whitespaces))_\(dm[2].trimmingCharacters(in: .whitespaces))"
                    detectedGroup = false
                    continue
                }
            }

            if let dd = captureGroups(Self.dateDividerRE, in: cleanLine), dd.count >= 4 {
                flushActive()
                let y = dd[1]
                let m = String(format: "%02d", Int(dd[2]) ?? 1)
                let d = String(format: "%02d", Int(dd[3]) ?? 1)
                currentDatePrefix = "\(y)-\(m)-\(d)"
                continue
            }

            if let wf = captureGroups(Self.weflowTxtHeaderRE, in: cleanLine), wf.count >= 4 {
                flushActive()
                active = RawMsg(
                    sender: wf[3].trimmingCharacters(in: .whitespaces),
                    timeLabel: formatTime(dateStr: wf[1], timeStr: wf[2]),
                    bodyLines: []
                )
                continue
            }

            if let tsInline = captureGroups(Self.inlineTsFirstRE, in: cleanLine), tsInline.count >= 5 {
                flushActive()
                let body = tsInline[4].trimmingCharacters(in: .whitespaces)
                active = RawMsg(
                    sender: tsInline[3].trimmingCharacters(in: .whitespaces),
                    timeLabel: formatTime(dateStr: tsInline[1].isEmpty ? nil : tsInline[1], timeStr: tsInline[2]),
                    bodyLines: body.isEmpty ? [] : [body]
                )
                continue
            }

            if let senderInline = captureGroups(Self.inlineSenderFirstRE, in: cleanLine), senderInline.count >= 5 {
                flushActive()
                active = RawMsg(
                    sender: senderInline[1].trimmingCharacters(in: .whitespaces),
                    timeLabel: formatTime(dateStr: senderInline[2], timeStr: senderInline[3]),
                    bodyLines: [senderInline[4].trimmingCharacters(in: .whitespaces)]
                )
                continue
            }

            if let hdr = captureGroups(Self.senderFirstHeaderRE, in: cleanLine), hdr.count >= 4 {
                flushActive()
                active = RawMsg(
                    sender: hdr[1].trimmingCharacters(in: .whitespaces),
                    timeLabel: formatTime(dateStr: hdr[2].isEmpty ? nil : hdr[2], timeStr: hdr[3]),
                    bodyLines: []
                )
                continue
            }

            if active != nil {
                active?.bodyLines.append(rawLine.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression))
            }
        }
        flushActive()

        var messages: [ChatMessage] = []
        for item in parsed {
            let rawBody = item.bodyLines.joined(separator: "\n")
            let cleaned = cleanMessagePayload(rawBody)
            guard !cleaned.isEmpty, !TextSanitizer.isSystemOrStickerNoise(cleaned) else { continue }
            var finalText = cleaned
            var quoteText: String? = nil
            if let q = captureGroups(Self.quoteBlockRE, in: cleaned), q.count >= 3 {
                quoteText = q[1].trimmingCharacters(in: .whitespacesAndNewlines)
                let reply = q[2].trimmingCharacters(in: .whitespacesAndNewlines)
                if let qt = quoteText, !reply.isEmpty {
                    finalText = "[回复「\(String(qt.prefix(180)))」] \(reply)"
                }
            }
            let isSelf = selfSet.contains(item.sender.lowercased())
            messages.append(
                ChatMessage(
                    sender: isSelf ? "我" : item.sender,
                    side: isSelf ? .selfUser : .peer,
                    text: finalText,
                    timeLabel: item.timeLabel,
                    quoteText: quoteText,
                    sharedURL: TextSanitizer.extractFirstURL(from: finalText)
                )
            )
        }

        // Graceful fallback: if user copied plain lines without timestamps (e.g., single message or "张三: 内容"), still parse them cleanly.
        if messages.isEmpty {
            let simpleColonRE = try! NSRegularExpression(pattern: #"^([^\n:：]{1,32}?)\s*[:：]\s*(.+)$"#)
            for rawLine in lines {
                let line = TextSanitizer.sanitize(rawLine, as: .body)
                guard !line.isEmpty, !TextSanitizer.isSystemOrStickerNoise(line) else { continue }
                if let m = captureGroups(simpleColonRE, in: line), m.count >= 3,
                   !m[1].lowercased().hasPrefix("http") {
                    let sender = m[1].trimmingCharacters(in: .whitespaces)
                    let isSelf = selfSet.contains(sender.lowercased())
                    let body = cleanMessagePayload(m[2])
                    guard !body.isEmpty else { continue }
                    messages.append(
                        ChatMessage(
                            sender: isSelf ? "我" : sender,
                            side: isSelf ? .selfUser : .peer,
                            text: body,
                            sharedURL: TextSanitizer.extractFirstURL(from: body)
                        )
                    )
                }
            }
        }

        guard !messages.isEmpty else { throw ParseError.noMessagesFound }

        let finalTitle = TextSanitizer.displayTitle(detectedTitle.isEmpty ? fallbackTitle : detectedTitle)
        let distinctSenders = Set(messages.map { $0.sender.lowercased() })
        let isGroup = detectedGroup ?? (distinctSenders.count >= 3)

        return ChatSessionDraft(
            title: finalTitle.isEmpty ? fallbackTitle : finalTitle,
            isGroup: isGroup,
            source: source,
            messages: messages
        )
    }

    // MARK: - Multi-Format File Import

    public func parseFiles(at urls: [URL], selfNames: [String] = []) throws -> [ChatSessionDraft] {
        var results: [ChatSessionDraft] = []
        for url in urls {
            let drafts = try parseFile(at: url, selfNames: selfNames)
            results.append(contentsOf: drafts)
        }
        guard !results.isEmpty else { throw ParseError.noMessagesFound }
        return results
    }

    public func parseFile(at url: URL, selfNames: [String] = []) throws -> [ChatSessionDraft] {
        // Resolve symlinks BEFORE checking file type and size so symlinked multi-GB targets cannot bypass limits.
        let resolvedURL = url.resolvingSymlinksInPath()
        let values = try resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw ParseError.unsupportedFormat("非普通文件")
        }
        let size = Int64(values.fileSize ?? 0)
        if size > Self.maxSingleFileBytes {
            throw ParseError.fileTooLarge(Self.maxSingleFileBytes / (1024 * 1024))
        }

        let ext = resolvedURL.pathExtension.lowercased()
        if ext == "zip" {
            return try parseZipArchive(at: resolvedURL, selfNames: selfNames)
        }

        let data = try Data(contentsOf: resolvedURL)
        let stem = url.deletingPathExtension().lastPathComponent
        switch ext {
        case "json":
            return [try parseJSONBytes(data, fallbackTitle: stem, selfNames: selfNames, source: .fileImport)]
        case "jsonl", "ndjson":
            return [try parseJSONLBytes(data, fallbackTitle: stem, selfNames: selfNames, source: .fileImport)]
        case "csv":
            return [try parseCSVBytes(data, fallbackTitle: stem, selfNames: selfNames)]
        case "html", "htm":
            return [try parseHTMLBytes(data, fallbackTitle: stem, selfNames: selfNames)]
        case "txt", "md", "log", "":
            let text = Self.decodeBytes(data)
            return [try parsePastedText(text, fallbackTitle: stem, selfNames: selfNames, source: .fileImport)]
        default:
            throw ParseError.unsupportedFormat(".\(ext)")
        }
    }

    // MARK: - JSON / WeFlow / ChatLab / JSONL

    private func parseJSONBytes(
        _ data: Data,
        fallbackTitle: String,
        selfNames: [String],
        source: ChatSource
    ) throws -> ChatSessionDraft {
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        let selfSet = buildSelfSet(selfNames)

        if let dict = obj as? [String: Any] {
            // 1. ChatLab format
            if dict["chatlab"] != nil || (dict["meta"] is [String: Any] && dict["messages"] is [[String: Any]]) {
                return try parseChatLabDict(dict, fallbackTitle: fallbackTitle, selfSet: selfSet, source: source)
            }
            // 2. WeFlow native JSON (`session` + `messages`)
            if let messages = dict["messages"] as? [[String: Any]] {
                let session = dict["session"] as? [String: Any]
                let title = firstNonEmpty([
                    session?["displayName"] as? String,
                    session?["remark"] as? String,
                    session?["nickName"] as? String,
                    session?["name"] as? String,
                    dict["sessionName"] as? String,
                    dict["title"] as? String,
                    dict["name"] as? String,
                ]) ?? fallbackTitle
                let sessionID = firstNonEmpty([
                    session?["accountId"] as? String,
                    session?["wxid"] as? String,
                    dict["sessionId"] as? String,
                ]) ?? ""
                let typeStr = (session?["type"] as? String ?? dict["type"] as? String ?? "").lowercased()
                let isGroup = typeStr.contains("group") || sessionID.contains("@chatroom")

                let parsed = parseMessageDictArray(messages, selfSet: selfSet, fallbackSender: title)
                guard !parsed.isEmpty else { throw ParseError.noMessagesFound }
                return ChatSessionDraft(
                    title: TextSanitizer.displayTitle(title),
                    isGroup: isGroup || Set(parsed.map { $0.sender.lowercased() }).count >= 3,
                    source: source,
                    messages: parsed
                )
            }
        }

        if let array = obj as? [[String: Any]] {
            let parsed = parseMessageDictArray(array, selfSet: selfSet, fallbackSender: fallbackTitle)
            guard !parsed.isEmpty else { throw ParseError.noMessagesFound }
            return ChatSessionDraft(
                title: TextSanitizer.displayTitle(fallbackTitle),
                isGroup: Set(parsed.map { $0.sender.lowercased() }).count >= 3,
                source: source,
                messages: parsed
            )
        }

        throw ParseError.noMessagesFound
    }

    private func parseChatLabDict(
        _ dict: [String: Any],
        fallbackTitle: String,
        selfSet: Set<String>,
        source: ChatSource
    ) throws -> ChatSessionDraft {
        let meta = dict["meta"] as? [String: Any] ?? [:]
        let sid = firstNonEmpty([
            meta["groupId"] as? String,
            meta["sessionId"] as? String,
            meta["id"] as? String,
        ]) ?? ""
        let title = firstNonEmpty([
            meta["name"] as? String,
            sid,
        ]) ?? fallbackTitle
        let isGroup = (meta["type"] as? String)?.lowercased() == "group" || sid.contains("@chatroom")

        var members: [String: (name: String, isSelf: Bool)] = [:]
        if let rawMembers = dict["members"] as? [[String: Any]] {
            for m in rawMembers {
                guard let pid = firstNonEmpty([m["platformId"] as? String, m["id"] as? String]) else { continue }
                let dname = firstNonEmpty([
                    m["groupNickname"] as? String,
                    m["remark"] as? String,
                    m["accountName"] as? String,
                ]) ?? pid
                let isSelf = boolValue(m["isSelf"]) || boolValue(m["isMe"])
                members[pid] = (dname, isSelf)
            }
        }

        let rawMsgs = dict["messages"] as? [[String: Any]] ?? []
        var messages: [ChatMessage] = []
        for msg in rawMsgs {
            if let mtypeInt = msg["type"] as? Int, [5, 80, 99].contains(mtypeInt) { continue }
            if let mtypeStr = msg["type"] as? String, ["system", "recall", "sticker"].contains(mtypeStr.lowercased()) { continue }

            let senderKey = firstNonEmpty([msg["sender"] as? String, msg["senderId"] as? String]) ?? ""
            let mem = members[senderKey]
            let senderName = firstNonEmpty([
                msg["accountName"] as? String,
                msg["senderName"] as? String,
                mem?.name,
                senderKey,
            ]) ?? "未知"
            let isSelf = boolValue(msg["isSelf"]) || (mem?.isSelf ?? false) || selfSet.contains(senderName.lowercased())
            guard let built = extractRichMessage(msg, senderName: senderName, isSelf: isSelf) else { continue }
            messages.append(built)
        }

        guard !messages.isEmpty else { throw ParseError.noMessagesFound }
        return ChatSessionDraft(
            title: TextSanitizer.displayTitle(title),
            isGroup: isGroup || Set(messages.map { $0.sender.lowercased() }).count >= 3,
            source: source,
            messages: messages
        )
    }

    private func parseJSONLBytes(
        _ data: Data,
        fallbackTitle: String,
        selfNames: [String],
        source: ChatSource
    ) throws -> ChatSessionDraft {
        let text = Self.decodeBytes(data)
        let selfSet = buildSelfSet(selfNames)
        var title = fallbackTitle
        var isGroup = false
        var members: [String: (name: String, isSelf: Bool)] = [:]
        var rawMsgs: [[String: Any]] = []

        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let lineData = line.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { continue }
            let rowType = (dict["type"] as? String ?? dict["recordType"] as? String ?? "").lowercased()
            if rowType == "meta", let meta = dict["meta"] as? [String: Any] ?? (dict["name"] != nil ? dict : nil) {
                if let n = meta["name"] as? String, !n.isEmpty { title = n }
                if (meta["type"] as? String)?.lowercased() == "group" { isGroup = true }
                continue
            }
            if rowType == "member" {
                let pid = firstNonEmpty([dict["platformId"] as? String, dict["id"] as? String]) ?? ""
                if !pid.isEmpty {
                    let name = firstNonEmpty([dict["groupNickname"] as? String, dict["remark"] as? String, dict["accountName"] as? String]) ?? pid
                    members[pid] = (name, boolValue(dict["isSelf"]) || boolValue(dict["isMe"]))
                }
                continue
            }
            rawMsgs.append(dict)
        }

        var messages: [ChatMessage] = []
        for msg in rawMsgs {
            if let mtypeInt = msg["type"] as? Int, [5, 80, 99].contains(mtypeInt) { continue }
            if let mtypeStr = (msg["type"] as? String ?? msg["msgType"] as? String)?.lowercased(),
               ["system", "recall", "revokemsg", "pat", "sticker"].contains(mtypeStr) {
                continue
            }
            let key = firstNonEmpty([msg["sender"] as? String, msg["senderId"] as? String]) ?? ""
            let mem = members[key]
            let sender = firstNonEmpty([
                msg["senderName"] as? String,
                msg["accountName"] as? String,
                msg["actor"] as? String,
                msg["from"] as? String,
                mem?.name,
                key,
            ]) ?? "未知"
            let isSelf = boolValue(msg["isSelf"]) || boolValue(msg["isSender"]) || (mem?.isSelf ?? false) || selfSet.contains(sender.lowercased())
            if let built = extractRichMessage(msg, senderName: sender, isSelf: isSelf) {
                messages.append(built)
            }
        }
        guard !messages.isEmpty else { throw ParseError.noMessagesFound }
        return ChatSessionDraft(
            title: TextSanitizer.displayTitle(title),
            isGroup: isGroup || Set(messages.map { $0.sender.lowercased() }).count >= 3,
            source: source,
            messages: messages
        )
    }

    private func parseMessageDictArray(
        _ array: [[String: Any]],
        selfSet: Set<String>,
        fallbackSender: String
    ) -> [ChatMessage] {
        var out: [ChatMessage] = []
        for msg in array {
            if let mtype = (msg["type"] as? String ?? msg["msgType"] as? String)?.lowercased(),
               ["system", "recall", "revokemsg", "pat", "sticker"].contains(mtype) {
                continue
            }
            let sender = firstNonEmpty([
                msg["senderName"] as? String,
                msg["accountName"] as? String,
                msg["sender"] as? String,
                msg["actor"] as? String,
                msg["from"] as? String,
                msg["nickName"] as? String,
            ]) ?? fallbackSender
            let isSelf = boolValue(msg["isSelf"])
                || boolValue(msg["isMe"])
                || ((msg["isSender"] as? Int) == 1)
                || selfSet.contains(sender.lowercased())
            if let built = extractRichMessage(msg, senderName: sender, isSelf: isSelf) {
                out.append(built)
            }
        }
        return out
    }

    private func extractRichMessage(
        _ msg: [String: Any],
        senderName: String,
        isSelf: Bool
    ) -> ChatMessage? {
        let rawContent = firstNonEmpty([
            msg["content"] as? String,
            msg["text"] as? String,
            msg["message"] as? String,
            msg["body"] as? String,
        ]) ?? ""
        var baseText = cleanMessagePayload(rawContent)

        // Voice transcription
        if let transcript = firstNonEmpty([
            msg["transcript"] as? String,
            msg["voiceText"] as? String,
            msg["asrText"] as? String,
            msg["transcription"] as? String,
        ]), baseText.isEmpty || baseText == "[语音]" || baseText == "[Voice]" {
            baseText = "[语音转写] \(transcript)"
        }

        // Shared link / AppMsg card
        let linkCard = msg["linkCard"] as? [String: Any]
        let explicitURL = firstNonEmpty([
            msg["url"] as? String,
            msg["linkUrl"] as? String,
            msg["link"] as? String,
            linkCard?["url"] as? String,
        ])
        let linkTitle = firstNonEmpty([
            msg["title"] as? String,
            msg["linkTitle"] as? String,
            linkCard?["title"] as? String,
        ])
        let linkDesc = firstNonEmpty([
            msg["description"] as? String,
            msg["des"] as? String,
            linkCard?["description"] as? String,
        ])
        if let url = explicitURL, baseText.isEmpty || baseText == "[链接]" || baseText == "[卡片]" {
            let parts = [
                linkTitle.map { "[分享链接] \($0)" } ?? "[分享链接]",
                linkDesc,
                url,
            ].compactMap { $0 }.filter { !$0.isEmpty }
            baseText = parts.joined(separator: "\n")
        } else if let url = explicitURL, !baseText.isEmpty, !baseText.contains(url) {
            baseText += "\n\(url)"
        }

        // File attachment name
        if let fileName = firstNonEmpty([msg["fileName"] as? String, msg["filename"] as? String]),
           baseText.isEmpty || baseText == "[文件]" || baseText == "[File]" {
            baseText = "[文件] \(fileName)"
        }

        // Location POI
        if let poi = firstNonEmpty([msg["locationPoiname"] as? String, msg["locationLabel"] as? String]),
           baseText.isEmpty || baseText == "[位置]" || baseText == "[Location]" {
            baseText = "[位置] \(poi)"
        }

        // Quote / Reply
        var quoteText: String? = nil
        if let refer = msg["referMsg"] as? [String: Any] ?? msg["quotedMessage"] as? [String: Any] {
            let qs = firstNonEmpty([refer["senderName"] as? String, refer["sender"] as? String, refer["displayName"] as? String])
            let qb = cleanMessagePayload(firstNonEmpty([refer["content"] as? String, refer["text"] as? String]) ?? "")
            if !qb.isEmpty {
                quoteText = qs.map { "\($0): \(qb)" } ?? qb
            }
        } else if let qsRaw = firstNonEmpty([msg["quotedContent"] as? String, msg["quoteContent"] as? String, msg["quotedText"] as? String]) {
            let qb = cleanMessagePayload(qsRaw)
            let qs = firstNonEmpty([msg["quotedSender"] as? String])
            if !qb.isEmpty {
                quoteText = qs.map { "\($0): \(qb)" } ?? qb
            }
        }
        if let q = quoteText, !baseText.isEmpty, !baseText.contains(q) {
            baseText = "[回复「\(String(q.prefix(180)))」] \(baseText)"
        }

        baseText = baseText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseText.isEmpty, !TextSanitizer.isSystemOrStickerNoise(baseText) else { return nil }

        let tsMs = parseTimestampMs(msg["timestamp"] ?? msg["createTime"] ?? msg["time"] ?? msg["formattedTime"])
        let timeLabel: String?
        if let ms = tsMs {
            timeLabel = Self.displayTimeFormatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
        } else if let str = firstNonEmpty([msg["formattedTime"] as? String, msg["time"] as? String, msg["createTime"] as? String]) {
            timeLabel = str
        } else {
            timeLabel = nil
        }

        let platformID = firstNonEmpty([
            stringValue(msg["serverId"]),
            stringValue(msg["msgSvrId"]),
            stringValue(msg["platformMessageId"]),
        ])

        return ChatMessage(
            id: platformID.map { "srv_\($0)" },
            sender: isSelf ? "我" : TextSanitizer.sanitize(senderName, as: .title),
            side: isSelf ? .selfUser : .peer,
            text: baseText,
            timestampMs: tsMs,
            timeLabel: timeLabel,
            quoteText: quoteText,
            sharedURL: explicitURL ?? TextSanitizer.extractFirstURL(from: baseText)
        )
    }

    // MARK: - CSV Parser (RFC 4180)

    private func parseCSVBytes(_ data: Data, fallbackTitle: String, selfNames: [String]) throws -> ChatSessionDraft {
        let text = Self.decodeBytes(data)
        let rows = parseCSVRows(text)
        guard rows.count >= 2 else { throw ParseError.noMessagesFound }
        let headers = rows[0].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        func colIndex(_ candidates: [String]) -> Int? {
            for c in candidates {
                if let idx = headers.firstIndex(where: { $0 == c || $0.contains(c) }) {
                    return idx
                }
            }
            return nil
        }

        let senderIdx = colIndex(["sendername", "sender", "nick", "发送者", "昵称", "发言人", "姓名"])
        let textIdx = colIndex(["content", "text", "message", "msg", "内容", "消息", "正文"])
        let timeIdx = colIndex(["createtime", "timestamp", "time", "strtime", "时间", "日期"])
        let selfIdx = colIndex(["isself", "issender", "是否自己", "本人"])
        let sessionIdx = colIndex(["sessionname", "talker", "会话", "群聊"])

        guard let textIdx else { throw ParseError.noMessagesFound }
        let selfSet = buildSelfSet(selfNames)
        var detectedTitle = fallbackTitle
        var messages: [ChatMessage] = []

        for row in rows.dropFirst() {
            guard textIdx < row.count else { continue }
            let rawBody = row[textIdx]
            let body = cleanMessagePayload(rawBody)
            guard !body.isEmpty, !TextSanitizer.isSystemOrStickerNoise(body) else { continue }

            let sender = (senderIdx.flatMap { $0 < row.count ? row[$0] : nil } ?? "对方")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let timeVal = timeIdx.flatMap { $0 < row.count ? row[$0] : nil }?.trimmingCharacters(in: .whitespacesAndNewlines)
            let selfFlag = selfIdx.flatMap { $0 < row.count ? row[$0] : nil }?.lowercased() ?? ""
            let isSelf = ["1", "true", "yes", "是", "self"].contains(selfFlag) || selfSet.contains(sender.lowercased())
            if let sIdx = sessionIdx, sIdx < row.count {
                let candidate = row[sIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty && detectedTitle == fallbackTitle {
                    detectedTitle = candidate
                }
            }

            let tsMs = parseTimestampMs(timeVal)
            let label = tsMs.map { Self.displayTimeFormatter.string(from: Date(timeIntervalSince1970: Double($0) / 1000.0)) } ?? timeVal

            messages.append(
                ChatMessage(
                    sender: isSelf ? "我" : (sender.isEmpty ? "对方" : sender),
                    side: isSelf ? .selfUser : .peer,
                    text: body,
                    timestampMs: tsMs,
                    timeLabel: (label?.isEmpty == false) ? label : nil,
                    sharedURL: TextSanitizer.extractFirstURL(from: body)
                )
            )
        }

        guard !messages.isEmpty else { throw ParseError.noMessagesFound }
        return ChatSessionDraft(
            title: TextSanitizer.displayTitle(detectedTitle),
            isGroup: Set(messages.map { $0.sender.lowercased() }).count >= 3,
            source: .fileImport,
            messages: messages
        )
    }

    private func parseCSVRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else {
                if ch == "\"" && field.isEmpty {
                    inQuotes = true
                } else if ch == "," {
                    row.append(field)
                    field = ""
                } else if ch == "\n" {
                    row.append(field)
                    if row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        rows.append(row)
                    }
                    row = []
                    field = ""
                } else {
                    field.append(ch)
                }
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            if row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                rows.append(row)
            }
        }
        return rows
    }

    // MARK: - HTML Export Parser

    private func parseHTMLBytes(_ data: Data, fallbackTitle: String, selfNames: [String]) throws -> ChatSessionDraft {
        var html = Self.decodeBytes(data)
        var title = fallbackTitle
        if let titleRE = try? NSRegularExpression(pattern: #"<title[^>]*>([\s\S]*?)</title>"#, options: [.caseInsensitive]),
           let groups = captureGroups(titleRE, in: html), groups.count >= 2 {
            let extracted = TextSanitizer.displayTitle(TextSanitizer.decodeEntities(groups[1]))
            if !extracted.isEmpty { title = extracted }
        }
        // Strip script/style/svg blocks before stripping tags.
        html = html.replacingOccurrences(of: #"(?is)<(script|style|noscript|svg|template)\b[^>]*>[\s\S]*?</\1>"#, with: "", options: .regularExpression)
        html = html.replacingOccurrences(of: #"(?i)<(?:br\s*/?|/p|/div|/li|/tr|/h[1-6])>"#, with: "\n", options: .regularExpression)
        html = html.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        let plain = TextSanitizer.decodeEntities(html)
        return try parsePastedText(plain, fallbackTitle: title, selfNames: selfNames, source: .fileImport)
    }

    // MARK: - Zip-Slip & Zip-Bomb Safe ZIP Archive Import

    private func parseZipArchive(at url: URL, selfNames: [String]) throws -> [ChatSessionDraft] {
        let fm = FileManager.default
        let stageRoot = fm.temporaryDirectory.appendingPathComponent("wfa-zip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stageRoot) }

        // Stage archive under a clean glob-free filename so filenames like `聊天[2026].zip` never trigger Info-ZIP wildcards.
        let stagedArchive = stageRoot.appendingPathComponent("archive.zip")
        try fm.copyItem(at: url, to: stagedArchive)

        // 1. Inspect every entry strictly before extracting.
        let rawPaths = try runProcess("/usr/bin/unzip", args: ["-Z1", stagedArchive.path])
        let detailOut = try runProcess("/usr/bin/unzip", args: ["-Z", "-l", stagedArchive.path])

        let totalRE = try! NSRegularExpression(pattern: #"(\d+)\s+bytes\s+uncompressed"#)
        var parsedTotalBytes: Int64? = nil
        for line in detailOut.split(separator: "\n").map(String.init) {
            if line.hasPrefix("l") {
                throw ParseError.unsafeArchive("压缩包含符号链接条目，已拒绝解压")
            }
            if let g = captureGroups(totalRE, in: line), g.count >= 2, let bytes = Int64(g[1]) {
                parsedTotalBytes = bytes
            }
        }
        guard let totalBytes = parsedTotalBytes else {
            throw ParseError.unsafeArchive("无法校验压缩包解压总大小")
        }
        if totalBytes > Self.maxZipUncompressedBytes {
            throw ParseError.unsafeArchive("解压总大小超过 100 MB 安全上限")
        }

        let entries = rawPaths
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
            .filter { !$0.isEmpty }
        if entries.count > Self.maxZipEntries * 3 {
            throw ParseError.unsafeArchive("压缩包内条目总数过多")
        }

        var safeEntries: [String] = []
        let supportedExts: Set<String> = ["json", "jsonl", "ndjson", "csv", "txt", "md", "html", "htm"]

        for name in entries {
            if name.hasPrefix("/") || name.contains("\\") || name.split(separator: "/").contains("..") {
                throw ParseError.unsafeArchive("检测到非法路径遍历条目：\(name)")
            }
            if name.hasSuffix("/") || name.hasPrefix("__MACOSX/") || URL(fileURLWithPath: name).lastPathComponent.hasPrefix("._") {
                continue
            }
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            if supportedExts.contains(ext) {
                safeEntries.append(name)
                if safeEntries.count > Self.maxZipEntries {
                    throw ParseError.unsafeArchive("压缩包内可导入文件数量超过 \(Self.maxZipEntries) 上限")
                }
            }
        }

        guard !safeEntries.isEmpty else { throw ParseError.noMessagesFound }

        // 2. Extract into isolated subdirectory, then verify actual on-disk bytes (defends against spoofed central-dir headers).
        let extractDir = stageRoot.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = try runProcess("/usr/bin/unzip", args: ["-qq", "-o", stagedArchive.path, "-d", extractDir.path])

        let canonicalRoot = extractDir.resolvingSymlinksInPath().path
        var actualBytes: Int64 = 0
        if let enumerator = fm.enumerator(
            at: extractDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        ) {
            for case let fileURL as URL in enumerator {
                let vals = try fileURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
                if vals.isSymbolicLink == true {
                    throw ParseError.unsafeArchive("解压后检测到非法符号链接")
                }
                if vals.isRegularFile == true {
                    actualBytes += Int64(vals.fileSize ?? 0)
                    if actualBytes > Self.maxZipUncompressedBytes {
                        throw ParseError.unsafeArchive("实际解压大小超过 100 MB 安全上限")
                    }
                }
            }
        }

        var drafts: [ChatSessionDraft] = []
        for entry in safeEntries {
            let candidate = extractDir.appendingPathComponent(entry)
            guard let attrs = try? fm.attributesOfItem(atPath: candidate.path),
                  attrs[.type] as? FileAttributeType == .typeRegular else {
                continue
            }
            let resolved = candidate.resolvingSymlinksInPath().path
            guard resolved.hasPrefix(canonicalRoot + "/") else {
                throw ParseError.unsafeArchive("解压路径越界：\(entry)")
            }
            if let parsed = try? parseFile(at: candidate, selfNames: selfNames) {
                drafts.append(contentsOf: parsed)
            }
        }

        guard !drafts.isEmpty else { throw ParseError.noMessagesFound }
        return drafts
    }

    private func runProcess(_ launchPath: String, args: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardOutput = stdout
        proc.standardError = stderr
        try proc.run()

        // Drain stdout & stderr concurrently BEFORE waitUntilExit() to prevent >64KB pipe-buffer deadlocks!
        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = stdout.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = stderr.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.wait()
        proc.waitUntilExit()

        if proc.terminationStatus != 0 {
            let errText = String(decoding: errData, as: UTF8.self)
            throw ParseError.unsafeArchive("无法读取压缩包：\(errText.prefix(120))")
        }
        return String(decoding: outData, as: UTF8.self)
    }

    // MARK: - XML Envelope / AppMsg Payload Cleaning

    private static let anchoredXMLEnvelopeRE = try! NSRegularExpression(
        pattern: #"^(?:[\w.@-]+:[ \t]*\n\s*)?(?:<\?xml\b[^>]*\?>\s*)?(?:<!\s*(?:DOCTYPE|ENTITY)\b[\s\S]*?)?(<(?:[\w.-]+:)?(sysmsg|revokemsg|pat|appmsg|msg)(?:\s*/>|\s*>[\s\S]*</(?:[\w.-]+:)?\2\s*>|\s+[\w:.-]+\s*=[\s\S]*|\s*>\s*<(?:[\w.-]+:)?(?:appmsg|sysmsg|revokemsg|pat|title|des|url|img|voicemsg|videomsg|emoji)\b[\s\S]*))$"#,
        options: [.caseInsensitive]
    )

    public func cleanMessagePayload(_ rawText: String) -> String {
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "" }

        // Check anchored WeChat XML envelopes BEFORE entity decoding so developer prose (`git commit -m <msg>`, `&lt;msg&gt;`, `<!DOCTYPE html>`) is never wiped!
        if let groups = captureGroups(Self.anchoredXMLEnvelopeRE, in: normalized), groups.count >= 3 {
            let xmlBody = groups[1]
            let rootTag = groups[2].lowercased()
            if normalized.range(of: #"(?i)<!\s*(?:DOCTYPE|ENTITY)\b"#, options: .regularExpression) != nil {
                return ""
            }
            if ["sysmsg", "revokemsg", "pat"].contains(rootTag) {
                return ""
            }
            if rootTag == "appmsg" || rootTag == "msg" {
                let title = extractXMLTag("title", from: xmlBody)
                let des = extractXMLTag("des", from: xmlBody)
                let url = extractXMLTag("url", from: xmlBody)
                let fields = [title, des, url].compactMap { $0 }.filter { !$0.isEmpty }
                return fields.joined(separator: "\n")
            }
        }

        return TextSanitizer.sanitize(normalized, as: .body)
    }

    private func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let re = try? NSRegularExpression(
            pattern: "(?is)<\(tag)\\b[^>]*>(?:<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>|([\\s\\S]*?))</\(tag)>"
        ),
            let groups = captureGroups(re, in: xml) else {
            return nil
        }
        let raw = groups.count >= 2 && !groups[1].isEmpty ? groups[1] : (groups.count >= 3 ? groups[2] : "")
        // Reject unescaped raw nested XML tags BEFORE decoding entities so escaped text like `&lt;script&gt;` stays safe text.
        if raw.range(of: #"<[/!?a-zA-Z][^>]*>"#, options: .regularExpression) != nil {
            return nil
        }
        let cleaned = TextSanitizer.sanitize(raw, as: tag == "title" ? .title : .body)
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: - Helpers

    private func buildSelfSet(_ names: [String]) -> Set<String> {
        var set: Set<String> = ["我", "me", "self"]
        for n in names {
            let trimmed = n.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty { set.insert(trimmed) }
        }
        return set
    }

    private func firstNonEmpty(_ candidates: [String?]) -> String? {
        for c in candidates {
            if let v = c?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                return v
            }
        }
        return nil
    }

    private func stringValue(_ raw: Any?) -> String? {
        if let s = raw as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private func boolValue(_ raw: Any?) -> Bool {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.intValue != 0 }
        if let s = raw as? String { return ["true", "1", "yes"].contains(s.lowercased()) }
        return false
    }

    private func parseTimestampMs(_ raw: Any?) -> Int64? {
        if let n = raw as? NSNumber {
            let val = n.int64Value
            if val <= 0 { return nil }
            return val < 10_000_000_000 ? val * 1000 : val
        }
        guard let str = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty else {
            return nil
        }
        if let intVal = Int64(str), intVal > 0 {
            return intVal < 10_000_000_000 ? intVal * 1000 : intVal
        }
        return Self.tsFormatterLock.withLock {
            for df in Self.cachedDateFormatters {
                if let d = df.date(from: str) {
                    return Int64(d.timeIntervalSince1970 * 1000.0)
                }
            }
            if let d = Self.cachedISOFormatter.date(from: str) {
                return Int64(d.timeIntervalSince1970 * 1000.0)
            }
            return nil
        }
    }

    private func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length))
    }

    private func captureGroups(_ regex: NSRegularExpression, in text: String) -> [String]? {
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        var out: [String] = []
        for idx in 0..<match.numberOfRanges {
            let r = match.range(at: idx)
            if r.location != NSNotFound {
                out.append(ns.substring(with: r))
            } else {
                out.append("")
            }
        }
        return out
    }
}
