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

    func pause() {
        for account in accounts { stop(account.address) }
    }

    private func stop(_ address: String) {
        sessions[address] = nil
        watchers.removeValue(forKey: address)?.stop()
    }

    var watching: Bool { status.values.contains("Watching") }

    func startAll() {
        for account in accounts { start(account) }
    }

    /// Gmail's selected mailbox can lag behind the inbox. Only refresh it
    /// during a pending shortcut, using the existing authenticated connection.
    @discardableResult
    func setLookupActive(_ active: Bool) -> Bool {
        var available = false
        for (address, watcher) in watchers where watcher.account.host == "imap.gmail.com" {
            guard !active || status[address] != "Reconnect" else { continue }
            watcher.setLookupActive(active)
            available = true
        }
        return available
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
        CodeStore.shared.remove(source: "Email", recipient: address)
        Grabber.shared.sourcesChanged()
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
                    Grabber.shared.sourcesChanged()
                }
            },
            onMessage: { items in
                DispatchQueue.main.async {
                    guard Email.shared.sessions[address] == session else { return }
                    if let newest = CodeStore.shared.insertBatch(items) {
                        Email.shared.onCode?(newest)
                    } else { Grabber.shared.sourcesChanged() }
                }
            })
        watchers[account.address] = watcher
        watcher.start()
    }
}

/// One sleeping worker per connected account. Prefer IMAP IDLE and fall back
/// to a single UID search per interval when the server does not support it.
final class IMAPWatcher {
    typealias MessageHandler = ([InboxItem]) -> Void

    let account: EmailAccount
    private let password: String
    private let onStatus: (String) -> Void
    private let onMessage: MessageHandler
    private var stopped: Bool { Thread.current.isCancelled }
    private var thread: Thread?
    private let lock = NSLock()
    private var active: IMAPConnection?
    private var lookingUp = false
    private var wake: DispatchSemaphore?

    init(account: EmailAccount, password: String, onStatus: @escaping (String) -> Void, onMessage: @escaping MessageHandler) {
        self.account = account
        self.password = password
        self.onStatus = onStatus
        self.onMessage = onMessage
    }

    func start(connect: @escaping (String) -> IMAPConnection? = { IMAPConnection(host: $0) }) {
        let t = Thread { [weak self] in self?.run(connect: connect) }
        t.name = "Codes IMAP"
        thread = t
        t.start()
    }

    func stop() {
        thread?.cancel()
        lock.lock()
        wake?.signal()
        active?.close()
        lock.unlock()
    }

    func setLookupActive(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard lookingUp != value else { return }
        lookingUp = value
        wake?.signal()
    }

    /// Register the wait and sample demand under one lock. A shortcut that
    /// arrives during a network command must also prevent the following sleep.
    private func nextWait() -> (lookup: Bool, signal: DispatchSemaphore) {
        lock.lock()
        defer { lock.unlock() }
        let signal = DispatchSemaphore(value: 0)
        wake = signal
        if stopped { signal.signal() }
        return (lookingUp, signal)
    }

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

