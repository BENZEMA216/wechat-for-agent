import CryptoKit
import Foundation

/// Input-boundary text sanitizer and OCR noise filter ported from rawmemory-connector-wechat.
public enum TextSanitizer {
    public enum Field { case body, title, ocr, ocrTitle }

    private static let nonChatTitles: Set<String> = [
        "微信", "wechat", "搜索", "search", "聊天", "通讯录", "收藏", "朋友圈", "视频号",
        "看一看", "搜一搜", "小程序", "图片查看", "图片与视频", "文件预览", "设置", "偏好设置",
        "更多", "置顶", "折叠置顶聊天", "聊天记录", "订阅号消息", "服务通知", "微信团队",
        "腾讯新闻", "微信运动", "公众号", "微信当前窗口", "登录", "微信登录", "语音通话", "视频通话",
        "详情", "群聊的聊天记录", "合并转发的聊天记录", "收藏详情", "消息详情", "资料设置",
        "朋友权限", "发现", "文件", "图片", "视频", "链接", "音乐", "新建群聊", "选择联系人",
        "微信支付", "wechat pay",
        "moments", "channels", "mini program", "settings", "preferences", "favorites",
    ]
    private static let iconArtifactGlyphs = CharacterSet(charactersIn: "□▢◯⊕⊗✕×≡⋮⋯▸▾◂▴⊞⊡🔔🔕📌···…")
    private static let singleBoxGlyphs: Set<Character> = ["回", "口", "囗", "十", "一", "二", "三", "丨", "日", "目", "田"]

    public static let noiseMessageExact: Set<String> = [
        "[动画表情]", "[表情]", "[图片]", "[语音]", "[视频]",
        "[Sticker]", "[Photo]", "[Image]", "[Emoji]",
    ]

    public static let systemNoiseRegex = try! NSRegularExpression(
        pattern: #"^(?:.*撤回了一条消息(?:\s*重新编辑)?|你已添加了.*|以上是打招呼的内容|.*加入了群聊|.*邀请.*加入了群聊|.*拍了拍.*|以下为新消息)$"#
    )

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacing(#/&(amp|lt|gt|quot|apos|nbsp|#[0-9]{1,10}|#[xX][0-9a-fA-F]{1,8});/#) { match in
            switch match.1 {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos": return "'"
            case "nbsp": return "\u{A0}"
            default:
                let hex = match.1.hasPrefix("#x") || match.1.hasPrefix("#X")
                guard let value = UInt32(match.1.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                      let scalar = Unicode.Scalar(value) else { return "" }
                return String(scalar)
            }
        }
    }

