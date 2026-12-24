import Testing
import Foundation
@testable import AppShared
import ReolinkAPI

/// 0.6.0 Slice 15c — `CameraListPersistence` is the carve-out of
/// CameraStore's iCloud encode / decode boundary. Tests exercise the
/// pure JSON path against an in-memory backend so the developer's
/// real iCloud storage stays untouched.
@MainActor
@Suite("CameraListPersistence")
struct CameraListPersistenceTests {

    // MARK: - Helpers

    /// In-memory `Backend` that lets each test see its own bytes.
    final class InMemoryBackend: CameraListPersistence.Backend {
        var buffer: Data?
        func read() -> Data? { buffer }
        func write(_ data: Data) { buffer = data }
        func conflict() -> CameraListPersistence.Conflict? { nil }
        func inOneStep(_ body: () throws -> Void) throws { try body() }
    }

    private func makeEntry(name: String) -> CameraEntry {
        CameraEntry(
            id: UUID(),
            displayName: name,
            host: "10.0.0.1",
            port: 80,
            username: "admin",
            useHTTPS: false,
            preferredCodec: .h264
        )
    }

    // MARK: - Round trips

    @Test("update → load round-trips a one-entry list")
    func roundTripSingle() throws {
        let backend = InMemoryBackend()
        let persistence = CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil))
        let entry = makeEntry(name: "Front Door")

        try persistence.update { _ in [entry] }
        let loaded = try persistence.load()
        try? #require(loaded != nil)
        #expect(loaded?.count == 1)
        #expect(loaded?.first?.id == entry.id)
        #expect(loaded?.first?.displayName == "Front Door")
    }

    @Test("update → load round-trips a multi-entry list and preserves order")
    func roundTripMulti() throws {
        let backend = InMemoryBackend()
        let persistence = CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil))
        let a = makeEntry(name: "A")
        let b = makeEntry(name: "B")
        let c = makeEntry(name: "C")

        try persistence.update { _ in [a, b, c] }
        let loaded = try persistence.load() ?? []
        #expect(loaded.map(\.id) == [a.id, b.id, c.id])
    }

    @Test("load returns nil when the backend is empty")
    func loadFromEmpty() throws {
        let backend = InMemoryBackend()
        let persistence = CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil))
        #expect(try persistence.load() == nil)
    }

    @Test("load throws when the backend has malformed bytes")
    func loadMalformed() {
        let backend = InMemoryBackend()
        backend.buffer = Data([0xff, 0xfe, 0xfd])
        let persistence = CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil))
        #expect(throws: (any Error).self) { try persistence.load() }
    }
}
