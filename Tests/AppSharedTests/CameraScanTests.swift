import Darwin
import Foundation
import Synchronization
import Testing
@testable import AppShared

/// Nothing here leaves this Mac: the sockets are on 127.0.0.1, and the other
/// addresses are made up and only compared.
@Suite("Looking for cameras", .timeLimit(.minutes(1)))
struct CameraScanTests {

    /// An answer as cameras send it: 388 bytes, their name at 132.
    static func answer(_ name: [UInt8], echo: Data = CameraNameAnswer.question, size: Int = 388) -> Data {
        var data = Data(repeating: 0x41, count: size)
        if size >= 108 { data.replaceSubrange(104..<108, with: echo) }
        let field = name + Array(repeating: 0, count: max(0, 32 - name.count))
        if size >= 164 { data.replaceSubrange(132..<164, with: field) }
        return data
    }

    // MARK: - The answer

    @Test("a camera's name is read from its answer", arguments: [
        ("Front Door", "Front Door"),
        ("Haustür 🏡", "Haustür 🏡"),
        // Nothing marks the end of a name that fills the field.
        ("A name of thirty-two characters!", "A name of thirty-two characters!"),
        // What comes after the end is left over from an older name.
        ("Yard\0Garage", "Yard"),
        ("  Yard\n", "Yard"),
        ("Ya\u{1B}rd\u{202E}\u{200B}", "Yard"),
    ])
    func reads(sent: String, name: String) {
        #expect(CameraNameAnswer(Self.answer(Array(sent.utf8)), from: "192.0.2.1") == CameraNameAnswer(host: "192.0.2.1", name: name))
    }

    @Test("a camera without a readable name is still a camera", arguments: [
        [], Array("   ".utf8), [0xFF, 0xFE, 0x41], Array("\u{202E}".utf8),
    ] as [[UInt8]])
    func unreadable(bytes: [UInt8]) {
        #expect(CameraNameAnswer(Self.answer(bytes), from: "192.0.2.1") == CameraNameAnswer(host: "192.0.2.1", name: nil))
    }

    @Test("anything else isn't the answer of a camera")
    func notAnAnswer() {
        let name = Array("Porch".utf8)
        #expect(CameraNameAnswer(Self.answer(name, size: 387), from: "192.0.2.1") == nil)
        #expect(CameraNameAnswer(Self.answer(name, echo: Data([0xAA, 0xAA, 0, 1])), from: "192.0.2.1") == nil)
        #expect(CameraNameAnswer(Data(), from: "192.0.2.1") == nil)
        #expect(CameraNameAnswer(Self.answer(name, size: 500), from: "192.0.2.1")?.name == "Porch")
    }

    // MARK: - Asking

