import CommonCrypto
import CryptoKit
import Foundation

/// Payload encryption used by Philips purifiers on CoAP (same scheme as aioairctrl):
/// key + AES-128-CBC(md5("JiangPan" + key)) + sha256 digest, all upper-case hex.
struct PhilipsCrypto {
    private static let secret = "JiangPan"

    /// Counter the device hands out on /sys/dev/sync; incremented before every control message.
    private(set) var clientKey: String

    static func randomKey() -> String {
        String(format: "%08X", UInt32.random(in: .min ... .max))
    }

    mutating func encrypt(_ text: String) -> String {
        clientKey = String(format: "%08X", (UInt32(clientKey, radix: 16) ?? 0) &+ 1)
        let (key, iv) = Self.keyAndIV(clientKey)
        let cipher = Self.aes(CCOperation(kCCEncrypt), Data(text.utf8), key: key, iv: iv)?.hexString ?? ""
        return clientKey + cipher + Self.sha256(clientKey + cipher)
    }

    static func decrypt(_ payload: String) -> String? {
        guard payload.count > 72 else { return nil }
        let key = String(payload.prefix(8))
        let digest = String(payload.suffix(64))
        let cipher = String(payload.dropFirst(8).dropLast(64))
        guard sha256(key + cipher) == digest, let data = Data(hexString: cipher) else { return nil }
        let (k, iv) = keyAndIV(key)
        return aes(CCOperation(kCCDecrypt), data, key: k, iv: iv).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func keyAndIV(_ key: String) -> (Data, Data) {
        let hex = Insecure.MD5.hash(data: Data((secret + key).utf8)).hexString
        return (Data(hex.prefix(16).utf8), Data(hex.suffix(16).utf8))
    }

    private static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).hexString
    }

    private static func aes(_ op: CCOperation, _ input: Data, key: Data, iv: Data) -> Data? {
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let capacity = output.count
        var written = 0
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { inp in
                key.withUnsafeBytes { k in
                    iv.withUnsafeBytes { v in
                        CCCrypt(op, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                k.baseAddress, key.count, v.baseAddress,
                                inp.baseAddress, input.count, out.baseAddress, capacity, &written)
                    }
                }
            }
        }
        return status == kCCSuccess ? output.prefix(written) : nil
    }
}

extension Sequence where Element == UInt8 {
    var hexString: String { map { String(format: "%02X", $0) }.joined() }
}

extension Data {
    init?(hexString: String) {
        guard hexString.count.isMultiple(of: 2) else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(hexString.count / 2)
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
