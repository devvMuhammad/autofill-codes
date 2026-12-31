import Foundation
import CoreBluetooth
import Network

/// The protocol has one outstanding read per channel. Stream reads and writes
/// can be partial, including the challenge and the final acknowledgement.
@MainActor final class ShareChannel: NSObject, @preconcurrency StreamDelegate {
    enum Route: String {
        case wifi = "Wi-Fi", usb = "USB", bluetooth = "Bluetooth", internet = "Internet"

        func allowsPairing(over requested: Route) -> Bool {
            switch requested {
            // A virtual Wi-Fi device can present as loopback on the Mac.
            // The reverse is never allowed for an explicit USB setup.
            case .wifi: return self == .wifi || self == .usb
            case .usb: return self == .usb
            case .bluetooth: return self == .bluetooth
            case .internet: return false
            }
        }
    }
    private let tcp: NWConnection?
    private let radio: CBL2CAPChannel?
    private let input: InputStream?
    private let output: OutputStream?
    private var relayWrite: ((Data,Bool) -> Void)?
    private var relayClose: ((Bool) -> Void)?
    private var reader: ((Data, Bool) -> Void)?
    private var queue = Data()
    private var finish = false
    private var stopped = false
    var closed: (() -> Void)?
    private let kind: Route
    var route: Route {
        if kind == .wifi, tcp?.currentPath?.usesInterfaceType(.loopback) == true { return .usb }
        return kind
    }
    var ready: Bool {
        guard !stopped else { return false }
        if relayWrite != nil { return true }
        if let tcp { if case .ready = tcp.state { return true }; return false }
        return input?.streamStatus == .open
    }

    init(_ tcp: NWConnection, route: Route? = nil) {
        self.tcp = tcp
        kind = route ?? .wifi
        radio = nil
        input = nil
        output = nil
    }

    init(_ channel: CBL2CAPChannel) {
        tcp = nil
        radio = channel
        kind = .bluetooth
        input = channel.inputStream
        output = channel.outputStream
    }

    // Also used for transport tests with bounded in-memory streams.
    init(input: InputStream, output: OutputStream, route: Route) {
        self.input = input
        self.output = output
        kind = route
        tcp = nil
        radio = nil
    }

    init(relay: @escaping (Data,Bool) -> Void, close: @escaping (Bool) -> Void) {
        tcp = nil
        radio = nil
        input = nil
        output = nil
        kind = .internet
        relayWrite = relay
        relayClose = close
    }

    // WebSocket messages preserve frame boundaries. There is only one
    // outstanding read, so unsolicited data cannot become a second request.
    func receiveRelay(_ data: Data) {
        guard !stopped, !finish else { return }
        guard relayWrite != nil, let reader, (1...256).contains(data.count),
              data.last == 10, !data.dropLast().contains(10) else { cancel(); return }
        self.reader = nil
        reader(data,false)
    }

    func start() {
        if relayWrite != nil { return }
        if let tcp {
            tcp.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: Task { @MainActor in self?.cancel() }
                default: break
                }
            }
            tcp.start(queue: .main)
        } else {
            guard let input, let output else { cancel(); return }
            for stream in [input as Stream,output as Stream] {
                stream.delegate = self
                stream.schedule(in: .main, forMode: .common)
                stream.open()
            }
        }
    }

    func cancel() {
        guard !stopped else { return }
        stopped = true
        reader = nil
        relayClose?(finish)
        relayClose = nil
        relayWrite = nil
        queue.removeAll()
        tcp?.stateUpdateHandler = nil
        tcp?.cancel()
        for stream in [input as Stream?,output as Stream?].compactMap({ $0 }) {
            stream.delegate = nil
            stream.remove(from: .main, forMode: .common)
            stream.close()
        }
        let callback = closed
        closed = nil
        callback?()
    }

    func send(_ bytes: Data, final: Bool = false) {
        guard !stopped, !finish else { return }
        finish = final
        if let relayWrite { relayWrite(bytes,final); return }
        if let tcp {
            tcp.send(content: bytes, completion: .contentProcessed { [weak self] error in
                if error != nil || final { Task { @MainActor in self?.cancel() } }
            })
        } else {
            guard bytes.count <= 1024 - queue.count else { cancel(); return }
            queue.append(bytes)
            flush()
        }
    }

    private func flush() {
        guard let output, !stopped else { return }
        while !queue.isEmpty && output.hasSpaceAvailable {
            let count = queue.withUnsafeBytes { bytes in
                output.write(bytes.bindMemory(to: UInt8.self).baseAddress!, maxLength: bytes.count)
            }
            if count < 0 { cancel(); return }
            if count == 0 { return }
            queue.removeFirst(count)
        }
        if queue.isEmpty && finish {
            // Let CoreBluetooth drain the final PDU before closing the channel.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                self?.cancel()
            }
        }
    }

    func read(_ handler: @escaping (Data,Bool) -> Void) {
        guard !stopped else { return }
        if let tcp {
            tcp.receive(minimumIncompleteLength: 1, maximumLength: 256) { [weak self] data, _, done, error in
                Task { @MainActor in
                    guard let self, !self.stopped else { return }
                    guard let data, !data.isEmpty, error == nil else { self.cancel(); return }
                    handler(data, done)
                }
            }
        } else {
            reader = handler
            drain()
        }
    }

    private func drain() {
        guard let input, let reader, input.hasBytesAvailable, !stopped else { return }
        var buffer = [UInt8](repeating: 0, count: 256)
        let n = input.read(&buffer, maxLength: buffer.count)
        guard n > 0 else { cancel(); return }
        self.reader = nil
        reader(Data(buffer.prefix(n)), false)
    }

    func stream(_ stream: Stream, handle eventCode: Stream.Event) {
        guard !stopped else { return }
        if eventCode.contains(.hasBytesAvailable) { drain() }
        if eventCode.contains(.hasSpaceAvailable) { flush() }
        if eventCode.contains(.errorOccurred) || eventCode.contains(.endEncountered) { cancel() }
    }
}
