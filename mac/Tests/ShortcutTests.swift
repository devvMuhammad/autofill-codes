import AppKit
import SwiftUI

@MainActor func testShortcutPolicy() {
    let suite = "app.codes.tests." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    check("automatic paste starts on", Paste.automaticEnabled(in: prefs))
    prefs.set(false, forKey: "automaticPaste")
    check("automatic paste respects opt-out", !Paste.automaticEnabled(in: prefs))
    check("new installs can resolve a shortcut conflict",
          Hotkey.candidates(preferred: Hotkey.choices[0], firstLaunch: true) == Array(Hotkey.choices.prefix(4)))
    check("always preserve an existing shortcut",
          Hotkey.candidates(preferred: Hotkey.choices[4], firstLaunch: false) == [Hotkey.choices[4]])
    for trusted in [false, true] {
        check("in-app shortcut skips inspection", !Grabber.needsTarget(.fill, insideCodes: true, canPaste: trusted))
        check("outside app checks a field only if allowed",
              Grabber.needsTarget(.fill, insideCodes: false, canPaste: trusted) == trusted)
        check("open picker never inspects fields", !Grabber.needsTarget(.copy, insideCodes: false, canPaste: trusted))
    }
    let different = LocalAccount(label: "GitHub", input: "JBSWY3DPEHPK3PXP")!
    var field = FrontContext()
    field.host = "other.example.org"
    field.pageURL = "https://other.example.org"
    field.bundleID = "com.apple.Safari"
    field.prompt.inspect("Enter your six-digit verification code")
    var miss = Routing.choices(for: field, accounts: [different], codes: [], links: [], phone: [])
    check("unknown OTP waits with unrelated account", miss.waiting != nil && miss.rows.first?.secondary == true)
    miss.showAllCodes()
    let list = AccountList(miss.rows, destination: field.host, title: miss.title)
    check("unmatched account is visible", list.current?.id == different.id && list.heading == "All codes")
    check("unmatched issuer can only be copied", list.current?.action(fill: true) == "Copy" && miss.automatic == nil)
    field.host = "github.com"
    var exact = Routing.choices(for: field, accounts: [different], codes: [], links: [], phone: [])
    check("verified match fills", exact.automatic?.id == different.id)
    exact.showAllCodes()
    check("explicit browse never auto-accepts", exact.automatic == nil)
}

/// Use only in-memory accounts and an isolated pasteboard. Never inspect a
/// foreground application, send keys to it, or put a real OTP into a fixture.
@MainActor func testImportedShortcut(_ app: NSApplication, inSettings: Bool = false) async {
    let defaults = UserDefaults.standard
    let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    defaults.setVolatileDomain(original.merging(["automaticPaste":inSettings]) { _,new in new },
                               forName: UserDefaults.argumentDomain)
    let previous = NSWorkspace.shared.frontmostApplication
    var window: EditingWindow?
    let board = NSPasteboard.withUniqueName()
    let accounts = LocalAccounts.shared
    let originalStore = accounts.store
    accounts.store = { _ in true }
    let grabber = Grabber(board: board, storageState: { .missing })
    let previousAction = Hotkey.shared.action
    Hotkey.shared.action = {
        guard !inSettings || NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else {
            check("test retained focus", false)
            return
        }
        grabber.trigger()
    }
    defer {
        Hotkey.shared.action = previousAction
        grabber.cancel()
        Paste.clearOwned()
        board.releaseGlobally()
        window?.orderOut(nil)
        if inSettings, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
            previous?.activate(options: [])
        }
        for account in accounts.accounts { accounts.remove(account) }
        accounts.store = originalStore
        defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain)
    }
    guard Paste.automaticEnabled() == inSettings, accounts.accounts.isEmpty else { check("isolated import fixture", false); return }
    let model = SettingsModel(accessGranted: false)
    model.edit(.methods)
    if inSettings {
        let w = EditingWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        w.title = "Codes · Import test"
        w.sharingType = .none
        w.center()
        window = w
        app.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        for _ in 0..<100 {
            if w.isKeyWindow, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard w.isKeyWindow else { check("settings in foreground", false); return }
    }
    board.setString(exportLink([exportEntry("sample-work-secret-00","work@example.org","GitHub"),
                                exportEntry("sample-home-secret-00","home@example.org","Linear")]), forType: .string)
    model.pasteQR(from: board)
    check("import ready", model.finished && model.importedUsableAccounts && accounts.accounts.count == 2)
    board.clearContents()
    let before = board.changeCount
    let start = ContinuousClock.now
    // Send the Carbon hotkey event to this application alone. Never
    // synthesize a shortcut globally or steal another app's registration.
    check("shortcut event handled", sendPanelHotKey(1))
    var shown: AccountPanel?
    for _ in 0..<120 {
        if let panel = app.windows.compactMap({$0 as? AccountPanel}).first(where: { $0.isVisible }),
           panel.isKeyWindow, panel.firstResponder is NSTextView {
            shown = panel
            break
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    guard let shown, let list = shown.list else { check("shortcut opened real picker after import", false); return }
    print("Imported accounts ready", inSettings ? "in Settings" : "with paste off", start.duration(to: .now))
    check("copy picker has both imported accounts", list.destination == nil && list.rows.count == 2 && !list.canScan)
    check("no automatic copy", board.changeCount == before)
    func type(_ key: UInt16, _ characters: String) {
        shown.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: shown.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key)!)
    }
    type(13, "w")
    for _ in 0..<100 {
        if list.rows.count == 1 { break }
        try? await Task.sleep(for: .milliseconds(5))
    }
    check("select saved account", list.rows.count == 1 && list.current?.id == accounts.accounts.first?.id)
    type(36, "\r")
    let limit = ContinuousClock.now.advanced(by: .seconds(6))
    while grabber.busy && .now < limit { try? await Task.sleep(for: .milliseconds(20)) }
    let copied = board.string(forType: .string)
    check("explicit Return copied correct TOTP", copied != nil && copied == accounts.accounts.first?.code())
    check("intentional copy is a success", !shown.isVisible && !FillFallback.shared.visible && !grabber.busy)
}

@MainActor func captureSettings(_ model: SettingsModel, _ name: String, light: Bool = false) {
    let host = NSHostingView(rootView: SettingsView(model: model))
    let size = host.fittingSize
    let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.contentView = host
    panel.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
    RunLoop.main.run(until: Date().addingTimeInterval(0.18))
    host.layoutSubtreeIfNeeded()
    check("settings stable \(name)", host.fittingSize == size && size.width == 538 && size.height <= 636)
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        check("render " + name, false)
        return
    }
    host.cacheDisplay(in: host.bounds, to: rep)
    let file = URL(fileURLWithPath: ".build/layout-" + name + ".png")
    try? rep.representation(using: .png, properties: [:])?.write(to: file)
}
