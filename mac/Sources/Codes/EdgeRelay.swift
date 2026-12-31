import Foundation
import CryptoKit

private final class FixedRelay: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Only the desktop knows the owner credential. The phone gets a capability
/// for reaching this one desktop. Both are independent of the pairing key.
@MainActor final class EdgeRelay {
    private static let endpoint = URL(string:"wss://codes-relay.mamjad.dev/v1")!
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = .infinity
        return URLSession(configuration:config, delegate:FixedRelay(), delegateQueue:nil)
    }()
    private var socket: URLSessionWebSocketTask?
    private var channels = [Data:ShareChannel]()
    private var timer: Task<Void,Never>?
    private var pingTimeout: Task<Void,Never>?
    private var ready = false
    var connected: (() -> Void)?
    var disconnected: (() -> Void)?
    var incoming: ((ShareChannel) -> Void)?

    static func ticket(_ identity: String) -> String? {
        guard identity.utf8.count == 73,
              identity.range(of:"^desktop1\\.[0-9a-f]{64}$",options:.regularExpression) != nil else { return nil }
        return "codes1." + SHA256.hash(data:Data(identity.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    func start(_ identity: String) {
        var request = URLRequest(url:Self.endpoint, timeoutInterval:15)
        request.setValue("Bearer " + identity, forHTTPHeaderField:"Authorization")
        let task = Self.session.webSocketTask(with:request)
        task.maximumMessageSize = 265
        socket = task
        task.resume()
        receive(task)
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds:12_000_000_000) } catch { return }
            if self?.ready == false { self?.failed(); return }
            while !Task.isCancelled {
                self?.ping()
                do { try await Task.sleep(nanoseconds:25_000_000_000) } catch { return }
            }
        }
    }

    func ping() {
        guard let socket, ready, pingTimeout == nil else { return }
        pingTimeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds:8_000_000_000) } catch { return }
            self?.failed()
        }
        socket.sendPing { [weak self] error in
            Task { @MainActor in
                self?.pingTimeout?.cancel()
                self?.pingTimeout = nil
                if error != nil { self?.failed() }
            }
        }
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self,weak task] result in
            Task { @MainActor in
                guard let self, let task, self.socket === task else { return }
                guard case .success(.data(let frame)) = result else { self.failed(); return }
                self.handle(frame)
                if self.socket === task { self.receive(task) }
            }
        }
    }

    private func handle(_ frame: Data) {
        if !ready {
            guard frame == Data([0]) else { return failed() }
            ready = true
            connected?()
            return
        }
        guard frame.count >= 9, let kind = frame.first else { return failed() }
        let id = Data(frame.dropFirst().prefix(8))
        switch kind {
        case 1 where frame.count == 9:
            guard channels[id] == nil else { return failed() }
            guard channels.count < 4, let incoming else { write(3,id); return }
            let channel = ShareChannel(relay: { [weak self] bytes, final in
                self?.write(final ? 4 : 2,id,bytes)
            }, close: { [weak self] finished in
                guard let self, self.channels.removeValue(forKey:id) != nil else { return }
                if !finished { self.write(3,id) }
            })
            channels[id] = channel
            incoming(channel)
        case 2 where frame.count > 9:
            channels[id]?.receiveRelay(Data(frame.dropFirst(9)))
        case 3 where frame.count == 9:
            channels.removeValue(forKey:id)?.cancel()
        default: failed()
        }
    }

    private func write(_ kind: UInt8, _ id: Data, _ body: Data = Data()) {
        guard let socket else { return }
        socket.send(.data(Data([kind]) + id + body)) { [weak self] error in
            Task { @MainActor in
                if error != nil { self?.failed() }
                else if kind == 4 { self?.channels.removeValue(forKey:id)?.cancel() }
            }
        }
    }

    private func failed() {
        guard socket != nil else { return }
        stop()
        disconnected?()
    }

    func stop() {
        timer?.cancel()
        pingTimeout?.cancel()
        ready = false
        socket?.cancel(with:.goingAway,reason:nil)
        socket = nil
        let previous = channels.values
        channels.removeAll()
        for channel in previous { channel.cancel() }
    }
}
