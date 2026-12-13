import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Clipboard and keystrokes.
enum Paste {
    private static var clearTimer: Timer?

    /// Puts the code on the clipboard, marked so clipboard managers skip it
    /// (nspasteboard.org's concealed/transient types), and wipes it after a
    /// minute unless something else was copied meanwhile.
    static func copy(_ code: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(code, forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let mark = pb.changeCount
        onClipboard = (code, mark)
        clearTimer?.invalidate()
        clearTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { _ in
            if pb.changeCount == mark { pb.clearContents() }
            onClipboard = nil
        }
    }

    /// The code we last put on the clipboard, and the clipboard's count then.
    private static var onClipboard: (code: String, mark: Int)?
    private static var pasteMonitor: Any?

    /// Notices when you press ⌘V yourself while one of our codes is on the
    /// clipboard, and marks that code used: the next shortcut press is then
    /// for the next step (say, Authenticator after the email code).
    /// Needs Accessibility; call again once it's granted.
    static func watchPastes() {
        guard pasteMonitor == nil, canType else { return }
        pasteMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == UInt16(kVK_ANSI_V),
                  event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                  let copied = onClipboard,
                  NSPasteboard.general.changeCount == copied.mark else { return }
            DispatchQueue.main.async {
                CodeStore.shared.markUsed(copied.code)
            }
        }
        Log.write("watching ⌘V")
    }

    static func clearOwned() {
        if let copied = onClipboard, NSPasteboard.general.changeCount == copied.mark {
            NSPasteboard.general.clearContents()
        }
        onClipboard = nil
        clearTimer?.invalidate()
    }

    static var canType: Bool { AXIsProcessTrusted() }

    /// Asks for Accessibility (opens the prompt / System Settings).
    static func requestAccess() {
        guard !canType else { return }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        guard !canType, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Copies the code and presses ⌘V for you. Waits for the shortcut's own
    /// keys to be let go first, or the app would see ⌥⌘V.
    static func paste(_ code: String, into context: FrontContext) async -> Bool {
        guard canType else { copy(code); return false }
        for _ in 0..<40 {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            if flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty { break }
            do { try await Task.sleep(nanoseconds: 25_000_000) } catch { return false }
        }
        if Task.isCancelled { return false }
        guard CGEventSource.flagsState(.combinedSessionState).intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty,
              context.stillFocused() else { copy(code); return false }
        copy(code)
        if Task.isCancelled { return false }
        let source = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        guard down != nil, up != nil else { return false }
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        return true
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

    var action: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    var current: Choice {
        let label = UserDefaults.standard.string(forKey: "hotkey") ?? Self.choices[0].label
        return Self.choices.first { $0.label == label } ?? Self.choices[0]
    }

    func register(_ choice: Choice? = nil) {
        let choice = choice ?? current
        UserDefaults.standard.set(choice.label, forKey: "hotkey")
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { Hotkey.shared.action?() }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x434F4445), id: 1)   // "CODE"
        let status = RegisterEventHotKey(choice.keyCode, choice.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        registered = status == noErr
        Log.write("shortcut \(choice.label): " + (registered ? "registered" : "FAILED (\(status)), another app has it"))
    }

    /// False when macOS refused the shortcut (another app already has it).
    private(set) var registered = false
}