    private func run(connect: (String) -> IMAPConnection?) {
        let started = Date()
        var backoff: TimeInterval = 5
        var cursor: Int?
        var openingBoundary: Int?
        while !stopped {
            if let conn = connect(account.host) {
                lock.lock()
                active = conn
                lock.unlock()
                defer {
                    conn.close()
                    lock.lock()
                    active = nil
                    lock.unlock()
                }
                if stopped { break }
                do {
                    try conn.login(account.address, password)
                    var idle = try conn.supportsIdle()
                    let latest = try conn.selectInbox()
                    if cursor == nil { openingBoundary = latest }
                    var next = min(cursor ?? latest, latest)
                    cursor = next
                    onStatus("Watching")
                    backoff = 5
                    while !stopped {
                        let wait = nextWait()
                        let start = ProcessInfo.processInfo.systemUptime
                        let revision = conn.revision
                        var uids = try wait.lookup ? conn.refreshUIDs(from: next) : conn.uidsFrom(next)
                        // The first EXAMINE counts deliveries during login as
                        // existing mail. Check that gap once, on explicit demand.
                        if wait.lookup, uids.isEmpty, let boundary = openingBoundary {
                            if Date().timeIntervalSince(started) < CodeStore.freshness {
                                uids = try conn.arrivalsDuringLogin(before: boundary, since: started)
                            }
                            openingBoundary = nil
                        }
                        // A single PEEK for the batch. Publish it atomically so a
                        // resend never triggers a fill with the superseded code.
                        if let last = uids.last {
                            let messages = try conn.fetch(uids: Array(uids.suffix(32)))
                            guard !stopped else { break }
                            let received = Date()
                            let items = messages.reversed().compactMap { data -> InboxItem? in
                                autoreleasepool {
                                    InboxItem(mail: Mime.parse(data), source: "Email", account: account.address, now: received)
                                }
                            }
                            if !items.isEmpty {
                                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                                Log.write("mail \(wait.lookup ? "refresh" : "watch") • fetched and parsed in \(ms) ms")
                                onMessage(items)
                            }
                            // UIDNEXT can move before the body is available.
                            // Keep the cursor for the next check on an empty PEEK.
                            if !messages.isEmpty {
                                next = max(next, last + 1)
                                cursor = next
                            }
                        }
                        if stopped { break }
                        // A new arrival can be announced during SEARCH or FETCH.
                        // It need not be announced again by the next IDLE.
                        if conn.revision != revision || wait.signal.wait(timeout: .now()) == .success { continue }
                        if wait.lookup || !idle {
                            _ = wait.signal.wait(timeout: .now() + (wait.lookup ? 0.35 : 3))
                        } else {
                            idle = try conn.idle(wake: wait.signal)
                        }
                    }
                } catch IMAPConnection.Failure.rejected {
                    onStatus("Reconnect")
                    return
                } catch {
                    onStatus("Reconnecting…")
                }
            } else {
                onStatus("Offline, retrying…")
            }
            if stopped { break }
            let wait = nextWait()
            _ = wait.signal.wait(timeout: .now() + (wait.lookup ? 1 : backoff))
            backoff = min(backoff * 2, 120)
        }
    }
}

/// A blocking IMAP-over-TLS connection.
final class IMAPConnection {
    enum Failure: Error { case closed, rejected, timedOut, protocolError(String) }

    /// The production initializer always uses TLS. The test transport feeds
    /// fragmented, synthetic responses into the same wire reader.
    struct Transport {
        let send: (Data, @escaping (Bool) -> Void) -> Void
        let receive: (@escaping (Data?) -> Void) -> Void
        let close: () -> Void
    }

    private let transport: Transport
    private var pendingRead: OperationResult?
    private var buffer = [UInt8]()
    private var tagNumber = 0
    private var messageCount: Int?
    private(set) var revision: UInt = 0

