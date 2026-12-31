import AppKit

/// One user-initiated operation. Capture the target once and revalidate it
/// before every side effect, even after waiting for a code or a new TOTP.
@MainActor final class Grabber {
    static let shared = Grabber()
    enum Request { case fill, search, authenticators, scan, copy }
    private let storageState: () -> CredentialCache.State
    private let board: NSPasteboard

    init(board: NSPasteboard = .general, storageState: @escaping @MainActor () -> CredentialCache.State = { Sources.shared.state }) {
        self.board = board
        self.storageState = storageState
    }
    private var task: Task<Void,Never>?
    private var arrivals: AsyncStream<Void>.Continuation?
    private var retryContext: FrontContext?
    private var arrivalCheck: Task<Void, Never>?
    var suggesting: Bool { InlineOffer.shared.visible || arrivalCheck != nil }
    private(set) var checkingField = false
    var busy: Bool { task != nil }
    // Generic Android notifications never cover a shortcut or an inline row.
    var canShowOffer: Bool {
        !busy && !InlineOffer.shared.visible && !FillFallback.shared.visible && !Pill.shared.awaitingRetry
    }

    func clearSuggestion() {
        arrivalCheck?.cancel()
        arrivalCheck = nil
        InlineOffer.shared.hide()
    }
    private var pressed = 0.0
    private var contextTime = 0
    private func elapsed() -> Int { Int((ProcessInfo.processInfo.systemUptime - pressed) * 1000) }

    func cancel() {
        clearSuggestion()
        task?.cancel()
        finishFieldCheck()
        arrivals?.finish()
        arrivals = nil
        Email.shared.setLookupActive(false)
        AccountPicker.shared.finish(nil)
        LocalInbox.shared.stop()
        task = nil
        Pill.shared.hide()
        FillFallback.shared.hide()
    }

    private func finishFieldCheck() {
        checkingField = false
        Hotkey.shared.releaseEscape(self)
    }

    private var authorized: Bool {
        let state = storageState()
        return (state == .ready || state == .missing) && !LocalAccounts.shared.unreadable
    }

    /// Browsing a saved account doesn't require inspecting a window, asking
    /// the browser for access, or touching the focused control.
    static func needsTarget(_ request: Request, insideCodes: Bool, canPaste: Bool) -> Bool {
        switch request {
        case .copy: return false
        case .scan: return true
        case .fill, .search, .authenticators: return !insideCodes && canPaste
        }
    }

    func trigger(_ request: Request = .fill) {
        if busy {
            cancel()
            if request == .fill { return }
        }
        clearSuggestion()
        FillFallback.shared.hide()
        let origin = NSWorkspace.shared.frontmostApplication?.processIdentifier
        pressed = ProcessInfo.processInfo.systemUptime
        Pill.shared.hide()
        guard authorized else { return settings("Unlock Codes to use your saved accounts.") }
        if origin == getpid() {
            SettingsWindow.shared.stopPractice()
            if request == .fill && !Sources.shared.hasSource, SettingsWindow.shared.tryShortcut() { return }
        }
        let inspect = Self.needsTarget(request, insideCodes: origin == getpid(), canPaste: Paste.canType)
        if inspect && request == .fill {
            checkingField = true
            Hotkey.shared.onEscape(self) { self.cancel() }
        }
        task = Task {
            defer {
                if !Task.isCancelled {
                    task = nil
                    Pill.shared.hideIfWorking()
                }
            }
            guard !Task.isCancelled else { return }
            if !inspect {
                var context = FrontContext()
                context.pid = origin ?? 0
                guard inFront(context) else { return changed() }
                return await run(context, request: request == .fill ? .copy : request)
            }
            var context = await FrontContext.capture(expectedPID: origin, locateField: request == .fill || request == .search,
                                                     forShortcut: request == .fill)
            guard !Task.isCancelled else { return }
            finishFieldCheck()
            guard inFront(context) else { return changed() }
            guard authorized else { return settings("Unlock Codes to use your saved accounts.") }
            if request == .fill && !context.acceptsShortcut {
                // Don't redirect focus or poll inboxes for a search box,
                // password field or a window with no verification field.
                return await run(context, request: .copy)
            }
            await context.focusCodeField()
            guard !Task.isCancelled else { return }
            contextTime = elapsed()
            guard inFront(context) else { return changed() }
            if request == .scan { return await enroll(context) }
            if request == .fill && !context.acceptsShortcut { return changed() }
            await run(context, request: request)
        }
    }

