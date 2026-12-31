import Foundation
import CryptoKit
import Network

/// One request per connection. The Mac challenges each request so a
/// captured frame from an earlier connection cannot be replayed.
enum ShareWire {
    static func fingerprint(_ key: Data) -> String {
        let hex = SHA256.hash(data: key).prefix(4).map { String(format: "%02X", $0) }.joined()
        return String(hex.prefix(4)) + " " + hex.suffix(4)
    }

    enum Source: String {
        case sms, whatsapp, telegram
        var title: String {
            switch self { case .sms: return "SMS"; case .whatsapp: return "WhatsApp"; case .telegram: return "Telegram" }
        }
        var hint: FrontContext.Hint {
            switch self { case .sms: return .sms; case .whatsapp: return .whatsapp; case .telegram: return .telegram }
        }
    }
    struct SMSSite: Equatable {
        let host: String
        let length: Int
    }

    enum Request: Equatable {
        case pair(Data), test, internet, share(String), offer(Source, String, SMSSite? = nil), digits(String, String)
    }

    // Older phones treat this 32-byte value as an opaque challenge. New
    // pairings can authenticate a responding route before letting it win.
    static func challenge(paired key: Data?) -> Data {
        if let key, key.count == 32,
           let proof = try? AES.GCM.seal(Data("mac1".utf8), using:SymmetricKey(data:key),
                                        authenticating:Data("Codes route proof v1".utf8)).combined {
            return proof
        }
        return SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) }
    }

    static func parse(_ line: Data, challenge: Data, setup: P256.KeyAgreement.PrivateKey?, paired: Data?,
                      proof: String? = nil) -> Request? {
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
        if fields[0] != "-" {
            let expected = proof.map { "pair " + $0 } ?? "pair"
            return value == expected ? .pair(key) : nil
        }
        if value == "test" { return .test }
        if value == "internet" { return .internet }
        if CodeToken.numeric(value) { return .share(value) }
        // Keep legacy numeric frames strict. Only the paired phone can use
        // the additional commands for a single token containing letters.
        func letters(_ token: String) -> Bool { CodeToken.valid(token) && !CodeToken.numeric(token) }
        let parts = value.components(separatedBy: " ")
        if parts.count == 2, parts[0] == "share", letters(parts[1]) { return .share(parts[1]) }
        if parts.count == 4, parts[0] == "site", Data(base64Encoded: parts[1])?.count == 16,
           parts[2].utf8.count == 1, let length = Int(parts[2]), (4...8).contains(length),
           parts[3].utf8.count <= 120, MailAction.validHost(parts[3]) {
            return .offer(.sms, parts[1], SMSSite(host: parts[3], length: length))
        }
        guard parts.count == 3 else { return nil }
        if parts[0] == "offer", let source = Source(rawValue: parts[1]),
           Data(base64Encoded: parts[2])?.count == 16 { return .offer(source, parts[2]) }
        if Data(base64Encoded: parts[1])?.count == 16,
           (parts[0] == "digits" && CodeToken.numeric(parts[2])) || (parts[0] == "code" && letters(parts[2])) {
            return .digits(parts[1], parts[2])
        }
        return nil
    }
}

