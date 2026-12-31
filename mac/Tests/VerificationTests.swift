import Foundation

func testVerification() {
    do {
        let suite = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("share/tests/verification.tsv")
        let data = try String(contentsOf: suite, encoding: .utf8)
        let fixtures = data.split(separator: "\n").filter { !$0.hasPrefix("#") }
        for (i, line) in fixtures.enumerated() {
            let fields = line.components(separatedBy: "\t")
            let text = fields[3].replacingOccurrences(of: "\\n", with: "\n")
            expect("Mac fixture \(i+1)", Otp.codeOf(title: fields[2], text: text), fields[0] == "-" ? nil : fields[0])
            expect("Mac message fixture \(i+1)", Otp.codeIn(text), fields[1] == "-" ? nil : fields[1])
        }
        if !CommandLine.arguments.contains("--share-emulator") {
            print("\(fixtures.count) shared verification fixtures checked")
        }
    } catch { check("shared verification fixtures: \(error)", false) }

    let filler = String(repeating: "Footer terms. ", count: 800)
    expect("long mail label", Otp.codeIn(filler + "Your sign-in code is Qe2-9Zm." + filler), "Qe2-9Zm")
    expect("two distant tokens", Otp.codeIn("OTP: 037244. " + filler + "Your login code is 082104."), nil)
    expect("subject excludes distant promotion", Otp.codeOf(title: "Your discount code",
           text: filler + "Your code is 123456."), nil)
    expect("no false join across omitted text", Otp.codeIn("Your verification code " + filler + "123456"), nil)
    var format = Prompt()
    expect("hyphen preserved", format.valueForField("Xs3-7YZ"), "Xs3-7YZ")
    format.inspect("Enter your six-character verification code")
    expect("join only for requested length", format.valueForField("Xs3-7YZ"), "Xs37YZ")
    expect("wrong number of characters", format.valueForField("12345"), nil)
    var numeric = Prompt()
    numeric.inspect("Enter the 6-digit verification code")
    expect("no letters into digits", numeric.valueForField("Xs37YZ"), nil)
    expect("numeric accepted", numeric.valueForField("000123"), "000123")
    expect("keep original case", PickerAccount.grouped("Xs37YZ"), "Xs37YZ")
    let now = Date()
    func mail(_ body: String, _ age: Double) -> InboxItem? {
        let raw = "From: Shop <service@shop.example.test>\r\nTo: me@example.net\r\nSubject: Shop update\r\n\r\n" + body
        return InboxItem(mail: Mime.parse(Data(raw.utf8)), source: "Apple Mail",
                         received: now.addingTimeInterval(-age), now: now)
    }
    let store = CodeStore()
    var ctx = FrontContext()
    ctx.host = "shop.example.test"
    ctx.prompt.inspect("Enter your six-digit email verification code")
    func selected() -> String? {
        Routing.choices(for: ctx, accounts: [], codes: store.recent, links: [], phone: [], now: now).automatic?.code
    }
    if let real = mail("Your login code is 573928.", 20) { store.insert(real) }
    for kind in ["discount", "order", "delivery", "postal"] {
        if let promo = mail("Your \(kind) code is 482913.", 10) { store.insert(promo) }
        expect("newer \(kind) does not supersede login", selected(), "573928")
    }
    if let resend = mail("Your login code is 051392.", 1) { store.insert(resend) }
    expect("real resend replaces the login code", selected(), "051392")
    store.markUsed("051392")
    expect("used resend hides the old login", selected(), nil)
    for text in ["Your login code is 123456 or 552188.\n@example.com #123456",
                 "Your discount code is 123456.\n@example.com #123456",
                 "@example.org #123456\n@example.com #123456"] {
        check("conflicting SMS rejected", InboxItem(message: text, received: now, now: now) == nil)
    }
    check("bare WebOTP", InboxItem(message: "@example.com #001284", received: now, now: now)?.code == "001284")
}
