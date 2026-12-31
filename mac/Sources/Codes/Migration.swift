import Foundation
import CoreImage
import Vision

/// Google Authenticator’s “Transfer accounts” QR code. The link carries a
/// protobuf message, so one scan can hold several accounts:
///
///     otpauth-migration://offline?data=<base64>
///     Payload { repeated Entry entries = 1; batch_size = 3; batch_index = 4; batch_id = 5 }
///     Entry   { secret = 1; name = 2; issuer = 3; algorithm = 4; digits = 5; type = 6 }
enum GoogleExport {
    struct Batch: Equatable {
        var accounts: [LocalAccount] = []
        /// Entries Codes can’t generate: counter-based codes, MD5 or a short key.
        var unsupported = 0
        /// Large exports span several QR codes: this is code `index` of `size`.
        var index = 0
        var size = 1
        var id = 0
    }

    static func isExport(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("otpauth-migration://")
    }

    static func parse(_ text: String) -> Batch? {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isExport(link), link.utf8.count <= 16_384, let start = link.range(of: "data=") else { return nil }
        var encoded = String(link[start.upperBound...].prefix { $0 != "&" && $0 != "#" })
        encoded = encoded.removingPercentEncoding ?? encoded
        // Accept URL-safe and unpadded base64, and a “+” that a form decoder turned into a space.
        encoded = encoded.replacingOccurrences(of: " ", with: "+").replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while encoded.count % 4 != 0 { encoded.append("=") }
        guard let data = Data(base64Encoded: encoded), !data.isEmpty else { return nil }

        var batch = Batch()
        var payload = Reader(bytes: Array(data))
        while !payload.done {
            guard let field = payload.next() else { return nil }
            switch field {
            case .bytes(1, let bytes):
                switch entry(bytes) {
                case .account(let account): batch.accounts.append(account)
                case .unsupported: batch.unsupported += 1
                case nil: return nil
                }
            case .number(3, let value): batch.size = Int(clamping: value)
            case .number(4, let value): batch.index = Int(clamping: value)
            case .number(5, let value): batch.id = Int(clamping: value)
            default: break
            }
        }
        guard batch.size >= 1, batch.size <= 100, (0..<batch.size).contains(batch.index) else { return nil }
        return batch
    }

    private enum Entry {
        case account(LocalAccount)
        case unsupported
    }

    /// Nil when the entry is malformed.
    private static func entry(_ bytes: [UInt8]) -> Entry? {
        var secret = Data(), name = "", issuer = ""
        var algorithm: UInt64 = 1, digits: UInt64 = 1, type: UInt64 = 2
        var entry = Reader(bytes: bytes)
        while !entry.done {
            guard let field = entry.next() else { return nil }
            switch field {
            case .bytes(1, let value): secret = Data(value)
            case .bytes(2, let value): name = String(decoding: value, as: UTF8.self)
            case .bytes(3, let value): issuer = String(decoding: value, as: UTF8.self)
            case .number(4, let value): algorithm = value
            case .number(5, let value): digits = value
            case .number(6, let value): type = value
            default: break
            }
        }
        // Zero means “unspecified”, which Google Authenticator treats as its defaults.
        let algorithms: [UInt64: LocalAccount.Algorithm] = [0: .SHA1, 1: .SHA1, 2: .SHA256, 3: .SHA512]
        let lengths: [UInt64: Int] = [0: 6, 1: 6, 2: 8]
        guard type == 0 || type == 2, secret.count >= 10, let algorithm = algorithms[algorithm],
              let digits = lengths[digits] else { return .unsupported }
        return .account(LocalAccount(name: label(name: name, issuer: issuer), secret: secret,
                                     algorithm: algorithm, digits: digits, period: 30))
    }

    /// “Issuer: account”, the form the picker and site matching expect.
    static func label(name: String, issuer: String) -> String {
        func tidy(_ text: String) -> String {
            text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        }
        var name = tidy(name)
        let issuer = tidy(issuer)
        if !issuer.isEmpty {
            // Authenticator often repeats the issuer inside the name: “GitHub:octo”.
            if let colon = name.firstIndex(of: ":"),
               name[..<colon].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(issuer) == .orderedSame {
                name = name[name.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            name = name.isEmpty ? issuer : issuer + ": " + name
        }
        return name.isEmpty ? "Account" : String(name.prefix(120))
    }

    /// The two protobuf value kinds the export uses.
    private enum Field {
        case number(Int, UInt64)
        case bytes(Int, [UInt8])
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0
        var done: Bool { at >= bytes.count }

        mutating func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while at < bytes.count, shift < 64 {
                let byte = bytes[at]
                at += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }

        mutating func next() -> Field? {
            guard let key = varint(), key >> 3 >= 1, key >> 3 <= 536_870_911 else { return nil }
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = varint() else { return nil }
                return .number(number, value)
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - at) else { return nil }
                defer { at += Int(length) }
                return .bytes(number, Array(bytes[at..<(at + Int(length))]))
            // Fixed-width fields are not part of the format today. Skip them if they appear.
            case 1:
                guard bytes.count - at >= 8 else { return nil }
                at += 8
                return .number(0, 0)
            case 5:
                guard bytes.count - at >= 4 else { return nil }
                at += 4
                return .number(0, 0)
            default: return nil
            }
        }
    }
}

/// Reads QR codes with Vision. A code held up to a laptop camera is small
/// and slightly soft, so a frame that reads as nothing gets a second look sharpened.
enum QRReader {
    static func payloads(in image: CIImage) -> [String] {
        let found = run(VNImageRequestHandler(ciImage: image))
        return found.isEmpty ? run(VNImageRequestHandler(ciImage: sharpened(image))) : found
    }

    static func payloads(in frame: CVPixelBuffer, sharpen: Bool = true) -> [String] {
        let found = run(VNImageRequestHandler(cvPixelBuffer: frame))
        return found.isEmpty && sharpen ? run(VNImageRequestHandler(ciImage: sharpened(CIImage(cvPixelBuffer: frame)))) : found
    }

    private static func sharpened(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: 2.5, kCIInputIntensityKey: 1.5])
            .cropped(to: image.extent)
    }

    private static func run(_ handler: VNImageRequestHandler) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }
}