    private func fetching(near anchor: CGRect? = nil) {
        Pill.shared.fetching(near: anchor) { self.cancel() }
    }

    private func notFound(_ ctx: FrontContext) {
        guard !Task.isCancelled else { return }
        Pill.shared.notFound(near: ctx.anchor, retry: { self.trigger() }, search: { self.trigger(.search) },
                             ended: { self.endRetry() })
        // A slow delivery can still reach this field during the visible Retry
        // window. The original shortcut no longer authorizes an automatic paste.
        guard ctx.hasCodeField, ctx.anchor != nil, destination(ctx) != nil, canReceive(ctx.hint) else { return }
        retryContext = ctx
        LocalInbox.shared.check(ctx)
    }

    private func endRetry() {
        guard retryContext != nil else { return }
        retryContext = nil
        LocalInbox.shared.stop()
    }

    private func inFront(_ ctx: FrontContext) -> Bool {
        ctx.pid != 0 && ctx.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    private func changed() {
        if !Task.isCancelled { Pill.shared.show("The field changed. Try again in the code field.", .info) }
    }

    private enum CopyReason: String {
        case access = "Allow Codes in Accessibility to fill automatically."
        case disabled = "Automatic paste is off in Codes settings."
        case tab = "Codes couldn’t verify this browser tab."
        case field = "Codes couldn’t find the verification field."
        case blocked = "This looks like a different kind of field."
        case mismatch = "This account doesn’t match the site."
        case length = "This code doesn’t match the field format."
        case paste = "The app didn’t accept the paste command."
        case rejected = "The field stayed empty. Enter the code below."
        case incomplete = "Check the field before entering more characters."
        case unconfirmed = "Check the field. If it’s empty, use this code."
        case occupied = "The field already contains text. Select it to replace it."
        case clipboard = "The clipboard is unavailable. Enter the code below."
        case held = "Release the shortcut keys before filling."

        var short: String {
            switch self {
            case .access: return "Allow Accessibility to fill"
            case .disabled: return "Copy only"
            case .tab: return "Couldn’t verify this tab"
            case .field: return "No code field found"
            case .blocked: return "Not a code field"
            default: return "Copy only"
            }
        }
    }

    private func copyReason(_ ctx: FrontContext) -> CopyReason? {
        if !Paste.automaticEnabled() { return .disabled }
        if !Paste.accessGranted { return .access }
        if ctx.pid == getpid() { return .field }
        if ctx.isBrowser && ctx.pageURL == nil { return .tab }
        if ctx.field == nil { return .field }
        if !ctx.hasCodeField { return .blocked }
        return nil
    }

    private func destination(_ ctx: FrontContext) -> String? {
        guard copyReason(ctx) == nil else { return nil }
        return ctx.host.isEmpty ? ctx.appName : ctx.host
    }

    /// Avoid leaving someone waiting for a source that is switched off.
    private func availability(_ hint: FrontContext.Hint) -> String? {
        let local = LocalInbox.shared
        let phone = ShareLink.shared
        if hint == .email {
            if Email.shared.watching { return nil }
            if local.enabled.contains(.mail) { return local.issues[.mail] }
            if Email.shared.accounts.isEmpty { return "Add an inbox or turn on Apple Mail in Settings." }
            if Email.shared.status.values.contains("Reconnect") { return "Reconnect your inbox in Settings." }
            return "Your inbox is reconnecting."
        }
        if hint == .sms && local.enabled.contains(.messages) && local.issues[.messages] == nil { return nil }
        if hint == .sms || hint == .telegram || hint == .whatsapp {
            if phone.listening && !phone.paused && phone.paired { return nil }
            if hint == .sms, let issue = local.issues[.messages] { return issue }
            if phone.paused && phone.paired { return "Turn on receiving from Android in Settings." }
            if !phone.paired { return "Pair your Android phone in Settings to get codes here." }
            return phone.problem ?? "Waiting for your Android connection."
        }
        if hint == .authenticator && LocalAccounts.shared.accounts.isEmpty {
            return "Scan a setup QR here or import accounts in Settings."
        }
        return nil
    }

    private func choices(_ ctx: FrontContext, request: Request) -> Choices {
        let store = CodeStore.shared
        if request == .fill && !ctx.hasCodeField {
            if ctx.prompt.setup { return Choices(rows: [.scan], title: "Set up an authenticator") }
            guard let purpose = ctx.prompt.link else { return Choices() }
            return Routing.choices(for: ctx, accounts: [], codes: [],
                                   links: store.links.filter { $0.kind == purpose }, phone: [])
        }
        let browse = request == .authenticators
        var choices = Routing.choices(for: ctx, accounts: LocalAccounts.shared.accounts, codes: store.recent,
                                      links: store.links, phone: ShareLink.shared.choices, browse: browse)
        if !browse && (choices.waiting != nil || choices.rows.isEmpty) {
            choices.notice = availability(ctx.hint)
        }
        if request == .search || request == .copy {
            if request == .copy { choices.rows.removeAll { $0.kind == .link } }
            choices.showAllCodes()
            if choices.rows.isEmpty && !Sources.shared.hasSource {
                choices.notice = "Add an authenticator, inbox or phone to get started."
            }
        }
        if ctx.prompt.setup && !browse && request != .copy && (!ctx.isBrowser || ctx.pageURL != nil) {
            choices.rows.insert(.scan, at: 0)
            choices.title = "Set up an authenticator"
            choices.waiting = nil
        }
        return choices
    }

    /// Wake once per batch from a provider, keeping one deadline even when
    /// unrelated codes arrive. Visible pickers update without auto-selection.
    func sourcesChanged() {
        arrivals?.yield()
        AccountPicker.shared.refresh()
        if let offered = InlineOffer.shared.item, let ctx = InlineOffer.shared.context {
            if !authorized || InlineSuggestion(suggestions(ctx)) != offered { InlineOffer.shared.hide() }
            return
        }
        guard let ctx = retryContext, authorized, Pill.shared.awaitingRetry,
              let suggestion = InlineSuggestion(suggestions(ctx)) else { return }
        show(suggestion, in: ctx)
    }

    private func suggestions(_ ctx: FrontContext) -> Choices {
        Routing.suggestions(for: ctx, local: .shared, codes: CodeStore.shared.recent,
                            links: CodeStore.shared.links, phone: ShareLink.shared.choices)
    }

    /// Opt-in, event-driven check for connected mail or site-bound Android
    /// SMS. A new matching arrival is required, never a timer or app switch.
    func checkArrival(_ id: UUID) {
        guard UserDefaults.standard.bool(forKey: "suggestOnArrival"), canShowOffer, authorized,
              Paste.canType, Pill.shared.canSuggest(id),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid() else { return }
        arrivalCheck?.cancel()
        arrivalCheck = Task {
            defer { if !Task.isCancelled { arrivalCheck = nil } }
            guard !Task.isCancelled else { return }
            let ctx = await FrontContext.capture(expectedPID: pid, onArrival: true)
            guard !Task.isCancelled, canShowOffer, authorized, Pill.shared.canSuggest(id),
                  UserDefaults.standard.bool(forKey: "suggestOnArrival"),
                  ctx.hasCodeField, ctx.isBrowser ? ctx.pageURL != nil : ctx.verifiedSite,
                  let suggestion = InlineSuggestion(suggestions(ctx), arrival: id) else { return }
            show(suggestion, in: ctx)
        }
    }

    private func show(_ suggestion: InlineSuggestion, in ctx: FrontContext) {
        let shown = InlineOffer.shared.show(suggestion, in: ctx) { [weak self] in
            guard let self, !self.busy, self.authorized, self.destination(ctx) != nil else { return }
            self.pressed = ProcessInfo.processInfo.systemUptime
            self.contextTime = 0
            self.task = Task {
                defer {
                    if !Task.isCancelled {
                        self.task = nil
                        Pill.shared.hideIfWorking()
                    }
                }
                guard !Task.isCancelled, Paste.emptyForSuggestion(ctx) else { return }
                await self.run(ctx, request: .fill, accepted: suggestion)
            }
        }
        if shown { Pill.shared.hide() }
    }

    private func canReceive(_ hint: FrontContext.Hint) -> Bool {
        let local = LocalInbox.shared.enabled
        let mail = Email.shared.watching || !Email.shared.accounts.isEmpty || local.contains(.mail)
        let phone = ShareLink.shared.paired && !ShareLink.shared.paused
        switch hint {
        case .email: return mail
        case .sms: return phone || local.contains(.messages)
        case .telegram, .whatsapp: return phone
        case .unknown: return mail || phone || local.contains(.messages)
        case .authenticator: return false
        }
    }

    private func find(_ ctx: FrontContext) async -> Choices? {
        func snapshot() -> Choices {
            if !ctx.hasCodeField { return choices(ctx, request: .fill) }
            return suggestions(ctx)
        }
        let initial = snapshot()
        guard initial.waiting != nil, !ctx.prompt.blockedField, canReceive(ctx.hint),
              !(ctx.hint == .unknown && !LocalAccounts.shared.accounts.isEmpty) else { return initial }
        // A cached result or a local account can be shown immediately. Only
        // display progress when we're actually waiting for another source.
        Pill.shared.fetching(near: ctx.anchor, search: LocalAccounts.shared.accounts.isEmpty ? nil : {
            self.trigger(.search)
        }) { self.cancel() }
        let (changes, source) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        arrivals = source
        let refresh = (ctx.hint == .email || ctx.hint == .unknown) && Email.shared.setLookupActive(true)
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(refresh ? 8 : 4)) } catch { return }
            source.finish()
        }
        LocalInbox.shared.check(ctx)
        defer {
            timeout.cancel()
            source.finish()
            if !Task.isCancelled {
                arrivals = nil
                if refresh { Email.shared.setLookupActive(false) }
                LocalInbox.shared.stop()
            }
        }
        for await _ in changes {
            guard !Task.isCancelled else { return nil }
            let next = snapshot()
            if !next.rows.isEmpty || !canReceive(ctx.hint) { break }
        }
        guard !Task.isCancelled, authorized, ctx.stillHere(),
              ctx.field == nil || ctx.stillFocused() else {
            changed()
            return nil
        }
        let result = snapshot()
        if refresh {
            Log.write("mail lookup • \(result.rows.isEmpty ? "no match" : "match") at \(elapsed()) ms")
        }
        return result
    }

    private func run(_ ctx: FrontContext, request: Request, accepted: InlineSuggestion? = nil) async {
        CodeStore.shared.prune()
        let target = request == .copy ? nil : destination(ctx)
        let pick: PickerAccount
        let picked: Bool
        var automatic: PickerAccount?
        var pickerRequest = request
        if let accepted {
            let current = suggestions(ctx)
            guard InlineSuggestion(current) == accepted, accepted.expires > Date() else { return expired() }
            if let id = accepted.direct, current.automatic?.id == id { automatic = current.automatic }
        } else if request == .fill && !ctx.prompt.setup {
            guard let matches = await find(ctx), !Task.isCancelled else { return }
            if matches.rows.isEmpty {
                guard ctx.hasCodeField, !LocalAccounts.shared.accounts.isEmpty ||
                        !choices(ctx, request: .search).rows.isEmpty || !Sources.shared.hasSource else {
                    return notFound(ctx)
                }
                // A failed match only expands the choices. It never gives
                // another account permission to fill automatically.
                pickerRequest = .search
            } else { automatic = matches.automatic }
        }
        if let automatic, target != nil {
            pick = automatic
            picked = false
        } else {
            Pill.shared.hide()
            let options = choices(ctx, request: pickerRequest)
            let mayScan = pickerRequest != .copy && ctx.pid != getpid() && (!ctx.isBrowser || ctx.pageURL != nil)
            let readInbox = pickerRequest != .authenticators && pickerRequest != .copy
            if readInbox { LocalInbox.shared.check(ctx) }
            // While the picker is open for a generic OTP field, keep the same
            // bounded Gmail refresh as a lookup. Don't poll for its whole lifetime.
            var boost: Task<Void, Never>?
            if pickerRequest == .search && ctx.hint == .unknown && ctx.hasCodeField &&
                Email.shared.setLookupActive(true) {
                boost = Task {
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    Email.shared.setLookupActive(false)
                }
            }
            defer {
                boost?.cancel()
                if !Task.isCancelled {
                    if boost != nil { Email.shared.setLookupActive(false) }
                    LocalInbox.shared.stop()
                }
            }
            guard let selected = await AccountPicker.shared.pick(options.rows, destination: target,
                    anchor: ctx.anchor, title: options.title, waiting: options.waiting != nil,
                    canScan: mayScan, notice: options.notice,
                    copyHint: target == nil ? (ctx.pid == getpid() ? "Copy a code" : copyReason(ctx)?.short) : nil,
                    updates: { self.choices(ctx, request: pickerRequest) }) else { return }
            pick = selected
            picked = true
            await Task.yield()
        }
        guard !Task.isCancelled, authorized, inFront(ctx) else { return changed() }
        if picked && ctx.isBrowser && ctx.pageURL != nil && !ctx.samePage() { return changed() }
        switch pick.kind {
        case .scan: await enroll(ctx)
        case .link: await openLink(pick, ctx: ctx)
        case .authenticator:
            guard var account = LocalAccounts.shared.lookup(pick.id) else { return expired() }
            var choice = pick
            if picked && pick.canAssociate && target != nil {
                guard ctx.mayAssociate(account), ctx.stillFocused() else { return changed() }
                if pick.rememberSite {
                    guard let saved = LocalAccounts.shared.associate(account, with: ctx.host) else {
                        return settings("Couldn’t save this site in Keychain.")
                    }
                    account = saved
                }
                choice.permitsFill = true
            }
            guard await waitForRollover(account.remaining(), near: ctx.anchor),
                  LocalAccounts.shared.lookup(pick.id) == account else { return }
            let now = Date()
            await deliver(account.code(at: now), pick: choice, ctx: ctx, picked: picked,
                          expires: now.addingTimeInterval(account.remaining(at: now)))
        case .message:
            guard let entry = Routing.fresh(CodeStore.shared.recent, now: Date()).first(where: { $0.id == pick.id }) else {
                return expired()
            }
            await deliver(entry.code, pick: pick, ctx: ctx, picked: picked)
        case .phone:
            guard target == nil || ctx.stillFocused() else { return changed() }
            fetching(near: ctx.anchor)
            let digits = await ShareLink.shared.take(pick.id)
            guard let digits else { return notFound(ctx) }
            await deliver(digits, pick: pick, ctx: ctx, picked: picked)
        case .setup, .approveLink: break
        }
    }

    private func openLink(_ pick: PickerAccount, ctx: FrontContext) async {
        func current() -> MailAction? {
            guard choices(ctx, request: .search).rows.contains(where: { $0.kind == .link && $0.id == pick.id }) else { return nil }
            return CodeStore.shared.links.first { $0.id == pick.id && !$0.used }
        }
        guard let link = current() else { return expired() }
        let confirmation = PickerAccount(accountID: pick.id, name: link.host, code: "", expires: pick.expires,
            period: 0, matched: true, kind: .approveLink, detail: link.senderHost)
        guard await AccountPicker.shared.pick([confirmation], destination: link.recipient.isEmpty ? link.via : link.recipient,
            anchor: ctx.anchor, title: link.kind == .signIn ? "Open sign-in link?" : link.kind.rawValue + "?") != nil else { return }
        guard !Task.isCancelled, ctx.samePage() else { return changed() }
        guard current() == link else { return expired() }
        let workspace = NSWorkspace.shared
        let browser = ctx.isBrowser ? NSRunningApplication(processIdentifier: ctx.pid)?.bundleURL :
            workspace.urlForApplication(toOpen: link.url)
        guard let browser else { return settings("No browser is available to open this link.") }
        do {
            _ = try await workspace.open([link.url], withApplicationAt: browser, configuration: .init())
            CodeStore.shared.markOpened(link.id)
        } catch { Pill.shared.show("Couldn’t open this link.", .warning) }
    }

    private func enroll(_ ctx: FrontContext) async {
        guard inFront(ctx), !ctx.isBrowser || ctx.pageURL != nil else {
            return settings("In Settings, choose Import → Paste QR or link.")
        }
        Pill.shared.show("Scanning QR", .working, seconds: nil, near: ctx.anchor, buttons: [
            .init(title: "Cancel", dismisses: true) { self.cancel() }
        ])
        do {
            let accounts = try await WindowQR.scan(ctx)
            guard !Task.isCancelled else { return }
            Pill.shared.hide()
            let target = destination(ctx)
            let canFill = (ctx.prompt.fieldMentionsCode || !ctx.cells.isEmpty || ctx.prompt.length != nil) &&
                target != nil && (ctx.hint == .authenticator || ctx.hint == .unknown)
            let rows = accounts.map {
                PickerAccount(accountID: $0.id, name: $0.name, code: "", expires: .distantFuture, period: 0,
                              matched: ctx.score($0.name) > 0, kind: .setup)
            }
            let label = ctx.host.isEmpty ? "Save authenticator in Keychain?" : "Save for " + ctx.host + "?"
            guard let pick = await AccountPicker.shared.pick(rows, destination: canFill ? target : nil,
                anchor: ctx.anchor, title: label), var account = accounts.first(where: { $0.id == pick.id }) else { return }
            guard !Task.isCancelled, ctx.samePage(), authorized else { return changed() }
            if !ctx.host.isEmpty { account.site = ctx.host }
            if let error = LocalAccounts.shared.add(account) { return settings(error) }
            if canFill, await waitForRollover(account.remaining(), near: ctx.anchor),
               LocalAccounts.shared.lookup(account.id) == account {
                let now = Date()
                await deliver(account.code(at: now), pick: pick, ctx: ctx, picked: true,
                              expires: now.addingTimeInterval(account.remaining(at: now)))
            } else if !Task.isCancelled {
                Pill.shared.show("Saved in Authenticator. Use your shortcut in the code field.", .done, near: ctx.anchor)
            }
        } catch {
            guard !Task.isCancelled else { return }
            if case WindowQR.Failure.changed = error { return changed() }
            if case WindowQR.Failure.permission = error {
                Pill.shared.show("Allow Screen Recording to scan this window.", .warning, buttons: [
                    .init(title: "Open Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                ])
                return
            }
            Pill.shared.show("No setup QR found. Make it fully visible.", .warning, near: ctx.anchor, buttons: [
                .init(title: "Retry") { self.trigger(.scan) }
            ])
        }
    }

    func copyAuthenticator(_ id: UUID) {
        cancel()
        task = Task {
            defer { if !Task.isCancelled { task = nil; Pill.shared.hideIfWorking() } }
            guard authorized, !Task.isCancelled, let account = LocalAccounts.shared.lookup(id),
                  await waitForRollover(account.remaining()), LocalAccounts.shared.lookup(id) == account else { return }
            let now = Date()
            guard Paste.copy(account.code(at: now), board: board, expires: now.addingTimeInterval(account.remaining(at: now))) else {
                return Pill.shared.show("Couldn’t copy this code.", .warning)
            }
            Pill.shared.show("Copied. Press ⌘V.", .done)
        }
    }

    private func waitForRollover(_ remaining: Double, near anchor: CGRect? = nil) async -> Bool {
        guard remaining > 0, remaining < 5 else { return !Task.isCancelled }
        Pill.shared.show("Waiting for a fresh code", .working, seconds: nil, near: anchor, buttons: [
            .init(title: "Cancel", dismisses: true) { self.cancel() }
        ])
        do { try await Task.sleep(nanoseconds: UInt64((remaining + 0.05) * 1e9)) } catch { return false }
        return !Task.isCancelled
    }

    private func expired() {
        if !Task.isCancelled { Pill.shared.show("This code or link expired. Try again.", .warning) }
    }

    private func settings(_ message: String) {
        Pill.shared.show(message, .warning, buttons: [.init(title: "Settings") { SettingsWindow.shared.show() }])
    }

    private func deliver(_ code: String, pick: PickerAccount, ctx: FrontContext, picked: Bool, expires: Date? = nil) async {
        guard !Task.isCancelled, ctx.stillHere() else { return changed() }
        let deadline = expires ?? pick.expires
        var reason = copyReason(ctx)
        if ctx.prompt.valueForField(code) == nil { reason = .length }
        if reason == nil && !pick.permitsFill { reason = .mismatch }
        let result = await Paste.paste(code, into: ctx, copyOnly: reason != nil, board: board, expires: deadline)
        guard !Task.isCancelled else { return }
        switch result {
        case .expired: return expired()
        case .changed: return changed()
        case .interrupted: reason = .incomplete
        case .unconfirmed: reason = .unconfirmed
        case .occupied: reason = .occupied
        case .rejected: reason = .rejected
        case .unavailable: reason = .clipboard
        case .held: reason = .held
        case .copied: reason = reason ?? .paste
        case .pasted: break
        }
        let fallback = reason.map { " • \($0)" } ?? ""
        Log.write("fill \(pick.kind)\(picked ? " picked" : "") • screen \(contextTime) ms • \(result) at \(elapsed()) ms" + fallback)
        if pick.kind == .message, result == .pasted || (result == .copied && Paste.owns(code, board: board)) {
            CodeStore.shared.markUsed(code, id: pick.id)
        }
        guard let reason else {
            Pill.shared.show("Code filled", .done, seconds: 1.15, near: ctx.anchor)
            return
        }
        if picked && result == .copied && reason != .paste {
            Pill.shared.show("Copied. Press ⌘V.", .done, seconds: 1.8, near: ctx.anchor)
            return
        }
        guard ctx.stillHere() else { return Pill.shared.hide() }
        guard deadline > Date() else { return expired() }
        Pill.shared.hide()
        FillFallback.shared.show(code, reason: reason.rawValue, unconfirmed: result == .unconfirmed,
                                 expires: deadline, context: ctx, board: board, name: pick.title,
                                 search: { self.trigger(.search) }) {
            if pick.kind == .message { CodeStore.shared.markUsed(code, id: pick.id) }
        }
    }

    func arrived(_ code: FoundCode) {
        sourcesChanged()
        guard task == nil, !InlineOffer.shared.visible, !FillFallback.shared.visible else { return }
        if Date().timeIntervalSince(code.at) < 30 { checkArrival(code.id) }
        guard UserDefaults.standard.bool(forKey: "autoCopy") else { return }
        guard Paste.copy(code.code, watchForUse: code.id, board: board) else { return }
        if !Pill.shared.awaitingRetry && !suggesting {
            let source = code.from.count <= 20 ? "your \(code.from) code" : "your code"
            Pill.shared.show("Copied \(source). Press ⌘V.", .info)
        }
    }
}
