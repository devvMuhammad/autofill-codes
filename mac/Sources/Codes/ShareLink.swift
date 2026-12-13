import Foundation
import CryptoKit
import Network

/// One request per TCP connection. The Mac challenges each request so a
/// captured frame from an earlier connection cannot be replayed.
enum ShareWire {
    static func fingerprint(_ key: Data) -> String {
        let hex = SHA256.hash(data: key).prefix(4).map { String(format: "%02X", $0) }.joined()
        return String(hex.prefix(4)) + " " + hex.suffix(4)
    }

    enum Request: Equatable { case pair(Data), test, share(String) }

    static func parse(_ line: Data, challenge: Data, setup: P256.KeyAgreement.PrivateKey?, paired: Data?) -> Request? {
        guard line.count < 256, challenge.count == 32, let text = String(data: line, encoding: .ascii) else { return nil }
        let fields = text.components(separatedBy: " ")
        guard fields.count == 2, let data = Data(base64Encoded: fields[1]),
              let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        let key: Data
        if fields[0] == "-" {
            guard let paired, paired.count == 32 else { return nil }
            key = paired
        } else {
            guard let setup, let peer = Data(base64Encoded: fields[0]),
                  let pub = try? P256.KeyAgreement.PublicKey(derRepresentation: peer),
                  let secret = try? setup.sharedSecretFromKeyAgreement(with: pub) else { return nil }
            key = secret.withUnsafeBytes { Data(SHA256.hash(data: Data($0))) }
        }
        guard let clear = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: challenge),
              let value = String(data: clear, encoding: .ascii) else { return nil }
        if fields[0] != "-" { return value == "pair" ? .pair(key) : nil }
        if value == "test" { return .test }
        guard (4...8).contains(clear.count), clear.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return .share(value)
    }
}

@MainActor final class ShareLink: ObservableObject {
    static let shared = ShareLink()
    typealias Phase = AndroidUSB.Phase
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var paired = false
    @Published private(set) var listening = false
    @Published private(set) var problem: String?
    @Published private(set) var paused = UserDefaults.standard.bool(forKey: "sharePaused")
    @Published private(set) var tested = false
    private var key: Data?
    private var pairingKey: P256.KeyAgreement.PrivateKey?
    private var pending: (key: Data, conn: NWConnection, challenge: Data)?
    private var listener: NWListener?
    private var clients = [ObjectIdentifier:NWConnection]()
    private var setupTask: Task<Void,Never>?
    private var expiry: Task<Void,Never>?
    private var incoming: String?
    private var receivedAt = Date.distantPast

    // Dependency injection keeps integration tests away from the real Keychain and clipboard.
    var store: (String) -> Bool = { Keychain.set("codesShare", $0) }
    var received: ((String) -> Void)?
    var usb = AndroidUSB()

    func load() {
        key = Keychain.get("codesShare").flatMap { Data(base64Encoded: $0) }
        paired = key?.count == 32
        if paired && !paused { start() } else { stop() }
    }

    func pause(_ value: Bool) {
        paused = value
        UserDefaults.standard.set(value, forKey: "sharePaused")
        problem = nil
        if value { stop() } else if paired { start() }
    }

    func forget() {
        guard store("") else { problem = "Can’t update Keychain. Your phone is still paired."; return }
        paired = false
        key = nil
        stop()
        problem = nil
    }

    func stop() {
        cancelSetup()
        forgetIncoming()
        tested = false
        closeListener()
    }

    private func closeListener() {
        listener?.cancel()
        listener = nil
        listening = false
        for c in clients.values { c.cancel() }
        clients.removeAll()
    }

    func start() {
        problem = nil
        guard listener == nil else { return }
        do {
            let service = try NWListener(using: .tcp, on: 47853)
            listener = service
            service.stateUpdateHandler = { [weak self, weak service] state in
                Task { @MainActor in
                    guard let self, let service, self.listener === service else { return }
                    switch state {
                    case .ready: self.listening = true
                    case .failed, .waiting:
                        self.closeListener()
                        self.fail("Can’t listen for your phone. Check Local Network access and retry.")
                    default: break
                    }
                }
            }
            service.newConnectionHandler = { [weak self, weak service] c in
                Task { @MainActor in
                    guard let self, let service, self.listener === service else { c.cancel(); return }
                    self.accept(c)
                }
            }
            service.start(queue: .main)
        } catch { fail("Can’t open the local connection. Retry in a moment.") }
    }

