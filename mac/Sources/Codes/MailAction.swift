import Foundation

/// Links are never requested, previewed over the network, or opened on arrival.
/// Only the purpose and the two hosts are displayed. Tokens never go into the UI.
struct MailAction: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case reset = "Reset password"
        case verify = "Verify email"
        case signIn = "Sign in"

        static func detect(_ raw: String) -> Self? {
            let text = raw.lowercased().replacingOccurrences(of: #"[-_./\s]+"#, with: " ", options: .regularExpression)
            if ["reset password", "password reset", "reset your password", "recover your account", "recover password",
                "resetpassword", "password recovery", "change your password"].contains(where: text.contains) { return .reset }
            if ["verify email", "verify your email", "confirm email", "confirm your email", "email verification",
                "confirm account", "activate account", "activate your account", "verify your account", "verifyemail"].contains(where: text.contains) { return .verify }
            if ["magic link", "magiclink", "sign in", "signin", "log in", "login", "passwordless", "access your account"].contains(where: text.contains) { return .signIn }
            return nil
        }
    }

    let id = UUID()
    let kind: Kind
    let url: URL
    let senderHost: String
    let recipient: String
    let via: String
    let at: Date
    var used = false
    var host: String { url.host?.lowercased() ?? "" }

    static func domain(_ address: String) -> String {
        let parts = address.lowercased().split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...64).contains(parts[0].utf8.count),
              parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0)) }),
              validHost(String(parts[1])) else { return "" }
        return String(parts[1])
    }
    static func validHost(_ host: String) -> Bool {
        guard host.utf8.count < 254, !host.contains("xn--"),
              host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"#,
                         options: .regularExpression) != nil else { return false }
        return true
    }

    /// Reject ambiguous authorities and common tracking / bounce URLs. Never unwrap redirects.
    static func candidate(_ raw: String) -> URL? {
        let value = raw.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#38;", with: "&")
        guard (12...4096).contains(value.utf8.count), value.lowercased().hasPrefix("https://"),
              value.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }),
              !value.contains("\\"), let parts = URLComponents(string: value),
              let host = parts.host?.lowercased(), validHost(host),
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              parts.percentEncodedHost?.lowercased() == host,
              let url = parts.url else { return nil }
        let path = parts.path.lowercased()
        guard !["unsubscribe","preferences","tracking","privacy","support","help","opt-out","report","cancel","terms","revoke"].contains(where: path.contains),
              !host.hasPrefix("click."), !host.hasPrefix("track."), !path.contains("://"),
              !path.contains("//"), !path.contains("\\") else { return nil }
        for item in parts.queryItems ?? [] {
            guard var target = item.value?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            // Never follow a nested or encoded cross-origin destination.
            for _ in 0..<3 where target.contains("%") {
                guard let decoded = target.removingPercentEncoding, decoded != target else { break }
                target = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !target.contains("\\"), !target.hasPrefix("//"),
                  !target.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
            if target.contains("://") || URLComponents(string: target)?.scheme != nil {
                guard let redirect = URLComponents(string: target), redirect.scheme == "https",
                      redirect.host?.lowercased() == host, redirect.user == nil, redirect.password == nil,
                      redirect.port == nil || redirect.port == 443, redirect.query == nil else { return nil }
            }
        }
        return url
    }

    private static let anchor = try! NSRegularExpression(pattern: #"(?is)<a\b[^>]{0,2048}?\shref\s*=\s*["'](https://[^"'\s<>]{1,4096})["'][^>]{0,2048}>(.{0,2048}?)</a\s*>"#)
    private static let plainLink = try! NSRegularExpression(pattern: #"(?i)https://[^\s<>"']{1,4096}"#)
    private static let anyURL = try! NSRegularExpression(pattern: #"(?i)https?://[^\s<>"']+"#)
    static func withoutURLs(_ text: String) -> String {
        guard text.contains("://") else { return text }
        return anyURL.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length),
                                               withTemplate: " ")
    }

    /// Require a sign-in action in the label or path, or a token-bearing URL in a relevant email.
    static func extract(subject: String, plain: String, html: [String]) -> [(Kind, URL)] {
        guard plain.contains("://") || html.contains(where: { $0.contains("://") }) else { return [] }
        var found: [(Kind,URL)] = []
        let subjectKind = Kind.detect(subject)
        func consider(_ href: String, label: String) {
            guard found.count < 5, let url = candidate(href), !found.contains(where: { $0.1 == url }) else { return }
            let path = url.path.lowercased()
            let action = Kind.detect(label) ?? Kind.detect(path)
            let token = (url.query?.isEmpty == false || url.fragment?.isEmpty == false ||
                         path.split(separator: "/").contains { $0.count >= 12 })
            let specific = ["auth", "verify", "confirm", "activate", "reset", "recover", "login", "signin", "magic"].contains(where: path.contains)
            guard token, let kind = action ?? (specific ? subjectKind : nil) else { return }
            found.append((kind, url))
        }
        for input in html {
            let text = String(input.prefix(262144))
            let ns = text as NSString
            anchor.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, stop in
                guard let m = match else { return }
                consider(ns.substring(with: m.range(at: 1)), label: Mime.stripHTML(ns.substring(with: m.range(at: 2))))
                if found.count >= 5 { stop.pointee = true }
            }
        }
        let text = String(plain.prefix(262144)) as NSString
        for m in plainLink.matches(in: text as String, range: NSRange(location: 0, length: text.length)).prefix(20) {
            var href = text.substring(with: m.range)
            while let c = href.last, ".,;)]>".contains(c) { href.removeLast() }
            let prefix = text.substring(with: NSRange(location: max(0, m.range.location - 80), length: min(80, m.range.location)))
            consider(href, label: prefix.components(separatedBy: "\n\n").last ?? "")
        }
        return found
    }
}
