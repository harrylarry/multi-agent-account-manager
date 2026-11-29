import Foundation
import CryptoKit

struct MuseNoiseCipher {
    private let key: SymmetricKey?
    private var counter: UInt64 = 0
    private var poisoned = false

    init(key: SymmetricKey? = nil) { self.key = key }

    mutating func seal(_ payload: Data, associatedData: Data = Data()) throws -> Data {
        guard !poisoned else { throw MuseNoiseError.poisoned }
        guard let key else { return payload }
        do {
            let nonce = try nextNonce()
            let sealed = try AES.GCM.seal(payload, using: key, nonce: nonce, authenticating: associatedData)
            return sealed.ciphertext + sealed.tag
        } catch {
            poisoned = true
            throw error
        }
    }

    mutating func open(_ payload: Data, associatedData: Data = Data()) throws -> Data {
        guard !poisoned else { throw MuseNoiseError.poisoned }
        guard let key else { return payload }
        do {
            guard payload.count >= 16 else { throw MuseNoiseError.truncated }
            let nonce = try nextNonce()
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: payload.dropLast(16), tag: payload.suffix(16))
            return try AES.GCM.open(box, using: key, authenticating: associatedData)
        } catch {
            poisoned = true
            throw error
        }
    }

    private mutating func nextNonce() throws -> AES.GCM.Nonce {
        guard counter != .max else { throw MuseNoiseError.nonceExhausted }
        var number = counter.bigEndian
        counter += 1
        let bytes = withUnsafeBytes(of: &number) { Data($0) }
        return try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) + bytes)
    }
}

enum MuseNoiseError: Error {
    case wrongPhase, truncated, poisoned, nonceExhausted
}

/// Muse's original Noise_XX_25519_AESGCM_SHA256 initiator transcript.
struct MuseNoiseInitiator {
    typealias Key = Curve25519.KeyAgreement.PrivateKey
    typealias PublicKey = Curve25519.KeyAgreement.PublicKey

    private var hash: Data
    private var chainingKey: SymmetricKey
    private var cipher = MuseNoiseCipher()
    private var phase = 1
    private var ephemeral: Key?
    private var remoteEphemeral: PublicKey?
    private(set) var remoteStatic: Data?
    var transcriptHash: Data { hash }

    init() {
        let name = Data("Noise_XX_25519_AESGCM_SHA256".utf8)
        let padded = name + Data(repeating: 0, count: 32 - name.count)
        chainingKey = SymmetricKey(data: padded)
        hash = Data(SHA256.hash(data: padded))
    }

    mutating func message1(_ payload: Data, ephemeral key: Key = Key()) throws -> Data {
        guard phase == 1 else { throw MuseNoiseError.wrongPhase }
        phase = 0
        let publicKey = key.publicKey.rawRepresentation
        mixHash(publicKey)
        let body = try sealAndHash(payload)
        ephemeral = key
        phase = 2
        return publicKey + body
    }

    mutating func readMessage2(_ message: Data) throws -> Data {
        guard phase == 2, let ephemeral else { throw MuseNoiseError.wrongPhase }
        phase = 0
        guard message.count >= 96 else { throw MuseNoiseError.truncated }
        let publicBytes = message.prefix(32)
        let remote = try PublicKey(rawRepresentation: publicBytes)
        mixHash(Data(publicBytes))
        try mixKey(ephemeral.sharedSecretFromKeyAgreement(with: remote))
        let staticBytes = try openAndHash(Data(message.dropFirst(32).prefix(48)))
        let remoteIdentity = try PublicKey(rawRepresentation: staticBytes)
        try mixKey(ephemeral.sharedSecretFromKeyAgreement(with: remoteIdentity))
        let payload = try openAndHash(Data(message.dropFirst(80)))
        remoteEphemeral = remote
        remoteStatic = staticBytes
        phase = 3
        return payload
    }

    mutating func message3(_ payload: Data, handshakeKey key: Key = Key()) throws -> Data {
        guard phase == 3, let remoteEphemeral else { throw MuseNoiseError.wrongPhase }
        phase = 0
        let identity = try sealAndHash(key.publicKey.rawRepresentation)
        try mixKey(key.sharedSecretFromKeyAgreement(with: remoteEphemeral))
        let body = try sealAndHash(payload)
        ephemeral = nil
        phase = 4
        return identity + body
    }

