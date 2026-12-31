import AppKit
import SwiftUI
import ServiceManagement
import AVFoundation

@MainActor final class SettingsModel: ObservableObject {
    enum Editor { case email, advanced, authenticator, scan }
    var showsAdvanced: Bool { editor == .advanced }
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
    @Published private(set) var sample: String?
    weak var practiceAnchor: NSView?
    // Separate from the live picker so real arrivals cannot replace a sample.
    private let practicePicker = AccountPicker()
    private var practice: Task<Void, Never>?

    func stopPractice() {
        practice?.cancel()
        practice = nil
        practicePicker.finish(nil)
        sample = nil
    }

    func tryPicker() {
        guard let view = practiceAnchor, let window = view.window, window.isVisible else { return }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        stopPractice()
        practice = Task {
            guard !Task.isCancelled else { return }
            let pick = await practicePicker.pick(Self.samples(), destination: "Sample form", anchor: rect)
            guard !Task.isCancelled, let pick else { return }
            sample = pick.grouped
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            sample = nil
        }
    }

    static func samples(now: Date = Date()) -> [PickerAccount] {
        func row(_ service: String, _ token: String, _ detail: String? = nil, left: Double) -> PickerAccount {
            PickerAccount(accountID: UUID(), name: service, code: token, expires: now.addingTimeInterval(left),
                          period: detail == nil ? 90 : 180, matched: true,
                          kind: detail == nil ? .authenticator : .message, detail: detail)
        }
        return [row("Northwind", "742153", "Email", left: 103),
                row("Harbor", "031924", "Messages", left: 54),
                row("Office VPN: work", "296054", left: 58),
                row("GitHub: personal", "637401", left: 76)]
    }

    @Published var login = SMAppService.mainApp.status == .enabled
    private var timer: Timer?

    func observePermissions(_ visible: Bool) {
        timer?.invalidate()
        timer = nil
        guard visible else { return }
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
        stopPractice()
        imageScan?.cancel()
        imageScan = nil
        if editor == .scan, next != .scan { closeScanner() }
        error = nil; label = value; secret = ""; editor = next
    }

    // MARK: - Import from Google Authenticator

    enum Camera: Equatable { case off, asking, denied, missing, on }
    @Published private(set) var camera = Camera.off
    /// A large export spans several QR codes: how many are in, out of how many.
    @Published private(set) var progress: [Int]?
    @Published private(set) var finished = false
    /// What the last QR code led to, when it wasn't an import.
    @Published private(set) var scanNote: String?
    /// The camera has been looking for a while without reading anything.
    @Published private(set) var slow = false
    private(set) var reader: QRCamera?
    private var imageScan: Task<Void,Never>?
    private var export = Export()
    private var scanTimeout: Task<Void,Never>?
    private var slowTimer: Task<Void,Never>?

    private struct Export {
        var id = 0
        var seen = Set<Int>()
        var added = 0, known = 0, unsupported = 0
    }

