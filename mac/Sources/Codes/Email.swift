import Foundation
import Network

/// One email account we watch for codes. The password (an app password for
/// Gmail) lives in the keychain, not here.
struct EmailAccount: Codable, Equatable, Identifiable {
    var address: String
    var host: String
    var id: String { address }

    static func appPassword(_ input: String, for address: String) -> String {
        guard guessHost(for: address.trimmingCharacters(in: .whitespacesAndNewlines)) == "imap.gmail.com" else {
            return input
        }
        // Google groups the characters with spaces, including nonbreaking spaces.
        return input.filter { !$0.isWhitespace }
    }

    /// The IMAP server for the common providers; others get imap.<domain>.
    static func guessHost(for address: String) -> String {
        let domain = address.split(separator: "@").last.map { $0.lowercased() } ?? ""
        switch domain {
        case "gmail.com", "googlemail.com": return "imap.gmail.com"
        case "outlook.com", "hotmail.com", "live.com", "msn.com": return "outlook.office365.com"
        case "icloud.com", "me.com", "mac.com": return "imap.mail.me.com"
        case "yahoo.com", "ymail.com": return "imap.mail.yahoo.com"
        default: return "imap.\(domain)"
        }
    }
}

/// Watches every account's inbox and hands over sign-in codes as they land.
@MainActor
final class Email: ObservableObject {
    static let shared = Email()

    @Published private(set) var accounts: [EmailAccount] = []
    /// Per account: "Watching", or what went wrong.
    @Published var status: [String: String] = [:]

    var onCode: ((FoundCode) -> Void)?

    private var sessions = [String:UUID]()
    private var watchers: [String: IMAPWatcher] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: "emailAccounts"),
           let saved = try? JSONDecoder().decode([EmailAccount].self, from: data) {
            accounts = saved.map { EmailAccount(address: $0.address, host: EmailAccount.guessHost(for: $0.address)) }
        }
    }

    func reconnect() {
        for account in accounts {
            stop(account.address)
            start(account)
        }
    }

    private func stop(_ address: String) {
        sessions[address] = nil
        watchers.removeValue(forKey: address)?.stop()
    }

    var watching: Bool { status.values.contains("Watching") }

    func startAll() {
        for account in accounts { start(account) }
    }

    /// Checks the login first, so the settings screen can say right away if
    /// the password is wrong.
    func add(address: String, password: String) async -> String? {
        let address = address.trimmingCharacters(in: .whitespaces).lowercased()
        let password = EmailAccount.appPassword(password, for: address)
        guard address.range(of: #"^[^\s@]+@[a-z0-9.-]+\.[a-z]{2,}$"#, options: .regularExpression) != nil,
              !password.isEmpty, !password.contains(where: \.isNewline) else { return "Enter your email and app password." }
        let account = EmailAccount(address: address, host: EmailAccount.guessHost(for: address))
        let error = await background { IMAPWatcher.testLogin(account: account, password: password) }
        if let error { return error }
        guard Keychain.set("email:\(address)", password) else { return "Couldn’t save to Keychain. Your previous settings are unchanged." }
        stop(address)
        accounts.removeAll { $0.address == address }
        accounts.append(account)
        save()
        start(account)
        return nil
    }

    func remove(_ address: String) {
        guard Keychain.set("email:\(address)", "") else { Sources.shared.saveError = true; return }
        stop(address)
        accounts.removeAll { $0.address == address }
        status[address] = nil
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: "emailAccounts")
        }
    }

    private func start(_ account: EmailAccount) {
        let address = account.address
        guard watchers[address] == nil else { return }
        guard let password = Keychain.get("email:\(address)") else {
            status[address] = "Reconnect"
            Log.write("mail needs reconnect")
            return
        }
        let session = UUID()
        sessions[address] = session
        status[address] = "Connecting…"
        let watcher = IMAPWatcher(account: account, password: password,
            onStatus: { text in
                DispatchQueue.main.async {
                    guard Email.shared.sessions[address] == session else { return }
                    Log.write("mail \(text)")
                    Email.shared.status[address] = text
                }
            },
            onMessage: { subject, fromName, fromAddress, body in
                guard let code = Otp.codeOf(title: subject, text: body) else { return }
                let from = Otp.emailSender(subject: subject, fromName: fromName, fromAddress: fromAddress)
                DispatchQueue.main.async {
                    guard Email.shared.sessions[address] == session else { return }
                    if CodeStore.shared.add(code: code, from: from, via: "Email"),
                       let found = CodeStore.shared.recent.first {
                        Email.shared.onCode?(found)
                    }
                }
            })
        watchers[account.address] = watcher
        watcher.start()
    }
}

