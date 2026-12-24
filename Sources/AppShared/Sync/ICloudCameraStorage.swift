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
        let status = try? currentURL.promisedItemResourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        if status?.ubiquitousItemDownloadingStatus == .notDownloaded {
            try FileManager.default.startDownloadingUbiquitousItem(at: currentURL)
            throw CocoaError(.ubiquitousFileUnavailable)
        }
        let data = try Data.saved(at: currentURL) { file in
            var coordError: NSError?
            var result: Result<Data, any Error> = .failure(CocoaError(.fileReadUnknown))
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: file, options: [], error: &coordError) { url in
                result = Result { try Data(contentsOf: url) }
            }
            if let coordError { throw coordError }
            return try result.get()
        }
        // iCloud can name a file before anything of it is on this device.
        if data == nil, iCloudNamesTheList { throw CocoaError(.ubiquitousFileUnavailable) }
        return data
    }

    /// Goes by the folder's name, so a copy that someone put in a subfolder doesn't count.
    private var iCloudNamesTheList: Bool {
        (metadataQuery?.results as? [NSMetadataItem] ?? []).contains {
            let file = $0.value(forAttribute: NSMetadataItemURLKey) as? URL
            return file?.deletingLastPathComponent().lastPathComponent == "Documents"
        }
    }

    /// One-shot coordinated atomic-replace write. Other devices observing
    /// the file will see a single complete update, never a torn write.
    package func write(_ data: Data) throws {
        var coordError: NSError?
        var result: Result<Void, any Error> = .failure(CocoaError(.fileWriteUnknown))
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: currentURL, options: .forReplacing, error: &coordError) { url in
            result = Result { try data.write(to: url, options: .atomic) }
        }
        if let coordError { throw coordError }
        try result.get()
    }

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
        query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, Self.fileName)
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
