import Foundation
import Network
import CryptoKit

/// Internet access is opt-in. An iroh endpoint forwards only to a private
/// Unix socket owned by this receiver. There is no remote pairing, general
/// TCP proxy, shell, notification feed, or access to the other code sources.
@MainActor final class InternetReceiver {
    enum Status: String {
        case off = "Off", starting = "Starting", ready = "Ready"
        case waiting = "Waiting for internet", unavailable = "Unavailable"
    }

    var executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/CodesTransport")
    var onStatus: ((Status) -> Void)?
    var onChannel: ((ShareChannel) -> Void)?
    private(set) var ticket: String?
    private var identity: String?
    private var listener: NWListener?
    private var directory: URL?
    private var process: Process?
    private var output: Pipe?
    private var lifetime: Pipe?
    private var buffer = Data()
    private var readingShortTicket = false
    private var retry: Task<Void,Never>?
    private var attempts = 0

    static func newIdentity() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { bytes in
            bytes.map { String(format:"%02x",$0) }.joined()
        }
    }

    static func validTicket(_ text: String) -> Bool {
        (60...900).contains(text.utf8.count) && text.hasPrefix("endpoint") &&
            text.utf8.allSatisfy { (97...122).contains($0) || (50...55).contains($0) }
    }

    static func invitation(_ ticket: String, key: Data, challenge: Data) -> Data? {
        guard validTicket(ticket), key.count == 32, challenge.count == 32,
              let box = try? AES.GCM.seal(Data(ticket.utf8), using: SymmetricKey(data:key),
                                         authenticating:challenge).combined else { return nil }
        return Data([UInt8(box.count >> 8),UInt8(box.count & 255)]) + box
    }

    func start(identity: String) {
        guard self.identity != identity || (listener == nil && retry == nil) else { return }
        stop()
        guard identity.range(of: "^[0-9a-f]{64}$",options:.regularExpression) != nil,
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            onStatus?(.unavailable)
            return
        }
        self.identity = identity
        listen()
    }

    private func listen() {
        guard identity != nil else { return }
        onStatus?(.starting)
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codes-" + UUID().uuidString.prefix(16))
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            directory = folder
            let path = folder.appendingPathComponent("receive").path
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .unix(path:path)
            let socket = try NWListener(using: parameters)
            listener = socket
            socket.newConnectionHandler = { [weak self,weak socket] c in
                Task { @MainActor in
                    guard let self, let socket, self.listener === socket, self.ticket != nil,
                          let onChannel = self.onChannel else { c.cancel(); return }
                    onChannel(ShareChannel(c,route:.internet))
                }
            }
            socket.stateUpdateHandler = { [weak self,weak socket] state in
                Task { @MainActor in
                    guard let self, let socket, self.listener === socket else { return }
                    switch state {
                    case .ready: self.launch(path:path)
                    case .failed: self.failed()
                    default: break
                    }
                }
            }
            socket.start(queue:.main)
        } catch { failed() }
    }

    private func launch(path:String) {
        guard let identity, process == nil else { return }
        let output = Pipe(), lifetime = Pipe(), helper = Process()
        // Close the helper on normal shutdown, pause, or loss of the parent
        // process. No secret goes into an argument or diagnostic log.
        helper.executableURL = URL(fileURLWithPath:"/bin/sh")
        helper.arguments = ["-c", """
            "$1" listen-unix --socket-path "$2" -v </dev/null &
            child=$!
            exec 2>/dev/null
            trap '/bin/kill "$child" 2>/dev/null || true' EXIT
            read -r unused || true
            """, "CodesTransport", executable.path, path]
        helper.environment = ["IROH_SECRET":identity,"RUST_LOG":"off","PATH":"/usr/bin:/bin"]
        helper.standardInput = lifetime
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = output
        self.lifetime = lifetime
        self.output = output
        process = helper
        output.fileHandleForReading.readabilityHandler = { [weak self,weak helper] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            Task { @MainActor in
                guard let self,let helper,self.process === helper else { return }
                if data.isEmpty { self.failed() } else { self.consume(data) }
            }
        }
        do { try helper.run() } catch { failed(); return }
        retry = Task { [weak self, weak helper] in
            do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
            if let self, let helper, self.process === helper, self.ticket == nil { self.failed() }
        }
    }

    private func consume(_ data:Data) {
        guard ticket == nil else { return }
        buffer.append(data)
        guard buffer.count < 8192 else { return failed() }
        while let end = buffer.firstIndex(of:10) {
            let line = String(decoding:buffer[..<end],as:UTF8.self)
            buffer.removeSubrange(...end)
            if line.contains("Failed to connect to the home relay") { return failed() }
            // In verbose mode the second ticket contains only the endpoint
            // and relay, so a change of Wi-Fi won't leave stale LAN addresses.
            if line == "or:" { readingShortTicket = true; continue }
            guard readingShortTicket, line.hasPrefix("dumbpipe connect-unix ") else { continue }
            let value = String(line.split(separator:" ").last ?? "")
            guard Self.validTicket(value) else { return failed() }
            ticket = value
            buffer.removeAll()
            retry?.cancel()
            retry = nil
            attempts = 0
            onStatus?(.ready)
            return
        }
    }

    private func failed() {
        shutdown()
        guard identity != nil else { return }
        onStatus?(.waiting)
        let delay = ShareLink.retryDelay(attempts+1)
        attempts += 1
        retry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delay*1_000_000_000) } catch { return }
            self?.retry = nil
            self?.listen()
        }
    }

    private func shutdown() {
        retry?.cancel()
        retry = nil
        ticket = nil
        readingShortTicket = false
        buffer.removeAll()
        output?.fileHandleForReading.readabilityHandler = nil
        output = nil
        try? lifetime?.fileHandleForWriting.close()
        lifetime = nil
        process = nil
        listener?.cancel()
        listener = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    func stop() {
        identity = nil
        attempts = 0
        shutdown()
        onStatus?(.off)
    }
}
