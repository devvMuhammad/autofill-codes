import Foundation
var failures = 0
func expect(_ label: String, _ got: String?, _ want: String?) {
    if got != want { failures += 1; print("FAIL \(label): got \(got ?? "nil"), want \(want ?? "nil")") }
}
testVerification()
testSuggestions()
// Bridge's own cases.
let cases: [(String, String, String)] = [
    ("22000", "G-482913 is your Google verification code.", "482913"),
    ("8558", "Your HBL OTP is 7731. Do not share it with anyone.", "7731"),
    ("32665", "123 456 is your Instagram code. Don't share it.", "123456"),
    ("106", "[Alipay] Your verification code is 552901, valid for 5 minutes.", "552901"),
    ("+1 555 0100", "Uber: Your code is 4821. Never share this code.", "4821"),
    ("+92 300 1234567", "Use 908172 to log in to your account. - Daraz", "908172"),
    ("40404", "Your code for Discord: 661204", "661204"),
    ("AD-HDFCBK", "OTP 349201 for txn of Rs 1,500.00 at AMAZON. Valid 3 mins.", "349201"),
    ("GitHub", "[GitHub] Please verify your device. Verification code: 829104", "829104"),
]
for (title, text, want) in cases { expect(text, Otp.codeOf(title: title, text: text), want) }
expect("amount", Otp.codeIn("You paid Rs 5000 to Ali. Balance 12,340."), nil)
expect("no keyword", Otp.codeIn("Meet at 1430 near gate 7"), nil)
expect("date", Otp.codeIn("Dec 3, 2026: your security code is 771203"), "771203")
expect("phone", Otp.codeIn("Call us on 0800 123 4567 to verify your account"), nil)

// A realistic multipart email: base64 subject, quoted-printable HTML.
let email = """
From: "GitHub" <noreply@github.com>\r
To: me@gmail.com\r
Subject: =?UTF-8?B?W0dpdEh1Yl0gUGxlYXNlIHZlcmlmeSB5b3VyIGRldmljZQ==?=\r
Date: \(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .none))Thu, 11 Dec 2026 10:00:00 +0000\r
Content-Type: multipart/alternative; boundary="b1"\r
\r
--b1\r
Content-Type: text/html; charset="utf-8"\r
Content-Transfer-Encoding: quoted-printable\r
\r
<html><head><style>.x{color:red}</style></head><body><p>Hey there!</p><p>A sign in attempt requires further verification. To complete the sign in, enter the verification code on the unrecognized device.</p><p style=3D"font-size:24px">Verification code: <strong>482913</strong></p><p>GitHub, Inc. 88 Colin P Kelly Jr Street, San Francisco, CA 94107</p></body></html>\r
--b1--\r
"""
let msg = Mime.parse(email.data(using: .utf8)!)
expect("subject", msg.subject, "[GitHub] Please verify your device")
expect("from", msg.fromName, "GitHub")
expect("email code", Otp.codeOf(title: msg.subject, text: msg.body), "482913")
expect("email sender", Otp.emailSender(subject: msg.subject, fromName: msg.fromName, fromAddress: msg.fromAddress), "GitHub")
expect("vercel", Otp.emailSender(subject: "Your sign-in code", fromName: "", fromAddress: "noreply@vercel.com"), "Vercel")

// Matching codes to where you are.
var ctx = FrontContext(); ctx.host = "github.com"; ctx.windowTitle = "Sign in to GitHub · GitHub"; ctx.appName = "Google Chrome"
expect("score github", String(ctx.score("GitHub: me@x.com")), "3")
expect("score amazon", String(ctx.score("Amazon")), "0")
expect("display", ctx.displayName, "GitHub")
ctx.host = "www.amazon.co.uk"; expect("siteKey uk", ctx.siteKey, "amazon")
ctx.host = "accounts.google.com"; expect("siteKey google", ctx.siteKey, "google")
ctx.host = "login.live.com"; expect("alias microsoft", String(ctx.score("Microsoft: me@outlook.com")), "3")
import Security
import CoreImage
import AppKit
import SwiftUI

func check(_ name: String, _ result: Bool) { expect(name, String(result), "true") }
testInbox()
testLocalInboxes()
testVersions()
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--install-check" {
    do { try testInstaller(previous:URL(fileURLWithPath:CommandLine.arguments[2]), candidate:URL(fileURLWithPath:CommandLine.arguments[3])) }
    catch { print("FAIL installer",error); exit(1) }
}
MainActor.assumeIsolated {
    testRouting()
    testExpiredSelection()
}
if CommandLine.arguments.contains("--benchmark") { MainActor.assumeIsolated { benchmark() } }
let vector = "otpauth://totp/Example%3Ame?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8"
let account = LocalAccount(label: "", input: vector)!
expect("RFC 6238 59", account.code(at: Date(timeIntervalSince1970: 59)), "94287082")
expect("RFC 6238 1111111109", account.code(at: Date(timeIntervalSince1970: 1111111109)), "07081804")
expect("RFC 6238 20000000000", account.code(at: Date(timeIntervalSince1970: 20000000000)), "65353130")
check("rollover", account.remaining(at: Date(timeIntervalSince1970: 59)) == 1)
check("reject short key", LocalAccount(label: "Example", input: "123456") == nil)
check("reject unsupported", LocalAccount(label: "", input: vector + "&algorithm=bad") == nil)
check("reject zero period", LocalAccount(label: "", input: vector + "&period=0") == nil)
let qr = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(vector.utf8)])!.outputImage!.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
expect("QR import", LocalAccount.qr(in: qr), vector)

