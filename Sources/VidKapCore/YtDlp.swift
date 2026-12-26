import Foundation

/// Everything the app asks yt-dlp to do.
struct YtDlp: Sendable {
    enum Extractors {
        /// Only sites yt-dlp has specific support for. Answers within a second when there is none.
        case dedicated
        /// Also search the page, or treat the address as a media file.
        case any
    }

    /// What yt-dlp reports about one video.
    struct Video: Sendable {
        var title: String?
        var duration: Double?
        var thumbnail: URL?
        var playlistIndex: Int?
        var isLive: Bool
        /// The address is a plain media file, about which yt-dlp knows nothing more.
        var isBareFile: Bool
        var formats: [MediaFormat]
        /// Addresses of the formats, to recognise the same stream found twice.
        var addresses: Set<String>
    }

    struct Transfer: Sendable, Equatable {
        var formatID: String
        var received: Int64
        var total: Int64?
        /// Share of the pieces that are complete, for streams that come in pieces. Their `total` is
        /// yt-dlp's guess, which starts out far too high because it counts half-finished pieces as done.
        var completedPieces: Double?
        var bytesPerSecond: Double?
        var isFinished: Bool
    }

    let tools: Toolchain
    /// Pause between attempts at a piece that did not arrive. Growing, so half a minute without a
    /// connection is survived.
    var retryPause = "exp=1:8"

    func describe(_ request: MediaRequest, using extractors: Extractors) async throws -> [Video] {
        var arguments = [
            "--dump-single-json",
            // Lists only what is on the page itself; channels and playlists are not opened one by one.
            "--flat-playlist", "--playlist-items", "1:10",
        ]
        if extractors == .dedicated { arguments += ["--ies", "all,-generic"] }

        let result = try await run(arguments, for: request)
        guard result.status == 0, let root = JSONObject(result.output) else {
            throw VideoError(toolOutput: result.errorOutput)
        }
        guard root.string("_type") == "playlist" else { return [video(from: root, index: nil)] }
        return root.objects("entries").enumerated().map { video(from: $1, index: $0 + 1) }
    }

    /// Downloads the selected streams into `folder` and returns the finished files in order.
    /// Running it again after an interruption continues where it stopped.
    func download(
        _ request: MediaRequest, selector: String, into folder: URL,
        onTransfer: @escaping @Sendable (Transfer) -> Void
    ) async throws -> [URL] {
        let fields = "status,downloaded_bytes,total_bytes,total_bytes_estimate,speed,fragment_index,fragment_count"
        var arguments = [
            "--format", selector,
            "--output", folder.appending(path: "%(format_id)s.%(ext)s").path,
            "--concurrent-fragments", "8",
            // The default is to leave out pieces that fail, which yields a damaged video without a word.
            "--abort-on-unavailable-fragments",
            "--retries", "6", "--fragment-retries", "6",
            "--retry-sleep", "http:\(retryPause)", "--retry-sleep", "fragment:\(retryPause)",
            "--fixup", "never",  // ffmpeg rewrites every file afterwards anyway.
            "--no-simulate",
            "--print", "after_move:\(Self.fileMark)%(filepath)s",
            "--progress", "--newline", "--progress-delta", "0.25",
            "--progress-template", "download:\(Self.transferMark)%(info.format_id)s %(progress.{\(fields)})j",
        ]
        if let index = request.playlistIndex { arguments += ["--playlist-items", String(index)] }

        let files = Lines()
        let result = try await run(arguments, for: request) { line in
            if let transfer = Self.transfer(from: line) {
                onTransfer(transfer)
            } else if line.hasPrefix(Self.fileMark) {
                files.append(String(line.dropFirst(Self.fileMark.count)))
            }
        }
        guard result.status == 0, !files.all.isEmpty else { throw VideoError(toolOutput: result.errorOutput) }
        return files.all.uniqued().map { URL(filePath: $0) }
    }

    // MARK: - Running

