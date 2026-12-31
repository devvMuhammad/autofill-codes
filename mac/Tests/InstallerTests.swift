import AppKit
import CoreImage

func testVersions() {
    func launch(_ candidate: String, afterInstall: Bool = false) -> AppInstaller.Launch? {
        try? AppInstaller.launch(candidate, installed: "0.10.0", afterInstall: afterInstall)
    }
    check("offer an upgrade from Downloads", launch("0.11.0") == .offerUpdate)
    check("reuse a current install", launch("0.10.0") == .openInstalled)
    check("use the newer installed copy", launch("0.9.0") == .openInstalled)
    check("temporary path after install starts once", launch("0.10.0", afterInstall: true) == .start)
    check("never hand off to an older copy", launch("0.9.0", afterInstall: true) == nil)
    check("version order", AppInstaller.newer("0.10.0", than:"0.9.4"))
    check("reject equal", !AppInstaller.newer("0.6.0", than:"0.6.0"))
    check("reject downgrade", !AppInstaller.newer("0.5.0", than:"0.6.0"))
    for version in ["1", "../1.0", "1.0.-1", "1.0..3", "2.0.0-rc", "000000000000.1.1"] {
        check("reject malformed version", !AppInstaller.newer(version, than:"0.1.0"))
    }
}

/// Both inputs are immutable. Every install target and backup is in a new,
/// disposable directory. An optional check for signed release builds only.
func testInstaller(previous: URL, candidate: URL) throws {
    let files = FileManager.default
    let scratch = files.temporaryDirectory.appendingPathComponent("Codes-install-test-" + UUID().uuidString)
    let target = scratch.appendingPathComponent("Applications/Codes.app")
    let shared = scratch.appendingPathComponent("Shared/Applications/Codes.app")
    let backups = scratch.appendingPathComponent("Backups")
    try files.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? files.removeItem(at:scratch) }
    let old = try AppInstaller.version(at:previous)
    let new = try AppInstaller.version(at:candidate)
    if AppInstaller.newer(new, than: "0.9.9") {
        guard let bundle = Bundle(url: candidate) else { throw AppInstaller.Failure.unsigned }
        let icon = bundle.url(forResource: "Codes", withExtension: "icns")
        check("app declares Finder icon", bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String == "Codes.icns")
        check("Finder icon opens", icon.flatMap { NSImage(contentsOf: $0) }?.isValid == true)
        check("guide inside app", bundle.url(forResource: "Quick Start", withExtension: "txt") != nil)
        if let download = bundle.object(forInfoDictionaryKey: "CodesShareDownload") as? String,
           let image = PairInvite.render(download) {
            check("direct Android download", download.hasPrefix("https://github.com/devvMuhammad/autofill-codes/releases/download/")
                && download.hasSuffix(".apk"))
            check("download QR is readable", QRReader.payloads(in: CIImage(cgImage: image)) == [download])
        } else { check("download QR encoded", false) }
    }
    func destination(_ source: URL) -> URL? {
        AppInstaller.installTarget(for: source, userApp: target, sharedApp: shared)
    }
    check("download offers user install", destination(candidate) == target)
    check("installed copy does not prompt again", destination(target) == nil && destination(shared) == nil)
    check("another Applications folder can contain Codes", destination(shared.deletingLastPathComponent()
        .appendingPathComponent("Tools/Codes.app")) == nil)
    check("similar prefix is outside Applications", destination(scratch.appendingPathComponent("Applications Backup/Codes.app")) == target)
    try files.createDirectory(at: shared, withIntermediateDirectories: true)
    check("update an existing shared install", destination(candidate) == shared)
    check("old version ordered", AppInstaller.newer(new,than:old))
    let installed = try AppInstaller.install(previous, to:target, backups:backups)
    check("user install takes precedence", destination(candidate) == target)
    check("clean install", installed.version == old && installed.backup == nil)
    let tampered = scratch.appendingPathComponent("Altered.app")
    try files.copyItem(at:candidate, to:tampered)
    try Data("changed".utf8).write(to:tampered.appendingPathComponent("Contents/Resources/CodesShare.apk"))
    do { try AppInstaller.install(tampered, to:target, backups:backups); check("tamper rejected", false) }
    catch AppInstaller.Failure.mismatch { check("tamper rejected", true) }
    check("unchanged after failed verification", try AppInstaller.version(at:target) == old)
    let updated = try AppInstaller.install(candidate, to:target, backups:backups)
    check("updated version", try AppInstaller.version(at:target) == new)
    check("kept previous bundle", try AppInstaller.version(at:updated.backup!) == old)
    for older in [candidate,previous] {
        do { try AppInstaller.install(older, to:target, backups:backups); check("downgrade prevented", false) }
        catch AppInstaller.Failure.version { check("downgrade prevented", true) }
    }
    check("stayed updated", try AppInstaller.version(at:target) == new)
    print("Signed installer, integrity, backup and rollback checks complete")
}