    convenience init?(host: String, port: UInt16 = 993) {
        guard let port = NWEndpoint.Port(rawValue: port) else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tls)
        connection.start(queue: DispatchQueue.global(qos: .utility))
        self.init(transport: Transport(send: { data, done in
            connection.send(content: data, completion: .contentProcessed { error in done(error == nil) })
        }, receive: { done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in done(data) }
        }, close: { connection.cancel() }))
    }

    init?(transport: Transport) {
        self.transport = transport
        guard let greeting = try? readLine(), greeting.hasPrefix("* OK") else { close(); return nil }
    }

    func close() { transport.close() }

    func login(_ user: String, _ password: String) throws {
        let (_, ok) = try command("LOGIN \(quote(user)) \(quote(password))")
        if !ok { throw Failure.rejected }
    }

    /// Returns UIDNEXT: the UID the next message will get.
    func selectInbox() throws -> Int {
        let (lines, ok) = try command("EXAMINE INBOX")
        guard ok else { throw Failure.protocolError("EXAMINE") }
        for line in lines {
            if let r = line.range(of: #"UIDNEXT (\d+)"#, options: .regularExpression) {
                return Int(line[r].dropFirst(8)) ?? 1
            }
        }
        // No UIDNEXT: start from the newest message's UID.
        return (try uidsFrom(1).max() ?? 0) + 1
    }

    func supportsIdle() throws -> Bool {
        let info = try command("CAPABILITY")
        return info.ok && info.lines.contains { line in
            line.uppercased().split(separator: " ").contains("IDLE")
        }
    }

    /// RFC 2177. Do not send DONE until the continuation arrives. A server may
    /// send EXISTS even before "+", or keepalives while we wait. A timeout uses
    /// the outstanding receive for the tagged completion, never a competing read.
    func idle(renewAfter seconds: TimeInterval = 20 * 60, wake: DispatchSemaphore? = nil) throws -> Bool {
        let tag = nextTag()
        try send("\(tag) IDLE")
        let initial = revision
        while true {
            let line = try readLine()
            if line.hasPrefix("+") { break }
            if line.hasPrefix(tag + " ") { return false }
        }
        let deadline = DispatchTime.now() + seconds
        while revision == initial {
            do {
                let line = try readLine(until: deadline, wake: wake)
                if line.hasPrefix(tag + " ") { return false }
                if DispatchTime.now() >= deadline { break }
            } catch Failure.timedOut { break }
        }
        try send("DONE")
        while true {
            let line = try readLine()
            if line.hasPrefix(tag + " ") { return line.dropFirst(tag.count + 1).hasPrefix("OK") }
        }
    }

    /// Reopen read-only to get a fresh UIDNEXT even when IDLE and SEARCH
    /// still see an older snapshot. A small range can go straight to PEEK.
    /// Missing UIDs are ignored by IMAP. Bound large gaps via the usual search.
    func refreshUIDs(from next: Int) throws -> [Int] {
        let latest = try selectInbox()
        guard latest > next else { return [] }
        if latest - next <= 32 { return Array(next..<latest) }
        return try uidsFrom(next)
    }

    /// Ask for receipt times only. Never fetch pre-session bodies to fill the
    /// gap between starting the watcher and learning the first UIDNEXT.
    func arrivalsDuringLogin(before boundary: Int, since start: Date) throws -> [Int] {
        guard boundary > 1 else { return [] }
        let window = max(1, boundary - 8)..<boundary
        let (lines, ok) = try command("UID FETCH \(window.lowerBound):\(boundary - 1) (UID INTERNALDATE)")
        guard ok else { return [] }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        // INTERNALDATE has whole-second precision.
        let cutoff = floor(start.timeIntervalSince1970)
        return lines.compactMap { line -> Int? in
            guard let id = line.range(of: #"\bUID \d+\b"#, options: [.regularExpression, .caseInsensitive]),
                  let uid = Int(line[id].dropFirst(4)), window.contains(uid),
                  let field = line.range(of: "INTERNALDATE \"", options: .caseInsensitive),
                  let end = line[field.upperBound...].firstIndex(of: "\""),
                  let received = format.date(from: line[field.upperBound..<end].trimmingCharacters(in: .whitespaces)),
                  received.timeIntervalSince1970 >= cutoff else { return nil }
            return uid
        }.sorted()
    }

    func uidsFrom(_ next: Int) throws -> [Int] {
        let (lines, ok) = try command("UID SEARCH UID \(next):*")
        guard ok else { throw Failure.closed }
        var out: [Int] = []
        for line in lines where line.hasPrefix("* SEARCH") {
            out += line.dropFirst(8).split(separator: " ").compactMap { Int($0) }
        }
        // "n:*" always matches the newest message, even when it's older than n.
        return out.filter { $0 >= next && $0 <= 4294967295 }.sorted()
    }

    /// The first 256 KB of the message, which is plenty for a code.
    func fetch(uids: [Int]) throws -> [Data] {
        guard (1...32).contains(uids.count), uids.allSatisfy({ (1...4294967295).contains($0) }) else {
            throw Failure.protocolError("UID")
        }
        let tag = nextTag()
        let sequence = uids.map(String.init).joined(separator: ",")
        try send("\(tag) UID FETCH \(sequence) (BODY.PEEK[]<0.262144>)")
        var bodies = [Data]()
        while true {
            let line = try readLine()
            if line.hasPrefix(tag + " ") {
                guard line.dropFirst(tag.count + 1).hasPrefix("OK") else { throw Failure.closed }
                break
            }
            if line.hasSuffix("}"), let open = line.lastIndex(of: "{"),
               let size = Int(line[line.index(after: open)..<line.index(before: line.endIndex)]) {
                guard bodies.count < uids.count, size <= 262144 else { throw Failure.closed }
                bodies.append(Data(try readBytes(size)))
            }
        }
        return bodies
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
            guard lines.count < 4096 else { throw Failure.closed }
            lines.append(line)
        }
    }

    private func send(_ line: String) throws {
        let op = OperationResult()
        transport.send(Data((line + "\r\n").utf8)) { ok in op.finish(ok ? Data() : nil) }
        _ = try op.wait()
    }

    private final class OperationResult: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0)
        private var value: Data?
        func finish(_ bytes: Data?) { value = bytes; semaphore.signal() }
        func wait(until deadline: DispatchTime = .now() + 15) throws -> Data {
            guard semaphore.wait(timeout: deadline) == .success else { throw Failure.timedOut }
            guard let value else { throw Failure.closed }
            return value
        }
    }

    private func fill(until deadline: DispatchTime = .now() + 15, wake: DispatchSemaphore? = nil) throws {
        let op: OperationResult
        if let pendingRead { op = pendingRead }
        else {
            op = OperationResult()
            pendingRead = op
            transport.receive {
                op.finish($0)
                wake?.signal()
            }
        }
        // Only the wait after IDLE's "+" is interruptible. If the shortcut
        // wins, leave the receive pending for DONE's reply, just like renewal.
        // Each IDLE gets a new semaphore so late signals cannot end the next one.
        if let wake { _ = wake.wait(timeout: deadline) }
        let bytes = try op.wait(until: wake == nil ? deadline : .now())
        pendingRead = nil
        guard !bytes.isEmpty, buffer.count < 1024 * 1024 else { throw Failure.closed }
        buffer.append(contentsOf: bytes)
    }

    private func readLine(until deadline: DispatchTime = .now() + 15, wake: DispatchSemaphore? = nil) throws -> String {
        while true {
            if let i = buffer.firstIndex(of: 10) {
                let end = i > 0 && buffer[i - 1] == 13 ? i - 1 : i
                let line = String(decoding: buffer[..<end], as: UTF8.self)
                buffer.removeFirst(i + 1)
                if line.hasPrefix("* BYE") { throw Failure.closed }
                if line.hasPrefix("* "), line.utf8.count < 50 {
                    let parts = line.split(separator: " ")
                    if parts.count == 3, let number = Int(parts[1]), number >= 0 {
                        switch parts[2].uppercased() {
                        case "EXISTS":
                            if number != messageCount { revision &+= 1 }
                            messageCount = number
                        case "EXPUNGE":
                            messageCount = messageCount.map { max(0, $0 - 1) }
                        default: break
                        }
                    }
                }
                return line
            }
            try fill(until: deadline, wake: wake)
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
        var recipient = ""
        var actions: [(MailAction.Kind, URL)] = []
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
        for key in ["delivered-to", "to"] {
            guard var address = headers[key]?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            if let open = address.lastIndex(of: "<"), address.last == ">" { address = String(address[address.index(after: open)...].dropLast()) }
            if !MailAction.domain(address).isEmpty { msg.recipient = address.lowercased(); break }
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
        msg.actions = MailAction.extract(subject: msg.subject, plain: text, html: html)
        msg.body = MailAction.withoutURLs(text.isEmpty ? htmlText : text + "\n" + htmlText)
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
        guard !(headers["content-disposition"]?.lowercased().hasPrefix("attachment") ?? false),
              plain.count + html.count < 24 else { return }
        let type = (headers["content-type"] ?? "text/plain").lowercased()
        if type.hasPrefix("multipart/"), depth < 6, let boundary = param("boundary", in: headers["content-type"] ?? "") {
            let parts = body.components(separatedBy: "--" + boundary)
            for part in parts.dropFirst().prefix(32) {
                if part.hasPrefix("--") { break }
                let (h, b) = split(part.hasPrefix("\r\n") ? String(part.dropFirst()) : part.hasPrefix("\n") ? String(part.dropFirst()) : part)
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
