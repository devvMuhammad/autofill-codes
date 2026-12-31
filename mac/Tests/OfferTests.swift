import AppKit
import SwiftUI

private func sampleMessage(deadline: Date) -> PickerAccount {
    PickerAccount(accountID: UUID(), name: "Northwind Bank", code: "082104", expires: deadline,
                  period: 180, matched: true, kind: .message, detail: "Messages", mayAutoFill: true)
}

func testSuggestions() {
    let now = Date(), expiry = now.addingTimeInterval(30)
    let mail = sampleMessage(deadline: expiry)
    let exact = Choices(rows: [mail], automatic: mail)
    check("only suggest a new arrival", InlineSuggestion(exact, arrival: UUID()) == nil)
    check("single verified message", InlineSuggestion(exact, arrival: mail.id)?.code == mail.code)
    let second = sampleMessage(deadline: expiry)
    let choices = Choices(rows: [mail,second])
    check("no proactive ambiguous offer", InlineSuggestion(choices, arrival: second.id) == nil)
    check("ambiguous late code needs choice", InlineSuggestion(choices)?.direct == nil &&
          InlineSuggestion(choices)?.code == "" && InlineSuggestion(choices)?.ids.count == 2)
    let phone = PhoneChoice(id: UUID(), source: .sms, deadline: expiry, site: .init(host: "github.com", length: 6))
    var ctx = FrontContext()
    ctx.bundleID = "com.apple.Safari"
    ctx.pageURL = "https://github.com/login"
    ctx.host = "github.com"
    ctx.prompt.inspect("Enter the six-digit verification code sent by SMS")
    func offer(_ phone: PhoneChoice) -> InlineSuggestion? {
        let options = Routing.choices(for: ctx, accounts: [], codes: [], links: [], phone: [phone], now: now,
                                      includeAlternatives: false)
        return InlineSuggestion(options, arrival: phone.id)
    }
    check("paired SMS pending and no digits", offer(phone)?.direct == phone.id && offer(phone)?.code == "")
    var free = phone
    free.site = nil
    check("no automatic unbound phone suggestion", offer(free) == nil)
    ctx.host = "other.com"
    ctx.pageURL = "https://other.com/login"
    check("no suggestion on another host", offer(phone) == nil)
}

@MainActor func renderOfferExamples() {
    let message = sampleMessage(deadline: Date().addingTimeInterval(25))
    for (name, choices) in [
        ("tab", Choices(rows: [message], automatic: message)),
        ("choose", Choices(rows: [message, sampleMessage(deadline: message.expires)]))
    ] {
        let view = NSHostingView(rootView: InlineOfferView(suggestion: InlineSuggestion(choices)!,
            tabEnabled: true, escapeEnabled: true, accept: {}, dismiss: {}))
        let panel = PillPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = view
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        view.layoutSubtreeIfNeeded()
        check("one-row offer", view.fittingSize == NSSize(width: 364, height: 52))
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let file = URL(fileURLWithPath: ".build/inline-\(name).png")
            try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
        } else { check("offer rendered", false) }
    }
}

@MainActor func liveOfferChecks(ctx: FrontContext, board: NSPasteboard, getText: () -> String,
                                write: (String) -> Void) async {
    let offer = InlineOffer.shared
    let row = sampleMessage(deadline: Date().addingTimeInterval(15))
    let suggest = InlineSuggestion(Choices(rows: [row], automatic: row))!
    var accepted = 0
    func present() {
        check("original field empty", Paste.emptyForSuggestion(ctx))
        check("offer can be shown", offer.show(suggest, in: ctx) { accepted += 1 })
        check("offer does not move caret", ctx.stillFocused() && getText().isEmpty)
    }
    present()
    check("Escape on offer", sendPanelHotKey(2) && !offer.visible && accepted == 0)
    check("Tab released after Esc", sendPanelHotKey(3) && accepted == 0)
    let short = sampleMessage(deadline: Date().addingTimeInterval(0.12))
    check("offer with deadline", offer.show(InlineSuggestion(Choices(rows: [short], automatic: short))!,
                                             in: ctx) { accepted += 1 })
    try? await Task.sleep(for: .milliseconds(210))
    check("automatic expiry releases Tab", !offer.visible && sendPanelHotKey(3) && accepted == 0)
    check("cannot show an expired offer", !offer.show(InlineSuggestion(Choices(rows: [short], automatic: short))!,
                                                        in: ctx) { accepted += 1 })
    present()
    try? await Task.sleep(for: .milliseconds(80))
    guard let panel = NSApp.windows.first(where: { $0 is PillPanel && $0.isVisible && $0.level == .popUpMenu }),
          let host = panel.contentView as? NSHostingView<InlineOfferView> else {
        check("visible offer", false); offer.hide(); return
    }
    check("Tab installed", host.rootView.tabEnabled)
    check("offer next to field", ctx.anchor?.intersects(panel.frame) == false && !panel.isKeyWindow)
    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        panel.sendEvent(NSEvent.mouseEvent(with: kind, location: CGPoint(x: 60, y: 29), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1)!)
    }
    try? await Task.sleep(for: .milliseconds(35))
    check("offer click", !offer.visible && accepted == 1 && ctx.stillFocused())
    var result: Paste.Result?
    check("present for Tab", offer.show(suggest, in: ctx) {
        accepted += 1
        Task { result = await Paste.paste(row.code, into: ctx, board: board) }
    })
    check("Tab accepts once", sendPanelHotKey(3) && !offer.visible && sendPanelHotKey(3) && accepted == 2)
    for _ in 0..<45 {
        if result != nil { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    check("Tab filled original field", result == .pasted && getText() == row.code)
    check("occupied field is not offered", !offer.show(suggest, in: ctx) { accepted += 1 })
    write("")
    present()
    write("4")
    check("typing over an offer cancels it", sendPanelHotKey(3) && !offer.visible && accepted == 2 && getText() == "4")
    offer.hide()
}
