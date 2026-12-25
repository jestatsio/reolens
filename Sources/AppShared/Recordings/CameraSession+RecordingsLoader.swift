import Foundation
import OSLog
import ReolinkAPI
import ReolinkBaichuan

private let log = Logger(subsystem: "com.reolens.app", category: "recordings-loader")

/// Bridges the live `CameraSession` to the
/// `RecordingsDataSource` protocol consumed by `RecordingsLoader`.
/// All work is `@MainActor` because `CameraSession` is — there is no
/// extra hop, the loader just sees the session through a narrow
/// interface that mocks can also conform to.
extension CameraSession: RecordingsDataSource {
    public var currentAIEventLog: [TimestampedAIEvent] {
        aiEventLog
    }

    public func ensureConnectedBeforeFetch() async -> Bool {
        if status == .connected { return true }
        // Mirror the existing macOS view's 1.5 s pre-flight wait —
        // covers the common case of "user pivots to Recordings while
        // the session is still finishing login".
        let deadline = Date().addingTimeInterval(1.5)
        while status != .connected, Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
        }
        return status == .connected
    }

    public func search(
        channel: Int,
        streamType: String,
        start: Date,
        end: Date,
        captureRaw: Bool
    ) async -> RecordingsSearchOutcome {
        await search(channel: channel, streamType: streamType, start: start, end: end, captureRaw: captureRaw, first: false)
    }

    /// - Parameter first: Ahead of the searches that wait, for a clip that the person has opened.
    private func search(
        channel: Int, streamType: String, start: Date, end: Date, captureRaw: Bool, first: Bool
    ) async -> RecordingsSearchOutcome {
        do {
            // Polling goes on while it waits in line.
            return try await searchLine.run(first: first) {
                await self.withBackgroundPollingPausedNoThrow {
                    await self.runSearch(
                        channel: channel,
                        streamType: streamType,
                        start: start,
                        end: end,
                        captureRaw: captureRaw
                    )
                }
            }
        } catch {
            // Canceled while it waited, so nobody reads this.
            return .failure(ConnectFailureMessage.text(for: error))
        }
    }

    /// The Low clip of one High clip, or nil if there is none or the camera doesn't say. For
    /// a clip that the person has opened, so it goes ahead of the searches for a whole day.
    func lowClip(
        for file: SearchFile, channel: Int, waitWhileBusy: @MainActor () async -> Void = { await RecordingsLoader.waitForBusyHub() }
    ) async -> SearchFile? {
        guard let start = file.startDate, let end = file.endDate else { return nil }
        let answer = await RecordingsSearchOutcome.askingTwice(waitWhileBusy: waitWhileBusy) {
            // A camera cuts its Low clips a few seconds off.
            await self.search(
                channel: channel, streamType: "sub", start: start.addingTimeInterval(-10), end: end.addingTimeInterval(10),
                captureRaw: false, first: true
            )
        }
        guard case .success(let found, _, _) = answer else { return nil }
        return RecordingsLoader.subFileMatch(for: file, in: found)
    }

    private func runSearch(
        channel: Int,
        streamType: String,
        start: Date,
        end: Date,
        captureRaw: Bool
    ) async -> RecordingsSearchOutcome {
        let startedAt = Date()
        let command = Commands.search(
            channel: channel,
            onlyStatus: false,
            streamType: streamType,
            start: start,
            end: end
        )
        do {
            let raw = try await client.sendCapturingRaw(command)
            let pretty: String = captureRaw
                ? (Self.prettyPrint(raw) ?? String(data: raw, encoding: .utf8) ?? "<binary>")
                : ""
            let envelopes = try JSONDecoder().decode([CGIResponse<SearchEnvelope>].self, from: raw)
            guard let envelope = envelopes.first else {
                return .failure("Camera returned no Search envelope. Try again — if it persists, reconnect the camera.")
            }
            if let cgiError = envelope.error {
                log.info("Search refused channel=\(channel) stream=\(streamType, privacy: .public) rspCode=\(cgiError.rspCode)")
                if cgiError.rspCode == CGIErrorCode.receiveFailed.rawValue { return .busy("Camera is busy — retry in a moment.") }
                let detail: String = {
                    if cgiError.asksForLogin { return "Session expired. Reolens will retry on the next refresh." }
                    if cgiError.isAccountLocked || cgiError.isTooManyLogins {
                        return ConnectFailureMessage.text(for: ReolinkClientError.commandFailed(cmd: command.cmd, error: cgiError))
                    }
                    return "Reolink error \(cgiError.rspCode): \(cgiError.detail ?? "no detail")"
                }()
                return .failure(detail)
            }
            guard let value = envelope.value else {
                return .failure("Search response was missing data. Try Refresh.")
            }
            let result = value.SearchResult.File ?? []
            let statuses = value.SearchResult.Status ?? []
            log.info("Search completed channel=\(channel) stream=\(streamType, privacy: .public) files=\(result.count) statuses=\(statuses.count) elapsed=\(Date().timeIntervalSince(startedAt), privacy: .public)s")
            return .success(result, rawPretty: pretty, statuses: statuses)
        } catch let decodingError as DecodingError {
            log.info("Search unreadable channel=\(channel) stream=\(streamType, privacy: .public)")
            return .failure("Couldn't read the camera's response (\(Self.shortDescription(of: decodingError))). The camera firmware may have changed — please report this.")
        } catch {
            log.info("Search failed channel=\(channel) stream=\(streamType, privacy: .public): \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            let text = ConnectFailureMessage.text(for: error)
            return ConnectFailureMessage.isUnreachable(error) && !Task.isCancelled ? .unreachable(text) : .failure(text)
        }
    }

    public func findAlarmVideos(
        channel: Int,
        start: Date,
        end: Date,
        channelUID: String?
    ) async throws -> [BaichuanAlarmVideoFile] {
        // Not an empty list, which would read as "nothing triggered a recording".
        guard let client = baichuanClient else { throw BaichuanError.notLoggedIn }

        // Per-camera UID resolution: prefer the value from
        // `GetChannelstatus` (passed in via `channelUID`) since msg 114
        // returns only the hub UID. Fall back to a Baichuan probe when
        // that's empty.
        let uid: String
        if let cgiUID = channelUID, !cgiUID.isEmpty {
            uid = cgiUID
        } else {
            uid = await client.fetchUID(channelID: UInt8(channel))
        }

        // The hub looks through the same recordings for this.
        return try await searchLine.run {
            try await client.findAlarmVideos(
                channel: UInt8(channel),
                start: start,
                end: end,
                streamType: "main",
                uid: uid
            )
        }
    }

    public func days(withClipsIn month: Date, channel: Int) async -> Set<Int> {
        let now = Date()
        guard let whole = Calendar.gregorian.dateInterval(of: .month, for: month), whole.start <= now else { return [] }
        let command = Commands.search(
            channel: channel, onlyStatus: true, start: whole.start, end: min(whole.end.addingTimeInterval(-1), now)
        )
        func ask() async throws -> Set<Int> {
            let envelope = try await searchLine.run {
                try await self.withBackgroundPollingPaused {
                    try await self.client.send(command, as: SearchEnvelope.self)
                }
            }
            return (envelope.SearchResult.Status ?? []).days(in: month)
        }
        do {
            do {
                return try await ask()
            } catch ReolinkClientError.commandFailed(_, let refusal) where refusal.rspCode == CGIErrorCode.receiveFailed.rawValue {
                // Busy, as in `RecordingsSearchOutcome.askingTwice`.
                try await sleep(.seconds(2))
                return try await ask()
            }
        } catch {
            log.info("No days with clips for channel \(channel): \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            return []
        }
    }

    public func getEvents(
        channel: Int,
        start: Date,
        end: Date
    ) async -> RecordingsEventsOutcome {
        let cmd = Commands.getEvents(channel: channel, start: start, end: end)
        do {
            let raw = try await client.sendCapturingRaw(cmd)
            // safe: legacy firmware can echo non-events envelopes here;
            // fall back to empty list rather than failing the whole load.
            let envelopes = (try? JSONDecoder().decode([CGIResponse<HubEventEnvelope>].self, from: raw)) ?? []
            if let firstError = envelopes.first?.error,
               firstError.rspCode == CGIErrorCode.notSupport.rawValue {
                return .unsupported
            }
            let decoded = envelopes.first?.value?.events ?? []
            return .events(decoded)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Diagnostic helpers (moved from view)

    private static func prettyPrint(_ data: Data) -> String? {
        // safe: log-only prettification; unparseable input → nil and
        // the caller falls back to the raw bytes.
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: .allowFragments) else { return nil }
        // safe: same — re-serialization failure leaves the log raw.
        guard let pretty = try? JSONSerialization.data(
            withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]
        ) else { return nil }
        return String(data: pretty, encoding: .utf8)
    }

    private static func shortDescription(of error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _): return "missing key \(key.stringValue)"
        case .typeMismatch(_, let ctx): return ctx.debugDescription
        case .valueNotFound(_, let ctx): return ctx.debugDescription
        case .dataCorrupted(let ctx): return ctx.debugDescription
        @unknown default: return "decode failure"
        }
    }
}

extension [SearchStatus] {
    /// The days with recordings in the month of `date`. A camera can answer for other months too.
    func days(in date: Date, calendar: Calendar = .gregorian) -> Set<Int> {
        let month = calendar.dateComponents([.year, .month], from: date)
        return Set(first { $0.year == month.year && $0.mon == month.month }?.daysWithRecordings ?? [])
    }
}