/// A tiny IMAP client on a background thread: log in, select INBOX, and every
/// few seconds ask for anything newer than the last message we saw. Polling
/// rather than IDLE keeps it simple and works on every server.
final class IMAPWatcher {
    typealias MessageHandler = (_ subject: String, _ fromName: String, _ fromAddress: String, _ body: String) -> Void

    let account: EmailAccount
    private let password: String
    private let onStatus: (String) -> Void
    private let onMessage: MessageHandler
    private let cancellation = DispatchSemaphore(value: 0)
    private var stopped: Bool { Thread.current.isCancelled }
    private var thread: Thread?

    init(account: EmailAccount, password: String, onStatus: @escaping (String) -> Void, onMessage: @escaping MessageHandler) {
        self.account = account
        self.password = password
        self.onStatus = onStatus
        self.onMessage = onMessage
    }

    func start() {
        let t = Thread { [weak self] in self?.run() }
        t.name = "Codes IMAP"
        thread = t
        t.start()
    }

    func stop() { thread?.cancel(); cancellation.signal() }

    static func testLogin(account: EmailAccount, password: String) -> String? {
        guard let conn = IMAPConnection(host: account.host) else { return "Couldn't reach \(account.host)." }
        defer { conn.close() }
        do {
            try conn.login(account.address, password)
            return nil
        } catch IMAPConnection.Failure.rejected {
            return account.host == "imap.gmail.com"
                ? "Gmail said no. Use an app password (not your normal password), and check IMAP is on."
                : "The server rejected that email or password."
        } catch {
            return "Couldn't sign in: \(error)"
        }
    }

    private func run() {
        var backoff: TimeInterval = 5
        var cursor: Int?
        while !stopped {
            if let conn = IMAPConnection(host: account.host) {
                do {
                    try conn.login(account.address, password)
                    let latest = try conn.selectInbox()
                    var next = min(cursor ?? latest, latest)
                    cursor = next
                    onStatus("Watching")
                    backoff = 5
                    while !stopped {
                        if cancellation.wait(timeout: .now() + 4) == .success { break }
                        try conn.noop()
                        let uids = try conn.uidsFrom(next)
                        for uid in uids {
                            guard !stopped else { break }
                            let message = try conn.fetch(uid: uid)
                            next = max(next, uid + 1)
                            cursor = next
                            guard let raw = message else { continue }
                            let msg = Mime.parse(raw)
                            // Only fresh mail: an old code is no use, and a
                            // restart shouldn't replay yesterday's codes.
                            if let date = msg.date, date < Date().addingTimeInterval(-CodeStore.lifetime) { continue }
                            onMessage(msg.subject, msg.fromName, msg.fromAddress, msg.body)
                        }
                    }
                } catch IMAPConnection.Failure.rejected {
                    onStatus("Reconnect")
                    conn.close()
                    return
                } catch {
                    onStatus("Reconnecting…")
                }
                conn.close()
            } else {
                onStatus("Offline, retrying…")
            }
            if stopped { break }
            if cancellation.wait(timeout: .now() + backoff) == .success { break }
            backoff = min(backoff * 2, 120)
        }
    }
}

/// A blocking IMAP-over-TLS connection.
final class IMAPConnection {
    enum Failure: Error { case closed, rejected, protocolError(String) }

    private let connection: NWConnection
    private var buffer = [UInt8]()
    private var tagNumber = 0

