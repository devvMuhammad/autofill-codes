import AppKit
import SQLite3

/// Optional on-demand sources. No database or Apple event activity at launch
/// or while idle. Disabling a source invalidates all its pending reads.
@MainActor final class LocalInbox: ObservableObject {
    static let shared = LocalInbox()

    enum Source: String, CaseIterable {
        case mail = "Apple Mail", messages = "Messages"
        var setting: String { self == .mail ? "useAppleMail" : "useMessages" }
        var detail: String {
            switch self {
            case .mail: return "Check recent email while Mail is running. Requires Automation."
            case .messages: return "Check incoming iMessages and forwarded texts. Requires Full Disk Access."
            }
        }
        var permission: String { self == .mail ? "Privacy_Automation" : "Privacy_AllFiles" }
    }
    @Published private(set) var enabled = Set(Source.allCases.filter { UserDefaults.standard.bool(forKey: $0.setting) })
    @Published private(set) var issues: [Source:String] = [:]
    private var epochs = [Source:UInt]()
    private var checks = [Source:Task<Void,Never>]()

    func set(_ source: Source, enabled value: Bool) {
        UserDefaults.standard.set(value, forKey: source.setting)
        epochs[source, default: 0] &+= 1
        issues[source] = nil
        if value { enabled.insert(source) }
        else {
            enabled.remove(source)
            checks.removeValue(forKey: source)?.cancel()
            CodeStore.shared.remove(source: source.rawValue)
            Grabber.shared.sourcesChanged()
        }
    }

    func check(_ ctx: FrontContext) {
        stop()
        guard !ctx.prompt.setup else { return }
        for source in enabled {
            guard ctx.hint == .unknown || ctx.hint == (source == .mail ? .email : .sms) else { continue }
            let epoch = epochs[source, default: 0]
            checks[source] = Task {
                // In one shortcut session, ask Mail only for messages newer
                // than the last read. A new shortcut always starts a fresh query.
                var since = Date().addingTimeInterval(-CodeStore.freshness)
                var lastChange: Date?
                while !Task.isCancelled {
                    let before = Date()
                    let cutoff = max(since, before.addingTimeInterval(-CodeStore.freshness))
                    let items: [InboxItem]
                    do {
                        if source == .mail {
                            guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty else {
                                issues[source] = "Open Mail to check this inbox."
                                Grabber.shared.sourcesChanged()
                                return
                            }
                            let result = await background { Result { try AppleMail.recent(since: cutoff) } }
                            items = try result.get()
                        } else {
                            let old = lastChange
                            let result = await background { Result { try MessagesReader.read(since: cutoff, ifChangedSince: old) } }
                            (items, lastChange) = try result.get()
                        }
                    } catch {
                        guard !Task.isCancelled, epochs[source] == epoch else { return }
                        issues[source] = source == .mail ? "Check Automation permission for Mail." : "Check Full Disk Access for Codes."
                        Grabber.shared.sourcesChanged()
                        return
                    }
                    guard !Task.isCancelled, epochs[source] == epoch, enabled.contains(source) else { return }
                    if issues[source] != nil { issues[source] = nil; Grabber.shared.sourcesChanged() }
                    if !items.isEmpty {
                        CodeStore.shared.insertBatch(items)
                        Grabber.shared.sourcesChanged()
                    }
                    since = before.addingTimeInterval(-3)
                    do { try await Task.sleep(nanoseconds: source == .mail ? 2_500_000_000 : 600_000_000) }
                    catch { return }
                }
            }
        }
    }

    func stop() {
        for task in checks.values { task.cancel() }
        checks.removeAll()
    }
}

enum LocalInboxError: Error { case unavailable }

enum MessagesReader {
    private static let query = """
        SELECT date, text, CASE WHEN text IS NULL OR text = '' THEN attributedBody END
        FROM message WHERE is_from_me = 0 AND date > ?
        AND (length(text) BETWEEN 1 AND 4096 OR ((text IS NULL OR text = '') AND length(attributedBody) BETWEEN 1 AND 16384))
        ORDER BY date DESC LIMIT 20
        """

