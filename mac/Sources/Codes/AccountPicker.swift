import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

/// A snapshot for display. Keep setup keys out of the panel and search index.
struct PickerAccount: Identifiable {
    let id = UUID()
    let accountID: UUID
    let name: String
    let code: String
    let expires: Date
    let period: Double
    let matched: Bool

    var title: String {
        let issuer = name.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces)
        return issuer.isEmpty ? name : issuer
    }
    var subtitle: String {
        let account = name.firstIndex(of: ":").map {
            name[name.index(after: $0)...].trimmingCharacters(in: .whitespaces)
        } ?? ""
        return account.isEmpty ? "This Mac" : account + " · Mac"
    }
    var grouped: String {
        let middle = code.count / 2
        return code.prefix(middle) + " " + code.dropFirst(middle)
    }
    func remaining(_ now: Date) -> Double { max(0, min(period, expires.timeIntervalSince(now))) }

    static func sorted(_ rows: [Self], query: String) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace)
        let filtered = rows.filter { item in
            words.allSatisfy { item.name.localizedStandardContains(String($0)) }
        }
        return filtered.filter(\.matched) + filtered.filter { !$0.matched }
    }

}

@MainActor final class AccountList: ObservableObject {
    let all: [PickerAccount]
    let destination: String?
    @Published private(set) var rows: [PickerAccount]
    @Published var query = "" {
        didSet {
            lastPointer = NSEvent.mouseLocation
            rows = PickerAccount.sorted(all, query: query)
            selected = rows.first?.id
            if let selected { scroll.send(selected) }
        }
    }
    @Published var selected: UUID?
    let scroll = PassthroughSubject<UUID, Never>()
    // A row moving under a stationary mouse (search or keyboard scroll)
    // must not change the account that Return will select.
    private var lastPointer = NSEvent.mouseLocation
    func hover(_ id: UUID) {
        let point = NSEvent.mouseLocation
        guard point != lastPointer else { return }
        lastPointer = point
        if selected != id { selected = id }
    }

    var choose: ((PickerAccount?) -> Void)?
    let height: CGFloat

    init(_ accounts: [PickerAccount], destination: String?, maxHeight: CGFloat = 490) {
        all = accounts
        rows = PickerAccount.sorted(accounts, query: "")
        self.destination = destination
        height = min(maxHeight, 114 + CGFloat(min(6, max(2, accounts.count))) * 60)
        selected = rows.first?.id
    }