    init?(host: String, port: UInt16 = 993) {
        guard let port = NWEndpoint.Port(rawValue: port) else { return nil }
        connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tls)
        connection.start(queue: DispatchQueue.global(qos: .utility))
        guard let greeting = try? readLine(), greeting.hasPrefix("* OK") else { close(); return nil }
    }

    func close() { connection.cancel() }

    func login(_ user: String, _ password: String) throws {
        let (_, ok) = try command("LOGIN \(quote(user)) \(quote(password))")
        if !ok { throw Failure.rejected }
    }

    /// Returns UIDNEXT: the UID the next message will get.
    func selectInbox() throws -> Int {
        let (lines, ok) = try command("SELECT INBOX")
        guard ok else { throw Failure.protocolError("SELECT") }
        for line in lines {
            if let r = line.range(of: #"UIDNEXT (\d+)"#, options: .regularExpression) {
                return Int(line[r].dropFirst(8)) ?? 1
            }
        }
        // No UIDNEXT: start from the newest message's UID.
        return (try uidsFrom(1).max() ?? 0) + 1
    }

    func noop() throws {
        guard try command("NOOP").ok else { throw Failure.closed }
    }

    func uidsFrom(_ next: Int) throws -> [Int] {
        let (lines, ok) = try command("UID SEARCH UID \(next):*")
        guard ok else { throw Failure.closed }
        var out: [Int] = []
        for line in lines where line.hasPrefix("* SEARCH") {
            out += line.dropFirst(8).split(separator: " ").compactMap { Int($0) }
        }
        // "n:*" always matches the newest message, even when it's older than n.
        return out.filter { $0 >= next }.sorted()
    }

    /// The first 256 KB of the message, which is plenty for a code.
    func fetch(uid: Int) throws -> Data? {
        let tag = nextTag()
        try send("\(tag) UID FETCH \(uid) (BODY.PEEK[]<0.262144>)")
        var body: Data?
        while true {
            let line = try readLine()
            if line.hasPrefix(tag + " ") {
                guard line.dropFirst(tag.count + 1).hasPrefix("OK") else { throw Failure.closed }
                break
            }
            if line.hasSuffix("}"), let open = line.lastIndex(of: "{"),
               let size = Int(line[line.index(after: open)..<line.index(before: line.endIndex)]) {
                body = Data(try readBytes(size))
            }
        }
        return body
    }

    // MARK: - Wire

    private func nextTag() -> String {
        tagNumber += 1
        return "c\(tagNumber)"
    }

    private func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Sends a command and collects untagged lines until the tagged reply.
    /// Literals in replies are skipped (only fetch() needs them).
    private func command(_ text: String) throws -> (lines: [String], ok: Bool) {
        let tag = nextTag()
        try send("\(tag) \(text)")
        var lines: [String] = []
        while true {
            let line = try readLine()
            if line.hasPrefix(tag + " ") {
                return (lines, line.dropFirst(tag.count + 1).hasPrefix("OK"))
            }
            if line.hasSuffix("}"), let open = line.lastIndex(of: "{"),
               let size = Int(line[line.index(after: open)..<line.index(before: line.endIndex)]) {
                _ = try readBytes(size)
            }
            lines.append(line)
        }
    }

    private func send(_ line: String) throws {
        let op = OperationResult()
        connection.send(content: Data((line + "\r\n").utf8), completion: .contentProcessed { error in
            op.finish(error == nil ? Data() : nil)
        })
        _ = try op.wait()
    }

    private final class OperationResult: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0)
        private var value: Data?
        func finish(_ bytes: Data?) { value = bytes; semaphore.signal() }
        func wait() throws -> Data {
            guard semaphore.wait(timeout: .now() + 15) == .success, let value else { throw Failure.closed }
            return value
        }
    }

    private func fill() throws {
        let op = OperationResult()
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
            op.finish(data)
        }
        let bytes = try op.wait()
        guard !bytes.isEmpty, buffer.count < 1024 * 1024 else { throw Failure.closed }
        buffer.append(contentsOf: bytes)
    }

    private func readLine() throws -> String {
        while true {
            if let i = buffer.firstIndex(of: 10) {
                var line = Array(buffer[0..<i])
                buffer.removeFirst(i + 1)
                if line.last == 13 { line.removeLast() }
                return String(decoding: line, as: UTF8.self)
            }
            try fill()
        }
    }

    private func readBytes(_ count: Int) throws -> [UInt8] {
        guard (0...1048576).contains(count) else { throw Failure.closed }
        while buffer.count < count { try fill() }
        let out = Array(buffer[0..<count])
        buffer.removeFirst(count)
        return out
    }
}