@MainActor final class ShareLink: ObservableObject {
    static let shared = ShareLink()
    typealias Phase = AndroidUSB.Phase
    @Published private(set) var phase: Phase = .idle
    private(set) var updating = false
    private(set) var reconnectingUSB = false
    private(set) var pairedByUSB = UserDefaults.standard.bool(forKey: "shareUSB")
    private var cable: AndroidUSB.Device?
    private var setupCable: AndroidUSB.Device?
    private(set) var wireless = false
    private(set) var bluetoothPairing = false
    private var retry: Task<Void,Never>?
    private var failures = 0
    @Published private(set) var paired = false
    @Published private(set) var listening = false
    @Published private(set) var problem: String?
    @Published private(set) var paused = UserDefaults.standard.bool(forKey: "sharePaused")
    @Published private(set) var tested = false
    @Published private(set) var nearbyEnabled = UserDefaults.standard.bool(forKey: "shareNearby")
    @Published private(set) var nearbyStatus: NearbyReceiver.Status = .off
    @Published private(set) var lastTest: ShareChannel.Route?
    private let nearby = NearbyReceiver()
    @Published private(set) var internetStatus: InternetReceiver.Status = .off
    @Published private(set) var internetEnabled = false
    private var internetIdentity: String?
    let internet = InternetReceiver()
    @Published private(set) var invite: PairInvite?
    private var setupReceiver: InternetReceiver?
    private var setupChannels = Set<ObjectIdentifier>()
    private var key: Data?
    private var pairingKey: P256.KeyAgreement.PrivateKey?
    private var pending: (key: Data, conn: ShareChannel, challenge: Data)?
    private var listener: NWListener?
    private var clients = [ObjectIdentifier:ShareChannel]()
    private var setupTask: Task<Void,Never>?
    private var expiry: Task<Void,Never>?
    private var incoming: String?
    private var incomingID = UUID()
    private var receivedAt = Date.distantPast

    struct PhoneOffer {
        let id = UUID()
        let source: ShareWire.Source
        let token: String
        let conn: ShareChannel
        let challenge: Data
        var site: ShareWire.SMSSite?
        let deadline = Date().addingTimeInterval(30)
        var requested = false
        var completion: ((String?) -> Void)?
    }
    private var offers: [ShareWire.Source: PhoneOffer] = [:]
    var available: [PhoneOffer] {
        offers.values.filter { !$0.requested && $0.deadline > Date() }.sorted { $0.deadline > $1.deadline }
    }

    var choices: [PhoneChoice] {
        var items = available.map { PhoneChoice(id: $0.id, source: $0.source, deadline: $0.deadline, site: $0.site) }
        let deadline = receivedAt.addingTimeInterval(30)
        if incoming != nil && deadline > Date() {
            items.insert(PhoneChoice(id: incomingID, source: .sms, deadline: deadline, manual: true), at: 0)
        }
        return items
    }

