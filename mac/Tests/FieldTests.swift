import AppKit
import Carbon.HIToolbox

/// Deliver the same Carbon notification as a registered Escape key, solely
/// to the test process. No system-wide synthetic key events are generated.
func sendPanelHotKey(_ action: UInt32) -> Bool {
    var event: EventRef?
    guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                      GetCurrentEventTime(), 0, &event) == noErr, let event else { return false }
    defer { ReleaseEvent(event) }
    var id = EventHotKeyID(signature: 0x434F4445, id: action)
    guard SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                            MemoryLayout<EventHotKeyID>.size, &id) == noErr else { return false }
    return SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr
}

/// A temporary native form. The only possible event target is this process,
/// using a private pasteboard. Never inspect fields in another application.
@MainActor private final class FieldWindow: NSWindow, NSTextFieldDelegate {
    let board = NSPasteboard.withUniqueName()
    var fields: [NSTextField] = []
    var advance = true
    var skip = false
    var scenario = ""
    var pasteAttempts = 0
    var typed = 0

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.modifierFlags.contains(.command) && event.keyCode == kVK_ANSI_V {
            pasteAttempts += 1
            if ["retry", "retry letters", "reject", "ignore replacement"].contains(scenario) { return }
            if let editor = firstResponder as? NSTextView, let text = board.string(forType: .string) {
                editor.insertText(scenario == "partial" ? String(text.prefix(2)) : text, replacementRange: editor.selectedRange())
            }
            return
        }
        if event.type == .keyDown, event.characters?.first.map({ $0.isNumber || $0.isLetter }) == true {
            typed += 1
            if scenario == "reject" || (scenario == "last" && typed == 6) { return }
        }
        super.sendEvent(event)
    }

    func form(count: Int) {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 364, height: 118))
        let label = NSTextField(labelWithString: "Enter the 6-digit code from your authenticator app")
        label.frame = CGRect(x: 15, y: 74, width: 335, height: 23)
        view.addSubview(label)
        fields = (0..<count).map { i in
            let field = NSTextField(frame: CGRect(x: 15 + i * 56, y: 24, width: count == 1 ? 330 : 43, height: 36))
            field.placeholderString = count == 1 ? "6-digit verification code" : ""
            field.setAccessibilityLabel("Authenticator code")
            field.delegate = self
            field.font = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .medium)
            field.alignment = .center
            view.addSubview(field)
            return field
        }
        contentView = view
        initialFirstResponder = fields[0]
        makeFirstResponder(fields[0])
    }

    func controlTextDidChange(_ notification: Notification) {
        guard advance, let field = notification.object as? NSTextField, field.stringValue.count == 1,
              let index = fields.firstIndex(of: field), fields.indices.contains(index + 1) else { return }
        makeFirstResponder(fields[index + (skip && index == 0 ? 2 : 1)])
    }
}

