import Foundation

/// A deterministic IMAP server transcript. It never binds a port or reads mail.
private final class Transcript {
    private var packets: [Data] = [Data("* OK hello\r\n".utf8)]
    private var reader: ((Data?) -> Void)?
    private(set) var sent = [String]()
    var respond: (String) -> [String] = { _ in [] }
    var onWait: (() -> Void)?

    func connect() -> IMAPConnection {
        let wire = IMAPConnection.Transport(send: { [self] data, done in
            let command = String(decoding: data.dropLast(2), as: UTF8.self)
            sent.append(command)
            packets += respond(command).map { Data($0.utf8) }
            if let reader, !packets.isEmpty {
                self.reader = nil
                reader(packets.removeFirst())
            }
            done(true)
        }, receive: { [self] done in
            check("no concurrent IMAP reads", reader == nil)
            if packets.isEmpty { reader = done; onWait?() } else { done(packets.removeFirst()) }
        }, close: { [self] in reader?(nil); reader = nil })
        return IMAPConnection(transport: wire)!
    }
}

func testInbox() {
    do {
        let server = Transcript()
        let raw = "From: GitHub <notice@github.com>\r\nTo: Person <test@example.com>\r\nSubject: Login\r\n\r\nYour code is 004817."
        server.respond = { command in
            switch command {
            case "c1 CAPABILITY": return ["* CAPABILITY IMAP4rev1 IDLE\r\nc1 OK ready\r\n"]
            case "c2 EXAMINE INBOX": return ["* 42 EXISTS\r\n* OK [UIDNEXT 90]\r\nc2 OK\r\n"]
            case "c3 IDLE": return ["+ waiting\r", "\n* OK keep alive\r\n* 43 EXI", "STS\r\n"]
            case "DONE": return ["c3 OK done\r\n"]
            case "c4 UID SEARCH UID 90:*": return ["* SEARCH 80 90\r\nc4 OK\r\n"]
            case "c5 UID FETCH 90 (BODY.PEEK[]<0.262144>)":
                return ["* 43 FETCH (BODY[]<0> {\(raw.utf8.count)}\r\n", raw, ")\r\nc5 OK\r\n"]
            default: check("expected IMAP command", false); return ["* BYE\r\n"]
            }
        }
        let connection = server.connect()
        check("server supports IDLE", try connection.supportsIdle())
        check("read-only INBOX cursor", try connection.selectInbox() == 90)
        check("IDLE with fragmented continuation and keepalive", try connection.idle(renewAfter: 1))
        check("new UIDs only", try connection.uidsFrom(90) == [90])
        let data = try connection.fetch(uids: [90]).first!
        let mail = Mime.parse(data)
        let event = InboxItem(mail: mail, source: "Email")
        expect("arriving code", event?.code, "004817")
        expect("host from From address", event?.senderHost, "github.com")
        expect("address from To", event?.recipient, "test@example.com")
        connection.close()
        let arrivals = Transcript()
        arrivals.respond = { command in
            if command == "c1 UID FETCH 91,92 (BODY.PEEK[]<0.262144>)" {
                return ["* 43 FETCH (BODY[]<0> {3}\r\nold)\r\n* 44 FETCH (BODY[]<0> {3}\r\nnew)\r\n",
                        "* 45 EXISTS\r\nc1 OK\r\n"]
            }
            return ["* BYE\r\n"]
        }
        let batch = arrivals.connect()
        let prior = batch.revision
        check("one fetch for both resends",try batch.fetch(uids:[91,92]) == [Data("old".utf8),Data("new".utf8)])
        check("arrival during FETCH triggers another search",batch.revision > prior)
        batch.close()
        for (name, packets, result) in [
            ("IDLE renewal", ["+ go\r\n"], true),
            ("early EXISTS", ["* 1 EXISTS\r\n+ go\r\n"], true),
            ("IDLE refusal", ["c1 BAD IDLE unsupported\r\n"], false)
        ] {
            let stub = Transcript()
            stub.respond = { $0 == "c1 IDLE" ? packets : ["c1 OK idle ended\r\n"] }
            let conn = stub.connect()
            check(name, try conn.idle(renewAfter: 0.003) == result)
            check("DONE only after continuation", stub.sent == (result ? ["c1 IDLE", "DONE"] : ["c1 IDLE"]))
            conn.close()
        }
        try testShortcutRefresh()
        testWatcherLookup()
    } catch { check("valid IMAP transcript", false) }

    let now = Date()
    for (label, path, purpose) in [
        ("Click here to sign in", "auth", MailAction.Kind.signIn),
        ("Verify your email", "verify", .verify),
        ("Reset your password", "password/reset", .reset)
    ] {
        let body = """
        From: Service <noreply@github.com>
        To: a@example.com
        Subject: \(label)
        Content-Type: text/html

        <a title='action' href="https://github.com/\(path)?token=012345&amp;id=45"><b>\(label)</b></a>
        <a href="https://github.com/unsubscribe?token=other">Unsubscribe</a>
        """
        let mail = Mime.parse(Data(body.utf8))
        check("one relevant link", mail.actions.count == 1 && mail.actions.first?.0 == purpose)
        let item = InboxItem(mail: mail, source: "Email", received: now, now: now)
        check("no digits from href", item?.code == nil && item?.links.first?.host == "github.com")
        expect("plain link", MailAction.extract(subject: label, plain: "Click here\nhttps://github.com/\(path)?token=abc.", html: []).first?.0.rawValue, purpose.rawValue)
        check("discard expired link", InboxItem(mail: mail, source: "Email", received: now.addingTimeInterval(-181), now: now) == nil)
    }
    for bad in ["http://github.com/login", "https://github.com@evil.example/auth", "javascript:alert(1)",
                "https://github.com/auth?return=https%253A%252F%252Fevil.example",
                "https://github.com/login?next=javascript%3Aalert(1)",
                "https://github.com:8000/login", "https://127.0.0.1/auth", "https://xn--8fi.example/auth",
                "https://github.com/%75nsubscribe", "https://github.com/login?redirect=https%3A%2F%2Fexample.net",
                "https://github.com\\@foo.example/login", "https://github.com/auth\u{a}something"] {
        check("reject unsafe link", MailAction.candidate(bad) == nil)
    }
    expect("plain URL token ignored", Otp.codeIn(MailAction.withoutURLs("Login at https://github.com/?token=012345")), nil)
    expect("amount near keyword", Otp.codeIn("Verify a transaction of USD 4500"), nil)
    expect("two equally plausible codes", Otp.codeIn("Code 123456 or code 654321"), nil)
    expect("Arabic digits", Otp.codeIn("رمز التحقق ٠١٢٣٤٥"), "012345")
    expect("distant numbers ignored", Otp.codeIn("Verification " + String(repeating: "abc ", count: 40) + "94107"), nil)
    let bound = InboxItem(message: "Your login code is 082104.\n\n@github.com #082104", received: now, now: now)
    expect("domain-bound message", bound?.senderHost, "github.com")
    check("conflicting domain-bound message", InboxItem(message:"Verification code 222222\n@github.com #999999", received:now, now:now) == nil)
    check("require last line", Otp.boundSMS("@github.com #123456\nOther content") == nil)
    check("reject lookalike format", Otp.boundSMS("@github.com#123456") == nil)
    let store = CodeStore()
    let earlier = InboxItem(message:"Your GitHub verification code is 225301.", received:now.addingTimeInterval(-15), now:now)!
    let later = InboxItem(message:"Your GitHub verification code is 885192.",received:now, now:now)!
    check("batch keeps newest",store.insertBatch([earlier,later])?.code == "885192")
    check("no superseded rows",Routing.fresh(store.recent, now:now).map(\.code) == ["885192"])
    store.clear()
    let item = InboxItem(message: "Your GitHub verification code is 012345.", received: now, now: now)!
    let first = store.insert(item)
    expect("new SMS", first?.code, "012345")
    expect("SMS sender inferred", first?.from, "GitHub")
    check("repeated message ignored", store.insert(item) == nil)
    store.markUsed("012345", id: first?.id)
    check("used item stays used", store.insert(item) == nil && store.recent.first?.used == true)
    store.remove(source: "Messages")
    check("source disabled", store.recent.isEmpty)
}