    mutating func split() throws -> (send: MuseNoiseCipher, receive: MuseNoiseCipher) {
        guard phase == 4 else { throw MuseNoiseError.wrongPhase }
        phase = 5
        let (send, receive) = derive(Data())
        return (MuseNoiseCipher(key: send), MuseNoiseCipher(key: receive))
    }

    private mutating func mixHash(_ value: Data) {
        hash = Data(SHA256.hash(data: hash + value))
    }

    private mutating func mixKey(_ secret: SharedSecret) {
        var bytes = secret.withUnsafeBytes { Data($0) }
        defer { bytes.resetBytes(in: bytes.startIndex..<bytes.endIndex) }
        let (chain, key) = derive(bytes)
        chainingKey = chain
        cipher = MuseNoiseCipher(key: key)
    }

    private func derive(_ input: Data) -> (SymmetricKey, SymmetricKey) {
        let temp = SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: input, using: chainingKey))
        let first = Data(HMAC<SHA256>.authenticationCode(for: Data([1]), using: temp))
        let second = HMAC<SHA256>.authenticationCode(for: first + Data([2]), using: temp)
        return (SymmetricKey(data: first), SymmetricKey(data: second))
    }

    private mutating func sealAndHash(_ payload: Data) throws -> Data {
        let sealed = try cipher.seal(payload, associatedData: hash)
        mixHash(sealed)
        return sealed
    }

    private mutating func openAndHash(_ payload: Data) throws -> Data {
        let opened = try cipher.open(payload, associatedData: hash)
        mixHash(payload)
        return opened
    }
}

enum MuseWire {
    enum Value: Equatable { case integer(UInt64), bytes(Data) }
    struct Field: Equatable {
        let number: UInt32
        let value: Value
    }
    enum DecodeError: Error { case malformed, unsupportedType }

    static func decode(_ data: Data) throws -> [Field] {
        var fields: [Field] = []
        var cursor = data.startIndex
        func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for index in 0..<10 {
                guard cursor < data.endIndex else { throw DecodeError.malformed }
                let byte = data[cursor]
                cursor += 1
                guard index < 9 || byte <= 1 else { throw DecodeError.malformed }
                value |= UInt64(byte & 0x7f) << (7 * index)
                if byte & 0x80 == 0 { return value }
            }
            throw DecodeError.malformed
        }
        while cursor < data.endIndex {
            let tag = try varint()
            let number = tag >> 3
            guard number > 0, number <= 0x1fffffff else { throw DecodeError.malformed }
            switch tag & 7 {
            case 0:
                fields.append(Field(number: UInt32(number), value: .integer(try varint())))
            case 2:
                let length = try varint()
                guard length <= UInt64(data.endIndex - cursor) else { throw DecodeError.malformed }
                let end = cursor + Int(length)
                fields.append(Field(number: UInt32(number), value: .bytes(data[cursor..<end])))
                cursor = end
            case 1, 5:
                let count = tag & 7 == 1 ? 8 : 4
                guard data.endIndex - cursor >= count else { throw DecodeError.malformed }
                cursor += count
            default: throw DecodeError.unsupportedType
            }
        }
        return fields
    }

    static func encode(_ fields: [Field]) throws -> Data {
        var data = Data()
        func append(_ value: UInt64) {
            var remaining = value
            while remaining > 0x7f {
                data.append(UInt8(remaining & 0x7f) | 0x80)
                remaining >>= 7
            }
            data.append(UInt8(remaining))
        }
        for field in fields {
            guard (1...0x1fffffff).contains(field.number) else { throw DecodeError.malformed }
            let key = UInt64(field.number) << 3
            switch field.value {
            case .integer(let integer):
                append(key)
                append(integer)
            case .bytes(let bytes):
                append(key | 2)
                append(UInt64(bytes.count))
                data.append(bytes)
            }
        }
        return data
    }
}