/// Just enough MIME to get an email's subject, sender and readable text.
enum Mime {
    struct Message {
        var subject = "", fromName = "", fromAddress = "", body = ""
        var date: Date?
    }

    static func parse(_ data: Data) -> Message {
        // Latin-1 maps every byte to one character, so structure can be found
        // without knowing the charset; each part is decoded properly later.
        let raw = String(data: data, encoding: .isoLatin1) ?? ""
        let (headers, body) = split(raw)
        var msg = Message()
        msg.subject = decodeWords(headers["subject"] ?? "")
        let from = decodeWords(headers["from"] ?? "")
        if let lt = from.firstIndex(of: "<"), let gt = from.lastIndex(of: ">"), lt < gt {
            msg.fromAddress = String(from[from.index(after: lt)..<gt])
            msg.fromName = from[..<lt].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        } else {
            msg.fromAddress = from.trimmingCharacters(in: .whitespaces)
        }
        if let d = headers["date"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss z"] {
                f.dateFormat = format
                let cleaned = d.replacingOccurrences(of: #"\s*\(.*\)$"#, with: "", options: .regularExpression)
                if let date = f.date(from: cleaned) { msg.date = date; break }
            }
        }
        var plain: [String] = [], html: [String] = []
        collect(headers: headers, body: body, plain: &plain, html: &html)
        let text = plain.joined(separator: "\n")
        let htmlText = html.map(stripHTML).joined(separator: "\n")
        // Plain text is the cleanest; HTML catches codes only shown there.
        msg.body = text.isEmpty ? htmlText : text + "\n" + htmlText
        return msg
    }

    private static func split(_ raw: String) -> ([String: String], String) {
        let sep = raw.range(of: "\r\n\r\n") ?? raw.range(of: "\n\n")
        let head = sep.map { String(raw[..<$0.lowerBound]) } ?? raw
        let body = sep.map { String(raw[$0.upperBound...]) } ?? ""
        var headers: [String: String] = [:]
        var current: String?
        for line in head.components(separatedBy: "\n") {
            let l = line.hasSuffix("\r") ? String(line.dropLast()) : line
            if l.first == " " || l.first == "\t", let key = current {
                headers[key, default: ""] += " " + l.trimmingCharacters(in: .whitespaces)
            } else if let colon = l.firstIndex(of: ":") {
                let key = l[..<colon].lowercased()
                current = key
                if headers[key] == nil {   // first one wins (Received: etc. repeat)
                    headers[key] = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return (headers, body)
    }

    private static func param(_ name: String, in header: String) -> String? {
        let pattern = "(?i)\(name)\\s*=\\s*(\"([^\"]*)\"|([^;\\s]+))"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)) else { return nil }
        for i in [2, 3] {
            if let r = Range(m.range(at: i), in: header) { return String(header[r]) }
        }
        return nil
    }

    private static func collect(headers: [String: String], body: String, plain: inout [String], html: inout [String], depth: Int = 0) {
        let type = (headers["content-type"] ?? "text/plain").lowercased()
        if type.hasPrefix("multipart/"), depth < 6, let boundary = param("boundary", in: headers["content-type"] ?? "") {
            let parts = body.components(separatedBy: "--" + boundary)
            for part in parts.dropFirst() {
                if part.hasPrefix("--") { break }
                let (h, b) = split(part.hasPrefix("\r\n") ? String(part.dropFirst(2)) : part.hasPrefix("\n") ? String(part.dropFirst()) : part)
                collect(headers: h, body: b, plain: &plain, html: &html, depth: depth + 1)
            }
            return
        }
        guard type.hasPrefix("text/plain") || type.hasPrefix("text/html") else { return }
        let encoding = (headers["content-transfer-encoding"] ?? "").lowercased()
        var bytes: Data
        if encoding.contains("base64") {
            bytes = Data(base64Encoded: body.filter { !$0.isWhitespace }, options: .ignoreUnknownCharacters) ?? Data()
        } else if encoding.contains("quoted-printable") {
            bytes = quotedPrintable(body)
        } else {
            bytes = body.data(using: .isoLatin1) ?? Data()
        }
        let charset = (param("charset", in: headers["content-type"] ?? "") ?? "utf-8").lowercased()
        let text = decode(bytes, charset: charset)
        if type.hasPrefix("text/html") { html.append(text) } else { plain.append(text) }
    }

    private static func decode(_ bytes: Data, charset: String) -> String {
        let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        if cf != kCFStringEncodingInvalidId {
            let ns = CFStringConvertEncodingToNSStringEncoding(cf)
            if let s = String(data: bytes, encoding: String.Encoding(rawValue: ns)) { return s }
        }
        return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) ?? ""
    }

