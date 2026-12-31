import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var suspended = false
    static func openMenu() { (NSApp.delegate as? AppDelegate)?.item.button?.performClick(nil) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let another = NSRunningApplication.runningApplications(withBundleIdentifier: "com.codes.mac")
            .first(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
            another.activate(options: [])
            NSApp.terminate(nil)
            return
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "key.horizontal.fill", accessibilityDescription: "Codes")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        Hotkey.shared.action = { Grabber.shared.trigger() }
        Hotkey.shared.register()
        DispatchQueue.main.async { Pill.shared.prepare() }
        Log.write("launched • paste \(Paste.canType)")
        Email.shared.onCode = { Grabber.shared.arrived($0) }
        Sources.shared.connect()
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(leavePage),
                name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake),
                name: name, object: nil)
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(clearSession),
                name: name, object: nil)
        }
        let requestPaste = CommandLine.arguments.contains("--request-paste")
        let reconnect = CommandLine.arguments.contains("--reconnect")
        if reconnect || requestPaste || !UserDefaults.standard.bool(forKey: "shownV2") || !Hotkey.shared.registered || CommandLine.arguments.contains("--settings") {
            UserDefaults.standard.set(true, forKey: "shownV2")
            SettingsWindow.shared.show(requestPaste: requestPaste, reconnect: reconnect)
        }
    }

    @objc private func leavePage() {
        // A pending shortcut should never hold Escape over a different app or Space.
        if Grabber.shared.checkingField || Grabber.shared.suggesting || Pill.shared.belongsToPage {
            Grabber.shared.cancel()
        }
    }

    @objc private func clearSession() {
        guard !suspended else { return }
        suspended = true
        Grabber.shared.cancel()
        Email.shared.pause()
        ShareLink.shared.stop()
        SettingsWindow.shared.dismissImport()
        Paste.clearOwned()
        CodeStore.shared.clear()
    }

    @objc private func wake() {
        guard suspended else { return }
        suspended = false
        if Sources.shared.state == .blocked { Sources.shared.connect() }
        else {
            Email.shared.startAll()
            ShareLink.shared.load()
        }
        if !Hotkey.shared.registered { Hotkey.shared.register() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindow.shared.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard item != nil else { return }
        Grabber.shared.cancel()
        Email.shared.pause()
        Paste.clearOwned()
        ShareLink.shared.stop()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector? = nil, key: String = "") -> NSMenuItem {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
            entry.isEnabled = action != nil
            return entry
        }
        _ = add("Fill code     " + Hotkey.shared.current.label, #selector(fill))
        _ = add("Search codes…", #selector(search))
        _ = add("Scan setup QR in this window…", #selector(scanQR))
        for offer in ShareLink.shared.available {
            add("Copy " + offer.source.title + " code from Android", #selector(requestCode(_:))).representedObject = offer
        }
        CodeStore.shared.prune()
        let recent = CodeStore.shared.recent.filter { !$0.used }
        let accounts = LocalAccounts.shared.accounts
        if !recent.isEmpty || !accounts.isEmpty {
            menu.addItem(.separator())
            _ = add("Copy a code")
            for code in recent.prefix(5) {
                add("\(code.from)  ·  \(code.via)", #selector(copyCode(_:))).representedObject = code.id
            }
            for account in accounts {
                add("\(account.name)  ·  Authenticator", #selector(copyCode(_:))).representedObject = account.id
            }
        }
        if !accounts.isEmpty {
            _ = add("Choose an authenticator code…", #selector(chooseAccount))
        }
        menu.addItem(.separator())
        if Sources.shared.state == .blocked { _ = add("Keychain locked") }
        if Email.shared.status.values.contains("Reconnect") { _ = add("Email needs attention") }
        _ = add("Settings…", #selector(settings), key: ",")
        _ = add("Quit Codes", #selector(quit), key: "q")
    }

    @objc private func fill() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { Grabber.shared.trigger() }
    }
    @objc private func search() {
        DispatchQueue.main.async { Grabber.shared.trigger(.search) }
    }
    @objc private func scanQR() {
        DispatchQueue.main.async { Grabber.shared.trigger(.scan) }
    }
    @objc private func settings() { SettingsWindow.shared.show() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func requestCode(_ sender: NSMenuItem) {
        guard let offer = sender.representedObject as? ShareLink.PhoneOffer else { return }
        ShareLink.shared.request(offer)
    }

    @objc private func copyCode(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        CodeStore.shared.prune()
        if let message = CodeStore.shared.recent.first(where: { $0.id == id && !$0.used }) {
            guard Paste.copy(message.code) else { return Pill.shared.show("Couldn’t copy this code.", .warning) }
            CodeStore.shared.markUsed(message.code, id: message.id)
        } else {
            Grabber.shared.copyAuthenticator(id)
            return
        }
        Pill.shared.show("Copied. Press ⌘V.", .done)
    }

    @objc private func chooseAccount() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { Grabber.shared.trigger(.authenticators) }
    }
}
