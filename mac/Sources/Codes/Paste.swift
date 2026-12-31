import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Clipboard and keystrokes.
enum Paste {
    private static var clearTimer: Timer?

    /// Puts the code on the clipboard, marked so clipboard managers skip it
    /// (nspasteboard.org's concealed/transient types), and wipes it after a
    /// minute unless something else was copied meanwhile.
    @discardableResult
    static func copy(_ code: String, watchForUse id: UUID? = nil, board pb: NSPasteboard = .general,
                     expires: Date = .distantFuture) -> Bool {
        let duration = min(60, expires.timeIntervalSinceNow)
        let item = NSPasteboardItem()
        guard duration > 0,
              item.setString("", forType: .init("org.nspasteboard.ConcealedType")),
              item.setString("", forType: .init("org.nspasteboard.TransientType")),
              item.setString(code, forType: .string) else { return false }
        // Publish the privacy flags and digits together in one pasteboard item.
        pb.prepareForNewContents(with: .currentHostOnly)
        guard pb.writeObjects([item]) else { return false }
        let mark = pb.changeCount
        stopWatching()
        onClipboard = (code, mark, pb)
        if let id { watchPastes(id) }
        clearTimer?.invalidate()
        let timer = Timer(timeInterval: duration, repeats: false) { _ in
            if pb.changeCount == mark { pb.clearContents() }
            stopWatching()
            onClipboard = nil
        }
        clearTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    /// The code we last put on the clipboard, and the clipboard's count then.
    private static var onClipboard: (code: String, mark: Int, board: NSPasteboard)?
    private static var pasteMonitor: Any?

    static func owns(_ code: String, board: NSPasteboard = .general) -> Bool {
        guard let item = onClipboard else { return false }
        return item.code == code && item.board.name == board.name && board.changeCount == item.mark
    }

    /// Notices when you press ⌘V yourself while one of our codes is on the
    /// clipboard, and marks that code used: the next shortcut press is then
    /// for the next step (say, Authenticator after the email code).
    /// Only listen while an opt-in automatic copy is on the clipboard.
    private static func watchPastes(_ id: UUID) {
        guard pasteMonitor == nil, accessGranted else { return }
        pasteMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == UInt16(kVK_ANSI_V),
                  event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                  let copied = onClipboard,
                  copied.board.changeCount == copied.mark else { return }
            DispatchQueue.main.async {
                CodeStore.shared.markUsed(copied.code, id: id)
                stopWatching()
            }
        }
    }

    private static func stopWatching() {
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
        pasteMonitor = nil
    }

    static func clearOwned() {
        stopWatching()
        if let copied = onClipboard, copied.board.changeCount == copied.mark {
            copied.board.clearContents()
        }
        onClipboard = nil
        clearTimer?.invalidate()
    }

