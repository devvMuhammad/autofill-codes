import AVFoundation
import SwiftUI

/// Keep the preview fluid but bound expensive Vision requests. Scan the
/// first frame immediately and retry sharpening on every third sample.
struct FrameCadence {
    private var next = 0.0
    private var count = 0

    mutating func sample(at time: TimeInterval) -> Bool? {
        guard time >= next else { return nil }
        next = time + 0.12
        defer { count += 1 }
        return count.isMultiple(of: 3)
    }
}

/// The Mac’s camera, used only while the scanner is open. Frames are read
/// for QR codes in memory and never stored.
final class QRCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let preview: AVCaptureVideoPreviewLayer
    /// Called on the main thread each time the visible QR codes change.
    var onRead: (([String]) -> Void)?

    private let control = DispatchQueue(label: "codes.camera")
    private let frames = DispatchQueue(label: "codes.camera.frames", qos: .userInitiated,
                                       autoreleaseFrequency: .workItem)
    private var cadence = FrameCadence()
    private var last = [String]()

    override init() {
        preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        super.init()
    }

    /// `ready(false)` means this Mac has no usable camera.
    func start(_ ready: @escaping (Bool) -> Void) {
        control.async { [self] in
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                DispatchQueue.main.async { ready(false) }
                return
            }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: frames)
            session.beginConfiguration()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                DispatchQueue.main.async { ready(false) }
                return
            }
            session.addInput(input)
            session.addOutput(output)
            // An export of ten accounts is a dense code, so ask for all the detail this camera has.
            if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
            session.commitConfiguration()
            session.startRunning()
            DispatchQueue.main.async { [self] in
                // Mirrored like a mirror, so moving the phone left moves it left on screen.
                if let connection = preview.connection, connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = true
                }
                ready(true)
            }
        }
    }

    func stop() {
        onRead = nil
        control.async { [self] in
            if session.isRunning { session.stopRunning() }
            for output in session.outputs {
                (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
                session.removeOutput(output)
            }
            for input in session.inputs { session.removeInput(input) }
            frames.sync { last.removeAll() }
            DispatchQueue.main.async { [self] in preview.session = nil }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let sharpen = cadence.sample(at: ProcessInfo.processInfo.systemUptime),
              let frame = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let found = autoreleasepool { QRReader.payloads(in: frame, sharpen: sharpen) }
        guard !found.isEmpty, found != last else { return }
        last = found
        DispatchQueue.main.async { [weak self] in self?.onRead?(found) }
    }
}

struct CameraPreview: NSViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
