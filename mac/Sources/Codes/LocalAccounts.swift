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
    enum Algorithm: String, Codable { case SHA1, SHA256, SHA512 }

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

    static func qr(in image: CIImage) -> String? {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let results = detector?.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
            .filter { $0.lowercased().hasPrefix("otpauth://totp/") } ?? []
        return results.count == 1 ? results.first : nil
    }
}

@MainActor final class LocalAccounts: ObservableObject {
    static let shared = LocalAccounts()
    @Published private(set) var accounts: [LocalAccount] = []
    @Published private(set) var unreadable = false
    private let key = "localTOTP"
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

    func remove(_ account: LocalAccount) {
        if !save(accounts.filter { $0.id != account.id }) { Sources.shared.saveError = true }
    }

    private func save(_ next: [LocalAccount]) -> Bool {
        guard !unreadable, let data = try? JSONEncoder().encode(next),
              Keychain.set(key, String(decoding: data, as: UTF8.self)) else { return false }
        accounts = next
        return true
    }
}
