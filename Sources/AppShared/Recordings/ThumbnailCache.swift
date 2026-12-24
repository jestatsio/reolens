import Foundation
import OSLog
import CryptoKit
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.app", category: "thumbcache")

/// The saved pictures of recorded clips, one folder per camera under
/// `~/Library/Caches/Reolens/thumbs/`. Over the limit, the picture that
/// wasn't looked at for the longest time goes first, whichever camera it is.
///
/// It doesn't take pictures itself: callers hand it the JPEG.
public actor ThumbnailCache {

    public static let shared = ThumbnailCache()

    private let directory: URL
    private let capacityBytes: UInt64
    private var removedLooseFiles = false

    /// Tests pass `directory`, so they stay out of the user's caches.
    init(directory: URL? = nil, capacityBytes: UInt64 = 500 * 1024 * 1024) {
        self.directory = directory ?? URL.cachesDirectory.appending(path: "Reolens/thumbs")
        self.capacityBytes = capacityBytes
    }

    func read(camera: UUID, channel: Int, clip: String) -> Data? {
        let file = pictureFile(camera: camera, channel: channel, clip: clip)
        // safe: a picture that isn't there or can't be read is taken again.
        guard let data = try? Data(contentsOf: file) else { return nil }
        // The modification date is when it was last looked at.
        // safe: if it can't be set, the picture only goes earlier than it should.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func write(_ jpeg: Data, camera: UUID, channel: Int, clip: String) {
        removeLooseFiles()
        let file = pictureFile(camera: camera, channel: channel, clip: clip)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: file, options: .atomic)
        } catch {
            // Codes only: the error's text can name the file.
            log.warning("Picture write failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            return
        }
        evictIfNeeded()
    }

    func purge(camera: UUID) {
        // safe: a camera without pictures has no folder.
        try? FileManager.default.removeItem(at: folder(for: camera))
    }

    private func folder(for camera: UUID) -> URL {
        directory.appending(path: camera.uuidString)
    }

    /// The name is a hash, so it says nothing about the clip.
    private func pictureFile(camera: UUID, channel: Int, clip: String) -> URL {
        let digest = SHA256.hash(data: Data("\(channel)|\(clip)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return folder(for: camera).appending(path: String(hex.prefix(32)))
    }

    private func contents(of folder: URL) -> [URL] {
        // safe: a folder that isn't there or can't be read has nothing to remove.
        (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        )) ?? []
    }

    /// Before 0.11 the pictures lay directly in `directory`. Nothing reads
    /// them anymore.
    private func removeLooseFiles() {
        guard !removedLooseFiles else { return }
        removedLooseFiles = true
        for item in contents(of: directory)
        where (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == false {
            // safe: a file that stays only takes up room until the system clears caches.
            try? FileManager.default.removeItem(at: item)
        }
    }

    private func evictIfNeeded() {
        var pictures: [(file: URL, size: UInt64, used: Date)] = []
        for folder in contents(of: directory) {
            for file in contents(of: folder) {
                // safe: one that can't be read now is counted at a later write.
                guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { continue }
                pictures.append((file, UInt64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
            }
        }
        var total = pictures.reduce(0) { $0 + $1.size }
        for picture in pictures.sorted(by: { $0.used < $1.used }) {
            if total <= capacityBytes { break }
            // safe: one that can't be removed is tried again at the next write.
            try? FileManager.default.removeItem(at: picture.file)
            total -= picture.size
        }
    }
}
