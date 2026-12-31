import SwiftUI

@MainActor struct AndroidRow: View {
    @ObservedObject var share: ShareLink
    @State private var removing = false
    @State private var authorizingInternet = false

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
                            Button(share.nearbyEnabled ? "Turn Off Bluetooth" : "Enable Bluetooth…") {
                                share.enableNearby(!share.nearbyEnabled)
                            }
                            Button(share.internetEnabled ? "Turn Off Internet" : "Enable Internet…") {
                                if share.internetEnabled { share.enableInternet(false) }
                                else { authorizingInternet = true }
                            }
                            Divider()
                            if share.usb.available && share.pairedByUSB && !share.paused {
                                Button("Reconnect USB…") { share.begin(reconnectUSB: true) }
                            }
                            if share.usb.available { Button("Update Codes Share…") { share.begin(update: true) } }
                            Button("Pair over Bluetooth…") { share.beginBluetooth() }
                            Button("Pair over Wi-Fi…") { share.beginWireless() }
                            if share.usb.available { Button("Replace phone by USB…") { share.begin() } }
                            Button("Forget phone…", role: .destructive) { removing = true }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Manage phone")
                    } else {
                        Button("Pair over Bluetooth") { share.beginBluetooth() }
                            .fixedSize().buttonStyle(.borderedProminent)
                        Menu {
                            Button("Pair over Wi-Fi…") { share.beginWireless() }
                            if share.usb.available { Button("Pair over USB…") { share.begin() } }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Other pairing options")
                    }
                }
            }
            if share.phase != .idle {
                HStack(spacing: 8) {
                    switch share.phase {
                    case .scanning, .installing, .approval, .unauthorized, .missing, .offline, .multiple:
                        ProgressView().controlSize(.small)
                    case .confirm(let fingerprint):
                        Text(fingerprint).font(.title3.monospaced().bold()).textSelection(.disabled)
                    case .success: Label(share.reconnectingUSB ? "USB ready" : share.updating ? "Updated" : "Paired", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    default: EmptyView()
                    }
                    Spacer()
                    Button(share.phase == .success ? "Done" : "Cancel") { share.cancelSetup() }
                    switch share.phase {
                    case .found: Button(share.reconnectingUSB ? "Reconnect USB" : share.updating ? "Update Codes Share" : "Install & Pair") { share.install() }.buttonStyle(.borderedProminent)
                    case .confirm: Button("They match") { share.acceptMatch() }.buttonStyle(.borderedProminent)
                    case .error: Button("Retry") {
                        if share.bluetoothPairing { share.beginBluetooth() }
                        else if share.wireless { share.beginWireless() }
                        else { share.begin(update: share.updating, reconnectUSB: share.reconnectingUSB) }
                    }
                    default: EmptyView()
                    }
                }.padding(.leading,32)
            }
        }
        .alert("Enable internet fallback?", isPresented: $authorizingInternet) {
            Button("Cancel", role: .cancel) {}
            Button("Enable Internet") { share.enableInternet(true) }
        } message: {
            Text("Codes keeps an internet connection open while receiving. If a direct connection fails, an iroh relay can carry encrypted traffic and see connection metadata such as IP addresses. Finish setup in Codes Share over Bluetooth, Wi-Fi or USB.")
        }
        .alert("Forget this phone?", isPresented: $removing) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) { share.forget() }
        } message: { Text("Codes will stop receiving shared codes. You can pair again in Codes Share.") }
    }

    private var detail: String {
        switch share.phase {
        case .idle:
            if let problem = share.problem { return problem }
            if share.paused && share.paired { return "Sharing paused. Your pairing is saved." }
            if share.paired && !share.listening { return "Starting Android sharing…" }
            if share.paired {
                if share.internetEnabled && share.internetStatus != .ready {
                    return "Internet · " + share.internetStatus.rawValue
                }
                if share.nearbyEnabled && share.nearbyStatus != .ready {
                    return "Bluetooth · " + share.nearbyStatus.rawValue
                }
                if share.tested, let route = share.lastTest { return "Connection tested over " + route.rawValue + "." }
                if share.internetEnabled { return "Internet ready. Enable it in Codes Share → Connections." }
                return share.nearbyEnabled ? "Bluetooth ready. Tap Test connection on your phone." :
                    "Choose SMS, WhatsApp or Telegram in Codes Share."
            }
            return share.usb.available ? "SMS, WhatsApp and Telegram codes." :
                "Install CodesShare.apk on Android 12+ for SMS, WhatsApp and Telegram codes."
        case .scanning: return "Checking USB…"
        case .missing: return "Connect your phone with a USB data cable. On Android 12+, enable USB debugging in Developer options."
        case .unauthorized: return "Unlock your phone and approve USB debugging for this Mac. Only approve a Mac you trust."
        case .offline: return "Unlock your phone. If it stays offline, reconnect the cable."
        case .multiple: return "Leave only the phone you want to pair connected by USB."
        case .found(let device):
            if share.updating { return "Update \(device.name) only if it’s your paired phone." }
            if share.reconnectingUSB { return "Reconnect \(device.name) only if it’s your paired phone." }
            return "Found \(device.name). Install Codes Share and pair over the cable. Wi-Fi is optional."
        case .installing: return share.reconnectingUSB ? "Connecting over USB…" : "Installing Codes Share… Check your phone for approval."
        case .approval:
            if share.bluetoothPairing {
                if share.nearbyStatus != .ready { return "Bluetooth · " + share.nearbyStatus.rawValue }
                return "Open Codes Share and tap Pair over Bluetooth within 90 seconds. Keep your phone nearby."
            }
            if share.wireless { return "Tap Pair over Wi-Fi in Codes Share within 90 seconds. If Wi-Fi blocks discovery, pair over Bluetooth." }
            return "Keep the USB cable connected and tap Connect in Codes Share on your phone."
        case .confirm: return share.paired ? "Match the letters and digits on your phone to replace the current Codes Share pairing." : "Do the letters and digits match your phone?"
        case .error(let message): return message
        case .success:
            if share.wireless || share.bluetoothPairing { return "Your phone is paired. Choose code sources in Codes Share." }
            if share.updating { return "Codes Share is up to date." }
            if share.reconnectingUSB { return "USB is ready. Tap Test connection in Codes Share to verify your phone." }
            return "Paired over USB. To unplug on restricted Wi-Fi, enable Bluetooth here and in Codes Share → Connections."
        }
    }
}
