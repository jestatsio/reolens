import Foundation

/// One scan, put together from three sources that run at the same time: the
/// probes that recognize a Reolink device, the names the cameras tell, and the
/// names in Bonjour. Tests put their own in place of each.
@MainActor
public struct CameraScan {
    public struct Progress: Sendable, Equatable {
        /// Hubs first, then by address.
        public var devices: [DiscoveredDevice] = []
        /// How much of the network has been tried, 0 to 1.
        public var tried: Double = 0
    }

    let hosts: [String]
    let probe: @Sendable (_ host: String) async -> DiscoveredDevice?
    /// By address.
    let bonjourNames: @Sendable () async -> [String: String]
    /// nil if this device can't ask for names now.
    let names: (any CameraNameSource)?
    /// How long a found camera without a name may still answer after everything
    /// else is done.
    var lateNames: Duration = .milliseconds(700)

    private enum Event: Sendable {
        case tried(host: String, DiscoveredDevice?)
        case allTried
        case bonjour([String: String])
        case name(CameraNameAnswer)
        case nameTimeOver
        /// The source of the names is closed, and this is after its last one.
        case noMoreNames
    }

    /// Ends early when its task is canceled.
    func run(bonjourFirst: Bool, report: @MainActor (Progress) -> Void) async {
        defer { names?.close() }
        var result = Findings()
        var bonjour: [String: String]?
        if bonjourFirst { bonjour = await bonjourNames() }
        guard !Task.isCancelled else { return }
        result.announced = bonjour ?? [:]

        let (events, out) = AsyncStream<Event>.makeStream()
        let sources = Task { [hosts, probe, bonjourNames, names, needsBonjour = bonjour == nil] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await Self.tryAll(hosts, probe: probe, names: names, out: out)
                    out.yield(.allTried)
                }
                if needsBonjour { group.addTask { out.yield(.bonjour(await bonjourNames())) } }
                if let names { group.addTask {
                    for await answer in names.answers { out.yield(.name(answer)) }
                    out.yield(.noMoreNames)
                } }
            }
        }
        defer {
            sources.cancel()
            out.finish()
        }

        var tried = 0, allTried = false
        var noMoreNames = names == nil, nameTimeIsOver = false
        var nameTime: Task<Void, any Error>?
        defer { nameTime?.cancel() }
        for await event in events {
            switch event {
            case .tried(let host, let device):
                tried += 1
                if let device { result.found[host] = device }
            case .allTried: allTried = true
            case .bonjour(let names): bonjour = names; result.announced = names
            // Only the first one counts.
            case .name(let answer): if result.answers[answer.host] == nil { result.answers[answer.host] = answer }
            case .nameTimeOver: nameTimeIsOver = true
            case .noMoreNames: noMoreNames = true
            }
            guard !Task.isCancelled else { return }
            report(Progress(devices: result.devices, tried: Double(tried) / Double(max(hosts.count, 1))))
            guard allTried, bonjour != nil else { continue }
            if noMoreNames { return }
            if nameTimeIsOver || !result.waitsForName {
                // Answers that are here already still count.
                names?.close()
            } else if nameTime == nil {
                nameTime = Task { [lateNames] in
                    try await Task.sleep(for: lateNames)
                    out.yield(.nameTimeOver)
                }
            }
        }
    }

    /// A few at a time. All 254 at once would be too much for an iPhone.
    private nonisolated static func tryAll(
        _ hosts: [String],
        probe: @escaping @Sendable (String) async -> DiscoveredDevice?,
        names: (any CameraNameSource)?,
        out: AsyncStream<Event>.Continuation
    ) async {
        await withTaskGroup(of: Void.self) { group in
            for (index, host) in hosts.enumerated() {
                if index >= CameraDiscovery.concurrentProbeLimit { _ = await group.next() }
                if Task.isCancelled { break }
                group.addTask {
                    let isAsked = names?.ask(host) ?? true
                    let device = await probe(host)
                    // Once more, because one of the two may have been lost.
                    if !isAsked || device != nil { _ = names?.ask(host) }
                    out.yield(.tried(host: host, device))
                }
            }
        }
    }
}

/// What the three sources know so far.
private struct Findings {
    var found: [String: DiscoveredDevice] = [:]
    var answers: [String: CameraNameAnswer] = [:]
    var announced: [String: String] = [:]

    /// A device is a Reolink if a probe says so, or if it answered with a name.
    private var hosts: Set<String> { Set(found.keys).union(answers.keys) }

    var waitsForName: Bool { found.keys.contains { answers[$0] == nil } }

    var devices: [DiscoveredDevice] {
        hosts.map(device).sorted {
            if $0.isHub != $1.isHub { return $0.isHub }
            return (CameraDiscovery.ipNumeric($0.host) ?? 0) < (CameraDiscovery.ipNumeric($1.host) ?? 0)
        }
    }

    private func device(at host: String) -> DiscoveredDevice {
        var device = found[host] ?? DiscoveredDevice(host: host, port: 80, kindHint: "Reolink")
        let ownName = answers[host]?.name
        if let announced = announced[host] {
            device.name = CameraNameAnswer.clean(BonjourCollector.prettyName(from: announced))
            device.kindHint = BonjourCollector.kindHint(from: announced)
        } else if ownName?.localizedCaseInsensitiveContains("home hub") == true {
            // Its factory name. No other word is a safe sign: a camera may be called "Hub".
            device.kindHint = "Hub"
        }
        device.name = ownName ?? device.name
        return device
    }
}