    private static func quotedPrintable(_ s: String) -> Data {
        var out = Data()
        let bytes = Array(s.data(using: .isoLatin1) ?? Data())
        var i = 0
        func hex(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: return b - 48
            case 65...70: return b - 55
            case 97...102: return b - 87
            default: return nil
            }
        }
        while i < bytes.count {
            let b = bytes[i]
            if b == 61 {   // "="
                if i + 1 < bytes.count, bytes[i + 1] == 13 || bytes[i + 1] == 10 {   // soft line break
                    i += bytes[i + 1] == 13 && i + 2 < bytes.count && bytes[i + 2] == 10 ? 3 : 2
                    continue
                }
                if i + 2 < bytes.count, let h = hex(bytes[i + 1]), let l = hex(bytes[i + 2]) {
                    out.append(h << 4 | l); i += 3; continue
                }
            }
            out.append(b); i += 1
        }
        return out
    }

    /// "=?UTF-8?B?...?=" and "=?utf-8?Q?...?=" header words.
    static func decodeWords(_ s: String) -> String {
        guard s.contains("=?"), let re = try? NSRegularExpression(pattern: #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#) else {
            return reencode(s)
        }
        var result = ""
        var last = s.startIndex
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let whole = Range(m.range, in: s), let cs = Range(m.range(at: 1), in: s),
                  let enc = Range(m.range(at: 2), in: s), let txt = Range(m.range(at: 3), in: s) else { continue }
            let between = s[last..<whole.lowerBound]
            if !between.trimmingCharacters(in: .whitespaces).isEmpty || result.isEmpty { result += reencode(String(between)) }
            let payload = String(s[txt])
            let data: Data
            if s[enc].lowercased() == "b" {
                data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) ?? Data()
            } else {
                data = quotedPrintable(payload.replacingOccurrences(of: "_", with: " "))
            }
            result += decode(data, charset: String(s[cs]).lowercased())
            last = whole.upperBound
        }
        result += reencode(String(s[last...]))
        return result
    }

    /// Raw 8-bit header text came in as Latin-1; most of it is really UTF-8.
    private static func reencode(_ s: String) -> String {
        guard let bytes = s.data(using: .isoLatin1) else { return s }
        return String(data: bytes, encoding: .utf8) ?? s
    }

    static func stripHTML(_ html: String) -> String {
        var s = html.replacingOccurrences(of: #"(?is)<(style|script|head)[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<br\s*/?>|</p>|</div>|</tr>|</h\d>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&zwnj;": "", "&#8203;": ""]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        s = s.replacingOccurrences(of: #"&#\d+;"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        return s
    }
}