private func testShortcutRefresh() throws {
    let server = Transcript()
    let shortcut = DispatchSemaphore(value: 0)
    var waiting = false
    server.onWait = {
        waiting = true
        shortcut.signal()
    }
    server.respond = { command in
        switch command {
        case "c1 EXAMINE INBOX": return ["* 10 EXISTS\r\n* OK [UIDNEXT 90]\r\nc1 OK\r\n"]
        case "c2 IDLE": return ["+ waiting\r\n* OK still", " here\r\n"]
        case "DONE":
            check("shortcut wakes an outstanding read", waiting)
            return ["* OK leaving\r\nc2 OK done\r\n"]
        // Same message count. No unsolicited EXISTS, even on DONE.
        case "c3 EXAMINE INBOX": return ["* 10 EXISTS\r\n* OK [UIDNEXT 93]\r\nc3 OK\r\n"]
        case "c4 UID FETCH 90,91,92 (BODY.PEEK[]<0.262144>)":
            return ["* 9 FETCH (UID 90 BODY[]<0> {3}\r\nold)\r\n* 10 FETCH (UID 92 BODY[]<0> {3}\r\nnew)\r\nc4 OK\r\n"]
        case "c5 EXAMINE INBOX": return ["* OK [UIDNEXT 93]\r\nc5 OK\r\n"]
        case "c6 EXAMINE INBOX": return ["* OK [UIDNEXT 5000]\r\nc6 OK\r\n"]
        case "c7 UID SEARCH UID 93:*": return ["* SEARCH 92 299 4999\r\nc7 OK\r\n"]
        case "c8 UID FETCH 82:89 (UID INTERNALDATE)":
            return ["* 5 FETCH (UID 82 INTERNALDATE \"31-Dec-2026 11:59:59 +0000\")\r\n",
                    "* 6 FETCH (INTERNALDATE \"31-Dec-2026 17:00:00 +0500\" UID 85)\r\n",
                    "* 7 FETCH (UID 86 INTERNALDATE \"bad\")\r\n",
                    "* 8 FETCH (UID 89 INTERNALDATE \"31-Dec-2026 12:00:01 +0000\")\r\nc8 OK\r\n"]
        default: check("expected refresh command", false); return ["* BYE\r\n"]
        }
    }
    let conn = server.connect()
    defer { conn.close() }
    let next = try conn.selectInbox()
    let before = DispatchTime.now()
    check("shortcut ends IDLE", try conn.idle(renewAfter: 2, wake: shortcut))
    check("no wait for server notification", DispatchTime.now() < before + 1)
    let uids = try conn.refreshUIDs(from: next)
    check("no search on short refresh", uids == [90, 91, 92])
    let bodies = try conn.fetch(uids: uids)
    check("refresh handles UID gaps and resends", bodies == [Data("old".utf8), Data("new".utf8)])
    check("no repeat fetch", try conn.refreshUIDs(from: 93).isEmpty)
    check("large UID jump uses bounded search path", try conn.refreshUIDs(from: 93) == [299, 4999])
    let launch = ISO8601DateFormatter().date(from: "2026-12-31T12:00:00Z")!
    check("only deliveries during login", try conn.arrivalsDuringLogin(before: 90, since: launch) == [85, 89])
    check("empty mailbox", try conn.arrivalsDuringLogin(before: 1, since: launch) == [])
}