var cadence = FrameCadence()
let sampled = (0..<300).compactMap { cadence.sample(at: Double($0) / 30.0) }
check("preview decoupled from analysis", sampled.first == true && (70...84).contains(sampled.count))
check("sharpening is bounded", sampled.filter { $0 }.count <= 28)
let canvas = CIImage(color: CIColor(red: 0.9, green: 0.9, blue: 0.9)).cropped(to:CGRect(x:0,y:0,width:1680,height:1000))
let setupQR = qr.transformed(by: CGAffineTransform(translationX:810, y:295)).composited(over:canvas)
let windowQR = WindowQR.accounts(QRReader.payloads(in: setupQR))
check("setup QR in window-sized fixture",windowQR.count == 1 && windowQR.first?.name == account.name && windowQR.first?.secret == account.secret)
check("setup QR deduplication",WindowQR.accounts([vector,vector,"https://example.org"]).count == 1)
check("refuse unrelated QR",WindowQR.accounts(["https://example.org","otpauth://hotp/account?counter=1"]).isEmpty)

// Google Authenticator's export: several accounts in one protobuf-carrying QR code.
func varint(_ value: Int) -> [UInt8] {
    var rest = UInt64(value), out = [UInt8]()
    repeat { out.append(UInt8(rest & 0x7f) | (rest > 0x7f ? 0x80 : 0)); rest >>= 7 } while rest > 0
    return out
}
func field(_ number: Int, _ bytes: [UInt8]) -> [UInt8] { varint(number << 3 | 2) + varint(bytes.count) + bytes }
func field(_ number: Int, _ value: Int) -> [UInt8] { varint(number << 3) + varint(value) }
func exportEntry(_ secret: String, _ name: String, _ issuer: String, algorithm: Int = 1, digits: Int = 1, type: Int = 2) -> [UInt8] {
    field(1, field(1, Array(secret.utf8)) + field(2, Array(name.utf8)) + field(3, Array(issuer.utf8))
        + field(4, algorithm) + field(5, digits) + field(6, type))
}
func exportLink(_ entries: [[UInt8]], size: Int = 1, index: Int = 0, id: Int = 77) -> String {
    let payload = entries.flatMap { $0 } + field(2, 1) + field(3, size) + field(4, index) + field(5, id)
    let encoded = Data(payload).base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    return "otpauth-migration://offline?data=" + encoded
}
let rfcSecret = "12345678901234567890"
let exported = GoogleExport.parse(exportLink([
    exportEntry(rfcSecret, "Example:me", "Example", digits: 2),
    exportEntry("abcdefghijklmnopqrst", "me@example.com", "Vercel", algorithm: 2),
    exportEntry("ABCDEFGHIJKLMNOPQRST", "Solo", ""),
    exportEntry("counter-based-key-00", "Old", "Bank", type: 1),
    exportEntry("md5-is-unsupported-0", "Legacy", "Site", algorithm: 4),
    exportEntry("short", "Tiny", "Site"),
], size: 2, index: 1))
check("export parses", exported != nil)
expect("export names", exported?.accounts.map(\.name).joined(separator: "|"), "Example: me|Vercel: me@example.com|Solo")
expect("export RFC 6238 code", exported?.accounts.first?.code(at: Date(timeIntervalSince1970: 59)), "94287082")
check("export algorithm", exported?.accounts[1].algorithm == .SHA256 && exported?.accounts[1].digits == 6)
check("export skips what Codes can't generate", exported?.unsupported == 3)
check("export batch position", exported?.index == 1 && exported?.size == 2 && exported?.id == 77)
// The example in Google's own documentation: key JBSWY3DPEHPK3PXP for Example:alice@google.com.
let documented = GoogleExport.parse("otpauth-migration://offline?data=CjEKCkhlbGxvId6tvu8SGEV4YW1wbGU6YWxpY2VAZ29vZ2xlLmNvbRoHRXhhbXBsZTAC")
expect("documented export name", documented?.accounts.first?.name, "Example: alice@google.com")
check("documented export key", documented?.accounts.first?.secret == LocalAccount(label: "x", input: "JBSWY3DPEHPK3PXP")?.secret)
check("documented export is one code", documented?.size == 1 && documented?.index == 0 && documented?.unsupported == 0)
for bad in ["otpauth-migration://offline?data=", "otpauth-migration://offline?data=AAAA", "otpauth-migration://offline?data=CjEKCkhlbGxv",
            "otpauth-migration://offline?data=!!!!", "otpauth-migration://offline", vector, "https://example.com/?data=CjEK"] {
    check("reject bad export", GoogleExport.parse(bad) == nil)
}
check("reject impossible batch", GoogleExport.parse(exportLink([exportEntry(rfcSecret, "a", "b")], size: 1, index: 4)) == nil)
expect("export label repeats issuer once", GoogleExport.label(name: "GitHub: octo", issuer: "github"), "github: octo")
expect("export label without name", GoogleExport.label(name: "", issuer: "Stripe"), "Stripe")
expect("export label without anything", GoogleExport.label(name: " ", issuer: ""), "Account")
// A dense export still reads back from a QR image.
let dense = exportLink((0..<10).map { exportEntry("secret-key-number-\($0)-x", "person\($0)@example.com", "Service \($0)") })
let denseQR = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(dense.utf8)])!.outputImage!
    .transformed(by: CGAffineTransform(scaleX: 4, y: 4))
expect("export QR round trip", QRReader.payloads(in: denseQR).first, dense)
check("export QR holds ten accounts", GoogleExport.parse(QRReader.payloads(in: denseQR).first ?? "")?.accounts.count == 10)
// Importing twice must not duplicate, and a taken name must not hide an account.
let saved = [LocalAccount(label: "OpenAI", input: "JBSWY3DPEHPK3PXP")!]
let incoming = [LocalAccount(name: "OpenAI", secret: saved[0].secret, algorithm: .SHA1, digits: 6, period: 30),
                LocalAccount(name: "openai", secret: Data("another-setup-key-00".utf8), algorithm: .SHA1, digits: 6, period: 30),
                LocalAccount(name: "GitHub: work", secret: Data("github-work-key-0000".utf8), algorithm: .SHA1, digits: 6, period: 30),
                LocalAccount(name: "GitHub: work", secret: Data("github-work-key-1111".utf8), algorithm: .SHA1, digits: 6, period: 30)]
