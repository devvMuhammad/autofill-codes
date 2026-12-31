import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

/// A snapshot for display. Keep setup keys and token-bearing URLs out of this type.
struct PickerAccount: Identifiable, Equatable {
    enum Kind: Hashable { case authenticator, message, phone, link, scan, setup, approveLink }
    var id: UUID { accountID }
    let accountID: UUID
    let name: String
    let code: String
    let expires: Date
    let period: Double
    let matched: Bool
    var kind: Kind = .authenticator
    var detail: String?
    var mayAutoFill = false
    var secondary = false
    var permitsFill = true
    var canAssociate = false
    var rememberSite = false
    static let scan = PickerAccount(accountID: UUID(), name: "Scan a setup QR", code: "", expires: .distantFuture,
                                    period: 0, matched: false, kind: .scan, detail: "Read this window only")

    var title: String {
        guard kind == .authenticator || kind == .setup else { return name }
        let issuer = name.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces)
        return issuer.isEmpty ? name : issuer
    }
    var subtitle: String {
        if let detail { return detail }
        let account = name.firstIndex(of: ":").map {
            name[name.index(after: $0)...].trimmingCharacters(in: .whitespaces)
        } ?? ""
        return account.isEmpty ? "Authenticator" : account
    }
    static func grouped(_ code: String) -> String {
        guard CodeToken.numeric(code) else { return code }
        let middle = code.count / 2
        return code.prefix(middle) + " " + code.dropFirst(middle)
    }
    var grouped: String { Self.grouped(code) }
    func remaining(_ now: Date) -> Double { max(0, min(period, expires.timeIntervalSince(now))) }

    var symbol: String? {
        switch kind {
        case .message: return detail?.hasPrefix("Messages") == true ? "message" : "envelope"
        case .phone: return "iphone"
        case .link, .approveLink: return "link"
        case .scan, .setup: return "qrcode.viewfinder"
        case .authenticator: return nil
        }
    }

    func action(fill: Bool) -> String {
        switch kind {
        case .link: return "Review"
        case .approveLink: return "Open"
        case .authenticator where canAssociate && fill: return rememberSite ? "Save & fill" : "Fill once"
        case .setup: return fill ? "Save & fill" : "Save"
        case .scan: return "Scan"
        default: return fill && permitsFill ? "Fill" : "Copy"
        }
    }

    static func ranked(_ filtered: [Self]) -> [Self] {
        // Routing has already ordered multi-source results, including exact account matches.
        if filtered.contains(where: { $0.kind != .authenticator || $0.mayAutoFill }) { return filtered }
        return filtered.filter(\.matched) + filtered.filter { !$0.matched }
    }
}

