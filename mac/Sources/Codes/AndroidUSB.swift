import Foundation
import CryptoKit
import SystemConfiguration

struct AndroidUSB {
    struct Device: Equatable {
        let id: String
        let name: String
    }
    enum Phase: Equatable {
        case idle, scanning, missing, unauthorized, offline, multiple
        case found(Device), installing, approval, confirm(String), success, error(String)
    }

    var adb = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/adb").path
    var apk = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/CodesShare.apk").path
    var available: Bool {
        FileManager.default.isExecutableFile(atPath: adb) && FileManager.default.fileExists(atPath: apk)
    }
    // Integration tests explicitly target their own emulator transport.
    var testEmulator: String?
    var macPort: UInt16 = 47853

    static func parse(_ output: String, emulator: String? = nil) -> Phase {
        let rows = output.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .filter { row in
                guard row.count >= 2, row[0] != "List", row[0] != "*" else { return false }
                if let emulator { return row[0] == emulator }
                return !row[0].hasPrefix("emulator-") && !row[0].contains(":") && !row[0].contains("._adb")
            }
        guard let row = rows.first else { return .missing }
        guard rows.count == 1 else { return .multiple }
        if row[1] == "unauthorized" { return .unauthorized }
        guard row[1] == "device", let field = row.first(where: { $0.hasPrefix("transport_id:") }),
              let id = UInt32(field.dropFirst(13)) else { return .offline }
        let name = row.first(where: { $0.hasPrefix("model:") }).map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: " ") }
        return .found(Device(id: String(id), name: name ?? "Android phone"))
    }

    func scan() async -> Phase {
        guard available else { return .error("Install Codes Share on your phone and pair over Wi-Fi.") }
        guard let output = await run(["devices","-l"]) else { return .error("USB detection couldn’t start. Reconnect and retry.") }
        return Self.parse(output, emulator: testEmulator)
    }

    func install(_ device: Device) async -> String? {
        guard await scan() == .found(device), !Task.isCancelled else { return "The phone changed. Reconnect it to try again." }
        let target = ["-t",device.id]
        guard let sdk = await run(target + ["shell","getprop","ro.build.version.sdk"]),
              let version = Int(sdk.trimmingCharacters(in: .whitespacesAndNewlines)) else { return "Unlock your phone and reconnect it." }
        guard version >= 31 else { return "Codes Share needs Android 12 or later." }
        // A retry should not reinstall the same app, kill its activity, or
        // require another Android install prompt. Check the exact APK bytes.
        let digest = #"p=$(pm path --user current app.codes.share | sed -n 's/^package://p' | head -1); [ -n "$p" ] && sha256sum "$p" | cut -d' ' -f1"#
        if let installed = await run(target + ["shell",digest], timeout: 4),
           let local = try? Data(contentsOf: URL(fileURLWithPath: apk), options: .mappedIfSafe),
           Self.matchesAPK(local, digest: installed) { return nil }
        guard !Task.isCancelled, let output = await run(target + ["install","--no-incremental","-r",apk], timeout: 75),
              output.contains("Success") else { return "Install didn’t finish. Unlock the phone and check for an install prompt." }
        return nil
    }

    static func matchesAPK(_ apk: Data, digest: String) -> Bool {
        !apk.isEmpty && digest.trimmingCharacters(in: .whitespacesAndNewlines) ==
            SHA256.hash(data: apk).map { String(format: "%02x", $0) }.joined()
    }

    // The mapping belongs to this physical ADB transport and disappears on
    // unplug. Never replace a different mapping or remove someone else's port.
    private static let socket = "tcp:47853"
    static func hasRoute(_ list: String, macPort: UInt16 = 47853) -> Bool {
        list.split(whereSeparator: \.isNewline).contains { line in
            let parts = line.split(whereSeparator: \.isWhitespace)
            return parts.count == 3 && parts[1] == socket && parts[2] == "tcp:\(macPort)"
        }
    }

    func attach(_ device: Device) async -> Bool {
        guard await scan() == .found(device), !Task.isCancelled else { return false }
        let target = ["-t",device.id,"reverse"]
        if let list = await run(target + ["--list"]), Self.hasRoute(list, macPort: macPort) { return true }
        guard !Task.isCancelled,
              await run(target + ["--no-rebind",Self.socket,"tcp:\(macPort)"]) != nil else { return false }
        return true
    }

    func detach(_ device: Device) async {
        let target = ["-t",device.id,"reverse"]
        guard let list = await run(target + ["--list"]), Self.hasRoute(list, macPort: macPort) else { return }
        _ = await run(target + ["--remove",Self.socket])
    }

    func open(_ device: Device, _ pub: Data) async -> String? {
        let mac = Self.publicText(pub)
        // The isolated USB fixture must never race a connection to a real
        // installation on the host's default port.
        guard let host = testEmulator == nil ? Self.hostname : "Codes-USB-Fixture" else {
            return "Check the local hostname in Mac Sharing settings."
        }
        let ip = testEmulator == nil ? Self.localIP() : "127.0.0.1"
        // A retry must get the fresh temporary key even if setup is already open.
        let args = ["-t",device.id,"shell","am","start","-W","-f","0x10008000","-n","app.codes.share/.UsbSetup",
                    "-a","app.codes.share.PAIR","--es","host",host + ".local","--es","ip",ip,"--es","mac",mac,
                    "--ez","usb","true"]
        guard let result = await run(args, timeout: 15), result.contains("Status: ok") else {
            return "Can’t open Codes Share. Unlock your phone and try again."
        }
        return nil
    }

    static var hostname: String? {
        guard let host = SCDynamicStoreCopyLocalHostName(nil) as String?,
              host.range(of: "^[a-zA-Z0-9-]{1,63}$", options: .regularExpression) != nil else { return nil }
        return host
    }

    static func publicText(_ pub: Data) -> String {
        pub.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func localIP() -> String {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0 else { return "127.0.0.1" }
        defer { freeifaddrs(addresses) }
        var entry = addresses
        while let current = entry {
            let item = current.pointee
            entry = item.ifa_next
            guard String(cString: item.ifa_name).hasPrefix("en"),
                  let sa = item.ifa_addr, sa.pointee.sa_family == AF_INET else { continue }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: buf)
                if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") { return ip }
            }
        }
        return "127.0.0.1"
    }

    func run(_ args: [String], timeout: Double = 8) async -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: adb)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        return await withTaskCancellationHandler(operation: {
            guard !Task.isCancelled else { return nil }
            return await background {
                do { try p.run() } catch { return nil }
                let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now()+timeout, execute: timer)
                defer { timer.cancel() }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                guard p.terminationStatus == 0 else { return nil }
                return String(data: data, encoding: .utf8)
            }
        }, onCancel: { if p.isRunning { p.terminate() } })
    }
}
