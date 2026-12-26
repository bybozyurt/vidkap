import Foundation
import os

/// What the browser knows about the video the user pointed at.
public struct PageContext: Codable, Sendable {
    public struct Media: Codable, Sendable {
        public enum Kind: String, Codable, Sendable { case hls, dash, file }
        public var url: URL
        public var kind: Kind
        public var headers: [String: String]

        public init(url: URL, kind: Kind, headers: [String: String] = [:]) {
            self.url = url
            self.kind = kind
            self.headers = headers
        }
    }

    /// Address of the tab.
    public var pageURL: URL
    /// The video's own address when it differs: a post inside a feed, or an embedded player.
    public var videoURL: URL?
    public var title: String?
    public var thumbnail: URL?
    /// Measured from the playing video, which tells the real one apart from adverts.
    public var duration: Double?
    public var width: Int?
    public var height: Int?
    /// Streams the page loaded, the likeliest first.
    public var media: [Media]?
    /// The player uses copy protection.
    public var isProtected: Bool?
    /// Sent only after the user agreed to use their session on this site.
    public var cookies: [BrowserCookie]?

    public init(
        pageURL: URL, videoURL: URL? = nil, title: String? = nil, duration: Double? = nil,
        media: [Media]? = nil, isProtected: Bool? = nil, cookies: [BrowserCookie]? = nil
    ) {
        self.pageURL = pageURL
        self.videoURL = videoURL
        self.title = title
        self.duration = duration
        self.media = media
        self.isProtected = isProtected
        self.cookies = cookies
    }
}

/// Finds the downloadable videos behind a page.
///
/// Sites yt-dlp supports are asked by address. For the rest, the streams the browser was seen
/// loading are used, and as a last resort the page itself is searched.
public struct VideoFinder: Sendable {
    private static let log = Logger(subsystem: "local.vidkap", category: "find")

    private let ytDlp: YtDlp
    private let ffmpeg: FFmpeg

    public init(tools: Toolchain) {
        ytDlp = YtDlp(tools: tools)
        ffmpeg = FFmpeg(tools: tools)
    }

    public func videos(at address: URL) async throws -> [VideoSource] {
        try await videos(on: PageContext(pageURL: address))
    }

    public func videos(on page: PageContext) async throws -> [VideoSource] {
        let addresses = [page.videoURL, page.pageURL].compactMap(\.self).filter(\.isWeb).uniqued()
        guard !addresses.isEmpty else { throw VideoError.noVideo }
        let cookies = page.cookies ?? []
        var failure: VideoError?

        // Both at once: whichever site this is, the answer should not take twice as long.
        async let observed = observedVideos(on: page)

        for address in addresses {
            if let player = address.vimeoPlayer {
                let request = MediaRequest(url: player, cookies: cookies)
                if let videos = try? await sources(for: request, using: .dedicated, page: page), !videos.isEmpty { return videos }
            }
            do {
                let request = MediaRequest(url: address, cookies: cookies)
                let videos = try await sources(for: request, using: .dedicated, page: page)
                if !videos.isEmpty { return videos }
            } catch let error as VideoError {
                failure = failure ?? (error == .noVideo ? nil : error)
            }
        }

        let (videos, observedFailure) = await observed
        if !videos.isEmpty { return videos }
        failure = failure ?? observedFailure

        for address in addresses where failure == nil {
            do {
                let headers = ["Referer": page.pageURL.absoluteString]
                let request = MediaRequest(url: address, headers: headers, cookies: cookies)
                let videos = try await sources(for: request, using: .any, page: page)
                if !videos.isEmpty { return videos }
            } catch let error as VideoError {
                failure = error == .noVideo ? nil : error
            }
        }
        throw failure ?? (page.isProtected == true ? .drmProtected : .noVideo)
    }

    // MARK: - Streams seen by the browser

