import Foundation
import Observation

/// What the add-camera form knows and does, besides the typed fields: the cameras
/// a scan finds, which ones are chosen, and signing in to them before they are
/// saved. The password is only passed through.
@MainActor
@Observable
final class AddCameras {
    /// A camera to add.
    enum Target: Hashable {
        /// From the scan, by address.
        case found(String)
        /// The one whose address the person types.
        case typed
    }

    enum Attempt: Equatable {
        case signingIn
        case failed(ConnectFailureMessage.Reason)
    }

    private(set) var scan = CameraScan.Progress()
    private(set) var isScanning = false
    /// A scan has finished.
    private(set) var hasScanned = false
    private(set) var isDenied = false

    private(set) var chosen: Set<String> = []
    private(set) var attempts: [Target: Attempt] = [:]
    /// The new cameras so far. The sheet may stay open after some of them.
    private(set) var added: [CameraEntry.ID] = []
    /// The list couldn't be saved.
    var saveFailed = false

    /// Tests replace these two.
    @ObservationIgnored
    var check = CameraLoginCheck()
    @ObservationIgnored
    var findCameras: @MainActor (
        _ isFirst: Bool, _ report: @MainActor (CameraScan.Progress) -> Void
    ) async -> LocalNetworkPermission.State = {
        await CameraDiscovery.shared.scan(isFirst: $0, report: $1)
    }

    /// How many cameras are signed in to at the same time.
    private static let atOnce = 4

    // MARK: - Scan

    /// Whether to look at once. The very first scan brings up the system's
    /// question about the local network, so on iPhone and iPad it waits for a tap.
    static func scansAtOnce(_ preferences: AppPreferences) -> Bool {
        #if os(macOS)
        true
        #else
        preferences.hasScannedNetwork || preferences.lastViewedCameraID != nil
        #endif
    }

    func scan(_ preferences: AppPreferences) async {
        isScanning = true
        isDenied = false
        // The rows stay until the new scan is done.
        let before = scan.devices
        var latest = CameraScan.Progress()
        scan.tried = 0
        let isFirst = !preferences.hasScannedNetwork && preferences.lastViewedCameraID == nil
        let permission = await findCameras(isFirst) { progress in
            latest = progress
            scan = progress
            let found = Set(progress.devices.map(\.host))
            scan.devices += before.filter { !found.contains($0.host) }
        }
        isScanning = false
        guard !Task.isCancelled else { return }
        isDenied = permission == .denied
        if isDenied { return }
        scan = latest
        // One that is chosen may be signing in right now, and its row says how that went.
        let found = Set(latest.devices.map(\.host))
        scan.devices += before.filter { chosen.contains($0.host) && !found.contains($0.host) }
        // Without an answer to the system's question, the next one is the first again.
        if permission != .pending || !latest.devices.isEmpty { preferences.hasScannedNetwork = true }
        hasScanned = true
    }

    /// The camera at that address that is already in the list, under any user name.
    static func saved(_ host: String, in cameras: [CameraEntry]) -> CameraEntry? {
        cameras.first { isSame($0.host, host) }
    }

