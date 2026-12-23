import Foundation

public extension CameraAPI {
    /// Save a clip in `folder` as `<camera> <clip>.mp4` and return the file.
    /// Never replaces a file: a taken name gets a number instead.
    func saveRecording(_ id: CameraID, channel: Int, _ recording: RecordingID, in folder: URL) async throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("reolens-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await recordingDownload(id, channel: channel, recording, to: temporary)
        let channels = try await channels(id)
        let channelName = channels.count > 1 ? channels.first { $0.id == channel }?.name : nil
        let cameraName = if let channelName { channelName } else { try await camera(id).displayName }
        let name = clipFileName(cameraName: cameraName, recording: recording)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for number in 1...1000 {
                let file = folder.appendingPathComponent(number == 1 ? "\(name).mp4" : "\(name) \(number).mp4")
                do {
                    try FileManager.default.moveItem(at: temporary, to: file)
                    return file
                } catch CocoaError.fileWriteFileExists {
                    continue
                }
            }
        } catch {
            // Falls through: the raw error would add nothing a user can act on.
        }
        throw APIError(code: "write_failed", message: "Could not save the clip in \(folder.path)", status: 500)
    }
}

/// Where clips are saved: `Reolens` in the user's Downloads folder.
public var defaultClipsFolder: URL {
    URL.downloadsDirectory.appendingPathComponent("Reolens", isDirectory: true)
}

/// A file name from two values the camera controls, so neither can add a
/// folder, hide the file, or make the name too long.
func clipFileName(cameraName: String, recording: RecordingID) -> String {
    let clip = (recording as NSString).lastPathComponent
    let stem = clip.lowercased().hasSuffix(".mp4") ? String(clip.dropLast(4)) : clip
    let unsafe = CharacterSet(charactersIn: "/\\:").union(.controlCharacters).union(.newlines)
    let name = "\(cameraName.prefix(60)) \(stem.prefix(120))"
        .components(separatedBy: unsafe).joined(separator: "-")
        .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return name.isEmpty ? "clip" : name
}
