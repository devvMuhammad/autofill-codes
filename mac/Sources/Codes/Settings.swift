import AppKit
import SwiftUI
import ServiceManagement

@MainActor final class SettingsModel: ObservableObject {
    enum Editor { case email, advanced, authenticator }
    var showsAdvanced: Bool { editor == .advanced || editor == .authenticator }
    @Published var editor: Editor?
    @Published var label = ""
    @Published var secret = ""
    @Published var error: String?
    @Published var busy = false
    @Published private(set) var canPaste = Paste.canType
    @Published private(set) var requestedPaste = false
    @Published private(set) var checkedPaste = false

    func refreshPaste() {
        let trusted = Paste.canType
        guard canPaste != trusted else { return }
        canPaste = trusted
        requestedPaste = false
        checkedPaste = false
        Log.write("automatic paste \(trusted ? "enabled" : "disabled")")
        if trusted { Paste.watchPastes() }
    }

    func requestPaste() {
        refreshPaste()
        guard !canPaste else { return }
        if requestedPaste {
            checkedPaste = true
            return
        }
        requestedPaste = true
        Paste.requestAccess()
        refreshPaste()
    }
    @Published var hotkey = Hotkey.shared.current.label {
        didSet {
            guard let choice = Hotkey.choices.first(where: { $0.label == hotkey }) else { return }
            Hotkey.shared.register(choice)
            registered = Hotkey.shared.registered
        }
    }
    @Published var registered = Hotkey.shared.registered
    @Published var demo = false
    @Published var login = SMAppService.mainApp.status == .enabled
    private var timer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshPaste()
                if self.registered != Hotkey.shared.registered { self.registered = Hotkey.shared.registered }
            }
        }
    }

    func edit(_ next: Editor?, value: String = "") {
        guard !busy else { return }
        error = nil; label = value; secret = ""; editor = next
    }

    func pastePassword(from board: NSPasteboard) {
        guard editor == .email, !busy else { return }
        guard let text = board.string(forType: .string), !text.allSatisfy(\.isWhitespace) else {
            error = "Copy the app password first, then click Paste."
            return
        }
        secret = EmailAccount.appPassword(text, for: label)
        error = nil
    }

    func submit() {
        guard !busy, !secret.isEmpty else { return }
        if editor == .email {
            busy = true
            Task {
                let message = await Email.shared.add(address: label, password: secret)
                busy = false
                secret = ""
                if let message { error = message } else { edit(nil) }
            }
        } else {
            guard let account = LocalAccount(label: label, input: secret) else {
                error = "Enter a site and its setup key, or choose a single TOTP QR image."
                return
            }
            if let message = LocalAccounts.shared.add(account) { error = message } else { edit(.advanced) }
        }
    }

    func openQR() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        readQR(CIImage(contentsOf: url))
    }

    func pasteQR() {
        guard let data = NSImage(pasteboard: .general)?.tiffRepresentation else {
            error = "Copy the setup QR image first."
            return
        }
        readQR(CIImage(data: data))
    }

    private func readQR(_ image: CIImage?) {
        guard let image, let uri = LocalAccount.qr(in: image),
              let account = LocalAccount(label: "", input: uri) else {
            error = "Choose an image with one site’s authenticator setup QR code."
            return
        }
        secret = uri; label = account.name; error = nil
    }

    func toggleLogin(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch { self.error = "Check Login Items in System Settings." }
        login = SMAppService.mainApp.status == .enabled
        if SMAppService.mainApp.status == .requiresApproval { error = "Allow Codes in Login Items." }
    }
}