    private static func isSame(_ one: String, _ other: String) -> Bool {
        one.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(other.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    // MARK: - Choosing

    func toggle(_ host: String) {
        if chosen.remove(host) == nil { chosen.insert(host) }
        attempts[.found(host)] = nil
    }

    func chooseNone() {
        for host in chosen { attempts[.found(host)] = nil }
        chosen = []
    }

    /// The typed address changed, so what happened with the old one is over.
    func typedChanged() { attempts[.typed] = nil }

    var isSigningIn: Bool { attempts.values.contains(.signingIn) }

    /// In the order of the list, the typed one last. A chosen camera whose address
    /// is typed too counts once, with the typed fields.
    func targets(typed draft: CameraEntryDraft, in cameras: [CameraEntry]) -> [Target] {
        let hasTyped = !draft.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let found = scan.devices.filter {
            chosen.contains($0.host) && Self.saved($0.host, in: cameras) == nil
                && !(hasTyped && Self.isSame($0.host, draft.host))
        }
        return found.map { .found($0.host) } + (hasTyped ? [.typed] : [])
    }

    /// Those that can be saved although Reolens couldn't sign in. Not if something
    /// answered: then the password is wrong, or it may not be a camera.
    func unreachable(typed draft: CameraEntryDraft, in cameras: [CameraEntry]) -> [Target] {
        targets(typed: draft, in: cameras).filter {
            if case .failed(let reason) = attempts[$0] { reason.isUnreachable } else { false }
        }
    }

    // MARK: - Adding

    enum Outcome: Equatable {
        /// Nothing was started.
        case invalid([CameraEntryDraft.Field: String])
        /// Some couldn't be added and are still chosen.
        case someLeft
        case allAdded
    }

    /// Signs in to every chosen camera, once each, and saves the ones that work
    /// right away. nil if its task was canceled.
    func add(typed draft: inout CameraEntryDraft, password: String, to store: CameraStore) async -> Outcome? {
        let targets = targets(typed: draft, in: store.cameras)
        let entries: [(Target, CameraEntry)]
        switch self.entries(for: targets, typed: draft, in: store.cameras) {
        case .success(let valid): entries = valid
        case .failure(let invalid): return .invalid(invalid.errors)
        }
        // The name field is off for several. Its text must not go to the one that is left.
        if targets.count > 1, !targets.contains(.typed) { draft.displayName = "" }
        // So that only what happens now is shown.
        attempts = Dictionary(uniqueKeysWithValues: targets.map { ($0, .signingIn) })
        defer { if isSigningIn { attempts = attempts.filter { $0.value != .signingIn } } }

        // The typed name wins, then the one from the scan, then the camera's own.
        let hasName = Dictionary(uniqueKeysWithValues: entries.map { ($0.0, $0.1.displayName != $0.1.host) })
        var typed = TypedCamera.left
        await withTaskGroup(of: (Target, CameraLoginCheck.Result?).self) { group in
            var waiting = entries[...]
            for (target, entry) in waiting.prefix(Self.atOnce) {
                group.addTask { [check] in (target, await check.run(entry, password: password)) }
            }
            waiting = waiting.dropFirst(Self.atOnce)
            while let (target, result) = await group.next() {
                // Closing the sheet means not adding any more.
                guard !Task.isCancelled else { continue }
                if let (target, entry) = waiting.popFirst() {
                    group.addTask { [check] in (target, await check.run(entry, password: password)) }
                }
                switch result {
                case .worked(var entry, let name)?:
                    if hasName[target] == false, let name { entry.displayName = name }
                    let result = save(entry, for: target, password: password, to: store)
                    if target == .typed { typed = result }
                case .failed(let reason)?: attempts[target] = .failed(reason)
                case nil: attempts[target] = nil
                }
            }
        }
        guard !Task.isCancelled else { return nil }
        return finish(typed, typed: &draft, in: store)
    }

    /// Saves the cameras that couldn't be reached. They sign in when they are back.
    func addAnyway(typed draft: inout CameraEntryDraft, password: String, to store: CameraStore) -> Outcome {
        let targets = unreachable(typed: draft, in: store.cameras)
        var typed = TypedCamera.left
        switch entries(for: targets, typed: draft, in: store.cameras) {
        case .failure(let invalid): return .invalid(invalid.errors)
        case .success(let entries):
            for (target, entry) in entries {
                let result = save(entry, for: target, password: password, to: store)
                if target == .typed { typed = result }
            }
        }
        return finish(typed, typed: &draft, in: store)
    }

    private struct Invalid: Error { let errors: [CameraEntryDraft.Field: String] }

    private func entries(
        for targets: [Target], typed draft: CameraEntryDraft, in cameras: [CameraEntry]
    ) -> Result<[(Target, CameraEntry)], Invalid> {
        var entries: [(Target, CameraEntry)] = []
        let isOnly = self.targets(typed: draft, in: cameras).count == 1
        for target in targets {
            var fields: CameraEntryDraft
            switch target {
            case .typed: fields = draft
            case .found(let host):
                guard let device = scan.devices.first(where: { $0.host == host }) else { continue }
                fields = CameraEntryDraft(device, username: draft.username)
                // For several, the form has the name turned off.
                if isOnly, !draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    fields.displayName = draft.displayName
                }
            }
            switch fields.validate(existing: cameras) {
            case .valid(let entry): entries.append((target, entry))
            case .invalid(let errors): return .failure(Invalid(errors: errors))
            }
        }
        return .success(entries)
    }

    /// What became of the camera with the typed address.
    private enum TypedCamera {
        case left, saved, wasThere
    }

    private func save(_ entry: CameraEntry, for target: Target, password: String, to store: CameraStore) -> TypedCamera {
        attempts[target] = nil
        // Another device may have added it while this one was signing in, or its
        // port turned out to be that of a camera in the list.
        var there = store.cameras.first { $0.isAt(entry) }
        // The other device can have found it at another port.
        if there == nil, case .found(let host) = target { there = Self.saved(host, in: store.cameras) }
        var isThere = there != nil
        if let there, Self.isSame(there.username, entry.username),
           store.session(for: there.id) == nil, store.setPassword(password, for: there.id) {
            // The list came without the password, which this device now has.
            added.append(there.id)
            isThere = false
        } else if there == nil {
            guard store.add(entry, password: password) else {
                saveFailed = true
                return .left
            }
            // Another device's list may have come in with this camera.
            added.append(store.cameras.first { $0.isAt(entry) }?.id ?? entry.id)
        }
        if case .found(let host) = target { chosen.remove(host) }
        return isThere ? .wasThere : .saved
    }

    private func finish(_ typed: TypedCamera, typed draft: inout CameraEntryDraft, in store: CameraStore) -> Outcome {
        if typed == .saved {
            draft = CameraEntryDraft(displayName: "", host: "", port: "80", username: draft.username)
        }
        // Saving selects each one. Show the first, not the slowest.
        if let first = scan.devices.lazy.compactMap({ device in
            store.cameras.first { self.added.contains($0.id) && Self.isSame($0.host, device.host) }
        }).first?.id ?? added.first {
            store.selection = .device(first)
        }
        // Its new password isn't saved either, so don't close as if it were.
        if typed == .wasThere { return .invalid([.host: CameraEntryDraft.alreadyAdded]) }
        return targets(typed: draft, in: store.cameras).isEmpty ? .allAdded : .someLeft
    }
}
