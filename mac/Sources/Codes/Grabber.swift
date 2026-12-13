import AppKit

enum Routing {
    static func messages(_ codes: [FoundCode], for ctx: FrontContext, now: Date = Date()) -> [FoundCode] {
        guard ctx.hint != .authenticator else { return [] }
        var seen = Set<String>()
        return codes.filter {
            guard now.timeIntervalSince($0.at) < 180, ctx.score($0.from) > 0 else { return false }
            if ctx.hint == .sms && !$0.isSMS || ctx.hint == .email && $0.isSMS { return false }
            // A resend replaces the older message for this service.
            return seen.insert($0.from.lowercased() + ($0.isSMS ? "/text" : "/mail")).inserted && !$0.used
        }
    }
}

@MainActor final class Grabber {
    static let shared = Grabber()
    private var task: Task<Void,Never>?

    func cancel() {
        task?.cancel()
        AccountPicker.shared.finish(nil)
        task = nil
        Pill.shared.hide()
    }

    func trigger(browse: Bool = false) {
        if task != nil { cancel(); return }
        if !browse && ShareLink.shared.copyIfPending() { return }
        if !browse && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
            SettingsWindow.shared.tryShortcut()
            return
        }
        Pill.shared.show("Looking for your code…", .working, seconds: nil)
        task = Task {
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled else { return }
            defer { if !Task.isCancelled { task = nil } }
            let context = FrontContext.capture()
            if browse {
                await authenticate(context, browse: true)
            } else {
                await run(context)
            }
        }
    }

    private func waiting(_ text: String) {
        Pill.shared.show(text, .working, seconds: nil, buttons: [
            .init(title: "Cancel") { self.cancel() }
        ])
    }

    private func run(_ ctx: FrontContext) async {
        let store = CodeStore.shared
        store.prune()
        let service = ctx.displayName
        guard Sources.shared.state == .ready || Sources.shared.state == .missing else {
            return settings("Unlock Codes to use your saved accounts.")
        }
        if ctx.isBrowser && ctx.host.isEmpty {
            return await authenticate(ctx, browse: true)
        }
        let needsMessage = ctx.hint == .email || ctx.hint == .sms
        if let message = Routing.messages(store.recent, for: ctx).first {
            return await deliver(message.code, name: message.from, ctx: ctx, isMessage: true)
        }
        if needsMessage {
            let what = ctx.hint == .email ? "email" : "text"
            if ctx.hint == .email && !Email.shared.watching {
                return settings("Connect email to get this code.")
            }
            if ctx.hint == .sms {
                return settings(ShareLink.shared.paired ? "Share the selected digits with Codes Share." : "Connect Android to share a text code.")
            }
            waiting("Waiting for your \(service) \(what)…")
            for _ in 0..<60 {
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                if let match = Routing.messages(store.recent, for: ctx).first {
                    return await deliver(match.code, name: match.from, ctx: ctx, isMessage: true)
                }
            }
            Pill.shared.show("No \(service) \(what) yet.", .warning, buttons: [.init(title: "Retry") { self.trigger() }])
            return
        }
        await authenticate(ctx, browse: false)
    }

    private func authenticate(_ ctx: FrontContext, browse: Bool) async {
        let now = Date()
        let rows = LocalAccounts.shared.accounts.map { account in
            PickerAccount(accountID: account.id, name: account.name, code: account.code(at: now),
                          expires: now.addingTimeInterval(account.remaining(at: now)),
                          period: Double(account.period), matched: ctx.score(account.name) > 0)
        }

        guard !rows.isEmpty else { return chooseManually() }
        let matches = rows.filter(\.matched)
        let pick: PickerAccount
        if !browse, matches.count == 1 {
            pick = matches[0]
        } else {
            guard ctx.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
                Pill.shared.show("Window changed. Try again in the code field.", .info)
                return
            }
            Pill.shared.hide()
            let destination = ctx.pid != getpid() && Paste.canType && ctx.field != nil && (!ctx.isBrowser || ctx.pageURL != nil)
                ? (ctx.host.isEmpty ? ctx.appName : ctx.host) : nil
            guard let selected = await AccountPicker.shared.pick(rows, destination: destination) else { return }
            pick = selected
            // Allow AppKit to restore the previous field editor before validating it.
            do { try await Task.sleep(nanoseconds: 80_000_000) } catch { return }
        }
        guard !Task.isCancelled else { return }
        guard let account = LocalAccounts.shared.accounts.first(where: { $0.id == pick.accountID }) else {
            return settings("That account is no longer available.")
        }
        guard await waitForRollover(account.remaining()) else { return }
        guard LocalAccounts.shared.accounts.contains(account) else { return }
        await deliver(account.code(), name: pick.title, ctx: ctx)
    }

    private func waitForRollover(_ remaining: Double) async -> Bool {
        guard remaining > 0, remaining < 5 else { return !Task.isCancelled }
        waiting("Getting a fresh code…")
        do { try await Task.sleep(nanoseconds: UInt64((remaining + 0.15) * 1e9)) } catch { return false }
        return !Task.isCancelled
    }

    private func chooseManually() {
        Pill.shared.show("No automatic match.", .info, buttons: [
            .init(title: "Choose a code") { AppDelegate.openMenu() }
        ])
    }

    private func settings(_ message: String) {
        Pill.shared.show(message, .warning, buttons: [.init(title: "Settings") { SettingsWindow.shared.show() }])
    }

    private func deliver(_ code: String, name: String, ctx: FrontContext, isMessage: Bool = false) async {
        guard !Task.isCancelled else { return }
        let pasted: Bool
        if ctx.pid == getpid() {
            Paste.copy(code)
            pasted = false
        } else {
            pasted = await Paste.paste(code, into: ctx)
        }
        guard !Task.isCancelled else { return }
        if isMessage { CodeStore.shared.markUsed(code) }
        Pill.shared.show(pasted ? "Pasted your \(name) code." : "Copied your \(name) code. Press ⌘V.", .done)
    }

    func arrived(_ code: FoundCode) {
        guard task == nil, UserDefaults.standard.bool(forKey: "autoCopy") else { return }
        Paste.copy(code.code)
        Pill.shared.show("Copied your \(code.from) code. Press ⌘V.", .info)
    }
}