@MainActor final class AccountList: ObservableObject {
    static let width: CGFloat = 348
    enum Section { case recent, authenticator }
    @Published private(set) var section: Section
    @Published var tip: FieldPointer?
    var standard: Bool { !reviewing && !enrolling }
    var heading: String {
        if section == .authenticator { return "Authenticator" }
        if showAll || title == "All codes" { return "All codes" }
        if waiting && rows.isEmpty { return title }
        if title == "Review sign-in link" || title == "Set up an authenticator" { return title }
        return "Recent"
    }
    private(set) var all: [PickerAccount]
    private var searchIndex: [String]?
    let destination: String?
    let copyHint: String?
    let canRequestAccess: Bool
    let canScan: Bool
    @Published private(set) var title: String
    @Published private(set) var waiting: Bool
    @Published private(set) var notice: String?
    @Published private(set) var rows: [PickerAccount]
    @Published private(set) var showAll = false
    @Published private(set) var height: CGFloat
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            interacted = true
            lastPointer = NSEvent.mouseLocation
            filter(keeping: nil)
        }
    }
    @Published private(set) var selected: UUID? {
        didSet { if selected != oldValue && rememberSite { rememberSite = false } }
    }
    private(set) var interacted = false
    var current: PickerAccount? { rows.first { $0.id == selected } }
    var reviewing: Bool { all.first?.kind == .approveLink }
    var associating: Bool { current?.canAssociate == true && destination != nil }
    @Published var rememberSite = false { didSet { if rememberSite { interacted = true } } }
    var enrolling: Bool { all.first?.kind == .setup }
    var hasMore: Bool { section == .recent && query.isEmpty && all.contains(where: \.secondary) }
    let scroll = PassthroughSubject<UUID, Never>()
    let maxHeight: CGFloat
    var choose: ((PickerAccount?) -> Void)?
    var resize: (() -> Void)?
    private var lastPointer = NSEvent.mouseLocation
    private var expiredSelection = false

    init(_ accounts: [PickerAccount], destination: String?, maxHeight: CGFloat = 450,
         title: String = "Choose a code", waiting: Bool = false, canScan: Bool = false, notice: String? = nil,
         copyHint: String? = nil) {
        all = accounts
        let authenticators = title == "Authenticator"
        section = authenticators ? .authenticator : .recent
        let initial = PickerAccount.ranked(accounts.filter { authenticators ? $0.kind == .authenticator : !$0.secondary })
        rows = initial
        self.title = title
        self.waiting = waiting
        self.notice = notice
        self.canScan = canScan
        self.destination = destination
        self.copyHint = copyHint
        canRequestAccess = destination == nil && copyHint != nil && Paste.automaticEnabled() && !Paste.accessGranted
        self.maxHeight = maxHeight
        if let item = initial.first, item.kind == .approveLink {
            let lines = (item.name.utf8.count / 43) + (item.subtitle.utf8.count / 43)
            height = min(224 + CGFloat(lines * 18), maxHeight)
        } else if initial.first?.kind == .setup { height = min(158, maxHeight) }
        else { height = Self.fittingHeight(count: initial.count, maxHeight: maxHeight) }
        selected = rows.first?.id
    }
    static func fittingHeight(count: Int, maxHeight: CGFloat) -> CGFloat {
        // The header, search, section title and footer stay fixed. Up to
        // four 48 pt rows are visible, with 6 pt gaps between them.
        min(maxHeight, count == 0 ? 246 : 148 + CGFloat(min(4, count)) * 54)
    }

    func update(_ choices: Choices) {
        let previous = selected
        if notice != choices.notice { notice = choices.notice }
        if title != choices.title { title = choices.title }
        if waiting != (choices.waiting != nil) { waiting = choices.waiting != nil }
        guard all != choices.rows else { return }
        all = choices.rows
        searchIndex = nil
        if interacted, let previous, !all.contains(where: { $0.id == previous }) { expiredSelection = true }
        filter(keeping: interacted ? previous : nil, preserveExpiry: true)
    }

    private static func normalized(_ raw: String) -> String {
        if raw.utf8.allSatisfy({ $0 < 128 }) { return raw.lowercased() }
        return raw.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: .current)
    }

    /// Build this only on the first keystroke. Never index the code itself,
    /// enrollment secrets, or sign-in URLs. Drop it when sources change.
    private func matches() -> [PickerAccount] {
        let terms = Self.normalized(query).split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty {
            return all.filter { section == .authenticator ? $0.kind == .authenticator : showAll || !$0.secondary }
        }
        if searchIndex == nil {
            searchIndex = all.map { item in
                let extra = item.detail ?? (item.kind == .authenticator ? "authenticator" : "")
                return Self.normalized(item.name + "\n" + extra)
            }
        }
        guard let index = searchIndex else { return [] }
        return all.indices.compactMap { i in
            if section == .authenticator && all[i].kind != .authenticator { return nil }
            return terms.allSatisfy { index[i].contains($0) } ? all[i] : nil
        }
    }

    private func filter(keeping id: UUID?, preserveExpiry: Bool = false) {
        if !preserveExpiry { expiredSelection = false }
        rows = PickerAccount.ranked(matches())
        if let id {
            // If a highlighted code expired, require a new selection.
            selected = rows.contains { $0.id == id } ? id : nil
        } else { selected = expiredSelection ? nil : rows.first?.id }
        if let selected { scroll.send(selected) }
        // Keep the search box under the pointer while filtering. Only grow
        // when there are more choices than the original viewport could fit.
        let newHeight = Self.fittingHeight(count: rows.count, maxHeight: maxHeight)
        if standard && newHeight > height && (!rows.isEmpty || query.isEmpty) { height = newHeight; resize?() }
    }

    func switchTo(_ next: Section) {
        guard standard, title != "Authenticator", next != section else { return }
        interacted = true
        section = next
        showAll = false
        lastPointer = NSEvent.mouseLocation
        filter(keeping: nil)
    }

    func toggleAll() {
        interacted = true
        showAll.toggle()
        filter(keeping: nil)
    }
    func hover(_ id: UUID) {
        let point = NSEvent.mouseLocation
        guard point != lastPointer else { return }
        lastPointer = point
        interacted = true
        expiredSelection = false
        if selected != id { selected = id }
    }

    func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        interacted = true
        lastPointer = NSEvent.mouseLocation
        expiredSelection = false
        let old = rows.firstIndex { $0.id == selected } ?? (step > 0 ? -1 : 0)
        selected = rows[(old + step + rows.count) % rows.count].id
        if let selected { scroll.send(selected) }
    }
    func accept(_ row: PickerAccount? = nil) {
        guard var item = row ?? current, rows.contains(where: { $0.id == item.id }),
              item.kind == .authenticator || item.expires > Date() else { return }
        if item.id == selected && associating { item.rememberSite = rememberSite }
        choose?(item)
    }
}

