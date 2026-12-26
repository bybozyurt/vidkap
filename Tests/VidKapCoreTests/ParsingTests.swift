import Foundation
import Testing
import VidKapBridge
@testable import VidKapCore

@Suite struct ParsingTests {
    @Test(arguments: [
        ("ERROR: Unsupported URL: https://example.com/", VideoError.noVideo),
        ("ERROR: [youtube] abc: Sign in to confirm you’re not a bot. Use --cookies-from-browser", .loginRequired),
        ("ERROR: [youtube] abc: Private video. Sign in if you've been granted access", .loginRequired),
        ("ERROR: [Instagram] abc: Requested content is not available, rate-limit reached or login required.", .loginRequired),
        ("ERROR: unable to download video data: HTTP Error 403: Forbidden", .forbidden),
        ("ERROR: [generic] Unable to download webpage: HTTP Error 401: Unauthorized", .loginRequired),
        ("ERROR: [youtube] abc: Video unavailable. This video is not available in your country", .unavailable),
        ("ERROR: [Netflix] This video is DRM protected", .drmProtected),
        ("ERROR: [generic] Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided>", .network),
        ("ERROR: unable to write data: [Errno 28] No space left on device", .diskFull),
        ("[out#0/mp4] Error writing trailer: No space left on device", .diskFull),
        ("http://a.example/v.mp4: Server returned 401 Unauthorized (authorization failed)", .loginRequired),
        ("http://a.example/v.mp4: Server returned 403 Forbidden (access denied)", .forbidden),
        ("http://a.example/v.mp4: Server returned 404 Not Found", .unavailable),
        ("http://a.example/v.mp4: Input/output error", .network),
        ("ERROR: [Reddit] 6rrwyj: Account authentication is required. Use --cookies-from-browser or --cookies for the authentication.", .loginRequired),
        ("ERROR: [vimeo] 76979871: The web client only works when logged-in. Use --cookies, --cookies-from-browser, --username and --password", .loginRequired),
        ("ERROR: [twitter] 1575559336759263233: No video could be found in this tweet", .noVideo),
        ("WARNING: something\nERROR: [site] Something odd; please report this issue on https://…", .other("[site] Something odd")),
        ("ERROR: [download] Got error: HTTP Error 404: Not Found. Giving up after 6 retries\nERROR: write to closed file", .incomplete),
        ("ERROR: [download] Got error: ('Connection aborted.', RemoteDisconnected('Remote end closed connection without response')). Giving up after 6 retries\nERROR: fragment 9 not found, unable to continue", .network),
        ("ERROR: [download] Got error: HTTP Error 403: Forbidden. Giving up after 6 retries\nERROR: fragment 2 not found, unable to continue", .forbidden),
        ("", .other("")),
    ])
    func explainsToolErrors(output: String, expected: VideoError) {
        #expect(VideoError(toolOutput: output) == expected)
    }