    /// A camera on 127.0.0.1 that answers one question.
    private static func camera(answering answer: Data) throws -> UInt16 {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let isBound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0
            }
        }
        try #require(isBound)
        var patience = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        Thread.detachNewThread {
            defer { close(socket) }
            var question = [UInt8](repeating: 0, count: 64)
            var asker = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            withUnsafeMutablePointer(to: &asker) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    let count = recvfrom(socket, &question, 64, 0, $0, &length)
                    guard count == 4, Data(question[..<4]) == CameraNameAnswer.question else { return }
                    _ = sendto(socket, [UInt8](answer), answer.count, 0, $0, length)
                }
            }
        }
        return UInt16(bigEndian: address.sin_port)
    }

    @Test("a camera that is asked for its name tells it")
    func asks() async throws {
        let port = try Self.camera(answering: Self.answer(Array("Porch".utf8)))
        let lookup = try #require(CameraNameLookup(address: "127.0.0.1", port: 0, cameraPort: port))
        #expect(lookup.ask("127.0.0.1"))
        var answers = lookup.answers.makeAsyncIterator()
        #expect(await answers.next() == CameraNameAnswer(host: "127.0.0.1", name: "Porch"))
        lookup.close()
        #expect(await answers.next() == nil)
        #expect(!lookup.ask("127.0.0.1"))
    }

    @Test("only an address that was asked can answer")
    func stranger() async throws {
        let lookup = try #require(CameraNameLookup(address: "127.0.0.1", port: 0, cameraPort: 9))
        lookup.take(Self.answer(Array("Stranger".utf8)), from: "127.0.0.1")
        _ = lookup.ask("127.0.0.1")
        lookup.take(Self.answer(Array("Stranger".utf8)), from: "192.0.2.9")
        lookup.take(Self.answer(Array("Porch".utf8)), from: "127.0.0.1")
        lookup.close()
        var names: [String?] = []
        for await answer in lookup.answers { names.append(answer.name) }
        #expect(names == ["Porch"])
        #expect(!lookup.ask("not an address"))
    }

    @Test("a port that is taken means no names, and closing gives it back")
    func portTaken() async throws {
        let first = try #require(CameraNameLookup(address: "127.0.0.1", port: 0))
        #expect(CameraNameLookup(address: "127.0.0.1", port: first.port) == nil)
        first.close()
        while true {
            if let second = CameraNameLookup(address: "127.0.0.1", port: first.port) { return second.close() }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    // MARK: - The scan

    private final class Names: CameraNameSource {
        let answers: AsyncStream<CameraNameAnswer>
        private let out: AsyncStream<CameraNameAnswer>.Continuation
        private let known: [String: String?]
        private let questions = Mutex([String]())
        private let closed = Mutex(false)

        /// Cameras that answer, by address. nil is one without a name.
        init(_ known: [String: String?]) {
            self.known = known
            (answers, out) = AsyncStream.makeStream()
        }

        var asked: [String] { questions.withLock { $0 } }
        var isClosed: Bool { closed.withLock { $0 } }

        func ask(_ host: String) -> Bool {
            questions.withLock { $0.append(host) }
            if let name = known[host] { out.yield(CameraNameAnswer(host: host, name: name)) }
            return true
        }

        func close() {
            closed.withLock { $0 = true }
            out.finish()
        }
    }

    private static func web(_ host: String) -> DiscoveredDevice {
        DiscoveredDevice(host: host, port: 80, kindHint: "Reolink", controlTransport: .http)
    }

    /// The last report, and how many there were.
    @MainActor
    private func scan(
        _ hosts: [String], web: Set<String>, bonjour: [String: String] = [:], names: Names?, bonjourFirst: Bool = false
    ) async -> (devices: [DiscoveredDevice], reports: [CameraScan.Progress]) {
        var scan = CameraScan(
            hosts: hosts, probe: { web.contains($0) ? Self.web($0) : nil }, bonjourNames: { bonjour }, names: names
        )
        scan.lateNames = .milliseconds(1)
        var reports: [CameraScan.Progress] = []
        await scan.run(bonjourFirst: bonjourFirst) { reports.append($0) }
        return (reports.last?.devices ?? [], reports)
    }

    @Test("shows each Reolink device with the best name there is, and nothing else", arguments: [true, false])
    @MainActor
    func finds(bonjourFirst: Bool) async {
        let names = Names(["192.0.2.2": "Porch", "192.0.2.3": nil, "192.0.2.5": "Yard"])
        let (devices, reports) = await scan(
            // .1 is the router, which only announces itself.
            (1...6).map { "192.0.2.\($0)" }, web: ["192.0.2.2", "192.0.2.3", "192.0.2.4"],
            bonjour: ["192.0.2.1": "Router", "192.0.2.2": "Old Name", "192.0.2.3": "Garage-EFA51F"],
            names: names, bonjourFirst: bonjourFirst
        )
        #expect(devices.map(\.host) == ["192.0.2.2", "192.0.2.3", "192.0.2.4", "192.0.2.5"])
        #expect(devices.map(\.name) == ["Porch", "Garage", nil, "Yard"])
        // Only its name tells that this one is there.
        #expect(devices.map(\.controlTransport) == [.http, .http, .http, nil])
        #expect(reports.last?.tried == 1)
        #expect(names.isClosed)
        // Asked once more, in case an answer was lost.
        #expect(names.asked.count { $0 == "192.0.2.4" } == 2)
        #expect(names.asked.count { $0 == "192.0.2.6" } == 1)
    }

    @Test("a camera is shown as soon as it is found")
    @MainActor
    func rowsAppear() async {
        let (_, reports) = await scan((1...100).map { "192.0.2.\($0)" }, web: ["192.0.2.1", "192.0.2.90"], names: nil)
        #expect(reports.contains { $0.devices.count == 1 && $0.tried < 1 })
        #expect(reports.last?.devices.count == 2)
        #expect(zip(reports, reports.dropFirst()).allSatisfy { $0.tried <= $1.tried })
    }

    @Test("hubs come first, then the addresses in the order of numbers")
    @MainActor
    func order() async {
        let hosts = ["192.0.2.10", "192.0.2.9", "192.0.2.200", "192.0.2.30"]
        let names = Names(["192.0.2.200": "Reolink Home Hub Pro", "192.0.2.9": "Hub"])
        let (devices, _) = await scan(hosts, web: Set(hosts), bonjour: ["192.0.2.30": "RLN8-410"], names: names)
        #expect(devices.map(\.host) == ["192.0.2.30", "192.0.2.200", "192.0.2.9", "192.0.2.10"])
        // A camera may well be called "Hub".
        #expect(devices.map(\.isHub) == [true, true, false, false])
    }

    @Test("closing the form ends the scan and gives the port back")
    @MainActor
    func canceled() async {
        let names = Names([:]), hosts = (1...100).map { "192.0.2.\($0)" }
        let scan = CameraScan(hosts: hosts, probe: { _ in
            // safe: canceled when the scan ends.
            try? await Task.sleep(for: .seconds(3600))
            return nil
        }, bonjourNames: { [:] }, names: names)
        let running = Task { await scan.run(bonjourFirst: false) { _ in } }
        while names.asked.count < CameraDiscovery.concurrentProbeLimit { await Task.yield() }
        // Never more than that at once.
        #expect(names.asked.count == CameraDiscovery.concurrentProbeLimit)
        running.cancel()
        await running.value
        #expect(names.isClosed)
    }
}
