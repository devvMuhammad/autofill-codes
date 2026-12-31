// Adapted from Bridge’s Mac Keychain storage. See NOTICE and LICENSE.bridge.
import Foundation
import Security
import LocalAuthentication

// Keep the existing service and JSON format. A failed read must never become
// an empty dictionary that a later save could write over other accounts.
struct CredentialCache {
    enum State: Equatable { case unread, missing, ready, blocked, invalid }
    private(set) var state: State = .unread
    private(set) var values = [String:String]()

    mutating func load(_ status: OSStatus, _ data: Data?) {
        values.removeAll()
        if status == errSecItemNotFound { state = .missing; return }
        guard status == errSecSuccess else { state = .blocked; return }
        guard let data, let decoded = try? JSONDecoder().decode([String:String].self, from: data)
        else { state = .invalid; return }
        values = decoded
        state = .ready
    }

    mutating func save(_ changes: [String:String], write: (Data, Bool) -> OSStatus) -> Bool {
        guard state == .ready || state == .missing else { return false }
        let next = values.merging(changes) { _, new in new }.filter { !$0.value.isEmpty }
        if next == values { return true }
        guard let data = try? JSONEncoder().encode(next),
              write(data, state == .missing) == errSecSuccess else { return false }
        values = next
        state = .ready
        return true
    }
}

enum Keychain {
    private static var silent: LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }
    private static let lock = NSLock()
    private static var cache = CredentialCache()
    private static var base: [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.codes.mac",
         kSecAttrAccount as String: "credentials"]
    }

    // Only the explicit Unlock button may request an interactive read.
    @discardableResult static func load(interactive: Bool = false) -> CredentialCache.State {
        lock.lock(); defer { lock.unlock() }
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        if !interactive { q[kSecUseAuthenticationContext as String] = silent }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        cache.load(status, item as? Data)
        return cache.state
    }

    static var state: CredentialCache.State {
        lock.lock(); defer { lock.unlock() }
        return cache.state
    }

    static func get(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let value = cache.values[key], !value.isEmpty else { return nil }
        return value
    }

    static func set(_ key: String, _ value: String) -> Bool {
        set([key:value])
    }

    static func set(_ changes: [String:String]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cache.save(changes) { data, isNew in
            var query = base
            query[kSecUseAuthenticationContext as String] = silent
            if isNew {
                query[kSecValueData as String] = data
                return SecItemAdd(query as CFDictionary, nil)
            }
            return SecItemUpdate(query as CFDictionary, [kSecValueData as String:data] as CFDictionary)
        }
    }
}

@MainActor
final class Sources: ObservableObject {
    static let shared = Sources()
    @Published private(set) var state: CredentialCache.State = .unread
    @Published var saveError = false

    var hasSource: Bool {
        !LocalAccounts.shared.accounts.isEmpty || !Email.shared.accounts.isEmpty ||
        !LocalInbox.shared.enabled.isEmpty || ShareLink.shared.paired
    }

    func connect(interactive: Bool = false) {
        state = Keychain.load(interactive: interactive)
        saveError = false
        guard state == .ready || state == .missing else {
            Log.write("storage unavailable")
            return
        }
        LocalAccounts.shared.reload()
        Email.shared.startAll()
        ShareLink.shared.load()
        Log.write("storage \(state) • mail \(Email.shared.accounts.count) • local \(LocalAccounts.shared.accounts.count) • paired \(ShareLink.shared.paired)")
    }
}
