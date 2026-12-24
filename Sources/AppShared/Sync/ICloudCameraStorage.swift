import Foundation
import OSLog

private let log = Logger(subsystem: "com.reolens.app", category: "icloud")

/// File-level iCloud Drive helper for `cameras.json`.
///
/// Resolves the app's ubiquity container, performs coordinated reads/writes
/// via `NSFileCoordinator`, and observes remote changes via `NSMetadataQuery`
/// so the in-memory model refreshes when another device (Mac/iPad/iPhone)
/// edits the file.
///
/// Falls back to a per-device local URL under Application Support when
/// iCloud is unavailable (user signed out, entitlement missing in a
/// sideloaded build, etc.). Callers do not special-case which storage is
/// active — the same `read()` / `write(_:)` API works for both.
@MainActor
package final class ICloudCameraStorage {
    package static let shared = ICloudCameraStorage()

    /// Visible to callers so the legacy `CameraStore.storageURL` can be
    /// kept around for logging / diagnostics. Path inside the ubiquity
    /// container is `Documents/cameras.json`; everything under
    /// `Documents/` is visible in the user's iCloud Drive Files app.
    package private(set) var currentURL: URL
    package var isUsingICloud: Bool { currentURL.path.contains("Mobile Documents") }

    /// False until iCloud has listed the files it knows. A list that is
    /// missing before that may still exist.
    package private(set) var iCloudHasAnswered = false
    private var searchStarted: ContinuousClock.Instant?

    /// Whether to save a new list when there is none. iCloud normally answers
    /// at once; if it doesn't, a new user can still add a camera after ten seconds.
    /// A list that shows up even later is joined with theirs.
    package func mayStartList(at now: ContinuousClock.Instant = .now) -> Bool {
        iCloudHasAnswered || searchStarted.map { $0.duration(to: now) >= .seconds(10) } ?? false
    }

    private static let fileName = "cameras.json"
    /// Where the file is while `inOneStep` holds it. A second coordinator would wait for the first forever.
    private var heldURL: URL?
    private var metadataQuery: NSMetadataQuery?
    private var remoteChangeHandler: (@MainActor () -> Void)?
    private var observers: [any NSObjectProtocol] = []

    private init() {
        let fm = FileManager.default
        if let cloudRoot = fm.url(forUbiquityContainerIdentifier: nil) {
            let docs = cloudRoot.appendingPathComponent("Documents", isDirectory: true)
            try? fm.createDirectory(at: docs, withIntermediateDirectories: true)
            self.currentURL = docs.appendingPathComponent(Self.fileName)
            log.info("Using iCloud storage")
        } else {
            self.currentURL = Self.localFallbackURL()
            self.iCloudHasAnswered = true
            log.info("iCloud unavailable; using local storage")
        }
    }

    /// For tests: a plain file, outside iCloud.
    package init(file: URL, iCloudHasAnswered: Bool = true) {
        currentURL = file
        self.iCloudHasAnswered = iCloudHasAnswered
    }

    /// One-shot coordinated read. Nil when there is no list yet. Throws when
    /// there is one that can't be read; whoever gets an error must not save
    /// over it. Blocks while another device's change is being put in place, so
    /// we never see a partial file, but doesn't wait for a file that isn't here:
    /// it asks for the download, and iCloud's report starts the next try.
    package func read() throws -> Data? {
        try requireDownloaded(currentURL)
        let data = if let heldURL {
            try Data.saved(at: heldURL) { try Data(contentsOf: $0) }
        } else {
            try Data.saved(at: currentURL) { file in
                var coordError: NSError?
                var result: Result<Data, any Error> = .failure(CocoaError(.fileReadUnknown))
                NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: file, options: [], error: &coordError) { url in
                    result = Result { try Data(contentsOf: url) }
                }
                if let coordError { throw coordError }
                return try result.get()
            }
        }
        // iCloud can name a file before anything of it is on this device.
        if data == nil, iCloudNamesTheList { throw CocoaError(.ubiquitousFileUnavailable) }
        return data
    }

    private func requireDownloaded(_ file: URL) throws {
        guard downloadStatus(of: file) == .notDownloaded else { return }
        try FileManager.default.startDownloadingUbiquitousItem(at: file)
        throw CocoaError(.ubiquitousFileUnavailable)
    }

    /// Nil outside iCloud.
    private func downloadStatus(of file: URL) -> URLUbiquitousItemDownloadingStatus? {
        var file = file
        file.removeAllCachedResourceValues()
        return try? file.promisedItemResourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
    }

    private var iCloudNamesTheList: Bool { filesInICloud.contains { $0.lastPathComponent == Self.fileName } }

    /// What our search finds, here or not. Goes by the folder's name, so a
    /// copy that someone put in a subfolder doesn't count.
    private var filesInICloud: [URL] {
        (metadataQuery?.results as? [NSMetadataItem] ?? [])
            .compactMap { $0.value(forAttribute: NSMetadataItemURLKey) as? URL }
            .filter { $0.deletingLastPathComponent().lastPathComponent == "Documents" }
    }

    /// Runs `body` while nobody else, iCloud included, can change the file.
    /// `read()` and `write(_:)` work inside.
    package func inOneStep(_ body: () throws -> Void) throws {
        try requireDownloaded(currentURL)  // the coordinator would wait for the download
        var coordError: NSError?
        var result: Result<Void, any Error> = .failure(CocoaError(.fileWriteUnknown))
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: currentURL, options: .forMerging, error: &coordError) { url in
            // Renamed while we waited: this isn't the list any more.
            guard url.lastPathComponent == currentURL.lastPathComponent else { return }
            heldURL = url
            defer { heldURL = nil }
            result = Result { try body() }
        }
        if let coordError { throw coordError }
        try result.get()
    }

    /// Atomic write. Other devices observing the file will see a single
    /// complete update, never a torn write.
    package func write(_ data: Data) throws {
        guard let heldURL else { return try inOneStep { try write(data) } }
        try data.write(to: heldURL, options: .atomic)
    }

    /// The lists that iCloud kept because two devices saved at the same time.
    /// Nil when there are none, as always outside iCloud.
    package func conflict() -> CameraListPersistence.Conflict? {
        let versions = (NSFileVersion.unresolvedConflictVersionsOfItem(at: currentURL) ?? []).map { version in
            CameraListPersistence.Conflict.Version(date: version.modificationDate) {
                // Reading one that isn't here would wait for the download.
                guard version.hasLocalContents else { throw CocoaError(.ubiquitousFileUnavailable) }
                return try Data(contentsOf: version.url)
            } markResolved: {
                version.isResolved = true
                // Otherwise it stays in iCloud and uses the person's storage.
                try? version.remove()
            }
        }
        // Two devices that each created the list don't get versions. iCloud
        // renames one to "cameras 2.json" (Apple's Technical Note TN2336).
        let renamed = filesInICloud.filter { $0.lastPathComponent.wholeMatch(of: /cameras \d+\.json/) != nil }.map { file in
            CameraListPersistence.Conflict.Version(date: savedDate(of: file)) {
                try self.requireDownloaded(file)
                return try Data(contentsOf: file)
            } markResolved: {
                // Not coordinated: a second coordinator inside a step could wait forever.
                try? FileManager.default.removeItem(at: file)
            }
        }
        guard !(versions + renamed).isEmpty else { return nil }
        return .init(
            fileDate: savedDate(of: currentURL),
            isSettled: downloadStatus(of: currentURL).map { $0 == .current } ?? true,
            versions: versions + renamed)
    }

    private func savedDate(of file: URL) -> Date? { NSFileVersion.currentVersionOfItem(at: file)?.modificationDate }

    /// Subscribe to remote-change notifications. Handler fires on the
    /// main actor when another device pushes a change (download finished,
    /// metadata changed). Also fires once on initial gather so the
    /// caller can reconcile any updates that landed while the app was
    /// off. Only meaningful when `isUsingICloud == true`.
    package func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) {
        remoteChangeHandler = handler
        guard isUsingICloud, metadataQuery == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "cameras*.json")  // see `conflict()`
        observe(query)
        query.start()
    }

    /// Takes iCloud's answers from this search. Separate from
    /// `observeRemoteChanges`, so that tests can answer in iCloud's place.
    package func observe(_ query: NSMetadataQuery) {
        metadataQuery = query
        searchStarted = .now
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == .NSMetadataQueryDidFinishGathering { self?.iCloudHasAnswered = true }
                    self?.remoteChangeHandler?()
                }
            })
        }
    }

    /// The list this device kept before it used iCloud. It stays where it
    /// is, in case the user disables iCloud later.
    package func legacyList() throws -> Data? {
        isUsingICloud ? try Data.saved(at: Self.localFallbackURL()) : nil
    }

    private static func localFallbackURL() -> URL {
        let fm = FileManager.default
        // safe: fallback URL builder; Application Support is always
        // available on supported platforms — the `??` below covers the
        // unreachable sandboxed-test case.
        let appSupport = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport?.appendingPathComponent("Reolens", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Reolens", isDirectory: true)
        // safe: idempotent makeDir; existing-dir is the common case.
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileName)
    }
}
