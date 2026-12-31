import SwiftUI

@MainActor struct AndroidRow: View {
    @ObservedObject var share: ShareLink
    @State private var pairingQR = false
    @State private var removing = false
    @State private var authorizingInternet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "smartphone").font(.system(size: 17)).foregroundStyle(CodesBrand.accent).frame(width: 22)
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
                            Button("Pair with QR Code…") { pairingQR = true }
                            Button("Pair over Bluetooth…") { share.beginBluetooth() }
                            Button("Pair over Wi-Fi…") { share.beginWireless() }
                            if share.usb.available { Button("Replace phone by USB…") { share.begin() } }
                            Button("Forget phone…", role: .destructive) { removing = true }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Manage phone")
                    } else {
                        Button("Pair with QR Code") { pairingQR = true }
                            .fixedSize().buttonStyle(.borderedProminent)
                        Menu {
                            Button("Pair over Bluetooth…") { share.beginBluetooth() }
                            Button("Pair over Wi-Fi…") { share.beginWireless() }
                            if share.usb.available { Button("Pair over USB…") { share.begin() } }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Other pairing options")
                    }
                }
            }
            if share.phase != .idle && !pairingQR {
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
        .sheet(isPresented:$pairingQR, onDismiss:{ share.cancelSetup() }) {
            PairingSheet(share:share)
        }
        .alert("Enable internet sharing?", isPresented: $authorizingInternet) {
            Button("Cancel", role: .cancel) {}
            Button("Enable Internet") { share.enableInternet(true) }
        } message: {
            Text("Codes keeps a connection open to a Cloudflare relay while receiving. Your phone may try it alongside local connections. Codes are end-to-end encrypted. The relay can see IP addresses and timing. Finish setup in Codes Share over Bluetooth, Wi-Fi or USB.")
        }
        .alert("Forget this phone?", isPresented: $removing) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) { share.forget() }
        } message: { Text("Codes will stop receiving shared codes. You can pair again in Codes Share.") }
    }

    private var detail: String {
        if pairingQR { return "Pair with Codes Share on Android." }
        switch share.phase {
        case .idle:
            if let problem = share.problem {
                return share.internetStatus == .ready ? "Internet ready. Local Wi-Fi unavailable." : problem
            }
            if share.paused && share.paired { return "Sharing paused. Your pairing is saved." }
            if share.paired && !share.listening && share.internetStatus != .ready { return "Starting Android sharing…" }
            if share.paired {
                if share.internetEnabled && share.internetStatus != .ready {
                    return "Internet · " + share.internetStatus.rawValue
                }
                if share.nearbyEnabled && share.nearbyStatus != .ready {
                    return "Bluetooth · " + share.nearbyStatus.rawValue
                }
                if share.tested, let route = share.lastTest { return "Connection tested over " + route.rawValue + "." }
                if share.internetEnabled { return "Internet ready. Test it in Codes Share → Connections." }
                return share.nearbyEnabled ? "Bluetooth ready. Tap Test connection on your phone." :
                    "Choose SMS, WhatsApp or Telegram in Codes Share."
            }
            return "SMS, WhatsApp and Telegram codes."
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
            if share.wireless { return "Tap Pair over Wi-Fi in Codes Share within 90 seconds. If Wi-Fi blocks discovery, pair with a QR code." }
            return "Keep the USB cable connected and tap Connect in Codes Share on your phone."
        case .confirm: return share.paired ? "Match the letters and digits on your phone to replace the current Codes Share pairing." : "Do the letters and digits match your phone?"
        case .error(let message): return message
        case .success:
            if share.wireless || share.bluetoothPairing { return "Your phone is paired. Choose code sources in Codes Share." }
            if share.updating { return "Codes Share is up to date." }
            if share.reconnectingUSB { return "USB is ready. Tap Test connection in Codes Share to verify your phone." }
            return "Paired over USB. To unplug on restricted Wi-Fi, enable internet sharing here and in Codes Share → Connections."
        }
    }
}

@MainActor struct PairingSheet: View {
    @ObservedObject var share: ShareLink
    @Environment(\.dismiss) private var dismiss

    // This first QR is a public GitHub download, with no pairing secrets.
    // Don't start the short-lived invitation while the phone is installing.
    static let download = (Bundle.main.object(forInfoDictionaryKey: "CodesShareDownload") as? String)
        ?? "https://github.com/devvMuhammad/autofill-codes/releases"
    private static let downloadImage = PairInvite.render(download)