/// Exercise the real worker and its cross-thread wakeup. This mailbox never
/// sends EXISTS after the initial selection, and the first body fetch is empty.
private func testWatcherLookup() {
    let server = Transcript()
    let idle = DispatchSemaphore(value: 0)
    let delivered = DispatchSemaphore(value: 0)
    let raw = "From: GitHub <login@github.com>\r\nSubject: Your verification code is 004817\r\n\r\n"
    server.onWait = { idle.signal() }
    server.respond = { command in
        let tag = command.prefix { $0 != " " }
        switch command {
        case "c1 LOGIN \"test@example.org\" \"fixture\"": return ["c1 OK\r\n"]
        case "c2 CAPABILITY": return ["* CAPABILITY IMAP4rev1 IDLE\r\nc2 OK\r\n"]
        case "c3 EXAMINE INBOX": return ["* 42 EXISTS\r\n* OK [UIDNEXT 90]\r\nc3 OK\r\n"]
        case "c4 UID SEARCH UID 90:*": return ["* SEARCH 89\r\nc4 OK\r\n"]
        case "c5 IDLE", "c11 IDLE": return ["+ waiting\r\n"]
        case "DONE": return ["c5 OK done\r\n"]
        case "c6 EXAMINE INBOX", "c8 EXAMINE INBOX":
            return ["* OK [UIDNEXT 91]\r\n\(tag) OK\r\n"]
        case "c7 UID FETCH 90 (BODY.PEEK[]<0.262144>)": return ["c7 OK\r\n"]
        case "c9 UID FETCH 90 (BODY.PEEK[]<0.262144>)":
            return ["* 43 FETCH (UID 90 BODY[]<0> {\(raw.utf8.count)}\r\n", raw, ")\r\nc9 OK\r\n"]
        case "c10 UID SEARCH UID 91:*": return ["* SEARCH 90\r\nc10 OK\r\n"]
        default: return ["* BYE\r\n"]
        }
    }
    let watcher = IMAPWatcher(account: EmailAccount(address: "test@example.org", host: "imap.gmail.com"),
        password: "fixture", onStatus: { _ in }, onMessage: { batch in
            if batch.compactMap(\.code) == ["004817"] { delivered.signal() }
        })
    watcher.start { _ in server.connect() }
    defer { watcher.stop() }
    guard idle.wait(timeout: .now() + 2) == .success else { check("watcher begins IDLE", false); return }
    watcher.setLookupActive(true)
    check("shortcut wakes watcher and retries empty PEEK", delivered.wait(timeout: .now() + 2) == .success)
    watcher.setLookupActive(false)
    check("watcher returns to IDLE on same connection", idle.wait(timeout: .now() + 2) == .success)
}