    func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        lastPointer = NSEvent.mouseLocation
        let old = rows.firstIndex { $0.id == selected } ?? 0
        selected = rows[(old + step + rows.count) % rows.count].id
        if let selected { scroll.send(selected) }
    }

    func accept() {
        if let item = rows.first(where: { $0.id == selected }) { choose?(item) }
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

@MainActor private struct AccountRow: View {
    let item: PickerAccount
    let active: Bool
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    private var tint: Color {
        let colors: [Color] = [.indigo, .teal, .blue, .purple, .orange, .pink]
        let hash = item.title.lowercased().utf8.reduce(0) { ($0 * 31 + Int($1)) % 997 }
        return colors[hash % colors.count]
    }

    var body: some View {
        HStack(spacing: 12) {
            if let icon = BrandIcon.image(for: item.title) {
                Image(nsImage: icon)
                    .resizable().interpolation(.high).scaledToFit().frame(width: 23, height: 23)
                    .frame(width: 36, height: 36)
                    .background(.white, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.black.opacity(0.08)))
                    .accessibilityHidden(true)
            } else {
                Text(String(item.title.prefix(1)).uppercased())
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title).font(.system(size: 14, weight: .semibold))
                    if item.matched {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                            .foregroundStyle(Color.accentColor).accessibilityLabel("Site match")
                    }
                }
                Text(item.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                let seconds = item.remaining(tick.date)
                let urgent = seconds < 5
                let ink = urgent ? Color.orange : Color.accentColor
                HStack(spacing: 13) {
                    if urgent {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    } else {
                        Text(item.grouped).font(.system(size: 19, weight: .medium, design: .rounded))
                            .monospacedDigit().tracking(0.7).privacySensitive()
                    }
                    ZStack {
                        Circle().stroke(ink.opacity(0.16), lineWidth: 2)
                        Circle().trim(from: 0, to: seconds / item.period)
                            .stroke(ink, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(reduceMotion ? nil : .linear(duration: 0.9), value: seconds)
                        Text(String(Int(ceil(seconds)))).font(.system(size: 10, weight: .semibold))
                            .monospacedDigit().foregroundStyle(urgent ? ink : .secondary)
                    }
                    .frame(width: 25, height: 25)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(Int(ceil(seconds))) seconds left")
                }.fixedSize()
            }
        }
        .padding(.horizontal, 12).frame(height: 58)
        .background(Color.accentColor.opacity(active ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: active)
        .contentShape(Rectangle())
    }
}

@MainActor struct AccountPickerView: View {
    @ObservedObject var list: AccountList
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search accounts", text: $list.query)
                    .textFieldStyle(.plain).focused($searching).onSubmit { list.accept() }
                if !list.query.isEmpty {
                    Button { list.query = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("Clear search")
                }
                Button { list.choose?(nil) } label: {
                    Text("esc").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.14)))
                }.buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
            .font(.system(size: 15)).padding(.horizontal, 20).frame(height: 54)
            Divider()
            if list.rows.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                    Text("No accounts found").font(.headline)
                    Button("Clear search") { list.query = ""; searching = true }.buttonStyle(.link)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(list.rows) { item in
                                Button { list.choose?(item) } label: {
                                    AccountRow(item: item, active: list.selected == item.id)
                                }
                                .buttonStyle(.plain).focusable(false).id(item.id)
                                .onContinuousHover { phase in
                                    if case .active = phase { list.hover(item.id) }
                                }
                            }
                        }.padding(9)
                    }
                    .onReceive(list.scroll) { id in
                        DispatchQueue.main.async {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { proxy.scrollTo(id) }
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "key.horizontal.fill").foregroundStyle(Color.accentColor)
                Text(list.destination ?? "Authenticator").lineLimit(1).truncationMode(.middle)
                Spacer()
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 10))
                Text("Navigate").padding(.trailing, 10)
                Image(systemName: "return")
                Text(list.destination == nil ? "Copy" : "Paste")
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 20).frame(height: 40)
        }
        .frame(width: 456, height: list.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(.primary.opacity(0.11)))
        .onAppear { DispatchQueue.main.async { searching = true } }
    }
}

@MainActor final class AccountPanel: NSPanel {
    weak var list: AccountList?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let list,
           (firstResponder as? NSTextView)?.hasMarkedText() != true,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            switch Int(event.keyCode) {
            case kVK_Escape: list.choose?(nil); return
            case kVK_UpArrow: list.move(-1); return
            case kVK_DownArrow: list.move(1); return
            case kVK_Return, kVK_ANSI_KeypadEnter: list.accept(); return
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

    func pick(_ rows: [PickerAccount], destination: String?) async -> PickerAccount? {
        guard !rows.isEmpty, !Task.isCancelled else { return nil }
        finish(nil)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 700)
        let list = AccountList(rows, destination: destination, maxHeight: frame.height - 32)
        let size = NSSize(width: 456, height: list.height)
        let rect = NSRect(x: frame.midX - size.width / 2, y: frame.minY + (frame.height - size.height) * 0.60,
                          width: size.width, height: size.height).integral
        let window = AccountPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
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
        panel = window
        return await withCheckedContinuation { continuation in
            result = continuation
            let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if animate { window.alphaValue = 0 }
            window.makeKeyAndOrderFront(nil)
            if animate {
                NSAnimationContext.runAnimationGroup { $0.duration = 0.12; window.animator().alphaValue = 1 }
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
        let window = panel
        panel = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window?.contentView = nil
        continuation.resume(returning: pick)
    }
}
