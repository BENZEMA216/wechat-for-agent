import Foundation

/// Deterministic local PII & API-key redactor that preserves entity co-reference via stable placeholders.
public final class PrivacyRedactor {
    private static let apiKeyRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_-])(?:sk-proj-[A-Za-z0-9_-]{16,}|sk-ant-[A-Za-z0-9_-]{16,}|sk-(?:live|test|)[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|lin_api_[A-Za-z0-9]{20,}|sbp_[A-Za-z0-9]{20,}|xox[baprs]-[A-Za-z0-9-]{16,})(?![A-Za-z0-9_-])"#
    )
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,12}(?![A-Za-z0-9._%+-])"#
    )
    private static let chinaPhoneRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(?:\+?86[\s-]?)?1[3-9]\d(?:[\s-]?\d{4}){2}(?!\d)"#
    )
    private static let chinaIDCardRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?!\d)"#
    )
    private static let bankCardRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(?:\d[ -]?){15,18}\d(?!\d)"#
    )

    public init() {}

    public func redact(_ draft: ChatSessionDraft, options: RedactionOptions) -> (ChatSessionDraft, RedactionStats) {
        guard options.enabled else { return (draft, RedactionStats()) }

        var stats = RedactionStats()
        var maps: [String: [String: String]] = [:]

        func placeholder(category: String, key: String, increment: () -> Void) -> String {
            var table = maps[category] ?? [:]
            if let existing = table[key] {
                return existing
            }
            let next = "[\(category)_\(table.count + 1)]"
            table[key] = next
            maps[category] = table
            increment()
            return next
        }

        func redactString(_ input: String) -> String {
            var out = input
            if options.redactAPIKeys {
                out = replaceMatches(in: out, regex: Self.apiKeyRegex) { raw in
                    placeholder(category: "API_KEY", key: raw) { stats.apiKeys += 1 }
                }
            }
            if options.redactEmail {
                out = replaceMatches(in: out, regex: Self.emailRegex) { raw in
                    placeholder(category: "EMAIL", key: raw.lowercased()) { stats.emails += 1 }
                }
            }
            if options.redactIDCard {
                out = replaceMatches(in: out, regex: Self.chinaIDCardRegex) { raw in
                    guard Self.isValidChinaIDCard(raw) else { return nil }
                    return placeholder(category: "ID_CARD", key: raw.uppercased()) { stats.idCards += 1 }
                }
            }
            if options.redactPhone {
                out = replaceMatches(in: out, regex: Self.chinaPhoneRegex) { raw in
                    let digits = raw.filter(\.isNumber)
                    let canonical = digits.hasPrefix("86") && digits.count == 13 ? String(digits.dropFirst(2)) : digits
                    guard canonical.count == 11 else { return nil }
                    return placeholder(category: "PHONE", key: canonical) { stats.phones += 1 }
                }
            }
            if options.redactBankCard {
                out = replaceMatches(in: out, regex: Self.bankCardRegex) { raw in
                    let digits = raw.filter(\.isNumber)
                    guard (16...19).contains(digits.count), Self.passesLuhn(digits) else { return nil }
                    return placeholder(category: "BANK_CARD", key: digits) { stats.bankCards += 1 }
                }
            }
            return out
        }

        var updated = draft
        updated.title = redactString(draft.title)
        updated.messages = draft.messages.map { msg in
            var copy = msg
            if !copy.isGapMarker {
                if copy.side != .selfUser {
                    copy.sender = redactString(copy.sender)
                }
                copy.text = redactString(copy.text)
                if let q = copy.quoteText {
                    copy.quoteText = redactString(q)
                }
                if let u = copy.sharedURL {
                    copy.sharedURL = redactString(u)
                }
            }
            return copy
        }
        return (updated, stats)
    }

    private func replaceMatches(
        in text: String,
        regex: NSRegularExpression,
        transform: (String) -> String?
    ) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        // Evaluate placeholders left-to-right so numbering is strictly ascending ([PHONE_1] before [PHONE_2]).
        var planned: [(Range<String.Index>, String)] = []
        for match in matches {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let raw = String(text[swiftRange])
            if let replacement = transform(raw) {
                planned.append((swiftRange, replacement))
            }
        }
        guard !planned.isEmpty else { return text }

        var result = text
        for (swiftRange, replacement) in planned.reversed() {
            result.replaceSubrange(swiftRange, with: replacement)
        }
        return result
    }

    /// Standard GB 11643-1999 checksum for 18-digit Chinese Resident ID cards.
    static func isValidChinaIDCard(_ raw: String) -> Bool {
        let chars = Array(raw.uppercased())
        guard chars.count == 18 else { return false }
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let checkTable: [Character] = ["1", "0", "X", "9", "8", "7", "6", "5", "4", "3", "2"]
        var sum = 0
        for i in 0..<17 {
            guard let digit = chars[i].wholeNumberValue else { return false }
            sum += digit * weights[i]
        }
        return checkTable[sum % 11] == chars[17]
    }

    static func passesLuhn(_ digits: String) -> Bool {
        var sum = 0
        let reversed = digits.reversed().compactMap(\.wholeNumberValue)
        guard reversed.count == digits.count else { return false }
        for (idx, digit) in reversed.enumerated() {
            if idx % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum > 0 && sum % 10 == 0
    }
}
