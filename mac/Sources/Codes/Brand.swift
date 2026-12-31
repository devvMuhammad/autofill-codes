import AppKit
import SwiftUI

enum CodesBrand {
    static let mint = Color(red: 0.50, green: 0.96, blue: 0.78)
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.34, green: 0.85, blue: 0.69, alpha: 1)
            : NSColor(srgbRed: 0.01, green: 0.43, blue: 0.33, alpha: 1)
    })

    // Use a single-color silhouette for the menu bar and other small marks.
    // The full-resolution app artwork includes a tile and a soft shadow.
    static let symbol: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let arc = NSBezierPath()
            arc.appendArc(withCenter: CGPoint(x: 8.6, y: 9), radius: 6.7, startAngle: 45, endAngle: 315)
            arc.lineCapStyle = .round
            arc.lineWidth = 2.45
            arc.stroke()
            for center in [8.1, 11.9, 15.7] {
                NSBezierPath(ovalIn: NSRect(x: center - 1.4, y: 7.6, width: 2.8, height: 2.8)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Codes"
        return image
    }()

    static let artwork: NSImage = {
        for ext in ["icns", "png"] {
            if let url = Bundle.main.url(forResource: "Codes", withExtension: ext),
               let image = NSImage(contentsOf: url) { return image }
        }
        return symbol
    }()
}

struct CodesMark: View {
    var size: CGFloat = 20

    var body: some View {
        Image(nsImage: CodesBrand.symbol).renderingMode(.template).resizable()
            .foregroundStyle(CodesBrand.mint)
            .padding(size * 0.14)
            .frame(width: size, height: size)
            .background(Color(red: 0.03, green: 0.12, blue: 0.12),
                        in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}
