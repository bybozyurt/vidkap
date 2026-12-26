import Foundation

/// Reads HLS playlists just far enough to tell a video from its parts.
///
/// A player loads the list of all qualities once, then another playlist for every quality it switches
/// to. After a few minutes of watching, the one that matters is the oldest of many.
struct PlaylistReader: Sendable {
    let cookies: [BrowserCookie]

    /// Puts lists of qualities first and leaves out the playlists they lead to.
    func withoutParts(_ media: [PageContext.Media]) async -> [PageContext.Media] {
        let playlists = media.filter { $0.kind == .hls }.prefix(30)
        guard playlists.count > 1 else { return media }

        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let parts = await withTaskGroup(of: (URL, Set<String>).self) { group in
            for playlist in playlists {
                group.addTask { (playlist.url, await read(playlist, session: session)) }
            }
            return await group.reduce(into: [URL: Set<String>]()) { $0[$1.0] = $1.1 }
        }
        let covered = parts.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        let lists = media.filter { parts[$0.url]?.isEmpty == false }
        let others = media.filter {
            parts[$0.url]?.isEmpty != false && !covered.contains($0.url.absoluteString.withoutQuery)
        }
        return lists + others
    }

    /// What a list of qualities points to, without access tokens. Empty for any other playlist.
    static func parts(of text: String, at address: URL) -> Set<String> {
        guard text.contains("#EXT-X-STREAM-INF") else { return [] }
        let links = text.split(whereSeparator: \.isNewline).compactMap { line -> Substring? in
            guard line.hasPrefix("#") else { return line }
            // Sound and subtitles are named inside a tag.
            guard let start = line.range(of: "URI=\"")?.upperBound else { return nil }
            return line[start...].prefix { $0 != "\"" }
        }
        return Set(links.compactMap {
            URL(string: $0.trimmingCharacters(in: .whitespaces), relativeTo: address)?.absoluteString.withoutQuery
        })
    }

    /// Empty as well when it cannot be read; yt-dlp will then find out why.
    private func read(_ playlist: PageContext.Media, session: URLSession) async -> Set<String> {
        var request = URLRequest(url: playlist.url)
        request.allHTTPHeaderFields = playlist.headers
        guard let (data, response) = try? await session.data(for: request) else { return [] }
        return Self.parts(of: String(decoding: data, as: UTF8.self), at: response.url ?? playlist.url)
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        for cookie in cookies {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .domain: cookie.domain, .path: cookie.path, .name: cookie.name, .value: cookie.value,
            ]
            if cookie.secure { properties[.secure] = "TRUE" }
            if let cookie = HTTPCookie(properties: properties) { configuration.httpCookieStorage?.setCookie(cookie) }
        }
        return URLSession(configuration: configuration)
    }
}