    @Test func readsTransferLines() {
        let line = #"VIDKAP-TRANSFER 299 {"status": "downloading", "downloaded_bytes": 1024, "total_bytes_estimate": 2048.5, "speed": 512.25}"#
        #expect(YtDlp.transfer(from: line) == .init(
            formatID: "299", received: 1024, total: 2048, completedPieces: nil, bytesPerSecond: 512.25,
            isFinished: false
        ))
    }

    @Test func countsAnAlreadyDownloadedPartAsReceived() {
        let line = #"VIDKAP-TRANSFER 299 {"status": "finished", "total_bytes": 6686784}"#
        #expect(YtDlp.transfer(from: line)?.received == 6_686_784)
    }

    @Test(arguments: ["", "[download] 10%", "VIDKAP-TRANSFER", "VIDKAP-TRANSFER 299 not json"])
    func ignoresOtherLines(line: String) {
        #expect(YtDlp.transfer(from: line) == nil)
    }

    @Test func addsPictureAndSoundIntoOneProgress() {
        let tally = TransferTally(expecting: [900, 100])
        func step(_ id: String, _ received: Int64, _ total: Int64?) -> DownloadProgress {
            tally.add(.init(formatID: id, received: received, total: total, bytesPerSecond: 10, isFinished: false))
        }
        #expect(step("v", 450, 900) == .downloading(received: 450, total: 1000, bytesPerSecond: 10))
        #expect(step("v", 900, 900) == .downloading(received: 900, total: 1000, bytesPerSecond: 10))
        #expect(step("a", 60, 120) == .downloading(received: 960, total: 1020, bytesPerSecond: 10))
    }

    @Test func trustsTheListedSizeUntilEnoughPiecesAreComplete() {
        let tally = TransferTally(expecting: [13_000_000])
        func total(guess: Int64, completed: Double, received: Int64) -> Int64? {
            let transfer = YtDlp.Transfer(
                formatID: "v", received: received, total: guess, completedPieces: completed, isFinished: false
            )
            guard case .downloading(_, let total, _) = tally.add(transfer) else { return nil }
            return total
        }
        // What yt-dlp really reported for a 13 MB video while its first eight pieces were on their way.
        #expect(total(guess: 36_600_000, completed: 0, received: 2_600_000) == 13_000_000)
        #expect(total(guess: 12_800_000, completed: 0.5, received: 6_400_000) == 12_800_000)
    }

    @Test func survivesASingleStreamOfUnknownSize() {
        let tally = TransferTally(expecting: [nil])
        let progress = tally.add(.init(formatID: "v", received: 5, total: nil, bytesPerSecond: nil, isFinished: false))
        #expect(progress == .downloading(received: 5, total: nil, bytesPerSecond: nil))
    }

    @Test func keepsMessagesWholeHoweverTheyArrive() throws {
        let messages = [Data(#"{"id":1}"#.utf8), Data(), Data(repeating: 65, count: 70_000)]
        let stream = messages.map(frameMessage).reduce(Data(), +)
        var decoder = MessageDecoder()
        var received: [Data] = []
        for start in stride(from: 0, to: stream.count, by: 997) {
            received += try decoder.append(stream[start..<min(start + 997, stream.count)])
        }
        #expect(received == messages)
    }

    @Test func refusesAbsurdMessageLengths() {
        var decoder = MessageDecoder()
        #expect(throws: MessageDecoder.Oversized.self) { try decoder.append(Data([255, 255, 255, 255])) }
    }

    @Test func writesCookiesTheWayYtDlpReadsThem() {
        let cookie = BrowserCookie(domain: "example.com", name: "sid", value: "x", secure: true, hostOnly: false, expirationDate: 1_900_000_000.5)
        #expect(cookie.cookieFileLine == ".example.com\tTRUE\t/\tTRUE\t1900000000\tsid\tx")
        #expect(BrowserCookie(domain: "a.com", name: "n", value: "bad\nline").cookieFileLine == nil)
    }

    @Test func neverSavesSessionCookies() throws {
        let request = MediaRequest(
            url: URL(string: "https://example.com/v")!, headers: ["Referer": "https://example.com"],
            cookies: [BrowserCookie(domain: "example.com", name: "sid", value: "topsecret")]
        )
        let saved = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        #expect(!saved.contains("topsecret"))
    }
}

@Suite struct FileNamingTests {
    let fullHD = Quality(
        id: "1080", lines: 1080, fps: 30, isHDR: false, bitrate: nil, estimatedBytes: nil,
        needsConversion: false, selector: "b*", partBytes: [nil]
    )

    @Test(arguments: [
        ("Nasıl yapılır? | Bölüm 3", "Nasıl yapılır? | Bölüm 3 (1080p).mp4"),
        ("AC/DC: Live\nat  River", "AC-DC- Live at River (1080p).mp4"),
        ("../../etc/passwd", "-..-etc-passwd (1080p).mp4"),
        ("...gizli", "gizli (1080p).mp4"),
        ("   ", "Video (1080p).mp4"),
    ])
    func makesSafeNames(title: String, expected: String) {
        #expect(FileNaming.name(title: title, quality: fullHD) == expected)
    }

    @Test func shortensLongNamesWithoutBreakingLetters() {
        let name = FileNaming.name(title: String(repeating: "ğ👩‍👩‍👧", count: 100), quality: fullHD)
        #expect(name.utf8.count < 255)
        #expect(name.hasSuffix(" (1080p).mp4"))
        #expect(!name.contains("\u{FFFD}"))
    }

    @Test func neverReplacesAnExistingFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(FileNaming.freeLocation(for: "a (1080p).mp4", in: folder).lastPathComponent == "a (1080p).mp4")
        for name in ["a (1080p).mp4", "a (1080p) 2.mp4"] {
            try Data().write(to: folder.appending(path: name))
        }
        #expect(FileNaming.freeLocation(for: "a (1080p).mp4", in: folder).lastPathComponent == "a (1080p) 3.mp4")
    }
}

