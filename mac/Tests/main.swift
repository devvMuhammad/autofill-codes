import Foundation
var failures = 0
func expect(_ label: String, _ got: String?, _ want: String?) {
    if got != want { failures += 1; print("FAIL \(label): got \(got ?? "nil"), want \(want ?? "nil")") }
}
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
            link.store = { saved = $0; return true }
            var gotShare = false
            link.received = { gotShare = $0 == "123456" }
            link.begin()
            var last: AndroidUSB.Phase = .idle
            for _ in 0..<900 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if gotShare {
                    check("phone credential saved", !saved.isEmpty)
                    check("connection test", link.tested)
                    link.forget()
                    check("forget", !link.paired && !link.listening && saved.isEmpty)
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
                case .success: link.cancelSetup()
                case .error: exit(1)
                default: break
                }
            }
            print("Emulator timed out"); exit(1)
        }
        app.run()
    }
}
if CommandLine.arguments.contains("--panel") {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let sample = ["Demo: Red", "Demo: Blue", "Demo: Yellow"].map {
                PickerAccount(accountID: UUID(), name: $0, code: "000000",
                              expires: Date().addingTimeInterval(22), period: 30, matched: false)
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
                    let point = NSPoint(x: 140, y: panel.frame.height - 212)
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
            print(failures == 0 ? "PANEL PASS" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
        app.run()
    }
}
if CommandLine.arguments.contains("--layout") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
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
        let panel = AccountPanel(contentRect: NSRect(x: 0, y: 0, width: 456, height: list.height),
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
            check("picker layout", chooser.fittingSize == NSSize(width:456, height:list.height))
            if let rep = chooser.bitmapImageRepForCachingDisplay(in: chooser.bounds) {
                chooser.cacheDisplay(in: chooser.bounds, to: rep)
                let file = URL(fileURLWithPath: ".build/picker-\(name).png")
                try? rep.representation(using: .png, properties: [:])?.write(to: file)
            }
        }
        let model = SettingsModel()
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
        check("setup remains inside advanced", model.showsAdvanced)
        model.edit(nil)
        check("closing advanced clears setup", model.secret.isEmpty && !model.showsAdvanced)
        model.edit(.email)
        check("email hides local authenticator", !model.showsAdvanced)
        model.edit(nil)
        let view = SettingsView(model: model)
        let host = NSHostingView(rootView: view)
        var advancedHeight: CGFloat = 0
        for mode in [nil, SettingsModel.Editor.email, .advanced, .authenticator] {
            model.edit(mode)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            let size = host.fittingSize
            check("layout", size.width >= 480 && size.height > 200 && size.height < 750)
            if mode == .advanced { advancedHeight = size.height }
            if mode == .authenticator { check("setup form expands advanced", size.height > advancedHeight) }
            print("Layout", size)
            host.setFrameSize(size)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                let file = URL(fileURLWithPath: ".build/layout-\(mode.map { String(describing:$0) } ?? "default").png")
                try? rep.representation(using: .png, properties: [:])?.write(to: file)
            }
        }
    }
}
print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
