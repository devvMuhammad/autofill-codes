import AppKit
import SwiftUI

struct PillModel {
    enum Kind { case fetching, working, done, missing, noField, warning, failed, info }

    struct Button: Identifiable {
        enum Style { case action, retry, search }
        let id = UUID()
        let title: String
        var style: Style = .action
        var dismisses = false
        let action: () -> Void
    }

    var text = ""
    var kind: Kind = .info
    var buttons: [Button] = []
    var escape: (() -> Void)?

    static func miss(retry: @escaping () -> Void, search: @escaping () -> Void) -> Self {
        Self(text: "Not found", kind: .missing, buttons: [
            Button(title: "Try again", style: .retry, action: retry),
            Button(title: "Search codes", style: .search, action: search)
        ])
    }
}

/// Twelve fixed spokes with a clockwise fade. Only the small canvas redraws.
struct PillSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { tick in
            Canvas { context, size in
                let phase = reduceMotion ? 0 : tick.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 1.2) / 1.2
                let bar = Path(roundedRect: CGRect(x: -0.8, y: -9, width: 1.6, height: 4.5), cornerRadius: 0.8)
                context.translateBy(x: size.width / 2, y: size.height / 2)
                for index in 0..<12 {
                    let age = (phase + 1 - Double(index) / 12).truncatingRemainder(dividingBy: 1)
                    context.fill(bar, with: .color(.white.opacity(1 - 0.86 * age)))
                    context.rotate(by: .degrees(30))
                }
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

private struct PillMark: View {
    let kind: PillModel.Kind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var active = false

    @ViewBuilder private var mark: some View {
        switch kind {
        case .fetching, .working: PillSpinner()
        case .done: symbol("checkmark.circle.fill", Color(red: 0.46, green: 0.93, blue: 0.76))
        case .missing: symbol("exclamationmark.circle.fill", Color(red: 1, green: 0.79, blue: 0.46))
        case .noField: symbol("character.cursor.ibeam", Color(red: 0.68, green: 0.80, blue: 1))
        case .warning: symbol("exclamationmark.circle.fill", .orange)
        case .failed: symbol("xmark.circle.fill", .red)
        case .info: CodesMark()
        }
    }

    private func symbol(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(tint)
            .shadow(color: tint.opacity(0.26), radius: 5)
            .scaleEffect(active || reduceMotion ? 1 : 0.72)
            .animation(reduceMotion ? nil : .spring(response: 0.27, dampingFraction: 0.66), value: active)
            .onAppear { active = true }
    }

    var body: some View {
        mark.frame(width: 20, height: 20).accessibilityHidden(true)
    }
}

private struct PillAction: View {
    let item: PillModel.Button
    @State private var hovered = false

