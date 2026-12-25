import Foundation
import ReolinkAPI

/// The name that a clip is saved or shared under.
public enum RecordingExportRouter {
    /// Filesystem-safe basename for the exported clip. Used by
    /// `.fileExporter`'s `defaultFilename` parameter and by
    /// `ShareLink`'s `suggestedFileName`.
    public static func suggestedBasename(
        for recording: PlayableRecording,
        quality: RecordingQuality
    ) -> String {
        let start = recording.startDate ?? Date()
        let raw = ClipExportCoordinator.suggestedFilename(
            cameraName: recording.cameraName,
            start: start
        )
        let qualityTag = quality == .high ? "HD" : "SD"
        return "\(raw)_\(qualityTag)"
    }

    /// Suggested filename including extension. Used by
    /// `.fileExporter` document factories that expect a name with
    /// suffix.
    public static func suggestedFilename(
        for recording: PlayableRecording,
        quality: RecordingQuality
    ) -> String {
        suggestedBasename(for: recording, quality: quality) + ".mp4"
    }
}
