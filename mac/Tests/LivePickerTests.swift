import AppKit
import SwiftUI

/// An expired offer may remain onscreen until the next run-loop turn.
/// Return must not accept it or silently switch to a different account.
@MainActor func testExpiredSelection() {
    let old = PickerAccount(accountID: UUID(), name: "Old message", code: "482913",
                            expires: .distantPast, period: 30, matched: true, kind: .message)
    let other = PickerAccount(accountID: UUID(), name: "Other message", code: "108216",
                              expires: .distantFuture, period: 30, matched: true, kind: .message)
    let list = AccountList([other, old], destination: "example.org")
    var accepted = [UUID]()
    list.choose = { if let row = $0 { accepted.append(row.id) } }
    list.move(1)
    list.accept()
    check("stale Return ignored before refresh", list.current == old && accepted.isEmpty)
    list.update(Choices(rows: [other], automatic: other))
    list.accept()
    check("no substitution after expiry", list.current == nil && accepted.isEmpty)
    list.move(1)
    list.accept()
    check("explicit choice after expiry", accepted == [other.id])
}

@MainActor func livePickerChecks(_ app: NSApplication, sample: [PickerAccount]) async {
    let area = NSScreen.main!.visibleFrame
    let field = CGRect(x: area.midX - 100, y: area.midY, width: 200, height: 36)
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    var options = Choices(waiting: "Waiting for email", title: "Waiting for email")
    for mode in ["arrival", "navigated", "expired"] {
        let start = DispatchTime.now().uptimeNanoseconds
        let now = Date()
        let deadline = now.addingTimeInterval(0.35)
        let short = PickerAccount(accountID: UUID(), name: "One-time code", code: "824161", expires: deadline,
                                  period: 0.35, matched: true, kind: .message)
        options = mode == "expired" ? Choices(rows: [short]) : Choices(waiting: "Waiting for email", title:"Waiting for email")
        let pending = Task { @MainActor in
            await AccountPicker.shared.pick(options.rows, destination: "github.com", anchor: field, title: options.title,
                                             waiting: options.waiting != nil, canScan: true, updates: { options })
        }
        var shown: AccountPanel?
        for _ in 0..<80 {
            if let panel = app.windows.compactMap({$0 as? AccountPanel}).first(where: { $0.isVisible }),
                panel.isKeyWindow, panel.firstResponder is NSTextView {
                shown = panel
                break
            }
            try? await Task.sleep(nanoseconds: 3_000_000)
        }
        guard let panel = shown, let list = panel.list else { print("FAIL ready picker"); exit(1) }
        print("Picker ready", mode, String(format:"%.2f ms", Double(DispatchTime.now().uptimeNanoseconds-start)/1e6))
        check("picker adjacent to field", abs(field.minY - panel.frame.maxY) <= 9 || abs(field.maxY - panel.frame.minY) <= 9)
        check("still on page", NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        if mode == "arrival" {
            check("no input yet", !list.interacted && list.waiting && list.query.isEmpty)
            options = Choices(rows: sample, automatic: sample[0])
            AccountPicker.shared.refresh()
            check("arrival during manual selection requires confirmation", panel.isVisible && list.current == sample[0])
            list.accept()
        } else if mode == "navigated" {
            list.query = "blue"
            options = Choices(rows: sample, automatic: sample[0])
            AccountPicker.shared.refresh()
            check("typing prevents automatic choice", panel.isVisible && list.current == sample[1])
            list.query = ""
            list.move(1)
            options = Choices(rows: [sample[2],sample[1],sample[0]], automatic: sample[2])
            AccountPicker.shared.refresh()
            check("new ordering preserves selection", list.current == sample[1])
            check("resized popup stays clear of field", !panel.frame.intersects(field))
            list.accept()
        } else {
            list.move(1)
            check("selected before expiry", list.current == short)
            options = Choices(rows:[sample[0]])
            // Wait for the picker's scheduled refresh. A fixed sleep can resume
            // first when macOS coalesces the two timers on a busy machine.
            let limit = ContinuousClock.now.advanced(by: .seconds(1))
            while panel.isVisible && list.rows.first?.id == short.id && ContinuousClock.now < limit {
                try? await Task.sleep(for: .milliseconds(10))
            }
            check("picker stays open until expiry", panel.isVisible && panel.isKeyWindow)
            print("Expiry refresh", String(format: "%.2f ms", Date().timeIntervalSince(now) * 1000),
                  "original app", NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
            check("expiry removes row", list.rows == [sample[0]] && Date() >= deadline)
            check("expiry clears selection", list.current == nil)
            options = Choices(rows:sample)
            AccountPicker.shared.refresh()
            list.accept()
            check("no implicit replacement", panel.isVisible)
            list.move(1)
            list.accept()
        }
        if panel.isVisible { AccountPicker.shared.finish(nil) }
        let picked = await pending.value
        check("picker result for " + mode, picked?.id == (mode == "navigated" ? sample[1].id : sample[0].id))
    }
    // The Settings demo has its own data and must ignore real source refreshes.
    let model = SettingsModel()
    let owner = NSHostingView(rootView: SettingsView(model: model))
    let container = PillPanel(contentRect: NSRect(origin: .zero, size: owner.fittingSize),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    container.contentView = owner
    container.isOpaque = false
    container.alphaValue = 0.01
    container.sharingType = .none
    container.center()
    container.orderFrontRegardless()
    try? await Task.sleep(for: .milliseconds(65))
    check("sample anchor", model.practiceAnchor?.window === container)
    model.tryPicker()
    var demo: AccountPanel?
    for _ in 0..<65 {
        if let found = app.windows.compactMap({$0 as? AccountPanel}).first(where: { $0.isVisible }),
           found.isKeyWindow, found.firstResponder is NSTextView {
            demo = found
            break
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    guard let demo, let list = demo.list else {
        check("picker demo ready", false)
        model.stopPractice()
        container.orderOut(nil)
        return
    }
    check("sample title and rows", list.destination == "Sample form" && list.rows.count == 4)
    AccountPicker.shared.refresh()
    check("samples isolated", list.rows.map(\.name) == SettingsModel.samples().map(\.name))
    let initialHeight = demo.frame.height
    for (number, code) in [("2", UInt16(19)), ("1",UInt16(18))] {
        demo.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: demo.windowNumber, context: nil,
                       characters: number, charactersIgnoringModifiers: number, isARepeat: false, keyCode: code)!)
        check("section " + number, list.rows.count == (number == "2" ? 2 : 4))
    }
    list.query = "vpn"
    check("practice type to filter", list.current?.title == "Office VPN" && demo.frame.height == initialHeight)
    let selected = list.current?.grouped
    list.accept()
    try? await Task.sleep(for: .milliseconds(25))
    check("sample choice delivered", model.sample == selected && selected != nil && !demo.isVisible)
    model.stopPractice()
    check("demo cleared", model.sample == nil)
    container.orderOut(nil)
    check("demo keeps front application", NSWorkspace.shared.frontmostApplication?.processIdentifier == front)

}

@MainActor func renderInlineExamples() {
    for (name, reason, copied) in [
        ("rejected", "The field stayed empty. Enter the code below.", true),
        ("unconfirmed", "Check the field. If it’s empty, use this code.", false)
    ] {
        let view = NSHostingView(rootView: FillFallbackView(code: copied ? "032851" : "00348519",
            reason: reason, unconfirmed: !copied, copied: copied, copy: {}, dismiss: {}, name: "GitHub", search: {}, tip: FieldPointer(x: 44)))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        for (style, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            panel.appearance = NSAppearance(named: look)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            view.layoutSubtreeIfNeeded()
            check("fallback fits " + name, view.fittingSize.width == AccountList.width && (120...200).contains(view.fittingSize.height))
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let file = URL(fileURLWithPath: ".build/inline-\(name)-\(style).png")
            try? bitmap.representation(using: .png, properties: [:])?.write(to:file)
        }
    }
    let message = PickerAccount(accountID: UUID(), name: "GitHub", code: "891204",
       expires: Date().addingTimeInterval(127), period: 180, matched: true, kind: .message, detail: "Email · work@example.org")
    let auth = PickerAccount(accountID: UUID(), name: "GitHub: work@example.org", code: "024791",
       expires: Date().addingTimeInterval(26), period: 30, matched: true)
    let phone = PickerAccount(accountID: UUID(), name: "SMS", code: "", expires: Date().addingTimeInterval(26),
       period: 30, matched: false, kind: .phone, detail: "From your paired Android phone")
    let link = PickerAccount(accountID: UUID(), name: "Sign in", code: "", expires: Date().addingTimeInterval(26),
       period: 0, matched: true, kind: .link, detail: "github.com · Email")
    let sms = PickerAccount(accountID: UUID(), name: "Northwind", code: "821045",
       expires: Date().addingTimeInterval(53), period: 180, matched: true, kind: .message, detail: "Messages")
    let vpn = PickerAccount(accountID: UUID(), name: "Office VPN: work", code: "935841", expires: auth.expires,
       period: 30, matched: true)
    let review = PickerAccount(accountID: UUID(), name: "github.com", code: "", expires: link.expires,
       period: 0, matched: true, kind: .approveLink, detail: "notifications.github.com")
    let custom = PickerAccount(accountID: UUID(), name: "Work: test@example.org", code: "031232", expires: auth.expires,
       period: 30, matched: false, canAssociate: true)
    let accented = PickerAccount(accountID: UUID(), name: "Café: Élodie", code: "593847",
        expires: auth.expires, period: 30, matched: false)
    let search = AccountList([accented], destination: nil)
    search.query = "elodie CAFE"
    check("case and accent insensitive", search.current?.id == accented.id)
    search.query = "593847"
    check("search never indexes a code", search.rows.isEmpty)
    search.update(Choices(rows: [custom]))
    search.query = "WORK test"
    check("search updates with sources", search.current?.id == custom.id)
    let enrollment = AccountList([custom], destination: "login.example.org")
    var stored = false
    enrollment.choose = { stored = $0?.rememberSite == true }
    enrollment.accept()
    check("site association requires opt-in", !stored)
    enrollment.rememberSite = true
    enrollment.accept(custom)
    check("site association opt-in delivered", stored)
    enrollment.update(Choices(rows: [custom, auth]))
    enrollment.move(1)
    check("remember only applies to one selection", !enrollment.rememberSite)
    let other: PickerAccount
    other = PickerAccount(accountID: UUID(), name:"Figma: design@example.com", code:"198834", expires: auth.expires,
                          period:30, matched:false, secondary:true, permitsFill:false)
    for (name, title, rows) in [
        ("picker","Choose a code",[message,sms,vpn,auth]),
        ("filtered","Choose a code",[message,sms,vpn,auth]),
        ("copy","All codes",[auth,vpn]),
        ("accounts","Choose a code",[message,sms,vpn,auth]),
        ("mixed","Choose a code",[message,auth,phone,other]),
        ("link","Review sign-in link",[link]),
        ("waiting","Waiting for email",[other]),
        ("review","Open sign-in link?",[review]),
        ("personal","Choose a code",[custom])
    ] {
        let copying = name == "copy"
        let destination = name == "review" ? "work@example.org" : name == "personal" ? "login.example.org" : "github.com"
        let list = AccountList(rows, destination: copying ? nil : destination,
                               title:title, waiting:name == "waiting", canScan: !copying && name != "review" && name != "personal",
                               copyHint: copying ? "Copy a code" : nil)
        if !copying { list.tip = FieldPointer(x: 44, atTop: name != "personal") }
        let height = list.height + (copying ? 0 : FieldPointer.height)
        if name == "filtered" {
            let before = list.height
            list.query = "vpn"
            check("search keeps viewport", list.height == before && list.rows == [vpn])
        }
        if name == "accounts" {
            list.switchTo(.authenticator)
            check("authenticator tab", list.rows == [vpn,auth])
            list.switchTo(.recent)
            check("recent tab returns to sources", list.rows == [message,sms,vpn,auth])
            list.switchTo(.authenticator)
        }
        let panel = AccountPanel(contentRect: NSRect(x:0,y:0,width:AccountList.width,height:height),
                                 styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let view = NSHostingView(rootView: AccountPickerView(list:list))
        panel.contentView = view
        for (style, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            panel.appearance = NSAppearance(named: look)
            RunLoop.main.run(until: Date().addingTimeInterval(0.13))
            view.layoutSubtreeIfNeeded()
            check("fits " + name, view.fittingSize == NSSize(width:AccountList.width, height:height))
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let file = URL(fileURLWithPath: ".build/inline-\(name)-\(style).png")
            try? bitmap.representation(using: .png, properties: [:])?.write(to:file)
        }
    }
}