    func startScan() {
        guard !busy else { return }
        if editor == .scan, finished { closeScanner() }
        edit(.scan)
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: watch()
        case .notDetermined:
            camera = .asking
            AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                Task { @MainActor in
                    guard let self, self.editor == .scan, self.camera == .asking else { return }
                    if allowed { self.watch() } else { self.camera = .denied }
                }
            }
        default: camera = .denied
        }
    }

    private func watch() {
        reader?.stop()
        let reader = QRCamera()
        self.reader = reader
        camera = .on
        reader.onRead = { [weak self, weak reader] found in
            Task { @MainActor in
                guard let self, self.reader === reader, self.editor == .scan, self.camera == .on else { return }
                self.accept(found)
            }
        }
        reader.start { [weak self, weak reader] working in
            Task { @MainActor in
                guard let self, self.reader === reader, self.editor == .scan, self.camera == .on, !working else { return }
                self.reader?.stop()
                self.reader = nil
                self.camera = .missing
            }
        }
        // Never leave the camera on behind a forgotten window.
        scanTimeout?.cancel()
        scanTimeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 180_000_000_000) } catch { return }
            guard let self, self.editor == .scan, !self.finished else { return }
            self.edit(nil)
        }
        waitForRead()
    }

    private func waitForRead() {
        slow = false
        slowTimer?.cancel()
        slowTimer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
            guard let self, self.camera == .on else { return }
            self.slow = true
        }
    }

    private func closeScanner() {
        scanTimeout?.cancel()
        scanTimeout = nil
        slowTimer?.cancel()
        slowTimer = nil
        slow = false
        reader?.stop()
        reader = nil
        camera = .off
        progress = nil
        finished = false
        scanNote = nil
        export = Export()
    }

    /// What a QR code said, whether the camera, an image or the clipboard read it.
    func accept(_ payloads: [String]) {
        if let batch = payloads.lazy.compactMap({ GoogleExport.parse($0) }).first {
            take(batch)
        } else if let link = LocalAccount.setupLink(in: payloads), let account = LocalAccount(label: "", input: link) {
            // One site's setup code: show its name before saving.
            edit(.authenticator)
            secret = link; label = account.name
        } else if editor == .scan {
            scanNote = "That isn’t a Google Authenticator export. Choose Transfer accounts, then Export accounts."
        } else {
            // Opened from the menu with nothing on screen yet: show the form that carries the message.
            if editor != .authenticator { edit(.authenticator) }
            error = "Choose a site’s setup QR code or a Google Authenticator export."
        }
    }

    private func take(_ batch: GoogleExport.Batch) {
        if editor != .scan { edit(.scan) }
        // A further export after one has finished starts a new count.
        if finished { closeScanner() }
        guard editor == .scan else { return }
        if export.seen.isEmpty || export.id != batch.id { export = Export(id: batch.id) }
        guard !export.seen.contains(batch.index) else { return }
        guard let added = LocalAccounts.shared.add(all: batch.accounts) else {
            scanNote = "Couldn’t save to Keychain. Nothing was added."
            return
        }
        export.seen.insert(batch.index)
        export.added += added
        export.known += batch.accounts.count - added
        export.unsupported += batch.unsupported
        scanNote = nil
        Log.write("import • added \(added) • local \(LocalAccounts.shared.accounts.count)")
        if export.seen.count < batch.size {
            progress = [export.seen.count, batch.size]
            if camera == .on { waitForRead() }
        } else {
            scanTimeout?.cancel()
            slowTimer?.cancel()
            slow = false
            imageScan?.cancel()
            imageScan = nil
            reader?.stop()
            reader = nil
            camera = .off
            progress = nil
            finished = true
        }
    }

    var importSummary: String {
        func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? one : many.replacingOccurrences(of: "#", with: String(n)) }
        var parts = [String]()
        if export.added > 0 { parts.append(count(export.added, "Added 1 account.", "Added # accounts.")) }
        if export.known > 0 {
            parts.append(export.added > 0 ? count(export.known, "1 was already here.", "# were already here.")
                         : count(export.known, "That account is already here.", "Those # accounts are already here."))
        }
        if export.unsupported > 0 {
            parts.append(count(export.unsupported, "1 uses a kind of code Codes can’t generate.", "# use a kind of code Codes can’t generate."))
        }
        return parts.isEmpty ? "That export has no accounts." : parts.joined(separator: " ")
    }

    static func openCameraSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else { return }
        NSWorkspace.shared.open(url)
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
        } else if GoogleExport.isExport(secret) {
            accept([secret])
        } else {
            guard let account = LocalAccount(label: label, input: secret) else {
                error = "Enter a site and its setup key, or choose a setup QR image."
                return
            }
            if let message = LocalAccounts.shared.add(account) { error = message } else { edit(nil) }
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
        imageScan?.cancel()
        guard let image, image.extent.width > 0, image.extent.height > 0,
              image.extent.width * image.extent.height < 80_000_000 else { accept([]); return }
        imageScan = Task { [weak self] in
            let payloads = await background { QRReader.payloads(in: image) }
            guard !Task.isCancelled else { return }
            self?.imageScan = nil
            self?.accept(payloads)
        }
    }

    func installUpdate() {
        guard !busy, let source = AppInstaller.chooseUpdate() else { return }
        busy = true
        error = nil
        let app = Bundle.main.bundleURL
        Task {
            let result = await background { Result { try AppInstaller.install(source, to: app, backups: AppInstaller.backups) } }
            busy = false
            switch result {
            case .success:
                do { try AppInstaller.restart(at: app) }
                catch { self.error = "Update installed. Quit and reopen Codes." }
            case .failure(let issue):
                error = AppInstaller.description(issue)
            }
        }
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

private struct PracticeAnchor: NSViewRepresentable {
    let model: SettingsModel
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        model.practiceAnchor = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var sources = Sources.shared
    @ObservedObject var email = Email.shared
    @ObservedObject var local = LocalAccounts.shared
    @ObservedObject var inbox = LocalInbox.shared
    @FocusState private var secretFocused: Bool
    @AppStorage("autoCopy") private var autoCopy = false
    @AppStorage("suggestOnArrival") private var suggestOnArrival = false

    private var needsUnlock: Bool { sources.state == .blocked || sources.state == .invalid }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "key.horizontal.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 42, height: 42).background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Codes").font(.title2.bold())
                    Text(model.canPaste ? "Press the shortcut in a code field." : "Enable Automatic paste to detect code fields.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Shortcut", selection: $model.hotkey) {
                    ForEach(Hotkey.choices.map(\.label), id: \.self) { Text($0) }
                }.labelsHidden().frame(width: 100).accessibilityLabel("Shortcut")

            }
            if !model.registered { warning("Shortcut in use. Choose another above.") }
            if model.showsAdvanced {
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
                    Toggle("Open at login", isOn: Binding(get: { model.login }, set: { model.toggleLogin($0) }))
                    Divider()
                    HStack {
                        Text("Codes " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.busy { ProgressView().controlSize(.small) }
                        Button("Install update…") { model.installUpdate() }.disabled(model.busy)
                    }
                    if model.editor == .advanced, let error = model.error { warning(error) }
                }
                .padding(16).background(.background, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.09)))
            } else if needsUnlock {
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
                    row("clock.badge.checkmark", "Authenticator", authenticatorDetail) {
                        Button("Import") { model.startScan() }.accessibilityLabel("Import from Google Authenticator")
                        Menu {
                            Button("Paste QR image") { model.edit(.authenticator); model.pasteQR() }
                            Button("Enter a setup key…") { model.edit(.authenticator) }
                            Button("Choose a QR image…") { model.openQR() }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More ways to add")
                    }.disabled(local.unreadable)
                    if local.unreadable {
                        HStack { warning("Saved accounts couldn’t be loaded."); Spacer() }.padding(.leading, 32)
                    }
                    if model.editor == .scan { scanner }
                    else if model.editor == .authenticator { editor }
                    else if !local.accounts.isEmpty { accountList }
                    Divider()
                    AndroidRow(share: .shared)
                    if model.editor == nil {
                        Divider()
                        localInboxes
                    }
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
            HStack {
                Button {
                    model.edit(model.showsAdvanced ? nil : .advanced)
                } label: {
                    Label(model.showsAdvanced ? "Back to sources" : "Advanced", systemImage: model.showsAdvanced ? "chevron.left" : "chevron.right")
                }.buttonStyle(.link).disabled(model.busy)
                Spacer()
                if let sample = model.sample {
                    Label("Sample  " + sample, systemImage: "checkmark.circle.fill")
                        .monospacedDigit().foregroundStyle(.secondary)
                } else if model.demo {
                    Label("Shortcut works", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else { Text("Try \(model.hotkey) here").foregroundStyle(.secondary) }
                if model.editor == nil {
                    Button("Try picker") { model.tryPicker() }
                        .help("Choose a sample code without using your accounts or clipboard")
                        .background(PracticeAnchor(model: model).allowsHitTesting(false))
                }
            }
        }
        .padding(22).frame(width: 490).fixedSize(horizontal: false, vertical: true)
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
            Image(systemName: symbol).frame(width: 22).font(.system(size: 16)).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 4)
            actions()
        }
    }

    private var authenticatorDetail: String {
        let count = local.accounts.count
        if count == 0 { return "Import from your phone or scan a setup QR on screen." }
        return count == 1 ? "1 account on this Mac. Its code fills instantly." : "\(count) accounts on this Mac. Codes fill instantly."
    }

    private var accountList: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(local.accounts) { account in
                    HStack {
                        Text(account.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let site = account.site {
                            Menu {
                                Text(site)
                                Button("Forget site association") { _ = local.associate(account, with: nil) }
                            } label: { Image(systemName: "link") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .accessibilityLabel("Site for " + account.name).help(site)
                        }
                        removeButton(account.name) { local.remove(account) }
                    }
                }
            }.padding(.leading, 32)
        }.frame(height: min(105, CGFloat(local.accounts.count) * 24))
    }

    private var scanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.finished {
                Label(model.importSummary, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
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
                .foregroundStyle(.white).frame(height: 190)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("Camera preview")
                if let status = scanStatus {
                    Text(status).font(.callout).foregroundStyle(model.scanNote == nil ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                if !model.finished { Button("Choose image…") { model.openQR() }.buttonStyle(.link) }
                Spacer()
                if model.finished { Button("Scan another") { model.startScan() } }
                Button(model.finished ? "Done" : "Cancel") { model.edit(nil) }
            }
        }.padding(.leading, 32)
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

    private var pasteDetail: String? {
        if model.canPaste { return nil }
        if model.checkedPaste {
            return "Still off for this copy. If Codes is already on, remove its old entry and add the installed app."
        }
        if model.requestedPaste { return "Turn on Codes in Accessibility. This updates automatically." }
        return "Allow Codes in Accessibility, or use Search codes in the menu bar to copy manually."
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
                Button("Cancel") { model.edit(nil) }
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

    func dismissImport() {
        guard window != nil else { return }
        if model.editor == .scan || model.editor == .authenticator {
            model.edit(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        model.stopPractice()
        model.observePermissions(false)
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
        model.observePermissions(true)
        if window == nil {
            let view = NSHostingController(rootView: SettingsView(model: model))
            view.sizingOptions = [.preferredContentSize, .minSize, .maxSize]
            let w = EditingWindow(contentViewController: view)
            w.styleMask = [.titled, .closable]
            w.title = "Codes"
            w.sharingType = .none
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