/// Only bundled images. Branding never affects matching or the paste decision.
@MainActor enum BrandIcon {
    private static let aliases = [
        "amazonwebservices": "aws", "awsamazon": "aws", "amazonaws": "aws",
        "gmail": "google", "googleworkspace": "google", "googleaccounts": "google",
        "accountsgoogle": "google", "outlook": "microsoft", "microsoft365": "microsoft",
        "office365": "microsoft", "microsoftonline": "microsoft", "live": "microsoft",
        "appleid": "apple", "icloud": "apple", "chatgpt": "openai", "anthropic": "claude",
        "proton": "protonmail", "protonvpn": "protonmail", "protonaccount": "protonmail",
        "githubenterprise": "github", "wordpressorg": "wordpress", "xformerlytwitter": "x"
    ]
    private static let directory = Bundle.main.resourceURL?.appendingPathComponent("Brands")
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for issuer: String) -> NSImage? {
        var name = issuer.lowercased().trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("www.") { name.removeFirst(4) }
        if let suffix = [".com", ".org", ".app", ".io", ".so", ".dev", ".me", ".net"].first(where: { name.hasSuffix($0) }) {
            name.removeLast(suffix.count)
        }
        let key = FrontContext.norm(name)
        let slug = aliases[key] ?? key
        guard !slug.isEmpty, slug.count <= 40, let directory else { return nil }
        if let icon = cache.object(forKey: slug as NSString) { return icon }
        let file = directory.appendingPathComponent(slug).appendingPathExtension("png")
        guard FileManager.default.fileExists(atPath: file.path), let icon = NSImage(contentsOf: file) else { return nil }
        cache.setObject(icon, forKey: slug as NSString)
        return icon
    }
}

/// The leading pie uses the time left in this TOTP period. Only visible
/// authenticator rows need to update every second.
private struct LifetimePie: View {
    let fraction: Double
    let urgent: Bool

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.13)))
            var sector = Path()
            sector.move(to: center)
            sector.addArc(center: center, radius: rect.midX, startAngle: .degrees(-90),
                          endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
            sector.closeSubpath()
            context.fill(sector, with: .color(urgent ? .orange : .white.opacity(0.72)))
        }.frame(width: 14, height: 14)
    }
}

