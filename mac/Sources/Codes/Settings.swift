import AppKit
import SwiftUI
import ServiceManagement
import AVFoundation

@MainActor final class SettingsModel: ObservableObject {
    enum Editor { case email, advanced, authenticator, scan, methods, accounts }
    var showsAdvanced: Bool { editor == .advanced }
    @Published var editor: Editor?
    @Published var label = ""
    @Published var secret = ""
    @Published var error: String?
    @Published var busy = false
    @Published private(set) var accessGranted: Bool
    @Published private(set) var automaticPaste = Paste.automaticEnabled()
    var canPaste: Bool { accessGranted && automaticPaste }
    @Published private(set) var requestedPaste = false
    @Published private(set) var checkedPaste = false

    init(accessGranted: Bool = Paste.accessGranted) {
        self.accessGranted = accessGranted
    }

    func refreshPaste() {
        let trusted = Paste.accessGranted
        guard accessGranted != trusted else { return }
        accessGranted = trusted
        requestedPaste = false
        checkedPaste = false
        Log.write("accessibility \(trusted ? "granted" : "unavailable")")
    }

    func setAutomaticPaste(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "automaticPaste")
        automaticPaste = enabled
        if enabled { requestPaste() }
        else {
            requestedPaste = false
            checkedPaste = false
            Grabber.shared.cancel()
        }
    }

    func requestPaste() {
        refreshPaste()
        guard automaticPaste && !canPaste else { return }
        if requestedPaste {
            checkedPaste = true
            Paste.openAccessibilitySettings()
            return
        }
        requestedPaste = true
        Paste.requestAccess()
        refreshPaste()
    }
    @Published private(set) var hotkey = Hotkey.shared.current.label
    @Published private(set) var conflict: String?
    func chooseShortcut(_ choice: Hotkey.Choice) {
        conflict = Hotkey.shared.register(choice) ? nil : choice.label
        registered = Hotkey.shared.registered
        hotkey = Hotkey.shared.current.label
    }
    @Published var registered = Hotkey.shared.registered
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

    @discardableResult
    func tryPicker() -> Bool {
        guard let view = practiceAnchor, let window = view.window, window.isVisible else { return false }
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
        return true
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
                if self.registered != Hotkey.shared.registered {
                    self.registered = Hotkey.shared.registered
                    self.hotkey = Hotkey.shared.current.label
                }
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
        error = nil
        if let batch = payloads.lazy.compactMap({ GoogleExport.parse($0) }).first {
            take(batch)
        } else if let link = LocalAccount.setupLink(in: payloads), let account = LocalAccount(label: "", input: link) {
            // One site's setup code: show its name before saving.
            edit(.authenticator)
            secret = link; label = account.name
        } else if editor == .scan {
            scanNote = "Use a setup QR or a Google Authenticator export. On your phone, choose Transfer accounts, then Export accounts."
        } else {
            if editor != .authenticator && editor != .methods { edit(.authenticator) }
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
            parts.append(count(export.unsupported, "Skipped 1 unsupported account.", "Skipped # unsupported accounts."))
        }
        return parts.isEmpty ? "That export has no accounts." : parts.joined(separator: " ")
    }

    var importedUsableAccounts: Bool { export.added + export.known > 0 }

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
            if let message = LocalAccounts.shared.add(account) { error = message }
            else {
                edit(.scan)
                export = Export(added: 1)
                finished = true
            }
        }
    }

    func openQR() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        readQR(CIImage(contentsOf: url))
    }

    func pasteQR(from board: NSPasteboard = .general) {
        guard !busy else { return }
        if let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           GoogleExport.isExport(text) || text.lowercased().hasPrefix("otpauth://") {
            accept([text])
            return
        }
        guard let data = NSImage(pasteboard: board)?.tiffRepresentation else {
            error = "Copy a setup QR image or an authenticator link first."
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

// Menu bar apps have no standard Edit menu. Let AppKit's field editor
// handle the usual shortcuts, including secure-entry restrictions.
@MainActor final class EditingWindow: NSWindow {
    var pasteImport: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.type == .keyDown, flags == .command || flags == [.command, .shift] {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if flags == .command && key == "w" { performClose(nil); return true }
            if let field = firstResponder as? NSTextView, field.isEditable {
                if key == "z", let manager = field.undoManager {
                    if flags.contains(.shift) { manager.redo() } else { manager.undo() }
                    return true
                }
                if flags == .command {
                    switch key {
                    case "v": field.paste(nil); return true
                    case "a": field.selectAll(nil); return true
                    default: break
                    }
                }
            }
            if flags == .command && key == "v", pasteImport?() == true { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private let model = SettingsModel()

    func tryShortcut() -> Bool {
        guard model.editor == nil else { return false }
        return model.tryPicker()
    }

    func stopPractice() {
        model.stopPractice()
    }

    func dismissImport() {
        guard window != nil else { return }
        if model.editor == .scan || model.editor == .authenticator {
            model.edit(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        model.stopPractice()
        Grabber.shared.cancel()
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
            w.pasteImport = { [weak model] in
                guard let model, model.editor == .methods || (model.editor == .scan && !model.finished) else { return false }
                model.pasteQR()
                return true
            }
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
