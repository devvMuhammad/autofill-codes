import AppKit
import ApplicationServices

/// Where you are right now: the front app, its window title, and for a
/// browser, the site. Used to pick the code that belongs to it.
struct FrontContext {
    var appName = ""
    var bundleID = ""
    var windowTitle = ""
    var host = ""
    var pid: pid_t = 0
    var field: AXUIElement?
    var pageURL: String?
    private var webArea: AXUIElement?
    private var webURL: String?
    private var usesDocumentURL = false
    private var window: AXUIElement?
    private var originalFocus: AXUIElement?
    var anchor: CGRect?
    var cells: [AXUIElement] = []
    var prompt = Prompt()
    var hint: Hint {
        get { prompt.hint }
        set { prompt.hint = newValue }
    }
    var isBrowser: Bool {
        Self.chromiumBrowsers.contains(bundleID) || Self.safariBrowsers.contains(bundleID) ||
            Self.otherBrowsers.contains(bundleID)
    }
    var hasCodeField: Bool {
        field != nil && prompt.isVerification && !prompt.blockedField
    }

    /// A matching site, a source name, or an available phone code is never
    /// enough to start a lookup. Link and setup pages can have no input.
    var acceptsShortcut: Bool {
        if hasCodeField { return true }
        guard field == nil, !prompt.blockedField, prompt.setup || prompt.link != nil else { return false }
        return isBrowser ? pageURL != nil : verifiedSite
    }

    /// Also used for the manual fallback when the browser doesn't expose its URL.
    func stillHere() -> Bool {
        guard pid != 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        if let window {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            guard let current = Self.element(app, kAXFocusedWindowAttribute), CFEqual(window, current) else { return false }
        }
        return !isBrowser || pageURL == nil || samePage()
    }

    func samePage(focused: AXUIElement? = nil) -> Bool {
        guard pid != 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        if isBrowser {
            guard let pageURL else { return false }
            if let webArea, let webURL {
                guard Self.accessibleURL(webArea) == webURL else { return false }
            }
            if usesDocumentURL {
                guard let webArea, webURL == pageURL, let current = focused ?? Self.focusedElement(pid) else { return false }
                if let field, CFEqual(current, field) || cells.contains(where: { CFEqual($0, current) }) { return true }
                let active = Self.document(for: current)
                return active.verifiedURL == pageURL && active.area.map { CFEqual(webArea, $0) } == true
            }
            guard pageURL == Self.browserURL(bundleID: bundleID) else { return false }
        }
        return true
    }

    func stillFocused() -> Bool {
        guard let field, let current = Self.focusedElement(pid) else { return false }
        return CFEqual(field, current) && samePage(focused: current)
    }

    @MainActor func focusedCell() async -> Int? {
        guard !cells.isEmpty, !Task.isCancelled,
              let current = await background({ Self.focusedElement(pid) }),
              !Task.isCancelled, samePage(focused: current) else { return nil }
        return cells.firstIndex { CFEqual(current, $0) }
    }

    private static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = FieldGeometry.attribute(parent, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func focusedElement(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        return element(app, kAXFocusedUIElementAttribute) ?? element(app, kAXFocusedWindowAttribute)
    }

    /// A page may start with no caret. Move focus only after the user requested
    /// a fill and the page, window and original non-editable focus still agree.
    @MainActor mutating func focusCodeField() async {
        guard hasCodeField, let originalFocus, let field else { return }
        self.originalFocus = nil
        var acquired = false
        defer { if !acquired { self.field = nil; self.cells = [] } }
        let target = pid
        guard !Task.isCancelled, !prompt.blockedField, (!isBrowser || pageURL != nil),
              let current = await background({ Self.focusedElement(target) }), !Task.isCancelled, stillHere() else { return }
        if CFEqual(current, field) { acquired = true; return }
        guard CFEqual(originalFocus, current), FieldGeometry.focus(field) else { return }
        for delay in [4, 8, 24] {
            try? await Task.sleep(for: .milliseconds(delay))
            if Task.isCancelled { return }
            if let next = await background({ Self.focusedElement(target) }), CFEqual(next, field),
               samePage(focused: next) { acquired = true; return }
        }
    }

    /// "github" for github.com, "google" for accounts.google.com,
    /// "amazon" for www.amazon.co.uk.
    var siteKey: String {
        var labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return labels.first ?? "" }
        labels.removeLast()                                       // com, uk, io…
        if let last = labels.last, labels.count >= 2, ["co", "com", "org", "net", "ac", "gov"].contains(last) {
            labels.removeLast()                                   // amazon.co.uk
        }
        return labels.last ?? ""
    }

