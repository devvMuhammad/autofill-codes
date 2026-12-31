// Ported from Bridge (github.com/Bonevane/Bridge, Apache-2.0),
// android/app/src/main/java/com/bonevane/bridge/Otp.kt. Adapted for email in Codes.
import Foundation

/// The only characters permitted through the store, phone link and typing path.
/// Keep case and meaningful separators until the destination format is known.
enum CodeToken {
    static func numeric(_ value: String) -> Bool {
        (4...8).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func valid(_ value: String) -> Bool {
        let bytes = value.utf8
        guard (4...9).contains(bytes.count) else { return false }
        var digits = 0, upper = 0, split: Int?
        for (i, byte) in bytes.enumerated() {
            switch byte {
            case 48...57: digits += 1
            case 65...90: upper += 1
            case 97...122: break
            case 45 where split == nil: split = i
            default: return false
            }
        }
        let count = bytes.count - (split == nil ? 0 : 1)
        if let split {
            guard (2...4).contains(split), (2...4).contains(count - split), digits > 0, digits < count else { return false }
        }
        return count <= 8 && (digits > 0 || (upper == count && count >= 5))
    }

    static func parsed(_ value: String) -> String? {
        if value.hasPrefix("G-"), value.utf8.count == 8, numeric(String(value.dropFirst(2))) {
            return String(value.dropFirst(2))
        }
        if value.utf8.count == 7, value.contains("-") || value.contains(" ") {
            let digits = value.filter { $0 != " " && $0 != "-" }
            if numeric(digits) && digits.utf8.count == 6 { return digits }
        }
        guard valid(value) else { return nil }
        // Uppercase instructions next to a label are not all-letter codes.
        if !value.utf8.contains(where: { (48...57).contains($0) }),
           ["READY","VALID","INVALID","ENABLED","INACTIVE","RECEIVED","UPDATED","CHANGED","PLEASE","NEVER","EXPIRED",
            "BELOW","ENTER","LOGIN","CLICK","TOKEN","CODES","SHARE","VERIFY","EMAIL","RESET",
            "SECURE","ACCESS","NUMBER","SENT","AGAIN","REQUEST","REQUIRED","PENDING"].contains(value) { return nil }
        return value
    }
}

enum Otp {
    // Match the connection between a cue and its token, not arbitrary numbers
    // within a window. Keep this grammar aligned with Android via verification.tsv.
    private static let candidate = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_+$€£¥₹/.,@=%-])(?:G-[0-9]{6}|[0-9]{3}[ -][0-9]{3}|"# +
                 #"(?=[a-zA-Z-]{0,8}[0-9])(?:[A-Za-z0-9]{2,4}-[A-Za-z0-9]{2,4}|[A-Za-z0-9]{4,8})|[A-Z]{5,8})(?![A-Za-z0-9_%/@-]|"# +
                 #"[.,][0-9])"#)
    private static let cue = try! NSRegularExpression(
        pattern: #"(?i)\b(?:otp(?: code)?|passcode|(?:verification|security|authentication|log[ -]?in|sign[ -]?in|confirmation|"# +
                 #"access|one[ -]time|single[ -]use|2fa|two[ -]factor|temporary|launch)[ -](?:code|pin|password|passcode)|"# +
                 #"your (?:[\p{L}0-9._-]{1,24} )?(?:code|pin)|(?:enter|use) (?:this|the|the following) code to (?:continue|verify|"# +
                 #"log in|sign in|finish signing in)|code (?:to (?:verify|sign in|log in)|for [\p{L}0-9._-]{2,24})|"# +
                 #"c[oó]digo de verifica(?:ci[oó]n|ção)|code de v[ée]rification|codice di verifica|bestätigungscode|"# +
                 #"anmeldecode)\b|رمز التحقق|تصدیقی کوڈ|کوڈ|验证码|驗證碼|校验码|动态码|認証コード|確認コード|인증(?:번호|코드)|(?:सत्यापन कोड|ओटीपी)"#)
    private static let left = try! NSRegularExpression(
        pattern: #"(?i)^\s*\)?\s*(?:(?:is|es|est|lautet|é|è|هو|الخاص بك هو|は(?:次のとおりです)?|는|입니다|(?:for|to) (?:your )?(?:log[ -]?in|"# +
                 #"sign[ -]?in|[a-z0-9._-]{2,24})(?: is)?)\s*)?[:：#*="“‘(\[–—-]*\s*$"#)
    private static let right = try! NSRegularExpression(
        pattern: #"(?i)^\s+(?:is|as|es|est|ist)\s+(?:(?:your|the|tu|votre|ihr) )?(?:[\p{L}0-9._-]{1,24} )?$"#)
    private static let action = try! NSRegularExpression(
        pattern: #"(?i)^\s+to (?:log[ -]?in|sign[ -]?in|verify (?:your |the )?(?:account|device|identity|email|number|phone))\b"#)
    private static let invalid = try! NSRegularExpression(
        pattern: #"(?i)\b(?:(?:discount|promo(?:tion(?:al)?)?|coupon|voucher|gift|referral|invitation|shipping|delivery|"# +
                 #"pick[ -]?up|collection|parcel|order|postal|zip|area|country|source|qr|backup|recovery|product|invoice|card|"# +
                 #"cvv) (?:[a-z-]+ )?(?:code|otp|pin)|(?:code|otp|pin) for (?:your )?(?:delivery|order|pickup)|(?:previous|"# +
                 #"expired|old|last) (?:[a-z-]+ )?(?:code|otp|pin)|request (?:was |has been )?cancelled|no longer valid|"# +
                 #"code has (?:already )?been used|[0-9]{1,3}% off|(?:enter|use) (?:this |your |the )?code at checkout|"# +
                 #"at checkout|tell (?:the |your )?driver|share with (?:the |your )?driver|coupon|promo code)\b"#)
    private static let prefix = try! NSRegularExpression(
        pattern: #"(?i)(?:[0-9][ -]|\b(?:rs\.?|inr|pkr|usd|gbp|eur|amount|balance|card|ref|order|phone|ends? in|ending in|call|"# +
                 #"(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.? +[0-9]{1,2},?)[: ]*)$"#)
    private static let suffix = try! NSRegularExpression(
        pattern: #"(?i)^(?:[ -][0-9]|\s+(?:(?:is |has |was )?(?:expired|revoked|invalid|cancelled)|is no longer valid)\b)"#)
    private static let alternative = try! NSRegularExpression(
        pattern: #"(?i)^\s*(?:[,;/]|,?\s*(?:or|and|ou|oder|o|یا|或))\s*(?:use\s+)?(?:code\s*[:=]?\s*)?$"#)
    private static let marks = try! NSRegularExpression(pattern: #"[\u200e\u200f\u202a-\u202e\u2066-\u2069]"#)
    private static let decimals = try! NSRegularExpression(pattern: #"[\p{Nd}&&[^0-9]]"#)

    /// Only the literal final WebOTP line can supply a domain. A second
    /// binding, different code or conflicting prose must never authorize it.
    static func boundSMS(_ text: String) -> (host: String, digits: String)? {
        guard text.contains("@"), text.contains("#"), text.utf8.count <= 8192,
              let line = text.split(whereSeparator: \.isNewline).last,
              !text[..<line.startIndex].contains(" #") else { return nil }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].first == "@", parts[1].first == "#" else { return nil }
        let domain = parts[0].dropFirst().lowercased()
        let digits = String(parts[1].dropFirst())
        guard MailAction.validHost(domain), CodeToken.numeric(digits) else { return nil }
        return (domain,digits)
    }

    static func codeOf(title: String, text: String) -> String? {
        // Never interpret a numeric sender as the code. A verification subject
        // can supply the cue for a standalone token at the start of the body.
        let title = String(title.prefix(512))
        let body = String(decoding: text.utf8.prefix(32768), as: UTF8.self)
        return codeIn(title.contains(where: \.isLetter) ? title + "\n" + body : body)
    }

    /// Search the whole message for possible tokens. On long email, run the
    /// more expensive language rules around those tokens and the subject only.
    /// Merge overlapping windows so a dense email still takes one pass.
    private static func evidence(_ tokens: [NSTextCheckingResult], length: Int) -> [NSRange] {
        if length <= 2048 { return [NSRange(location: 0, length: length)] }
        var result = [NSRange]()
        var start = 0, end = min(length, 1024)
        for token in tokens {
            let from = max(0, token.range.location - 256)
            if from > end {
                result.append(NSRange(location: start, length: end - start))
                start = from
            }
            end = max(end, min(length, NSMaxRange(token.range) + 256))
        }
        result.append(NSRange(location: start, length: end - start))
        return result
    }

    static func codeIn(_ raw: String) -> String? {
        var text = raw.utf8.count <= 34816 ? raw : String(decoding: raw.utf8.prefix(34816), as: UTF8.self)
        if !text.utf8.allSatisfy({ $0 < 128 }) {
            text = marks.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            if decimals.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                text = String(text.map { c in
                    guard c.unicodeScalars.count == 1, let s = c.unicodeScalars.first,
                          s.properties.numericType == .decimal, let digit = c.wholeNumberValue else { return c }
                    return Character(String(digit))
                })
            }
        }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let tokens = candidate.matches(in: text, range: range)
        guard !tokens.isEmpty else { return nil }
        var cues = [NSTextCheckingResult]()
        for part in evidence(tokens, length: ns.length) {
            guard invalid.firstMatch(in: text, options: .withTransparentBounds, range: part) == nil else { return nil }
            cues += cue.matches(in: text, options: .withTransparentBounds, range: part)
        }
        func matches(_ rule: NSRegularExpression, _ start: Int, _ end: Int) -> Bool {
            rule.firstMatch(in: text, range: NSRange(location: start, length: end - start)) != nil
        }
        var cursor = 0, previous: (code: String, end: Int)?
        var result: String?
        for match in tokens {
            let start = match.range.location, end = NSMaxRange(match.range)
            guard let token = CodeToken.parsed(ns.substring(with: match.range)) else { continue }
            while cursor < cues.count && cues[cursor].range.location < start { cursor += 1 }
            let before = cursor > 0 ? NSMaxRange(cues[cursor-1].range) : -100
            let after = cursor < cues.count ? cues[cursor].range.location : end+100
            let connected = (before <= start && start-before <= 64 && matches(left, before, start)) ||
                (after >= end && after-end <= 48 && matches(right, end, after)) ||
                matches(action, end, min(end+64, ns.length))
            // A second plausible value separated by “or” is ambiguous even
            // when only the first value has a verification label.
            if let previous, previous.code != token, start - previous.end <= 20,
               (connected || previous.code == result), matches(alternative, previous.end, start) { return nil }
            previous = (token, end)
            guard connected, !matches(prefix, max(0, start-48), start),
                  !matches(suffix, end, min(end+40, ns.length)) else { continue }
            if let result, result != token { return nil }
            result = token
        }
        return result
    }

    // MARK: - Who it's from

    private static let notAName: Set<String> = [
        "verification", "security", "login", "log", "sign", "signin", "one", "one-time", "the", "a", "an",
        "your", "this", "otp", "code", "pin", "account", "new", "temporary", "confirmation", "access",
        "authentication", "auth", "2fa", "passcode", "unique", "secret", "single", "use", "my", "is", "for",
    ]

    private static let name = #"([A-Z0-9][\w&.'’+-]*(?: [A-Z0-9][\w&.'’+-]*){0,3})"#
    private static let textPatterns: [NSRegularExpression] = [
        #"^\s*[\[【]([^\]】]{2,24})[\]】]"#,
        #"^\s*"# + name + #"\s*:"#,
        #"(?i:your|ur)\s+"# + name + #"\s+(?i:(?:verification|security|login|log-in|sign-in|one-time|confirmation|authentication|access|account)\s+)?(?i:code|otp|pin|passcode|password)\b"#,
        #"(?i:is your)\s+"# + name + #"\s+(?i:(?:verification|security|login|confirmation)\s+)?(?i:code|otp|pin)"#,
        #"(?i:code|otp|pin)\s+(?i:for|from|to sign in to|to log in to|to access|to verify your)\s+"# + name,
    ].map { try! NSRegularExpression(pattern: $0) }

    static func service(in text: String) -> String? {
        let sample = String(text.prefix(512))
        let ns = sample as NSString
        for pattern in textPatterns {
            if let m = pattern.firstMatch(in: sample, range: NSRange(location: 0, length: ns.length)),
               let name = clean(ns.substring(with: m.range(at: 1))) { return name }
        }
        return nil
    }

    /// For email: the subject says it best ("Your GitHub launch code"), then
    /// the sender's display name, then the sender's domain.
    static func emailSender(subject: String, fromName: String, fromAddress: String) -> String {
        if let name = service(in: subject) { return name }
        if let n = clean(fromName) { return n }
        // noreply@github.com → Github
        let domain = fromAddress.split(separator: "@").last.map(String.init) ?? ""
        let labels = domain.split(separator: ".").map(String.init)
        if labels.count >= 2, let n = clean(labels[labels.count - 2]) { return n }
        return fromAddress
    }

    static func clean(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ".,:!"))
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\b(no-?reply|do-?not-?reply|notifications?|accounts?|team|support)\b"#,
                                   with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if t.count < 2 || t.count > 32 { return nil }
        let words = t.lowercased().split(separator: " ").map(String.init)
        if notAName.contains(t.lowercased()) || words.allSatisfy({ notAName.contains($0) }) { return nil }
        if t.allSatisfy({ $0.isNumber || $0 == " " || $0 == "+" }) { return nil }
        return t == t.lowercased() ? t.prefix(1).uppercased() + t.dropFirst() : t
    }
}
