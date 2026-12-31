import Foundation

/// A snapshot for the picker. It contains neither setup keys nor sign-in URLs.
struct PhoneChoice: Equatable {
    let id: UUID
    let source: ShareWire.Source
    let deadline: Date
    var manual = false
    var site: ShareWire.SMSSite?
}

struct Choices {
    var rows: [PickerAccount] = []
    var automatic: PickerAccount?
    var waiting: String?
    var title = "Choose a code"
    var notice: String?

    mutating func showAllCodes() {
        automatic = nil
        title = "All codes"
        waiting = nil
        for index in rows.indices { rows[index].secondary = false }
    }
}

enum Routing {
    static func fresh(_ codes: [FoundCode], now: Date) -> [FoundCode] {
        var seen = Set<String>()
        return codes.filter {
            guard (0..<CodeStore.freshness).contains(now.timeIntervalSince($0.at)) else { return false }
            // A resend replaces its predecessor, even if the new one has already been used.
            return seen.insert($0.channel).inserted && !$0.used
        }
    }

    static func messages(_ codes: [FoundCode], for ctx: FrontContext, now: Date = Date()) -> [FoundCode] {
        fresh(codes, now: now).filter {
            accepts(ctx.hint, message: $0) && (ctx.score($0.from) > 0 || ctx.related($0.senderHost))
        }
    }

    static func accepts(_ hint: FrontContext.Hint, message: FoundCode) -> Bool {
        switch hint {
        case .email: return !message.isSMS
        case .sms: return message.isSMS
        case .unknown: return true
        default: return false
        }
    }

    /// Keep the shortcut and every arrival during a fetch on the indexed path.
    /// Only a deliberate search or a choice needs the rest of the accounts.
    @MainActor static func suggestions(for ctx: FrontContext, local: LocalAccounts,
                                       codes: [FoundCode], links: [MailAction], phone: [PhoneChoice],
                                       now: Date = Date()) -> Choices {
        let accounts = ctx.hint == .unknown || ctx.hint == .authenticator ? local.candidates(for: ctx) : []
        return choices(for: ctx, accounts: accounts, codes: codes, links: links, phone: phone, now: now,
                       includeAlternatives: false)
    }