    var body: some View {
        VStack(spacing:16) {
            switch share.phase {
            case .idle:
                Text("Connect your Android phone").font(.title2.bold())
                if let image = Self.downloadImage {
                    VStack(spacing: 8) {
                        Text("1. Get Codes Share").font(.headline)
                        Text("Scan with your phone’s Camera to download the app from GitHub. Requires Android 12+.")
                            .font(.callout).foregroundStyle(.secondary)
                        let side = CGFloat(image.width * 3 / 8)
                        Image(decorative: image, scale: 1).interpolation(.none).resizable()
                            .frame(width: side, height: side)
                            .padding(4).background(.white, in: RoundedRectangle(cornerRadius: 9))
                            .accessibilityLabel("Download Codes Share for Android from GitHub")
                        if let url = URL(string: Self.download) {
                            Link("Download for Android ↗", destination: url).font(.callout)
                        }
                    }.padding(12)
                    .background(CodesBrand.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                }
                VStack(spacing: 5) {
                    Text("2. Open Codes Share").font(.headline)
                    Text("Tap Scan QR code on your phone. Then show the pairing QR below.")
                }
                Text("Pairing enables internet sharing, even on different networks. Codes are end-to-end encrypted. The Cloudflare relay can see IP addresses and timing.")
                    .font(.callout).foregroundStyle(.secondary)
                if share.paired {
                    Text("Your current phone stays paired until you confirm the match.").font(.callout.bold())
                }
            case .approval:
                Text("Scan with Codes Share").font(.title2.bold())
                if let invite = share.invite, let cg = invite.image() {
                    Text("In the app, tap Scan QR code and then Connect. Keep this code private.")
                    Image(decorative:cg,scale:1).interpolation(.none).resizable()
                        .frame(width:CGFloat(cg.width * 3 / 8),height:CGFloat(cg.height * 3 / 8))
                        .background(Color.white).padding(5).background(.white,in:RoundedRectangle(cornerRadius:10))
                        .accessibilityLabel("Temporary Codes Share pairing code")
                    countdown(invite)
                } else {
                    ProgressView().padding()
                    Text("Connecting to the relay…").foregroundStyle(.secondary)
                }
            case .confirm(let fingerprint):
                symbol("lock.shield")
                Text("Check both devices").font(.title2.bold())
                Text(fingerprint).font(.system(size:32,weight:.semibold,design:.monospaced))
                    .textSelection(.disabled).padding().frame(maxWidth:.infinity)
                    .background(Color.accentColor.opacity(0.1),in:RoundedRectangle(cornerRadius:12))
                Text(share.paired ? "Only replace your phone if these characters match the ones on your new phone." :
                    "Only approve this phone if the same characters appear in Codes Share.")
                if let invite = share.invite { countdown(invite) }
            case .success:
                symbol("checkmark.circle.fill")
                Text("Your phone is paired").font(.title2.bold())
                Text("Turn on SMS, WhatsApp or Telegram in Codes Share. Then press \(Hotkey.shared.current.label) in a verification field on this Mac.")
                if share.tested, let route = share.lastTest {
                    Label("Tested over " + route.rawValue, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(CodesBrand.accent)
                } else {
                    Text("Tap Test connection on your phone to check the link.").foregroundStyle(.secondary)
                }
            case .error(let message):
                symbol("exclamationmark.triangle")
                Text("Pairing stopped").font(.title2.bold())
                Text(message)
            default: EmptyView()
            }
            HStack {
                Spacer()
                if share.phase == .success {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { share.cancelSetup(); dismiss() }.keyboardShortcut(.cancelAction)
                    switch share.phase {
                    case .idle, .error:
                        Button("Show pairing QR") { share.beginQR() }.buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    case .confirm:
                        Button("They match") { share.acceptMatch() }.buttonStyle(.borderedProminent)
                    default: EmptyView()
                    }
                }
            }.padding(.top,6)
        }.multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
            .frame(width:334).padding(24)
    }

    private func countdown(_ invite: PairInvite) -> some View {
        TimelineView(.periodic(from:Date(),by:1)) { context in
            Text("Expires in \(max(0,Int(ceil(invite.expires.timeIntervalSince(context.date)))))s")
                .monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName:name).font(.system(size:38)).foregroundStyle(CodesBrand.accent)
    }
}
