import AppKit
import SwiftUI

/// The tip tracks the field even when the panel has to slide against the
/// edge of a display or open above the field. No tip without a real field.
struct FieldPointer: Equatable {
    static let height: CGFloat = 9
    let x: CGFloat
    let atTop: Bool

    init(x: CGFloat, atTop: Bool = true) {
        self.x = x
        self.atTop = atTop
    }

    init?(field: CGRect?, panel: CGRect) {
        guard let field, !field.intersects(panel),
              field.maxX >= panel.minX, field.minX <= panel.maxX else { return nil }
        x = max(28, min(panel.width - 28, field.minX - panel.minX))
        atTop = panel.maxY <= field.minY
    }
}

private struct Bubble: Shape {
    let tip: FieldPointer?

    func path(in rect: CGRect) -> Path {
        let r = min(16, rect.height / 2)
        let x = rect.minX, y = rect.minY + (tip == nil ? 0 : FieldPointer.height)
        let w = rect.maxX, h = rect.maxY
        var path = Path()
        path.move(to: CGPoint(x: x+r, y: y))
        if let tip {
            let t = tip.x
            path.addLine(to: CGPoint(x: t-10, y: y))
            path.addQuadCurve(to: CGPoint(x: t-8, y: y-1), control: CGPoint(x: t-9, y: y))
            path.addLine(to: CGPoint(x: t-1, y: y-8))
            path.addQuadCurve(to: CGPoint(x: t+1, y: y-8), control: CGPoint(x: t, y: y-9))
            path.addLine(to: CGPoint(x: t+8, y: y-1))
            path.addQuadCurve(to: CGPoint(x: t+10, y: y), control: CGPoint(x: t+9, y: y))
        }
        path.addArc(tangent1End: CGPoint(x: w, y: y), tangent2End: CGPoint(x: w, y: h), radius: r)
        path.addArc(tangent1End: CGPoint(x: w, y: h), tangent2End: CGPoint(x: x, y: h), radius: r)
        path.addArc(tangent1End: CGPoint(x: x, y: h), tangent2End: CGPoint(x: x, y: y), radius: r)
        path.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: w, y: y), radius: r)
        path.closeSubpath()
        if tip?.atTop == false {
            return path.applying(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.midY*2))
        }
        return path
    }
}

private struct Backdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.appearance = NSAppearance(named: .darkAqua)
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct InlineSurface: ViewModifier {
    let tip: FieldPointer?
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let outline = Bubble(tip: tip)
        content
            .padding(.top, tip?.atTop == true ? FieldPointer.height : 0)
            .padding(.bottom, tip?.atTop == false ? FieldPointer.height : 0)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .background {
                if !solid { Backdrop().allowsHitTesting(false) }
                LinearGradient(colors: [Color(red: 0.163, green: 0.174, blue: 0.177),
                    Color(red: 0.118, green: 0.149, blue: 0.183)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .opacity(solid ? 1 : 0.8)
            }
            .clipShape(outline)
            .overlay(outline.stroke(.white.opacity(contrast == .increased ? 0.6 : 0.26), lineWidth: 1)
                .allowsHitTesting(false))
    }
}

extension View {
    func inlineSurface(tip: FieldPointer? = nil) -> some View { modifier(InlineSurface(tip: tip)) }
}

struct CodesMark: View {
    var body: some View {
        Image(systemName: "key.horizontal.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color(red: 0.51, green: 0.98, blue: 0.77))
            .frame(width: 20, height: 20)
            .background(Color(red: 0.02, green: 0.07, blue: 0.076),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct InlineClose: View {
    var escapeEnabled = true
    let dismiss: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: dismiss) {
            HStack(spacing: 5) {
                if escapeEnabled {
                    Text("esc").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                }
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.82))
                    .frame(width: 20, height: 20)
                    .background(.white.opacity(hovering ? 0.21 : 0.09), in: Circle())
            }.frame(height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovering = $0 }
        .accessibilityLabel(escapeEnabled ? "Dismiss with Escape" : "Dismiss")
        .help(escapeEnabled ? "Dismiss (Esc)" : "Dismiss")
    }
}
