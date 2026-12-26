import Foundation
import Testing
@testable import VidKapCore

@Suite struct QualityPickerTests {
    let h264AndHEVC: Set<VideoCodec> = [.h264, .hevc]

    func youTube() throws -> (formats: [MediaFormat], duration: Double) {
        let url = try #require(Bundle.module.url(forResource: "youtube-4k60", withExtension: "json", subdirectory: "Fixtures"))
        let json = try #require(JSONObject(Data(contentsOf: url)))
        return (json.objects("formats").compactMap(YtDlp.format), try #require(json.double("duration")))
    }

    @Test func offersOneChoicePerQualityBestFirst() throws {
        let video = try youTube()
        let qualities = QualityPicker.qualities(from: video.formats, duration: video.duration, playable: h264AndHEVC)
        #expect(qualities.map(\.label) == ["2160p", "1440p", "1080p", "720p", "480p", "360p", "240p", "144p"])
        #expect(qualities[0].detail == "4K · 60 fps")
    }

    @Test func prefersH264SoFullHDNeedsNoConversion() throws {
        let video = try youTube()
        let qualities = QualityPicker.qualities(from: video.formats, duration: video.duration, playable: h264AndHEVC)
        let fullHD = try #require(qualities.first { $0.lines == 1080 })
        #expect(fullHD.selector == #"b*[format_id="299"]/b*[height=1080],ba[acodec^=mp4a]/ba"#)
        #expect(!fullHD.needsConversion)
        // Picture (299) plus AAC sound (140).
        let expected: Int64 = 282_209_171 + 10_271_496
        #expect(fullHD.estimatedBytes == expected)
    }

    @Test func picksVP9For4KBecauseItConvertsFastest() throws {
        let video = try youTube()
        let qualities = QualityPicker.qualities(from: video.formats, duration: video.duration, playable: h264AndHEVC)
        #expect(qualities[0].selector.contains(#"format_id="315""#))
        #expect(qualities[0].needsConversion)
    }

    @Test func usesAV1DirectlyOnMacsThatPlayIt() throws {
        let video = try youTube()
        let qualities = QualityPicker.qualities(
            from: video.formats, duration: video.duration, playable: h264AndHEVC.union([.av1])
        )
        #expect(qualities[0].selector.contains(#"format_id="401""#))
        #expect(!qualities[0].needsConversion)
        // Still H.264 where it exists: it plays everywhere, not only on this Mac.
        #expect(qualities.first { $0.lines == 1080 }?.selector.contains(#"format_id="299""#) == true)
    }

    /// Wikimedia Commons lists its playlists like this, next to the real file.
    @Test func prefersADescribedStreamOverOneNothingIsKnownAbout() throws {
        let json = try #require(JSONObject(Data(#"""
        {"formats": [
          {"format_id": "6", "height": 1080, "vcodec": "vp9", "acodec": "opus", "tbr": 3788, "filesize_approx": 300460845},
          {"format_id": "5", "height": 1080, "vcodec": null, "acodec": null, "tbr": -1, "filesize_approx": -79319}
        ]}
        """#.utf8)))
        let formats = json.objects("formats").compactMap(YtDlp.format)
        #expect(formats[1].bytes == nil && formats[1].bitrate == nil)
        let qualities = QualityPicker.qualities(from: formats, duration: 634, playable: h264AndHEVC)
        #expect(qualities.map(\.estimatedBytes) == [300_460_845])
        #expect(qualities[0].selector.contains(#"format_id="6""#))
    }

    @Test func doesNotAddSoundToStreamsThatHaveIt() {
        let formats = [
            MediaFormat(id: "audio", videoCodec: "none", audioCodec: "mp4a.40.2"),
            MediaFormat(id: "muxed", width: 1280, height: 720, videoCodec: "avc1.64001f", audioCodec: "mp4a.40.2"),
        ]
        let qualities = QualityPicker.qualities(from: formats, duration: 10, playable: h264AndHEVC)
        #expect(qualities.map(\.selector) == [#"b*[format_id="muxed"]/b*[height=720]"#])
    }

    @Test func prefersNormalColoursOverHDR() {
        let formats = [
            MediaFormat(id: "sdr", width: 3840, height: 2160, videoCodec: "vp9", audioCodec: "opus"),
            MediaFormat(id: "hdr", width: 3840, height: 2160, videoCodec: "vp09.02.51.10", audioCodec: "opus", isHDR: true),
        ]
        let qualities = QualityPicker.qualities(from: formats, duration: 10, playable: h264AndHEVC)
        #expect(qualities.map(\.isHDR) == [false])
    }

    @Test func leavesOutStreamsOfUnknownSizeWhenOthersHaveOne() {
        // What TikTok reports: "download" is the one with a watermark.
        let formats = [
            MediaFormat(id: "audio", videoCodec: "none", audioCodec: "aac"),
            MediaFormat(id: "download", videoCodec: "h264", audioCodec: "aac"),
            MediaFormat(id: "h264_540p", width: 576, height: 1024, videoCodec: "h264", audioCodec: "aac"),
        ]
        let qualities = QualityPicker.qualities(from: formats, duration: 10, playable: h264AndHEVC)
        #expect(qualities.map(\.label) == ["576p"])
    }

    @Test func offersStreamsThatCannotBeToldApartOnce() {
        let formats = ["0", "1", "2"].map { MediaFormat(id: $0) }
        let qualities = QualityPicker.qualities(from: formats, duration: 10, playable: h264AndHEVC)
        #expect(qualities.map(\.label) == ["Orijinal"])
        #expect(qualities.first?.selector == #"b*[format_id="2"]"#)
    }

    @Test func keepsAStreamOfUnknownSizeThatAloneHasSound() {
        let formats = [
            MediaFormat(id: "hd", videoCodec: "h264", audioCodec: "aac"),
            MediaFormat(id: "silent", width: 1280, height: 720, videoCodec: "h264", audioCodec: "none"),
        ]
        let qualities = QualityPicker.qualities(from: formats, duration: 10, playable: h264AndHEVC)
        #expect(qualities.map(\.label) == ["720p", "Orijinal"])
    }

    @Test func listsStreamsOfUnknownSizeByBitrate() {
        let formats = [
            MediaFormat(id: "low", bitrate: 800), MediaFormat(id: "high", bitrate: 2700),
        ]
        let qualities = QualityPicker.qualities(from: formats, duration: 10, playable: h264AndHEVC)
        #expect(qualities.map(\.label) == ["2,7 Mbps", "0,8 Mbps"])
        #expect(qualities.allSatisfy { !$0.needsConversion })
    }

    @Test(arguments: [
        (1920, 1080, 1080), (1920, 800, 1080), (1080, 1920, 1080), (1080, 1080, 1080), (3840, 1608, 2160),
        (1440, 1080, 1080), (854, 480, 480), (640, 352, 360), (426, 240, 240), (576, 1024, 576), (720, 1280, 720),
    ])
    func namesTheQualityByItsWidescreenEquivalent(width: Int, height: Int, expected: Int) {
        #expect(QualityPicker.lines(width: width, height: height) == expected)
    }

    @Test func heightAloneIsEnoughForAName() {
        #expect(QualityPicker.lines(width: nil, height: 720) == 720)
        #expect(QualityPicker.lines(width: 1280, height: nil) == nil)
    }
}