@MainActor struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var sources = Sources.shared
    @ObservedObject var email = Email.shared
    @ObservedObject var local = LocalAccounts.shared
    @FocusState private var secretFocused: Bool
    @AppStorage("autoCopy") private var autoCopy = false

    private var needsUnlock: Bool { sources.state == .blocked || sources.state == .invalid }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "key.horizontal.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 42, height: 42).background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Codes").font(.title2.bold())
                    Text(model.canPaste ? "Press the shortcut in a code field." : "Press the shortcut, then ⌘V to paste.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Shortcut", selection: $model.hotkey) {
                    ForEach(Hotkey.choices.map(\.label), id: \.self) { Text($0) }
                }.labelsHidden().frame(width: 100).accessibilityLabel("Shortcut")

            }
            if !model.registered { warning("Shortcut in use. Choose another above.") }
            if needsUnlock {
                row("lock", "Keychain", sources.state == .blocked ? "Unlock to reconnect your accounts." : "Saved data couldn’t be read. No changes were made.") {
                    Button(sources.state == .blocked ? "Unlock" : "Retry") { sources.connect(interactive: true) }
                }
            } else {
                VStack(spacing: 12) {
                    row("envelope", "Email", email.accounts.isEmpty ? "Get sign-in codes from your inbox." : nil) {
                        Button("Add") { model.edit(.email) }
                    }
                    ForEach(email.accounts) { account in
                        HStack(spacing: 6) {
                            let status = email.status[account.address] ?? "Connecting…"
                            Circle().fill(status == "Watching" ? Color.green : Color.orange).frame(width: 7, height: 7)
                            Text(account.address).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if status == "Reconnect" {
                                Button("Reconnect") { model.edit(.email, value: account.address) }
                            } else { Text(status == "Watching" ? "Connected" : status).foregroundStyle(.secondary) }
                            removeButton(account.address) { email.remove(account.address) }
                        }.padding(.leading, 32)
                    }
                    if model.editor == .email { editor }
                    Divider()
                    AndroidRow(share: .shared)
                    Divider()
                    row("keyboard", "Automatic paste", pasteDetail) {
                        if model.canPaste {
                            Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button(model.requestedPaste ? "Check again" : "Open Settings") { model.requestPaste() }
                        }
                    }
                    if model.requestedPaste && !model.canPaste {
                        HStack {
                            Button("Show installed app") {
                                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                            }
                            Spacer()
                            Button("Accessibility settings") { Paste.openAccessibilitySettings() }
                        }.buttonStyle(.link).padding(.leading, 32)
                    }
                }
                .padding(16).background(.background, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.09)))
                if sources.saveError { warning("Couldn’t update Keychain. Your accounts are unchanged.") }
            }
            if model.showsAdvanced {
                VStack(alignment: .leading, spacing: 10) {
                    if !needsUnlock {
                        row("clock.badge.checkmark", "Authenticator on this Mac", "Optional. Generate codes offline without your phone.") {
                            Button("Add") { model.edit(.authenticator) }.disabled(local.unreadable)
                        }
                        if local.unreadable { warning("Saved accounts couldn’t be loaded.") }
                        if !local.accounts.isEmpty {
                            ScrollView {
                                VStack(spacing: 6) {
                                    ForEach(local.accounts) { account in
                                        HStack {
                                            Text(account.name).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            removeButton(account.name) { local.remove(account) }
                                        }
                                    }
                                }.padding(.leading, 32)
                            }.frame(height: min(105, CGFloat(local.accounts.count) * 24))
                        }
                        if model.editor == .authenticator { editor }
                        Divider()
                    }
                    Toggle("Copy new codes when they arrive", isOn: $autoCopy)
                    Toggle("Open at login", isOn: Binding(get: { model.login }, set: { model.toggleLogin($0) }))
                    if model.editor == .advanced, let error = model.error { warning(error) }
                }
                .padding(.horizontal, 16)
            }
            HStack {
                Button {
                    model.edit(model.showsAdvanced ? nil : .advanced)
                } label: {
                    Label("Advanced", systemImage: model.showsAdvanced ? "chevron.down" : "chevron.right")
                }.buttonStyle(.link).disabled(model.busy)
                Spacer()
                if model.demo { Label("Shortcut works", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                else { Text("Try \(model.hotkey) here").foregroundStyle(.secondary) }
            }
        }
        .padding(22).frame(width: 490).fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func row<Actions: View>(_ symbol: String, _ title: String, _ detail: String?, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 22).font(.system(size: 16)).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 4)
            actions()
        }
    }

    private var pasteDetail: String? {
        if model.canPaste { return nil }
        if model.checkedPaste {
            return "Still off for this copy. If Codes is already on, remove its old entry and add the installed app."
        }
        if model.requestedPaste { return "Turn on Codes in Accessibility. This updates automatically." }
        return "Allow Codes in Accessibility or paste with ⌘V."
    }

    private func removeButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button {
            let alert = NSAlert()
            alert.messageText = "Remove \(name) from Codes?"
            alert.informativeText = "Make sure you can still sign in another way."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Remove")
            if alert.runModal() == .alertSecondButtonReturn { action() }
        } label: { Image(systemName: "minus.circle").foregroundStyle(.secondary) }
        .buttonStyle(.plain).help("Remove from Codes").accessibilityLabel("Remove \(name)")
    }

    private var editor: some View {
        let mail = model.editor == .email
        return VStack(alignment: .leading, spacing: 8) {
            TextField(mail ? "Email address" : "Site or domain, e.g. vercel.com", text: $model.label)
            HStack(spacing: 8) {
                SecureField(mail ? "App password" : "Setup key or otpauth link", text: $model.secret)
                    .focused($secretFocused)
                    .onAppear { if mail && !model.label.isEmpty { secretFocused = true } }
                    .onSubmit { model.submit() }
                if mail {
                    Button("Paste") {
                        model.pastePassword(from: .general)
                        secretFocused = true
                    }.accessibilityLabel("Paste app password")
                }
            }
            if let error = model.error { warning(error) }
            HStack {
                if mail { Link("Create Gmail app password", destination: URL(string: "https://myaccount.google.com/apppasswords")!) }
                else {
                    Button("Paste QR") { model.pasteQR() }.buttonStyle(.link)
                    Button("Choose image…") { model.openQR() }.buttonStyle(.link)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Cancel") { model.edit(mail ? nil : .advanced) }
                Button(mail ? "Connect" : "Save") { model.submit() }.disabled(model.secret.isEmpty).buttonStyle(.borderedProminent)
            }
        }.disabled(model.busy).padding(.leading, 32).textFieldStyle(.roundedBorder)
    }
}

// Menu bar apps have no standard Edit menu to dispatch ⌘V. Let the active
// field editor perform its regular paste, including secure-entry restrictions.
@MainActor final class EditingWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v",
           let field = firstResponder as? NSTextView, field.isEditable {
            field.paste(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private let model = SettingsModel()

    func tryShortcut() {
        model.demo = true
        Pill.shared.show("Shortcut works", .done)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.model.demo = false }
    }

    func windowWillClose(_ notification: Notification) {
        ShareLink.shared.cancelSetup()
        model.edit(nil)
        model.secret = ""
    }

    func windowDidBecomeKey(_ notification: Notification) { model.refreshPaste() }

    func show(requestPaste: Bool = false, reconnect: Bool = false) {
        if reconnect, let account = Email.shared.accounts.first(where: { Email.shared.status[$0.address] == "Reconnect" }) {
            model.edit(.email, value: account.address)
        }
        model.refreshPaste()
        if window == nil {
            let view = NSHostingController(rootView: SettingsView(model: model))
            view.sizingOptions = [.preferredContentSize, .minSize, .maxSize]
            let w = EditingWindow(contentViewController: view)
            w.styleMask = [.titled, .closable]
            w.title = "Codes"
            w.titleVisibility = .hidden
            w.delegate = self
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if requestPaste { model.requestPaste() }
    }
}
