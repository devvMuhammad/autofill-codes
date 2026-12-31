import AppKit
import ApplicationServices

/// Accessibility coordinates originate at the top of the primary screen.
/// AppKit's origin is the bottom of the same screen, including with stacked displays.
enum InlinePosition {
    static func convert(_ box: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: box.minX, y: primaryHeight - box.maxY, width: box.width, height: box.height)
    }

    static func place(size: CGSize, near box: CGRect?, visible: CGRect, pointer: CGPoint,
                      inset: CGFloat = 0, gap: CGFloat = 8) -> CGRect {
        let safe = visible.insetBy(dx: 10, dy: 10)
        let anchor = box.flatMap { $0.intersects(visible) ? $0 : nil } ??
            CGRect(x: pointer.x - size.width / 2, y: pointer.y, width: size.width, height: 1)
        let below = anchor.minY - safe.minY
        let above = safe.maxY - anchor.maxY
        let x = min(max(anchor.minX - (box == nil ? 0 : inset), safe.minX), safe.maxX - size.width)
        let y = below >= size.height + gap || below > above ? anchor.minY - size.height - gap : anchor.maxY + gap
        return CGRect(origin: CGPoint(x: x.rounded(), y: min(max(y, safe.minY), safe.maxY - size.height).rounded()), size: size)
    }

    @MainActor static func screen(near box: CGRect?) -> NSRect {
        let target = box.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(target) } ?? NSScreen.main
        return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 700)
    }
}

/// Only type individual characters into a verified row of sibling cells.
/// Never infer the next field by pressing Tab.
enum FieldGeometry {
    /// AppKit may synchronously enter a native field's text editor here.
    @MainActor static func focus(_ field: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func box(_ element: AXUIElement) -> CGRect? {
        var answer: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, [kAXPositionAttribute, kAXSizeAttribute] as CFArray, [], &answer) == .success,
              let values = answer as? [AnyObject], values.count == 2,
              values.allSatisfy({ CFGetTypeID($0) == AXValueGetTypeID() }) else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &point),
              AXValueGetValue(values[1] as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0, size.height < 500,
              point.x.isFinite, point.y.isFinite, size.width.isFinite else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func cell(_ rect: CGRect) -> Bool {
        (10...100).contains(rect.width) && (14...112).contains(rect.height) && rect.width <= rect.height * 1.65
    }

    static func aligned(_ cells: [CGRect]) -> Bool {
        guard (4...8).contains(cells.count), let first = cells.first else { return false }
        var previous: CGRect?
        for rect in cells {
            guard cell(rect), abs(rect.midY - first.midY) < 6,
                  abs(rect.width - first.width) < 6, abs(rect.height - first.height) < 6 else { return false }
            if let previous, !(-2...50).contains(rect.minX - previous.maxX) { return false }
            previous = rect
        }
        return true
    }

    static func siblings(of field: AXUIElement, box: CGRect, seen: FrontContext.Seen) -> [(AXUIElement, CGRect)] {
        guard cell(box) else { return [] }
        var element = field
        for _ in 0..<3 {
            guard let parent = attribute(element, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
            let key = FrontContext.Seen.Key(element: element)
            let siblings = seen.nodes[key]?.children ?? attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            guard siblings.count <= 18 else { return [] }
            var cells = [(AXUIElement, CGRect)]()
            // Some pages put each input in a group, or group the first and
            // last three digits separately. Reuse the bounded page read.
            func collect(_ node: AXUIElement, depth: Int) {
                if cells.count > 8 { return }
                if CFEqual(node, field) { cells.append((field, box)); return }
                let info = seen.nodes[.init(element: node)]
                let role = info?.role ?? attribute(node, kAXRoleAttribute) as? String
                if role == "AXTextField", let rect = self.box(node) {
                    cells.append((node, rect))
                } else if depth < 2, role == "AXGroup", let info, info.children.count <= 12 {
                    for child in info.children { collect(child, depth: depth + 1) }
                }
            }
            for node in siblings { collect(node, depth: 0) }
            if cells.count >= 4 {
                cells.sort { $0.1.minX < $1.1.minX }
                guard cells.contains(where: { CFEqual(field, $0.0) }), aligned(cells.map(\.1)) else { return [] }
                for (input, _) in cells {
                    var label = Prompt()
                    if let info = seen.nodes[.init(element: input)] {
                        label.inspect(info.texts.joined(separator: " "), isField: true)
                    }
                    guard !label.blockedField,
                          attribute(input, kAXSubroleAttribute) as? String != "AXSearchField",
                          attribute(input, kAXEnabledAttribute) as? Bool != false else { return [] }
                }
                return cells
            }
        }
        return []
    }
}