@MainActor func testFieldDelivery() {
    guard Paste.canType else { print("Requires Accessibility for this optional local fixture"); exit(2) }
    let previous = NSWorkspace.shared.frontmostApplication
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = FieldWindow(contentRect: CGRect(x: 0, y: 0, width: 364, height: 118),
                             styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Codes • Sample form"
    window.isReleasedWhenClosed = false
    window.sharingType = .none
    window.center()
    window.form(count: 1)
    Task { @MainActor in
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<50 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(), window.isKeyWindow { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        @MainActor func end() -> Never {
            window.orderOut(nil)
            Paste.clearOwned()
            window.board.releaseGlobally()
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() { previous?.activate(options: []) }
            print(failures == 0 ? "FIELDS PASS" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
        if !window.isKeyWindow { check("fixture can take focus", false); end() }
        let single = ["single", "retry letters", "single letters", "retry", "reject", "partial", "occupied", "replace", "ignore replacement", "locate", "expired"]
        for scenario in single + ["split", "split letters","focus change","skip","fixed","middle","last","locate split"] {
            let count = single.contains(scenario) ? 1 : 6
            window.scenario = scenario
            window.pasteAttempts = 0
            window.typed = 0
            window.advance = scenario != "fixed"
            window.skip = scenario == "skip"
            window.form(count: count)
            if scenario == "middle" { window.makeFirstResponder(window.fields[3]) }
            if scenario.hasPrefix("locate") { window.makeFirstResponder(nil) }
            if scenario == "occupied", let editor = window.firstResponder as? NSTextView {
                editor.insertText("12", replacementRange: editor.selectedRange())
            }
            if ["replace", "ignore replacement"].contains(scenario), let editor = window.firstResponder as? NSTextView {
                editor.insertText("290991", replacementRange: editor.selectedRange())
                editor.setSelectedRange(NSRange(location: 0, length: 6))
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
            let start = DispatchTime.now().uptimeNanoseconds
            var ctx = await FrontContext.capture(expectedPID: getpid(), locateField: true)
            if scenario.hasPrefix("locate") {
                check("fixture starts without a caret", !ctx.stillFocused())
                await ctx.focusCodeField()
            }
            let captured = DispatchTime.now().uptimeNanoseconds
            guard ctx.pid == getpid(), ctx.stillFocused() else {
                check("fixture field captured for " + scenario, false)
                end()
            }
            check("nearby prompt", ctx.hint == .authenticator && ctx.prompt.isVerification && ctx.prompt.length == 6)
            check("valid anchor", ctx.anchor != nil && window.frame.contains(ctx.anchor!))
            check("found split cells", ctx.cells.count == (count == 1 ? 0 : count))
            if scenario == "focus change" { window.makeFirstResponder(window.fields[1]) }
            window.board.clearContents()
            let letters = scenario.hasSuffix("letters")
            let token = letters ? "X3b-9tA" : "082104"
            if letters { ctx.prompt.numericOnly = false }
            let expected = ctx.prompt.valueForField(token)!
            let result = await Paste.paste(token, into: ctx, board: window.board,
                                           expires: scenario == "expired" ? .distantPast : .distantFuture)
            for _ in 0..<35 {
                if result != .pasted || window.fields.map(\.stringValue).joined().count == 6 { break }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            let finished = DispatchTime.now().uptimeNanoseconds
            print(scenario, result, "cells", ctx.cells.count,
                  String(format: "capture %.2f ms, receipt %.2f ms", Double(captured-start)/1e6, Double(finished-start)/1e6))
            let values = window.fields.map(\.stringValue)
            if scenario == "focus change" {
                check("field change stops paste", result == .changed && values.joined().isEmpty)
            } else if scenario == "skip" {
                check("out-of-order focus stops typing", result == .interrupted && values.joined() == "0")
            } else if scenario == "last" {
                check("last cell ignored", result == .interrupted && values.joined() == "08210")
            } else if scenario == "reject" {
                check("ignored keys aren't success", result == .rejected && values.joined().isEmpty &&
                      window.pasteAttempts == 1 && window.typed == 1)
                FillFallback.shared.show("082104", reason: "Sample form rejected paste.", unconfirmed: false,
                    expires: Date().addingTimeInterval(0.23), context: ctx, board: window.board)
                check("fallback leaves field focused", FillFallback.shared.visible && ctx.stillFocused() && window.isKeyWindow)
                try? await Task.sleep(for: .milliseconds(270))
                check("expired fallback disappears", !FillFallback.shared.visible)
                FillFallback.shared.show("082104", reason: "Sample form rejected paste.", unconfirmed: false,
                    expires: Date().addingTimeInterval(10), context: ctx, board: window.board)
                check("Escape hides the code", sendPanelHotKey(2) && !FillFallback.shared.visible && ctx.stillFocused())
                window.board.clearContents()
                var copied = false
                FillFallback.shared.show("082104", reason:"Test Copy", unconfirmed: true,
                    expires: Date().addingTimeInterval(10), context: ctx, board: window.board, onCopy: { copied = true })
                try? await Task.sleep(for: .milliseconds(65))
                if let popup = app.windows.first(where: { $0 is NSPanel && $0.isVisible && $0.level == .popUpMenu }) {
                    check("fallback fits beside original field", ctx.anchor.map { !popup.frame.intersects($0) } == true)
                    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        popup.sendEvent(NSEvent.mouseEvent(with: kind, location: .init(x: popup.frame.width - 43, y: 22),
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popup.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
                    }
                }
                try? await Task.sleep(for: .milliseconds(30))
                check("copy from fallback", copied && !FillFallback.shared.visible &&
                      window.board.string(forType: .string) == "082104" && ctx.stillFocused())
                FillFallback.shared.hide()
                var cancelled = 0
                Pill.shared.show("Test wait", .working, seconds: nil, near: ctx.anchor,
                    buttons: [.init(title: "Cancel", dismisses: true) { cancelled += 1 }])
                try? await Task.sleep(for: .milliseconds(50))
                check("Escape cancels an active wait", sendPanelHotKey(2) && cancelled == 1)
                try? await Task.sleep(for: .milliseconds(30))
                check("Escape is released after dismissal", sendPanelHotKey(2) && cancelled == 1)
            } else if scenario == "partial" {
                check("partial paste doesn't repeat", result == .unconfirmed && values.joined() == "08" && window.typed == 0)
            } else if scenario == "occupied" {
                check("existing text preserved", result == .occupied && values.joined() == "12" && window.pasteAttempts == 0)
            } else if scenario == "ignore replacement" {
                check("ignored replacement is never counted as filled", result == .unconfirmed &&
                      values.joined() == "290991" && window.pasteAttempts == 1 && window.typed == 0)
            } else if scenario == "expired" {
                check("expired before delivery", result == .expired && values.joined().isEmpty && window.pasteAttempts == 0)
            } else {
                check("actual field contents", result == .pasted && values.joined() == expected)
                if count > 1 { check("one digit per cell", values.allSatisfy { $0.count == 1 }) }
                if scenario.hasPrefix("retry") { check("only one typed retry", window.typed == 6 && window.pasteAttempts == 1) }
            }
            if count > 1 || scenario == "expired" || scenario == "occupied" {
                check("no unnecessary clipboard change", window.board.string(forType: .string) == nil)
            }
            else {
                check("concealed type", window.board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true &&
                      Paste.owns(expected, board: window.board))
                window.board.clearContents()
                window.board.setString("new value", forType: .string)
                check("lost ownership", !Paste.owns(expected, board: window.board))
                Paste.clearOwned()
                check("ownership change preserved", window.board.string(forType: .string) == "new value")
            }
        }
        window.scenario = "offer"
        window.form(count: 1)
        try? await Task.sleep(for: .milliseconds(30))
        let offerContext = await FrontContext.capture(expectedPID: getpid())
        await liveOfferChecks(ctx: offerContext, board: window.board, getText: { window.fields[0].stringValue },
            write: { text in
                guard let editor = window.firstResponder as? NSTextView else { return }
                editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            })
        check("clipboard expiry scheduled", Paste.copy("090301", board: window.board, expires: Date().addingTimeInterval(0.08)))
        check("privacy flags shipped together", window.board.pasteboardItems?.count == 1 &&
              window.board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true &&
              window.board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
        try? await Task.sleep(for: .milliseconds(130))
        check("clipboard expiry clears owned code", window.board.string(forType: .string) == nil)
        check("expired clipboard write refused", !Paste.copy("090301", board: window.board, expires: .distantPast))
        check("new code copied", Paste.copy("020230", board: window.board, expires: Date().addingTimeInterval(0.08)))
        window.board.clearContents()
        window.board.setString("separate copy", forType: .string)
        try? await Task.sleep(for: .milliseconds(130))
        check("timer preserves new clipboard item", window.board.string(forType: .string) == "separate copy")
        end()
    }
    app.run()
}
