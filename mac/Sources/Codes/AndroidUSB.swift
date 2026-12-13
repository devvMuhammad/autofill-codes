import Foundation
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
    // Integration tests explicitly target their own emulator transport.
    var testEmulator: String?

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
        guard FileManager.default.isExecutableFile(atPath: adb), FileManager.default.fileExists(atPath: apk) else {
            return .error("This build is missing Android setup tools.")
        }
        guard let output = await run(["devices","-l"]) else { return .error("USB detection couldn’t start. Reconnect and retry.") }
        return Self.parse(output, emulator: testEmulator)
    }

    func install(_ device: Device) async -> String? {
        guard await scan() == .found(device), !Task.isCancelled else { return "The phone changed. Reconnect it to try again." }
        let target = ["-t",device.id]
        guard let sdk = await run(target + ["shell","getprop","ro.build.version.sdk"]),
              let version = Int(sdk.trimmingCharacters(in: .whitespacesAndNewlines)) else { return "Unlock your phone and reconnect it." }
        guard version >= 31 else { return "Codes Share needs Android 12 or later." }
        guard !Task.isCancelled, let output = await run(target + ["install","-r",apk], timeout: 75),
              output.contains("Success") else { return "Install didn’t finish. Unlock the phone and check for an install prompt." }
        return nil
    }

    func open(_ device: Device, _ pub: Data) async -> String? {
        let mac = pub.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard let host = SCDynamicStoreCopyLocalHostName(nil) as String?,
              host.range(of: "^[a-zA-Z0-9-]{1,63}$", options: .regularExpression) != nil else {
            return "Check the local hostname in Mac Sharing settings."
        }
        let ip = testEmulator == nil ? Self.localIP() : "10.0.2.2"
        let args = ["-t",device.id,"shell","am","start","-W","-n","app.codes.share/.UsbSetup",
                    "-a","app.codes.share.PAIR","--es","host",host + ".local","--es","ip",ip,"--es","mac",mac]
        guard let result = await run(args, timeout: 15), result.contains("Status: ok") else {
            return "Can’t open Codes Share. Unlock your phone and try again."
        }
        return nil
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
