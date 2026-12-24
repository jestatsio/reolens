import Foundation
import OSLog
import CryptoKit
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.app", category: "thumbcache")

/// The saved pictures of recorded clips, one folder per camera under
/// `~/Library/Caches/Reolens/thumbs/`. Over the limit, the picture that
/// wasn't looked at for the longest time goes first, whichever camera it is,
/// until a tenth of the room is free again.
///
/// It doesn't take pictures itself: callers hand it the JPEG.
public actor ThumbnailCache {

    public static let shared = ThumbnailCache()

    private let directory: URL
    private let capacityBytes: UInt64
    private var removedLooseFiles = false
    /// What the pictures take up. Counted at a write and then kept up to
    /// date, so that not every write has to list them all. Nil until counted.
    private var total: UInt64?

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
        // safe: there is usually none to replace.
        let replaced = UInt64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: file, options: .atomic)
        } catch {
            // Codes only: the error's text can name the file.
            log.warning("Picture write failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            return
        }
        if let counted = total {
            total = counted - min(counted, replaced) + UInt64(jpeg.count)
        } else {
            total = savedPictures().reduce(UInt64(0)) { $0 + $1.size }
        }
        evictIfNeeded()
    }

    func purge(camera: UUID) {
        // safe: a camera without pictures has no folder.
        guard (try? FileManager.default.removeItem(at: folder(for: camera))) != nil else { return }
        total = nil
    }

    /// Removes the pictures of every camera that isn't in `cameras`. Only
    /// folders named after a camera ID are touched.
    func purge(keeping cameras: Set<UUID>) {
        for item in contents(of: directory)
        where (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            guard let camera = UUID(uuidString: item.lastPathComponent), !cameras.contains(camera) else { continue }
            purge(camera: camera)
        }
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
            // safe: one that stays is tried again at the first write after the next launch.
            try? FileManager.default.removeItem(at: item)
        }
    }

    private func savedPictures() -> [(file: URL, size: UInt64, used: Date)] {
        var pictures: [(file: URL, size: UInt64, used: Date)] = []
        for folder in contents(of: directory) {
            for file in contents(of: folder) {
                // safe: one that can't be read now is counted at a later listing.
                guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { continue }
                pictures.append((file, UInt64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
            }
        }
        return pictures
    }

    private func evictIfNeeded() {
        guard let counted = total, counted > capacityBytes else { return }
        // Some room to spare, or a full cache would list all its files at every write.
        let goal = capacityBytes - capacityBytes / 10
        let pictures = savedPictures()
        var left = pictures.reduce(UInt64(0)) { $0 + $1.size }
        for picture in pictures.sorted(by: { $0.used < $1.used }) {
            if left <= goal { break }
            // safe: one that can't be removed still counts, and is tried again later.
            guard (try? FileManager.default.removeItem(at: picture.file)) != nil else { continue }
            left -= picture.size
        }
        total = left
    }
}
