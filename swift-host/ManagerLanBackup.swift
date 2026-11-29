import AVFoundation
import CryptoKit
import Darwin
import UIKit

@MainActor
final class ManagerLanBackup {
    private var sharing: Task<Void, Never>?
    private(set) var generation = UUID()
    nonisolated private static let lifetime = 120
    private typealias Wire = ManagerLanBackupWire

    func stop() {
        generation = UUID()
        sharing?.cancel()
        sharing = nil
    }

    func start(encrypted: String) throws -> [String: Any] {
        let wifi = try Self.wifi()
        let listener = try LANSocket(bind: wifi.address, port: 0)
        let port = try listener.listen()
        let pairing = Wire.Pairing(address: wifi.address, port: port, key: SymmetricKey(size: .bits256))
        let wrapped = try pairing.seal(encrypted)
        let code = pairing.code
        guard let png = LanBackupUI.png(code: code) else { throw SessionError(message: "无法生成配对二维码") }
        sharing = Task.detached(priority: .utility) {
            let expiration = ContinuousClock.now + .seconds(Self.lifetime)
            while !Task.isCancelled, let (socket, peer) = try? listener.accept(until: expiration) {
                guard wifi.contains(peer) else { continue }
                let currentWiFi = try? await Self.wifi()
                guard currentWiFi == wifi else { break }
                if socket.serve(wrapped, pairing: pairing, until: expiration) { break }
            }
        }
        return ["code": code, "png": png, "seconds": Self.lifetime]
    }

    static func receive(_ code: String) async throws -> String {
        let pairing = try Wire.Pairing(code)
        let wifi = try Self.wifi()
        guard wifi.contains(pairing.address), pairing.address != wifi.address else {
            throw SessionError(message: "请让两台设备连接到同一 Wi-Fi 子网")
        }
        let transfer = Task.detached(priority: .utility) {
            let expiration = ContinuousClock.now + .seconds(10)
            let socket = try LANSocket(bind: wifi.address, port: 0)
            try socket.connect(to: pairing.address, port: pairing.port, until: expiration)
            let challenge = try socket.read(32, until: expiration)
            try socket.write(pairing.proof(challenge), until: expiration)
            let header = try socket.read(4, until: expiration)
            let size = header.reduce(0) { $0 << 8 | Int($1) }
            guard (Wire.tagSize...(Wire.maximumPayload + Wire.tagSize)).contains(size) else {
                throw SessionError(message: "局域网备份大小无效")
            }
            return try pairing.open(socket.read(size, until: expiration))
        }
        return try await withTaskCancellationHandler {
            try await transfer.value
        } onCancel: {
            transfer.cancel()
        }
    }

    static func scan() async throws -> String {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            throw SessionError(message: "相机权限不可用，可以手动填写配对码")
        }
        guard var presenter = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController else {
            throw SessionError(message: "无法打开扫码页面")
        }
        while let next = presenter.presentedViewController { presenter = next }
        return await withCheckedContinuation { continuation in
            let scanner = LanBackupScanner()
            scanner.modalPresentationStyle = .fullScreen
            scanner.result = { continuation.resume(returning: $0 ?? "") }
            presenter.present(scanner, animated: true)
        }
    }

    private static func wifi() throws -> Wire.WiFi {
        guard let network = LanBackupUI.wifi(),
              let address = network["address"].flatMap(Wire.Address.init),
              let mask = network["mask"].flatMap(Wire.Address.init) else {
            throw SessionError(message: "请打开叠号并连接支持局域网传输的 Wi-Fi")
        }
        let wifi = Wire.WiFi(address: address, mask: mask)
        guard wifi.contains(address) else { throw SessionError(message: "局域网地址无效") }
        return wifi
    }
}

private final class LANSocket {
    private let descriptor: Int32
    private typealias Deadline = ContinuousClock.Instant

