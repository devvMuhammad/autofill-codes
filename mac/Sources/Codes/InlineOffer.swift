import AppKit
import SwiftUI

/// A late delivery is always a new decision. Only a unique, origin-matched
/// message can show its code. A phone offer contains no code before acceptance.
struct InlineSuggestion: Equatable {
    let ids: Set<UUID>
    let direct: UUID?
    let title: String
    let source: String
    let code: String
    let expires: Date

    init?(_ choices: Choices, arrival: UUID? = nil) {
        let eligible = choices.rows.filter { !$0.secondary }
        guard !eligible.isEmpty else { return nil }
        ids = Set(eligible.map(\.id))
        if let match = choices.automatic, ids.contains(match.id), match.permitsFill, match.mayAutoFill,
           match.kind == .message || match.kind == .phone {
            guard arrival == nil || arrival == match.id else { return nil }
            direct = match.id
            title = match.title
            if match.kind == .phone { source = "Android" }
            else { source = match.detail?.hasPrefix("Messages") == true ? "Text message" : "Email" }
            code = match.kind == .message ? match.code : ""
            expires = match.expires
        } else {
            // Only a prior shortcut can invite a choice. Never open a search
            // panel, transfer phone digits or choose a link on arrival.
            guard arrival == nil, eligible.contains(where: { $0.kind == .message || $0.kind == .phone }) else { return nil }
            direct = nil
            title = eligible.count == 1 ? eligible[0].title : "Choose a code"
            source = eligible.count == 1 ? "Review code" : "\(eligible.count) matches"
            code = ""
            expires = eligible.filter { $0.kind != .authenticator }.map(\.expires).min() ?? .distantPast
        }
    }
}

struct InlineOfferView: View {
    let suggestion: InlineSuggestion
    let tabEnabled: Bool
    let escapeEnabled: Bool
    let accept: () -> Void
    let dismiss: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: accept) {
                HStack(spacing: 9) {
                    CodesMark()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(suggestion.title).font(.system(size: 14, weight: .medium)).truncationMode(.middle)
                        HStack(spacing: 4) {
                            Text(suggestion.source)
                            Text("·")
                            if tabEnabled { Image(systemName: "arrow.right.to.line").font(.system(size: 10)) }
                            Text((tabEnabled ? "tab" : "click") + (suggestion.direct == nil ? " to choose" : " to fill"))
                        }
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                    if !suggestion.code.isEmpty {
                        Text(PickerAccount.grouped(suggestion.code))
                            .font(.system(size: 16, weight: .semibold)).monospacedDigit()
                            .privacySensitive().fixedSize()
                    }
                }
                .frame(height: 52).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovering = $0 }
            InlineClose(escapeEnabled: escapeEnabled, dismiss: dismiss)
        }
        .padding(.horizontal, 12).frame(width: 364)
        .background(.white.opacity(hovering ? 0.06 : 0))
        .inlineSurface()
    }
}

/// A non-key row. Tab and Escape are registered only for the lifetime of a
/// visible offer. No key listener, permission request or unsolicited paste.
@MainActor final class InlineOffer {
    static let shared = InlineOffer()
    private var window: PillPanel?
    private var expiry: Task<Void, Never>?
    private var click: Any?
    private var observer: AXObserver?
    private(set) var item: InlineSuggestion?
    private(set) var context: FrontContext?
    var visible: Bool { window?.isVisible == true }

    /// Release Tab as soon as the user edits or moves the caret to a
    /// different field. The callback receives only a change notification.
    private func observe(_ ctx: FrontContext) -> Bool {
        guard let field = ctx.field else { return false }
        var result: AXObserver?
        let status = AXObserverCreate(ctx.pid, { sender, _, _, _ in
            MainActor.assumeIsolated {
                let active = InlineOffer.shared
                if let observer = active.observer, CFEqual(observer, sender) { active.hide() }
            }
        }, &result)
        guard status == .success, let result else { return false }
        let app = AXUIElementCreateApplication(ctx.pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let focus = AXObserverAddNotification(result, app, kAXFocusedUIElementChangedNotification as CFString, nil)
        let edit = AXObserverAddNotification(result, field, kAXValueChangedNotification as CFString, nil)
        if focus == .success || edit == .success {
            observer = result
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(result), .commonModes)
        }
        return focus == .success && edit == .success
    }

    func hide() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            self.observer = nil
        }
        Hotkey.shared.releaseTab(self)
        Hotkey.shared.releaseEscape(self)
        expiry?.cancel()
        expiry = nil
        if let click { NSEvent.removeMonitor(click) }
        click = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        item = nil
        context = nil
    }

    @discardableResult
    func show(_ suggestion: InlineSuggestion, in ctx: FrontContext, accept: @escaping () -> Void) -> Bool {
        guard suggestion.expires > Date(), let anchor = ctx.anchor, Paste.emptyForSuggestion(ctx) else { return false }
        let visible = InlinePosition.screen(near: anchor)
        guard anchor.intersects(visible) else { return false }
        hide()
        let panel = PillPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.fullScreenAuxiliary, .stationary]
        panel.sharingType = .none
        let choose = { [weak self, weak panel] in
            guard let self, let panel, self.window === panel else { return }
            self.hide()
            guard suggestion.expires > Date(), Paste.emptyForSuggestion(ctx) else { return }
            accept()
        }
        let close: () -> Void = { [weak self, weak panel] in
            guard let self, let panel, self.window === panel else { return }
            self.hide()
        }
        let tab = Hotkey.shared.onTab(self, accept: choose)
        let escape = Hotkey.shared.onEscape(self, dismiss: close)
        let view = NSHostingView(rootView: InlineOfferView(suggestion: suggestion, tabEnabled: tab,
            escapeEnabled: escape, accept: choose, dismiss: close))
        panel.contentView = view
        let frame = InlinePosition.place(size: view.fittingSize, near: anchor, visible: visible,
                                         pointer: NSEvent.mouseLocation, gap: 5)
        guard !frame.intersects(anchor) else { hide(); return false }
        panel.setFrame(frame, display: false)
        window = panel
        item = suggestion
        context = ctx
        let observing = observe(ctx)
        click = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) {
            _ in close()
        }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate { panel.alphaValue = 0.42 }
        panel.orderFrontRegardless()
        if animate {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.09; panel.animator().alphaValue = 1 }
        }
        let lifetime = min(10, max(0, suggestion.expires.timeIntervalSinceNow))
        expiry = Task { [weak self, weak panel] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(lifetime))
            while !Task.isCancelled {
                // Some custom controls do not implement AX notifications.
                // Keep a bounded fallback, and check again on acceptance.
                let next = min(deadline, .now.advanced(by: .milliseconds(observing ? 950 : 260)))
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
                guard let self, let panel, self.window === panel else { return }
                guard .now < deadline, Paste.emptyForSuggestion(ctx) else { self.hide(); return }
            }
        }
        return true
    }
}
