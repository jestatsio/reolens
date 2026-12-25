import Foundation
import Testing
@testable import AppShared

@MainActor
@Suite("Loading clip pictures", .timeLimit(.minutes(1)))
struct ClipPicturesTests {

    /// Notes what it is asked for, and answers only when told to.
    @MainActor
    private final class Extractor {
        private(set) var asked: [ClipPictureRequest] = []
        private(set) var mostAtOncePerCamera = 0
        private(set) var wasCanceled = false
        var mayLoad = true
        /// How often an address that takes a while was asked for.
        var slowAddresses = 0
        private var held: [ClipPictureRequest: CheckedContinuation<Data, any Error>] = [:]

        func picture(from url: URL, camera: UUID) async throws -> Data {
            let request = ClipPictureRequest(camera: camera, channel: 0, clip: url.lastPathComponent)
            asked.append(request)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    held[request] = continuation
                    mostAtOncePerCamera = max(mostAtOncePerCamera, held.keys.filter { $0.camera == camera }.count)
                }
            } onCancel: {
                Task { @MainActor in self.wasCanceled = true }
            }
        }

        /// Without a picture, it fails.
        func finish(_ request: ClipPictureRequest, _ jpeg: Data?) async {
            await waitUntil { held[request] != nil }
            let continuation = held.removeValue(forKey: request)
            if let jpeg {
                continuation?.resume(returning: jpeg)
            } else {
                continuation?.resume(throwing: ClipFrame.NoPicture())
            }
        }
    }

    private let folder = FileManager.default.temporaryDirectory.appending(path: "clip-pictures-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let doorCamera = UUID()
    private let yardCamera = UUID()
    private let jpeg = Data("picture".utf8)
    private let extractor: Extractor
    private let cache: ThumbnailCache
    private let pictures: ClipPictures

    init() {
        let extractor = Extractor()
        let cache = ThumbnailCache(directory: folder)
        self.extractor = extractor
        self.cache = cache
        pictures = ClipPictures(
            cache: cache,
            mayLoad: { extractor.mayLoad },
            extract: { try await extractor.picture(from: $0, camera: $1) }
        )
    }

    private func door(_ clip: String) -> ClipPictureRequest { .init(camera: doorCamera, channel: 0, clip: clip) }
    private func yard(_ clip: String) -> ClipPictureRequest { .init(camera: yardCamera, channel: 0, clip: clip) }

    private func appear(_ requests: ClipPictureRequest...) {
        for request in requests {
            pictures.appeared(request) { URL(string: "http://camera.test/\(request.clip)") }
        }
    }

    private func save(_ request: ClipPictureRequest) async {
        await cache.write(jpeg, camera: request.camera, channel: request.channel, clip: request.clip)
    }

    private func isSaved(_ request: ClipPictureRequest) async -> Bool {
        await cache.read(camera: request.camera, channel: request.channel, clip: request.clip) != nil
    }

    /// Gives a load that must not start enough turns to show up. It needs a few, and
    /// each of these goes to another actor and back.
    private func settle() async {
        for _ in 0..<50 { _ = await isSaved(yard("nothing")) }
    }

    private func removeFolder() { try? FileManager.default.removeItem(at: folder) }

    @Test("One at a time per camera, in the order they appeared, and side by side for two cameras")
    func oneAtATime() async {
        defer { removeFolder() }
        appear(door("a"), door("b"))
        await waitUntil { !extractor.asked.isEmpty }
        appear(yard("x"))
        await waitUntil { extractor.asked.count == 2 }
        #expect(extractor.asked == [door("a"), yard("x")])

        await extractor.finish(door("a"), jpeg)
        await waitUntil { extractor.asked.count == 3 }
        #expect(extractor.asked.last == door("b"))
        await extractor.finish(door("b"), jpeg)
        await extractor.finish(yard("x"), jpeg)
        await waitUntil { pictures.picture(for: door("b")) == .ready(jpeg) && pictures.picture(for: yard("x")) == .ready(jpeg) }
        #expect(pictures.picture(for: door("a")) == .ready(jpeg))
        #expect(extractor.mostAtOncePerCamera == 1)
    }

    @Test("What was only scrolled past is never asked for")
    func scrolledPast() async {
        defer { removeFolder() }
        appear(door("a"), door("b"), door("c"), door("d"))
        await waitUntil { !extractor.asked.isEmpty }
        pictures.disappeared(door("b"))
        pictures.disappeared(door("c"))
        await extractor.finish(door("a"), jpeg)
        await extractor.finish(door("d"), jpeg)
        await waitUntil { pictures.picture(for: door("d")) == .ready(jpeg) }
        await settle()
        #expect(extractor.asked == [door("a"), door("d")])
    }

    @Test("A saved picture shows at once and asks for nothing, also while a clip plays")
    func saved() async {
        defer { removeFolder() }
        await save(door("a"))
        pictures.setPlaying("p", true)
        appear(door("a"))
        await waitUntil { pictures.picture(for: door("a")) != .waiting }
        #expect(pictures.picture(for: door("a")) == .ready(jpeg))
        pictures.setPlaying("p", false)
        await settle()
        #expect(extractor.asked.isEmpty)
    }

    @Test("A saved picture doesn't wait for the one that is loading")
    func savedBehindALoad() async {
        defer { removeFolder() }
        await save(door("b"))
        appear(door("a"), door("b"))
        await waitUntil { pictures.picture(for: door("b")) == .ready(jpeg) }
        #expect(pictures.picture(for: door("a")) == .waiting)
        await extractor.finish(door("a"), jpeg)
    }

    @Test("Nothing starts while a clip plays, and it goes on by itself afterwards")
    func whilePlaying() async {
        defer { removeFolder() }
        pictures.setPlaying("p", true)
        appear(door("a"))
        await settle()
        #expect(extractor.asked.isEmpty)
        #expect(pictures.picture(for: door("a")) == .waiting)

        pictures.setPlaying("p", false)
        await extractor.finish(door("a"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) == .ready(jpeg) }
    }

    @Test("Two windows play. Closing one doesn't start loading", arguments: ["q", "p"])
    func twoWindows(second: String) async {
        defer { removeFolder() }
        pictures.setPlaying("p", true)
        pictures.setPlaying(second, true)
        appear(door("a"))
        pictures.setPlaying("p", false)
        await settle()
        #expect(extractor.asked.isEmpty)

        pictures.setPlaying(second, false)
        await extractor.finish(door("a"), jpeg)
    }

    @Test("A clip that starts to play while the address is looked up comes first")
    func playingDuringTheLookup() async {
        defer { removeFolder() }
        let gate = AsyncStream.makeStream(of: Void.self)
        pictures.appeared(door("a")) { [extractor] in
            extractor.slowAddresses += 1
            for await _ in gate.stream {}
            return URL(string: "http://camera.test/a")
        }
        appear(door("b"))
        await waitUntil { extractor.slowAddresses == 1 }
        pictures.setPlaying("p", true)
        gate.continuation.finish()
        await settle()
        #expect(extractor.asked.isEmpty)
        #expect(pictures.picture(for: door("a")) == .waiting)

        // It kept its place.
        pictures.setPlaying("p", false)
        await waitUntil { !extractor.asked.isEmpty }
        #expect(extractor.asked == [door("a")])
        await extractor.finish(door("a"), jpeg)
        await extractor.finish(door("b"), jpeg)
    }

    @Test("Nothing starts while the network isn't to be used, and it goes on afterwards")
    func network() async {
        defer { removeFolder() }
        extractor.mayLoad = false
        appear(door("a"))
        await settle()
        #expect(extractor.asked.isEmpty)
        #expect(pictures.picture(for: door("a")) == .waiting)

        extractor.mayLoad = true
        pictures.networkChanged()
        await extractor.finish(door("a"), jpeg)
    }

    @Test("A load stops when the network isn't to be used anymore, and later goes first, with both tries left")
    func networkChangesWhileLoading() async {
        defer { removeFolder() }
        appear(door("a"), door("b"))
        await waitUntil { !extractor.asked.isEmpty }
        extractor.mayLoad = false
        pictures.networkChanged()
        await waitUntil { extractor.wasCanceled }
        await extractor.finish(door("a"), nil)
        await settle()
        #expect(extractor.asked == [door("a")])
        #expect(pictures.picture(for: door("a")) == .waiting)

        extractor.mayLoad = true
        pictures.networkChanged()
        await waitUntil { extractor.asked.count == 2 }
        #expect(extractor.asked == [door("a"), door("a")])
        // Its first real failure, so it gets another try.
        await extractor.finish(door("a"), nil)
        await extractor.finish(door("b"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) != .waiting }
        pictures.disappeared(door("a"))
        appear(door("a"))
        await extractor.finish(door("a"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) == .ready(jpeg) }
    }

    @Test("A changed setting is noticed, so that clips on screen don't wait for something else")
    func settingChanges() async {
        let network = ClipPictureNetwork(), changes = AsyncStream.makeStream(of: Void.self)
        network.start { changes.continuation.yield() }
        // The network's first answer.
        for await _ in changes.stream { break }
        // What a change posts. The person's own settings stay as they are.
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        // Without an answer, the time limit ends this.
        for await _ in changes.stream { break }
    }

    @Test("Never without a network or in Low Data Mode, and on cellular only if the person allowed it")
    func networkRules() {
        #expect(ClipPictureNetwork.allows(lowDataMode: false, cellular: false, allowCellular: false))
        #expect(!ClipPictureNetwork.allows(lowDataMode: false, cellular: true, allowCellular: false))
        #expect(ClipPictureNetwork.allows(lowDataMode: false, cellular: true, allowCellular: true))
        #expect(!ClipPictureNetwork.allows(lowDataMode: true, cellular: false, allowCellular: true))
        #expect(!ClipPictureNetwork.allows(lowDataMode: true, cellular: true, allowCellular: true))
        #expect(!ClipPictureNetwork.allows(offline: true, lowDataMode: false, cellular: false, allowCellular: true))
    }

    @Test("After a failure it is tried once more when it comes back, then never again")
    func secondTry() async {
        defer { removeFolder() }
        for count in 1...2 {
            appear(door("a"))
            #expect(pictures.picture(for: door("a")) == .waiting)
            await extractor.finish(door("a"), nil)
            await waitUntil { pictures.picture(for: door("a")) != .waiting }
            #expect(pictures.picture(for: door("a")) == ClipPictures.Picture.none)
            // Not by itself.
            await settle()
            #expect(extractor.asked.count == count)
            pictures.disappeared(door("a"))
        }
        appear(door("a"))
        await settle()
        #expect(extractor.asked.count == 2)
        #expect(pictures.picture(for: door("a")) == ClipPictures.Picture.none)
    }

    @Test("A refresh gives the clips on screen their tries back, and asks for no others")
    func refresh() async {
        defer { removeFolder() }
        for _ in 1...2 {
            pictures.disappeared(door("a"))
            appear(door("a"))
            await extractor.finish(door("a"), nil)
            await waitUntil { pictures.picture(for: door("a")) != .waiting }
        }
        appear(door("gone"), yard("x"))
        pictures.disappeared(door("gone"))
        await extractor.finish(yard("x"), jpeg)
        await waitUntil { pictures.picture(for: yard("x")) == .ready(jpeg) }
        #expect(pictures.picture(for: door("a")) == ClipPictures.Picture.none)
        let before = extractor.asked.filter { $0 != door("gone") }

        pictures.retryShown()
        #expect(pictures.picture(for: door("a")) == .waiting)
        #expect(pictures.picture(for: yard("x")) == .ready(jpeg))
        await extractor.finish(door("a"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) == .ready(jpeg) }
        #expect(extractor.asked.filter { $0 != door("gone") } == before + [door("a")])
    }

    @Test("Without an address there is no picture and nothing is asked for, but that uses up no try")
    func noAddress() async {
        defer { removeFolder() }
        for _ in 1...3 {
            pictures.appeared(door("a")) { nil }
            #expect(pictures.picture(for: door("a")) == .waiting)
            await waitUntil { pictures.picture(for: door("a")) != .waiting }
            #expect(pictures.picture(for: door("a")) == ClipPictures.Picture.none)
            pictures.disappeared(door("a"))
        }
        #expect(extractor.asked.isEmpty)

        // Now there is a login.
        appear(door("a"))
        await extractor.finish(door("a"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) == .ready(jpeg) }
    }

    @Test("One without a picture tries again by itself when its source changes, and goes with its view")
    func sourceChanges() async {
        defer { removeFolder() }
        pictures.appeared(door("a")) { nil }
        await waitUntil { pictures.picture(for: door("a")) != .waiting }
        pictures.sourceChanged(door("a")) { URL(string: "http://camera.test/a") }
        #expect(pictures.picture(for: door("a")) == .waiting)
        await extractor.finish(door("a"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) == .ready(jpeg) }
        // It counts as one view.
        pictures.disappeared(door("a"))
        #expect(pictures.picture(for: door("a")) == .waiting)

        // Off screen, nothing is loaded.
        pictures.sourceChanged(door("b")) { URL(string: "http://camera.test/b") }
        await settle()
        #expect(extractor.asked == [door("a")])
    }

    @Test("A source that changes while the old one is asked is used right after")
    func sourceChangesWhileLoading() async {
        defer { removeFolder() }
        let answer = AsyncSignal()
        var isAsked = false
        pictures.appeared(door("a")) {
            isAsked = true
            await answer.wait()
            return nil
        }
        await waitUntil { isAsked }
        pictures.sourceChanged(door("a")) { URL(string: "http://camera.test/a") }
        answer.release()
        await extractor.finish(door("a"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) == .ready(jpeg) }
    }

    @Test("A changed source doesn't bring a third try")
    func sourceChangesAfterTwoTries() async {
        defer { removeFolder() }
        let source: ClipPictures.Source = { URL(string: "http://camera.test/a") }
        appear(door("a"))
        await extractor.finish(door("a"), nil)
        await waitUntil { pictures.picture(for: door("a")) != .waiting }
        pictures.sourceChanged(door("a"), source: source)
        await extractor.finish(door("a"), nil)
        await waitUntil { pictures.picture(for: door("a")) != .waiting }
        pictures.sourceChanged(door("a"), source: source)
        await settle()
        #expect(extractor.asked.count == 2)
        #expect(pictures.picture(for: door("a")) == ClipPictures.Picture.none)
    }

    @Test("One failure doesn't stop the line")
    func failureInTheLine() async {
        defer { removeFolder() }
        appear(door("a"), door("b"))
        await extractor.finish(door("a"), nil)
        await extractor.finish(door("b"), jpeg)
        await waitUntil { pictures.picture(for: door("b")) == .ready(jpeg) }
        #expect(pictures.picture(for: door("a")) == ClipPictures.Picture.none)
    }

    @Test("A clip that hasn't appeared yet is waiting, not without a picture")
    func notYetAppeared() {
        #expect(pictures.picture(for: door("new")) == .waiting)
    }

    @Test("One that goes away while it loads is saved, but not kept in memory")
    func goesAwayWhileLoading() async {
        defer { removeFolder() }
        appear(door("a"))
        await waitUntil { !extractor.asked.isEmpty }
        pictures.disappeared(door("a"))
        await extractor.finish(door("a"), jpeg)
        await waitUntil { await isSaved(door("a")) }
        await settle()
        #expect(pictures.picture(for: door("a")) == .waiting)
    }

    @Test("One that comes back while it still loads isn't asked for again")
    func comesBackWhileLoading() async {
        defer { removeFolder() }
        appear(door("a"))
        await waitUntil { !extractor.asked.isEmpty }
        pictures.disappeared(door("a"))
        appear(door("a"))
        await extractor.finish(door("a"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) == .ready(jpeg) }
        await settle()
        #expect(extractor.asked == [door("a")])
    }

    @Test("In two windows it is loaded once, and stays until the last one is gone")
    func twice() async {
        defer { removeFolder() }
        appear(door("a"), door("a"))
        await extractor.finish(door("a"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) == .ready(jpeg) }
        await settle()
        #expect(extractor.asked == [door("a")])

        pictures.disappeared(door("a"))
        #expect(pictures.picture(for: door("a")) == .ready(jpeg))
        pictures.disappeared(door("a"))
        #expect(pictures.picture(for: door("a")) == .waiting)
    }

    @Test("One that appears while its canceled load is still ending is loaded again")
    func appearsWhileStopping() async {
        defer { removeFolder() }
        appear(door("a"))
        await waitUntil { !extractor.asked.isEmpty }
        let purge = Task { await pictures.purge(camera: doorCamera) }
        await waitUntil { extractor.wasCanceled }
        appear(door("a"))
        await extractor.finish(door("a"), nil)
        await purge.value
        await waitUntil { extractor.asked.count == 2 }
        await extractor.finish(door("a"), jpeg)
        await waitUntil { pictures.picture(for: door("a")) == .ready(jpeg) }
    }

    @Test("A camera removed while its picture loads gets no folder again, and other cameras go on", arguments: [true, false])
    func removedCamera(byItself: Bool) async {
        defer { removeFolder() }
        await save(door("old"))
        appear(door("old"), door("a"), door("b"), yard("x"))
        await waitUntil { extractor.asked.count == 2 && pictures.picture(for: door("old")) == .ready(jpeg) }

        let purge = Task {
            if byItself { await pictures.purge(camera: doorCamera) } else { await pictures.purge(keeping: [yardCamera]) }
        }
        await waitUntil { extractor.wasCanceled }
        // The picture was done just before it was told to stop.
        await extractor.finish(door("a"), jpeg)
        await purge.value
        await extractor.finish(yard("x"), jpeg)
        await waitUntil { pictures.picture(for: yard("x")) == .ready(jpeg) }
        await settle()

        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: doorCamera.uuidString).path))
        #expect(await isSaved(yard("x")))
        #expect(extractor.asked.count == 2)
        for clip in ["old", "a", "b"] { #expect(pictures.picture(for: door(clip)) == ClipPictures.Picture.none) }
    }
}
