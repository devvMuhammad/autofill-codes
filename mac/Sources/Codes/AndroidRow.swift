import SwiftUI

@MainActor struct AndroidRow: View {
    @ObservedObject var share: ShareLink
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "smartphone").font(.system(size: 17)).foregroundStyle(Color.accentColor).frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Android").font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if share.phase == .idle {
                    if share.paired {
                        if share.problem != nil { Button("Retry") { share.start() } }
                        Toggle("Receive from Android", isOn: Binding(get: { !share.paused }, set: { share.pause(!$0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        Menu {
                            Button("Replace phone…") { share.begin() }
                            Button("Forget phone…", role: .destructive) { removing = true }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Manage phone")
                    } else { Button("Connect") { share.begin() }.accessibilityLabel("Connect Android") }
                }
            }
            if share.phase != .idle {
                HStack(spacing: 8) {
                    switch share.phase {
                    case .scanning, .installing, .approval, .unauthorized, .missing, .offline, .multiple:
                        ProgressView().controlSize(.small)
                    case .confirm(let fingerprint):
                        Text(fingerprint).font(.title3.monospaced().bold()).textSelection(.disabled)
                    case .success: Label("Paired", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    default: EmptyView()
                    }
                    Spacer()
                    Button(share.phase == .success ? "Done" : "Cancel") { share.cancelSetup() }
                    switch share.phase {
                    case .found: Button("Install Codes Share") { share.install() }.buttonStyle(.borderedProminent)
                    case .confirm: Button("They match") { share.acceptMatch() }.buttonStyle(.borderedProminent)
                    case .error: Button("Retry") { share.begin() }
                    default: EmptyView()
                    }
                }.padding(.leading,32)
            }
        }
        .alert("Forget this phone?", isPresented: $removing) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) { share.forget() }
        } message: { Text("Codes will stop receiving shared codes. You’ll need USB to pair it again.") }
    }

    private var detail: String {
        switch share.phase {
        case .idle:
            if let problem = share.problem { return problem }
            if share.paused && share.paired { return "Sharing paused. Your pairing is saved." }
            if share.paired && !share.listening { return "Starting Wi-Fi sharing…" }
            if share.paired { return share.tested ? "Connection tested. Ready to receive." : "Paired. Select digits on Android and share to Codes Share over Wi-Fi." }
            return "Share selected codes from your phone."
        case .scanning: return "Checking USB…"
        case .missing: return "Use a USB data cable and the same Wi-Fi. On Android 12+, turn on USB debugging in Developer options."
        case .unauthorized: return "Unlock your phone and approve USB debugging for this Mac. Only approve a Mac you trust."
        case .offline: return "Unlock your phone. If it stays offline, reconnect the cable."
        case .multiple: return "Leave only the phone you want to pair connected by USB."
        case .found(let device): return "Found \(device.name). Install the sharing app and keep both devices on the same Wi-Fi."
        case .installing: return "Installing Codes Share… Check your phone for approval."
        case .approval: return "Tap Connect in Codes Share on your phone. Keep both devices on the same Wi-Fi."
        case .confirm: return share.paired ? "Match the letters and digits on your phone to replace the current Codes Share pairing." : "Do the letters and digits match your phone?"
        case .error(let message): return message
        case .success: return "You can unplug and turn off USB debugging. Select digits on your phone and share to Codes Share."
        }
    }
}
