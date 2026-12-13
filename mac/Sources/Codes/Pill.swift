import AppKit
import SwiftUI

/// The little floating pill near the bottom of the screen that says what
/// just happened, in plain words.
final class PillModel: ObservableObject {
    enum Kind { case working, done, warning, failed, info }
    struct Button: Identifiable {
        let id = UUID()
        let title: String
        let action: () -> Void
    }
    @Published var text = ""
    @Published var kind: Kind = .info
    @Published var buttons: [Button] = []
}

struct PillView: View {
    @ObservedObject var model: PillModel

    var body: some View {
        HStack(spacing: 10) {
            icon
            Text(model.text)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(model.buttons) { b in
                SwiftUI.Button(b.title, action: b.action)
                    .buttonStyle(.borderless)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 520)
        .background(VisualEffect().clipShape(Capsule()))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        .fixedSize()
        .padding(12)   // room for the shadow
    }

    @ViewBuilder private var icon: some View {
        switch model.kind {
        case .working: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .warning: Image(systemName: "exclamationmark.circle.fill").foregroundColor(.orange)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundColor(.red)
        case .info: Image(systemName: "key.fill").foregroundColor(.accentColor)
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A borderless panel that never takes focus, so the code still pastes into
/// whatever you were typing in.
final class Pill {
    static let shared = Pill()

    private let model = PillModel()
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 60),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = NSHostingView(rootView: PillView(model: model))
        return p
    }()
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    /// `seconds` nil keeps it up (for "working"); buttons keep it up longer.
    func show(_ text: String, _ kind: PillModel.Kind, seconds: Double? = 2.5, buttons: [PillModel.Button] = []) {
        DispatchQueue.main.async { [self] in
            hideWork?.cancel()
            model.text = text
            model.kind = kind
            model.buttons = buttons.map { b in
                PillModel.Button(title: b.title) { [weak self] in self?.hide(); b.action() }
            }
            let host = panel.contentView!
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
            let frame = screen?.visibleFrame ?? .zero
            panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + 70, width: size.width, height: size.height), display: true)
            generation += 1
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
            if let seconds {
                let work = DispatchWorkItem { [weak self] in self?.hide() }
                hideWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + (buttons.isEmpty ? seconds : max(seconds, 6)), execute: work)
            }
        }
    }

    func hide() {
        DispatchQueue.main.async { [self] in
            hideWork?.cancel()
            let shown = generation
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 },
                                                 completionHandler: { [weak self] in
                // Shown again while fading out: leave it up.
                guard let self, self.generation == shown else { return }
                self.panel.orderOut(nil)
            })
        }
    }
}
