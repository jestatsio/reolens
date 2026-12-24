import Foundation
import ReolinkAPI
import SwiftUI

/// Measures what a picture from a clip costs on this camera, in Low and in High
/// quality. For Developer Mode.
struct ClipPictureCheck: Sendable {
    struct Row: Sendable {
        let isLow: Bool
        /// Nil: there was no picture.
        let bytes: Int64?
        let seconds: TimeInterval
    }

    static let clipCount = 10

    /// One line per quality, with the median and the most of the pictures that worked.
    /// Names no camera and no file, so it can be shared.
    static func report(_ rows: [Row]) -> String {
        [("Low", true), ("High", false)].map { name, isLow in
            let all = rows.filter { $0.isLow == isLow }
            let done = all.filter { $0.bytes != nil }
            let count = "\(name): \(done.count) of \(all.count)"
            if done.isEmpty { return count }
            let seconds = done.map(\.seconds).sorted()
            let bytes = done.compactMap { $0.bytes.map { Double($0) } }.sorted()
            // The slowest clip isn't always the largest one.
            return "\(count), middle \(cost(median(seconds), median(bytes))), most \(cost(seconds[seconds.count - 1], bytes[bytes.count - 1]))"
        }.joined(separator: "\n")
    }

    /// Why it can't be measured now, for the person. Nil if it can.
    @MainActor
    static func whyOff(on session: CameraSession, channel: Int, isLoading: Bool) -> String? {
        // A hub answers for its cameras, and they can sleep on.
        if session.isBatteryPoweredOrAsleep(channel: channel), session.deviceInfo?.isNVR != true {
            return "Off for a camera that sleeps to save its battery and isn't on a hub, because this would wake it."
        }
        return isLoading ? "Off until this day's High and Low clips are found." : nil
    }

    @MainActor
    static func measure(_ file: SearchFile, isLow: Bool, on session: CameraSession) async -> Row {
        let start = ContinuousClock.now
        // Under an ID of its own, so a clip that is stored on this device is loaded
        // from the camera too. Read from its file, it would count as free.
        if let url = await session.clipPictureURL(of: file),
           let frame = try? await ClipFrame.extract(from: url, camera: UUID()) {
            return Row(isLow: isLow, bytes: frame.bytesLoaded, seconds: frame.seconds)
        }
        return Row(isLow: isLow, bytes: nil, seconds: (ContinuousClock.now - start) / .seconds(1))
    }

    /// `sorted` must not be empty.
    private static func median(_ sorted: [Double]) -> Double {
        (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    /// Written the same in every language, because the numbers are compared.
    private static func cost(_ seconds: Double, _ bytes: Double) -> String {
        let size = bytes < 1_000_000 ? String(format: "%.0f KB", bytes / 1000) : String(format: "%.1f MB", bytes / 1_000_000)
        return String(format: "%.1f s, ", seconds) + size
    }
}

/// Takes the pictures one after another and shows the report. Closing it stops.
struct ClipPictureCheckSheet: View {
    let session: CameraSession

    /// The newest clips, of each first Low and then High. Stays as it was when the sheet opened.
    @State private var files: [(file: SearchFile, isLow: Bool)]
    @State private var rows: [ClipPictureCheck.Row] = []
    @State private var report: String?
    @Environment(\.dismiss) private var dismiss

    init(session: CameraSession, loader: RecordingsLoader) {
        self.session = session
        var files: [(file: SearchFile, isLow: Bool)] = []
        for clip in loader.files.prefix(ClipPictureCheck.clipCount) {
            if let low = loader.subFileMatch(for: clip) { files.append((file: low, isLow: true)) }
            files.append((file: clip, isLow: false))
        }
        self._files = State(wrappedValue: files)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    if let report {
                        Text(report).textSelection(.enabled)
                    } else {
                        ProgressView("Measuring…", value: Double(rows.count), total: Double(files.count))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Clip Pictures")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem {
                    Button("Copy", systemImage: "doc.on.doc", action: copyReport)
                        .disabled(report == nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(minWidth: 320, minHeight: 200)
        .task { await measure() }
    }

    private func measure() async {
        for (file, isLow) in files {
            let row = await ClipPictureCheck.measure(file, isLow: isLow, on: session)
            if Task.isCancelled { return }
            rows.append(row)
        }
        report = ClipPictureCheck.report(rows)
    }

    private func copyReport() {
        guard let report else { return }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        #else
        UIPasteboard.general.string = report
        #endif
    }
}
