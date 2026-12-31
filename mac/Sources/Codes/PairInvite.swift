import Foundation
import CoreImage
import CryptoKit

/// Only short-lived setup credentials go into the QR. The Mac sends a
/// different, long-lived ticket over the encrypted channel after approval.
struct PairInvite {
    let payload: String
    let proof: String
    let expires: Date
    private let deadline: ContinuousClock.Instant
    var valid: Bool { .now < deadline && Date() < expires }

    init(host: String, publicKey: Data, ticket: String, duration: Int = 90) {
        proof = SymmetricKey(size:.bits128).withUnsafeBytes { AndroidUSB.publicText(Data($0)) }
        expires = Date().addingTimeInterval(TimeInterval(duration))
        deadline = .now.advanced(by:.seconds(duration))
        payload = ["codes", "pair", "1", host, String(Int(expires.timeIntervalSince1970)),
                   AndroidUSB.publicText(publicKey), ticket, proof].joined(separator:":")
    }

    /// Keep a full four-module white border and render at an integer scale.
    func image() -> CGImage? { Self.render(payload) }

    static func render(_ payload: String) -> CGImage? {
        guard let filter = CIFilter(name:"CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8),forKey:"inputMessage")
        filter.setValue("M",forKey:"inputCorrectionLevel")
        guard let code = filter.outputImage else { return nil }
        let background = CIImage(color:.white).cropped(to:code.extent.insetBy(dx:-4,dy:-4))
        let output = code.composited(over:background).transformed(by:CGAffineTransform(scaleX:8,y:8))
        return CIContext().createCGImage(output,from:output.extent)
    }
}
