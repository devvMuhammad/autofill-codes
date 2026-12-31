import AppKit
import CoreImage
import ScreenCaptureKit

/// Called only after a click or ⌘R. Capture the front window of the original
/// app, once. Neither the pixels nor decoded payloads are persisted.
enum WindowQR {
    enum Failure: Error { case permission, changed, unavailable, empty }

    static func accounts(_ payloads: [String]) -> [LocalAccount] {
        var seen = Set<Data>()
        return payloads.compactMap { text in
            guard text.utf8.count <= 4096, text.lowercased().hasPrefix("otpauth://totp/"),
                  let account = LocalAccount(label: "", input: text),
                  seen.insert(account.secret).inserted else { return nil }
            return account
        }
    }

    private static func frontWindow(_ pid: pid_t) -> CGWindowID? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String:Any]] else { return nil }
        return windows.first {
            ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }?[kCGWindowNumber as String] as? CGWindowID
    }

    @MainActor static func scan(_ context: FrontContext) async throws -> [LocalAccount] {
        guard context.pid != getpid(), context.samePage() else { throw Failure.changed }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { throw Failure.permission }
        guard context.samePage(), !Task.isCancelled,
              let id = frontWindow(context.pid) else { throw Failure.changed }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard !Task.isCancelled, context.samePage(), frontWindow(context.pid) == id,
              let window = content.windows.first(where: {
                  $0.windowID == id && $0.owningApplication?.processID == context.pid
              }) else { throw Failure.changed }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let size = window.frame.size
        guard size.width > 0, size.height > 0 else { throw Failure.unavailable }
        var scale: CGFloat = 2
        if #available(macOS 14, *) {
            scale = CGFloat(filter.pointPixelScale)
            config.ignoreShadowsSingleWindow = true
        }
        scale = min(scale, 4096 / max(size.width, size.height))
        config.width = max(1, Int(size.width * scale))
        config.height = max(1, Int(size.height * scale))
        config.showsCursor = false
        let found: [LocalAccount]
        if #available(macOS 14, *) {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            found = await background { accounts(QRReader.payloads(in: CIImage(cgImage: image))) }
        } else {
            let frame = try await SingleFrame.read(filter, config)
            found = await background { accounts(QRReader.payloads(in: frame)) }
        }
        guard context.samePage(), frontWindow(context.pid) == id, !Task.isCancelled else { throw Failure.changed }
        guard !found.isEmpty else { throw Failure.empty }
        return found
    }
}

/// macOS 13 has ScreenCaptureKit but no SCScreenshotManager. Stop capture
/// before decoding and cancel on a missing frame or a dismissed operation.
private final class SingleFrame: NSObject, SCStreamOutput {
    private let channel = AsyncStream<CVPixelBuffer>.makeStream(bufferingPolicy: .bufferingOldest(1))

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let frame = sample.imageBuffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo:Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        channel.continuation.yield(frame)
        channel.continuation.finish()
    }

    static func read(_ filter: SCContentFilter, _ config: SCStreamConfiguration) async throws -> CVPixelBuffer {
        let output = SingleFrame()
        config.queueDepth = 3
        config.minimumFrameInterval = CMTime(value: 1, timescale: 5)
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "codes.setup"))
        try await stream.startCapture()
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            output.channel.continuation.finish()
        }
        var frames = output.channel.stream.makeAsyncIterator()
        let image = await frames.next()
        timeout.cancel()
        try? await stream.stopCapture()
        guard let image, !Task.isCancelled else { throw WindowQR.Failure.unavailable }
        return image
    }
}