    static func choices(for ctx: FrontContext, accounts: [LocalAccount], codes: [FoundCode],
                        links: [MailAction], phone: [PhoneChoice], now: Date = Date(),
                        browse: Bool = false, includeAlternatives: Bool = true) -> Choices {
        var result = Choices()
        var primary = [PickerAccount]()
        var alternatives = [PickerAccount]()
        var exact = [PickerAccount]()
        let hint = ctx.hint
        let address = ctx.prompt.email
        let expected = ctx.prompt.length
        let knownSite = ctx.verifiedSite
        let nativeChoice = ctx.host.isEmpty && !ctx.isBrowser && !knownSite
        func append(_ row: PickerAccount, eligible: Bool, automatic: Bool = false, identity: String? = nil) {
            var item = row
            item.mayAutoFill = automatic && eligible
            if eligible {
                primary.append(item)
                if let address, identity?.lowercased() == address { exact.append(item) }
            } else if includeAlternatives { alternatives.append(item) }
        }

        if !browse {
            for message in fresh(codes, now: now) {
                let originMatches = ctx.related(message.senderHost)
                let matched = originMatches || ((!message.isSMS || message.senderHost.isEmpty) && ctx.score(message.from) > 0)
                let fits = ctx.prompt.valueForField(message.code) != nil
                let allowed = accepts(hint, message: message) && fits
                let detail = [message.via, message.recipient].filter { !$0.isEmpty }.joined(separator: " · ")
                let identity = message.recipient.isEmpty ? nil : message.recipient
                let approved = originMatches && (!message.isSMS || (hint == .sms && message.senderHost == ctx.host))
                    && (address == nil || identity?.lowercased() == address)
                let needsReview = message.isSMS && message.senderHost.isEmpty && hint == .sms && !matched
                let allowChoice = fits && (matched || nativeChoice || needsReview) &&
                    (!message.isSMS || message.senderHost.isEmpty || message.senderHost == ctx.host)
                append(PickerAccount(accountID: message.id, name: message.from, code: message.code,
                    expires: message.at.addingTimeInterval(CodeStore.freshness), period: CodeStore.freshness,
                    matched: matched, kind: .message, detail: detail, permitsFill: allowChoice),
                    eligible: allowed && (matched || needsReview), automatic: approved, identity: identity)
            }
            for offer in phone where offer.deadline > now {
                let sourceMatches = hint == offer.source.hint || hint == .unknown
                // Site metadata is optional and available only for SMS. Other
                // offers have no origin and always need the user's selection.
                if let site = offer.site {
                    guard !offer.manual, offer.source == .sms, ctx.isBrowser, site.host == ctx.host,
                          ctx.pageURL.flatMap(FrontContext.secureHost) == site.host,
                          expected == nil || expected == site.length else { continue }
                }
                let detail = offer.site.map { "Android · " + $0.host } ??
                    (offer.manual ? "Selected on Android" : "From your paired Android phone")
                append(PickerAccount(accountID: offer.id, name: offer.manual ? "Shared code" : offer.source.title,
                    code: "", expires: offer.deadline, period: 30, matched: offer.site != nil,
                    kind: .phone, detail: detail),
                    eligible: sourceMatches || offer.manual, automatic: offer.site != nil && ctx.prompt.isVerification)
            }
            var seen = Set<String>()
            for link in links where (0..<CodeStore.freshness).contains(now.timeIntervalSince(link.at)) {
                let group = [link.host, link.senderHost, link.kind.rawValue, link.recipient].joined(separator: "\n")
                guard seen.insert(group).inserted, !link.used, ctx.allowsLink(to: link.host) && ctx.related(link.senderHost) else { continue }
                let match = (hint == .unknown || hint == .email) && (ctx.prompt.link == nil || ctx.prompt.link == link.kind)
                append(PickerAccount(accountID: link.id, name: link.kind.rawValue, code: "",
                    expires: link.at.addingTimeInterval(CodeStore.freshness), period: CodeStore.freshness,
                    matched: true, kind: .link, detail: link.host + " · " + link.via),
                    eligible: match, identity: link.recipient)
            }
        }

        for account in accounts {
            let score = ctx.score(account.name)
            let matched = account.site.map { $0 == ctx.host } ?? (score > 0)
            let fits = expected == nil || account.digits == expected
            let candidate = matched && fits && (browse || hint == .unknown || hint == .authenticator)
            let identity = account.name.split(separator: ":", maxSplits: 1).dropFirst().first?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let explicitHost = score == 4 && account.name.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces).lowercased() == ctx.host
            let approved = (knownSite || explicitHost || (!ctx.host.isEmpty && account.site == ctx.host)) &&
                (address == nil || identity == address)
            // Channel hints rank the suggestions. A deliberate selection can
            // correct an ambiguous label without overriding a different site.
            let permits = fits && (matched || (nativeChoice && account.site == nil))
            append(PickerAccount(accountID: account.id, name: account.name, code: "",
                expires: now.addingTimeInterval(account.remaining(at: now)), period: Double(account.period),
                matched: matched, permitsFill: permits, canAssociate: !approved && fits && ctx.mayAssociate(account)),
                eligible: candidate, automatic: approved, identity: identity)
        }

        if browse {
            result.title = "Authenticator"
            result.rows = primary + alternatives
            return result
        }
        let matches = exact.isEmpty ? primary : exact
        let mixedSources = Set(primary.map(\.kind)).count > 1
        if matches.count == 1, let winner = matches.first, winner.mayAutoFill,
           !mixedSources, !ctx.prompt.blockedField, !ctx.prompt.ambiguous, !ctx.prompt.setup, ctx.prompt.link == nil,
           ctx.prompt.isVerification || hint == .authenticator {
            result.automatic = winner
        }
        if !exact.isEmpty {
            let ids = Set(exact.map(\.accountID))
            primary = exact + primary.filter { !ids.contains($0.accountID) }
        }
        if primary.isEmpty {
            switch hint {
            case .email: result.waiting = "Waiting for email"
            case .sms: result.waiting = "Waiting for a text"
            case .whatsapp: result.waiting = "Waiting for WhatsApp"
            case .telegram: result.waiting = "Waiting for Telegram"
            case .unknown:
                if ctx.prompt.isVerification { result.waiting = "Waiting for a code" }
            case .authenticator: break
            }
        }
        // Keep plausible suggestions on top. Other accounts remain accessible via search.
        let hasSuggestions = !primary.isEmpty
        let waiting = result.waiting != nil
        for index in alternatives.indices {
            alternatives[index].secondary = hasSuggestions || waiting
        }
        result.rows = primary + alternatives
        if let text = result.waiting { result.title = text }
        else if primary.count == 1 && primary[0].kind == .link { result.title = "Review sign-in link" }
        else if !hasSuggestions { result.title = "Find a code" }
        return result
    }
}
