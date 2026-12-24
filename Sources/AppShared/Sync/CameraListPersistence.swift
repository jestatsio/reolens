import Foundation
import OSLog

private let log = Logger(subsystem: "com.reolens.app", category: "camera-list-persist")

/// 0.6.0 Slice 15c — list-persistence carve-out from CameraStore.
///
/// Owns the JSON encode/decode boundary around the iCloud-backed
/// camera list. CameraStore previously held this inline as
/// `load()` / `save()` / `reloadFromStorageIfChanged()` private
/// methods entangled with the rest of its state. Extracting them
/// gives:
///
/// - Unit-testable encode/decode without spinning
///   the whole CameraStore + iCloud-KVS / NSMetadataQuery harness.
/// - A clear seam for future migrations: e.g. adopting versioned-
///   Codable for `[CameraEntry]` only touches this file.
/// - A backend abstraction (`Backend` protocol) so tests can stub
///   the read/write side without poking the real
///   `ICloudCameraStorage`.
///
/// `@MainActor`-isolated because the production backend
/// (`ICloudCameraStorage`) is — and because callers (`CameraStore`'s
/// `load` / `save` / `reloadFromStorageIfChanged`) run on the main
/// actor. Tests can construct an instance from any context and
/// dispatch through `MainActor.run`.
@MainActor
public struct CameraListPersistence {

    /// Storage surface. Production conformance is
    /// `ICloudCameraStorageBackend` which forwards to the existing
    /// `ICloudCameraStorage.shared` singleton; tests substitute an
    /// in-memory implementation.
    public protocol Backend {
        /// Nil when there is no list. Throws when there is one that can't be read.
        @MainActor func read() throws -> Data?
        @MainActor func write(_ data: Data) throws
        /// False while iCloud may still have a list that `read` doesn't see. Default: true.
        @MainActor var iCloudHasAnswered: Bool { get }
        /// The list from before iCloud. Default: none.
        @MainActor func legacyList() throws -> Data?
        /// Call `handler` when another device changes the list, and once when
        /// iCloud has answered. Default: never.
        @MainActor func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void)
    }

    /// Shared production instance — uses the iCloud backend.
    public static let shared = CameraListPersistence(backend: ICloudCameraStorageBackend.shared)

    private let backend: any Backend
    private let errors: AppErrorRecorder

    public init(backend: any Backend, errors: AppErrorRecorder = .shared) {
        self.backend = backend
        self.errors = errors
    }

    func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) {
        backend.observeRemoteChanges(handler)
    }

    /// The saved list. Nil when there is none yet (first launch). Throws when
    /// there is one that can't be read or decoded, e.g. because iCloud hasn't
    /// brought it or a newer version wrote it.
    ///
    /// With `adoptingLegacy`, a missing list is replaced by the one from
    /// before iCloud, but only once iCloud has said that it has none.
    public func load(adoptingLegacy: Bool = false) throws -> [CameraEntry]? {
        do {
            if let data = try backend.read() { return try decode(data) }
            guard adoptingLegacy, let old = try backend.legacyList() else { return nil }
            guard backend.iCloudHasAnswered else { throw CocoaError(.ubiquitousFileUnavailable) }
            let entries = try decode(old)
            try backend.write(old)
            return entries
        } catch {
            log.error("Couldn't read the camera list: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            errors.recordUnreadable(URL(filePath: "cameras.json"), error, context: "cameraList.load")
            throw error
        }
    }

    private func decode(_ data: Data) throws -> [CameraEntry] {
        try JSONDecoder().decode([CameraEntry].self, from: data)
    }

    /// Save the list. Throws, and leaves the saved one alone, when that one
    /// can't be read, may still be on its way, or can't be written.
    public func save(_ entries: [CameraEntry]) throws {
        let stored = try load()
        do {
            guard stored != nil || backend.iCloudHasAnswered else { throw CocoaError(.ubiquitousFileUnavailable) }
            try backend.write(JSONEncoder().encode(entries))
        } catch {
            log.error("Couldn't save the camera list: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            Task { await errors.record(.persistence(.write(path: "cameras.json")), context: "cameraList.save") }
            throw error
        }
    }
}

public extension CameraListPersistence.Backend {
    var iCloudHasAnswered: Bool { true }
    func legacyList() -> Data? { nil }
    func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) {}
}

// MARK: - Production backend

/// Forwards reads / writes to the existing `ICloudCameraStorage`
/// singleton so the migration is byte-for-byte equivalent to the
/// pre-Slice-15c behaviour.
@MainActor
public struct ICloudCameraStorageBackend: CameraListPersistence.Backend {
    public static let shared = ICloudCameraStorageBackend()
    public func read() throws -> Data? { try ICloudCameraStorage.shared.read() }
    public func write(_ data: Data) throws { try ICloudCameraStorage.shared.write(data) }
    public var iCloudHasAnswered: Bool { ICloudCameraStorage.shared.iCloudHasAnswered }
    public func legacyList() throws -> Data? { try ICloudCameraStorage.shared.legacyList() }
    public func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) {
        ICloudCameraStorage.shared.observeRemoteChanges(handler)
    }
}