    public static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Ignore join controls only when matching UI chrome placeholders, never in captured prose.
    public static func uiMarker(_ text: String) -> String {
        String(text.unicodeScalars.filter { !$0.properties.isJoinControl })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func sanitize(_ raw: String, as field: Field) -> String {
        var text = ""
        var keepMarks = false
        for scalar in decodeEntities(raw).unicodeScalars {
            if (field == .title || field == .ocrTitle) && scalar.properties.isWhitespace {
                text.append(field == .ocrTitle && Character(scalar).isNewline ? "\n" : " ")
                keepMarks = false
                continue
            }
            switch scalar.value {
            case 0...8, 11...31, 0x7F, 0xFFFD, 0xFEFF, 0x200B, 0x200E, 0x200F, 0x202A...0x202E,
                 0x2066...0x2069, 0xE000...0xF8FF:
                continue
            default: break
            }
            if scalar.properties.generalCategory == .nonspacingMark {
                if (field == .body || field == .title) && !keepMarks && !scalar.properties.isVariationSelector { continue }
            } else {
                keepMarks = scalar.properties.isAlphabetic && !scalar.properties.isIdeographic
            }
            text.unicodeScalars.append(scalar)
        }
        return field == .title ? singleLine(text) : text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func stripIconArtifacts(_ raw: String) -> String {
        let s = raw.precomposedStringWithCompatibilityMapping
        let stripped = s.unicodeScalars.filter { !iconArtifactGlyphs.contains($0) }.map(String.init).joined()
        return singleLine(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func displayTitle(_ raw: String) -> String {
        var s = stripIconArtifacts(raw)
        if let range = s.range(of: #"\s*[（(]\d+[）)]$"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalizeTitle(_ raw: String) -> String {
        var s = displayTitle(raw)
        s = s.replacingOccurrences(of: #"([\p{Han}])\s+([A-Za-z0-9])"#, with: "$1$2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([A-Za-z0-9])\s+([\p{Han}])"#, with: "$1$2", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isPlausibleChatTitle(_ raw: String, fromOCR: Bool = true) -> Bool {
        // Strip trailing WeChat group member count like " (2)" BEFORE symbol-ratio OCR quality check
        // so legitimate 1-CJK-char groups ("群 (2)", "家 (4)") are not rejected for having 2/4 = 50% parentheses.
        let rawWithoutCount = raw.replacingOccurrences(of: #"\s*[（(]\d+[）)]$"#, with: "", options: .regularExpression)
        if fromOCR && !OCRQuality.accepts(rawWithoutCount, title: true) { return false }
        let norm = normalizeTitle(raw)
        if norm.isEmpty || (fromOCR && norm != rawWithoutCount && !OCRQuality.accepts(norm, title: true)) { return false }
        let lower = norm.lowercased()
        if nonChatTitles.contains(lower) || norm.hasSuffix("的聊天记录") { return false }
        // Reject explicit URLs and OCR-typo URLs (scheme, missing colon, fullwidth colon, www., or domain+path),
        // while allowing legitimate bare-domain group/contact names like "rawmemory.app" or "AI.dev".
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") { return false }
        if lower.range(of: #"^(?:(?:h?tt?p[a-z0-9]{0,3}|htt[a-z0-9]{1,3})[:：]?//|[a-z0-9.-]+\.(?:com|cn|net|org|io|app|dev|ai|co)/)"#, options: .regularExpression) != nil {
            return false
        }
        if norm.range(
            of: #"^(?:(?:昨天|今天|前天|星期[一二三四五六日天]|周[一二三四五六日天]|\d{1,2}月\d{1,2}日|\d{4}年\d{1,2}月\d{1,2}日)\s*|(?:(?:\d{4}[/-])?\d{1,2}[/-]\d{1,2})\s+)?(?:上午|下午|晚上|凌晨|中午)?\s*\d{1,2}:\d{2}$"#,
            options: .regularExpression
        ) != nil {
            return false
        }
        // Reject standalone relative/calendar date dividers (no trailing HH:mm).
        if norm.range(
            of: #"^(?:昨天|今天|前天|yesterday|today|星期[一二三四五六日天]|周[一二三四五六日天]|\d{1,2}月\d{1,2}日|\d{4}年\d{1,2}月\d{1,2}日|\d{4}[/-]\d{1,2}[/-]\d{1,2})$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return false
        }
        let alphaNumOrCJK = norm.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || ($0.value >= 0x4E00 && $0.value <= 0x9FFF)
        }
        if alphaNumOrCJK.isEmpty { return false }
        if norm.count == 1 {
            guard let ch = norm.first else { return false }
            let isCJK = ch.unicodeScalars.allSatisfy { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            return isCJK && !singleBoxGlyphs.contains(ch)
        }
        if norm.count <= 4 {
            let boxChars = norm.filter { $0 == "回" || $0 == "口" || $0 == "囗" }
            if !boxChars.isEmpty {
                let realCJK = norm.unicodeScalars.filter {
                    ($0.value >= 0x4E00 && $0.value <= 0x9FFF) && $0.value != 0x56DE && $0.value != 0x53E3 && $0.value != 0x56D7
                }
                if realCJK.isEmpty { return false }
            }
        }
        return true
    }

    public static func isSystemOrStickerNoise(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if noiseMessageExact.contains(trimmed) { return true }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return systemNoiseRegex.firstMatch(in: trimmed, options: [], range: range) != nil
    }

    // Matches ASCII numbers with optional currency prefix ($/¥/€/£ or USD/RMB/CNY/HKD/EUR),
    // optional decimal fraction, and optional compound magnitude + currency suffix
    // (e.g. "1.5万元", "1.5万美元", "1500 USD", "RMB12000", "$1500", "1500w", "10%").
    private static let asciiNumericUnitTokenRegex = try! NSRegularExpression(
        pattern: #"(?:(?<![A-Za-z0-9.])(usd|rmb|cny|hkd|eur)\s*|([$¥€£])\s*|(?<![A-Za-z0-9.]))(-?\d+(?:,\d{3})*(?:\.\d+)?)(?:(%|‰)|\s*(?:(亿|万|千|百)\s*(元|块|毛|角|分|刀|美金|美元|港币|欧元|人民币|折)?|(元|块|毛|角|分|刀|美金|美元|港币|欧元|人民币|折|usd|rmb|cny|hkd|eur)|([kmbw])(?![A-Za-z0-9])))?"#,
        options: [.caseInsensitive]
    )
    private static let chineseNumeralTokenRegex = try! NSRegularExpression(
        pattern: #"([零〇一二两三四五六七八九十百千万亿]+(?:点[零〇一二两三四五六七八九十]+)?)(元|块|毛|角|分|刀|美金|美元|港币|欧元|人民币|折|倍|成)?"#
    )
    private static let chineseNumeralCharSet = Set<Character>("零〇一二两三四五六七八九十百千万亿")
    private static let leadingCurrencyScalars = Set<UnicodeScalar>("$¥€£".unicodeScalars)
    private static let numericUnitLeadingScalars = Set<UnicodeScalar>("%‰亿万千百元块毛角分刀折倍成美港欧人kmbwKMBW".unicodeScalars)
    private static let asciiCurrencyUnitPrefixes = ["usd", "rmb", "cny", "hkd", "eur"]

    private static func normalizeNumericWidth(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xFF10...0xFF19: // Fullwidth '０'...'９' -> '0'...'9'
                if let mapped = UnicodeScalar(scalar.value - 0xFF10 + 0x30) {
                    out.append(mapped)
                    continue
                }
            case 0xFF0E: // Fullwidth '．' -> '.'
                out.append(".")
                continue
            case 0xFF05: // Fullwidth '％' -> '%'
                out.append("%")
                continue
            case 0xFF0D: // Fullwidth '－' -> '-'
                out.append("-")
                continue
            case 0xFF0F: // Fullwidth '／' -> '/'
                out.append("/")
                continue
            case 0xFF1A: // Fullwidth '：' -> ':'
                out.append(":")
                continue
            case 0xFFE5: // Fullwidth '￥' -> '¥'
                out.append("¥")
                continue
            case 0xFF04: // Fullwidth '＄' -> '$'
                out.append("$")
                continue
            case 0xFFE1: // Fullwidth '￡' -> '£'
                out.append("£")
                continue
            default:
                break
            }
            out.append(scalar)
        }
        return String(out)
    }

    private static func isASCIIDigit(_ scalar: UnicodeScalar) -> Bool {
        scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func isASCIILetter(_ scalar: UnicodeScalar) -> Bool {
        (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }

    public static func normalizeForDedup(_ text: String) -> String {
        let cleaned = normalizeNumericWidth(sanitize(text, as: .body).lowercased())
        let scalars = Array(cleaned.unicodeScalars)
        var filtered = String.UnicodeScalarView()
        filtered.reserveCapacity(scalars.count)

        for i in scalars.indices {
            let scalar = scalars[i]
            if CharacterSet.alphanumerics.contains(scalar)
                || (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF)
                || (scalar.value >= 0x3040 && scalar.value <= 0x30FF)
            {
                filtered.append(scalar)
                continue
            }

            let prev: UnicodeScalar? = i > 0 ? scalars[i - 1] : nil
            let next: UnicodeScalar? = i + 1 < scalars.count ? scalars[i + 1] : nil

            // Preserve leading currency symbols immediately before a digit or "-digit" ("$1500" != "¥1500").
            if leadingCurrencyScalars.contains(scalar) {
                var j = i + 1
                while j < scalars.count && scalars[j].properties.isWhitespace { j += 1 }
                if j < scalars.count, isASCIIDigit(scalars[j])
                    || (scalars[j] == "-" && j + 1 < scalars.count && isASCIIDigit(scalars[j + 1]))
                {
                    filtered.append(scalar)
                    continue
                }
            }

            // Preserve decimal points, fractions, and ratios flanked by ASCII digits ("1.5万" != "15万", "1/2" != "12").
            if (scalar == "." || scalar == "/" || scalar == ":"),
               let p = prev, let n = next, isASCIIDigit(p), isASCIIDigit(n)
            {
                filtered.append(scalar)
                continue
            }

            // Preserve percent / permille signs immediately after an ASCII digit ("10%" != "10").
            if (scalar == "%" || scalar == "‰"), let p = prev, isASCIIDigit(p) {
                filtered.append(scalar)
                continue
            }

            // Preserve unary negative signs and numeric ranges ("-50" != "50", "10-20万" != "1020万")
            // without keeping hyphens inside prose identifiers like "chat-for-agent".
            if scalar == "-", let n = next, isASCIIDigit(n) {
                if let p = prev {
                    if !isASCIILetter(p) {
                        filtered.append(scalar)
                        continue
                    }
                } else {
                    filtered.append(scalar)
                    continue
                }
            }
        }

        let compact = String(filtered)
        return compact.isEmpty ? singleLine(cleaned) : compact
    }

    /// Extracts ordered semantic numeric / price / quantity tokens (ASCII decimals + currency/scale units
    /// and Chinese numeral quantities) so fuzzy / prefix merge paths never collapse distinct values
    /// such as "1.5万" vs "15万", "RMB12000" vs "RMB15000", "$1500" vs "¥1500", "1.5万元" vs "1.5万美元",
    /// "1500 USD" vs "1500 RMB", "十万" vs "百万", or "两万" vs "三万".
    public static func numericSemanticTokens(_ text: String) -> [String] {
        let normalized = normalizeNumericWidth(sanitize(text, as: .body).lowercased())
        guard !normalized.isEmpty else { return [] }
        let ns = normalized as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        var positioned: [(location: Int, token: String)] = []
        var asciiSpans: [NSRange] = []

        for match in asciiNumericUnitTokenRegex.matches(in: normalized, options: [], range: fullRange) {
            let numRange = match.range(at: 3)
            guard numRange.location != NSNotFound else { continue }
            var prefix = ""
            if match.range(at: 1).location != NSNotFound {
                prefix = ns.substring(with: match.range(at: 1))
            } else if match.range(at: 2).location != NSNotFound {
                prefix = ns.substring(with: match.range(at: 2))
            }
            let numStr = ns.substring(with: numRange).replacingOccurrences(of: ",", with: "")
            var unit = ""
            if match.range(at: 4).location != NSNotFound {
                unit = ns.substring(with: match.range(at: 4))
            } else if match.range(at: 5).location != NSNotFound {
                unit = ns.substring(with: match.range(at: 5))
                if match.range(at: 6).location != NSNotFound {
                    unit += ns.substring(with: match.range(at: 6))
                }
            } else if match.range(at: 7).location != NSNotFound {
                unit = ns.substring(with: match.range(at: 7))
            } else if match.range(at: 8).location != NSNotFound {
                unit = ns.substring(with: match.range(at: 8))
            }
            positioned.append((match.range.location, "num:\(prefix)\(numStr)\(unit)"))
            asciiSpans.append(match.range)
        }

        for match in chineseNumeralTokenRegex.matches(in: normalized, options: [], range: fullRange) {
            let fullMatch = match.range
            let overlapsASCII = asciiSpans.contains { NSIntersectionRange($0, fullMatch).length > 0 }
            if overlapsASCII { continue }
            let numPart = ns.substring(with: match.range(at: 1))
            let unitPart = match.range(at: 2).location != NSNotFound ? ns.substring(with: match.range(at: 2)) : ""
            // Ignore single conversational Chinese digits without an explicit unit/multiplier
            // (e.g. "看一下", "一起") while capturing multi-char numerals including round magnitudes
            // ("十万", "百万", "千万", "十亿", "两万", "十五", "一点五") and unit-bearing quantities ("八折", "五块").
            let isMultiCharNumeral = numPart.count >= 2
            let hasExplicitUnit = !unitPart.isEmpty
            guard isMultiCharNumeral || hasExplicitUnit else { continue }
            positioned.append((fullMatch.location, "zh:\(numPart)\(unitPart)"))
        }

        positioned.sort { $0.location < $1.location }
        return positioned.map(\.token)
    }

    public static func hasConflictingNumericTokens(_ a: String, _ b: String) -> Bool {
        numericSemanticTokens(a) != numericSemanticTokens(b)
    }

    /// Returns true when matching `shorter` as a prefix or suffix of `longer` slices right across
    /// a numeric token or splits a number from its unit (e.g. "报价1500" in "报价15000",
    /// "报价1500" in "报价1500w" / "报价1500usd", "5万确认" in "1.5万确认", or "报价1.5" in "报价1.5万").
    public static func splitsNumericBoundary(shorter: String, in longer: String, isPrefix: Bool) -> Bool {
        guard !shorter.isEmpty, longer.count > shorter.count else { return false }
        let sScalars = Array(shorter.unicodeScalars)
        let lScalars = Array(longer.unicodeScalars)
        guard lScalars.count > sScalars.count else { return false }

        func isNumPart(_ s: UnicodeScalar) -> Bool {
            isASCIIDigit(s) || s == "." || s == "-"
        }
        func isZhNum(_ s: UnicodeScalar) -> Bool {
            chineseNumeralCharSet.contains(Character(s))
        }
        func startsWithCurrencyCode(at idx: Int) -> Bool {
            let tail = String(String.UnicodeScalarView(lScalars[idx..<min(lScalars.count, idx + 4)])).lowercased()
            return asciiCurrencyUnitPrefixes.contains { tail.hasPrefix($0) }
        }
        func endsWithCurrencyCode(before idx: Int) -> Bool {
            let start = max(0, idx - 3)
            let head = String(String.UnicodeScalarView(lScalars[start..<idx])).lowercased()
            return asciiCurrencyUnitPrefixes.contains { head.hasSuffix($0) }
        }

        if isPrefix {
            guard let left = sScalars.last else { return false }
            let right = lScalars[sScalars.count]
            if isNumPart(left) && (isNumPart(right) || numericUnitLeadingScalars.contains(right) || startsWithCurrencyCode(at: sScalars.count)) {
                return true
            }
            if isZhNum(left) && (isZhNum(right) || numericUnitLeadingScalars.contains(right)) {
                return true
            }
            if (leadingCurrencyScalars.contains(left) || endsWithCurrencyCode(before: sScalars.count)) && isNumPart(right) {
                return true
            }
            return false
        } else {
            let cutIndex = lScalars.count - sScalars.count
            guard cutIndex > 0, let right = sScalars.first else { return false }
            let left = lScalars[cutIndex - 1]
            if isNumPart(left) && (isNumPart(right) || numericUnitLeadingScalars.contains(right) || startsWithCurrencyCode(at: cutIndex)) {
                return true
            }
            if isZhNum(left) && (isZhNum(right) || numericUnitLeadingScalars.contains(right)) {
                return true
            }
            if (leadingCurrencyScalars.contains(left) || endsWithCurrencyCode(before: cutIndex)) && isNumPart(right) {
                return true
            }
            return false
        }
    }

    public static func sha256Prefix(_ text: String, length: Int = 16) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(max(1, min(64, length))))
    }

    /// Generate a filesystem-safe, whitespace-free slug so `@~/RawContext/WeChat/chats/<slug>.md` never breaks Codex tokenization.
    public static func safeFileSlug(for title: String) -> String {
        let cleaned = displayTitle(title)
        var scalars: [UnicodeScalar] = []
        var lastWasUnderscore = false
        for scalar in cleaned.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet(charactersIn: "/\\:?*\"<>|'`~#%&{}[]()!@$^+=,;").contains(scalar)
            {
                if !lastWasUnderscore && !scalars.isEmpty {
                    scalars.append("_")
                    lastWasUnderscore = true
                }
            } else if scalar.value >= 0x20 {
                scalars.append(scalar)
                lastWasUnderscore = false
            }
        }
        var slug = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        if slug.count > 48 {
            let prefix = String(slug.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
            slug = "\(prefix)_\(sha256Prefix(cleaned, length: 6))"
        }
        if slug.isEmpty {
            slug = "wechat_" + sha256Prefix(title, length: 8)
        }
        return slug
    }

    public static func extractFirstURL(from text: String) -> String? {
        guard let range = text.range(of: #"https?://[^\s<>\"'`()\[\]{}\u4e00-\u9fff]+"#, options: .regularExpression) else {
            return nil
        }
        return String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)'\"`"))
    }
}

/// Vision reads icons and cropped avatars as plausible, sometimes high-confidence, Unicode.
public enum OCRQuality {
    public static func accepts(_ text: String, title: Bool = false) -> Bool {
        if text.contains(where: \.isNewline) {
            let lines = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if lines.count >= 4 && lines.filter({ $0.count == 1 }).count * 10 >= lines.count * 7 {
                return false
            }
            guard lines.allSatisfy({ accepts($0, title: title) }) else { return false }
        }

        var hasHan = false
        var hasForeignGlyph = false
        var total = 0
        var symbols = 0
        for scalar in text.unicodeScalars where !scalar.properties.isWhitespace {
            switch scalar.value {
            case 0x3400...0x4DBF, 0x20000...0x2FA1F, 0xF900...0xFAFF: return false
            case 0x4E00...0x9FFF: hasHan = true
            case 0xC0...0x24F, 0x400...0x4FF: hasForeignGlyph = true
            default:
                if scalar.properties.isVariationSelector || scalar.properties.isJoinControl { continue }
                if scalar.properties.generalCategory == .nonspacingMark { hasForeignGlyph = true }
            }
            total += 1
            let emoji = (0x1F300...0x1FAFF).contains(scalar.value)
                || (scalar.value >= 0x2600 && scalar.properties.isEmoji)
            if !CharacterSet.alphanumerics.contains(scalar) && !emoji {
                symbols += 1
            }
        }
        guard total > 0, !(hasHan && hasForeignGlyph) else { return false }
        if symbols >= 3 && total == symbols {
            let visible = text.unicodeScalars.filter { !$0.properties.isWhitespace }
            if visible.allSatisfy({ $0 == visible.first }) { return false }
        }
        if total >= 4 && symbols * 100 > total * 45 {
            return !title && (
                text.range(of: #"(?i)https?://[^\s/]+"#, options: .regularExpression) != nil
                    || looksLikeCode(text)
            )
        }
        return true
    }

    public static func looksLikeCode(_ text: String) -> Bool {
        if text.hasPrefix("{") || text.hasPrefix("["),
           (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil {
            return true
        }
        let syntax = [
            #"^["'][^"']+["']\s*:"#,
            #"^(?:let |var |const |def |func )?[\w.]+\s*(?:\([^)]*\)|\[[^\]]*\]|[!=<>+\-]?=\s*[\w"'\[({])"#,
            #"^(?:\$\s*\w|(?:\./)?[\w./-]+\s+[-|>][-\w]|--?\w+\b)"#,
            #"=>\s*[{(]"#,
        ]
        return syntax.contains { text.range(of: $0, options: .regularExpression) != nil }
    }
}