@MainActor private struct AccountRow: View {
    let item: PickerAccount
    let active: Bool
    let showBrand: Bool
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorSchemeContrast) var contrast

    private func age(_ now: Date) -> String {
        let elapsed = Int(item.period - item.remaining(now))
        return elapsed < 60 ? "now" : "\(elapsed / 60) min ago"
    }

    @ViewBuilder private func leading(_ seconds: Double) -> some View {
        if let symbol = item.symbol {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.74))
        } else if showBrand, let icon = BrandIcon.image(for: item.title) {
            Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                .frame(width: 14, height: 14)
                .frame(width: 20, height: 20)
                .background(.white, in: RoundedRectangle(cornerRadius: 5))
        } else {
            LifetimePie(fraction: seconds / max(1, item.period), urgent: seconds < 5)
        }
    }

    @ViewBuilder private func value(_ time: Date, live: LocalAccount?, seconds: Double) -> some View {
        switch item.kind {
        case .message, .authenticator:
            if seconds < 5 && item.kind == .authenticator {
                Label("Refreshing", systemImage: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.74))
            } else if seconds > 0 {
                let code = live.map { PickerAccount.grouped($0.code(at: time)) } ?? item.grouped
                Text(code).font(.system(size: 16, weight: .bold))
                    .monospacedDigit().tracking(0.2).privacySensitive()
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
            }
        case .phone:
            Text("\(Int(ceil(seconds)))s")
                .monospacedDigit().font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
        default:
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
        }
    }

    private func content(_ now: Date) -> some View {
        let live = item.kind == .authenticator && item.code.isEmpty ? LocalAccounts.shared.lookup(item.id) : nil
        let seconds = live?.remaining(at: now) ?? item.remaining(now)
        let message = item.subtitle.replacingOccurrences(of: "Messages", with: "Text")
        return HStack(spacing: 10) {
            leading(seconds).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 15, weight: .medium))
                HStack(spacing: 4) {
                    if item.kind == .message {
                        ViewThatFits(in: .horizontal) {
                            Text(message + "  ·  " + age(now)).fixedSize()
                            Text(message).fixedSize()
                            Text(message)
                        }
                    } else { Text(item.subtitle) }
                    if item.kind == .authenticator && showBrand {
                        Text("·  \(Int(ceil(seconds)))s").monospacedDigit().fixedSize()
                    }
                }
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.75))
            }.lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            value(now, live: live, seconds: seconds).fixedSize()
        }
        .padding(.horizontal, 12).frame(height: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.matched ? "Matches this site" : "")
    }

    var body: some View {
        Group {
            if item.kind == .authenticator || item.kind == .phone || item.kind == .message {
                TimelineView(.periodic(from: .now, by: item.kind == .message ? 10 : 1)) { tick in
                    content(tick.date)
                }
            } else { content(.now) }
        }
        .background(.white.opacity(active ? 0.175 : 0.055), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(.white.opacity(active ? (contrast == .increased ? 0.95 : 0.36) : 0), lineWidth: 1)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: active)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

@MainActor struct AccountPickerView: View {
    @ObservedObject var list: AccountList
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    private var header: some View {
        HStack(spacing: 8) {
            CodesMark()
            Text(list.standard ? "Codes" : list.title)
                .font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.78))
                .fixedSize()
            if list.standard, let text = list.destination ?? list.copyHint {
                if list.canRequestAccess {
                    Button("Allow automatic paste…") {
                        list.choose?(nil)
                        SettingsWindow.shared.show(requestPaste: true)
                    }
                    .buttonStyle(.plain).foregroundStyle(CodesBrand.mint).font(.system(size: 12))
                    .focusable(false).help("Open the macOS Accessibility prompt")
                } else {
                    Text("·  " + text).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.white.opacity(0.64)).font(.system(size: 12))
                        .help(text)
                }
            }
            Spacer(minLength: 2)
            InlineClose { list.choose?(nil) }
        }.padding(.horizontal, 12).frame(height: 42)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.72)).accessibilityHidden(true)
            TextField("", text: $list.query, prompt: Text("Type to search").foregroundColor(.white.opacity(0.72)))
                .textFieldStyle(.plain).focused($searching).onSubmit { list.accept() }
                .font(.system(size: 14)).accessibilityLabel("Search codes")
            if !list.query.isEmpty {
                Button { list.query = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.6))
                }.buttonStyle(.plain).focusable(false).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9).frame(height: 30)
        .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
    }

    private var heading: some View {
        HStack(spacing: 5) {
            if list.waiting && list.rows.isEmpty && list.section == .recent && list.notice == nil {
                PillSpinner().scaleEffect(0.65).frame(width: 14)
            }
            Text(list.heading).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer()
            if list.hasMore {
                Button(list.showAll ? "Suggested" : "Show all") { list.toggleAll(); searching = true }
                    .buttonStyle(.plain).focusable(false).help("Switch between suggestions and all codes (⌘A)")
            }
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.72))
        .padding(.horizontal, 16).frame(height: 32)
    }

    private var review: some View {
        ScrollView {
            if let row = list.current {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Open in browser").font(.caption).foregroundStyle(.white.opacity(0.72))
                    Text(row.name).font(.system(size: 14, weight: .semibold, design: .monospaced))
                    Text("Email from").font(.caption).foregroundStyle(.white.opacity(0.72)).padding(.top, 6)
                    Text(row.subtitle).font(.system(size: 13, design: .monospaced))
                }.fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            if !list.query.isEmpty {
                Text("No matching codes").font(.headline)
                Button("Clear search") { list.query = ""; searching = true }
            } else if list.section == .authenticator {
                Text("No authenticator accounts").font(.headline)
                if list.canScan { Button("Scan a setup QR") { list.choose?(.scan) } }
            } else if let notice = list.notice {
                Text(notice).multilineTextAlignment(.center).padding(.horizontal, 14)
                Button("Open Codes settings") { list.choose?(nil); SettingsWindow.shared.show() }
            } else if list.waiting {
                Text("New codes will appear here.").foregroundStyle(.white.opacity(0.73))
            } else {
                Text("No recent codes").font(.headline)
                if list.canScan { Button("Scan a setup QR") { list.choose?(.scan) } }
            }
        }
        .buttonStyle(.link).tint(.mint)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(list.rows) { item in
                        Button { list.accept(item) } label: {
                            AccountRow(item: item, active: list.selected == item.id,
                                       showBrand: list.section == .authenticator || list.heading == "All codes")
                        }
                        .buttonStyle(.plain).focusable(false).id(item.id)
                        .onContinuousHover { phase in
                            if case .active = phase { list.hover(item.id) }
                        }
                    }
                }.padding(.horizontal, 12)
            }
            .onReceive(list.scroll) { id in
                DispatchQueue.main.async {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.09)) { proxy.scrollTo(id) }
                }
            }
        }
    }

    private func section(_ mode: AccountList.Section, _ icon: String, _ label: String, title: String) -> some View {
        let active = list.section == mode
        return Button {
            list.switchTo(mode)
            searching = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium))
                if !list.associating { Text(title).fixedSize() }
            }
            .padding(.horizontal, 7).frame(minWidth: 27, minHeight: 27)
            .foregroundStyle(.white.opacity(active ? 1 : 0.68))
            .background(.white.opacity(active ? 0.16 : 0), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).focusable(false).help(label)
        .accessibilityLabel(label).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func instruction(_ item: PickerAccount) -> String {
        let action = list.associating && list.rememberSite ? "Save & fill" : item.action(fill: list.destination != nil)
        return action == "Fill" ? "to autofill" : "to " + action.lowercased()
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if list.standard {
                if list.title != "Authenticator" {
                    section(.recent, "clock", "Recent and suggested codes (⌘1)", title: list.title == "All codes" ? "All" : "Recent")
                    section(.authenticator, "checkmark.shield", "Authenticator (⌘2)", title: "Auth")
                }
                if list.canScan && !list.associating {
                    Button { list.choose?(.scan) } label: {
                        Image(systemName: "qrcode.viewfinder").font(.system(size: 14, weight: .medium))
                            .frame(width: 26, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focusable(false)
                    .help("Scan a setup QR in this window (⌘R)").accessibilityLabel("Scan setup QR")
                }
            }
            if list.associating, let host = list.destination {
                Toggle("Remember site", isOn: $list.rememberSite).controlSize(.small).fixedSize()
                    .help("Use this account on \(host) next time")
            }
            Spacer(minLength: 1)
            if let current = list.current {
                Button { list.accept() } label: {
                    HStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: "return").font(.system(size: 10, weight: .semibold))
                            Text("return")
                        }
                        .padding(.horizontal, 7).frame(height: 23)
                        .foregroundStyle(.white)
                        .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 5))
                        Text(instruction(current))
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false).fixedSize()
            }
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75))
        .padding(.horizontal, 12).frame(height: 42)
        .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 14))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if list.standard { search; heading }
            if list.reviewing { review }
            else if list.rows.isEmpty { empty }
            else { results }
            Spacer().frame(height: 8)
            footer
        }
        .frame(width: AccountList.width, height: list.height)
        .inlineSurface(tip: list.tip)
        .onAppear { if list.standard { DispatchQueue.main.async { searching = true } } }
    }
}

