// Ported from Bridge (github.com/Bonevane/Bridge, Apache-2.0),
// android/app/src/main/java/com/bonevane/bridge/Otp.kt. Adapted for email in Codes.
import Foundation

/// Spots a sign-in code in a piece of text and works out who it's from.
/// Plain heuristics, no network and no model: a code is a 4–8 digit number
/// near a word like "code", "OTP" or "verification" (in a few languages).
enum Otp {
    private static let keywords = [
        "code", "otp", "one-time", "one time", "passcode", "pass code", "verification", "verify",
        "security", "sign in", "sign-in", "signin", "log in", "log-in", "login", "2fa", "two-factor",
        "authentication", "authenticate", "confirm", "pin ", "pin:", "token",
        "código", "codigo", "verificación", "contraseña", "bestätigung", "anmelde", "vérification",
        "验证码", "驗證碼", "校验码", "动态码", "인증", "認証", "確認コード", "کوڈ", "رمز", "कोड", "ओटीपी",
    ]

    /// "482913", "482 913", "482-913", "G-482913" (the letters are dropped).
    private static let candidate = try! NSRegularExpression(
        pattern: #"(?<![\w+$€£¥₹/.,-])(?:[A-Z]{1,4}-)?(\d{3}[ -]\d{3}|\d{4,8})(?![\d%]|[.,]\d)"#)
    private static let monthBefore = try! NSRegularExpression(
        pattern: #"(?i)(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+\d{1,2},?\s*$"#)

    /// The text first, then the subject/title: a title is often a sender
    /// number and must not beat the code in the message.
    static func codeOf(title: String, text: String) -> String? {
        if let c = codeIn(text) { return c }
        if let c = codeIn(title), codeIn("\(title)\n\(text)") != nil { return c }
        return nil
    }

    static func codeIn(_ raw: String) -> String? {
        let ns = raw as NSString
        let lower = raw.lowercased() as NSString
        // Keyword positions, in UTF-16 offsets like the regex ranges.
        var keywordAt: [Int] = []
        for k in keywords {
            var search = NSRange(location: 0, length: lower.length)
            while true {
                let r = lower.range(of: k, options: [], range: search)
                if r.location == NSNotFound { break }
                keywordAt.append(r.location)
                let next = r.location + 1
                if next >= lower.length { break }
                search = NSRange(location: next, length: lower.length - next)
            }
        }
        if keywordAt.isEmpty { return nil }

        var best: (code: String, distance: Int)?
        for m in candidate.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            let group = ns.substring(with: m.range(at: 1))
            let digits = group.filter(\.isNumber)
            guard (4...8).contains(digits.count) else { continue }
            // A year in a date ("Dec 3, 2026") is the classic false positive.
            if digits.count == 4, let y = Int(digits), (1950...2099).contains(y) {
                let before = ns.substring(to: m.range.location)
                if monthBefore.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) != nil { continue }
            }
            // Part of a longer run of digits: a phone or card number.
            if digitsInRun(ns, m.range.location, m.range.location + m.range.length - 1) > digits.count { continue }
            let first = m.range.location, last = m.range.location + m.range.length - 1
            let distance = keywordAt.map { min(abs($0 - first), abs($0 - last)) }.min() ?? .max
            if best == nil || distance < best!.distance { best = (digits, distance) }
        }
        return best?.code
    }

    /// Digits in the run around first...last that only single spaces or dashes break up.
    private static func digitsInRun(_ s: NSString, _ first: Int, _ last: Int) -> Int {
        func ch(_ i: Int) -> unichar? { i >= 0 && i < s.length ? s.character(at: i) : nil }
        func isDigit(_ i: Int) -> Bool { ch(i).map { $0 >= 48 && $0 <= 57 } ?? false }
        func joins(_ i: Int) -> Bool {
            guard let c = ch(i) else { return false }
            if c >= 48 && c <= 57 { return true }
            return (c == 32 || c == 45) && isDigit(i - 1) && isDigit(i + 1)
        }
        var a = first; while joins(a - 1) { a -= 1 }
        var b = last; while joins(b + 1) { b += 1 }
        return s.substring(with: NSRange(location: a, length: b - a + 1)).filter(\.isNumber).count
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

    /// For email: the subject says it best ("Your GitHub launch code"), then
    /// the sender's display name, then the sender's domain.
    static func emailSender(subject: String, fromName: String, fromAddress: String) -> String {
        for p in textPatterns {
            let ns = subject as NSString
            if let m = p.firstMatch(in: subject, range: NSRange(location: 0, length: ns.length)),
               let n = clean(ns.substring(with: m.range(at: 1))) { return n }
        }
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