    private func observedVideos(on page: PageContext) async -> ([VideoSource], VideoError?) {
        let seen = (page.media ?? []).filter(\.url.isWeb)
        let media = await PlaylistReader(cookies: page.cookies ?? []).withoutParts(seen).prefix(5)
        guard !media.isEmpty else { return ([], nil) }

        let results = await withTaskGroup(of: (Int, Result<[Candidate], VideoError>).self) { group in
            for (index, item) in media.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await candidates(for: item, page: page)))
                    } catch let error as VideoError {
                        return (index, .failure(error))
                    } catch {
                        return (index, .failure(.other(error.localizedDescription)))
                    }
                }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
        var found: [Candidate] = []
        var failure: VideoError?
        for (index, item) in media.enumerated() {
            switch results[index] {
            case .success(let candidates)?: found += candidates
            case .failure(let error)?:
                Self.log.error("\(item.kind.rawValue, privacy: .public) stream failed: \(String(describing: error), privacy: .public)")
                failure = failure ?? error
            case nil: break
            }
        }
        let relevant = Self.relevant(found, duration: page.duration)
        // The one on screen could not be read. What is left are its neighbours, adverts mostly.
        if failure != nil, let duration = page.duration, !relevant.contains(where: { $0.lasts(duration) }) {
            return ([], failure)
        }
        return (relevant.map(\.source), failure)
    }

    struct Candidate: Sendable {
        var source: VideoSource
        /// Where it was found.
        var address: String
        /// The streams it leads to.
        var streams: Set<String>

        /// Whether this is as long as the video on screen, give or take what players round off.
        func lasts(_ duration: Double) -> Bool {
            guard let length = source.duration else { return false }
            return abs(length - duration) <= max(2, duration * 0.01)
        }
    }

    /// Drops parts of a stream already covered by its master playlist, then whatever is not the
    /// video on screen (adverts, previews) if its length gives it away.
    static func relevant(_ candidates: [Candidate], duration: Double?) -> [Candidate] {
        var unique: [Candidate] = []
        for (index, candidate) in candidates.enumerated() {
            let isPart = candidates.enumerated().contains { otherIndex, other in
                otherIndex != index && other.address != candidate.address
                    && other.streams.contains(candidate.address)
            }
            let isRepeat = unique.contains { $0.address == candidate.address }
            if !isPart, !isRepeat { unique.append(candidate) }
        }
        if let duration, duration.isFinite, duration > 0 {
            if let match = unique.first(where: { $0.lasts(duration) }) { return [match] }
        }
        return unique.sorted { ($0.source.duration ?? 0) > ($1.source.duration ?? 0) }
    }

    private func candidates(for media: PageContext.Media, page: PageContext) async throws -> [Candidate] {
        let request = MediaRequest(url: media.url, headers: media.headers, cookies: page.cookies ?? [])
        let address = media.url.absoluteString.withoutQuery
        if media.kind == .file {
            guard let source = try await bareFile(request, page: page) else { return [] }
            return [Candidate(source: source, address: address, streams: [address])]
        }
        return try await ytDlp.describe(request, using: .any).compactMap { video in
            var video = video
            video.title = page.title ?? video.title
            return source(from: video, request: request, page: page).map {
                Candidate(source: $0, address: address, streams: video.addresses)
            }
        }
    }

    // MARK: - Building sources

    private func sources(
        for request: MediaRequest, using extractors: YtDlp.Extractors, page: PageContext
    ) async throws -> [VideoSource] {
        let videos = try await ytDlp.describe(request, using: extractors)
        if !videos.isEmpty, videos.allSatisfy(\.isLive) { throw VideoError.liveStream }
        var sources: [VideoSource] = []
        for video in videos where !video.isLive {
            if video.isBareFile {
                if let file = try await bareFile(request, page: page) { sources.append(file) }
            } else if let source = source(from: video, request: request, page: page) {
                sources.append(source)
            }
        }
        return sources
    }

    private func source(from video: YtDlp.Video, request: MediaRequest, page: PageContext) -> VideoSource? {
        var formats = video.formats
        // A lone stream of unknown size is the one on screen.
        if formats.count == 1, formats[0].height == nil {
            formats[0].width = page.width
            formats[0].height = page.height
        }
        let qualities = QualityPicker.qualities(
            from: formats, duration: video.duration ?? page.duration, playable: Toolchain.playableCodecs
        )
        guard !qualities.isEmpty else { return nil }
        var request = request
        request.playlistIndex = video.playlistIndex
        return VideoSource(
            title: Self.title(video.title ?? page.title, request: request),
            duration: video.duration ?? page.duration,
            thumbnail: video.thumbnail ?? page.thumbnail,
            site: (page.videoURL ?? page.pageURL).siteName,
            qualities: qualities,
            request: request
        )
    }

    /// A plain MP4 or WebM: one quality, whose details are in the file itself.
    private func bareFile(_ request: MediaRequest, page: PageContext) async throws -> VideoSource? {
        // Cookies would be visible to other programs on a command line, so ffprobe never gets them;
        // what the browser measured has to do.
        let file = request.cookies.isEmpty
            ? try await ffmpeg.inspect(request.url.absoluteString, headers: request.headers) : nil
        if let file, file.picture == nil { return nil }
        let codec = file?.picture?.codec ?? .unknown
        let quality = Quality(
            id: "file",
            lines: QualityPicker.lines(
                width: file?.picture?.width ?? page.width, height: file?.picture?.height ?? page.height
            ),
            fps: file?.picture?.fps.map { Int($0.rounded()) },
            isHDR: false,
            bitrate: nil,
            estimatedBytes: file?.bytes,
            needsConversion: !(codec == .unknown || Toolchain.playableCodecs.contains(codec)),
            selector: "b*",
            partBytes: [file?.bytes]
        )
        return VideoSource(
            title: Self.title(page.title, request: request),
            duration: file?.duration ?? page.duration,
            thumbnail: page.thumbnail,
            site: (page.videoURL ?? page.pageURL).siteName,
            qualities: [quality],
            request: request
        )
    }

    private static func title(_ title: String?, request: MediaRequest) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard trimmed.isEmpty else { return trimmed }
        let name = request.url.deletingPathExtension().lastPathComponent
        return name.isEmpty || name == "/" ? "Video" : name
    }
}

extension URL {
    var isWeb: Bool { scheme == "http" || scheme == "https" }

    var siteName: String {
        let host = host() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// vimeo.com/76979871 → player.vimeo.com/video/76979871
    ///
    /// Vimeo's own pages want a login even for public videos. The player that other sites embed does not.
    var vimeoPlayer: URL? {
        guard siteName == "vimeo.com",
              let match = path().wholeMatch(of: /(?:\/[\w-]+)*?\/(\d+)(?:\/([0-9a-f]+))?\/?/) else { return nil }
        // Unlisted videos carry a key in their address.
        let key = match.2.map { "?h=\($0)" } ?? ""
        return URL(string: "https://player.vimeo.com/video/\(match.1)\(key)")
    }
}