    // Permission belongs to macOS. The preference is independent so opting
    // out never requires the user to revoke and re-grant Accessibility.
    static var accessGranted: Bool { AXIsProcessTrusted() }
    static func automaticEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: "automaticPaste") as? Bool ?? true
    }
    static var canType: Bool { automaticEnabled() && accessGranted }

    /// Asks for Accessibility (opens the prompt / System Settings).
    static func requestAccess() {
        guard !accessGranted else { return }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        guard !accessGranted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    enum Result { case pasted, copied, changed, interrupted, unconfirmed, rejected, occupied, expired, unavailable, held }

    /// Ask for counts only. Never fetch the user's text, including for verification.
    private static func count(_ field: AXUIElement) -> Int? {
        guard let value = FieldGeometry.attribute(field, kAXNumberOfCharactersAttribute) as? Int,
              value >= 0 else { return nil }
        return value
    }

    /// A suggestion never replaces a partial entry or a selection. Unknown
    /// counts are safe to skip here, since the shortcut remains available.
    @MainActor static func emptyForSuggestion(_ ctx: FrontContext) -> Bool {
        guard canType, ctx.hasCodeField, ctx.anchor != nil, let field = ctx.field,
              ctx.stillFocused() else { return false }
        return ctx.cells.isEmpty ? count(field) == 0 : ctx.cells.allSatisfy { count($0) == 0 }
    }

    private static func selection(_ field: AXUIElement) -> CFRange? {
        var range = CFRange()
        guard let value = FieldGeometry.attribute(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private static let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
    private static var keysReleased: Bool {
        CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty
    }
    private static let digitKeys = [kVK_ANSI_0,kVK_ANSI_1,kVK_ANSI_2,kVK_ANSI_3,kVK_ANSI_4,
                                    kVK_ANSI_5,kVK_ANSI_6,kVK_ANSI_7,kVK_ANSI_8,kVK_ANSI_9]

    private static let letterKeys = [
        kVK_ANSI_A,kVK_ANSI_B,kVK_ANSI_C,kVK_ANSI_D,kVK_ANSI_E,kVK_ANSI_F,kVK_ANSI_G,
        kVK_ANSI_H,kVK_ANSI_I,kVK_ANSI_J,kVK_ANSI_K,kVK_ANSI_L,kVK_ANSI_M,kVK_ANSI_N,
        kVK_ANSI_O,kVK_ANSI_P,kVK_ANSI_Q,kVK_ANSI_R,kVK_ANSI_S,kVK_ANSI_T,kVK_ANSI_U,
        kVK_ANSI_V,kVK_ANSI_W,kVK_ANSI_X,kVK_ANSI_Y,kVK_ANSI_Z
    ]

    private static func typeCharacter(_ byte: UInt8, pid: pid_t) -> Bool {
        let virtualKey: Int
        switch byte {
        case 48...57: virtualKey = digitKeys[Int(byte - 48)]
        case 65...90: virtualKey = letterKeys[Int(byte - 65)]
        case 97...122: virtualKey = letterKeys[Int(byte - 97)]
        case 45: virtualKey = kVK_ANSI_Minus
        default: return false
        }
        return key(virtualKey, pid: pid, flags: (65...90).contains(byte) ? .maskShift : [], character: byte)
    }

    /// Post only to the process that owned the original field. Never send Return or Tab.
    private static func key(_ key: Int, pid: pid_t, flags: CGEventFlags = [], character: UInt8? = nil) -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false) else { return false }
        if let character {
            var value = UniChar(character)
            down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &value)
            up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &value)
        }
        down.flags = flags
        up.flags = flags
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    /// The common case is a single native paste. A split field can be either one
    /// invisible input (same path) or real sibling inputs with auto-advance.
    @MainActor static func paste(_ token: String, into context: FrontContext, copyOnly: Bool = false,
                                 board: NSPasteboard = .general, expires: Date = .distantFuture) async -> Result {
        guard !Task.isCancelled else { return .changed }
        guard expires > Date() else { return .expired }
        guard copyOnly || context.hasCodeField else { return .changed }
        guard CodeToken.valid(token) else { return .unavailable }
        func manual() -> Result { copy(token, board: board, expires: expires) ? .copied : .unavailable }
        guard !copyOnly, canType, let field = context.field,
              let code = context.prompt.valueForField(token) else { return manual() }
        for _ in 0..<90 {
            if keysReleased { break }
            do { try await Task.sleep(nanoseconds: 10_000_000) } catch { return .changed }
        }
        guard !Task.isCancelled, context.stillFocused() else { return .changed }
        guard expires > Date() else { return .expired }
        guard keysReleased else { return .held }
        if !context.cells.isEmpty {
            guard context.cells.count == code.utf8.count else { return manual() }
            let counts = await background { context.cells.map(count) }
            guard !Task.isCancelled else { return .changed }
            if counts.contains(where: { ($0 ?? 0) > 0 }) { return .occupied }
            if !CFEqual(field, context.cells[0]) {
                // Starting on another cell is safe only when every box is still empty.
                guard counts.allSatisfy({ $0 == 0 }),
                      context.stillFocused(),
                      FieldGeometry.focus(context.cells[0]),
                      await context.focusedCell() == 0 else {
                    return .interrupted
                }
            }
            return await typeCells(Array(code.utf8), into: context, expires: expires)
        }
        let before = await background { count(field) }
        guard !Task.isCancelled, context.stillFocused(), keysReleased else { return .changed }
        if let before, before > 0 {
            guard let selected = selection(field), selected.location == 0, selected.length == before else { return .occupied }
        }
        guard expires > Date() else { return .expired }
        guard copy(code, board: board, expires: expires) else { return .unavailable }
        guard context.stillFocused(), keysReleased, owns(code, board: board) else { return .changed }
        guard key(kVK_ANSI_V, pid: context.pid, flags: .maskCommand) else { return .copied }
        let result = await receipt(field, before: before, expected: code.utf8.count, in: context)
        // Some forms ignore paste. Retry once by typing only when the very
        // same verification field has stayed empty and no new copy intervened.
        guard result == .rejected, before == 0, context.prompt.isVerification,
              !context.prompt.blockedField, owns(code, board: board),
              count(field) == 0 else { return result }
        for (index, byte) in code.utf8.enumerated() {
            guard !Task.isCancelled, keysReleased, expires > Date(), context.stillFocused(),
                  count(field) == index else { return .interrupted }
            guard typeCharacter(byte, pid: context.pid) else { return .interrupted }
            let outcome = await receipt(field, before: index, expected: index + 1, in: context)
            guard outcome == .pasted else { return outcome }
        }
        return .pasted
    }

    /// Posting a key event is not a receipt. A form can ignore or truncate it.
    /// Poll the original element briefly, without delaying the actual paste.
    @MainActor private static func receipt(_ field: AXUIElement, before: Int?, expected: Int,
                                           in context: FrontContext) async -> Result {
        var empty = before == 0
        for delay in [7, 14, 29, 55, 96] {
            do { try await Task.sleep(for: .milliseconds(delay), tolerance: .milliseconds(1)) }
            catch { return .changed }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid else { return .changed }
            guard let length = await background({ count(field) }) else {
                if delay == 7 { empty = false; continue }
                return .unconfirmed
            }
            if length == expected {
                if before != expected { return .pasted }
                // A user-selected code can be replaced by another of the same
                // length. Look for the full selection collapsing to the end.
                if let caret = await background({ selection(field) }),
                   caret.length == 0 && caret.location == expected { return .pasted }
            }
            if length > expected { return .interrupted }
            if length != 0 { empty = false }
        }
        return empty ? .rejected : .unconfirmed
    }

    @MainActor private static func typeCells(_ bytes: [UInt8], into context: FrontContext, expires: Date) async -> Result {
        guard await context.focusedCell() == 0 else { return .interrupted }
        for (index, byte) in bytes.enumerated() {
            if index > 0 {
                var ready = false
                for attempt in 0..<18 {
                    do { try await Task.sleep(for: .milliseconds(attempt == 0 ? 4 : 9), tolerance: .milliseconds(1)) }
                    catch { return .interrupted }
                    guard keysReleased, let current = await context.focusedCell() else { return .interrupted }
                    if current == index { ready = true; break }
                    guard current == index - 1 else { return .interrupted }
                    if attempt == 1, await background({ count(context.cells[current]) }) == 1,
                       await context.focusedCell() == current,
                       FieldGeometry.focus(context.cells[index]),
                       await context.focusedCell() == index {
                        ready = true
                        break
                    }
                }
                guard ready else { return .interrupted }
            }
            guard !Task.isCancelled, keysReleased, expires > Date(),
                  typeCharacter(byte, pid: context.pid) else { return .interrupted }
        }
        guard let last = context.cells.last else { return .interrupted }
        let result = await receipt(last, before: 0, expected: 1, in: context)
        guard result == .pasted else { return result == .rejected ? .interrupted : result }
        let complete = await background { context.cells.dropLast().allSatisfy { count($0) == 1 } }
        return complete ? .pasted : .unconfirmed
    }

}