    var body: some View {
        Button(action: item.action) {
            HStack(spacing: 5) {
                if item.style == .search {
                    Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold))
                } else {
                    if item.style == .retry { Image(systemName: "arrow.clockwise") }
                    Text(item.title)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(item.style == .search ? Color.white.opacity(0.94) : Color(white: 0.1))
            .frame(height: 28)
            .padding(.horizontal, item.style == .search ? 7 : 11)
            .background(Capsule().fill(.white.opacity(item.style == .search ? (hovered ? 0.22 : 0.10) : (hovered ? 1 : 0.91))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(item.title)
        .help(item.title)
        .fixedSize()
    }
}

/// Animate the background independently so labels and buttons never stretch.
private struct PillSurface: ViewModifier {
    let previousWidth: CGFloat?
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var entered = false

    func body(content: Content) -> some View {
        let start = entered ? nil : previousWidth
        let bright = contrast == .increased
        let fill = LinearGradient(colors: [Color(red: 0.165, green: 0.166, blue: 0.19),
                                           Color(red: 0.087, green: 0.088, blue: 0.106)],
                                  startPoint: .top, endPoint: .bottom)
        let rim = LinearGradient(colors: [.white.opacity(bright ? 0.8 : 0.24), .white.opacity(bright ? 0.7 : 0.075)],
                                 startPoint: .top, endPoint: .bottom)
        content
            .opacity(start == nil ? 1 : 0)
            .animation(.easeOut(duration: 0.11).delay(0.035), value: entered)
            .background {
                GeometryReader { box in
                    Capsule().fill(fill)
                        .overlay(Capsule().strokeBorder(rim, lineWidth: 1))
                        .shadow(color: .black.opacity(0.24), radius: 8, y: 4)
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                        .frame(width: start ?? box.size.width, height: box.size.height)
                        .position(x: box.size.width / 2, y: box.size.height / 2)
                        .animation(.timingCurve(0.2, 0.82, 0.28, 1, duration: 0.19), value: entered)
                }
            }
            .onAppear { if previousWidth != nil { entered = true } }
    }
}

struct PillView: View {
    static let margin: CGFloat = 18
    let model: PillModel
    var previousWidth: CGFloat?

    var body: some View {
        HStack(spacing: 0) {
            PillMark(kind: model.kind)
            Text(model.text)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(maxWidth: 345, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 9)
            if !model.buttons.isEmpty {
                HStack(spacing: 6) {
                    ForEach(model.buttons) { item in PillAction(item: item) }
                }.padding(.leading, 15)
            }
            if let dismiss = model.escape {
                if model.buttons.isEmpty {
                    Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 15)
                        .padding(.leading, 13)
                }
                EscapeButton(dismiss: dismiss)
                    .padding(.leading, 10)
                    .padding(.vertical, 4)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, model.escape == nil ? (model.buttons.isEmpty ? 19 : 10) : 14)
        .padding(.vertical, 8)
        .frame(minHeight: 46)
        .fixedSize()
        .modifier(PillSurface(previousWidth: previousWidth))
        .id(model.kind)
        .padding(Self.margin)
        .frame(maxWidth: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

/// Status and actions leave the caret in the destination, even when clicked.
@MainActor final class PillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor final class Pill {
    static let shared = Pill()
    private let host = NSHostingView(rootView: PillView(model: PillModel()))
    private lazy var panel: PillPanel = {
        let p = PillPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                          backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.sharingType = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.animationBehavior = .none
        host.wantsLayer = true
        p.contentView = host
        return p
    }()
    private var hideWork: DispatchWorkItem?
    private var endRetry: (() -> Void)?

    private func releaseRetry() {
        let end = endRetry
        endRetry = nil
        end?()
    }

    func canSuggest(_ id: UUID) -> Bool { kind == nil || offerID == id }

    private var generation = 0
    private var offerID: UUID?
    private var kind: PillModel.Kind?
    private var size = CGSize.zero
    var awaitingRetry: Bool { kind == .missing }
    var isFetching: Bool { kind == .fetching }
    var belongsToPage: Bool { isFetching || awaitingRetry || kind == .noField || kind == .working }

    func prepare() {
        // Pay SwiftUI's first layout cost away from the shortcut.
        guard generation == 0 else { return }
        _ = panel
        host.rootView = PillView(model: .init(text: "Fetching", kind: .fetching, escape: {}))
        _ = host.fittingSize
        host.rootView = PillView(model: PillModel())
    }

    func fetching(near anchor: CGRect? = nil, search: (() -> Void)? = nil, cancel: @escaping () -> Void) {
        if isFetching {
            position(near: anchor)
            return
        }
        var actions = [PillModel.Button(title: "Cancel", dismisses: true, action: cancel)]
        if let search { actions.append(.init(title: "Search codes", style: .search, action: search)) }
        show("Fetching", .fetching, seconds: nil, near: anchor, buttons: actions)
    }

    func notFound(near anchor: CGRect?, retry: @escaping () -> Void, search: @escaping () -> Void,
                  ended: (() -> Void)? = nil) {
        let miss = PillModel.miss(retry: retry, search: search)
        show(miss.text, miss.kind, seconds: 10, near: anchor, buttons: miss.buttons)
        endRetry = ended
    }

    func noField(near anchor: CGRect?) {
        show("No code field here", .noField, seconds: 2, near: anchor,
             buttons: [.init(title: "Dismiss", dismisses: true) {}])
    }

    func position(near anchor: CGRect?) {
        guard kind != nil else { return }
        let visible = InlinePosition.screen(near: anchor)
        let frame = CGRect(x: (visible.midX - size.width / 2).rounded(), y: visible.minY + 18,
                           width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func show(_ text: String, _ kind: PillModel.Kind, seconds: Double? = 2.5, near anchor: CGRect? = nil,
              offerID: UUID? = nil, buttons: [PillModel.Button] = []) {
        releaseRetry()
        hideWork?.cancel()
        generation += 1
        let shown = generation
        self.offerID = offerID
        self.kind = kind
        var model = PillModel(text: text, kind: kind)
        let dismiss = buttons.first(where: \.dismisses)
        let close = { [weak self] in
            guard let self, self.generation == shown else { return }
            self.hide()
            dismiss?.action()
        }
        if !buttons.isEmpty {
            if Hotkey.shared.onEscape(self, dismiss: close) { model.escape = close }
        } else {
            Hotkey.shared.releaseEscape(self)
        }
        model.buttons = buttons.filter { !$0.dismisses || model.escape == nil }.map { item in
            PillModel.Button(title: item.title, style: item.style) { [weak self] in
                guard let self, self.generation == shown else { return }
                self.hide()
                item.action()
            }
        }
        let entering = !panel.isVisible
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let morph = !entering && !reduce && host.rootView.model.kind != kind
        let previous = morph ? size.width - 2 * PillView.margin : nil
        host.rootView = PillView(model: model, previousWidth: previous)
        host.layoutSubtreeIfNeeded()
        let finalSize = host.fittingSize
        // Leave the outgoing width available until the background contracts.
        if morph && size.width > finalSize.width {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.21) { [weak self] in
                guard let self, self.generation == shown else { return }
                self.size = finalSize
                self.position(near: anchor)
            }
        } else { size = finalSize }
        position(near: anchor)
        panel.ignoresMouseEvents = buttons.isEmpty
        if entering { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        if entering && !reduce {
            let lift = CABasicAnimation(keyPath: "transform.translation.y")
            lift.fromValue = host.isFlipped ? 7 : -7
            lift.toValue = 0
            lift.duration = 0.2
            lift.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.86, 0.34, 1)
            host.layer?.add(lift, forKey: "appear")
        }
        NSAnimationContext.runAnimationGroup {
            $0.duration = reduce ? 0 : 0.1
            panel.animator().alphaValue = 1
        }
        if let seconds {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == shown else { return }
                self.hide()
            }
            hideWork = work
            let hasAction = buttons.contains { !$0.dismisses }
            DispatchQueue.main.asyncAfter(deadline: .now() + (hasAction ? max(seconds, 6) : seconds), execute: work)
        }
    }

    func hideIfWorking() {
        if isFetching || kind == .working { hide() }
    }

    func hide(offerID: UUID? = nil) {
        guard kind != nil, offerID == nil || self.offerID == offerID else { return }
        self.offerID = nil
        kind = nil
        releaseRetry()
        hideWork?.cancel()
        hideWork = nil
        Hotkey.shared.releaseEscape(self)
        panel.ignoresMouseEvents = true
        generation += 1
        let hidden = generation
        NSAnimationContext.runAnimationGroup({
            $0.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.13
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == hidden else { return }
                self.panel.orderOut(nil)
                self.host.rootView = PillView(model: PillModel())
            }
        })
    }
}
