import AppKit
import SwiftUI

/// Render only example statuses, offscreen, through the same hosting view as the app.
@MainActor func renderPillExamples() {
    var missing = PillModel.miss(retry: {}, search: {})
    missing.escape = {}
    let examples: [(String, PillModel)] = [
        ("fetching", .init(text: "Fetching", kind: .fetching, escape: {})),
        ("filled", .init(text: "Code filled", kind: .done)),
        ("missing", missing),
        ("no-field", .init(text: "No code field here", kind: .noField, escape: {})),
        ("phone", .init(text: "WhatsApp code available", kind: .info,
                         buttons: [.init(title: "Copy", action: {})], escape: {})),
        ("warning", .init(text: "Allow Screen Recording to scan this window.", kind: .warning,
                           buttons: [.init(title: "Open Settings", action: {})], escape: {})),
        ("long", .init(text: "Copied your " + String(repeating: "W", count: 120) + " code. Press ⌘V.", kind: .info))
    ]
    let window = PillPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    let view = NSHostingView(rootView: PillView(model: PillModel()))
    window.contentView = view
    for (name, model) in examples {
        view.rootView = PillView(model: model)
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        window.setFrame(.init(origin: .zero, size: size), display: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.17))
        view.layoutSubtreeIfNeeded()
        print("Pill", name, size)
        check("pill fits " + name, size == view.fittingSize && size.width < 630 && (80...96).contains(size.height))
        if name == "fetching" || name == "filled" {
            check("small status " + name, (140...220).contains(size.width))
        }
        if name == "missing" {
            check("compact retry", (290...360).contains(size.width))
            check("retry then search", model.buttons.map(\.title) == ["Try again", "Search codes"])
        }
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            check("status rendering " + name, false)
            continue
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let file = URL(fileURLWithPath: ".build/pill-\(name).png")
        try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }
    // Same geometry over a light page and a dark page.
    for (name, background) in [("light", Color(white: 0.97)), ("dark", Color(white: 0.08))] {
        let stack = VStack(spacing: -10) {
            ForEach(examples.prefix(3), id: \.0) { item in PillView(model: item.1) }
        }
        .padding(8)
        .background(background)
        let preview = NSHostingView(rootView: stack)
        let size = preview.fittingSize
        window.contentView = preview
        window.setFrame(.init(origin: .zero, size: size), display: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        preview.layoutSubtreeIfNeeded()
        check("appearances fit " + name, size.width < 400 && size.height < 270)
        guard let bitmap = preview.bitmapImageRepForCachingDisplay(in: preview.bounds) else { continue }
        preview.cacheDisplay(in: preview.bounds, to: bitmap)
        let file = URL(fileURLWithPath: ".build/pill-\(name).png")
        try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }
}

/// Send clicks to our own test panel. Do not move the cursor or the active app.
@MainActor func livePillChecks(_ app: NSApplication) async {
    let area = NSScreen.main!.visibleFrame
    let field = CGRect(x: area.midX - 100, y: area.midY, width: 200, height: 36)
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let pill = Pill.shared
    pill.prepare()
    var cancelled = 0
    var retries = 0
    var searches = 0
    let start = ContinuousClock.now
    pill.fetching(near: field) { cancelled += 1 }
    print("Pill first show", start.duration(to: .now))
    guard let panel = app.windows.compactMap({$0 as? PillPanel}).first(where: { $0.isVisible }),
          let host = panel.contentView as? NSHostingView<PillView> else {
        check("visible status pill", false)
        pill.hide()
        return
    }
    func checkPosition(_ state: String) {
        check("bottom center " + state, abs(panel.frame.midX - area.midX) <= 1 &&
              (0...60).contains(panel.frame.minY - area.minY) && !panel.frame.intersects(field))
        check("inactive panel " + state, !panel.canBecomeKey && !panel.canBecomeMain && !panel.isKeyWindow &&
              NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        check("no search popup " + state, !app.windows.contains { $0 is AccountPanel && $0.isVisible })
        check("stable status " + state, panel.isVisible && panel.alphaValue > 0.95 && host.rootView.model.text == state)
    }
    func click(distanceFromRight distance: CGFloat) {
        let point = CGPoint(x: panel.frame.width - distance, y: panel.frame.height / 2)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
    }
    try? await Task.sleep(for: .milliseconds(260))
    checkPosition("Fetching")
    let firstEscape = host.rootView.model.escape
    check("visible escape action", firstEscape != nil)
    let stale = UUID()
    pill.show("Old offer", .info, seconds: 0.04, offerID: stale)
    pill.notFound(near: field, retry: { retries += 1; pill.fetching(near: field) { cancelled += 1 } },
                  search: { searches += 1 })
    firstEscape?()
    pill.hide(offerID: stale)
    try? await Task.sleep(for: .milliseconds(260))
    checkPosition("Not found")
    check("late offer leaves retry in place", !Grabber.shared.canShowOffer && pill.awaitingRetry)
    check("previous dismissal no longer applies", cancelled == 0)
    // The center of Retry follows the right edge, search button and Esc key.
    click(distanceFromRight: 156)
    try? await Task.sleep(for: .milliseconds(270))
    check("one click retries", retries == 1 && searches == 0)
    checkPosition("Fetching")
    check("background contracts after retry", panel.frame.width < 225 && pill.isFetching)
    pill.notFound(near: field, retry: { retries += 1 }, search: { searches += 1 })
    try? await Task.sleep(for: .milliseconds(260))
    click(distanceFromRight: 87)
    try? await Task.sleep(for: .milliseconds(180))
    check("one click searches", retries == 1 && searches == 1 && !panel.isVisible)
    check("status released after manual search", !pill.awaitingRetry && !pill.isFetching)
    pill.fetching(near: field) { cancelled += 1 }
    try? await Task.sleep(for: .milliseconds(250))
    click(distanceFromRight: 47)
    try? await Task.sleep(for: .milliseconds(180))
    check("clicking Esc dismisses", !panel.isVisible && cancelled == 1)
    pill.show("Code filled", .done, seconds: 0.42, near: field)
    try? await Task.sleep(for: .milliseconds(220))
    checkPosition("Code filled")
    check("success passes clicks through", panel.ignoresMouseEvents)
    try? await Task.sleep(for: .milliseconds(410))
    check("success disappears", !panel.isVisible)
    pill.noField(near: field)
    try? await Task.sleep(for: .milliseconds(210))
    checkPosition("No code field here")
    check("hint offers only dismissal", host.rootView.model.escape != nil && host.rootView.model.buttons.isEmpty &&
          !pill.isFetching && !pill.awaitingRetry)
    try? await Task.sleep(for: .milliseconds(2080))
    check("hint disappears without interaction", !panel.isVisible && !pill.belongsToPage)
    pill.hide()
}