    private func run(
        _ arguments: [String], for request: MediaRequest, onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> Subprocess.Result {
        var all = [
            "--ignore-config", "--no-update", "--no-playlist", "--no-warnings",
            "--socket-timeout", "20",
            "--js-runtimes", "node",  // In addition to deno, which is on by default.
        ]
        for (name, value) in request.headers.sorted(by: { $0.key < $1.key }) {
            guard !(name + value).contains(where: \.isNewline) else { continue }
            all += ["--add-headers", "\(name):\(value)"]
        }
        // yt-dlp takes cookies only from a file. It exists while yt-dlp runs and no longer.
        let cookieFile = try CookieFile(request.cookies)
        defer { cookieFile?.delete() }
        if let cookieFile { all += ["--cookies", cookieFile.url.path] }

        all += arguments + ["--", request.url.absoluteString]
        return try await Subprocess.run(tools.ytDlp, all, environment: tools.environment, onLine: onLine)
    }

    // MARK: - Reading the output

    private static let transferMark = "VIDKAP-TRANSFER "
    private static let fileMark = "VIDKAP-FILE "

    static func transfer(from line: String) -> Transfer? {
        guard line.hasPrefix(transferMark) else { return nil }
        let parts = line.dropFirst(transferMark.count).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let json = JSONObject(Data(parts[1].utf8)) else { return nil }
        let exact = json.double("total_bytes")
        let total = exact ?? json.double("total_bytes_estimate")
        let pieces = json.double("fragment_count").flatMap { $0 > 0 ? (json.double("fragment_index") ?? 0) / $0 : nil }
        let isFinished = json.string("status") == "finished"
        return Transfer(
            formatID: String(parts[0]),
            received: Int64(json.double("downloaded_bytes") ?? (isFinished ? total : nil) ?? 0),
            total: total.map { Int64($0) },
            completedPieces: exact == nil ? pieces : nil,
            bytesPerSecond: json.double("speed"),
            isFinished: isFinished
        )
    }

    private func video(from json: JSONObject, index: Int?) -> Video {
        let liveStatus = json.string("live_status")
        let formats = json.objects("formats")
        return Video(
            title: json.string("title"),
            duration: json.double("duration"),
            thumbnail: json.url("thumbnail"),
            playlistIndex: index,
            isLive: json.bool("is_live") || liveStatus == "is_live" || liveStatus == "is_upcoming",
            isBareFile: json.bool("direct"),
            formats: formats.compactMap(Self.format),
            addresses: Set(formats.compactMap { $0.string("url") }.map(\.withoutQuery))
        )
    }

    static func format(from json: JSONObject) -> MediaFormat? {
        guard let id = json.string("format_id"), !json.bool("has_drm") else { return nil }
        /// Some sites say -1 for what they do not know.
        func positive(_ key: String) -> Double? { json.double(key).flatMap { $0 > 0 ? $0 : nil } }
        let format = MediaFormat(
            id: id,
            width: json.int("width"),
            height: json.int("height"),
            fps: json.double("fps"),
            videoCodec: json.string("vcodec"),
            audioCodec: json.string("acodec"),
            bytes: (positive("filesize") ?? positive("filesize_approx")).map { Int64($0) },
            bitrate: positive("tbr"),
            isHDR: json.string("dynamic_range").map { $0 != "SDR" } ?? false
        )
        // Preview thumbnails are listed as formats with neither picture nor sound.
        return format.hasVideo || format.hasAudio ? format : nil
    }
}

/// The browser session, written where only this user can read it.
private struct CookieFile {
    let url: URL

    init?(_ cookies: [BrowserCookie]) throws {
        guard !cookies.isEmpty else { return nil }
        url = FileManager.default.temporaryDirectory.appending(path: "vidkap-\(UUID().uuidString).txt")
        let text = (["# Netscape HTTP Cookie File"] + cookies.compactMap(\.cookieFileLine)).joined(separator: "\n")
        guard FileManager.default.createFile(
            atPath: url.path, contents: Data((text + "\n").utf8), attributes: [.posixPermissions: 0o600]
        ) else { throw CocoaError(.fileWriteUnknown) }
    }

    func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Lines gathered on the reading thread, used after the tool has finished.
private final class Lines: @unchecked Sendable {
    private(set) var all: [String] = []
    func append(_ line: String) { all.append(line) }
}

extension String {
    /// Two links to the same stream often differ only in their access token.
    var withoutQuery: String {
        String(prefix { $0 != "?" && $0 != "#" })
    }
}
