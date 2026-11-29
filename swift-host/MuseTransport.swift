import Foundation

extension Array where Element == MuseWire.Field {
    func integer(_ field: UInt32) -> UInt64? {
        guard case let .integer(value) = first(where: { $0.number == field })?.value else { return nil }
        return value
    }

    func bytes(_ field: UInt32) -> Data? {
        guard case let .bytes(value) = first(where: { $0.number == field })?.value else { return nil }
        return value
    }
}

struct MuseTransport {
    struct Response {
        let stream: UInt64
        let status: Int?
        let body: Data
        let end: Bool
    }

    struct Assembly {
        let count: Int
        let start = ContinuousClock.now
        var pieces: [Int: Data] = [:]
        var size = 0
    }

    private static let fragmentLimit = 65_489
    private static let fragmentCount = 256
    private static let totalLimit = 16 * 1024 * 1024
    private var send: MuseNoiseCipher
    private var receive: MuseNoiseCipher
    private var nextStream: UInt64 = 1
    private var poisoned = false
    private var assemblies: [UInt64: Assembly] = [:]

    init(send: MuseNoiseCipher, receive: MuseNoiseCipher) {
        self.send = send
        self.receive = receive
    }

    mutating func request(path: String, verb: String = "GET", service: UInt64 = 0, headers: [(String, String)] = [], body: Data = Data(),
                          fragmentID: UInt64 = UInt64.random(in: .min ... .max)) throws -> (UInt64, [Data]) {
        guard !poisoned, nextStream != .max else { throw MuseNoiseError.poisoned }
        do {
            let stream = nextStream
            nextStream += 1
            var application = [MuseWire.Field(number: 1, value: .bytes(Data(verb.utf8))),
                               .init(number: 2, value: .bytes(Data(path.utf8)))]
            for (key, value) in headers {
                let header = try MuseWire.encode([.init(number: 1, value: .bytes(Data(key.utf8))),
                                                  .init(number: 2, value: .bytes(Data(value.utf8)))])
                application.append(.init(number: 3, value: .bytes(header)))
            }
            if !body.isEmpty { application.append(.init(number: 4, value: .bytes(body))) }
            application.append(.init(number: 5, value: .integer(1)))
            let request = try MuseWire.encode(application)
            let frame = try MuseWire.encode([.init(number: 1, value: .integer(stream)),
                                             .init(number: 2, value: .bytes(request))])
            var envelope: [MuseWire.Field] = []
            if service != 0 { envelope.append(.init(number: 1, value: .integer(service))) }
            envelope.append(.init(number: 2, value: .bytes(frame)))
            let content = try MuseWire.encode(envelope)
            let count = max(1, (content.count + Self.fragmentLimit - 1) / Self.fragmentLimit)
            guard count <= Self.fragmentCount else { throw MuseWire.DecodeError.malformed }
            var result: [Data] = []
            for index in 0..<count {
                let start = index * Self.fragmentLimit
                let part = content[start..<min(start + Self.fragmentLimit, content.count)]
                let fragment = try MuseWire.encode([.init(number: 1, value: .integer(fragmentID)),
                    .init(number: 2, value: .integer(UInt64(index))), .init(number: 3, value: .integer(UInt64(count))),
                    .init(number: 4, value: .bytes(part))])
                result.append(try send.seal(fragment))
            }
            return (stream, result)
        } catch {
            poisoned = true
            throw error
        }
    }

    mutating func response(_ packet: Data) throws -> Response? {
        guard !poisoned else { throw MuseNoiseError.poisoned }
        do {
            guard let packet = try collect(packet) else { return nil }
            let wrapper = try MuseWire.decode(packet)
            guard let raw = wrapper.bytes(1), !raw.isEmpty else { throw MuseWire.DecodeError.malformed }
            let frame = try MuseWire.decode(raw)
            let stream = frame.integer(1) ?? 0
            if let response = frame.bytes(3) {
                let body = try MuseWire.decode(response)
                let status = body.integer(1) ?? 0
                guard status <= UInt64(UInt16.max) else { throw MuseWire.DecodeError.malformed }
                return Response(stream: stream, status: Int(status), body: body.bytes(3) ?? Data(), end: (body.integer(4) ?? 0) != 0)
            }
            if let chunk = frame.bytes(4) {
                let body = try MuseWire.decode(chunk)
                return Response(stream: stream, status: nil, body: body.bytes(1) ?? Data(), end: (body.integer(2) ?? 0) != 0)
            }
            if frame.bytes(5) != nil {
                // A reset for an unrelated stream must not finish the active query.
                return Response(stream: stream, status: 0, body: Data(), end: true)
            }
            guard !frame.contains(where: { $0.number == 2 }) else { throw MuseWire.DecodeError.malformed }
            return nil
        } catch {
            poisoned = true
            throw error
        }
    }

    private mutating func collect(_ message: Data) throws -> Data? {
        guard message.count <= 65_535 else { throw MuseWire.DecodeError.malformed }
        let fields = try MuseWire.decode(receive.open(message))
        let id = fields.integer(1) ?? 0
        let index = fields.integer(2) ?? 0
        let count = fields.integer(3) ?? 1
        let content = fields.bytes(4) ?? Data()
        guard (1...UInt64(Self.fragmentCount)).contains(count), index < count else {
            throw MuseWire.DecodeError.malformed
        }
        if count == 1 { return content }
        let now = ContinuousClock.now
        assemblies = assemblies.filter { $0.value.start.duration(to: now) <= .seconds(60) }
        guard assemblies[id] != nil || assemblies.count < 16 else { throw MuseWire.DecodeError.malformed }
        var current = assemblies.removeValue(forKey: id) ?? Assembly(count: Int(count))
        guard current.count == Int(count), current.pieces[Int(index)] == nil else { throw MuseWire.DecodeError.malformed }
        current.size += content.count
        guard current.size <= Self.totalLimit else { throw MuseWire.DecodeError.malformed }
        current.pieces[Int(index)] = content
        if current.pieces.count == current.count {
            var joined = Data(capacity: current.size)
            for index in 0..<current.count {
                guard let fragment = current.pieces[index] else { throw MuseWire.DecodeError.malformed }
                joined.append(fragment)
            }
            return joined
        }
        assemblies[id] = current
        return nil
    }
}
