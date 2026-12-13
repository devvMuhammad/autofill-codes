import Foundation

/// A code found in an email message.
struct FoundCode: Identifiable, Equatable {
    let id = UUID()
    let code: String
    /// Who it's for: "GitHub", "HBL", or the app.
    let from: String
    /// How it came: "Email", "Messages", "Gmail", …
    let via: String
    let at: Date
    /// Pasted already: emailed and texted codes work once, so never again.
    var used = false
    var isSMS: Bool { !["Email", "Gmail", "Outlook", "Spark", "Mail"].contains(via) }
}

/// The codes we've seen in the last few minutes.
final class CodeStore: ObservableObject {
    static let shared = CodeStore()
    static let lifetime: TimeInterval = 10 * 60

    @Published private(set) var recent: [FoundCode] = []

    private var pruner: Timer?

    init() {
        pruner = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.prune() }
    }

    /// Deduplicate messages across inboxes.
    @discardableResult
    func add(code: String, from: String, via: String) -> Bool {
        prune()
        guard (4...8).contains(code.count), code.allSatisfy(\.isNumber) else { return false }
        if recent.contains(where: { $0.code == code && $0.from.caseInsensitiveCompare(from) == .orderedSame }) { return false }
        recent.insert(FoundCode(code: code, from: from, via: via, at: Date()), at: 0)
        return true
    }

    func markUsed(_ code: String) {
        for i in recent.indices where recent[i].code == code { recent[i].used = true }
    }

    func prune() {
        let cutoff = Date().addingTimeInterval(-Self.lifetime)
        let kept = recent.filter { $0.at > cutoff }
        if kept.count != recent.count { recent = kept }
    }

    func clear() { recent = [] }
}
