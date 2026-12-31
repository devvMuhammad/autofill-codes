import AppKit

@MainActor func testRouting() {
    let now = Date()
    func account(_ name: String, _ key: String, digits: Int = 6, site: String? = nil) -> LocalAccount {
        var a = LocalAccount(name: name, secret: Data(("synthetic-test-" + key).utf8), algorithm: .SHA1, digits: digits, period: 30)
        a.site = site
        return a
    }
    let one = account("GitHub: home@example.org", "A")
    let two = account("GitHub: work@example.org", "B")
    let other = account("Linear: work@example.org", "C")
    let known = account("Internal: work@example.org", "D", site: "auth.example.org")
    let long = account("GitHub: 8-digit", "E", digits: 8)
    let hosted = account("github.com: demo", "F")
    let all = [one,two,other,known,long,hosted,account("Gmail: Gmail","G"), account("OpenAI: demo","H")]
    let local = LocalAccounts()
    local.store = { _ in true }
    check("index loaded", local.add(all: all) == all.count)
    func page(_ text: String, host: String = "github.com", field: Bool = false) -> FrontContext {
        var ctx = FrontContext()
        ctx.host = host
        ctx.prompt.inspect(text, isField: field)
        return ctx
    }
    let mail = FoundCode(code:"003322", from:"GitHub", via:"Email", at: now,
                         recipient:"work@example.org", senderHost:"notifications.github.com")
    let second = FoundCode(code:"882291", from:"GitHub", via:"Apple Mail", at: now,
                           recipient:"home@example.org", senderHost:"notifications.github.com")
    let fake = FoundCode(code:"042157", from:"GitHub", via:"Email", at: now, senderHost:"fake.example")
    let text = FoundCode(code:"402384", from:"GitHub", via:"Messages", at: now)
    let sms = PhoneChoice(id: UUID(), source: .sms, deadline: now.addingTimeInterval(30))
    let whatsapp = PhoneChoice(id: UUID(), source: .whatsapp, deadline: now.addingTimeInterval(30))
    let telegram = PhoneChoice(id: UUID(), source: .telegram, deadline: now.addingTimeInterval(30))
    func select(_ context: FrontContext, accounts: [LocalAccount] = [], codes: [FoundCode] = [],
                links: [MailAction] = [], phone: [PhoneChoice] = []) -> Choices {
        Routing.choices(for: context, accounts: accounts, codes: codes, links: links, phone: phone, now: now)
    }
    let auth = page("Enter your 6-digit authenticator app code")
    // This inert AX handle represents the presence of a field only. The
    // decision never reads another process or needs Accessibility permission.
    let input = AXUIElementCreateApplication(getpid())
    for label in ["Search chats", "Write a message", "Message #general", "Code editor", "Source code",
                  "Enter a promo code", "Title", "Username", "Password", "Reply", "Shipping address"] {
        var target = page(label, field: true)
        target.field = input
        target.prompt.inspect("Enter your authenticator code. Check your email for a magic link")
        check("wrong control overrides the surrounding page: " + label, !target.acceptsShortcut)
    }
    for text in ["Code Pull Requests Issues", "Visual Studio Code", "Email", "WhatsApp", "Authenticator settings",
                 "Scan this QR code to link a device", "Sign in with LinkedIn", "Your source code is ready"] {
        var ordinary = page(text)
        ordinary.bundleID = "com.apple.Safari"
        ordinary.pageURL = "https://github.com/"
        check("no target on ordinary page " + text, !ordinary.acceptsShortcut)
        ordinary.field = input
        check("unlabeled input on ordinary page " + text, !ordinary.acceptsShortcut)
    }
    for label in ["Verification code", "Code", "Code (required)", "Your code", "Enter your six-digit code",
                  "One-time password", "One‑time password", "SMS code",
                  "Authenticator code", "Enter the code from your phone", "OTP", "2FA token", "验证码"] {
        var target = page(label, field: true)
        target.field = input
        check("usable verification input " + label, target.acceptsShortcut)
    }
    for text in ["Scan this QR code with your authenticator app", "Check your email for a magic link",
                 "We sent you a link to reset your password"] {
        var screen = page(text)
        screen.bundleID = "com.apple.Safari"
        check("no fieldless actions on an unverified tab", !screen.acceptsShortcut)
        screen.pageURL = "https://github.com/settings"
        check("explicit sign-in flow without a field " + text, screen.acceptsShortcut)
    }
    check("verification words alone cannot trigger a lookup", !auth.acceptsShortcut)
    for (field, detail) in [("Code", "Apply your coupon"), ("Code", "Enter a discount code"),
                            ("Code", "Postal code"), ("Code", "Product code"),
                            ("Enter code", "Apply your coupon"), ("Enter your code", "Redeem voucher"),
                            ("Security code", "Card number Expiration date"),
                            ("Security code", "3 digits on the back of your card"),
                            ("Card security code", ""), ("Card verification code", ""),
                            ("Enter code", "CVC"), ("Security code", "CVV2")] {
        var target = page(field, field: true)
        target.field = input
        target.prompt.inspect(detail)
        check("unrelated field " + field + " beside " + detail, !target.acceptsShortcut)
    }
    for field in ["OTP", "SMS code", "One-time password", "Authenticator code"] {
        var target = page(field, field: true)
        target.field = input
        target.prompt.inspect("Verify your credit card")
        check("explicit payment verification " + field, target.acceptsShortcut)
    }
    var codeAndRecovery = page("Code", field: true)
    codeAndRecovery.field = input
    codeAndRecovery.prompt.inspect("Enter the code from your authenticator app or use a recovery code")
    check("recovery option beside a real OTP", codeAndRecovery.acceptsShortcut)
    check("one exact authenticator ignores unrelated sources",
          select(auth, accounts: [one,other,long], codes: [mail], phone: [sms]).automatic?.id == one.id)
    check("multiple accounts show picker", select(auth, accounts: [one,two]).automatic == nil)
    let withAddress = page("Enter the code from your authenticator app for Work@EXAMPLE.ORG")
    check("choose specific identity", select(withAddress, accounts: [one,two]).automatic?.id == two.id)
    check("wrong account never automatic", select(withAddress, accounts: [one]).automatic == nil)
    check("unrelated is copy only", select(auth, accounts: [other]).rows.first?.permitsFill == false)
    check("do not infer ambiguous address", select(page("Code for work@example.org or home@example.org"), accounts: [two]).automatic == nil)
    check("unrelated form field", select(page("Promo code", field: true), accounts: [one]).automatic == nil)
    check("generic text", select(page("Search", field: true), accounts: [one]).automatic == nil)
    for label in ["Enter your email address", "Username or phone", "Your postal code", "Backup code", "Phone number Phone number",
                  "Current password", "Search codes", "Recovery key"] {
        var target = page(label, field: true)
        target.prompt.inspect("Enter your authenticator code")
        check("separate login input " + label, target.prompt.blockedField &&
              select(target, accounts: [one]).automatic == nil)
    }
    let brandedEmail = page("Enter your six-digit authenticator code for user@email.example")
    check("address alone isn't an email prompt", brandedEmail.hint == .authenticator && !brandedEmail.prompt.ambiguous)
    check("spoken length", brandedEmail.prompt.length == 6)
    check("email code field", !page("Your email verification code", field: true).prompt.blockedField)
    check("OTP input identifier", Prompt.label(forIdentifier:"one_time_code") != nil &&
        Prompt.label(forIdentifier:"totp-input") == "Authenticator code")
    check("ambiguous security code identifier", Prompt.label(forIdentifier:"securityCode") == "Security code")
    check("no loose input identifiers", Prompt.label(forIdentifier:"coupon-code") == nil &&
          Prompt.label(forIdentifier:"notOTP") == nil)
    check("no cross-site secret", select(page("Authenticator code", host: "github.com.evil.example"), accounts: [one,hosted]).automatic == nil)
    check("unknown tenant", select(page("Authenticator code", host: "tenant.github.com"), accounts: [one,hosted]).automatic == nil)
    for (label, host) in [("Google Accounts", "accounts.google.com"), ("Cloudflare","dash.cloudflare.com"),
                          ("npm","www.npmjs.com"), ("Microsoft 365","login.microsoftonline.com"),
                          ("Stripe","dashboard.stripe.com"), ("Proton Mail","account.proton.me")] {
        let current = account(label + ": Test", "synthetic-" + label)
        let official = page("Enter your authenticator code", host: host)
        let list = LocalAccounts()
        list.store = { _ in true }
        _ = list.add(current)
        check("issuer alias " + label, Routing.suggestions(for: official, local: list, codes: [], links: [], phone: []).automatic?.id == current.id)
        for origin in ["other." + host, host + ".example.org"] {
            check("alias doesn't trust a tenant", select(page("Code",host:origin), accounts:[current]).automatic == nil)
        }
    }
    check("bound by QR", select(page("Authenticator code", host: "auth.example.org"), accounts: [known]).automatic?.id == known.id)
    check("no loose QR binding", select(page("Authenticator code", host: "internal.org"), accounts: [known]).automatic == nil)
    let ask = page("Enter the 6-digit code sent to your email work@example.org")
    check("email address wins", select(ask, accounts: [one], codes: [second,mail], phone: [sms]).automatic?.id == mail.id)
    check("unverified display name", select(ask, codes: [fake]).automatic == nil)
    check("multiple sources never guessed", select(page("Enter the code"), accounts: [one], codes: [mail]).automatic == nil)
    check("ambiguous channel", select(page("Enter a code from SMS or email"), codes: [mail]).automatic == nil)
    check("specific field beats alternative", {
        var prompt = Prompt()
        prompt.inspect("Authenticator code", isField: true)
        prompt.inspect("Or resend a code by email")
        return prompt.hint == .authenticator && !prompt.ambiguous
    }())
    check("wait despite unrelated account", select(ask, accounts: [one]).waiting != nil)
    let pending = Routing.suggestions(for: ask, local: local, codes: [], links: [], phone: [sms])
    check("unrelated accounts and phone offers never open the picker", pending.rows.isEmpty && pending.waiting != nil)
    let missing = Routing.suggestions(for: page("Authenticator code", host: "unknown.example.org"),
                                      local: local, codes: [mail], links: [], phone: [])
    check("miss with imported accounts can offer retry immediately", missing.rows.isEmpty && missing.waiting == nil)
    let multiple = Routing.suggestions(for: page("Enter the 6-digit authenticator code"), local: local,
                                       codes: [mail], links: [], phone: [])
    check("only eligible accounts create a choice", multiple.automatic == nil &&
        Set(multiple.rows.map(\.id)) == Set([one.id, two.id, hosted.id]))
    let unverified = Routing.suggestions(for: ask, local: local, codes: [fake], links: [], phone: [])
    check("an unverified match requires selection", unverified.rows.map(\.id) == [fake.id] && unverified.automatic == nil)
    var used = mail
    used.used = true
    check("next step", select(page("Enter the code"), accounts: [one], codes: [used]).automatic?.id == one.id)
    check("never reuse code", select(ask, accounts: [one], codes: [used]).waiting != nil)
    for (label,offer) in [("SMS",sms),("WhatsApp",whatsapp),("Telegram",telegram)] {
        let options = select(page("Enter the code sent via " + label), accounts: [one], codes: [mail],
                             phone: [sms,whatsapp,telegram])
        check("request correct " + label, options.rows.filter { !$0.secondary }.map(\.id) == [offer.id] && options.automatic == nil)
    }
    let expired = PhoneChoice(id: UUID(), source: .sms, deadline: now)
    check("expired phone offer", select(page("SMS code"), phone: [expired]).rows.isEmpty)
    var secureSMS = page("Enter your 6-digit SMS code")
    secureSMS.bundleID = "com.apple.Safari"
    secureSMS.pageURL = "https://github.com/two-factor"
    let mobile = PhoneChoice(id: UUID(), source: .sms, deadline: sms.deadline, site: .init(host:"github.com",length:6))
    check("one exact phone origin fills", select(secureSMS, accounts:[one],phone:[mobile]).automatic?.id == mobile.id)
    check("no website metadata still needs selection", select(secureSMS, phone:[sms]).automatic == nil)
    check("no choice between two SMS offers", select(secureSMS, phone:[sms,mobile]).automatic == nil)
    check("no competing SMS sources",select(secureSMS,codes:[text],phone:[mobile]).automatic == nil)
    var otherPage = secureSMS
    otherPage.host = "login.github.com"
    otherPage.pageURL = "https://login.github.com/otp"
    check("phone site doesn't cover related hosts",select(otherPage,phone:[mobile]).rows.isEmpty)
    otherPage = secureSMS
    otherPage.pageURL = nil
    check("phone origin needs verified tab",select(otherPage,phone:[mobile]).rows.isEmpty)
    otherPage = secureSMS
    otherPage.prompt.length = 8
    check("wrong SMS length cannot request",select(otherPage,phone:[mobile]).rows.isEmpty)
    otherPage = secureSMS
    otherPage.prompt.blockedField = true
    check("blocked SMS field cannot request",select(otherPage,phone:[mobile]).automatic == nil)
    otherPage = secureSMS
    otherPage.prompt.ambiguous = true
    check("ambiguous channel cannot request SMS",select(otherPage,phone:[mobile]).automatic == nil)
    let bound = FoundCode(code:"042157",from:"github.com",via:"Messages",at:now,senderHost:"github.com")
    check("domain-bound text explicit SMS field", select(page("SMS code"),codes:[bound]).automatic?.id == bound.id)
    check("bound SMS wrong host", select(page("SMS code",host:"example.org"),codes:[bound]).rows.first?.permitsFill == false)
    check("ordinary text requires user choice", select(page("SMS code"),codes:[text]).automatic == nil)
    check("text prompt", select(page("SMS code"), codes: [mail,text]).rows.first?.id == text.id)
    check("QR setup needs consent", select(page("Scan this QR code with your authenticator app"), accounts: [one]).automatic == nil)
    var app = page("Enter the authenticator code", host: "")
    app.bundleID = "com.github.GitHubClient"
    check("known native app", select(app, accounts: [one]).automatic?.id == one.id)
    app.appName = "GitHub"
    app.bundleID = "example.unknown"
    check("untrusted native app", select(app, accounts: [one]).automatic == nil)
    let action = MailAction(kind:.signIn, url:URL(string:"https://github.com/auth?token=sample")!,
        senderHost:"github.com",recipient:"work@example.org",via:"Email",at:now)
    let open = select(page("Check your email for a magic link"), codes:[mail],links:[action])
    check("links require confirmation", open.automatic == nil && open.rows.contains { $0.id == action.id })
    check("no token in picker", !String(describing: open.rows).contains("token=sample"))
    check("no links on wrong website",select(page("Check your email for a link",host:"example.org"),links:[action]).rows.isEmpty)
    for url in ["http://github.com", "https://github.com:5000", "https://github.com@evil.example", "about:blank",
                "https://github.com:secret@evil.example", "https://127.0.0.1"] {
        check("reject ambiguous origin", FrontContext.secureHost(url) == nil)
    }
    expect("active https origin", FrontContext.secureHost("https://GitHub.com/settings"), "github.com")
    for host in ["github.com","www.github.com","accounts.google.com","chatgpt.com","auth.example.org",
                 "tenant.github.com","github.net","github.com.invalid","linear.app"] {
        let context = page("Enter the authenticator code", host: host)
        let full = select(context, accounts: all).automatic
        let fast = Routing.suggestions(for: context, local: local, codes: [], links: [], phone: [], now: now).automatic
        check("indexed result agrees", full == fast)
    }
    let before = local.candidates(for: auth).map(\.id)
    local.remove(two)
    check("removed accounts purged from index", before.contains(two.id) && !local.candidates(for: auth).contains(two) && local.lookup(two.id) == nil)
    var personalPage = page("Enter your authenticator code", host:"login.example.org")
    personalPage.bundleID = "com.apple.Safari"
    personalPage.pageURL = "https://login.example.org/otp"
    let custom = account("Work: test@example.org","P")
    check("add personal label", local.add(custom) == nil)
    let unbound = select(personalPage, accounts:[custom])
    check("personal labels require confirmation", unbound.automatic == nil &&
        unbound.rows.first?.canAssociate == true && unbound.rows.first?.permitsFill == false)
    check("different known issuer is never re-bound", !personalPage.mayAssociate(one))
    check("different explicit domain is never re-bound", !personalPage.mayAssociate(hosted))
    check("previously bound is never re-bound", !personalPage.mayAssociate(known))
    let assigned = local.associate(custom, with:personalPage.host)!
    let saved = Routing.suggestions(for:personalPage, local:local, codes:[], links:[], phone:[], now:now).automatic
    check("explicit association helps next time", saved?.id == custom.id)
    check("other hosts excluded", select(page("Authenticator code",host:"api.example.org"), accounts:[assigned]).automatic == nil)
    check("stale association rejected", local.associate(custom, with:"example.org") == nil)
    check("can forget site without losing account", local.associate(assigned, with:nil) == custom && local.lookup(custom.id) == custom)
    personalPage.pageURL = nil
    check("unverified tabs cannot bind", !personalPage.mayAssociate(custom))
    let wrongHint = select(page("Email code"),accounts:[one])
    check("source correction by explicit selection", wrongHint.automatic == nil && wrongHint.rows.first?.permitsFill == true)
    let frame = CGRect(x: -980, y: 120, width: 980, height: 830)
    let size = CGSize(width: AccountList.width, height: 290)
    for box in [CGRect(x: -300, y: 770, width: 250, height: 36), CGRect(x: -500, y: 170, width: 90, height: 39)] {
        let placed = InlinePosition.place(size:size, near:box, visible:frame, pointer: .zero)
        check("on the same visible display", frame.contains(placed) && !placed.intersects(box))
    }
    check("top left AX coordinates", InlinePosition.convert(CGRect(x:10,y:12,width:100,height:30), primaryHeight:800).minY == 758)
    var cells = (0..<6).map { CGRect(x: $0 * 54, y: 30, width: 42, height: 38) }
    check("aligned split", FieldGeometry.aligned(cells))
    cells[3].origin.y += 15
    check("reject unrelated input", !FieldGeometry.aligned(cells))
}