@MainActor final class AccountPanel: NSPanel {
    weak var list: AccountList?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let list, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            if event.keyCode == kVK_ANSI_1 { list.switchTo(.recent); return }
            if event.keyCode == kVK_ANSI_2 { list.switchTo(.authenticator); return }
            if event.keyCode == kVK_ANSI_R && list.canScan { list.choose?(.scan); return }
            if event.keyCode == kVK_ANSI_A && list.hasMore { list.toggleAll(); return }
        }
        if event.type == .keyDown, let list,
           (firstResponder as? NSTextView)?.hasMarkedText() != true,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            switch Int(event.keyCode) {
            case kVK_Escape: list.choose?(nil); return
            case kVK_UpArrow: list.move(-1); return
            case kVK_DownArrow: list.move(1); return
            case kVK_Return, kVK_ANSI_KeypadEnter: if !event.isARepeat { list.accept() }; return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

/// Nonactivating so dismissing search hands keyboard focus back to the original app.
@MainActor final class AccountPicker: NSObject, NSWindowDelegate {
    static let shared = AccountPicker()
    private var panel: AccountPanel?
    private var result: CheckedContinuation<PickerAccount?,Never>?
    private var timeout: Task<Void,Never>?

    private var expires: Task<Void,Never>?
    private var update: (() -> Choices)?

    // Sources announce changes. Schedule one wakeup for the first expiring offer,
    // instead of recomputing matches or repeatedly reading the screen.
    func refresh() {
        guard let list = panel?.list, let update else { return }
        let choices = update()
        // Once the user is choosing, an arrival can update the rows but
        // never accept one on their behalf.
        list.update(choices)
        scheduleExpiry(choices.rows)
    }

    private func scheduleExpiry(_ rows: [PickerAccount]) {
        expires?.cancel()
        guard update != nil, let first = rows.lazy.filter({ $0.kind != .authenticator }).map(\.expires).min(),
              first.timeIntervalSinceNow < 60 else { return }
        let wait = max(0.01, first.timeIntervalSinceNow)
        expires = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) } catch { return }
            self?.refresh()
        }
    }

    func pick(_ rows: [PickerAccount], destination: String?, anchor: CGRect? = nil,
              title: String = "Choose a code", waiting: Bool = false, canScan: Bool = false,
              notice: String? = nil, copyHint: String? = nil, updates: (() -> Choices)? = nil) async -> PickerAccount? {
        guard !Task.isCancelled else { return nil }
        finish(nil)
        let frame = InlinePosition.screen(near: anchor)
        let pointer = NSEvent.mouseLocation
        var maxHeight = frame.height - 24
        if let anchor {
            let room = max(anchor.minY - frame.minY, frame.maxY - anchor.maxY) - 18
            maxHeight = min(maxHeight, max(room, 196))
        }
        let list = AccountList(rows, destination: destination, maxHeight: maxHeight,
                               title: title, waiting: waiting, canScan: canScan, notice: notice, copyHint: copyHint)
        func position(_ list: AccountList) -> CGRect {
            let size = CGSize(width: AccountList.width, height: list.height + (anchor == nil ? 0 : FieldPointer.height))
            let rect = InlinePosition.place(size: size, near: anchor, visible: frame, pointer: pointer, inset: 44, gap: 2)
            list.tip = FieldPointer(field: anchor, panel: rect)
            return rect
        }
        let rect = position(list)
        let window = AccountPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.sharingType = .none
        window.list = list
        window.delegate = self
        window.contentView = NSHostingView(rootView: AccountPickerView(list: list))
        list.choose = { [weak self, weak window] pick in
            guard let self, let window, self.panel === window else { return }
            self.finish(pick)
        }
        list.resize = { [weak window, weak list] in
            guard let window, let list else { return }
            window.setFrame(position(list), display: true)
        }
        panel = window
        update = updates
        scheduleExpiry(rows)
        return await withCheckedContinuation { continuation in
            result = continuation
            let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if animate { window.alphaValue = 0.45 }
            window.makeKeyAndOrderFront(nil)
            if animate {
                NSAnimationContext.runAnimationGroup { $0.duration = 0.085; window.animator().alphaValue = 1 }
            }
            timeout = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 45_000_000_000) } catch { return }
                self?.finish(nil)
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let window = notification.object as? AccountPanel, window === panel { finish(nil) }
    }

    func finish(_ pick: PickerAccount?) {
        guard let continuation = result else { return }
        result = nil
        timeout?.cancel()
        timeout = nil
        expires?.cancel()
        expires = nil
        update = nil
        let window = panel
        panel = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window?.contentView = nil
        continuation.resume(returning: pick)
    }
}