    private func accept(_ c: NWConnection) {
        guard clients.count < 8 else { c.cancel(); return }
        let id = ObjectIdentifier(c)
        clients[id] = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                Task { @MainActor in
                    guard let self, let old = self.clients.removeValue(forKey: id) else { return }
                    if self.pending?.conn === old { self.fail("Phone disconnected. Try again.") }
                }
            default: break
            }
        }
        c.start(queue: .main)
        let challenge = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        c.send(content: challenge, completion: .contentProcessed { if $0 != nil { c.cancel() } })
        read(c, challenge, Data())
        Task { [weak self, weak c] in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard let c, self?.pending?.conn !== c else { return }
            c.cancel()
        }
    }

    private func read(_ c: NWConnection, _ challenge: Data, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self, self.clients[ObjectIdentifier(c)] === c, let data,
                      error == nil, buffer.count + data.count <= 256 else { c.cancel(); return }
                let line = buffer + data
                guard line.last == 10 else {
                    if done { c.cancel() } else { self.read(c, challenge, line) }
                    return
                }
                guard let request = ShareWire.parse(line.dropLast(), challenge: challenge, setup: self.pairingKey,
                                                   paired: self.paused ? nil : self.key) else { c.cancel(); return }
                switch request {
                case .pair(let newKey):
                    guard self.phase == .approval, self.pending == nil else { c.cancel(); return }
                    self.pending = (newKey, c, challenge)
                    self.phase = .confirm(ShareWire.fingerprint(newKey))
                    self.timeout(after: 55)
                    // Closing the phone screen cancels its pending request.
                    c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in c.cancel() }
                case .test, .share:
                    guard let key = self.key else { c.cancel(); return }
                    self.ack(c, challenge, key)
                    if case .share(let code) = request {
                        if let received = self.received { received(code) } else { self.offer(code) }
                    } else {
                        self.tested = true
                        if self.received == nil { Pill.shared.show("Android connection works", .done) }
                    }
                }
            }
        }
    }

    private func ack(_ c: NWConnection, _ challenge: Data, _ key: Data) {
        guard let reply = try? AES.GCM.seal(Data("OK".utf8), using: SymmetricKey(data: key),
                                            authenticating: challenge).combined else { c.cancel(); return }
        c.send(content: reply, completion: .contentProcessed { _ in c.cancel() })
    }

    private func offer(_ code: String) {
        incoming = code
        receivedAt = Date()
        let timestamp = receivedAt
        Grabber.shared.cancel()
        Pill.shared.show("Android code · \(Hotkey.shared.current.label) to copy", .info, seconds: 30, buttons: [
            .init(title: "Copy") { [weak self] in
                guard let self, self.receivedAt == timestamp else { return }
                _ = self.copyIfPending()
            },
            .init(title: "Dismiss") { [weak self] in self?.forgetIncoming() }
        ])
        Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if receivedAt == timestamp { forgetIncoming() }
        }
    }

    func copyIfPending() -> Bool {
        guard let value = incoming else { return false }
        forgetIncoming()
        guard (0..<30).contains(Date().timeIntervalSince(receivedAt)) else { return false }
        Paste.copy(value)
        Pill.shared.show("Copied. Press ⌘V.", .done)
        return true
    }

    private func forgetIncoming() {
        if incoming != nil { Pill.shared.hide() }
        incoming = nil
    }

    func begin() {
        cancelSetup()
        problem = nil
        phase = .scanning
        timeout(after: 120)
        setupTask = Task {
            while !Task.isCancelled {
                let current = await usb.scan()
                guard !Task.isCancelled else { return }
                phase = current
                if case .error = current { expiry?.cancel(); return }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    func install() {
        guard case .found(let device) = phase else { return }
        setupTask?.cancel()
        phase = .installing
        timeout(after: 100)
        start()
        guard listener != nil else { return }
        let setup = P256.KeyAgreement.PrivateKey()
        setupTask = Task {
            let result = await usb.install(device)
            guard !Task.isCancelled else { return }
            if let result { fail(result); return }
            pairingKey = setup
            phase = .approval
            timeout(after: 90)
            if let message = await usb.open(device, setup.publicKey.derRepresentation), !Task.isCancelled {
                fail(message)
            }
        }
    }

    func acceptMatch() {
        guard let pending, case .confirm = phase else { return }
        guard case .ready = pending.conn.state else { fail("Your phone disconnected. Try again."); return }
        guard store(pending.key.base64EncodedString()) else { fail("Can’t save to Keychain. Try unlocking your Mac."); return }
        forgetIncoming()
        self.pending = nil
        for c in clients.values where c !== pending.conn { c.cancel() }
        key = pending.key
        paired = true
        tested = false
        pause(false)
        ack(pending.conn, pending.challenge, pending.key)
        cancelSetup()
        phase = .success
    }

    private func timeout(after seconds: UInt64) {
        expiry?.cancel()
        expiry = Task {
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            fail("Setup timed out. Check the cable and Wi-Fi, then try again.")
        }
    }

    private func fail(_ message: String) {
        let settingUp = phase != .idle
        cancelSetup()
        if settingUp { phase = .error(message) } else { problem = message }
    }

    func cancelSetup() {
        setupTask?.cancel()
        setupTask = nil
        expiry?.cancel()
        expiry = nil
        pairingKey = nil
        pending?.conn.cancel()
        pending = nil
        phase = .idle
        if !paired || paused { closeListener() }
    }
}
