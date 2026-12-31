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
        case alreadyRunning = "Use Install update in the running app’s Advanced settings."
    }

    struct Receipt {
        let version: String
        let backup: URL?
    }

    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let installed = home.appendingPathComponent("Applications/Codes.app")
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
            let code = try validated(app)
            guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
                  requirement != nil else { throw Failure.unsigned }
            current = try version(at: app)
        } else { current = nil }
        let version = try version(at: incoming)
        if let current, !newer(version, than: current) { throw Failure.version }
        _ = try validated(incoming, requirement: requirement)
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
            for attempt in 1 2 3 4 5 6 7 8 9 10; do
                if ! /bin/kill -0 "$1" 2>/dev/null; then exec /usr/bin/open "$2"; fi
                /bin/sleep 0.3
            done
            """, "relaunch", String(getpid()), app.path]
        relaunch.standardInput = FileHandle.nullDevice
        relaunch.standardOutput = FileHandle.nullDevice
        relaunch.standardError = FileHandle.nullDevice
        try relaunch.run()
        NSApp.terminate(nil)
    }
}
