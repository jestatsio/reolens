import Darwin
import Foundation
import Synchronization

/// What a Reolink device says about itself when asked for its name.
struct CameraNameAnswer: Sendable, Equatable {
    /// The address it came from.
    let host: String
    /// nil if the camera has no name, or one that can't be read.
    let name: String?

    /// Any Reolink device answers these four bytes, without a login.
    static let question = Data([0xAA, 0xAA, 0x00, 0x00])

    init(host: String, name: String?) {
        self.host = host
        self.name = name
    }

    /// nil if `data` isn't the answer of a Reolink device. It also holds the
    /// hardware address and the serial number, which nothing here reads.
    init?(_ data: Data, from host: String) {
        let bytes = [UInt8](data)
        guard bytes.count >= 388, Data(bytes[104..<108]) == Self.question else { return nil }
        self.host = host
        self.name = String(validating: bytes[132..<164].prefix { $0 != 0 }, as: UTF8.self).flatMap(Self.clean)
    }

    /// Without characters that could turn the text around or hide a part of it.
    /// nil if nothing is left.
    static func clean(_ name: String) -> String? {
        var clean = String.UnicodeScalarView()
        clean.append(contentsOf: name.unicodeScalars.filter {
            ![.control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned]
                .contains($0.properties.generalCategory)
        })
        let text = String(clean).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// Where a scan gets the names from. Tests have their own.
protocol CameraNameSource: Sendable {
    /// Ends when the source is closed.
    var answers: AsyncStream<CameraNameAnswer> { get }
    /// Whether the question went out.
    func ask(_ host: String) -> Bool
    func close()
}

/// Asks one address after another for its name. Sends no broadcast, so it needs
/// no permission besides Local Network. Cameras answer to a fixed port on this
/// device. If another app has it, there are no names from here.
///
/// Anything on the network can send to that port. So only answers from an
/// address that was asked count, a scan takes the first one, and it is only ever
/// shown as a name.
final class CameraNameLookup: CameraNameSource, @unchecked Sendable {
    let answers: AsyncStream<CameraNameAnswer>

    private struct State {
        var isClosed = false
        var asked: Set<String> = []
    }

    private let state = Mutex(State())
    private let out: AsyncStream<CameraNameAnswer>.Continuation
    private let socket: Int32
    private let cameraPort: UInt16
    private let source: any DispatchSourceRead

    /// The port this one listens on, for tests that let the system choose.
    let port: UInt16

    init?(address: String = "0.0.0.0", port: UInt16 = 3000, cameraPort: UInt16 = 2000) {
        guard var local = Self.address(address, port: port) else { return nil }
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard socket >= 0 else { return nil }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isListening = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0
            }
        }
        guard isListening, fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else {
            Darwin.close(socket)
            return nil
        }
        self.socket = socket
        self.port = UInt16(bigEndian: local.sin_port)
        self.cameraPort = cameraPort
        (answers, out) = AsyncStream.makeStream()
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: DispatchQueue(label: "com.reolens.camera-names"))
        source.setEventHandler { [weak self] in self?.receive() }
        source.setCancelHandler { Darwin.close(socket) }
        source.resume()
    }

    deinit { close() }

    func ask(_ host: String) -> Bool {
        guard let remote = Self.address(host, port: cameraPort) else { return false }
        let question = [UInt8](CameraNameAnswer.question)
        // Under the lock, so that the socket can't be closed meanwhile.
        return state.withLock { state in
            guard !state.isClosed else { return false }
            state.asked.insert(host)
            return withUnsafePointer(to: remote) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socket, question, question.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == question.count
                }
            }
        }
    }

    func close() {
        let isFirst = state.withLock { state in
            defer { state.isClosed = true }
            return !state.isClosed
        }
        guard isFirst else { return }
        source.cancel()
        out.finish()
    }

    private func receive() {
        var buffer = [UInt8](repeating: 0, count: 1500)
        while true {
            var remote = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &remote) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(socket, &buffer, buffer.count, 0, $0, &length)
                }
            }
            guard count >= 0 else {
                // Nothing left to read. After any other error, such as when iOS took
                // the socket away in the background, it would be reported forever.
                if ![EAGAIN, EINTR].contains(errno) { close() }
                return
            }
            if let host = Self.text(remote.sin_addr) { take(Data(buffer[..<count]), from: host) }
        }
    }

    func take(_ data: Data, from host: String) {
        guard let answer = CameraNameAnswer(data, from: host), state.withLock({ $0.asked.contains(host) }) else { return }
        out.yield(answer)
    }

    private static func address(_ host: String, port: UInt16) -> sockaddr_in? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        return inet_pton(AF_INET, host, &address.sin_addr) == 1 ? address : nil
    }

    private static func text(_ address: in_addr) -> String? {
        var address = address
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &text, socklen_t(text.count)) != nil else { return nil }
        return String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
