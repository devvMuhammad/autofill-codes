import AppKit
import Security
import UniformTypeIdentifiers

/// A local update, initiated by the user. Verify the staged copy against the
/// installed app's signing requirement before swapping bundles on the same disk.
enum AppInstaller {
    enum Failure: String, Error {
        case unsigned = "Choose a signed copy of Codes."
        case mismatch = "This update has a different signing identity."
        case version = "Choose a newer version of Codes."
        case location = "The app folder must be writable and on the same disk as your home folder."
        case alreadyRunning = "Quit the other copy of Codes and open this one again."
    }

    struct Receipt {
        let version: String
        let backup: URL?
    }

    enum Launch { case start, openInstalled, offerUpdate }

    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let installed = home.appendingPathComponent("Applications/Codes.app")
    static let systemApp = URL(fileURLWithPath: "/Applications/Codes.app")
    static let backups = home.appendingPathComponent("Library/Application Support/Codes/Backups")
    private static let identifier = "com.codes.mac"
    private static let checkFlags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSCheckAllArchitectures | kSecCSStrictValidate)

    static func version(at bundle: URL) throws -> String {
        let data = try Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String:Any],
              info["CFBundleIdentifier"] as? String == identifier, info["CFBundleExecutable"] as? String == "Codes",
              let value = info["CFBundleShortVersionString"] as? String, components(value) != nil else { throw Failure.unsigned }
        return value
    }

    private static func components(_ value: String) -> [Int]? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ (1...8).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return parts.compactMap { Int($0) }
    }

    static func newer(_ candidate: String, than current: String) -> Bool {
        guard let a = components(candidate), let b = components(current) else { return false }
        return b.lexicographicallyPrecedes(a)
    }

    // macOS may still report a temporary bundle path after the handoff.
    // Only redirect once, after verifying both signatures in offerInstall.
    static func launch(_ source: String, installed: String, afterInstall: Bool) throws -> Launch {
        if afterInstall {
            guard source == installed else { throw Failure.version }
            return .start
        }
        return newer(source, than: installed) ? .offerUpdate : .openInstalled
    }

    /// Downloads can be launched from a randomized App Translocation path.
    /// Choose a stable home before registering shortcuts or asking for access.
    static func installTarget(for source: URL, userApp: URL = installed, sharedApp: URL = systemApp) -> URL? {
        let files = FileManager.default
        let location = source.resolvingSymlinksInPath().standardizedFileURL
        for app in [userApp, sharedApp] {
            let folder = app.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            if location.path.hasPrefix(folder.path + "/") { return nil }
        }
        return [userApp, sharedApp].first { files.fileExists(atPath: $0.path) } ?? userApp
    }

    private static func checkUpdate(_ incoming: URL, against current: URL) throws -> SecRequirement {
        var requirement: SecRequirement?
        let code = try validated(current)
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
              let requirement else { throw Failure.unsigned }
        _ = try validated(incoming, requirement: requirement)
        return requirement
    }

    private static func validated(_ url: URL, requirement: SecRequirement? = nil) throws -> SecStaticCode {
        var handle: SecStaticCode?
        var info: CFDictionary?
        guard url.pathExtension == "app",
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              SecStaticCodeCreateWithPath(url as CFURL, [], &handle) == errSecSuccess, let handle,
              SecStaticCodeCheckValidity(handle, checkFlags, requirement) == errSecSuccess,
              SecCodeCopySigningInformation(handle, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String:Any], info[kSecCodeInfoIdentifier as String] as? String == identifier,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else {
            throw requirement == nil ? Failure.unsigned : Failure.mismatch
        }
        return handle
    }

    @discardableResult
    static func install(_ incoming: URL, to app: URL, backups root: URL) throws -> Receipt {
        let files = FileManager.default
        let folder = app.deletingLastPathComponent()
        guard app.lastPathComponent == "Codes.app", app.standardizedFileURL != incoming.standardizedFileURL else { throw Failure.location }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var requirement: SecRequirement?
        let current: String?
        if files.fileExists(atPath: app.path) {
            requirement = try checkUpdate(incoming, against: app)
            current = try version(at: app)
        } else {
            _ = try validated(incoming)
            current = nil
        }
        let version = try version(at: incoming)
        if let current, !newer(version, than: current) { throw Failure.version }
        let staging = root.appendingPathComponent((current ?? "Install") + "." + UUID().uuidString)
        try files.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let copy = staging.appendingPathComponent("Codes.app")
        var swapped = false
        defer { if !swapped { try? files.removeItem(at: staging) } }
        try files.copyItem(at: incoming, to: copy)
        _ = try validated(copy, requirement: requirement)
        guard try self.version(at: copy) == version else { throw Failure.mismatch }
        if current == nil {
            try files.moveItem(at: copy, to: app)
            return Receipt(version: version, backup: nil)
        }
        guard renamex_np(app.path, copy.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.location }
        swapped = true
        let backup = staging.appendingPathComponent("Codes.backup")
        do { try files.moveItem(at: copy, to: backup) }
        catch { return Receipt(version: version, backup: copy) }
        return Receipt(version: version, backup: backup)
    }

    static func description(_ error: Error) -> String {
        (error as? Failure)?.rawValue ?? "Couldn’t install Codes. Check disk space and folder permissions."
    }

    /// Returns true if the launch is handed off or cancelled. A first install
    /// is a copy, never a move or deletion of the user's download.
    @MainActor static func offerInstall(running: NSRunningApplication?) -> Bool {
        let source = Bundle.main.bundleURL
        guard source.pathExtension == "app", Bundle.main.bundleIdentifier == identifier,
              let target = installTarget(for: source) else { return false }
        let updating = FileManager.default.fileExists(atPath: target.path)
        NSApp.activate(ignoringOtherApps: true)
        do {
            let version = try self.version(at: source)
            if updating {
                _ = try checkUpdate(source, against: target)
                switch try launch(version, installed: self.version(at: target),
                                  afterInstall: CommandLine.arguments.contains("--after-install")) {
                case .start: return false
                case .offerUpdate: break
                case .openInstalled:
                    if running != nil { return false }
                    try restart(at: target)
                    return true
                }
            }
            if let running {
                guard let other = running.bundleURL else { throw Failure.alreadyRunning }
                _ = try checkUpdate(source, against: other)
                if try newer(self.version(at: other), than: version) { throw Failure.version }
            }
            let alert = NSAlert()
            alert.icon = CodesBrand.artwork
            alert.messageText = updating ? "Update Codes to \(version)?" : "Install Codes in Applications?"
            alert.informativeText = updating
                ? "Codes will keep a backup and reopen with your accounts, shortcut and phone pairing."
                : "Keep Codes in your Applications folder so the shortcut and permissions keep working after you clear Downloads."
            if running != nil { alert.informativeText += " This will close the running copy." }
            alert.addButton(withTitle: updating ? "Update & Open" : "Install & Open")
            let canRunHere = !updating && running == nil
            alert.addButton(withTitle: canRunHere ? "Run Here" : "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                if canRunHere { return false }
                NSApp.terminate(nil)
                return true
            }
            if let running, !running.isTerminated {
                guard running.terminate() else { throw Failure.alreadyRunning }
                let limit = Date().addingTimeInterval(4)
                while !running.isTerminated && Date() < limit {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.06))
                }
                guard running.isTerminated else { throw Failure.alreadyRunning }
            }
            try install(source, to: target, backups: backups)
            try restart(at: target)
        } catch {
            let alert = NSAlert()
            alert.messageText = updating ? "Couldn’t open the update" : "Couldn’t install Codes"
            alert.informativeText = description(error)
            alert.addButton(withTitle: "Close")
            if updating { alert.addButton(withTitle: "Show Installed Copy") }
            if alert.runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([target])
            }
            NSApp.terminate(nil)
        }
        return true
    }

    static func installCurrentBuild() -> Never {
        do {
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains(where: {
                $0.processIdentifier != getpid() && !$0.isTerminated
            }) else { throw Failure.alreadyRunning }
            let receipt = try install(Bundle.main.bundleURL, to: installed, backups: backups)
            print("Installed Codes " + receipt.version)
            if let backup = receipt.backup { print("Backup " + backup.path) }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data((description(error) + "\n").utf8))
            exit(1)
        }
    }

    @MainActor static func chooseUpdate() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a newer Codes.app signed by the same developer. Codes will keep a backup and restart."
        panel.prompt = "Update & Restart"
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor static func restart(at app: URL) throws {
        // Wait for this instance to close before Launch Services starts the new
        // one. Never interpolate a path or a user-selected name into the script.
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", """
            remaining=100
            while /bin/kill -0 "$1" 2>/dev/null && [ "$remaining" -gt 0 ]; do
                /bin/sleep 0.1
                remaining=$((remaining - 1))
            done
            exec /usr/bin/open "$2" --args --settings --after-install
            """, "relaunch", String(getpid()), app.path]
        relaunch.standardInput = FileHandle.nullDevice
        relaunch.standardOutput = FileHandle.nullDevice
        relaunch.standardError = FileHandle.nullDevice
        try relaunch.run()
        NSApp.terminate(nil)
    }
}
