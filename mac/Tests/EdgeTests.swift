import Foundation
import CryptoKit
import SwiftUI

@MainActor func testInvites() {
    let identity = InternetReceiver.newIdentity()
    let ticket = EdgeRelay.ticket(identity)!
    check("separate owner and phone credentials",identity != ticket && InternetReceiver.validTicket(ticket))
    check("strict owner credential",EdgeRelay.ticket(ticket) == nil && EdgeRelay.ticket(identity+"\n") == nil)
    check("reject appended URL", !InternetReceiver.validTicket(ticket+"https://example.net"))
    let invite = PairInvite(host:"Test-Mac",publicKey:macSetup.publicKey.derRepresentation,ticket:ticket)
    check("bounded QR",invite.payload.utf8.count < 350 && invite.image() != nil && invite.valid)
    check("owner stays private",!invite.payload.contains(identity))
    let expired = PairInvite(host:"Mac",publicKey:macSetup.publicKey.derRepresentation,ticket:ticket,duration:-1)
    check("QR expired",!expired.valid)
    func parsePair(_ value: String, _ proof: String?) -> ShareWire.Request? {
        ShareWire.parse(frame(value,pair:true), challenge:challenge,setup:macSetup,paired:nil,proof:proof)
    }
    let body = "pair " + invite.proof
    check("QR possession required",parsePair(body,invite.proof) == .pair(linkKey))
    check("local pairing cannot replace QR",parsePair("pair",invite.proof) == nil)
    check("QR cannot cross over to local setup",parsePair(body,nil) == nil)
    check("different QR proof",parsePair(body,expired.proof) == nil)
    let proof = ShareWire.challenge(paired:linkKey)
    let mac = try? AES.GCM.open(AES.GCM.SealedBox(combined:proof),using:SymmetricKey(data:linkKey),
                                authenticating:Data("Codes route proof v1".utf8))
    check("fresh authenticated challenge",proof.count == 32 && mac == Data("mac1".utf8)
          && proof != ShareWire.challenge(paired:linkKey))
}

