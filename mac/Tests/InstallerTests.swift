import Foundation

func testVersions() {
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
    let backups = scratch.appendingPathComponent("Backups")
    try files.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? files.removeItem(at:scratch) }
    let old = try AppInstaller.version(at:previous)
    let new = try AppInstaller.version(at:candidate)
    check("old version ordered", AppInstaller.newer(new,than:old))
    let installed = try AppInstaller.install(previous, to:target, backups:backups)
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
