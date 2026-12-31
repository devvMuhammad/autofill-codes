import AppKit

/// Repeatable release-mode measurements using only generated inputs. Do not
/// include waiting on the user, Accessibility, providers, or a clipboard.
@MainActor func benchmark() {
    var consumed = 0
    func measure(_ label: String, trials: Int = 250, _ body: () -> Int) {
        for _ in 0..<10 { consumed &+= body() }
        var values = [Double]()
        for _ in 0..<trials {
            let start = DispatchTime.now().uptimeNanoseconds
            consumed &+= body()
            values.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        values.sort()
        print(label, String(format: "p50 %.3f ms, p95 %.3f ms", values[trials/2], values[trials*95/100]))
    }

    var ctx = FrontContext()
    ctx.host = "github.com"
    ctx.prompt.inspect("Enter the six-digit verification code from your authenticator app for user@example.org")
    let target = LocalAccount(label: "GitHub: user@example.org", input: "JBSWY3DPEHPK3PXP")!
    let store = LocalAccounts()
    store.store = { _ in true }
    let fixed = Date(timeIntervalSince1970: 1780000005)
    for count in [1,50,500,2000] {
        let arr = (1..<count).map { i in
            LocalAccount(name: "Service\(i): demo\(i)@example.org", secret: Data("sample-key-\(i)".utf8),
                         algorithm: .SHA1, digits: 6, period: 30)
        } + [target]
        _ = store.add(all: arr)
        measure("match + TOTP (\(count))", trials: count > 1000 ? 50 : 200) {
            guard let winner = Routing.suggestions(for: ctx, local: store, codes: [], links: [], phone: [], now: fixed).automatic,
                  winner.id == target.id, let account = store.lookup(winner.id) else {
                fatalError("benchmark must exercise the direct path")
            }
            return Int(account.code(at: fixed))!
        }
    }

    measure("classify prompt") {
        var hint = Prompt()
        hint.inspect("Enter the 6-digit code from your authenticator app for user@example.org")
        return hint.length ?? 0
    }
    let data = Data(email.utf8)
    measure("MIME + classify") {
        InboxItem(mail: Mime.parse(data), source: "Email", received: fixed, now: fixed)?.code?.count ?? 0
    }
    measure("parse SMS") {
        Otp.codeIn("Your GitHub verification code is 482913. Do not share it.")?.utf8.count ?? 0
    }
    let body = "Your sign-in code is Ab2-X91. " + String(repeating: "Footer terms. ", count: 2300)
    measure("long mail body (32 KB)", trials: 40) {
        Otp.codeIn(body)?.utf8.count ?? 0
    }
    let many = (0..<2000).map { i in
        PickerAccount(accountID: UUID(), name: "Service \(i): work@example.org", code: "", expires: fixed,
                      period: 30, matched: i == 42)
    }
    let list = AccountList(many, destination: nil)
    var search = false
    measure("picker search (2,000)", trials: 40) {
        search.toggle()
        list.query = search ? "service 120" : "work 350"
        return list.rows.count
    }
    print("Benchmark finished", consumed != 0)
}
