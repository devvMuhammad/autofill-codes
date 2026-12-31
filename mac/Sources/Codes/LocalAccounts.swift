import Foundation
import CryptoKit
import CoreImage

/// A standard TOTP account added by the user. No network or phone required.
struct LocalAccount: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let secret: Data
    let algorithm: Algorithm
    let digits: Int
    let period: Int
    var site: String?
    enum Algorithm: String, Codable { case SHA1, SHA256, SHA512 }

    init(id: UUID = UUID(), name: String, secret: Data, algorithm: Algorithm, digits: Int, period: Int) {
        self.id = id; self.name = name; self.secret = secret
        self.algorithm = algorithm; self.digits = digits; self.period = period
    }

    init?(label: String, input: String) {
        var name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var algorithm = Algorithm.SHA1, digits = 6, period = 30
        if raw.lowercased().hasPrefix("otpauth://") {
            guard let url = URLComponents(string: raw), url.host?.lowercased() == "totp",
                  let items = url.queryItems else { return nil }
            func field(_ key: String) -> String? { items.first { $0.name == key }?.value }
            guard let key = field("secret"),
                  let alg = Algorithm(rawValue: (field("algorithm") ?? "SHA1").uppercased()),
                  let d = Int(field("digits") ?? "6"), [6,8].contains(d),
                  let p = Int(field("period") ?? "30"), (10...120).contains(p) else { return nil }
            raw = key; algorithm = alg; digits = d; period = p
            if name.isEmpty {
                name = String(url.path.dropFirst())
                if let issuer = field("issuer"), !issuer.isEmpty, !name.contains(":") {
                    name = name.isEmpty ? issuer : issuer + ": " + name
                }
            }
        }
        guard !name.isEmpty, name.count <= 120, !name.contains(where: \.isNewline),
              let secret = Self.decode(raw), secret.count >= 10 else { return nil }
        id = UUID(); self.name = name; self.secret = secret
        self.algorithm = algorithm; self.digits = digits; self.period = period
    }

    private static func decode(_ raw: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
        let text = raw.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard text.count <= 512 else { return nil }
        var bits = 0, value = 0, result = Data(), padding = false
        for char in text.utf8 {
            if char == 61 { padding = true; continue }
            guard !padding, let i = alphabet.firstIndex(of: char) else { return nil }
            value = (value << 5) | i
            bits += 5
            if bits >= 8 {
                bits -= 8
                result.append(UInt8(value >> bits))
                value &= (1 << bits) - 1
            }
        }
        return bits < 5 && value == 0 ? result : nil
    }

    func remaining(at date: Date = Date()) -> Double {
        Double(period) - date.timeIntervalSince1970.truncatingRemainder(dividingBy: Double(period))
    }

    func code(at date: Date = Date()) -> String {
        var counter = UInt64(date.timeIntervalSince1970 / Double(period)).bigEndian
        let message = withUnsafeBytes(of: &counter) { Data($0) }
        let key = SymmetricKey(data: secret)
        let digest: [UInt8]
        switch algorithm {
        case .SHA1: digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .SHA256: digest = Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .SHA512: digest = Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(digest.last! & 15)
        let value = digest[offset..<(offset+4)].reduce(0) { ($0 << 8) | Int($1) } & 0x7fffffff
        return String(format: "%0*d", digits, value % (digits == 8 ? 100000000 : 1000000))
    }

    /// The one site setup link among these QR payloads, if there is exactly one.
    static func setupLink(in payloads: [String]) -> String? {
        let results = payloads.filter { $0.lowercased().hasPrefix("otpauth://totp/") }
        return results.count == 1 ? results.first : nil
    }

    static func qr(in image: CIImage) -> String? { setupLink(in: QRReader.payloads(in: image)) }
}