// Only used with --edge. No Keychain, defaults writes, clipboard or real devices.
@MainActor func testEdge() async throws {
    let link = ShareLink()
    link.received = { _ in check("unexpected share",false) }
    link.usb.testEmulator = "emulator-5572"
    link.usb.macPort = 47854
    var state = ("","")
    link.store = { key,identity in state = (key,identity); return true }
    defer { link.stop() }
    struct Failed: Error {}
    func waitFor(_ event: () -> Bool) async throws {
        for _ in 0..<900 {
            if event() { return }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        throw Failed()
    }
    func checkSheet(_ phase: String) {
        let host = NSHostingView(rootView:PairingSheet(share:link))
        let size = host.fittingSize
        check("QR sheet fits in \(phase)", (380...390).contains(size.width) && (125...620).contains(size.height))
        print("QR sheet",phase,size)
    }
    func bytes(_ text:String) throws -> Data {
        let raw = text.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        guard let data = Data(base64Encoded:raw + String(repeating:"=",count:(4-raw.count%4)%4)) else { throw Failed() }
        return data
    }
    func phone(_ ticket: String) -> URLSessionWebSocketTask {
        var request = URLRequest(url:URL(string:"wss://codes-relay.mamjad.dev/v1")!)
        request.setValue("Bearer " + ticket,forHTTPHeaderField:"Authorization")
        let task = URLSession.shared.webSocketTask(with:request)
        task.resume()
        return task
    }
    func receive(_ ws:URLSessionWebSocketTask) async throws -> Data {
        guard case .data(let data) = try await ws.receive() else { throw Failed() }
        return data
    }
    func send(_ ws:URLSessionWebSocketTask, _ key: Data, _ challenge:Data, _ value:String,
              _ sender:String = "-") async throws {
        let frame = try AES.GCM.seal(Data(value.utf8), using:SymmetricKey(data:key),
                                      authenticating:challenge).combined!
        try await ws.send(.data(Data((sender + " " + frame.base64EncodedString() + "\n").utf8)))
    }
    print("Starting disposable edge enrollment"); fflush(stdout)
    checkSheet("introduction")
    link.enableNearby(true)
    link.beginQR()
    try await waitFor { link.invite != nil }
    guard let invite = link.invite else { throw Failed() }
    checkSheet("scan")
    let fields = invite.payload.components(separatedBy:":")
    let peer = try P256.KeyAgreement.PublicKey(derRepresentation:bytes(fields[5]))
    let own = P256.KeyAgreement.PrivateKey()
    let sender = own.publicKey.derRepresentation.base64EncodedString()
    let key = try own.sharedSecretFromKeyAgreement(with:peer).withUnsafeBytes { Data(SHA256.hash(data:Data($0))) }
    let bad = phone(fields[6])
    try await send(bad,key,receive(bad),"pair",sender)
    if (try? await receive(bad)) != nil { throw Failed() }
    check("unscanned request rejected",link.phase == .approval && state.0.isEmpty)
    let first = phone(fields[6])
    let nonce = try await receive(first)
    try await send(first,key,nonce,"pair " + fields[7],sender)
    try await waitFor { link.phase == .confirm(ShareWire.fingerprint(key)) }
    checkSheet("compare")
    check("comparison precedes saving", state.0.isEmpty && link.nearbyEnabled)
    link.acceptMatch()
    checkSheet("paired")
    let envelope = try await receive(first)
    let plain = try AES.GCM.open(AES.GCM.SealedBox(combined:envelope.dropFirst(2)),using:SymmetricKey(data:key),
                                 authenticating:nonce)
    let ticket = String(decoding:plain,as:UTF8.self)
    check("different room after approval",ticket != fields[6] && ticket == EdgeRelay.ticket(state.1))
    check("new paired key",state.0 == key.base64EncodedString())
    check("QR approval leaves Bluetooth off",!link.nearbyEnabled)
    try await waitFor { link.internetStatus == .ready }
    let retired = phone(fields[6])
    if (try? await receive(retired)) != nil { throw Failed() }
    print("One-time pairing and address rotation passed"); fflush(stdout)
    let saved = state
    link.beginQR()
    try await waitFor { link.invite != nil }
    link.cancelSetup()
    check("dismissal preserves pairing",saved == state && link.internet.ticket == ticket)

    // Saving a replacement is atomic. A locked Keychain must leave the
    // original identity and active channel intact and send no new ticket.
    link.beginQR()
    try await waitFor { link.invite != nil }
    guard let replacement = link.invite else { throw Failed() }
    let fields2 = replacement.payload.components(separatedBy:":")
    let peer2 = try P256.KeyAgreement.PublicKey(derRepresentation:bytes(fields2[5]))
    let key2 = try own.sharedSecretFromKeyAgreement(with:peer2).withUnsafeBytes { Data(SHA256.hash(data:Data($0))) }
    let next = phone(fields2[6])
    try await send(next,key2,receive(next),"pair " + fields2[7],sender)
    try await waitFor { link.phase == .confirm(ShareWire.fingerprint(key2)) }
    let store = link.store
    link.store = { _,_ in false }
    link.acceptMatch()
    link.store = store
    guard case .error = link.phase, (try? await receive(next)) == nil else { throw Failed() }
    checkSheet("retry")
    check("failed save preserves pairing",saved == state && link.internet.ticket == ticket && link.paired)
    link.cancelSetup()
    print("Failed replacement preserved the original pairing"); fflush(stdout)

    // Use this test's own disposable identity to force the relay to close
    // the first socket. No app action should be required to recover.
    let interruption = phone(saved.1)
    guard try await receive(interruption) == Data([0]) else { throw Failed() }
    interruption.cancel(with:.goingAway,reason:nil)
    try await waitFor { link.internet.ticket == nil }
    try await waitFor { link.internet.ticket == ticket && link.internetStatus == .ready }
    let reconnected = phone(ticket)
    let proof = try await receive(reconnected)
    try await send(reconnected,key,proof,"test")
    let answer = try await receive(reconnected)
    let received = try AES.GCM.open(AES.GCM.SealedBox(combined:answer),using:SymmetricKey(data:key),
                                    authenticating:proof)
    check("automatic recovery after socket loss",received == Data("OK".utf8) && state == saved)
    print("Automatic reconnection after socket loss passed"); fflush(stdout)

    link.pause(true)
    check("pause closes network",link.internet.ticket == nil && state == saved)
    link.pause(false)
    try await waitFor { link.internet.ticket == ticket }
    var samples = [Int]()
    for _ in 0..<5 {
        let start = Date()
        let ws = phone(ticket)
        let challenge = try await receive(ws)
        try await send(ws,key,challenge,"test")
        let ack = try await receive(ws)
        let ok = try AES.GCM.open(AES.GCM.SealedBox(combined:ack),using:SymmetricKey(data:key),authenticating:challenge)
        check("edge delivery",ok == Data("OK".utf8) && link.lastTest == .internet)
        samples.append(Int(-start.timeIntervalSinceNow * 1000))
    }
    print("Five fresh WebSocket tests through encrypted acknowledgment (ms)",samples)
    link.forget()
    check("forget revokes both credentials",state == ("","") && !link.paired && link.internet.ticket == nil)
}