/// One global shortcut through Carbon's RegisterEventHotKey: no permission
/// needed, and the key press doesn't reach the front app.
final class Hotkey {
    static let shared = Hotkey()

    struct Choice: Equatable {
        let label: String
        let keyCode: UInt32
        let modifiers: UInt32
        var spoken: String {
            label.replacingOccurrences(of: "⌃", with: "Control + ")
                .replacingOccurrences(of: "⌥", with: "Option + ")
                .replacingOccurrences(of: "⌘", with: "Command + ")
        }
    }

    static let choices: [Choice] = [
        Choice(label: "⌥⌘C", keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(optionKey | cmdKey)),
        Choice(label: "⌃⌥⌘C", keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(controlKey | optionKey | cmdKey)),
        Choice(label: "⌥⌘V", keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey | cmdKey)),
        Choice(label: "⌃⌥V", keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey)),
        Choice(label: "⌥V", keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey)),
        Choice(label: "⌥C", keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(optionKey)),
        Choice(label: "⌥Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
    ]

    var action: (() -> Void)? {
        didSet { if action != nil { listen() } }
    }
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    var current: Choice {
        let label = UserDefaults.standard.string(forKey: "hotkey") ?? Self.choices[0].label
        return Self.choices.first { $0.label == label } ?? Self.choices[0]
    }

    private func listen() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID(signature: 0, id: 0)
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x434F4445 else { return OSStatus(eventNotHandledErr) }
            switch id.id {
            case 1: DispatchQueue.main.async { Hotkey.shared.action?() }
            case 2: Hotkey.shared.dismiss?()
            case 3: Hotkey.shared.acceptTab?()
            default: return OSStatus(eventNotHandledErr)
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    // The fallback never becomes key. Register just Escape for its lifetime
    // so the website keeps its caret without receiving the dismissal key.
    private var escape: EventHotKeyRef?
    private weak var owner: AnyObject?
    private var dismiss: (() -> Void)?

    @discardableResult
    func onEscape(_ owner: AnyObject, dismiss: @escaping () -> Void) -> Bool {
        listen()
        if escape == nil {
            let id = EventHotKeyID(signature: 0x434F4445, id: 2)
            guard RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &escape) == noErr
            else { return false }
        }
        self.owner = owner
        self.dismiss = dismiss
        return true
    }

    func releaseEscape(_ owner: AnyObject) {
        guard self.owner === owner else { return }
        if let escape { UnregisterEventHotKey(escape) }
        escape = nil
        self.owner = nil
        dismiss = nil
    }

    private var tab: EventHotKeyRef?
    private weak var tabOwner: AnyObject?
    private var acceptTab: (() -> Void)?

    func onTab(_ owner: AnyObject, accept: @escaping () -> Void) -> Bool {
        listen()
        guard tab == nil else { return false }
        let id = EventHotKeyID(signature: 0x434F4445, id: 3)
        guard RegisterEventHotKey(UInt32(kVK_Tab), 0, id, GetApplicationEventTarget(), 0, &tab) == noErr else { return false }
        tabOwner = owner
        acceptTab = accept
        return true
    }

    func releaseTab(_ owner: AnyObject) {
        guard tabOwner === owner else { return }
        if let tab { UnregisterEventHotKey(tab) }
        tab = nil
        tabOwner = nil
        acceptTab = nil
    }

    // On a fresh install, try only multi-modifier shortcuts. Never reassign
    // a user's saved shortcut on launch, even if a different app owns it.
    static func candidates(preferred: Choice, firstLaunch: Bool) -> [Choice] {
        guard firstLaunch else { return [preferred] }
        return [preferred] + choices.filter { $0 != preferred && $0.modifiers.nonzeroBitCount >= 2 }
    }

    @discardableResult
    func register(_ choice: Choice? = nil) -> Bool {
        let preferred = choice ?? current
        if registered && preferred == current { return true }
        listen()
        let id = EventHotKeyID(signature: OSType(0x434F4445), id: 1)   // "CODE"
        let first = choice == nil && UserDefaults.standard.string(forKey: "hotkey") == nil
        for candidate in Self.candidates(preferred: preferred, firstLaunch: first) {
            var next: EventHotKeyRef?
            guard handler != nil,
                  RegisterEventHotKey(candidate.keyCode, candidate.modifiers, id, GetApplicationEventTarget(), 0, &next) == noErr,
                  let next else { continue }
            if let ref { UnregisterEventHotKey(ref) }
            ref = next
            registered = true
            UserDefaults.standard.set(candidate.label, forKey: "hotkey")
            Log.write("shortcut \(candidate.label): registered")
            return true
        }
        // A failed change keeps the working shortcut registered.
        Log.write("shortcut \(preferred.label): unavailable")
        return false
    }

    /// False when macOS refused the shortcut (another app already has it).
    private(set) var registered = false
}