    static func read(since: Date, ifChangedSince last: Date?) throws -> ([InboxItem], Date?) {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db").path
        let date = [path, path + "-wal"].compactMap {
            (try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate]) as? Date
        }.max()
        if let date, date == last { return ([], date) }
        var db: OpaquePointer?
        let status = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(db) }
        guard status == SQLITE_OK, let db else { throw LocalInboxError.unavailable }
        sqlite3_busy_timeout(db, 100)
        return (try recent(in: db, since: since), date)
    }

    static func recent(in db: OpaquePointer, since: Date, now: Date = Date()) throws -> [InboxItem] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { throw LocalInboxError.unavailable }
        defer { sqlite3_finalize(statement) }
        let cutoff = max(since, now.addingTimeInterval(-CodeStore.freshness))
        sqlite3_bind_int64(statement, 1, Int64(cutoff.timeIntervalSinceReferenceDate * 1e9))
        var items = [InboxItem]()
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return items }
            guard status == SQLITE_ROW else { throw LocalInboxError.unavailable }
            let at = Date(timeIntervalSinceReferenceDate: Double(sqlite3_column_int64(statement, 0)) / 1e9)
            var text: String?
            if let value = sqlite3_column_text(statement, 1), sqlite3_column_bytes(statement, 1) > 0 {
                text = String(cString: value)
            } else if let value = sqlite3_column_blob(statement, 2) {
                text = plainText(in: Data(bytes: value, count: Int(sqlite3_column_bytes(statement, 2))))
            }
            if let text, let item = InboxItem(message: text, received: at, now: now) { items.append(item) }
        }
    }

    /// Some Messages versions store the plain string inside a typedstream.
    /// Read only a bounded inline UTF-8 string. Never instantiate archived objects.
    static func plainText(in data: Data) -> String? {
        guard data.count <= 16384, data.starts(with: [4, 11] + Array("streamtyped".utf8)),
              let marker = data.range(of: Data("NSString".utf8)),
              let start = data.range(of: Data([1, 0x94, 0x84, 0x01, 0x2b]), in: marker.upperBound..<min(data.endIndex,marker.upperBound + 16))
        else { return nil }
        var index = start.upperBound
        guard index < data.endIndex else { return nil }
        var length = Int(data[index])
        index += 1
        if length == 0x81 {
            guard data.endIndex - index >= 2 else { return nil }
            length = Int(data[index]) + (Int(data[index + 1]) << 8)
            index += 2
        } else if length >= 0x80 { return nil }
        guard (1...4096).contains(length), length <= data.endIndex - index else { return nil }
        return String(data: data[index..<(index + length)], encoding: .utf8)
    }
}

enum AppleMail {
    /// Mail's scripting interface supplies raw RFC 822 sources. Only pass
    /// timestamps to osascript. Responses stay in a private pipe.
    static let script = """
        use framework "Foundation"
        use scripting additions
        on run argv
            if application id "com.apple.mail" is not running then return ""
            set cutoff to (current date) - (item 1 of argv as integer)
            set output to ""
            with timeout of 3 seconds
                tell application id "com.apple.mail"
                    set limitCount to count of messages of inbox
                    if limitCount > 12 then set limitCount to 12
                    repeat with i from 1 to limitCount
                        set m to message i of inbox
                        set stamp to date received of m
                        if stamp ≥ cutoff and (message size of m) ≤ 262144 then
                            set rawSource to source of m
                            set age to (current date) - stamp
                            set txt to current application's NSString's stringWithString:rawSource
                            set dataBytes to txt's dataUsingEncoding:4
                            set encoded to dataBytes's base64EncodedStringWithOptions:0
                            set output to output & (age as text) & " " & (encoded as text) & linefeed
                        end if
                    end repeat
                end tell
            end timeout
            return output
        end run
        """

    static func recent(since date: Date) throws -> [InboxItem] {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let seconds = min(Int(CodeStore.freshness), max(1, Int(ceil(-date.timeIntervalSinceNow))))
        process.arguments = ["-e", script, String(seconds)]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8, execute: timeout)
        defer { timeout.cancel() }
        let reply = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw LocalInboxError.unavailable }
        return decode(reply)
    }

    static func decode(_ reply: Data, now: Date = Date()) -> [InboxItem] {
        String(decoding: reply, as: UTF8.self).split(separator: "\n").prefix(12).compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let age = Int(parts[0]), (0..<Int(CodeStore.freshness)).contains(age),
                  let data = Data(base64Encoded: String(parts[1])), data.count <= 262144 else { return nil }
            return InboxItem(mail: Mime.parse(data), source: "Apple Mail",
                             received: now.addingTimeInterval(-Double(age)), now: now)
        }
    }
}
