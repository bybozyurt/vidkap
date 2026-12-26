import Foundation
import Testing
@testable import VidKapCore

private let server = ProcessInfo.processInfo.environment["VIDKAP_TEST_SERVER"].flatMap(URL.init(string:))

/// Runs the real yt-dlp and ffmpeg against the local test site. `make test-tools` starts it.
@Suite(.enabled(if: server != nil, "needs the local test site: make test-tools"))
struct RealToolTests {
    private let site = server ?? URL(filePath: "/")
    private let folder = FileManager.default.temporaryDirectory.appending(path: "vidkap-tools-\(UUID().uuidString)")

    private func page(
        _ name: String, media: [(String, PageContext.Media.Kind)] = [], headers: [String: String] = [:],
        duration: Double? = nil, cookies: [BrowserCookie]? = nil
    ) -> PageContext {
        PageContext(
            pageURL: site.appending(path: name), title: "Deneme", duration: duration,
            media: media.map { .init(url: site.appending(path: $0.0), kind: $0.1, headers: headers) },
            cookies: cookies
        )
    }

    private func find(_ page: PageContext) async throws -> VideoSource {
        try await #require(VideoFinder(tools: Toolchain.locate()).videos(on: page).first)
    }

    private func download(
        _ video: VideoSource, _ label: String, quickTime: Bool = true,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws -> (file: URL, info: FFmpeg.File) {
        let quality = try #require(video.qualities.first { $0.label == label })
        let job = DownloadJob(request: video.request, quality: quality, mustPlayInQuickTime: quickTime)
        let file = try await ToolDownloadEngine().download(job, in: folder, onProgress: onProgress)
        return (file, try await FFmpeg(tools: Toolchain.locate()).inspect(file.path))
    }

    @Test func downloadsTheChosenQualityOfAStream() async throws {
        let video = try await find(page("stream.html", media: [
            ("media/hls/v0.m3u8", .hls), ("media/hls/master.m3u8", .hls), ("media/advert.mp4", .file),
        ], duration: 20))
        #expect(video.qualities.map(\.label) == ["1080p", "720p", "360p"])
        #expect(video.title == "Deneme")
        let result = try await download(video, "720p")
        #expect(result.info.picture?.codec == .h264)
        #expect(result.info.picture?.height == 720)
        #expect(result.info.sound == "aac")
        #expect(abs((result.info.duration ?? 0) - 20) < 0.5)
        #expect(await FFmpeg.isPlayable(result.file))
    }

    @Test func findsAllQualitiesAfterALongSession() async throws {
        // Every quality the player switched to since is newer than the list of all of them.
        let visited = (0..<4).flatMap { round in ["v0", "v1", "v2"].map { "media/hls/\($0).m3u8?again=\(round)" } }
        var page = page("stream.html", duration: 20)
        page.media = (visited + ["media/hls/master.m3u8"]).map {
            .init(url: URL(string: $0, relativeTo: site.appending(path: "/"))!.absoluteURL, kind: .hls)
        }
        #expect(try await find(page).qualities.map(\.label) == ["1080p", "720p", "360p"])
    }

    @Test func saysSoWhenAVideoIsCopyProtected() async throws {
        var page = page("index.html")
        page.isProtected = true
        await #expect(throws: VideoError.drmProtected) { try await find(page) }
    }

    @Test func convertsWhatQuickTimeCannotPlay() async throws {
        let video = try await find(page("vp9.html", media: [("media/dash/manifest.mpd", .dash)]))
        #expect(video.qualities.map(\.label) == ["1440p", "720p"])
        #expect(video.qualities.map(\.needsConversion) == [true, true])
        let steps = Recorder()
        let result = try await download(video, "1440p") { steps.add($0) }
        #expect(result.info.picture?.codec == .hevc)
        #expect(result.info.picture?.height == 1440)
        #expect(result.info.sound == "aac")
        #expect(await FFmpeg.isPlayable(result.file))
        // These streams carry no length of their own; progress and bitrate both depend on measuring it.
        #expect(steps.converted ?? 0 > 0.9)
        #expect(result.info.bitrate ?? 0 > 7_000_000)
    }

    @Test func keepsTheOriginalPictureWhenConvertingIsOff() async throws {
        let video = try await find(page("vp9.html", media: [("media/dash/manifest.mpd", .dash)]))
        let result = try await download(video, "720p", quickTime: false)
        #expect(result.info.picture?.codec == .vp9)
        #expect(result.info.sound == "aac")
        // The reason conversion is on by default.
        #expect(await FFmpeg.isPlayable(result.file) == false)
    }

    @Test func convertsOldWebMEvenWhenConvertingIsOff() async throws {
        let video = try await find(page("old.html", media: [("media/clip-vp8.webm", .file)]))
        let result = try await download(video, "480p", quickTime: false)
        #expect(result.info.picture?.codec == .h264)
        #expect(await FFmpeg.isPlayable(result.file))
    }

    @Test func readsTheQualityOfABareFileFromTheFileItself() async throws {
        let video = try await find(page("media/clip-720.mp4"))
        #expect(video.qualities.map(\.label) == ["720p"])
        #expect(video.qualities[0].estimatedBytes ?? 0 > 1_000_000)
        #expect(abs((video.duration ?? 0) - 20) < 0.5)
    }

    @Test func findsAVideoWrittenInThePage() async throws {
        let video = try await find(page("direct.html"))
        let result = try await download(video, video.qualities[0].label)
        #expect(result.info.picture?.height == 720)
    }

    @Test func continuesWhereItStopped() async throws {
        let video = try await find(page("stream.html", media: [("slow/hls/master.m3u8", .hls)]))
        let half = Recorder()
        let first = Task { try await download(video, "720p") { half.add($0) } }
        // Eight of the ten pieces arrive together; stop while the last two are on their way.
        while half.received < 5_600_000 { try await Task.sleep(for: .milliseconds(20)) }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }

        let rest = Recorder()
        let result = try await download(video, "720p") { rest.add($0) }
        // Not from zero: what had arrived before counts from the first report on.
        #expect(rest.firstReceived ?? 0 > 5_000_000)
        #expect(abs((result.info.duration ?? 0) - 20) < 0.5)
        #expect(await FFmpeg.isPlayable(result.file))
    }

