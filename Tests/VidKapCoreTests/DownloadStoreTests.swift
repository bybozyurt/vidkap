import Foundation
import Testing
import VidKapBridge
@testable import VidKapCore

/// Stands in for yt-dlp and ffmpeg: each download runs until the test lets it finish or fail.
private actor FakeEngine: DownloadEngine {
    enum Outcome { case success, failure(VideoError) }

    private(set) var started: [String] = []
    private(set) var runningNow = 0
    private(set) var mostAtOnce = 0
    private var outcomes: [String: Outcome] = [:]

    func settle(_ name: String, _ outcome: Outcome = .success) { outcomes[name] = outcome }
    func forget(_ name: String) { outcomes[name] = nil }

    private func begin(_ name: String) {
        started.append(name)
        runningNow += 1
        mostAtOnce = max(mostAtOnce, runningNow)
    }

    private func end() { runningNow -= 1 }
    private func outcome(_ name: String) -> Outcome? { outcomes[name] }

    nonisolated func download(
        _ job: DownloadJob, in folder: URL, onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        let name = job.request.url.lastPathComponent
        await begin(name)
        do {
            onProgress(.downloading(received: 50, total: 100, bytesPerSecond: 10))
            while true {
                switch await outcome(name) {
                case .success:
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let file = folder.appending(path: "video.mp4")
                    try Data("film".utf8).write(to: file)
                    await end()
                    return file
                case .failure(let error): throw error
                case nil: try await Task.sleep(for: .milliseconds(5))
                }
            }
        } catch {
            await end()
            throw error
        }
    }
}

@MainActor
@Suite struct DownloadStoreTests {
    private let engine = FakeEngine()
    private let paths: AppPaths
    private let preferences: Preferences
    private let store: DownloadStore

    init() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "vidkap-tests-\(UUID().uuidString)")
        paths = AppPaths(base: base)
        try paths.createFolders()
        preferences = Preferences(in: paths)
        preferences.downloadFolder = base.appending(path: "Videolar")
        store = DownloadStore(paths: paths, preferences: preferences, engine: engine)
    }

    private func video(_ name: String) -> VideoSource {
        let quality = Quality(
            id: "720", lines: 720, fps: nil, isHDR: false, bitrate: nil, estimatedBytes: 100,
            needsConversion: false, selector: "b*", partBytes: [100]
        )
        return VideoSource(
            title: name, duration: 1, thumbnail: nil, site: "example.com", qualities: [quality],
            request: MediaRequest(url: URL(string: "https://example.com/\(name)")!)
        )
    }

    private func add(_ name: String) -> DownloadItem {
        let source = video(name)
        return store.add(source, quality: source.qualities[0])
    }

    private func wait(
        for what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
    ) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record(what, sourceLocation: sourceLocation)
    }

    @Test func savesAFinishedVideoInTheChosenFolder() async throws {
        let item = add("a")
        try await wait(for: "progress") { item.fraction == 0.5 }
        #expect(item.statusText.hasPrefix("%50 · "))
        await engine.settle("a")
        try await wait(for: "completion") { item.state == .completed }
        #expect(item.file?.lastPathComponent == "a (720p).mp4")
        #expect(try String(contentsOf: #require(item.file), encoding: .utf8) == "film")
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.work.path).isEmpty)
    }

    @Test func runsOnlyAsManyAtOnceAsAllowed() async throws {
        preferences.simultaneousDownloads = 2
        let items = ["a", "b", "c"].map(add)
        try await wait(for: "two to start") { await engine.started.count == 2 }
        #expect(items[2].state == .queued)
        await engine.settle("a")
        try await wait(for: "the third to start") { await engine.started == ["a", "b", "c"] }
        #expect(await engine.mostAtOnce == 2)
    }

    @Test func pausingFreesTheSlotAndResumingContinues() async throws {
        preferences.simultaneousDownloads = 1
        let first = add("a")
        let second = add("b")
        try await wait(for: "progress") { first.fraction == 0.5 }
        store.pause(first)
        #expect(first.state == .paused)
        #expect(first.statusText == "Duraklatıldı · %50")
        try await wait(for: "the next one") { second.state == .downloading }
        store.resume(first)
        #expect(first.state == .queued)
        await engine.settle("b")
        await engine.settle("a")
        try await wait(for: "both") { first.state == .completed && second.state == .completed }
        #expect(await engine.started == ["a", "b", "a"])
    }

    @Test func survivesPausingAndResumingInOneBreath() async throws {
        let item = add("a")
        try await wait(for: "progress") { item.state == .downloading }
        for _ in 0..<5 {
            store.pause(item)
            store.resume(item)
        }
        await engine.settle("a")
        try await wait(for: "completion") { item.state == .completed }
        // Two tools must never write to the same files.
        #expect(await engine.mostAtOnce == 1)
    }

    @Test func explainsAFailureAndCanRetry() async throws {
        await engine.settle("a", .failure(.network))
        let item = add("a")
        try await wait(for: "failure") { item.state == .failed(.network) }
        await engine.settle("a")
        store.resume(item)
        try await wait(for: "completion") { item.state == .completed }
    }

    @Test func askingTwiceDoesNotDownloadTwice() async throws {
        let item = add("a")
        #expect(add("a") === item)
        #expect(store.items.count == 1)
        await engine.settle("a")
        try await wait(for: "completion") { item.state == .completed }
        // Once it is done, asking again means wanting another copy.
        let again = add("a")
        try await wait(for: "second completion") { again.state == .completed }
        #expect(again.file?.lastPathComponent == "a (720p) 2.mp4")
    }

    @Test func removingStopsTheDownloadAndCleansUp() async throws {
        let item = add("a")
        let folder = paths.work.appending(path: item.id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await wait(for: "start") { item.state == .downloading }
        store.remove(item)
        #expect(store.items.isEmpty)
        try await wait(for: "clean-up") {
            let stopped = await engine.runningNow == 0
            return stopped && !FileManager.default.fileExists(atPath: folder.path)
        }
    }

    @Test func removingAFinishedDownloadKeepsTheVideo() async throws {
        await engine.settle("a")
        let item = add("a")
        try await wait(for: "completion") { item.state == .completed }
        store.removeFinished()
        #expect(store.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: try #require(item.file).path))
    }

    @Test func remembersTheListAndCanContinueAfterARestart() async throws {
        await engine.settle("done")
        let done = add("done")
        let open = add("open")
        try await wait(for: "both") { done.state == .completed && open.fraction == 0.5 }
        store.suspendAll()

        let reopened = DownloadStore(paths: paths, preferences: Preferences(in: paths), engine: engine)
        #expect(reopened.items.map(\.title) == ["open", "done"])
        #expect(reopened.items.map(\.state) == [.paused, .completed])
        await engine.settle("open")
        reopened.resume(reopened.items[0])
        try await wait(for: "completion") { reopened.items[0].state == .completed }
    }
}
