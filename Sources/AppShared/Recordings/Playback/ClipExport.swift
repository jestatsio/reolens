import OSLog
import ReolinkAPI
import SwiftUI
import UniformTypeIdentifiers

private let log = Logger(subsystem: "com.reolens.app", category: "playback.save")

/// Saving the open clip to a file or to Photos. Sharing goes through a `ShareLink`, which
/// gets the clip by itself.
@MainActor
@Observable
final class ClipExport {
    enum State: Equatable {
        case idle
        case preparing(String)
        case succeeded(String)
        case failed(String)
    }

    private(set) var state = State.idle
    private(set) var document: ExportedClipDocument?
    var showsSavePanel = false
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Replaces one that is still running, so Cancel always has the one on screen.
    /// - Parameter prepare: Makes sure that there is an address to get the clip from.
    func start(
        _ destination: RecordingExportDestination, of engine: RecordingPlaybackEngine,
        prepare: @escaping @MainActor () async throws -> Void
    ) {
        task?.cancel()
        state = .preparing("Preparing \(destination.label.lowercased())…")
        let recording = engine.recording, quality = engine.currentQuality
        task = Task {
            do {
                try await prepare()
                let clip = try await RecordingExportRouter.prepareStagedFile(
                    recording: recording, quality: quality, trim: recording.initialTrim, engine: engine
                )
                try Task.checkCancellation()
                if destination == .photos {
                    let result = await ClipPhotosSaver.save(videoFileURL: clip)
                    // The card may already belong to a newer save.
                    guard !Task.isCancelled else { return }
                    let text = ClipMessage.text(for: result)
                    if case .saved = result { state = .succeeded(text) } else { state = .failed(text) }
                } else {
                    let name = RecordingExportRouter.suggestedFilename(
                        for: recording, quality: quality, trimmed: recording.initialTrim != nil
                    )
                    let data = try await Self.read(clip)
                    try Task.checkCancellation()
                    document = ExportedClipDocument(data: data, suggestedFilename: name)
                    state = .idle
                    showsSavePanel = true
                }
            } catch {
                // Checked on the task, because cutting a clip reports a cancellation as its own error.
                if Task.isCancelled { return }
                log.error("Couldn't save a clip: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                if let problem = error as? ClipProblem {
                    state = .failed(problem.text)
                } else {
                    state = .failed(
                        ConnectFailureMessage.isRequest(error) ? ClipMessage.notLoaded : ClipExportCoordinatorError.sentence
                    )
                }
            }
        }
    }

    /// Closes the card, too.
    func cancel() {
        task?.cancel()
        state = .idle
    }

    /// - Parameter result: Nil when the person canceled.
    func savePanelClosed(_ result: Result<URL, any Error>?) {
        document = nil   // It holds the whole clip.
        switch result {
        case .success:
            state = .succeeded(ClipMessage.saved)
        case .failure(let error):
            log.error("Couldn't write a clip: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            state = .failed(ClipMessage.notSaved)
        case nil:
            state = .idle
        }
    }

    /// Off the main actor, because a clip can be some hundred megabytes.
    @concurrent
    nonisolated private static func read(_ clip: URL) async throws -> Data { try Data(contentsOf: clip) }
}

// MARK: - On screen

/// The save panel, and a card that says how far the export is.
struct ClipExportPresenter: ViewModifier {
    @Bindable var export: ClipExport

    func body(content: Content) -> some View {
        content
            .overlay { card }
            .fileExporter(
                isPresented: $export.showsSavePanel, document: export.document, contentTypes: [.mpeg4Movie],
                defaultFilename: export.document?.suggestedFilename
            ) { result in
                export.savePanelClosed(result)
            } onCancellation: {
                export.savePanelClosed(nil)
            }
    }

    @ViewBuilder
    private var card: some View {
        switch export.state {
        case .idle:
            EmptyView()
        case .preparing(let text):
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Cancel") { export.cancel() }
                    .keyboardShortcut(.cancelAction)
            }
            .modifier(Card())
        case .failed(let text):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("Couldn't export").font(.headline)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Done") { export.cancel() }
                    .keyboardShortcut(.cancelAction)
            }
            .modifier(Card())
        case .succeeded(let text):
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text(text).font(.headline)
                Button("Done") { export.cancel() }
                    .keyboardShortcut(.defaultAction)
            }
            .modifier(Card())
        }
    }
}

private struct Card: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: 320)
            .padding(20)
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
            .padding(16)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
    }
}

// MARK: - FileDocument

/// Tiny `FileDocument` adapter so SwiftUI's `.fileExporter` can write
/// a pre-staged MP4 to the user's chosen location. Holds the bytes
/// in-memory — fine for typical recording sizes (≤ a few hundred MB)
/// and the only way to bridge `.fileExporter`, which doesn't accept
/// "I have a file at this URL" out of the box.
public struct ExportedClipDocument: FileDocument, Sendable {
    public static var readableContentTypes: [UTType] { [.mpeg4Movie] }
    public static var writableContentTypes: [UTType] { [.mpeg4Movie] }

    public let data: Data
    public let suggestedFilename: String

    public init(data: Data, suggestedFilename: String) {
        self.data = data
        self.suggestedFilename = suggestedFilename
    }

    public init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
        self.suggestedFilename = configuration.file.filename ?? "Recording.mp4"
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