@Suite struct ObservedVideoTests {
    @Test(arguments: [
        ("https://vimeo.com/76979871", "https://player.vimeo.com/video/76979871"),
        ("https://www.vimeo.com/76979871?share=copy", "https://player.vimeo.com/video/76979871"),
        ("https://vimeo.com/76979871/abc123def4", "https://player.vimeo.com/video/76979871?h=abc123def4"),
        ("https://vimeo.com/channels/staffpicks/76979871", "https://player.vimeo.com/video/76979871"),
        ("https://vimeo.com/showcase/123/video/76979871", "https://player.vimeo.com/video/76979871"),
        ("https://vimeo.com/watch", nil),
        ("https://player.vimeo.com/video/76979871", nil),
        ("https://example.com/76979871", nil),
    ])
    func usesTheVimeoPlayerThatNeedsNoLogin(address: String, expected: String?) throws {
        #expect(try #require(URL(string: address)).vimeoPlayer?.absoluteString == expected)
    }

    func candidate(_ address: String, length: Double?, streams: Set<String>) -> VideoFinder.Candidate {
        let source = VideoSource(
            title: address, duration: length, thumbnail: nil, site: "", qualities: [],
            request: MediaRequest(url: URL(string: address)!)
        )
        return .init(source: source, address: address, streams: streams)
    }

    @Test func dropsPartsOfAMasterPlaylist() {
        let found = [
            candidate("https://a/1080.m3u8", length: 600, streams: ["https://a/1080.m3u8"]),
            candidate("https://a/master.m3u8", length: 600, streams: ["https://a/1080.m3u8", "https://a/720.m3u8"]),
        ]
        #expect(VideoFinder.relevant(found, duration: nil).map(\.address) == ["https://a/master.m3u8"])
    }

    @Test func dropsTheOnlyPartOfASingleQualityPlaylist() {
        let found = [
            candidate("https://a/only.m3u8", length: 600, streams: ["https://a/only.m3u8"]),
            candidate("https://a/master.m3u8", length: 600, streams: ["https://a/only.m3u8"]),
        ]
        #expect(VideoFinder.relevant(found, duration: nil).map(\.address) == ["https://a/master.m3u8"])
    }

    @Test func readsWhatAListOfQualitiesPointsTo() {
        let list = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Türkçe",URI="sound/tr.m3u8?token=1"
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080\r
        1080/index.m3u8?token=2\r
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
        https://other.example/360.m3u8
        """
        #expect(PlaylistReader.parts(of: list, at: URL(string: "https://a.example/v/master.m3u8?x=1")!) == [
            "https://a.example/v/sound/tr.m3u8", "https://a.example/v/1080/index.m3u8", "https://other.example/360.m3u8",
        ])
        let single = "#EXTM3U\n#EXTINF:2.0,\npiece-000.ts\n#EXT-X-ENDLIST"
        #expect(PlaylistReader.parts(of: single, at: URL(string: "https://a.example/v/1080.m3u8")!).isEmpty)
    }

    @Test func usesTheLengthOnScreenToSkipAdverts() {
        let found = [
            candidate("https://ads/ad.mp4", length: 15, streams: []),
            candidate("https://a/video.m3u8", length: 601.2, streams: []),
        ]
        #expect(VideoFinder.relevant(found, duration: 600).map(\.address) == ["https://a/video.m3u8"])
        #expect(VideoFinder.relevant(found, duration: nil).count == 2)
        // Nothing matches: better to show everything, longest first, than nothing.
        #expect(VideoFinder.relevant(found, duration: 90).map(\.address) == ["https://a/video.m3u8", "https://ads/ad.mp4"])
    }
}

@Suite struct ConversionTests {
    func arguments(_ codec: VideoCodec, _ width: Int, _ height: Int, bitrate: Double, tenBit: Bool = false) -> [String] {
        FFmpeg.conversionArguments(
            for: .init(codec: codec, width: width, height: height, fps: 60, isTenBit: tenBit), bitrate: bitrate
        )
    }

    @Test func usesHEVCOnlyAboveFullHD() {
        #expect(arguments(.vp9, 3840, 2160, bitrate: 18e6).contains("hevc_videotoolbox"))
        #expect(arguments(.vp9, 1920, 1080, bitrate: 3e6).contains("h264_videotoolbox"))
        #expect(arguments(.vp9, 1920, 1080, bitrate: 3e6, tenBit: true).contains("hevc_videotoolbox"))
    }

    @Test func leavesRoomForTheLessEfficientCodec() throws {
        let list = arguments(.vp9, 3840, 2160, bitrate: 40e6)
        let index = try #require(list.firstIndex(of: "-b:v"))
        #expect(list[index + 1] == "52000000")
    }
}
