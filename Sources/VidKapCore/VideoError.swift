import Foundation

/// Why a video could not be found or downloaded, in words the user can act on.
public enum VideoError: Error, Equatable, Codable, Sendable {
    case noVideo
    case loginRequired
    case forbidden
    case drmProtected
    case liveStream
    case unavailable
    case network
    /// Part of the video never arrived.
    case incomplete
    case diskFull
    case missingTools([String])
    case other(String)

    /// Stable name the browser extension decides on.
    public var code: String {
        switch self {
        case .noVideo: "no_video"
        case .loginRequired: "login_required"
        case .forbidden: "forbidden"
        case .drmProtected: "drm"
        case .liveStream: "live"
        case .unavailable: "unavailable"
        case .network: "network"
        case .incomplete: "incomplete"
        case .diskFull: "disk_full"
        case .missingTools: "missing_tools"
        case .other: "other"
        }
    }

    public var message: String {
        switch self {
        case .noVideo: "Bu sayfada indirilebilir bir video bulamadım."
        case .loginRequired: "Site bu video için giriş yapılmasını istiyor."
        case .forbidden: "Site isteği reddetti."
        case .drmProtected: "Bu video kopya korumalı (DRM), indirilemez."
        case .liveStream: "Canlı yayın bitmeden indirilemez."
        case .unavailable: "Video kaldırılmış ya da bulunduğun ülkede kapalı."
        case .network: "Siteye bağlanamadım."
        case .incomplete: "Videonun bir bölümü gelmedi."
        case .diskFull: "Diskte yeterli yer yok."
        case .missingTools(let names): "Eksik araç: \(names.joined(separator: ", "))"
        case .other: "Beklenmeyen bir hata oldu."
        }
    }

    public var suggestion: String? {
        switch self {
        case .noVideo: "Sayfayı yenile, videoyu başlat ve tekrar dene."
        case .loginRequired: "Videoyu tarayıcıdaki İndir düğmesinden başlatıp “Oturumumla dene”yi seç."
        case .forbidden: "Sayfayı yenileyip tekrar dene. Sürerse Ayarlar’dan yt-dlp’yi güncelle."
        case .network: "İnternet bağlantını kontrol edip tekrar dene."
        case .incomplete: "Yeniden dene; kaldığı yerden devam eder."
        case .missingTools: "Terminal’de çalıştır: brew install yt-dlp ffmpeg"
        case .other(let detail): detail.isEmpty ? nil : detail
        case .drmProtected, .liveStream, .unavailable, .diskFull: nil
        }
    }

    /// Works out what went wrong from the text a tool printed.
    init(toolOutput: String) {
        let lines = toolOutput.split(whereSeparator: \.isNewline).map(String.init)
        // When a piece of a stream fails, the reason is here and the last line only a consequence of it.
        let abandoned = lines.last { $0.contains("Giving up after") }
        let line = abandoned ?? lines.last { $0.contains("ERROR:") } ?? lines.last ?? ""
        let text = line.lowercased()
        func mentions(_ phrases: String...) -> Bool { phrases.contains { text.contains($0) } }

        if mentions("no space left") {
            self = .diskFull
        } else if mentions("drm") {
            self = .drmProtected
        } else if mentions(
            "sign in", "log in", "login", "logged-in", "--cookies", "registered users", "private video",
            "http error 401", "401 unauthorized", "subscribers", "members-only", "requires authentication"
        ) {
            self = .loginRequired
        } else if abandoned != nil, mentions("http error 404", "http error 410") {
            self = .incomplete
        } else if mentions("unsupported url", "no video", "no media", "no formats", "there's no video") {
            self = .noVideo
        } else if mentions("http error 403", "forbidden") {
            self = .forbidden
        } else if mentions(
            "http error 404", "http error 410", "404 not found", "unavailable", "not available", "has been removed",
            "no longer available", "does not exist", "been terminated"
        ) {
            self = .unavailable
        } else if mentions("live event will begin", "premieres in", "is not currently live") {
            self = .liveStream
        } else if mentions(
            "failed to resolve", "input/output error", "getaddrinfo", "nodename nor servname", "timed out", "unable to connect",
            "connection refused", "network is unreachable", "connection reset", "connection aborted",
            "remote end closed", "incompleteread"
        ) {
            self = .network
        } else if mentions("unable to continue", "write to closed file", "file is empty") {
            self = .incomplete
        } else {
            self = .other(Self.withoutPrefix(line))
        }
    }

    private static func withoutPrefix(_ line: String) -> String {
        guard let range = line.range(of: "ERROR:") else { return line.trimmingCharacters(in: .whitespaces) }
        let text = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        // yt-dlp appends instructions for reporting bugs to its own project.
        return text.components(separatedBy: "; please report this issue").first ?? text
    }
}
