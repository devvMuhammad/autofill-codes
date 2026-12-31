import AppKit
import SwiftUI

struct EscapeButton: View {
    let dismiss: () -> Void

    var body: some View {
        Button(action: dismiss) {
            Text("esc").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.18)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss with Escape")
        .help("Dismiss (Esc)")
    }
}

/// A single, nonactivating result when delivery failed. Search is explicit,
/// so a rejected paste doesn't replace a known answer with unrelated accounts.
struct FillFallbackView: View {
    let code: String
    let reason: String
    let unconfirmed: Bool
    let copied: Bool
    let copy: () -> Void
    let dismiss: () -> Void
    var escapeEnabled = true
    var name = "Verification code"
    var search: (() -> Void)?
    var tip: FieldPointer?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                CodesMark()
                Text(unconfirmed ? "Couldn’t confirm the fill" : "Couldn’t fill this code")
                    .font(.system(size: 14, weight: .medium))
                Spacer()
                InlineClose(escapeEnabled: escapeEnabled, dismiss: dismiss)
            }.padding(.horizontal, 12).frame(height: 42)
            Text(reason).foregroundStyle(.white.opacity(0.76)).font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.bottom, 10)
            Button(action: copy) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.doc").font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.8))
                    Text(name).font(.system(size: 14, weight: .medium)).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(PickerAccount.grouped(code)).privacySensitive()
                        .font(.system(size: 17, weight: .bold)).monospacedDigit().tracking(0.3)
                        .fixedSize().accessibilityLabel(code.map(String.init).joined(separator: " "))
                }
                .lineLimit(1).padding(.horizontal, 12).frame(height: 44)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.26)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 12).padding(.bottom, 9)
            .accessibilityHint("Copy this code")
            HStack(spacing: 6) {
                if let search {
                    Button(action: search) {
                        Label("Search codes", systemImage: "magnifyingglass").contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                if copied {
                    Label("Copied", systemImage: "checkmark").foregroundStyle(.mint)
                    Text("⌘V to paste")
                } else {
                    Button(action: copy) {
                        Text("Copy").padding(.horizontal, 12).frame(height: 25)
                            .foregroundStyle(.white).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            .padding(.horizontal, 14).frame(height: 41)
            .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 14))
        }
        .frame(width: AccountList.width)
        .fixedSize(horizontal: false, vertical: true)
        .inlineSurface(tip: tip)
    }
}

@MainActor private final class FallbackPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor final class FillFallback {
    static let shared = FillFallback()
    private var window: FallbackPanel?
    private var expiry: Task<Void, Never>?
    private var changes = [NSObjectProtocol]()
    private var click: Any?
    var visible: Bool { window?.isVisible == true }

    func hide() {
        Hotkey.shared.releaseEscape(self)
        expiry?.cancel()
        expiry = nil
        for observer in changes { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        changes.removeAll()
        if let click { NSEvent.removeMonitor(click) }
        click = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }

    func show(_ code: String, reason: String, unconfirmed: Bool, expires: Date, context: FrontContext,
              board: NSPasteboard = .general, name: String = "Verification code", search: (() -> Void)? = nil,
              onCopy: @escaping () -> Void = {}) {
        hide()
        let duration = min(15, expires.timeIntervalSinceNow)
        guard duration > 0 else { return }
        let panel = FallbackPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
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
        let escapeEnabled = Hotkey.shared.onEscape(self) { [weak self] in self?.hide() }
        let view = NSHostingView(rootView: FillFallbackView(code: code, reason: reason, unconfirmed: unconfirmed,
            copied: Paste.owns(code, board: board), copy: { [weak self, weak panel] in
                guard let self, let panel, self.window === panel else { return }
                guard expires > Date(), context.stillHere() else { self.hide(); return }
                guard Paste.copy(code, board: board, expires: expires) else {
                    Pill.shared.show("Couldn’t copy. Enter the code shown.", .warning)
                    return
                }
                self.hide()
                onCopy()
                Pill.shared.show("Copied. Press ⌘V.", .done, seconds: 1.6, near: context.anchor)
            }, dismiss: { [weak self] in self?.hide() }, escapeEnabled: escapeEnabled, name: name,
            search: search.map { action in
                { [weak self, weak panel] in
                    guard let self, let panel, self.window === panel else { return }
                    self.hide()
                    if context.stillHere() { action() }
                }
            }))
        panel.contentView = view
        var size = view.fittingSize
        if context.anchor != nil { size.height += FieldPointer.height }
        let rect = InlinePosition.place(size: size, near: context.anchor,
            visible: InlinePosition.screen(near: context.anchor), pointer: NSEvent.mouseLocation, inset: 44, gap: 2)
        view.rootView.tip = FieldPointer(field: context.anchor, panel: rect)
        panel.setFrame(rect, display: true)
        window = panel
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            changes.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.hide() }
            })
        }
        click = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            if context.anchor?.contains(NSEvent.mouseLocation) == true { return }
            self?.hide()
        }
        panel.orderFrontRegardless()
        expiry = Task { [weak self, weak panel] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(duration))
            while !Task.isCancelled {
                let checkTab = context.isBrowser && context.pageURL != nil
                let next = checkTab ? min(deadline, .now.advanced(by: .milliseconds(500))) : deadline
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
                guard let self, let panel, self.window === panel else { return }
                if .now >= deadline || !context.stillHere() { self.hide(); return }
            }
        }
    }
}
