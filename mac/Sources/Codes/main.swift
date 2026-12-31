import AppKit
if CommandLine.arguments.dropFirst().first == "--install" { AppInstaller.installCurrentBuild() }
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
