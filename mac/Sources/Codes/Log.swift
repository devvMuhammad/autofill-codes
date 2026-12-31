import Foundation

/// Operational events only. Never log codes, accounts, page text or remote responses.
enum Log {
    private static let queue = DispatchQueue(label: "codes.log")
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Codes-status.log")
    static func write(_ event: String) {
        // Only the app keeps a log. A test run must not add lines that look like real use.
        guard Bundle.main.bundleIdentifier != nil else { return }
        queue.async {
            let line = Data("\(ISO8601DateFormatter().string(from: Date())) \(event)\n".utf8)
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let file = try? FileHandle(forWritingTo: url) else { return }
            defer { try? file.close() }
            if let end = try? file.seekToEnd(), end > 256 * 1024 { try? file.truncate(atOffset: 0) }
            try? file.write(contentsOf: line)
        }
    }
}

func background<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
}