    private init(descriptor: Int32) throws {
        var yes: Int32 = 1
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            Darwin.close(descriptor)
            throw SessionError(message: "无法初始化局域网连接")
        }
        self.descriptor = descriptor
    }

    convenience init(bind address: ManagerLanBackupWire.Address, port: UInt16) throws {
        let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard descriptor >= 0 else { throw SessionError(message: "无法启动局域网连接") }
        try self.init(descriptor: descriptor)
        var interface = if_nametoindex("en0")
        guard interface > 0,
              setsockopt(descriptor, IPPROTO_IP, IP_BOUND_IF, &interface, socklen_t(MemoryLayout<UInt32>.size)) == 0,
              Self.withAddress(address, port: port, { Darwin.bind(descriptor, $0, $1) }) == 0 else {
            throw SessionError(message: "无法绑定当前 Wi-Fi")
        }
    }

    deinit { Darwin.close(descriptor) }

    func listen() throws -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard result == 0, Darwin.listen(descriptor, 4) == 0 else {
            throw SessionError(message: "无法在当前 Wi-Fi 开启分享")
        }
        return UInt16(bigEndian: address.sin_port)
    }

    func accept(until deadline: ContinuousClock.Instant) throws -> (LANSocket, ManagerLanBackupWire.Address) {
        while true {
            try wait(Int16(POLLIN), until: deadline)
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let peer = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(descriptor, $0, &length) }
            }
            if peer < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
            guard peer >= 0 else { throw SessionError(message: "局域网连接已中断") }
            let socket = try LANSocket(descriptor: peer)
            var bytes = address.sin_addr
            var name = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &bytes, &name, socklen_t(name.count)) != nil,
                  let host = ManagerLanBackupWire.Address(String(cString: name)) else { continue }
            return (socket, host)
        }
    }

    func connect(to address: ManagerLanBackupWire.Address, port: UInt16, until deadline: ContinuousClock.Instant) throws {
        let failure = SessionError(message: "无法连接发送设备，请检查局域网权限和配对有效期")
        let result = Self.withAddress(address, port: port) { Darwin.connect(descriptor, $0, $1) }
        if result == 0 { return }
        guard errno == EINPROGRESS || errno == EWOULDBLOCK else { throw failure }
        try wait(Int16(POLLOUT), until: deadline)
        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0, socketError == 0 else {
            throw failure
        }
    }

    private static func withAddress<T>(_ address: ManagerLanBackupWire.Address, port: UInt16,
                                       _ call: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        var target = sockaddr_in()
        target.sin_len = UInt8(length)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        target.sin_addr.s_addr = address.bits.bigEndian
        return withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call($0, length) }
        }
    }

    func serve(_ wrapped: Data, pairing: ManagerLanBackupWire.Pairing, until expiration: ContinuousClock.Instant) -> Bool {
        let authLimit = min(ContinuousClock.now + .seconds(3), expiration)
        let challenge = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        do {
            try write(challenge, until: authLimit)
            guard pairing.authenticates(try read(32, until: authLimit), challenge: challenge) else { return false }
        } catch { return false }
        let transferLimit = min(ContinuousClock.now + .seconds(10), expiration)
        var length = UInt32(wrapped.count).bigEndian
        let header = withUnsafeBytes(of: &length) { Data($0) }
        try? write(header, until: transferLimit)
        try? write(wrapped, until: transferLimit)
        return true
    }

    func read(_ count: Int, until deadline: ContinuousClock.Instant) throws -> Data {
        var bytes = Data(count: count)
        try bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            try transfer(count: count, event: Int16(POLLIN), until: deadline) { offset in
                Darwin.recv(descriptor, base.advanced(by: offset), count - offset, 0)
            }
        }
        return bytes
    }

    func write(_ bytes: Data, until deadline: ContinuousClock.Instant) throws {
        try bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            try transfer(count: buffer.count, event: Int16(POLLOUT), until: deadline) { offset in
                Darwin.send(descriptor, base.advanced(by: offset), buffer.count - offset, 0)
            }
        }
    }

    private func transfer(count: Int, event: Int16, until deadline: Deadline, operation: (Int) -> Int) throws {
        var position = 0
        while position < count {
            try wait(event, until: deadline)
            let completed = operation(position)
            if completed < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
            guard completed > 0 else { throw SessionError(message: "连接已中断，请重新配对") }
            position += completed
        }
    }

    private func wait(_ events: Int16, until deadline: Deadline) throws {
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            var row = pollfd(fd: descriptor, events: events, revents: 0)
            let ready = poll(&row, 1, 100)
            if ready > 0 {
                guard row.revents & events != 0 else { throw SessionError(message: "连接已中断，请重新配对") }
                return
            }
            if ready < 0 && errno != EINTR { throw SessionError(message: "局域网连接已中断") }
        }
        throw SessionError(message: "局域网接收超时，请检查权限或生成新配对码")
    }
}