let merged = LocalAccounts.merge(incoming, into: saved)
expect("import merge", merged.map(\.name).joined(separator: "|"), "openai: 2|GitHub: work|GitHub: work (2)")
check("import twice adds nothing", LocalAccounts.merge(incoming, into: saved + merged).isEmpty)
ctx.host = "github.com"
check("numbered copy still matches its site", merged.allSatisfy { !$0.name.hasPrefix("GitHub") || ctx.score($0.name) == 3 })
var cache = CredentialCache()
cache.load(errSecInteractionNotAllowed, nil)
check("lock fails closed", !cache.save(["ticket":"example"]) { _,_ in fatalError() })
cache.load(errSecSuccess, Data("bad".utf8))
check("invalid fails closed", !cache.save(["ticket":"example"]) { _,_ in fatalError() })
cache.load(errSecSuccess, Data(#"{"ticket":"old","email:test":"kept"}"#.utf8))
check("no failed edit", !cache.save(["ticket":"new"]) { _,_ in errSecInteractionNotAllowed })
expect("rollback", cache.values["ticket"], "old")
check("successful edit", cache.save(["ticket":"new"]) { _,add in add ? errSecDuplicateItem : errSecSuccess })
expect("keep mail", cache.values["email:test"], "kept")
cache.load(errSecItemNotFound, nil)
check("no blind upsert", !cache.save(["ticket":"new"]) { _,add in add ? errSecDuplicateItem : errSecSuccess })
ctx.host = "github.example.com"
check("ignore misleading title", ctx.score("GitHub") == 0)
ctx.host = "github.net"
check("wrong suffix", ctx.score("GitHub") == 0)
ctx.host = "vercel.com"
check("account substring", ctx.score("Example: user@vercel.com") == 0)
check("partial", ctx.score("NotVercel") == 0)
let now = Date()
var mail = FoundCode(code:"111111", from:"Vercel", via:"Email", at: now)
let old = FoundCode(code:"111112", from:"Vercel", via:"Email", at: now.addingTimeInterval(-185))
let other = FoundCode(code:"111113", from:"GitHub", via:"Email", at: now)
let sms = FoundCode(code:"111114", from:"Vercel", via:"Messages", at: now)
ctx.hint = .email
check("email step", Routing.messages([other, sms, mail, old], for:ctx) == [mail])
ctx.hint = .authenticator
check("auth step", Routing.messages([mail], for:ctx).isEmpty)
ctx.hint = .sms
check("sms step", Routing.messages([mail, sms], for:ctx) == [sms])
ctx.hint = .unknown
mail.used = true
check("used, old, unrelated", Routing.messages([other, old, mail], for:ctx).isEmpty)
let resent = FoundCode(code:"111116", from:"Vercel", via:"Gmail", at: now.addingTimeInterval(-12))
check("do not reuse previous resend", Routing.messages([mail, resent], for:ctx).isEmpty)
check("wrong focus", !ctx.stillFocused())
let groupedPassword = "abcd efgh\u{00a0}ijkl\u{202f}mnop\n"
check("Gmail grouping", EmailAccount.appPassword(groupedPassword, for: "example@GMAIL.com") == "abcdefghijklmnop")
check("preserve other IMAP spaces", EmailAccount.appPassword("ab cd", for: "user@example.org") == "ab cd")
let choices = Hotkey.choices
check("distinct shortcuts", Set(choices.map { "\($0.keyCode)-\($0.modifiers)" }).count == choices.count)
check("two-key options", ["⌥V", "⌥C", "⌥Space"].allSatisfy(choices.map(\.label).contains))
import CryptoKit
let fakeDevice = "ABC device usb:1-1 product:demo model:Demo_Phone transport_id:17"
let usb = AndroidUSB.Device(id: "17", name: "Demo Phone")
check("USB data cable", AndroidUSB.parse("List of devices attached\n" + fakeDevice) == .found(usb))
check("USB phone selection", AndroidUSB.parse(fakeDevice + "\nDEF offline") == .multiple)
check("USB authorization", AndroidUSB.parse("ABC unauthorized transport_id:17") == .unauthorized)
check("USB offline", AndroidUSB.parse("ABC offline transport_id:17") == .offline)
check("USB missing transport", AndroidUSB.parse("ABC device") == .offline)
check("USB ignores wireless and emulator", AndroidUSB.parse("example._adb-tls-connect._tcp device\nemulator-5544 device\n192.168.0.5:5555 device") == .missing)
check("USB ignores headers", AndroidUSB.parse("List of devices attached\n\n") == .missing)
check("Codes USB route", AndroidUSB.hasRoute("UsbFfs tcp:47853 tcp:47853\n"))
check("USB ignores other routes", !AndroidUSB.hasRoute("UsbFfs tcp:47853 tcp:8787\nUsbFfs tcp:8787 tcp:47853\n"))
check("emulator route isolation", AndroidUSB.hasRoute("host-16 tcp:47853 tcp:47854", macPort: 47854)
    && !AndroidUSB.hasRoute("host-16 tcp:47853 tcp:47854"))
let sampleAPK = Data("sample package".utf8)
let sampleDigest = SHA256.hash(data: sampleAPK).map { String(format: "%02x", $0) }.joined()
check("USB skips identical APK", AndroidUSB.matchesAPK(sampleAPK, digest: sampleDigest + "\r\n"))
check("USB updates changed APK", !AndroidUSB.matchesAPK(Data("new package".utf8), digest: sampleDigest)
    && !AndroidUSB.matchesAPK(sampleAPK, digest: ""))
let macSetup = P256.KeyAgreement.PrivateKey()
let peerSetup = P256.KeyAgreement.PrivateKey()
let challenge = Data(repeating: 22, count: 32)
let linkKey = try! peerSetup.sharedSecretFromKeyAgreement(with: macSetup.publicKey)
    .withUnsafeBytes { Data(SHA256.hash(data: Data($0))) }
func frame(_ message: String, pair: Bool = false) -> Data {
    let sealed = try! AES.GCM.seal(Data(message.utf8), using: SymmetricKey(data: linkKey), authenticating: challenge)
    let id = pair ? peerSetup.publicKey.derRepresentation.base64EncodedString() : "-"
    return Data("\(id) \(sealed.combined!.base64EncodedString())".utf8)
}
let request = frame("pair", pair: true)
check("paired key agreement", ShareWire.parse(request, challenge: challenge, setup: macSetup, paired: nil) == .pair(linkKey))
check("reject closed setup", ShareWire.parse(request, challenge: challenge, setup: nil, paired: linkKey) == nil)
check("reject early share", ShareWire.parse(frame("123456", pair: true), challenge: challenge, setup: macSetup, paired: nil) == nil)
let testMessage = frame("123456")
check("user-selected digits", ShareWire.parse(testMessage, challenge: challenge, setup: nil, paired: linkKey) == .share("123456"))
check("reject replay", ShareWire.parse(testMessage, challenge: Data(repeating: 23, count: 32), setup: nil, paired: linkKey) == nil)
check("reject replaced phone", ShareWire.parse(testMessage, challenge: challenge, setup: nil, paired: Data(repeating: 5,count:32)) == nil)
check("reject after forget", ShareWire.parse(testMessage, challenge: challenge, setup: nil, paired: nil) == nil)
check("test without code", ShareWire.parse(frame("test"), challenge: challenge, setup: nil, paired: linkKey) == .test)
for bad in ["pair", "otp 1234", "123", "123456789", "1234\n1234", ""] {
    check("reject invalid share", ShareWire.parse(frame(bad), challenge: challenge, setup: nil, paired: linkKey) == nil)
}
let offerID = Data(repeating: 47, count: 16).base64EncodedString()
func phoneFrame(_ text: String) -> ShareWire.Request? {
    ShareWire.parse(frame(text), challenge: challenge, setup: nil, paired: linkKey)
}
check("phone mixed case", phoneFrame("code " + offerID + " Hs3-TB7") == .digits(offerID, "Hs3-TB7"))
check("selected token", phoneFrame("share Hs3-TB7") == .share("Hs3-TB7"))
for bad in ["H34X", "share code", "share A4-B4 extra", "share 12456", "share A234/56", "share H2--345",
            "code " + offerID + " 12345", "code " + offerID + " 1ab\n345"] {
    check("strict letter frame", phoneFrame(bad) == nil)
}
check("sms offer", phoneFrame("offer sms " + offerID) == .offer(.sms, offerID))
check("whatsapp offer", phoneFrame("offer whatsapp " + offerID) == .offer(.whatsapp, offerID))
check("telegram offer", phoneFrame("offer telegram " + offerID) == .offer(.telegram, offerID))
check("site-bound SMS offer", phoneFrame("site " + offerID + " 6 login.example.org") ==
    .offer(.sms, offerID, .init(host:"login.example.org", length:6)))
for bad in ["6 login.example.org:443", "7 www.example.org/otp", "0 site.net", "06 site.net",
            "9 site.net", "6 user@example.org", "5 127.0.0.1", "5 xn--brand.com", "6 site.net extra"] {
    check("reject invalid phone site", phoneFrame("site " + offerID + " " + bad) == nil)
}
check("offer response", phoneFrame("digits " + offerID + " 012345") == .digits(offerID, "012345"))
for bad in ["offer unknown " + offerID, "offer sms short", "offer sms " + offerID + " extra",
            "copy " + offerID, "digits " + offerID + " 1234a", "digits " + offerID + " 123456789"] {
    check("reject invalid offer frame", phoneFrame(bad) == nil)
}
MainActor.assumeIsolated {
    let routes: [ShareChannel.Route] = [.wifi,.usb,.bluetooth,.internet]
    for route in routes {
        check("internet never pairs", !route.allowsPairing(over:.internet) && !ShareChannel.Route.internet.allowsPairing(over:route))
        check("USB pairing stays local", route.allowsPairing(over:.usb) == (route == .usb))
        check("Bluetooth setup requires a Bluetooth channel", route.allowsPairing(over:.bluetooth) == (route == .bluetooth))
        check("Wi-Fi discovery supports virtual devices", route.allowsPairing(over:.wifi) == (route == .wifi || route == .usb))
    }
    let details = ShareLink.advertisement(host: "Test-Mac", publicKey: macSetup.publicKey.derRepresentation)
    let record = NetService.dictionary(fromTXTRecord: details)
    check("Wi-Fi discovery protocol", record["v"] == Data("1".utf8))
    check("Wi-Fi pairing host", record["host"] == Data("Test-Mac.local".utf8))
    check("Wi-Fi ephemeral public key", record["key"] == Data(AndroidUSB.publicText(macSetup.publicKey.derRepresentation).utf8))
    check("reconnection backoff cap", [0,1,2,3,6,9].map { ShareLink.retryDelay($0) } == [1,2,4,8,60,60])
    let descriptor = NearbyReceiver.descriptor(key:linkKey, psm:193)!
    let advertised = NearbyReceiver.pairingDescriptor("Test-Mac",publicKey:macSetup.publicKey.derRepresentation,psm:193)!
    check("Bluetooth setup framing", advertised.count == 101 && advertised.prefix(2) == Data([1,193])
        && advertised.dropFirst(2).prefix(91) == macSetup.publicKey.derRepresentation
        && advertised.dropFirst(93) == Data("Test-Mac".utf8))
    check("Bluetooth setup validates name and channel",
          NearbyReceiver.pairingDescriptor("a.b",publicKey:macSetup.publicKey.derRepresentation,psm:193) == nil &&
          NearbyReceiver.pairingDescriptor("Test-Mac",publicKey:macSetup.publicKey.derRepresentation,psm:0) == nil)
    let box = try! AES.GCM.SealedBox(combined:descriptor)
    let psm = try? AES.GCM.open(box,using:SymmetricKey(data:linkKey),authenticating:Data("Codes Bluetooth v1".utf8))
    check("Bluetooth channel descriptor", descriptor.count == 31 && psm == Data([1,0,193]))
    check("Bluetooth requires pairing", NearbyReceiver.descriptor(key:Data(),psm:193) == nil)
    check("Bluetooth independent reads", NearbyReceiver.descriptor(key:linkKey,psm:193) != descriptor)
    check("only paired requests can enroll",phoneFrame("internet") == .internet && phoneFrame("internet now") == nil)
    let ticket = "endpoint" + String(repeating:"a", count:70)
    let envelope = InternetReceiver.invitation(ticket,key:linkKey,challenge:challenge)!
    let contents = try! AES.GCM.open(AES.GCM.SealedBox(combined:envelope.dropFirst(2)),
                                    using:SymmetricKey(data:linkKey),authenticating:challenge)
    check("encrypted internet setup", contents == Data(ticket.utf8) && envelope.count == ticket.utf8.count+30)
    check("reject invalid route", !InternetReceiver.validTicket(ticket+" ") && !InternetReceiver.validTicket("endpoint"))
    let bytes = Data([1,2,3,4])
    let output = OutputStream.toMemory()
    let channel = ShareChannel(input:InputStream(data:bytes),output:output,route:.bluetooth)
    var closeCount = 0
    channel.closed = { closeCount += 1 }
    channel.start()
    var reply: Data?
    channel.read { read,_ in reply = read }
    channel.send(bytes)
    let sent = output.property(forKey:.dataWrittenToMemoryStreamKey) as? Data
    channel.cancel()
    channel.cancel()
    check("Bluetooth streams close once",reply == bytes && sent == bytes && closeCount == 1)
}
func emulatorDevice(_ usb: AndroidUSB) async -> AndroidUSB.Device? {
    guard usb.testEmulator == "emulator-5572", case .found(let device) = await usb.scan() else { return nil }
    return device
}
func hasEmulatorRoute(_ usb: AndroidUSB, _ device: AndroidUSB.Device) async -> Bool {
    guard let routes = await usb.run(["-t",device.id,"reverse","--list"]) else {
        print("FAIL reading test cable status"); exit(1)
    }
    return AndroidUSB.hasRoute(routes, macPort: usb.macPort)
}
MainActor.assumeIsolated { testInvites() }
if CommandLine.arguments.contains("--edge") {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds:90_000_000_000)
            print("FAIL edge timeout")
            exit(1)
        }
        Task { @MainActor in
            do { try await testEdge() }
            catch {
                print("FAIL edge", type(of:error), (error as NSError).code)
                exit(1)
            }
            print(failures == 0 ? "EDGE PASS" : "FAIL")
            exit(failures == 0 ? 0 : 1)
        }
        app.run()
    }
}
if CommandLine.arguments.contains("--share-emulator") {
    // Match and approve only in a dedicated development emulator, never on a hardware device.
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let link = ShareLink()
            link.usb.adb = ProcessInfo.processInfo.environment["TEST_ADB"] ?? "/opt/homebrew/bin/adb"
            link.usb.apk = URL(fileURLWithPath: "../share/.build/CodesShare.apk").standardizedFileURL.path
            link.usb.testEmulator = "emulator-5572"
            var saved = ""
            link.store = { value,_ in saved = value; return true }
            var gotShare = false
            var gotText = false
            var sharedLetters = false
            var receivedLetters = false
            var prompted = false
            var matchedSite = false
            var updating = false
            var updated = false
            var beforeReconnect: String?
            link.received = { value in
                if value == "123456" { gotShare = true }
                else if value == "Hg2-L91" { sharedLetters = true }
                else if value == "074921" && prompted { gotText = true }
                else { print("FAIL unexpected transfer"); exit(1) }
            }
            let discovery = CommandLine.arguments.contains("--wireless")
            let qr = CommandLine.arguments.contains("--qr")
            let internet = qr || CommandLine.arguments.contains("--internet")
            if discovery {
                link.beginWireless()
                print("Discovery started")
                fflush(stdout)
            } else {
                link.usb.macPort = 47854
                if qr {
                    link.beginQR()
                    for _ in 0..<125 {
                        if link.invite != nil { break }
                        try? await Task.sleep(nanoseconds:200_000_000)
                    }
                    guard let invite = link.invite, let cg = invite.image(),
                          let png = NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:]),
                          let path = ProcessInfo.processInfo.environment["TEST_QR"],
                          FileManager.default.createFile(atPath:path,contents:png,attributes:[.posixPermissions:0o600])
                    else { print("FAIL QR rendering"); exit(1) }
                    print("QR ready")
                    fflush(stdout)
                } else { link.begin() }
            }
            var last: AndroidUSB.Phase = .idle
            var transfers = 0
            let sampleCount = CommandLine.arguments.contains("--repeat") ? 7 : 1
            let testDeadline = ContinuousClock.now.advanced(by:.seconds(200))
            while ContinuousClock.now < testDeadline {
                try? await Task.sleep(nanoseconds:internet && gotShare ? 10_000_000 : 100_000_000)
                if internet && gotShare {
                    guard let offer = link.available.first else { continue }
                    check("authenticated remote test",link.lastTest == .internet)
                    print("Remote offer observed")
                    fflush(stdout)
                    if transfers == 0 && CommandLine.arguments.contains("--cold") {
                        // Wait well past the Android broadcast lifetime, like a
                        // person who takes a moment before pressing the shortcut.
                        try await Task.sleep(nanoseconds:18_000_000_000)
                    }
                    let start = Date()
                    guard offer.conn.route == .internet, offer.source == .sms,
                          await link.take(offer.id) == String(format:"%06d",74921 + transfers) else {
                        print("FAIL authenticated remote request")
                        exit(1)
                    }
                    print("Remote copy request to digits", Int(-start.timeIntervalSinceNow * 1000), "ms")
                    check("remote offer consumed", link.available.isEmpty)
                    transfers += 1
                    fflush(stdout)
                    if transfers < sampleCount { continue }
                    link.enableInternet(false)
                    check("disable drops endpoint", !link.internetEnabled && link.internet.ticket == nil && link.internetStatus == .off)
                    link.forget()
                    print(failures == 0 ? "INTERNET PASS" : "INTERNET FAIL")
                    exit(failures == 0 ? 0 : 1)
                }
                if gotShare && !updating {
                    updating = true
                    link.begin(update: true)
                }
                if let offer = link.available.first {
                    check("updated companion", updated)
                    if gotText && !receivedLetters {
                        check("letters require explicit selection", offer.site == nil && offer.source == .sms)
                        let code = await link.take(offer.id)
                        guard code == "Xs3-7YZ" else { print("FAIL letter SMS"); exit(1) }
                        receivedLetters = true
                        print("SMS letters complete")
                        fflush(stdout)
                    } else if gotText {
                        var page = FrontContext()
                        page.bundleID = "com.apple.Safari"
                        page.host = "login.example.org"
                        page.pageURL = "https://login.example.org/otp"
                        page.prompt.inspect("Enter your 6-digit SMS code")
                        let match = Routing.suggestions(for: page, local: LocalAccounts(), codes: [], links: [], phone: link.choices).automatic
                        guard match?.id == offer.id else { print("FAIL phone origin match"); exit(1) }
                        matchedSite = await link.take(offer.id) == "032193"
                        check("matching SMS requested by shortcut", matchedSite)
                    } else {
                        try? await Task.sleep(nanoseconds: 12_000_000_000)
                        check("explicit request before transfer", gotShare && !gotText && offer.source == .sms && offer.site == nil)
                        prompted = true
                        let clock = ProcessInfo.processInfo.systemUptime
                        let selected = link.choices.first
                        check("picker sees exact phone offer", selected?.id == offer.id && selected?.source == .sms)
                        let digits = await link.take(offer.id)
                        gotText = digits == "074921"
                        print("Phone request to digits", Int((ProcessInfo.processInfo.systemUptime-clock)*1000), "ms")
                        print("SMS selection complete")
                        fflush(stdout)
                    }
                    check("consumed offers disappear", link.choices.isEmpty)
                    let duplicate = await link.take(offer.id)
                    check("no request replay", duplicate == nil)
                    if !gotText { print("FAIL phone selection"); exit(1) }
                }
                if gotText && matchedSite {
                    check("user selected letters and numbers", sharedLetters && receivedLetters)
                    check("phone credential saved", !saved.isEmpty)
                    check("connection test", link.tested)
                    link.forget()
                    check("forget", !link.paired && !link.listening && saved.isEmpty)
                    if let device = await emulatorDevice(link.usb) {
                        for _ in 0..<20 {
                            if !(await hasEmulatorRoute(link.usb, device)) { break }
                            try? await Task.sleep(nanoseconds: 100_000_000)
                        }
                        let routeLeft = await hasEmulatorRoute(link.usb, device)
                        check("forget releases the USB port", !routeLeft)
                    } else { check("emulator still available", false) }
                    print(failures == 0 ? "SHARE PASS" : "SHARE FAIL")
                    exit(failures == 0 ? 0 : 1)
                }
                if last == link.phase { continue }
                last = link.phase
                if case .confirm = last { print("Emulator confirm") } else { print("Emulator", last) }
                fflush(stdout)
                switch last {
                case .found: link.install()
                case .confirm(let fingerprint):
                    guard let ui = await link.usb.run(["-s","emulator-5572","exec-out","uiautomator","dump","/dev/tty"], timeout: 12),
                          ui.contains("app.codes.share"), ui.contains(fingerprint) else {
                        print("FAIL phone confirmation"); exit(1)
                    }
                    link.acceptMatch()
                case .success:
                    if internet {
                        link.cancelSetup()
                        if qr {
                            check("QR enabled edge sharing",link.internetEnabled && !link.pairedByUSB && !saved.isEmpty)
                        } else {
                            check("internet off by default",!link.internetEnabled && link.internet.ticket == nil)
                            link.enableInternet(true)
                        }
                        for _ in 0..<120 {
                            if link.internetStatus == .ready { break }
                            try? await Task.sleep(nanoseconds:200_000_000)
                        }
                        guard link.internetStatus == .ready else { print("FAIL internet startup",link.internetStatus); exit(1) }
                        print("Internet ready")
                        fflush(stdout)
                        continue
                    }
                    if discovery {
                        check("Wi-Fi credential saved", !saved.isEmpty && link.paired)
                        link.forget()
                        print(failures == 0 ? "WIRELESS PASS" : "WIRELESS FAIL")
                        exit(failures == 0 ? 0 : 1)
                    }
                    if updating {
                        if !link.reconnectingUSB {
                            guard let device = await emulatorDevice(link.usb),
                                  await hasEmulatorRoute(link.usb, device) else {
                                print("FAIL no test cable"); exit(1)
                            }
                            beforeReconnect = saved
                            await link.usb.detach(device)
                            guard !(await hasEmulatorRoute(link.usb, device)) else {
                                print("FAIL test cable disconnect"); exit(1)
                            }
                            link.begin(reconnectUSB: true)
                            continue
                        }
                        check("reconnect preserves pairing", beforeReconnect == saved && link.paired && !link.tested)
                        updated = true
                        print("Companion updated")
                        fflush(stdout)
                    }
                    link.cancelSetup()
                case .error: exit(1)
                default: break
                }
            }
            print("Emulator timed out"); exit(1)
        }
        app.run()
    }
}
if CommandLine.arguments.contains("--web-fields") {
    MainActor.assumeIsolated { testWebFields() }
}
if CommandLine.arguments.contains("--fields") {
    MainActor.assumeIsolated { testFieldDelivery() }
}
if CommandLine.arguments.contains("--panel") || CommandLine.arguments.contains("--live-picker") {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let sample = ["Demo: Red", "Demo: Blue", "Demo: Yellow"].map {
                PickerAccount(accountID: UUID(), name: $0, code: "000000",
                              expires: Date().addingTimeInterval(22), period: 30, matched: false)
            }
            if CommandLine.arguments.contains("--live-picker") {
                await livePickerChecks(app, sample: sample)
                await testImportedShortcut(app)
                if CommandLine.arguments.contains("--from-settings") {
                    await testImportedShortcut(app, inSettings: true)
                }
                print(failures == 0 ? "LIVE PICKER PASS" : "\(failures) FAILED")
                exit(failures == 0 ? 0 : 1)
            }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            for test in ["search", "click", "escape"] {
                let pending = Task { @MainActor in await AccountPicker.shared.pick(sample, destination: nil) }
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let panel = app.windows.compactMap({$0 as? AccountPanel}).first(where: { $0.isVisible }) else {
                    print("FAIL visible picker"); exit(1)
                }
                check("nonactivating", NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
                @MainActor func type(_ key: UInt16, _ characters: String) {
                    panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key)!)
                }
                if test == "search" {
                    // On a cold launch, AppKit may still be assigning the field editor.
                    for _ in 0..<40 {
                        if panel.isKeyWindow && panel.firstResponder is NSTextView { break }
                        try? await Task.sleep(nanoseconds: 25_000_000)
                    }
                    check("first responder is search field", panel.firstResponder is NSTextView)
                    type(11, "b")
                    for _ in 0..<40 {
                        if panel.list?.rows.map(\.name) == ["Demo: Blue"] { break }
                        try? await Task.sleep(nanoseconds: 25_000_000)
                    }
                    check("search by typing", panel.list?.rows.map(\.name) == ["Demo: Blue"])
                    type(36, "\r")
                } else if test == "click" {
                    let point = NSPoint(x: 140, y: panel.frame.height - 236)
                    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        panel.sendEvent(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
                    }
                } else { type(53, "\u{1b}") }
                try? await Task.sleep(nanoseconds: 100_000_000)
                check("dismiss on \(test)", !panel.isVisible)
                AccountPicker.shared.finish(nil)
                let picked = await pending.value
                let expected = test == "click" ? "Demo: Yellow" : test == "search" ? "Demo: Blue" : nil
                check("picked by \(test)", picked?.name == expected)
                check("front application preserved", NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
            }
            await livePillChecks(app)
            await livePickerChecks(app, sample: sample)
            print(failures == 0 ? "PANEL PASS" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
        app.run()
    }
}
if CommandLine.arguments.contains("--layout") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        testShortcutPolicy()
        let fresh = SettingsModel(accessGranted: false)
        fresh.registered = true
        captureSettings(fresh, "new", light: true)
        renderPillExamples()
        renderInlineExamples()
        renderOfferExamples()
        check("issuer logo", BrandIcon.image(for: "GitHub") != nil)
        check("host logo", BrandIcon.image(for: "vercel.com") != nil)
        check("alias logo", BrandIcon.image(for: "Amazon Web Services") != nil)
        check("no fuzzy logo", BrandIcon.image(for: "NotGitHub") == nil)
        let demoAccounts = ["Vercel: morgan@example.com", "GitHub: personal@example.com",
                            "GitHub: work@example.com", "Amazon Web Services: production", "Linear: Design team"]
        let demos = demoAccounts.enumerated().map { i, name in
            PickerAccount(accountID: UUID(), name: name, code: ["891204", "482913", "773201", "361892", "172341"][i],
                          expires: Date().addingTimeInterval(Double(29 - i * 4)), period: 30,
                          matched: name.hasPrefix("GitHub"))
        }
        let list = AccountList(demos, destination: "github.com")
        check("stable match order", list.rows.map(\.name) == [demoAccounts[1],demoAccounts[2],demoAccounts[0],demoAccounts[3],demoAccounts[4]])
        check("grouped digits", list.rows.first?.grouped == "482 913")
        check("expiry clamps to zero", demos[0].remaining(Date().addingTimeInterval(31)) == 0)
        list.query = "work git"
        check("account search", list.rows.map(\.name) == [demoAccounts[2]])
        list.query = "no results"
        list.move(1)
        check("empty search", list.rows.isEmpty && list.selected == nil)
        list.query = ""
        var chosen: UUID?
        list.choose = { chosen = $0?.id }
        let panel = AccountPanel(contentRect: NSRect(x: 0, y: 0, width: AccountList.width, height: list.height),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.list = list
        @MainActor func press(_ code: UInt16) {
            panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
        }
        press(126)
        check("wrap up", list.selected == demos.last?.id)
        list.hover(demos[0].id)
        check("stationary pointer preserves keyboard choice", list.selected == demos.last?.id)
        press(125); press(125); press(36)
        check("return chooses highlighted account", chosen == demos[2].id)
        press(53)
        check("escape dismisses", chosen == nil)
        list.move(-1)
        let chooser = NSHostingView(rootView: AccountPickerView(list: list))
        panel.contentView = chooser
        for (name, look) in [("light", NSAppearance.Name.aqua),("dark", .darkAqua)] {
            panel.appearance = NSAppearance(named: look)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            chooser.layoutSubtreeIfNeeded()
            check("picker layout", chooser.fittingSize == NSSize(width: AccountList.width, height: list.height))
            if let rep = chooser.bitmapImageRepForCachingDisplay(in: chooser.bounds) {
                chooser.cacheDisplay(in: chooser.bounds, to: rep)
                let file = URL(fileURLWithPath: ".build/picker-\(name).png")
                try? rep.representation(using: .png, properties: [:])?.write(to: file)
            }
        }
        let model = SettingsModel(accessGranted: true)
        model.registered = true
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.edit(.email, value: "example@gmail.com")
        model.pastePassword(from: board)
        check("empty paste", model.error != nil && model.secret.isEmpty)
        board.setString(groupedPassword, forType: .string)
        model.pastePassword(from: board)
        check("paste button", model.secret == "abcdefghijklmnop" && model.error == nil)
        model.edit(nil)
        check("clear on dismiss", model.secret.isEmpty)
        // Verify responder routing without reading or overwriting the user's clipboard.
        final class TestEditor: NSTextView {
            override func paste(_ sender: Any?) { string = "dummy" }
        }
        let window = EditingWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 45),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        let editor = TestEditor(frame: window.contentView!.bounds)
        window.contentView = editor
        window.makeFirstResponder(editor)
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
             timestamp: 0, windowNumber: window.windowNumber, context: nil,
             characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        check("command V dispatch", window.performKeyEquivalent(with: key) && editor.string == "dummy")
        check("advanced starts collapsed", !model.showsAdvanced)
        model.edit(.advanced)
        check("advanced opens", model.showsAdvanced)
        model.edit(.authenticator)
        model.secret = "dummy"
        check("setup sits outside advanced", !model.showsAdvanced)
        model.edit(nil)
        check("closing clears setup", model.secret.isEmpty && !model.showsAdvanced)
        // An export arrives in parts. Each part is saved as it is read, to in-memory storage here.
        var stored = ""
        LocalAccounts.shared.store = { stored = $0; return true }
        let first = exportLink([exportEntry("first-part-key-00000", "one@example.com", "Linear"),
                                exportEntry("first-part-key-11111", "two@example.com", "Figma")], size: 2, index: 0)
        let second = exportLink([exportEntry("second-part-key-0000", "three@example.com", "Notion"),
                                 exportEntry("counter-based-key-00", "Old", "Bank", type: 1)], size: 2, index: 1)
        model.edit(.authenticator)
        model.secret = first
        model.submit()
        check("export pasted as a link", model.editor == .scan && model.progress == [1, 2] && !model.finished)
        check("first part saved", LocalAccounts.shared.accounts.count == 2 && stored.contains("Linear"))
        model.accept([first])
        check("same code twice", LocalAccounts.shared.accounts.count == 2 && model.progress == [1, 2])
        model.accept(["https://example.com"])
        check("unrelated QR keeps scanning", model.scanNote != nil && !model.finished)
        model.accept([second])
        check("export complete", model.finished && model.progress == nil && model.scanNote == nil)
        expect("import summary", model.importSummary, "Added 3 accounts. Skipped 1 unsupported account.")
        check("camera never started", model.camera == .off)
        captureSettings(model, "complete", light: true)
        check("usable export has a shortcut", model.importedUsableAccounts)
        model.edit(.authenticator)
        model.label = "Setup fixture"
        model.secret = "JBSWY3DPEHPK3PXP"
        model.submit()
        check("single account ends at picker instructions", model.finished && model.secret.isEmpty && model.importedUsableAccounts)
        if let last = LocalAccounts.shared.accounts.last, last.name == "Setup fixture" { LocalAccounts.shared.remove(last) }
        model.accept([exportLink([exportEntry("later-export-key-0000", "four@example.com", "Sentry")], id: 9)])
        expect("another export after finishing", model.importSummary, "Added 1 account.")
        check("later export saved", model.finished && LocalAccounts.shared.accounts.count == 4)
        model.edit(nil)
        model.accept([first, second])
        expect("import again", model.importSummary, "Those 2 accounts are already here.")
        model.edit(nil)
        check("scanner closes clean", !model.finished && model.progress == nil && model.editor == nil)
        model.accept([vector])
        check("single site QR fills the form", model.editor == .authenticator && model.secret == vector && model.label == "Example:me")
        model.edit(nil)
        model.accept([])
        check("unreadable image explains", model.editor == .authenticator && model.error != nil)
        model.edit(nil)
        LocalAccounts.shared.store = { _ in false }
        model.accept([exportLink([exportEntry("unsaved-key-00000000", "x", "y")], id: 5)])
        check("failed save is reported", model.scanNote != nil && !model.finished && LocalAccounts.shared.accounts.count == 4)
        model.edit(nil)
        model.edit(.email)
        check("email closes advanced", !model.showsAdvanced)
        model.edit(nil)
        for mode in [nil, SettingsModel.Editor.email, .advanced, .authenticator, .scan, .methods, .accounts] {
            model.edit(mode)
            captureSettings(model, mode.map { String(describing:$0) } ?? "default")
        }
        model.edit(nil)
        model.registered = false
        captureSettings(model, "conflict", light: true)
    }
}
print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
