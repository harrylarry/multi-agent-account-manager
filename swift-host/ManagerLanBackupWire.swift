import CryptoKit
import Foundation

enum ManagerLanBackupWire {
    static let prefix = "diehao-lan:v1:"
    static let maximumPayload = 2_800_000
    static let tagSize = 16
    private static let context = Data("diehao local account backup v1".utf8)
    // The original wire uses a fresh key for every share, to seal exactly one payload.
    private static let nonceBytes = Data(repeating: 0, count: 12)

    struct Address: Equatable, CustomStringConvertible {
        let bits: UInt32

        init?(_ text: String) {
            let octets = text.split(separator: ".", omittingEmptySubsequences: false)
            guard octets.count == 4 else { return nil }
            var value: UInt32 = 0
            for part in octets {
                guard let octet = UInt8(part), String(octet) == part else { return nil }
                value = value << 8 | UInt32(octet)
            }
            bits = value
        }

        var description: String {
            [24, 16, 8, 0].map { String((bits >> $0) & 255) }.joined(separator: ".")
        }

        var isPrivate: Bool {
            bits >> 24 == 10 || bits >> 20 == 0xAC1 || bits >> 16 == 0xC0A8
        }
    }

    struct WiFi: Equatable {
        let address: Address
        let mask: Address

        func contains(_ peer: Address) -> Bool {
            let bits = mask.bits
            return address.isPrivate && peer.isPrivate &&
                bits.nonzeroBitCount >= 8 && (bits | (bits &- 1)) == UInt32.max &&
                (address.bits & bits) == (peer.bits & bits)
        }
    }

    struct Pairing {
        let address: Address
        let port: UInt16
        let key: SymmetricKey

        init(address: Address, port: UInt16, key: SymmetricKey) {
            self.address = address
            self.port = port
            self.key = key
        }

        init(_ raw: String) throws {
            let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let fields = code.dropFirst(prefix.count).split(separator: ":", omittingEmptySubsequences: false)
            guard code.hasPrefix(prefix), fields.count == 3,
                  let address = Address(String(fields[0])), address.isPrivate,
                  let port = UInt16(fields[1]), port >= 1024,
                  fields[2].utf8.count == 43,
                  let key = Data(base64Encoded: fields[2].replacingOccurrences(of: "-", with: "+")
                      .replacingOccurrences(of: "_", with: "/") + "="),
                  key.count == 32, Self.encode(key) == fields[2] else {
                throw SessionError(message: "配对码无效，仅接受叠号局域网备份码")
            }
            self.init(address: address, port: port, key: SymmetricKey(data: key))
        }

        var code: String {
            let token = key.withUnsafeBytes { Self.encode(Data($0)) }
            return "\(prefix)\(address):\(port):\(token)"
        }

        private static func encode(_ bytes: Data) -> String {
            bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }

        private var authenticationKey: SymmetricKey {
            SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: context, using: key))
        }

        func proof(_ challenge: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: challenge, using: authenticationKey))
        }

        func authenticates(_ proof: Data, challenge: Data) -> Bool {
            HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: challenge, using: authenticationKey)
        }

        func seal(_ encrypted: String) throws -> Data {
            guard encrypted.utf8.count <= maximumPayload else {
                throw SessionError(message: "局域网备份大小无效")
            }
            let nonce = try AES.GCM.Nonce(data: nonceBytes)
            let box = try AES.GCM.seal(Data(encrypted.utf8), using: key, nonce: nonce, authenticating: context)
            return box.ciphertext + box.tag
        }

        func open(_ wrapped: Data) throws -> String {
            guard (tagSize...(maximumPayload + tagSize)).contains(wrapped.count) else {
                throw SessionError(message: "局域网备份大小无效")
            }
            let nonce = try AES.GCM.Nonce(data: nonceBytes)
            let ciphertext = Data(wrapped.dropLast(tagSize))
            let tag = Data(wrapped.suffix(tagSize))
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            guard let plain = try? AES.GCM.open(box, using: key, authenticating: context) else {
                throw SessionError(message: "局域网备份未通过完整性校验")
            }
            guard let text = String(data: plain, encoding: .utf8) else {
                throw SessionError(message: "局域网备份格式无效")
            }
            return text
        }
    }
}
