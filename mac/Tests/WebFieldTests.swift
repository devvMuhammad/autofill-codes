import AppKit
import Carbon.HIToolbox
import WebKit

/// An embedded, offline form. AppKit directs any keystrokes to this process
/// alone. The fixture emulates the paste command with a private pasteboard.
@MainActor private final class WebFieldWindow: NSWindow {
    let board = NSPasteboard.withUniqueName()
    let form: WKWebView
    var pastes = 0

    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let frame = CGRect(x: 0, y: 0, width: 428, height: 170)
        form = WKWebView(frame: frame, configuration: config)
        super.init(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        title = "Codes • Offline sample"
        sharingType = .none
        isReleasedWhenClosed = false
        contentView = form
        center()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.modifierFlags.contains(.command) && event.keyCode == kVK_ANSI_V {
            guard let token = board.string(forType: .string), ["082104", "Qe29Zm", "Qe2-9Zm"].contains(token) else { return }
            pastes += 1
            form.evaluateJavaScript("document.execCommand('insertText', false, '\(token)')", completionHandler: nil)
            return
        }
        super.sendEvent(event)
    }

    private static let html = """
        <!doctype html>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
        <style>
          body { font: 15px system-ui; margin: 20px; }
          input { width: 275px; height: 36px; box-sizing: border-box; margin: 3px; font-size: 19px; }
          .cell { width: 41px; text-align:center; }
        </style>
        <main></main>
        <script>
        function showForm(kind) {
          const content = document.querySelector("main")
          const split = kind.includes("split")
          const letters = kind.includes("letters")
          window.expected = letters ? (kind === "letters hyphen" ? "Qe2-9Zm" : "Qe29Zm") : "082104"
          const unrelated = {
            search: '<input type="search" aria-label="Search">',
            email: '<input type="email" placeholder="Enter your email address">',
            password: '<input type="password" aria-label="Password">',
            chat: '<input aria-label="Message the team">',
            editor: '<textarea aria-label="Code"></textarea>',
            promo: '<input placeholder="Promo code">',
            coupon: '<input aria-label="Code">',
            voucher: '<input placeholder="Enter code">',
            card: '<input aria-label="Security code" inputmode="numeric" autocomplete="cc-csc">',
            "locate card": '<input aria-label="Security code" inputmode="numeric" autocomplete="cc-csc">',
            address: '<input aria-label="Code">',
            name: '<input aria-label="Full name">',
            other: '<input><input aria-label="Authenticator code">',
            ordinary: '<input>',
            article: '<p>Enter your verification code on the next page</p>'
          }
          const prompt = kind === "ordinary" ? "Code Issues Pull requests" :
            kind === "voucher" ? "Redeem voucher" : kind.endsWith("card") ? "Card number Expiration date" :
            kind === "coupon" ? "Apply your coupon" : kind === "address" ? "Enter the postal code" :
            letters ? "Enter the " + window.expected.length + "-character verification code sent by email" :
            "Enter your 6-digit authenticator code"
          const cells = Array.from({length:6}, (_, i) =>
              '<input class="cell" aria-label="'+(letters ? 'Character' : 'Digit')+' '+(i+1)+' of 6" inputmode="'+(letters ? 'text' : 'numeric')+'" maxlength="1">')
          function wrap(inputs) { return '<span role="group">'+inputs.join("")+'</span>' }
          const boxes = kind.includes("paired") ? wrap(cells.slice(0,3))+wrap(cells.slice(3)) :
              kind.includes("wrapped") ? cells.map(cell => wrap([cell])).join("") : cells.join("")
          const single = '<input aria-label="Verification code" autocomplete="one-time-code" inputmode="'+(letters ? 'text' : 'numeric')+'">'
          const controls = unrelated[kind] || (split ? boxes : kind === "two" ? single+single :
              kind === "unlabelled" ? '<input placeholder="000000">' :
              kind === "label" ? '<label>Verification code <input autocomplete="one-time-code"></label>' : single)
          content.innerHTML = '<p>'+prompt+'</p><div>'+controls+'</div>'
          const inputs = content.querySelectorAll("input,textarea")
          if (split) inputs.forEach((box,i) => box.addEventListener("input", () => {
             if (box.value.length === 1 && inputs[i+1]) inputs[i+1].focus()
          }))
          if (!kind.includes("locate") && kind !== "two") inputs[0]?.focus()
          if (kind === "replace") { inputs[0].value = "290991"; inputs[0].select() }
          return inputs.length
        }
        function correct() {
          return Array.from(document.querySelectorAll("input")).map(box => box.value).join("") === window.expected
        }
        </script>
        """
    func loadForm() async -> Bool {
        form.loadHTMLString(Self.html, baseURL: URL(string: "https://offline.example.test/otp"))
        for _ in 0..<80 {
            try? await Task.sleep(for: .milliseconds(25))
            if !form.isLoading, (try? await form.evaluateJavaScript("typeof showForm === 'function'")) as? Bool == true { return true }
        }
        return false
    }
}