import SQLite3

func testLocalInboxes() {
    let now = Date()
    let encoded = Data("From: GitHub <login@github.com>\nSubject: GitHub\n\nVerification code 012345".utf8).base64EncodedString()
    let pipe = "2 \(encoded)\n181 \(encoded)\n10 malformed\n"
    let items = AppleMail.decode(Data(pipe.utf8), now: now)
    check("Apple Mail fresh messages only", items.count == 1 && items.first?.code == "012345" && items.first?.source == "Apple Mail")
    var handle: OpaquePointer?
    guard sqlite3_open(":memory:", &handle) == SQLITE_OK, let db = handle else { check("test database", false); return }
    defer { sqlite3_close(db) }
    let timestamp = Int64(now.addingTimeInterval(-15).timeIntervalSinceReferenceDate * 1e9)
    let old = Int64(now.addingTimeInterval(-200).timeIntervalSinceReferenceDate * 1e9)
    let text = "Your Slack login code is 789012"
    var bytes = Data([4,11]) + Data("streamtyped".utf8) + Data([0x84,8]) + Data("NSString".utf8)
    bytes.append(contentsOf: [1,0x94,0x84,1,0x2b,UInt8(text.utf8.count)])
    bytes.append(Data(text.utf8))
    let blob = bytes.map { String(format:"%02x", $0) }.joined()
    let fixture = """
        CREATE TABLE message (date INT, text TEXT, attributedBody BLOB, is_from_me INT);
        INSERT INTO message VALUES (\(timestamp), 'Your GitHub verification code is 186436', NULL, 0),
            (\(timestamp), 'Your code is 321321', NULL, 1),
            (\(timestamp), 'Hello there', NULL, 0),
            (\(timestamp), NULL, X'\(blob)', 0),
            (\(old), 'Your code is 738201', NULL, 0);
        """
    check("create Messages fixtures", sqlite3_exec(db, fixture, nil, nil, nil) == SQLITE_OK)
    let messages = try? MessagesReader.recent(in: db, since: .distantPast, now: now)
    check("recent incoming, plain and attributed", messages?.compactMap(\.code).sorted() == ["186436","789012"])
    check("truncated typedstream", MessagesReader.plainText(in: bytes.dropLast(1)) == nil)
    check("wrong typedstream", MessagesReader.plainText(in: Data("NSString".utf8)) == nil)
    let closed = Transcript()
    closed.respond = { _ in ["+ idling\r\n* BYE server closing\r\n"] }
    do { _ = try closed.connect().idle(renewAfter: 0.01); check("IDLE disconnect", false) }
    catch IMAPConnection.Failure.closed { check("IDLE disconnect", true) }
    catch { check("IDLE expected closed", false) }
}
