import AVFoundation

/// A short video file, kept in memory to be played over and over.
///
/// shortcut: each frame waits for the time it is shown, so B-frames would come
/// late. Wait for the decode time instead once a file has them.
struct LoopingFile: Sendable {
    let frames: [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>]
    private let length: CMTime

    /// `next()` holds its thread until the system has read on, and the system
    /// needs a thread for that too. With one file per core on Swift's shared
    /// threads none is left, and all async work in the app stands still for
    /// good. So the files are read one after another, on a thread of their own.
    private static let queue = DispatchQueue(label: "LoopingFile")

    /// Reads the compressed frames of `file` once.
    static func samples(of file: URL) async throws -> LoopingFile {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let length = try await track.load(.timeRange).duration
        let reader = try AVAssetReader(asset: asset)
        let output = reader.outputProvider(for: AVAssetReaderTrackOutput(track: track, outputSettings: nil))
        try reader.start()
        var frames: [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] = []
        try await withTaskExecutorPreference(queue) {
            while let sample = try await output.next() {
                // The reader marks where the video starts and ends with samples
                // that hold no frame.
                if sample.contentType != .markerOnly { frames.append(sample) }
            }
        }
        // A length that doesn't cover the frames would send the next round
        // back in time.
        guard reader.status == .completed, let first = frames.first, let last = frames.last,
              length > last.presentationTimeStamp - first.presentationTimeStamp
        else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return LoopingFile(frames: frames, length: length)
    }

    /// Counts on past the last frame, into the next rounds. Times start at
    /// zero and keep growing: a display layer drops frames that go back.
    func frame(_ index: Int) throws -> CMSampleBuffer {
        let (round, position) = index.quotientAndRemainder(dividingBy: frames.count)
        let shift = CMTimeMultiply(length, multiplier: Int32(round)) - frames[0].presentationTimeStamp
        return try frames[position].withUnsafeSampleBuffer { sample in
            let timing = try sample.sampleTimingInfos().map {
                CMSampleTimingInfo(
                    duration: $0.duration,
                    presentationTimeStamp: $0.presentationTimeStamp + shift,
                    decodeTimeStamp: $0.decodeTimeStamp + shift
                )
            }
            // Safe to hand out: only the caller has the copy, and nobody
            // changes the data it shares with the original.
            nonisolated(unsafe) let copy = try CMSampleBuffer(copying: sample, withNewTiming: timing)
            return copy
        }
    }
}