@MainActor final class LocalAccounts: ObservableObject {
    static let shared = LocalAccounts()
    @Published private(set) var accounts: [LocalAccount] = [] {
        didSet {
            byID.removeAll(keepingCapacity: true)
            byIssuer.removeAll(keepingCapacity: true)
            for (index, account) in accounts.enumerated() {
                byID[account.id] = index
                let issuer = account.name.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces)
                let key = account.site ?? (issuer.contains(".") ? issuer.lowercased() : FrontContext.norm(issuer))
                byIssuer[key, default: []].append(index)
            }
        }
    }
    private var byID = [UUID:Int]()
    private var byIssuer = [String:[Int]]()
    func lookup(_ id: UUID) -> LocalAccount? { byID[id].map { accounts[$0] } }

    func candidates(for ctx: FrontContext) -> [LocalAccount] {
        guard !accounts.isEmpty else { return [] }
        let indices = ctx.issuerKeys.compactMap { byIssuer[$0] }
        if indices.count <= 1 { return indices.first?.map { accounts[$0] } ?? [] }
        return Set(indices.joined()).sorted().map { accounts[$0] }
    }
    @Published private(set) var unreadable = false
    private let key = "localTOTP"
    // Dependency injection keeps tests away from the real Keychain.
    var store: (String) -> Bool = { Keychain.set("localTOTP", $0) }

    func reload() {
        guard let text = Keychain.get(key) else { accounts = []; unreadable = false; return }
        guard let decoded = try? JSONDecoder().decode([LocalAccount].self, from: Data(text.utf8)),
              decoded.allSatisfy({ (10...120).contains($0.period) && [6,8].contains($0.digits) && $0.secret.count >= 10 })
        else { unreadable = true; return }
        accounts = decoded
        unreadable = false
    }

    func add(_ account: LocalAccount) -> String? {
        guard !accounts.contains(where: { $0.name.caseInsensitiveCompare(account.name) == .orderedSame || $0.secret == account.secret })
        else { return "That name or setup key is already saved." }
        return save(accounts + [account]) ? nil : "Couldn’t save to Keychain."
    }

    /// Accounts to append for an import: a setup key that is already saved is
    /// skipped, and a name that is taken gets a number so both stay usable.
    nonisolated static func merge(_ incoming: [LocalAccount], into saved: [LocalAccount]) -> [LocalAccount] {
        var keys = Set(saved.map(\.secret))
        var names = Set(saved.map { $0.name.folding(options: .caseInsensitive, locale: nil) })
        var suffixes = [String:Int]()
        var added = [LocalAccount]()
        for account in incoming where keys.insert(account.secret).inserted {
            let base = account.name.folding(options: .caseInsensitive, locale: nil)
            var name = account.name
            while !names.insert(name.folding(options: .caseInsensitive, locale: nil)).inserted {
                let copy = suffixes[base, default: 2]
                suffixes[base] = copy + 1
                // Keep the issuer before the colon intact for site matching.
                name = account.name.contains(":") ? "\(account.name) (\(copy))" : "\(account.name): \(copy)"
            }
            var merged = LocalAccount(id: account.id, name: name, secret: account.secret, algorithm: account.algorithm,
                                      digits: account.digits, period: account.period)
            merged.site = account.site
            added.append(merged)
        }
        return added
    }

    /// Saves an import with one Keychain write. Returns how many were new, or nil if saving failed.
    func add(all incoming: [LocalAccount]) -> Int? {
        let new = Self.merge(incoming, into: accounts)
        if new.isEmpty { return unreadable ? nil : 0 }
        return save(accounts + new) ? new.count : nil
    }

    @discardableResult
    func associate(_ original: LocalAccount, with host: String?) -> LocalAccount? {
        guard let index = byID[original.id], accounts[index] == original,
              host.map(MailAction.validHost) ?? true else { return nil }
        var next = accounts
        next[index].site = host
        guard save(next) else { Sources.shared.saveError = true; return nil }
        return next[index]
    }

    func remove(_ account: LocalAccount) {
        if !save(accounts.filter { $0.id != account.id }) { Sources.shared.saveError = true }
    }

    private func save(_ next: [LocalAccount]) -> Bool {
        guard !unreadable, let data = try? JSONEncoder().encode(next),
              store(String(decoding: data, as: UTF8.self)) else { return false }
        accounts = next
        return true
    }
}
