import AppKit
import SwiftUI

private struct PracticeAnchor: NSViewRepresentable {
    let model: SettingsModel
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        model.practiceAnchor = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private extension View {
    func settingsCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.08)))
    }
}

@MainActor struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var sources = Sources.shared
    @ObservedObject var email = Email.shared
    @ObservedObject var local = LocalAccounts.shared
    @ObservedObject var inbox = LocalInbox.shared
    @ObservedObject var share = ShareLink.shared
    @FocusState private var secretFocused: Bool
    @AppStorage("autoCopy") private var autoCopy = false
    @AppStorage("suggestOnArrival") private var suggestOnArrival = false
    @State private var query = ""
    @State private var choosingShortcut = false

    private var needsUnlock: Bool { sources.state == .blocked || sources.state == .invalid }
    private var hasSource: Bool { sources.hasSource }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 22).padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch model.editor {
                    case .advanced: advanced
                    case .methods: importMethods
                    case .accounts: accountList.onDisappear { query = "" }
                    case .email, .authenticator: editor
                    case .scan: scanner
                    case nil: home
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.bottom, 16)
            }
            .id(model.editor)
            if model.editor == nil {
                Divider()
                footer.padding(.horizontal, 22).frame(height: 52)
            }
        }
        .padding(.top, 4)
        .frame(width: 538, height: min(636, max(360, (NSScreen.main?.visibleFrame.height ?? 700) - 65)))
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(CodesBrand.accent)
    }

    private var pageTitle: String {
        switch model.editor {
        case .email: return "Connect an inbox"
        case .advanced: return "Preferences"
        case .accounts: return "Saved accounts"
        case .methods: return "Add an authenticator"
        case .authenticator: return "Save a setup key"
        case .scan: return model.finished ? "Import complete" : "Scan a QR code"
        case nil: return "Codes"
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if model.editor != nil {
                Button {
                    if model.editor == .authenticator || (model.editor == .scan && !model.finished) {
                        model.edit(.methods)
                    } else { model.edit(nil) }
                } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold))
                        .frame(width: 22, height: 24).contentShape(Rectangle())
                }.disabled(model.busy).keyboardShortcut(.cancelAction).accessibilityLabel("Go back")
                Text(pageTitle).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if model.editor == .accounts { Button("Import…") { model.edit(.methods) } }
            } else {
                Image(nsImage: CodesBrand.artwork).resizable().interpolation(.high)
                    .frame(width: 54, height: 54).padding(.leading, -5).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Codes").font(.system(size: 22, weight: .bold))
                    Text("Runs in your menu bar").foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                if !needsUnlock {
                    Button { hasSource ? openPicker() : trySample() } label: {
                        Label(hasSource ? "Open picker" : "Try a sample", systemImage: hasSource ? "magnifyingglass" : "play.fill")
                    }.controlSize(.large)
                }
                Button { model.edit(.advanced) } label: {
                    Image(systemName: "gearshape").font(.system(size: 17)).frame(width: 26, height: 30)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Preferences").help("Preferences")
            }
        }.frame(height: 54)
    }

    private func openPicker() {
        model.stopPractice()
        Grabber.shared.trigger(.copy)
    }

    private func trySample() {
        Grabber.shared.cancel()
        model.tryPicker()
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Toggle("Open at login", isOn: Binding(get: { model.login }, set: { model.toggleLogin($0) }))
            Spacer()
            if let sample = model.sample {
                Label("Sample filled  " + sample, systemImage: "checkmark.circle.fill")
                    .monospacedDigit().foregroundStyle(CodesBrand.accent).fontWeight(.medium)
            } else if hasSource {
                Button("Try a sample") { trySample() }.buttonStyle(.link)
            } else {
                Text("Choose one source to start.").foregroundStyle(.secondary)
            }
        }
        .background(PracticeAnchor(model: model).allowsHitTesting(false))
        .help("Sample codes stay separate from your accounts and clipboard.")
    }

    @ViewBuilder private var home: some View {
        shortcut
        if let message = model.error { warning(message) }
        if needsUnlock {
            row("lock", "Keychain", sources.state == .blocked ? "Unlock to reconnect your accounts." : "Saved data couldn’t be read. No changes were made.") {
                Button(sources.state == .blocked ? "Unlock" : "Retry") { sources.connect(interactive: true) }
            }.settingsCard()
        } else {
            VStack(alignment: .leading, spacing: 9) {
                Text("Code sources").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                VStack(spacing: 12) {
                    row("clock.badge.checkmark", "Authenticator", authenticatorDetail) {
                        if !local.accounts.isEmpty {
                            Button("Manage") { model.edit(.accounts) }
                        }
                        Button("Import") { model.edit(.methods) }
                    }.disabled(local.unreadable)
                    if local.unreadable { warning("Saved accounts couldn’t be loaded.") }
                    Divider()
                    row("envelope", "Email", email.accounts.isEmpty ? "Connect Gmail or another IMAP inbox." : nil) {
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
                    Divider()
                    AndroidRow(share: share)
                    Divider()
                    localInboxes
                }.settingsCard()
            }
            if sources.saveError { warning("Couldn’t update Keychain. Your accounts are unchanged.") }
        }
    }

    private var shortcut: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(!model.registered ? "Choose a shortcut" : model.canPaste ? "Fill a code" : "Pick a code")
                        .font(.system(size: 19, weight: .semibold))
                    Text(shortcutHint).foregroundStyle(Color.white.opacity(0.80)).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { choosingShortcut = true } label: {
                    HStack(spacing: 5) {
                        ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                            Text(key).font(.system(size: key == "Space" ? 13 : 17, weight: .semibold))
                                .foregroundStyle(CodesBrand.mint)
                                .padding(.horizontal, 6).frame(minWidth: 32, minHeight: 34)
                                .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(CodesBrand.mint.opacity(0.32)))
                        }
                        Image(systemName: "chevron.down").font(.caption.weight(.bold)).padding(.leading, 2)
                    }.fixedSize().contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Change shortcut, " + model.hotkey).help("Change shortcut")
                .popover(isPresented: $choosingShortcut, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Choose a shortcut").font(.headline)
                        ForEach(Hotkey.choices, id: \.label) { choice in
                            Button {
                                choosingShortcut = false
                                model.chooseShortcut(choice)
                            } label: {
                                HStack {
                                    Image(systemName: "checkmark").frame(width: 16)
                                        .opacity(choice.label == model.hotkey && model.registered ? 1 : 0)
                                    Text(choice.label).frame(width: 64, alignment: .leading)
                                    Text(choice.spoken).font(.callout).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.frame(width: 292).padding()
                }
            }
            .padding(.horizontal, 17).padding(.vertical, 16)
            .foregroundStyle(Color.white).environment(\.colorScheme, .dark)
            .background(LinearGradient(colors: [Color(red: 0.045, green: 0.12, blue: 0.12),
                Color(red: 0.065, green: 0.245, blue: 0.215)], startPoint: .topLeading, endPoint: .bottomTrailing))
            VStack(alignment: .leading, spacing: 8) {
                row("keyboard", "Automatic paste", pasteDetail) {
                    if model.automaticPaste && !model.accessGranted {
                        Button(model.requestedPaste ? "Accessibility" : "Allow access") { model.requestPaste() }
                            .buttonStyle(.borderedProminent)
                    }
                    Toggle("Automatic paste", isOn: Binding(get: { model.automaticPaste }, set: { model.setAutomaticPaste($0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                if model.requestedPaste && !model.accessGranted {
                    Button("Show Codes in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                        .buttonStyle(.link).padding(.leading, 32)
                }
                if let conflict = model.conflict, model.registered {
                    warning("Another app uses " + conflict + ". Codes kept " + model.hotkey + ".")
                }
            }.padding(.horizontal, 16).padding(.vertical, 13)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.08)))
    }

    private var keys: [String] {
        let label = model.hotkey
        if label.hasSuffix("Space") { return label.dropLast(5).map(String.init) + ["Space"] }
        return label.map(String.init)
    }

    private var shortcutHint: String {
        if !model.registered { return "This one is in use. Choose another to get started." }
        if !hasSource { return "Try " + Hotkey.shared.current.spoken + " here with a sample." }
        return model.canPaste ? "Use the shortcut in a code field, or here to copy." :
            "Press anywhere to choose a code to copy."
    }

    private var pasteDetail: String {
        if !model.automaticPaste { return "Choose a code, then press ⌘V to paste." }
        if model.canPaste { return "One verified match fills right away. Otherwise you choose." }
        if model.checkedPaste { return "If Codes is already on, remove the old entry in Accessibility and add this copy." }
        if model.requestedPaste { return "Turn on Codes in Accessibility. This updates automatically." }
        return "Give Codes Accessibility access to fill. You can copy now."
    }

    private var importMethods: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose how to add your accounts. Setup keys stay in your Mac’s login Keychain.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                method("camera.viewfinder", "Scan with this Mac", "Google Authenticator export or a setup QR on your phone.") { model.startScan() }
                Divider().padding(.leading, 50)
                method("doc.on.clipboard", "Paste QR or link", "Copy a setup image or authenticator link, then press ⌘V.") { model.pasteQR() }
                Divider().padding(.leading, 50)
                method("photo", "Choose a QR image", "Open a saved screenshot or photo.") { model.openQR() }
                Divider().padding(.leading, 50)
                method("key", "Enter a setup key", "Type the key from the site’s two-factor setup page.") { model.edit(.authenticator) }
            }.settingsCard()
            if let error = model.error { warning(error) }
            Label("Setting up a website? Show its QR code, then choose Scan setup QR in this window from the Codes menu.",
                  systemImage: "macwindow").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func method(_ symbol: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(CodesBrand.accent)
                    .frame(width: 38, height: 38)
                    .background(CodesBrand.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.padding(.vertical, 11).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var authenticatorDetail: String {
        switch local.accounts.count {
        case 0: return "Scan a QR code or add a setup key."
        case 1: return "1 saved account · Works offline"
        default: return "\(local.accounts.count) saved accounts · Works offline"
        }
    }

    private var accountList: some View {
        let accounts = local.accounts.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        return VStack(alignment: .leading, spacing: 14) {
            TextField("Search accounts", text: $query).textFieldStyle(.roundedBorder).controlSize(.large)
            if accounts.isEmpty {
                Text(local.accounts.isEmpty ? "No accounts saved yet." : "No matching accounts.").foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(accounts) { account in
                        HStack(spacing: 11) {
                            if let image = BrandIcon.image(for: String(account.name.prefix { $0 != ":" })) {
                                Image(nsImage: image).resizable().scaledToFit().frame(width: 18, height: 18)
                                    .padding(4).background(.white, in: RoundedRectangle(cornerRadius: 6))
                            } else {
                                Image(systemName: "clock.badge.checkmark").frame(width: 26).foregroundStyle(CodesBrand.accent)
                            }
                            Text(account.name).lineLimit(1).truncationMode(.middle).help(account.name)
                            Spacer()
                            if let site = account.site {
                                Menu {
                                    Text(site)
                                    Button("Forget site association") { _ = local.associate(account, with: nil) }
                                } label: { Image(systemName: "link") }
                                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                    .accessibilityLabel("Site for " + account.name).help(site)
                            }
                            Button("Copy") { Grabber.shared.copyAuthenticator(account.id) }
                                .accessibilityLabel("Copy code for " + account.name)
                            removeButton(account.name) { local.remove(account) }
                        }
                    }
                }.settingsCard()
            }
            if sources.saveError { warning("Couldn’t update Keychain. Your accounts are unchanged.") }
        }
    }

    @ViewBuilder private var scanner: some View {
        if model.finished {
            VStack(spacing: 14) {
                Image(systemName: model.importedUsableAccounts ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(model.importedUsableAccounts ? CodesBrand.accent : Color.orange)
                Text(model.importSummary).font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if model.importedUsableAccounts {
                    Text(model.canPaste ? "Search by site or account name. Press Return to copy your selection." :
                        "Your accounts are ready. Open the picker and press Return to copy a code.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Open picker") { openPicker() }.buttonStyle(.borderedProminent).controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
            }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(10).settingsCard()
            if model.importedUsableAccounts { shortcut }
            HStack {
                Button("Add another") { model.edit(.methods) }
                Spacer()
                Button("Done") { model.edit(nil) }
            }
        } else {
            Text("In Google Authenticator on your phone, choose Transfer accounts, then Export accounts. Hold the QR code up to this Mac’s camera.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ZStack {
                Color.black.opacity(0.88)
                switch model.camera {
                case .on: if let reader = model.reader { CameraPreview(layer: reader.preview) }
                case .asking: Text("Allow camera access to scan.")
                case .denied:
                    VStack(spacing: 8) {
                        Text("Camera access is off for Codes.")
                        Button("Open Camera settings") { SettingsModel.openCameraSettings() }
                    }
                case .missing: Text("No camera found. Choose a photo of the QR code instead.")
                case .off:
                    VStack(spacing: 8) {
                        Text("The camera is off.")
                        Button("Use camera") { model.startScan() }
                    }
                }
            }
            .foregroundStyle(.white).frame(height: 260)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityLabel("Camera preview")
            if let status = scanStatus {
                Text(status).font(.callout).foregroundStyle(model.scanNote == nil ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Choose image…") { model.openQR() }
                Button("Paste QR") { model.pasteQR() }
                Spacer()
                Button("Cancel") { model.edit(nil) }
            }
            if let error = model.error { warning(error) }
        }
    }

    private var scanStatus: String? {
        if let note = model.scanNote { return note }
        if let progress = model.progress, progress.count == 2 {
            return "Scanned \(progress[0]) of \(progress[1]). Tap Next on your phone and show the next code."
        }
        guard model.camera == .on else { return nil }
        return model.slow ? "Not reading yet? Turn up the phone’s brightness and move it slowly closer. A code with many accounts is dense, so try exporting two or three at a time."
                          : "Looking for a QR code…"
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("Local inboxes", systemImage: "tray.full").font(.headline)
            Text("Check the last three minutes when you press the shortcut. No background scanning.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(LocalInbox.Source.allCases, id: \.self) { source in
                VStack(alignment: .leading, spacing: 3) {
                    Toggle(source.rawValue + " on shortcut", isOn: sourceSetting(source))
                    HStack {
                        Text(inbox.issues[source] ?? source.detail)
                            .foregroundStyle(inbox.issues[source] == nil ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        if inbox.enabled.contains(source) { permissions(source) }
                    }.font(.callout).padding(.leading, 20)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Toggle("Suggest new codes with Tab", isOn: Binding(
                    get: { suggestOnArrival }, set: { enabled in
                        suggestOnArrival = enabled
                        if !enabled { Grabber.shared.clearSuggestion() }
                    }))
                Text("When IMAP or a site-bound Android SMS arrives, check the focused field for a match. Press Tab or click to fill.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
            }
            Toggle("Copy new IMAP codes when they arrive", isOn: $autoCopy)

            Divider()
            HStack {
                Text("Codes " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""))
                    .foregroundStyle(.secondary)
                if let guide = Bundle.main.url(forResource: "Quick Start", withExtension: "txt") {
                    Button("Quick start") { NSWorkspace.shared.open(guide) }.buttonStyle(.link)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Install update…") { model.installUpdate() }.disabled(model.busy)
            }
            if model.editor == .advanced, let error = model.error { warning(error) }
        }
        .settingsCard()
    }

    /// Make the built-in sources available without entering IMAP credentials
    /// or leaving Settings. Enabling one never reads messages by itself.
    private var localInboxes: some View {
        VStack(alignment: .leading, spacing: 5) {
            row("tray.full", "On this Mac", nil) {
                ForEach(LocalInbox.Source.allCases, id: \.self) { source in
                    Toggle(source.rawValue, isOn: sourceSetting(source))
                        .toggleStyle(.checkbox).fixedSize().help(source.detail)
                }
            }
            Group {
                if inbox.enabled.isEmpty {
                    Text("Check the last three minutes only when you use Codes.")
                } else {
                    ForEach(LocalInbox.Source.allCases.filter { inbox.enabled.contains($0) }, id: \.self) { source in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(inbox.issues[source] ?? (source == .mail
                                ? "Keep Mail open. Allow Automation on first use."
                                : "Messages needs Full Disk Access for Codes."))
                                .foregroundStyle(inbox.issues[source] == nil ? Color.secondary : Color.orange)
                            Spacer(minLength: 0)
                            if source == .mail && NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty {
                                Button("Open Mail") {
                                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") else { return }
                                    let config = NSWorkspace.OpenConfiguration()
                                    config.activates = false
                                    NSWorkspace.shared.openApplication(at: url, configuration: config)
                                }.buttonStyle(.link)
                            } else { permissions(source) }
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 32).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func sourceSetting(_ source: LocalInbox.Source) -> Binding<Bool> {
        Binding(get: { inbox.enabled.contains(source) }, set: { inbox.set(source, enabled: $0) })
    }

    private func permissions(_ source: LocalInbox.Source) -> some View {
        Button("Permissions") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + source.permission) {
                NSWorkspace.shared.open(url)
            }
        }.buttonStyle(.link).accessibilityLabel("Permissions for " + source.rawValue)
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func row<Actions: View>(_ symbol: String, _ title: String, _ detail: String?, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 22).font(.system(size: 16)).foregroundStyle(CodesBrand.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 4)
            actions()
        }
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
        return VStack(alignment: .leading, spacing: 18) {
            row(mail ? "envelope" : "clock.badge.checkmark", mail ? "Email codes" : "Authenticator codes",
                mail ? "Codes checks your IMAP inbox for new sign-in codes and links." :
                "Use the setup key from your site’s two-factor settings. A new code will be available even when you’re offline.") { }
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(mail ? "Email address" : "Account name").font(.headline)
                    TextField(mail ? "you@example.com" : "Service or domain", text: $model.label)
                        .accessibilityLabel(mail ? "Email address" : "Account name")
                        .onSubmit { secretFocused = true }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(mail ? "App password" : "Setup key or authenticator link").font(.headline)
                    HStack(spacing: 8) {
                        SecureField(mail ? "Enter the password from your provider" : "Enter a key or paste an otpauth link", text: $model.secret)
                            .privacySensitive()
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
                    Text(mail ? "Create an app password in your email provider’s security settings." :
                        "A link can supply the account name. Check the service before saving.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.error { warning(error) }
                Divider()
                HStack {
                    if mail {
                        Link("Create Gmail app password", destination: URL(string: "https://myaccount.google.com/apppasswords")!)
                            .font(.callout)
                    } else {
                        Button("Use a QR code") { model.edit(.methods) }.buttonStyle(.link)
                    }
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    Button("Cancel") { model.edit(nil) }
                    Button(mail ? "Connect" : "Save") { model.submit() }
                        .disabled(model.secret.isEmpty || (mail && model.label.isEmpty)).buttonStyle(.borderedProminent)
                }
            }
            .disabled(model.busy).textFieldStyle(.roundedBorder).controlSize(.large).settingsCard()
            Label(mail ? "Your app password stays in Keychain. Codes opens your inbox read-only." :
                "Your setup key stays in Keychain on this Mac. Keep a backup of your recovery codes.",
                systemImage: "lock").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