@MainActor func testWebFields() {
    guard Paste.canType else { print("Requires Accessibility for this optional local fixture"); exit(2) }
    let previous = NSWorkspace.shared.frontmostApplication
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = WebFieldWindow()
    Task { @MainActor in
        @MainActor func end() -> Never {
            window.orderOut(nil)
            Paste.clearOwned()
            window.board.releaseGlobally()
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() { previous?.activate(options: []) }
            print(failures == 0 ? "WEB FIELDS PASS" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
        let loaded = await window.loadForm()
        check("offline form loaded", loaded)
        guard loaded else { end() }
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.form)
        for _ in 0..<50 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(), window.isKeyWindow { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let unrelated = ["search", "email", "password", "chat", "editor", "promo", "coupon", "voucher", "card", "locate card", "address",
                         "name", "other", "ordinary", "article", "two"]
        for scenario in ["single", "label", "unlabelled", "replace", "split", "locate", "locate split",
                         "split paired", "split wrapped", "letters", "letters hyphen", "split letters"] + unrelated {
            guard window.isKeyWindow && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
            else { check("fixture lost focus", false); end() }
            _ = try? await window.form.evaluateJavaScript("showForm('\(scenario)')")
            try? await Task.sleep(for: .milliseconds(70))
            window.board.clearContents()
            window.pastes = 0
            let start = DispatchTime.now().uptimeNanoseconds
            var context = await FrontContext.capture(expectedPID: getpid(), locateField: true, forShortcut: true)
            let matched = DispatchTime.now().uptimeNanoseconds
            await context.focusCodeField()
            let captured = DispatchTime.now().uptimeNanoseconds
            print(scenario, "found", context.field != nil, "focused", context.stillFocused(), "cells", context.cells.count,
                  "hint", context.hint, "blocked", context.prompt.blockedField,
                  String(format: "capture %.2f ms, focus %.2f ms", Double(matched - start)/1e6, Double(captured-matched)/1e6))
            if unrelated.contains(scenario) {
                if scenario == "two" { check("no guessing two fields", context.field == nil) }
                check(scenario + " rejected before lookup", !context.acceptsShortcut && !context.hasCodeField)
                let before = window.board.changeCount
                let result = await Paste.paste("082104", into: context, board: window.board)
                check(scenario + " never pastes or copies", result == .changed && window.pastes == 0 &&
                      window.board.changeCount == before)
                continue
            }
            check(scenario + " accepts a shortcut", context.acceptsShortcut && context.hasCodeField)
            guard context.pid == getpid(), context.stillFocused(), context.prompt.isVerification else {
                check("web field " + scenario, false); continue
            }
            if ["single", "label"].contains(scenario), let field = context.field {
                let document = await background { FrontContext.document(for: field) }
                let matchesOrigin = document.verifiedURL.flatMap(FrontContext.secureHost) == "offline.example.test"
                print("WebKit document", document.complete, "verified", matchesOrigin, "conflict", document.conflictingFrames)
                check("WebKit origin from ancestors", matchesOrigin)
            }
            let letters = scenario.contains("letters")
            check("web prompt " + scenario, context.hint == (letters ? .email : .authenticator) && !context.prompt.blockedField)
            if letters {
                check("alphanumeric input format", !context.prompt.numericOnly && context.prompt.length == (scenario == "letters hyphen" ? 7 : 6))
            }
            check("web anchor " + scenario, context.anchor.map { window.frame.contains($0) } == true)
            let split = scenario.contains("split")
            check("web cells " + scenario, context.cells.count == (split ? 6 : 0))
            guard context.cells.count == (split ? 6 : 0), !context.prompt.blockedField else { continue }
            let result = await Paste.paste(letters ? "Qe2-9Zm" : "082104", into: context, board: window.board)
            let finished = DispatchTime.now().uptimeNanoseconds
            try? await Task.sleep(for: .milliseconds(12))
            let filled = (try? await window.form.evaluateJavaScript("correct()")) as? Bool == true
            print(scenario, result, "accepted", filled, "paste commands", window.pastes,
                  String(format: "receipt %.2f ms", Double(finished - start)/1e6))
            check("web filled " + scenario, result == .pasted && filled)
            check("number of web pastes", window.pastes == (split ? 0 : 1))
        }
        end()
    }
    app.run()
}
