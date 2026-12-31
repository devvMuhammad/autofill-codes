import Foundation

/// In-memory only. Times describe receipt, not the last time the inbox was scanned.
struct FoundCode: Identifiable, Equatable {
    let id = UUID()
    let code: String
    let from: String
    let via: String
    let at: Date
    var used = false
    var recipient = ""
    var senderHost = ""
    var isSMS: Bool { ["Messages", "iMessage", "SMS"].contains(via) }
    var channel: String {
        [from.lowercased(), isSMS ? "text" : "mail", recipient.lowercased(), senderHost].joined(separator: "\n")
    }
}

final class CodeStore: ObservableObject {
    static let shared = CodeStore()
    static let lifetime: TimeInterval = 10 * 60
    static let freshness: TimeInterval = 180
    @Published private(set) var recent: [FoundCode] = []
    @Published private(set) var links: [MailAction] = []

    private var pruner: Timer?
    private func scheduleCleanup() {
        let code = recent.last?.at.addingTimeInterval(Self.lifetime)
        let link = links.last?.at.addingTimeInterval(Self.freshness)
        guard let date = [code,link].compactMap({ $0 }).min() else {
            pruner?.invalidate()
            pruner = nil
            return
        }
        if let pruner, pruner.isValid && pruner.fireDate <= date { return }
        pruner?.invalidate()
        pruner = Timer.scheduledTimer(withTimeInterval: max(0.01, date.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            self?.pruner = nil
            self?.prune()
            self?.scheduleCleanup()
        }
        pruner?.tolerance = 0.25
    }
    deinit { pruner?.invalidate() }

    @discardableResult
    func add(code: String, from: String, via: String, at: Date = Date(),
             recipient: String = "", senderHost: String = "") -> Bool {
        prune()
        guard CodeToken.valid(code),
              (-5..<Self.lifetime).contains(-at.timeIntervalSinceNow) else { return false }
        let entry = FoundCode(code: code, from: from, via: via, at: min(at, Date()),
                              recipient: recipient, senderHost: senderHost)
        // The same inbox can be connected through Mail and IMAP simultaneously.
        guard !recent.contains(where: {
            $0.code == code && $0.from.caseInsensitiveCompare(from) == .orderedSame &&
            $0.isSMS == entry.isSMS && ($0.recipient == recipient || $0.recipient.isEmpty || recipient.isEmpty)
        }) else { return false }
        let index = recent.firstIndex { $0.at < entry.at } ?? recent.endIndex
        recent.insert(entry, at: index)
        if recent.count > 64 { recent.removeLast() }
        scheduleCleanup()
        return true
    }

    /// Keep a used tombstone until expiry so a repeated scan cannot resurrect the item.
    func markUsed(_ code: String, id: UUID? = nil) {
        for i in recent.indices where recent[i].code == code && (id == nil || recent[i].id == id) {
            recent[i].used = true
        }
    }

    func add(_ link: MailAction) {
        prune()
        guard (-5..<Self.freshness).contains(-link.at.timeIntervalSinceNow),
              !links.contains(where: { $0.url == link.url }) else { return }
        let index = links.firstIndex { $0.at < link.at } ?? links.endIndex
        links.insert(link, at: index)
        if links.count > 24 { links.removeLast() }
        scheduleCleanup()
    }
    func markOpened(_ id: UUID) {
        if let index = links.firstIndex(where: { $0.id == id }) { links[index].used = true }
    }
    func remove(source: String, recipient: String? = nil) {
        recent.removeAll { $0.via == source && (recipient == nil || recipient == $0.recipient) }
        links.removeAll { $0.via == source && (recipient == nil || recipient == $0.recipient) }
    }
    func prune() {
        let now = Date()
        if recent.last.map({ now.timeIntervalSince($0.at) >= Self.lifetime }) == true {
            recent.removeAll { now.timeIntervalSince($0.at) >= Self.lifetime }
        }
        if links.last.map({ now.timeIntervalSince($0.at) >= Self.freshness }) == true {
            links.removeAll { now.timeIntervalSince($0.at) >= Self.freshness }
        }
    }
    func clear() {
        recent = []
        links = []
        scheduleCleanup()
    }

    @discardableResult
    func insertBatch(_ items: [InboxItem]) -> FoundCode? {
        var newest: FoundCode?
        for item in items.sorted(by: { $0.at > $1.at }) {
            if let entry = insert(item), newest == nil { newest = entry }
        }
        return newest
    }

    @discardableResult
    func insert(_ item: InboxItem) -> FoundCode? {
        for action in item.links { add(action) }
        guard let code = item.code, add(code: code, from: item.sender, via: item.source, at: item.at,
                                        recipient: item.recipient, senderHost: item.senderHost) else { return nil }
        return recent.first { $0.code == code && $0.from == item.sender && $0.recipient == item.recipient && $0.via == item.source }
    }
}

/// The only data crossing back to the main thread. Discard the message body,
/// headers and any unrelated URLs as soon as the worker finishes parsing.
struct InboxItem {
    let code: String?
    let sender: String
    let senderHost: String
    let recipient: String
    let source: String
    let at: Date
    let links: [MailAction]

    init?(mail: Mime.Message, source: String, account: String = "", received: Date? = nil, now: Date = Date()) {
        let date = received ?? mail.date ?? now
        guard (-30..<CodeStore.freshness).contains(now.timeIntervalSince(date)) else { return nil }
        let host = MailAction.domain(mail.fromAddress)
        let to = account.isEmpty ? mail.recipient : account
        let arrival = min(date, now)
        let actions = host.isEmpty ? [] : mail.actions.map {
            MailAction(kind: $0.0, url: $0.1, senderHost: host, recipient: to, via: source, at: arrival)
        }
        let digits = Otp.codeOf(title: mail.subject, text: mail.body)
        guard !actions.isEmpty || digits != nil else { return nil }
        code = digits
        let name = Otp.emailSender(subject: mail.subject, fromName: mail.fromName, fromAddress: mail.fromAddress)
        sender = name.isEmpty ? "Email" : String(name.prefix(120))
        senderHost = host
        recipient = to
        self.source = source
        at = arrival
        links = actions
    }

    init?(message: String, received: Date, now: Date = Date()) {
        guard (0..<CodeStore.freshness).contains(now.timeIntervalSince(received)) else { return nil }
        let binding = Otp.boundSMS(message)
        let extracted = Otp.codeIn(message)
        let bare = binding != nil && message.split(whereSeparator: \.isNewline).count == 1
        guard let value = extracted ?? (bare ? binding?.digits : nil),
              binding == nil || binding?.digits == value else { return nil }
        code = value
        sender = binding?.host ?? Otp.service(in: message) ?? "Text message"
        senderHost = binding?.host ?? ""
        recipient = ""
        source = "Messages"
        at = received
        links = []
    }
}