    @Test func neverPassesOffADamagedVideoAsComplete() async throws {
        let video = try await find(page("stream.html", media: [("broken/hls/master.m3u8", .hls)]))
        let quality = try #require(video.qualities.first { $0.label == "360p" })
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ytDlp = try YtDlp(tools: Toolchain.locate(), retryPause: "0")
        await #expect(throws: VideoError.incomplete) {
            try await ytDlp.download(video.request, selector: quality.selector, into: folder) { _ in }
        }
    }

    @Test func sendsTheHeadersThePlayerSent() async throws {
        let media: [(String, PageContext.Media.Kind)] = [("guarded/hls/master.m3u8", .hls)]
        await #expect(throws: VideoError.forbidden) { try await find(page("embed.html", media: media)) }
        let referer = "http://127.0.0.1:\(site.port ?? 80)/player.html"
        let video = try await find(page("embed.html", media: media, headers: ["Referer": referer]))
        let result = try await download(video, "360p")
        #expect(result.info.picture?.height == 360)
    }

    @Test func usesTheSessionOnlyWhenGivenOne() async throws {
        // By number: Python's cookie handling treats the bare name "localhost" as a special case.
        let address = URL(string: "http://127.0.0.1:\(site.port ?? 80)/private/hls/master.m3u8")!
        var page = page("members.html")
        page.media = [.init(url: address, kind: .hls)]
        await #expect(throws: VideoError.loginRequired) { try await find(page) }
        page.cookies = [BrowserCookie(domain: "127.0.0.1", name: "session", value: "ok")]
        let video = try await find(page)
        let result = try await download(video, "360p")
        #expect(result.info.picture?.height == 360)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        let cookieFiles = leftovers.filter { $0.hasPrefix("vidkap-") && $0.hasSuffix(".txt") }
        #expect(cookieFiles.isEmpty)
    }

    @Test func saysSoWhenThereIsNoVideo() async throws {
        await #expect(throws: VideoError.noVideo) { try await find(page("index.html")) }
    }

    @Test func saysSoWhenTheSiteCannotBeReached() async throws {
        let nowhere = PageContext(pageURL: URL(string: "http://127.0.0.1:9/video")!)
        await #expect(throws: VideoError.network) { try await find(nowhere) }
    }
}

/// On its own: it takes the test site offline, which would disturb the others.
@Suite(.enabled(if: server != nil && ProcessInfo.processInfo.environment["VIDKAP_TEST_OFFLINE"] != nil))
struct LostConnectionTests {
    @Test func survivesAShortLossOfConnection() async throws {
        let site = try #require(server)
        let folder = FileManager.default.temporaryDirectory.appending(path: "vidkap-drop-\(UUID().uuidString)")
        let page = PageContext(
            pageURL: site.appending(path: "stream.html"),
            media: [.init(url: site.appending(path: "slow/hls/master.m3u8"), kind: .hls)]
        )
        let video = try await #require(VideoFinder(tools: Toolchain.locate()).videos(on: page).first)
        let quality = try #require(video.qualities.first { $0.label == "720p" })
        let job = DownloadJob(request: video.request, quality: quality, mustPlayInQuickTime: true)

        let progress = Recorder()
        async let file = ToolDownloadEngine().download(job, in: folder) { progress.add($0) }
        while progress.received < 1_000_000 { try await Task.sleep(for: .milliseconds(20)) }
        _ = try? await URLSession.shared.data(from: site.appending(path: "drop").appending(queryItems: [.init(name: "ms", value: "2500")]))

        let info = try await FFmpeg(tools: Toolchain.locate()).inspect(file.path)
        #expect(abs((info.duration ?? 0) - 20) < 0.5)
        #expect(info.bytes ?? 0 > 6_000_000)
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [DownloadProgress] = []

    func add(_ step: DownloadProgress) { lock.withLock { steps.append(step) } }
    var all: [DownloadProgress] { lock.withLock { steps } }
    private var amounts: [Int64] {
        all.compactMap { if case .downloading(let received, _, _) = $0 { received } else { nil } }
    }
    var received: Int64 { amounts.last ?? 0 }
    var converted: Double? {
        all.compactMap { if case .converting(let fraction, _) = $0 { fraction } else { nil } }.max()
    }
    var firstReceived: Int64? { amounts.first { $0 > 0 } }
}
