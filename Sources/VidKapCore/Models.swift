import Foundation

/// What to ask a site for, including what the browser sent when it played the video itself.
public struct MediaRequest: Codable, Equatable, Sendable {
    public var url: URL
    public var headers: [String: String]
    /// 1-based position when a page (a post with several clips) holds more than one video.
    public var playlistIndex: Int?
    /// Session cookies are kept in memory only; see `CodingKeys`.
    public var cookies: [BrowserCookie] = []

    public init(url: URL, headers: [String: String] = [:], playlistIndex: Int? = nil, cookies: [BrowserCookie] = []) {
        self.url = url
        self.headers = headers
        self.playlistIndex = playlistIndex
        self.cookies = cookies
    }

    private enum CodingKeys: String, CodingKey {
        // Without `cookies`: the download history on disk must not contain anyone's session.
        case url, headers, playlistIndex
    }
}

public struct BrowserCookie: Codable, Equatable, Sendable {
    public var domain: String
    public var path: String
    public var name: String
    public var value: String
    public var secure: Bool
    public var hostOnly: Bool
    public var expirationDate: Double?

    public init(
        domain: String, path: String = "/", name: String, value: String,
        secure: Bool = false, hostOnly: Bool = true, expirationDate: Double? = nil
    ) {
        self.domain = domain
        self.path = path
        self.name = name
        self.value = value
        self.secure = secure
        self.hostOnly = hostOnly
        self.expirationDate = expirationDate
    }

    /// One line of the cookies.txt format yt-dlp reads, or nil if the cookie cannot be written safely.
    var cookieFileLine: String? {
        let fields = [
            hostOnly ? domain : (domain.hasPrefix(".") ? domain : ".\(domain)"),
            hostOnly ? "FALSE" : "TRUE",
            path,
            secure ? "TRUE" : "FALSE",
            String(Int(expirationDate ?? 0)),
            name,
            value,
        ]
        guard !fields.contains(where: { $0.contains(where: { $0.isNewline || $0 == "\t" }) }) else { return nil }
        return fields.joined(separator: "\t")
    }
}

/// A video that can be downloaded, and the qualities it comes in.
public struct VideoSource: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let duration: Double?
    public let thumbnail: URL?
    public let site: String
    /// Best first.
    public let qualities: [Quality]
    let request: MediaRequest

    init(
        title: String, duration: Double?, thumbnail: URL?, site: String,
        qualities: [Quality], request: MediaRequest
    ) {
        id = UUID()
        self.title = title
        self.duration = duration
        self.thumbnail = thumbnail
        self.site = site
        self.qualities = qualities
        self.request = request
    }
}

public struct Quality: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    /// Lines of the equivalent 16:9 picture, so 1920×1080, 1920×800 and 1080×1920 are all 1080.
    public let lines: Int?
    public let fps: Int?
    public let isHDR: Bool
    /// Kilobits per second.
    public let bitrate: Int?
    public let estimatedBytes: Int64?
    /// QuickTime cannot play this one as it is; it has to be converted after downloading.
    public let needsConversion: Bool

    /// yt-dlp format selection.
    let selector: String
    /// Expected size of each file the selection downloads: the picture, then the sound.
    let partBytes: [Int64?]

    public var label: String {
        if let lines { return "\(lines)p" }
        if let bitrate { return String(format: "%.1f Mbps", locale: .turkish, Double(bitrate) / 1000) }
        return "Orijinal"
    }

    public var detail: String {
        var parts: [String] = []
        switch lines {
        case 4320: parts.append("8K")
        case 2160: parts.append("4K")
        case 1440: parts.append("2K")
        default: break
        }
        if let fps, fps > 30 { parts.append("\(fps) fps") }
        if isHDR { parts.append("HDR") }
        return parts.joined(separator: " · ")
    }
}

public enum VideoCodec: String, Codable, Sendable {
    case h264, hevc, av1, vp9, other
    /// The site did not say. In practice this is nearly always H.264.
    case unknown

    init(_ name: String?) {
        guard let name = name?.lowercased() else {
            self = .unknown
            return
        }
        func starts(_ prefixes: String...) -> Bool { prefixes.contains { name.hasPrefix($0) } }
        if starts("avc", "h264") {
            self = .h264
        } else if starts("hvc", "hev", "h265", "dvh") {
            self = .hevc
        } else if starts("av01", "av1") {
            self = .av1
        } else if starts("vp9", "vp09") {
            self = .vp9
        } else {
            self = .other
        }
    }
}

extension Locale {
    static let turkish = Locale(identifier: "tr_TR")
}
