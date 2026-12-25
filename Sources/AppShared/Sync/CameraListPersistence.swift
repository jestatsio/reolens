import Foundation
import OSLog
import ReolinkAPI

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
public final class CameraListPersistence {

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
        /// Whether a new list may be saved when `read` finds none. Default: once iCloud has answered.
        @MainActor var mayStartList: Bool { get }
        /// The list from before iCloud. Default: none.
        @MainActor func legacyList() throws -> Data?
        /// The lists that iCloud kept beside the saved one. Nil when there are none.
        /// No default here and for `inOneStep`: a forgotten one would lose cameras silently.
        @MainActor func conflict() -> Conflict?
        /// Runs `body` so that no other device's list comes between what it
        /// reads and what it writes.
        @MainActor func inOneStep(_ body: () throws -> Void) throws
        /// Call `handler` when another device changes the list, and once when
        /// iCloud has answered. Default: never.
        @MainActor func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void)
    }

    /// Two devices saved the list at the same time. iCloud can't join them: it
    /// picks one as the file and keeps the others.
    public struct Conflict {
        /// When the file was saved.
        let fileDate: Date?
        /// False while iCloud knows a newer file that isn't here yet. The one
        /// that is here can then be one of `versions`, about to be replaced.
        let isSettled: Bool
        let versions: [Version]

        public struct Version {
            let date: Date?
            let read: @MainActor () throws -> Data
            /// Tells iCloud that the file has everything this version has.
            let markResolved: @MainActor () -> Void
        }
    }

    /// Shared production instance — uses the iCloud backend.
    public static let shared = CameraListPersistence(backend: ICloudCameraStorageBackend.shared)

    private let backend: any Backend
    private let errors: AppErrorRecorder
    /// Whether the last try to read failed. The hub tries every minute, and the
    /// error log has room for 500 entries.
    private var readFailed = false
    /// The same for a joined or old local list that couldn't be saved.
    private var joinFailed = false
    /// Whether the last read saw the whole list, as far as this device can tell:
    /// the file, after iCloud had answered, with every kept version joined. While
    /// iCloud keeps no other version, a file that is here counts, even if a newer
    /// one is on its way. Only then does a camera that isn't in it count as removed.
    private(set) var lastReadWasComplete = false

    public init(backend: any Backend, errors: AppErrorRecorder = .shared) {
        self.backend = backend
        self.errors = errors
    }

    func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) {
        backend.observeRemoteChanges(handler)
    }

    /// The list as it was found.
    private struct Saved {
        /// What the file holds, nil when there is none.
        var file: [CameraEntry]?
        /// The same, joined with the versions iCloud kept. Without either, the old local list.
        var list: [CameraEntry]?
        /// The versions that `list` has everything of.
        var joined: [Conflict.Version] = []
        var isSettled = true
    }

    /// The saved list. Nil when there is none yet (first launch). Throws when
    /// there is one that can't be read or decoded, e.g. because iCloud hasn't
    /// brought it or a newer version wrote it.
    ///
    /// When iCloud kept other versions of it, all are joined, and the result
    /// is saved. When only those are left, they are joined with `known`, the
    /// cameras on the caller's screen, but not saved: the list itself may still
    /// come. When there is nothing at all, on screen either, the list from
    /// before iCloud is used, but only once iCloud has said that it has none.
    /// It is saved as the new list only with `savesOldList`: the file may be
    /// missing just for a moment, and only the store knows what is on screen.
    public func load(known: [CameraEntry] = [], savesOldList: Bool = false) throws -> [CameraEntry]? {
        let saved = try read(known: known)
        func maySave(_ saved: Saved) -> Bool { saved.isSettled && (saved.file != nil || savesOldList) }
        guard maySave(saved), saved.list != saved.file || !saved.joined.isEmpty else { return saved.list }
        do {
            return try save(known: known, isChange: false) { maySave($0) ? $0.list : nil } ?? saved.list
        } catch where saved.file != nil {
            // The versions are still there, so the next try joins them again.
            return saved.list
        }
    }

    private func read(known: [CameraEntry]) throws -> Saved {
        lastReadWasComplete = false
        do {
            var saved = Saved()
            let data = try backend.read()
            saved.file = try data.map(decode)
            saved.list = saved.file
            let conflict = backend.conflict()
            if let conflict { join(conflict, to: saved.file ?? known, data, in: &saved) }
            if saved.file == nil, saved.joined.isEmpty {
                saved.list = known.isEmpty ? try legacyList() : nil
            }
            readFailed = false
            lastReadWasComplete = backend.iCloudHasAnswered && saved.file != nil && saved.isSettled
                && saved.joined.count == conflict?.versions.count ?? 0
            return saved
        } catch {
            log.error("Couldn't read the camera list: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            if !readFailed {
                errors.recordUnreadable(URL(filePath: "cameras.json"), error, context: "cameraList.load")
            }
            readFailed = true
            throw error
        }
    }

    /// Adds every camera that is in a version but not in the file. Of two
    /// states of one camera, the one from the list that was saved last wins.
    ///
    /// The age of a version doesn't matter, because the file can be the outdated
    /// one. So a camera that was removed may come back once. Only a camera that is
    /// in the list under another ID is left out: it was added a second time.
    private func join(_ conflict: Conflict, to file: [CameraEntry], _ fileData: Data?, in saved: inout Saved) {
        var lists: [(date: Date, data: Data, cameras: [CameraEntry])] = []
        for version in conflict.versions {
            do {
                let data = try version.read()
                let cameras = try decode(data)
                lists.append((version.date ?? .distantPast, data, cameras))
                saved.joined.append(version)
            } catch {
                // It stays with iCloud, for a later try or a newer version of the app.
                log.error("Couldn't read a kept camera list: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            }
        }
        // Where the dates don't decide, the content does, so that every device gets the same order.
        lists.sort { $0.date == $1.date ? $0.data.lexicographicallyPrecedes($1.data) : $0.date > $1.date }
        let newer = lists.prefix { $0.date > conflict.fileDate ?? .distantFuture }
        let newestFirst = newer.flatMap(\.cameras) + file + lists.dropFirst(newer.count).flatMap(\.cameras)
        var list = file
        for camera in newestFirst where !list.contains(where: {
            $0.id == camera.id || $0.isAt(camera)
        }) { list.append(camera) }
        saved.list = list.map { camera in
            var newest = newestFirst.first { $0.id == camera.id } ?? camera
            // Without a fingerprint, the next connection would trust any certificate.
            // It belongs to the address, so one from a camera that was left out counts, too.
            newest.tlsFingerprint = newest.tlsFingerprint ?? newestFirst.first {
                $0.tlsFingerprint != nil && $0.isAt(host: newest.host, port: newest.port, username: $0.username)
            }?.tlsFingerprint
            return newest
        }
        // The same bytes are the same save: ours lost, and the list that won isn't here yet.
        // Only empty lists are the same without that.
        saved.isSettled = fileData != nil && conflict.isSettled
            && !lists.contains { $0.data == fileData && !$0.cameras.isEmpty }
    }

    private func legacyList() throws -> [CameraEntry]? {
        guard let old = try backend.legacyList() else { return nil }
        guard backend.iCloudHasAnswered else { throw CocoaError(.ubiquitousFileUnavailable) }
        do {
            return try decode(old)
        } catch {
            // Nothing will repair it, so it must not keep the person from starting anew.
            log.error("Ignoring the old local list: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            return nil
        }
    }

    private func decode(_ data: Data) throws -> [CameraEntry] {
        try JSONDecoder().decode([CameraEntry].self, from: data)
    }

    /// Builds the new list from the saved one and saves it. Throws, and leaves
    /// the saved one alone, when that one can't be read, may still be on its
    /// way, or can't be written. `change` runs only when it could be read.
    @discardableResult
    func update(known: [CameraEntry] = [], _ change: ([CameraEntry]?) -> [CameraEntry]) throws -> [CameraEntry] {
        try save(known: known, isChange: true) { saved in
            let entries = change(saved.list)
            guard saved.file != nil || backend.mayStartList else { throw CocoaError(.ubiquitousFileUnavailable) }
            return entries
        } ?? []
    }

    /// Reads the list and saves what `change` makes of it, in one step.
    /// If that is nil, everything stays as it is.
    private func save(
        known: [CameraEntry], isChange: Bool, _ change: (Saved) throws -> [CameraEntry]?
    ) throws -> [CameraEntry]? {
        var entries: [CameraEntry]?
        do {
            try backend.inOneStep {
                let saved = try read(known: known)
                entries = try change(saved)
                guard let entries else { return }
                if isChange || entries != saved.file {
                    try backend.write(JSONEncoder().encode(entries))
                }
                guard !saved.joined.isEmpty else { return }
                for version in saved.joined { version.markResolved() }
                log.info("Joined \(saved.joined.count, privacy: .public) kept camera lists with the current one")
            }
            joinFailed = false
            return entries
        } catch {
            if !readFailed, isChange || !joinFailed {
                if !isChange { joinFailed = true }
                log.error("Couldn't save the camera list: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                Task { await errors.record(.persistence(.write(path: "cameras.json")), context: "cameraList.save") }
            }
            throw error
        }
    }
}

public extension CameraListPersistence.Backend {
    var iCloudHasAnswered: Bool { true }
    @MainActor var mayStartList: Bool { iCloudHasAnswered }
    func legacyList() -> Data? { nil }
    func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) {}
}

// MARK: - Production backend

/// Forwards everything to the `ICloudCameraStorage` singleton.
@MainActor
public struct ICloudCameraStorageBackend: CameraListPersistence.Backend {
    public static let shared = ICloudCameraStorageBackend()
    public func read() throws -> Data? { try ICloudCameraStorage.shared.read() }
    public func write(_ data: Data) throws { try ICloudCameraStorage.shared.write(data) }
    public func conflict() -> CameraListPersistence.Conflict? { ICloudCameraStorage.shared.conflict() }
    public func inOneStep(_ body: () throws -> Void) throws { try ICloudCameraStorage.shared.inOneStep(body) }
    public var iCloudHasAnswered: Bool { ICloudCameraStorage.shared.iCloudHasAnswered }
    public var mayStartList: Bool { ICloudCameraStorage.shared.mayStartList() }
    public func legacyList() throws -> Data? { try ICloudCameraStorage.shared.legacyList() }
    public func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) {
        ICloudCameraStorage.shared.observeRemoteChanges(handler)
    }
}