    /// Request just the selected offer or a site-bound match for this shortcut. Never
    /// fall back to copying a late response after the originating task was cancelled.
    func take(_ id: UUID) async -> String? {
        guard !Task.isCancelled, !paused else { return nil }
        if id == incomingID, let code = incoming, (0..<30).contains(Date().timeIntervalSince(receivedAt)) {
            forgetIncoming()
            return code
        }
        guard let offer = available.first(where: { $0.id == id }) else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request(offer) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let current = self.offers.values.first(where: { $0.id == id }) else { return }
                self.removeOffer(current.conn)
            }
        }
    }

    private func changed() {
        if received == nil { Grabber.shared.sourcesChanged() }
    }

    // Dependency injection keeps integration tests away from the real Keychain and clipboard.
    // Replacing or forgetting the phone revokes its internet endpoint too.
    var store: (String,String) -> Bool = { Keychain.set(["codesShare":$0, "codesInternet":$1]) }
    var received: ((String) -> Void)?
    var usb = AndroidUSB()

    func load() {
        key = Keychain.get("codesShare").flatMap { Data(base64Encoded: $0) }
        paired = key?.count == 32
        internetIdentity = paired ? Keychain.get("codesInternet") : nil
        internetEnabled = internetIdentity != nil
        if paired && !paused { start() } else { stop() }
    }

    func enableInternet(_ value: Bool) {
        guard paired else { return }
        let next = value ? InternetReceiver.newIdentity() : nil
        if received == nil && !Keychain.set("codesInternet", next ?? "") {
            problem = "Can’t update Keychain. Internet sharing is unchanged."
            return
        }
        problem = nil
        internetIdentity = next
        internetEnabled = value
        updateInternet()
    }

    private func updateInternet() {
        guard paired, !paused, let internetIdentity else {
            internet.stop()
            for c in clients.values where c.route == .internet && !setupChannels.contains(ObjectIdentifier(c)) { c.cancel() }
            if lastTest == .internet { lastTest = nil; tested = false }
            return
        }
        internet.onStatus = { [weak self] in self?.internetStatus = $0 }
        internet.onChannel = { [weak self] c in
            guard let self, self.paired, !self.paused, self.internetEnabled,
                  self.clients.values.filter({ $0.route == .internet }).count < 3 else { c.cancel(); return }
            self.accept(c)
        }
        internet.start(identity:internetIdentity)
    }

    func enableNearby(_ value: Bool) {
        nearbyEnabled = value
        if received == nil { UserDefaults.standard.set(value, forKey: "shareNearby") }
        updateNearby()
    }

    private func updateNearby() {
        guard nearbyEnabled, paired, !paused, let key, received == nil else {
            nearby.stop()
            for c in clients.values where c.route == .bluetooth { c.cancel() }
            if lastTest == .bluetooth { lastTest = nil; tested = false }
            return
        }
        configureNearby()
        nearby.start(key: key)
    }

    private func configureNearby() {
        nearby.onStatus = { [weak self] in self?.nearbyStatus = $0 }
        nearby.onChannel = { [weak self] c in
            guard let self, (self.paired && !self.paused && self.nearbyEnabled) ||
                    (self.bluetoothPairing && self.phase == .approval && self.pairingKey != nil)
            else { c.cancel(); return }
            self.accept(c)
        }
    }

    func pause(_ value: Bool) {
        paused = value
        if received == nil { UserDefaults.standard.set(value, forKey: "sharePaused") }
        problem = nil
        if value { stop() } else if paired { start() }
    }

    func forget() {
        guard store("","") else { problem = "Can’t update Keychain. Your phone is still paired."; return }
        paired = false
        internetIdentity = nil
        internetEnabled = false
        enableNearby(false)
        setCable(nil)
        key = nil
        stop()
        problem = nil
    }

    private func setCable(_ device: AndroidUSB.Device?) {
        if let old = cable, old != device { Task { [usb] in await usb.detach(old) } }
        cable = device
        pairedByUSB = device != nil
        if received == nil { UserDefaults.standard.set(pairedByUSB, forKey: "shareUSB") }
    }

    func stop() {
        nearby.stop()
        internet.stop()
        lastTest = nil
        retry?.cancel()
        retry = nil
        failures = 0
        cancelSetup()
        forgetIncoming()
        tested = false
        closeListener()
        for offer in offers.values {
            if received == nil { Pill.shared.hide(offerID: offer.id) }
            offer.completion?(nil)
        }
        offers.removeAll()
        changed()
        for c in clients.values { c.cancel() }
        clients.removeAll()
    }

    // Losing the local listener must not interrupt a remote offer or QR setup.
    private func closeListener() {
        listener?.cancel()
        listener = nil
        listening = false
        for c in clients.values where c.route == .wifi || c.route == .usb { c.cancel() }
    }

    private func localFailure(_ message: String) {
        if setupReceiver != nil || bluetoothPairing || (paired && internetEnabled && phase == .idle) {
            problem = message
        } else { fail(message) }
        reconnect()
    }

    static func retryDelay(_ attempt: Int) -> UInt64 { min(60, 1 << min(6, max(0, attempt))) }

    private func reconnect() {
        guard paired, !paused, retry == nil, listener == nil else { return }
        let delay = Self.retryDelay(failures)
        failures += 1
        retry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) } catch { return }
            guard let self, self.paired, !self.paused else { return }
            self.retry = nil
            self.start()
        }
    }

    func start() {
        updateNearby()
        updateInternet()
        retry?.cancel()
        retry = nil
        problem = nil
        guard listener == nil else { return }
        do {
            let parameters = NWParameters.tcp
            if usb.testEmulator != nil && !wireless { parameters.requiredInterfaceType = .loopback }
            let service = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: usb.macPort)!)
            listener = service
            service.stateUpdateHandler = { [weak self, weak service] state in
                Task { @MainActor in
                    guard let self, let service, self.listener === service else { return }
                    defer { self.changed() }
                    switch state {
                    case .ready:
                        self.listening = true
                        self.problem = nil
                        self.failures = 0
                    case .waiting:
                        // Network.framework will resume the same listener when the path returns.
                        self.listening = false
                        self.problem = "Waiting for a local network…"
                    case .failed:
                        self.closeListener()
                        self.localFailure("Can’t listen for your phone. Check Local Network access.")
                    default: break
                    }
                }
            }
            service.newConnectionHandler = { [weak self, weak service] c in
                Task { @MainActor in
                    guard let self, let service, self.listener === service else { c.cancel(); return }
                    self.accept(ShareChannel(c))
                }
            }
            service.start(queue: .main)
        } catch {
            localFailure("Can’t open the local connection. Check your Wi-Fi.")
        }
    }

    private func accept(_ c: ShareChannel, forQR: Bool = false) {
        guard clients.count < 8 else { c.cancel(); return }
        let id = ObjectIdentifier(c)
        clients[id] = c
        if forQR { setupChannels.insert(id) }
        c.closed = { [weak self] in
            guard let self, let old = self.clients.removeValue(forKey: id) else { return }
            self.setupChannels.remove(id)
            self.removeOffer(old)
            if self.pending?.conn === old { self.fail("Phone disconnected. Try again.") }
        }
        c.start()
        let challenge = ShareWire.challenge(paired:forQR || paused ? nil : key)
        c.send(challenge)
        read(c, challenge, Data())
        Task { [weak self, weak c] in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard let c, self?.pending?.conn !== c, self?.offers.values.contains(where: { $0.conn === c }) != true else { return }
            c.cancel()
        }
    }

    private func read(_ c: ShareChannel, _ challenge: Data, _ buffer: Data) {
        c.read { [weak self,weak c] data, done in
            guard let c else { return }
            guard let self, self.clients[ObjectIdentifier(c)] === c, buffer.count + data.count <= 256 else { c.cancel(); return }
            let line = buffer + data
            guard line.last == 10 else {
                if done { c.cancel() } else { self.read(c, challenge, line) }
                return
            }
            let setupRoute: ShareChannel.Route = self.bluetoothPairing ? .bluetooth : (self.wireless ? .wifi : .usb)
            let qr = self.setupChannels.contains(ObjectIdentifier(c))
            if qr && (self.setupReceiver == nil || self.invite?.valid != true || self.phase != .approval) {
                c.cancel(); return
            }
            let allowSetup = qr || (self.setupReceiver == nil && c.route.allowsPairing(over:setupRoute))
            guard let request = ShareWire.parse(line.dropLast(), challenge:challenge,
                                                setup:allowSetup ? self.pairingKey : nil,
                                                paired:self.paused || qr ? nil : self.key,
                                                proof:qr ? self.invite?.proof : nil) else { c.cancel(); return }
            if let offer = self.offers.values.first(where: { $0.conn === c }) {
                guard case .digits(let token, let digits) = request, offer.requested,
                      token == offer.token, offer.site.map({ CodeToken.numeric(digits) && $0.length == digits.utf8.count }) ?? true,
                      Date() < offer.deadline.addingTimeInterval(4) else {
                    c.cancel()
                    return
                }
                self.offers.removeValue(forKey: offer.source)
                if (c.route == .internet || c.route == .bluetooth), let key = self.key {
                    self.ack(c, challenge, key)
                } else { c.cancel() }
                self.changed()
                if let completion = offer.completion { completion(digits) }
                else if let received = self.received { received(digits) }
                else {
                    if Paste.copy(digits, expires: offer.deadline) {
                        Pill.shared.show("Copied your " + offer.source.title + " code. Press ⌘V.", .done)
                    } else { Pill.shared.show("Couldn’t copy this code.", .warning) }
                }
                return
            }
            switch request {
            case .digits: c.cancel()
            case .internet:
                // An existing pairing can request enrollment only locally.
                // New QR pairings receive their ticket with explicit approval.
                guard c.route != .internet, self.internetEnabled, let ticket = self.internet.ticket,
                      let key = self.key,
                      let reply = InternetReceiver.invitation(ticket, key:key, challenge:challenge)
                else { c.cancel(); return }
                c.send(reply,final:true)
            case .offer(let source, let token, let site):
                let offer = PhoneOffer(source: source, token: token, conn: c, challenge: challenge, site: site)
                self.showOffer(offer)
                self.read(c, challenge, Data())
            case .pair(let newKey):
                guard self.phase == .approval, self.pending == nil else { c.cancel(); return }
                self.listener?.service = nil
                self.pairingKey = nil
                self.nearby.hideSetup()
                self.pending = (newKey, c, challenge)
                self.phase = .confirm(ShareWire.fingerprint(newKey))
                if !qr { self.timeout(after: self.wireless ? 55 : 120) }
                // Closing the phone screen cancels its pending request.
                c.read { [weak c] _, _ in c?.cancel() }
            case .test, .share:
                guard let key = self.key else { c.cancel(); return }
                self.ack(c, challenge, key)
                if case .share(let code) = request {
                    if let received = self.received { received(code) } else { self.offer(code) }
                } else {
                    self.tested = true
                    self.lastTest = c.route
                    if self.received == nil && Grabber.shared.canShowOffer { Pill.shared.show("Android connection works", .done) }
                }
            }
        }
    }

    private func showOffer(_ offer: PhoneOffer) {
        if let old = offers.updateValue(offer, forKey: offer.source) {
            if received == nil { Pill.shared.hide(offerID: old.id) }
            old.conn.cancel()
            old.completion?(nil)
        }
        changed()
        if received == nil && incoming == nil && Grabber.shared.canShowOffer {
            Pill.shared.show(offer.source.title + " code available", .info, seconds: 30, offerID: offer.id, buttons: [
                .init(title: "Copy") { [weak self] in self?.request(offer) },
                .init(title: "Dismiss", dismisses: true) { [weak self] in self?.removeOffer(offer.conn) }
            ])
            if offer.site != nil { Grabber.shared.checkArrival(offer.id) }
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if self?.offers[offer.source]?.requested == false { self?.removeOffer(offer.conn) }
        }
    }

    private func removeOffer(_ c: ShareChannel) {
        guard let offer = offers.values.first(where: { $0.conn === c }) else { return }
        if received == nil { Pill.shared.hide(offerID: offer.id) }
        offers.removeValue(forKey: offer.source)
        c.cancel()
        changed()
        if let completion = offer.completion { completion(nil) }
        else if offer.requested && received == nil {
            Pill.shared.show("Code unavailable. Check your phone.", .warning)
        }
    }

    func request(_ offer: PhoneOffer, completion: ((String?) -> Void)? = nil) {
        guard let current = offers[offer.source], current.conn === offer.conn, current.deadline > Date(),
              !current.requested, !paused, let key,
              let reply = try? AES.GCM.seal(Data(("copy " + current.token).utf8),
                  using: SymmetricKey(data: key), authenticating: current.challenge).combined else {
            if let completion { completion(nil) }
            else if received == nil { Pill.shared.show("Code unavailable. Check your phone.", .warning) }
            return
        }
        offers[offer.source]?.requested = true
        offers[offer.source]?.completion = completion
        if received == nil { Pill.shared.hide(offerID: current.id) }
        changed()
        current.conn.send(reply)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            self?.removeOffer(current.conn)
        }
    }

    private func ack(_ c: ShareChannel, _ challenge: Data, _ key: Data) {
        guard let reply = try? AES.GCM.seal(Data("OK".utf8), using: SymmetricKey(data: key),
                                            authenticating: challenge).combined else { c.cancel(); return }
        c.send(reply, final: true)
    }

    private func offer(_ code: String) {
        incomingID = UUID()
        incoming = code
        receivedAt = Date()
        let timestamp = receivedAt
        changed()
        if Grabber.shared.canShowOffer {
            Pill.shared.show("Android code · \(Hotkey.shared.current.label) to choose", .info, seconds: 30, offerID: incomingID, buttons: [
            .init(title: "Copy") { [weak self] in
                guard let self, self.receivedAt == timestamp else { return }
                _ = self.copyIfPending()
            },
            .init(title: "Dismiss", dismisses: true) { [weak self] in self?.forgetIncoming() }
            ])
        }
        Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if receivedAt == timestamp { forgetIncoming() }
        }
    }

    func copyIfPending() -> Bool {
        guard let value = incoming else { return false }
        forgetIncoming()
        guard (0..<30).contains(Date().timeIntervalSince(receivedAt)) else { return false }
        guard Paste.copy(value, expires: receivedAt.addingTimeInterval(30)) else {
            Pill.shared.show("Couldn’t copy this code.", .warning)
            return false
        }
        Pill.shared.show("Copied. Press ⌘V.", .done)
        return true
    }

    private func forgetIncoming() {
        if incoming != nil { Pill.shared.hide(offerID: incomingID) }
        incoming = nil
        changed()
    }

    static let pairingType = "_codes-pair._tcp"

    /// Publish only a temporary public key. A discovery result by itself
    /// never approves a new phone or changes an existing pairing.
    static func advertisement(host: String, publicKey: Data) -> Data {
        NetService.data(fromTXTRecord: ["v": Data("1".utf8), "host": Data((host + ".local").utf8),
                                      "key": Data(AndroidUSB.publicText(publicKey).utf8)])
    }

    func beginQR() {
        cancelSetup()
        bluetoothPairing = false
        wireless = false
        updating = false
        reconnectingUSB = false
        phase = .approval
        let receiver = InternetReceiver()
        setupReceiver = receiver
        let setup = P256.KeyAgreement.PrivateKey()
        pairingKey = setup
        receiver.onStatus = { [weak self,weak receiver] status in
            guard let self, let receiver, self.setupReceiver === receiver else { return }
            if status == .ready, let ticket = receiver.ticket, self.invite == nil {
                let name = self.usb.testEmulator == nil ? (AndroidUSB.hostname ?? "Mac") : "Codes-QR-Fixture"
                self.invite = PairInvite(host:name,publicKey:setup.publicKey.derRepresentation,ticket:ticket)
                self.timeout(after:90)
            } else if status == .unavailable || (status == .waiting && self.invite != nil) {
                self.fail("Internet connection lost. Create a new QR code to try again.")
            }
        }
        receiver.onChannel = { [weak self, weak receiver] channel in
            guard let self, let receiver, self.setupReceiver === receiver, self.invite?.valid == true,
                  self.phase == .approval, self.setupChannels.count < 3 else { channel.cancel(); return }
            self.accept(channel,forQR:true)
        }
        timeout(after:25)
        receiver.start(identity:InternetReceiver.newIdentity())
    }

    func beginBluetooth() {
        cancelSetup()
        bluetoothPairing = true
        wireless = false
        updating = false
        reconnectingUSB = false
        phase = .approval
        let setup = P256.KeyAgreement.PrivateKey()
        pairingKey = setup
        configureNearby()
        nearby.beginSetup(host:AndroidUSB.hostname ?? "Mac",publicKey:setup.publicKey.derRepresentation)
        timeout(after: 90)
    }

    func beginWireless() {
        cancelSetup()
        wireless = true
        bluetoothPairing = false
        updating = false
        reconnectingUSB = false
        phase = .approval
        guard let host = AndroidUSB.hostname else { return fail("Check your local hostname in Sharing settings.") }
        start()
        guard let listener else { return }
        let setup = P256.KeyAgreement.PrivateKey()
        pairingKey = setup
        listener.service = .init(name: "Codes – " + String(host.prefix(48)), type: Self.pairingType,
            domain: nil, txtRecord: Self.advertisement(host: host, publicKey: setup.publicKey.derRepresentation))
        timeout(after: 90)
    }

    func begin(update: Bool = false, reconnectUSB: Bool = false) {
        cancelSetup()
        wireless = false
        bluetoothPairing = false
        updating = update && paired
        reconnectingUSB = reconnectUSB && paired && pairedByUSB && !updating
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
        if !updating && !reconnectingUSB {
            start()
            guard listener != nil else { return }
        }
        setupTask = Task {
            if !reconnectingUSB {
                let result = await usb.install(device)
                guard !Task.isCancelled else { return }
                if let result { fail(result); return }
            }
            if updating {
                expiry?.cancel()
                phase = .success
                return
            }
            let attached = await usb.attach(device)
            if Task.isCancelled {
                if attached && device != cable { Task { [usb] in await usb.detach(device) } }
                return
            }
            guard attached else { return fail("Can’t connect over USB. Unlock the phone and reconnect the cable.") }
            if reconnectingUSB {
                setCable(device)
                tested = false
                expiry?.cancel()
                phase = .success
                return
            }
            setupCable = device
            let setup = P256.KeyAgreement.PrivateKey()
            pairingKey = setup
            phase = .approval
            timeout(after: 300)
            if let message = await usb.open(device, setup.publicKey.derRepresentation), !Task.isCancelled {
                fail(message)
            }
        }
    }

    func acceptMatch() {
        guard let pending, case .confirm = phase else { return }
        guard pending.conn.ready else { fail("Your phone disconnected. Try again."); return }
        var newIdentity: String?
        var enrollment: Data?
        if setupReceiver != nil {
            let identity = InternetReceiver.newIdentity()
            guard invite?.valid == true, setupChannels.contains(ObjectIdentifier(pending.conn)),
                  let ticket = EdgeRelay.ticket(identity),
                  let frame = InternetReceiver.invitation(ticket,key:pending.key,challenge:pending.challenge) else {
                fail("This QR code has expired. Create a new one."); return
            }
            newIdentity = identity
            enrollment = frame
        }
        guard store(pending.key.base64EncodedString(),newIdentity ?? "") else {
            fail("Can’t save to Keychain. Try unlocking your Mac."); return
        }
        forgetIncoming()
        self.pending = nil
        for offer in offers.values { offer.completion?(nil) }
        offers.removeAll()
        changed()
        for c in clients.values where c !== pending.conn { c.cancel() }
        lastTest = nil
        internetIdentity = newIdentity
        internetEnabled = newIdentity != nil
        key = pending.key
        paired = true
        setCable(setupCable)
        setupCable = nil
        tested = false
        if bluetoothPairing || newIdentity != nil {
            // A QR replacement starts with the same routes as the new phone.
            // Keep the previous preference until the user actually approves.
            nearbyEnabled = bluetoothPairing
            if received == nil { UserDefaults.standard.set(nearbyEnabled,forKey:"shareNearby") }
        }
        pause(false)
        if let enrollment, let receiver = setupReceiver {
            // Retire the public setup room as soon as its final frame drains.
            setupReceiver = nil
            setupChannels.remove(ObjectIdentifier(pending.conn))
            let closed = pending.conn.closed
            pending.conn.closed = { closed?(); receiver.stop() }
            pending.conn.send(enrollment,final:true)
            Task { [weak receiver] in
                try? await Task.sleep(nanoseconds:4_000_000_000)
                receiver?.stop()
            }
        } else { ack(pending.conn, pending.challenge, pending.key) }
        cancelSetup()
        phase = .success
    }

    private func timeout(after seconds: UInt64) {
        expiry?.cancel()
        expiry = Task {
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            fail("Setup timed out. Check the connection and try again.")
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
        if let device = setupCable, device != cable { Task { [usb] in await usb.detach(device) } }
        setupCable = nil
        expiry?.cancel()
        expiry = nil
        listener?.service = nil
        pairingKey = nil
        nearby.hideSetup()
        if !paired || !nearbyEnabled || paused { nearby.stop() }
        let abandoned = pending?.conn
        pending = nil
        abandoned?.cancel()
        let receiver = setupReceiver
        setupReceiver = nil
        invite = nil
        receiver?.stop()
        for id in setupChannels { clients[id]?.cancel() }
        setupChannels.removeAll()
        phase = .idle
        if !paired || paused { closeListener() }
    }
}