    /// What to call it in the pill: "GitHub" reads better than "github".
    var displayName: String {
        let key = siteKey
        if !key.isEmpty {
            // The window title usually spells it properly ("Sign in to GitHub").
            for word in windowTitle.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where word.lowercased() == key {
                return String(word)
            }
            return key.prefix(1).uppercased() + key.dropFirst()
        }
        return appName
    }

    static let chromiumBrowsers = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.openai.atlas", "com.google.Chrome.dev", "com.brave.Browser.beta", "com.microsoft.edgemac.Beta",
        "org.chromium.Chromium", "company.thebrowser.dia",
    ]
    static let otherBrowsers = ["io.gitlab.librewolf-community", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
                                "app.zen-browser.zen", "com.duckduckgo.macos.browser", "com.kagi.kagimacOS"]
    static let safariBrowsers = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]

    /// The browser is asked for its URL on the main thread while Accessibility
    /// reads the page on another, so the shortcut waits for the slower of the
    /// two instead of both.
    @MainActor static func capture(expectedPID: pid_t? = nil, locateField: Bool = false,
                                   forShortcut: Bool = false, onArrival: Bool = false) async -> FrontContext {
        var ctx = FrontContext()
        guard let app = NSWorkspace.shared.frontmostApplication,
              expectedPID == nil || app.processIdentifier == expectedPID else { return ctx }
        ctx.pid = app.processIdentifier
        ctx.appName = app.localizedName ?? ""
        ctx.bundleID = app.bundleIdentifier ?? ""
        let pid = ctx.pid
        let trusted = Paste.canType
        let browser = ctx.isBrowser
        // Arrival suggestions cannot ask to control a browser or move focus.
        // Look only at an already focused field in a supported destination.
        if onArrival && !browser && !ctx.verifiedSite { return FrontContext() }
        let started = ContinuousClock.now
        async let page = background { trusted ? inspect(pid: pid, browser: browser, locateField: locateField, passive: onArrival) : FieldRead() }
        // Avoid a first-use browser permission prompt from an accidental press.
        let askLater = forShortcut && scripts[ctx.bundleID] == nil
        var activeTab = (askLater || onArrival) ? nil : browserURL(bundleID: ctx.bundleID)
        var read = await page
        // A newly enabled accessibility tree can be empty on the first
        // event-loop turn, including WebKit embedded inside a native app.
        // Never delay an already identified field or retry a blocked control.
        if trusted && locateField && !onArrival && (browser || read.prompt.isVerification || forShortcut) {
            for delay in [12, 24] {
                guard read.field == nil, !read.prompt.blockedField, !read.multipleInputs, !read.prompt.setup,
                      read.prompt.link == nil, !read.document.conflictingFrames,
                      started.duration(to: .now) < .milliseconds(90) else { break }
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { break }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return FrontContext() }
                let retry = await background { inspect(pid: pid, browser: browser, locateField: true) }
                if let original = read.window {
                    guard let next = retry.window, CFEqual(original, next) else { return FrontContext() }
                }
                if let original = read.document.url, retry.document.url != original { return FrontContext() }
                if retry.field != nil || !read.prompt.isVerification { read = retry }
            }
        }
        if askLater, !onArrival, !Task.isCancelled, !read.prompt.blockedField,
           read.prompt.setup || read.prompt.link != nil || (read.field != nil && read.prompt.isVerification) {
            activeTab = browserURL(bundleID: ctx.bundleID)
        }
        let url = activeTab ?? read.document.verifiedURL
        if let url, let host = secureHost(url), !read.document.conflictingFrames,
           read.document.url == nil || read.document.url.flatMap(secureHost) == host {
            ctx.pageURL = url
            ctx.host = host
            ctx.webArea = read.document.area
            ctx.webURL = read.document.url
            ctx.usesDocumentURL = activeTab == nil
        }
        ctx.window = read.window
        ctx.originalFocus = read.originalFocus
        ctx.prompt = read.prompt
        ctx.field = read.field
        if ctx.field == nil, ctx.prompt.link != nil { ctx.hint = .email }
        ctx.cells = read.cells
        if let rect = read.rect, let screen = NSScreen.screens.first {
            ctx.anchor = InlinePosition.convert(rect, primaryHeight: screen.frame.height)
        }
        return ctx
    }

    enum Hint: String { case authenticator, email, sms, whatsapp, telegram, unknown }
    private struct FieldRead {
        var prompt = Prompt()
        var field: AXUIElement?
        var cells = [AXUIElement]()
        var rect: CGRect?
        var document = Document()
        var multipleInputs = false
        var window: AXUIElement?
        var originalFocus: AXUIElement?
    }

    struct Document {
        var area: AXUIElement?
        var url: String?
        var conflictingFrames = false
        var complete = false
        var verifiedURL: String? { complete && !conflictingFrames ? url : nil }
    }

    static func secureHost(_ value: String) -> String? {
        guard let url = URLComponents(string: value), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), MailAction.validHost(host),
              url.percentEncodedHost?.lowercased() == host else { return nil }
        return host
    }

    private static func accessibleURL(_ area: AXUIElement) -> String? {
        let value = FieldGeometry.attribute(area, kAXURLAttribute) ?? FieldGeometry.attribute(area, kAXDocumentAttribute)
        return (value as? URL)?.absoluteString ?? value as? String
    }

    /// Follow the focused element's real ancestors. Page text, link destinations
    /// and address-bar values are never used as the current document URL.
    static func document(for start: AXUIElement, seen: Seen = Seen()) -> Document {
        var read = Document()
        var node = start
        let deadline = Date().addingTimeInterval(0.035)
        for _ in 0..<24 {
            let role = seen.nodes[Seen.Key(element: node)]?.role ?? FieldGeometry.attribute(node, kAXRoleAttribute) as? String
            if role == "AXWindow" || role == "AXApplication" { read.complete = true; break }
            if role == "AXWebArea", let value = accessibleURL(node) {
                guard let host = secureHost(value) else { read.conflictingFrames = true; break }
                if let earlier = read.url, secureHost(earlier) != host { read.conflictingFrames = true; break }
                read.url = value
                read.area = node
            }
            guard Date() < deadline, let parent = FieldGeometry.attribute(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            node = parent as! AXUIElement
        }
        return read
    }

    private static func inspect(pid: pid_t, browser: Bool, locateField: Bool, passive: Bool = false) -> FieldRead {
        var result = FieldRead()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        // Chromium and Electron only build their accessibility tree on request.
        if !passive {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        result.window = element(app, kAXFocusedWindowAttribute)
        guard let start = element(app, kAXFocusedUIElementAttribute) ?? result.window else { return result }
        if passive && FieldGeometry.attribute(start, kAXRoleAttribute) as? String != "AXTextField" { return result }
        var element = start
        let seen = Seen()
        let deadline = Date().addingTimeInterval(0.135)
        var budget = 110
        for level in 0..<7 {
            let text = collectText(element, depth: 0, budget: &budget, deadline: deadline, seen: seen)
            if level == 0, let role = seen.nodes[Seen.Key(element: element)]?.role,
               ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) {
                result.field = element
                result.rect = FieldGeometry.box(element)
                // Never use text in a conversation or document to qualify its editor.
                if role != "AXTextField" {
                    result.prompt.blockedField = true
                    return result
                }
            }
            result.prompt.inspect(text, isField: level == 0 && result.field != nil)
            if result.prompt.blockedField { return result }
            if result.prompt.setup || result.prompt.ambiguous ||
                (result.prompt.hint != .unknown && (result.prompt.email != nil || level >= 2)) { break }
            guard budget > 0, Date() < deadline,
                  let parent = FieldGeometry.attribute(element, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        if result.field == nil, locateField {
            result.multipleInputs = seen.nodes.values.lazy.filter { $0.role == "AXTextField" }.prefix(2).count > 1
        }
        if result.field == nil, locateField, !result.prompt.setup && result.prompt.link == nil,
           let candidate = codeField(in: seen, prompt: result.prompt) {
            result.originalFocus = start
            result.field = candidate
            result.rect = FieldGeometry.box(candidate)
            var prompt = Prompt()
            prompt.inspect(seen.nodes[.init(element: candidate)]?.texts.joined(separator: " ") ?? "", isField: true)
            if prompt.hint == .unknown { prompt.hint = result.prompt.hint }
            prompt.length = prompt.length ?? result.prompt.length
            prompt.numericOnly = prompt.numericOnly || result.prompt.numericOnly
            prompt.email = prompt.email ?? result.prompt.email
            prompt.ambiguous = prompt.ambiguous || result.prompt.ambiguous
            prompt.isVerification = prompt.isVerification || result.prompt.isVerification
            result.prompt = prompt
        }
        if browser {
            result.document = document(for: result.field ?? start, seen: seen)
            if result.originalFocus != nil && result.document.verifiedURL == nil {
                result.field = nil
                result.originalFocus = nil
            }
        }
        if let field = result.field {
            AXUIElementSetMessagingTimeout(field, 0.1)
            let subrole = FieldGeometry.attribute(field, kAXSubroleAttribute) as? String
            if FieldGeometry.attribute(field, kAXEnabledAttribute) as? Bool == false ||
                FieldGeometry.attribute(field, "AXHidden") as? Bool == true || subrole == "AXSearchField" ||
                (subrole == "AXSecureTextField" && !result.prompt.fieldMentionsCode) {
                result.prompt.blockedField = true
                return result
            }
        }
        if let field = result.field, let box = result.rect, result.prompt.isVerification || result.prompt.hint != .unknown {
            let group = FieldGeometry.siblings(of: field, box: box, seen: seen)
            result.cells = group.map(\.0)
            for cell in result.cells { AXUIElementSetMessagingTimeout(cell, 0.1) }
            if !group.isEmpty {
                result.rect = group.reduce(box) { $0.union($1.1) }
                if let length = result.prompt.length, length != group.count { result.prompt.blockedField = true }
                result.prompt.length = group.count
            }
        }
        if let field = result.field, !result.prompt.fieldMentionsCode, result.cells.isEmpty,
           seen.nodes.contains(where: { $0.value.role == "AXTextField" && !CFEqual($0.key.element, field) }) {
            // A nearby label may belong to another input on the same form.
            result.prompt.blockedField = true
        }
        return result
    }

    private static func codeField(in seen: Seen, prompt: Prompt) -> AXUIElement? {
        guard prompt.isVerification else { return nil }
        let fields = seen.nodes.filter { $0.value.role == "AXTextField" }
        guard !fields.isEmpty && fields.count <= 8 else { return nil }
        var labelled = [AXUIElement]()
        var possible = [AXUIElement]()
        for (key, node) in fields {
            var label = Prompt()
            label.inspect(node.texts.joined(separator: " "), isField: true)
            let field = key.element
            guard !label.blockedField, FieldGeometry.attribute(field, kAXEnabledAttribute) as? Bool != false,
                  FieldGeometry.attribute(field, "AXHidden") as? Bool != true,
                  FieldGeometry.attribute(field, kAXSubroleAttribute) as? String != "AXSearchField",
                  FieldGeometry.attribute(field, kAXNumberOfCharactersAttribute) as? Int == 0 else { continue }
            if label.fieldMentionsCode { labelled.append(field) }
            possible.append(field)
        }
        if labelled.count == 1 { return labelled.first }
        guard (4...8).contains(possible.count), possible.count == fields.count,
              let field = possible.first, let box = FieldGeometry.box(field) else { return nil }
        let cells = FieldGeometry.siblings(of: field, box: box, seen: seen)
        return cells.count == fields.count ? cells.first?.0 : nil
    }

    /// What each element said during one page read. Widening a level walks
    /// the same elements again, and every question is a round trip to the app.
    final class Seen {
        struct Key: Hashable {
            let element: AXUIElement
            static func == (a: Key, b: Key) -> Bool { CFEqual(a.element, b.element) }
            func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
        }
        struct Node {
            var role: String?
            var texts = [String]()
            var children = [AXUIElement]()
        }
        var nodes = [Key: Node]()
    }

    private static let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
    private static let batched = ([kAXRoleAttribute] + labels + [kAXChildrenAttribute]) as CFArray

    private static func read(_ e: AXUIElement) -> Seen.Node {
        var node = Seen.Node()
        func keep(_ value: Any?) {
            if let s = value as? String, !s.isEmpty, s.count < 400 { node.texts.append(s) }
        }
        var role: String?
        // Ask for everything about an element at once. An attribute it lacks comes back as an error value.
        var answer: CFArray?
        if AXUIElementCopyMultipleAttributeValues(e, batched, [], &answer) == .success,
           let values = answer as? [Any], values.count == labels.count + 2 {
            role = values[0] as? String
            values[1...labels.count].forEach { keep($0) }
            node.children = values[labels.count + 1] as? [AXUIElement] ?? []
        } else {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &value) == .success { role = value as? String }
            for attribute in labels {
                var text: CFTypeRef?
                if AXUIElementCopyAttributeValue(e, attribute as CFString, &text) == .success { keep(text) }
            }
            var children: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &children) == .success {
                node.children = children as? [AXUIElement] ?? []
            }
        }
        // Only static text has a value worth reading: a field’s value is what the user typed.
        if role == "AXStaticText" {
            var text: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, kAXValueAttribute as CFString, &text) == .success { keep(text) }
        }
        if role == "AXTextField" && node.texts.isEmpty {
            // Some forms expose an input identifier but no accessible label.
            // Keep only its meaning, never a raw page-defined identifier.
            for name in ["AXDOMIdentifier", kAXIdentifierAttribute] {
                if let id = FieldGeometry.attribute(e, name) as? String,
                   let label = Prompt.label(forIdentifier: id) { node.texts.append(label); break }
            }
        }
        if role == "AXTextField" || role == "AXTextArea" || role == "AXComboBox" {
            // Editable descendants may contain the user's text.
            node.children = []
        }
        node.role = role
        return node
    }

    private static func collectText(_ e: AXUIElement, depth: Int, budget: inout Int, deadline: Date, seen: Seen) -> String {
        guard budget > 0, depth < 12, Date() < deadline else { return "" }
        let key = Seen.Key(element: e)
        let node: Seen.Node
        if seen.nodes[key] != nil { return "" } else {
            budget -= 1
            node = read(e)
            seen.nodes[key] = node
        }
        var parts = node.texts
        for child in node.children.prefix(40) {
            let t = collectText(child, depth: depth + 1, budget: &budget, deadline: deadline, seen: seen)
            if !t.isEmpty { parts.append(t) }
            if budget <= 0 { break }
        }
        return parts.joined(separator: " ")
    }

    /// Asks the browser for its current tab. macOS asks once per browser
    /// ("Codes wants to control Chrome"). Other supported browsers use the AX document.
    private static func browserURL(bundleID: String) -> String? {
        let script: NSAppleScript
        if let compiled = scripts[bundleID] {
            script = compiled
        } else {
            let source: String
            if chromiumBrowsers.contains(bundleID) {
                source = "tell application id \"\(bundleID)\" to get URL of active tab of front window"
            } else if safariBrowsers.contains(bundleID) {
                source = "tell application id \"\(bundleID)\" to get URL of front document"
            } else {
                return nil
            }
            var problem: NSDictionary?
            guard let fresh = NSAppleScript(source: "with timeout of 1 second\n" + source + "\nend timeout"), fresh.compileAndReturnError(&problem) else { return nil }
            scripts[bundleID] = fresh
            script = fresh
        }
        var error: NSDictionary?
        return script.executeAndReturnError(&error).stringValue
    }

    /// Compiling is most of the cost of asking, so each browser's script is
    /// compiled once. Main thread only, like NSAppleScript itself.
    private static var scripts = [String: NSAppleScript]()

    // MARK: - Matching

    /// Coarse lookup keys only. Recheck each candidate with score() before
    /// using it so indexing can never promote a name into a trusted origin.
    var issuerKeys: [String] {
        if host.isEmpty {
            if isBrowser { return [] }
            guard let domain = Self.nativeSites[bundleID] else { return [Self.norm(appName)] }
            var site = FrontContext()
            site.host = domain
            return site.issuerKeys
        }
        let key = Self.norm(siteKey)
        var keys = [key] + (Self.aliases[key] ?? [])
        var suffix = host[...]
        while let dot = suffix.firstIndex(of: ".") {
            keys.append(String(suffix))
            suffix = suffix[suffix.index(after: dot)...]
        }
        return keys
    }

    /// How well a code's name ("GitHub", "Google: me@gmail.com") fits where
    /// you are. 0 means not at all.
    func score(_ name: String) -> Int {
        let issuer = name.components(separatedBy: ":").first ?? ""
        let n = Self.norm(issuer)
        guard !n.isEmpty else { return 0 }
        let key = Self.norm(siteKey)
        if !host.isEmpty {
            let domain = issuer.lowercased().trimmingCharacters(in: .whitespaces)
            if domain.contains(".") {
                return host == domain || host.hasSuffix("." + domain) ? 4 : 0
            }
            guard !key.isEmpty else { return 0 }
            if let domains = Self.domains[key],
               !domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return 0 }
            if n == key || Self.aliases[key]?.contains(n) == true { return 3 }
            return 0
        }
        // Never treat a tab title or an account email as proof of the site.
        if isBrowser { return 0 }
        if let domain = Self.nativeSites[bundleID] {
            var site = FrontContext()
            site.host = domain
            return site.score(name)
        }
        return Self.norm(appName) == n ? 1 : 0
    }

    /// A personal label such as "Work" can be assigned to a verified site by
    /// the user. Never offer to override a recognized issuer or explicit domain.
    func mayAssociate(_ account: LocalAccount) -> Bool {
        guard account.site == nil, !host.isEmpty, pageURL.flatMap(Self.secureHost) == host,
              !prompt.blockedField, prompt.isVerification || hint == .authenticator else { return false }
        let issuer = account.name.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces).lowercased()
        if MailAction.validHost(issuer) { return false }
        return !Self.knownIssuers.contains(Self.norm(issuer))
    }

    /// A brand name alone is useful for ranking. Automatic filling needs a
    /// configured domain, an account's explicit host or a known native bundle.
    var verifiedSite: Bool {
        guard !host.isEmpty else { return Self.nativeSites[bundleID] != nil }
        return Self.domains[Self.norm(siteKey)]?.contains(where: { Self.loginHost(host, $0) }) == true
    }

    static func under(_ host: String, _ domain: String) -> Bool {
        !domain.isEmpty && (host == domain || host.hasSuffix("." + domain))
    }

    func related(_ other: String) -> Bool {
        let target = host.isEmpty ? Self.nativeSites[bundleID] ?? "" : host
        guard !other.isEmpty, !target.isEmpty else { return false }
        if other == target { return true }
        var destination = FrontContext()
        destination.host = target
        let key = Self.norm(destination.siteKey)
        guard let domains = Self.domains[key], domains.contains(where: { Self.loginHost(target, $0) }) else { return false }
        return domains.contains { Self.under(other, $0) }
    }

    func allowsLink(to other: String) -> Bool {
        guard related(other) else { return false }
        let target = host.isEmpty ? Self.nativeSites[bundleID] ?? "" : host
        if other == target { return true }
        var site = FrontContext()
        site.host = other
        return site.verifiedSite
    }

    /// Only known login hosts are trusted for automatic authenticator use.
    /// Arbitrary subdomains can be tenant sites or user-published content.
    private static func loginHost(_ host: String, _ domain: String) -> Bool {
        guard host != domain else { return true }
        if extraLoginHosts[domain]?.contains(host) == true { return true }
        return ["www.", "login.", "signin.", "sso.", "id.", "auth.", "accounts.", "account.", "auth0.",
                "appleid.", "accountshub.", "accountcenter."].contains { host == $0 + domain }
    }

    private static let extraLoginHosts: [String: Set<String>] = [
        "cloudflare.com": ["dash.cloudflare.com"], "stripe.com": ["dashboard.stripe.com"],
        "docker.com": ["hub.docker.com"], "netlify.com": ["app.netlify.com"],
        "digitalocean.com": ["cloud.digitalocean.com"], "render.com": ["dashboard.render.com"],
        "heroku.com": ["dashboard.heroku.com"], "mongodb.com": ["cloud.mongodb.com"],
        "atlassian.com": ["id.atlassian.com"], "twitch.tv": ["passport.twitch.tv"]
    ]

    private static let nativeSites = [
        "com.github.GitHubClient":"github.com", "com.tinyspeck.slackmacgap":"slack.com",
        "com.figma.Desktop":"figma.com", "com.linear":"linear.app", "notion.id":"notion.so",
        "com.openai.chat":"openai.com", "com.hnc.Discord":"discord.com", "com.spotify.client":"spotify.com"
    ]

    private static let domains: [String:[String]] = [
        "gitlab":["gitlab.com"], "chatgpt":["chatgpt.com","openai.com"], "openai":["openai.com","chatgpt.com"],
        "notion":["notion.so","notion.com"], "stripe":["stripe.com"], "figma":["figma.com"],
        "apple":["apple.com"], "icloud":["icloud.com"], "linear":["linear.app"],
        "slack":["slack.com"], "discord":["discord.com"], "dropbox":["dropbox.com"],
        "sentry":["sentry.io"], "supabase":["supabase.com"], "cloudflare":["cloudflare.com"],
        "spotify":["spotify.com"], "paypal":["paypal.com"], "linkedin":["linkedin.com"],
        "amazon":["amazon.com","amazon.co.uk","amazon.de","amazon.in"], "reddit":["reddit.com"],
        "anthropic":["anthropic.com","claude.ai"], "claude":["claude.ai","anthropic.com"], "railway":["railway.com","railway.app"],
        "docker":["docker.com"], "netlify":["netlify.com"], "twilio":["twilio.com"],
        "github":["github.com"], "vercel":["vercel.com"], "google":["google.com"],
        "microsoft":["microsoft.com"], "live":["live.com","microsoft.com"], "microsoftonline":["microsoftonline.com","microsoft.com","accountprotection.microsoft.com"],
        "office":["office.com"], "amazonaws":["amazonaws.com"], "aws":["aws.amazon.com"],
        "x":["x.com","twitter.com"], "twitter":["twitter.com","x.com"], "facebook":["facebook.com"],
        "instagram":["instagram.com"], "proton":["proton.me","proton.com"],
        "npmjs":["npmjs.com"], "atlassian":["atlassian.com"], "render":["render.com"],
        "heroku":["heroku.com"], "mongodb":["mongodb.com"], "digitalocean":["digitalocean.com"],
        "namecheap":["namecheap.com"], "godaddy":["godaddy.com"], "zoom":["zoom.us","zoom.com"],
        "etsy":["etsy.com"], "patreon":["patreon.com"], "pinterest":["pinterest.com"],
        "snapchat":["snapchat.com"], "tiktok":["tiktok.com"], "twitch":["twitch.tv"],
        "yahoo":["yahoo.com"], "canva":["canva.com"], "epicgames":["epicgames.com"],
        "roblox":["roblox.com"], "ubisoft":["ubisoft.com"]
    ]

    private static let aliases: [String: [String]] = [
        "chatgpt":["openai"], "openai":["chatgpt"], "claude":["anthropic"], "anthropic":["claude"],
        "icloud":["apple","appleid"], "apple":["appleid","icloud","appleaccount"],
        "google":["gmail","googleaccount","googleaccounts","googleworkspace"],
        "live": ["microsoft", "outlook", "microsoftaccount"], "microsoftonline": ["microsoft","microsoft365","office365"],
        "office": ["microsoft","office365"], "microsoft": ["microsoftaccount","microsoft365","outlook"],
        "aws": ["amazon", "aws"], "amazonaws": ["amazon", "aws"], "x": ["twitter"], "twitter": ["x"],
        "facebook": ["meta"], "instagram": ["meta"], "proton": ["protonmail","protonaccount"],
        "npmjs": ["npm"], "mongodb": ["mongodbatlas"], "atlassian": ["atlassianaccount"]
    ]

    private static let knownIssuers = Set(domains.keys).union(aliases.values.joined())

    static func norm(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
