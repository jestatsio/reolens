import Foundation
import Observation
import ReolinkAPI
import SwiftUI

/// Searches the clips of all days that this device knows about.
@MainActor
@Observable
final class RecordingSearch {
    private(set) var hits: [RecordingIndex.IndexedRecording] = []
    /// AI descriptions with the words of the search, newest first.
    private(set) var described: [EventDescription] = []
    /// What `hits` are for. Nil before the first search.
    private(set) var prompt: String?

    @ObservationIgnored private let index: RecordingIndex
    let history: NLSearchHistory
    @ObservationIgnored private let descriptions: @MainActor () async -> [EventDescription]
    @ObservationIgnored private let waitForTyping: @MainActor () async -> Void
    /// What the person has asked for, and not only typed.
    @ObservationIgnored private var asked: String?
    /// Only the newest search may change anything.
    @ObservationIgnored private var runs = 0

    /// - Parameters:
    ///   - descriptions: All that this device has.
    ///   - waitForTyping: Until the person pauses. Every letter starts a new search.
    init(
        index: RecordingIndex, history: NLSearchHistory, descriptions: @escaping @MainActor () async -> [EventDescription],
        waitForTyping: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(300)) }
    ) {
        self.index = index
        self.history = history
        self.descriptions = descriptions
        self.waitForTyping = waitForTyping
    }

    func run(_ text: String, cameras: [RecordingNLSearcher.CameraHint]) async {
        let text = Self.trimmed(text)
        runs += 1
        let run = runs
        if text != asked { asked = nil }
        guard !text.isEmpty else {
            hits = []
            described = []
            prompt = nil
            return
        }
        await waitForTyping()
        if Task.isCancelled || run != runs { return }
        let searcher = RecordingNLSearcher(), plan = searcher.plan(prompt: text, availableCameras: cameras)
        let found = await index.query(plan)
        let all = await descriptions()
        // Not here on the main actor: a month can have thousands.
        let matches = await Task.detached { searcher.matches(prompt: text, in: all) }.value
        if Task.isCancelled || run != runs { return }
        // Without a kind or a camera, the clips are all there are, and would hide what was found.
        hits = plan.tagFilter.isEmpty && plan.cameraIDs.isEmpty && !matches.isEmpty ? [] : found
        described = matches
        prompt = text
        record()
    }

    /// For the suggestions, once the person has submitted this text or chosen it there. Its
    /// answer can still be on its way.
    func remember(_ text: String) {
        asked = Self.trimmed(text)
        record()
    }

    private func record() {
        guard let prompt, prompt == asked else { return }
        asked = nil
        // Only what found something is worth suggesting again.
        if !hits.isEmpty || !described.isEmpty { history.record(prompt) }
    }

    /// Whether the answer to `text` isn't there yet.
    func isSearching(_ text: String) -> Bool { prompt != Self.trimmed(text) }

    /// The hits as pictures. One that is on the screen's day already is taken from
    /// `loaded`, where its Low clip is known.
    func items(
        loaded: [RecordingItem], cameras: [CameraChannelKey], bookmarks: [RecordingBookmark]
    ) -> [RecordingItem] {
        let loaded = Dictionary(loaded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var details: [CameraChannelKey: [SearchFile.ID: ClipDetails]] = [:]
        let found = hits.map { hit in
            let camera = cameras.first { $0.isCamera(hit.cameraID, channel: hit.channel) }
                ?? CameraChannelKey(deviceID: hit.cameraID, channel: hit.channel, label: hit.cameraName)
            let file = SearchFile(
                name: hit.fileName, StartTime: ReolinkTime(date: hit.start), EndTime: ReolinkTime(date: hit.end)
            )
            details[camera, default: [:]][file.id] = ClipDetails(
                detections: DetectionType.allCases.filter(hit.detectionTags.contains)
            )
            return ScopedRecording(file: file, cameraKey: camera)
        }
        return RecordingItem.clips(found, details: details, bookmarks: bookmarks).map { loaded[$0.id] ?? $0 }
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// What a search found, by day, or what else to search for.
struct RecordingSearchResults: View {
    let search: RecordingSearch
    @Binding var text: String
    /// The hits that the filter lets through.
    let sections: [RecordingShelf.Section]
    /// The descriptions that the filter lets through.
    let described: [EventDescription]
    let cameras: [CameraChannelKey]
    let handlers: RecordingHandlers
    let showAll: () -> Void
    let showDay: (Date) -> Void
    @State private var selection: String?

    var body: some View {
        if !sections.isEmpty || !described.isEmpty {
            RecordingGrid(sections: sections, showsCamera: true, selection: $selection, handlers: handlers) {
                SearchPrivacyNote()
                if !described.isEmpty {
                    FoundDescriptions(descriptions: described, cameras: cameras, showDay: showDay)
                        // A new search starts short again.
                        .id(search.prompt)
                }
            }
        } else if !search.hits.isEmpty || !search.described.isEmpty {
            message { NoClipsMatch(showAll: showAll) }
        } else if search.isSearching(text) {
            message {
                ContentUnavailableView(
                    "Searching", systemImage: "magnifyingglass", description: Text("Looking across the last 30 days…")
                )
            }
        } else {
            message {
                NothingFound(text: text, history: search.history) {
                    text = $0
                    search.remember($0)
                }
            }
        }
    }

    private func message(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        }
    }
}

/// Above the clips: what AI descriptions say, each with its camera and time.
private struct FoundDescriptions: View {
    let descriptions: [EventDescription]
    let cameras: [CameraChannelKey]
    let showDay: (Date) -> Void
    @State private var showsAll = false

    private static let few = 5

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            Text("Descriptions")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            ForEach(showsAll ? descriptions : Array(descriptions.prefix(Self.few)), id: \.self) { row(for: $0) }
            if !showsAll, descriptions.count > Self.few {
                Button("Show All \(descriptions.count)") { showsAll = true }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Show all \(descriptions.count) descriptions")
            }
        }
        .padding(.bottom, 8)
    }

    private func row(for description: EventDescription) -> some View {
        let camera = cameras.first { $0.isCamera(description.cameraID, channel: description.channel) }?.label ?? description.cameraName
        let time = description.time.formatted(date: .abbreviated, time: .shortened)
        return Button { showDay(description.time) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Label(description.text, systemImage: "sparkles")
                Text("\(camera) · \(time)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("AI description: \(description.text), \(camera), \(time)")
        .accessibilityHint("Shows the clips of that day.")
    }
}

private struct NothingFound: View {
    let text: String
    let history: NLSearchHistory
    let choose: (String) -> Void

    /// Only what `RecordingNLSearcher` understands.
    private static let suggestions = ["packages this week", "vehicles yesterday", "people today"]

    var body: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "No matches", systemImage: "magnifyingglass",
                description: Text("Nothing in the indexed window matches \"\(text)\". Try one of these:")
            )
            VStack(alignment: .leading, spacing: 12) {
                if !history.entries.isEmpty {
                    HStack {
                        title("Recent")
                        Spacer()
                        Button("Clear") { history.clear() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .accessibilityHint("Clears your recent search history on this device.")
                    }
                    ForEach(history.entries, id: \.self) { suggestion($0, systemImage: "clock.arrow.circlepath") }
                    Divider()
                }
                title("Try")
                ForEach(Self.suggestions, id: \.self) { suggestion($0, systemImage: "sparkle") }
                SearchPrivacyNote().padding(.top, 8)
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 24)
        }
    }

    private func title(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func suggestion(_ prompt: String, systemImage: String) -> some View {
        Button { choose(prompt) } label: {
            HStack(spacing: 8) {
                Image(systemName: systemImage).foregroundStyle(.secondary)
                Text(prompt)
                Spacer()
                Image(systemName: "arrow.up.left.circle").foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
            .background(.quaternary, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(prompt)
        .accessibilityHint("Replaces your search with this suggestion.")
    }
}

private struct SearchPrivacyNote: View {
    var body: some View {
        Label(
            "Matches keywords, dates and camera or hub names on this device. Recordings never leave the device.",
            systemImage: "shield.lefthalf.filled"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
