import Foundation

/// One stream a site offers, as yt-dlp describes it.
struct MediaFormat: Sendable, Equatable {
    var id: String
    var width: Int?
    var height: Int?
    var fps: Double?
    /// nil when unknown, "none" when the stream has no picture.
    var videoCodec: String?
    var audioCodec: String?
    var bytes: Int64?
    var bitrate: Double?
    var isHDR = false

    var hasVideo: Bool { videoCodec != "none" }
    var hasAudio: Bool { audioCodec != "none" }
}

/// Turns the dozens of streams a site offers into one choice per quality.
enum QualityPicker {
    /// - Parameters:
    ///   - formats: worst first, the order yt-dlp reports them in.
    ///   - playable: codecs this Mac can play without converting.
    static func qualities(
        from formats: [MediaFormat], duration: Double?, playable: Set<VideoCodec>
    ) -> [Quality] {
        let sound = bestSound(in: formats)
        var best: [String: (rank: [Int], quality: Quality)] = [:]

        for (position, format) in worthOffering(formats).enumerated() {
            let codec = VideoCodec(format.videoCodec)
            let lines = lines(width: format.width, height: format.height)
            // With neither lines nor a bitrate there is nothing to tell streams apart by, so they share one row.
            let id = lines.map(String.init) ?? (format.bitrate == nil ? "original" : "stream-\(format.id)")
            // Neither codec nor size known: often a playlist listed as if it were the video itself.
            let isObscure = codec == .unknown && size(of: format, duration: duration) == nil
            // Lower wins: a stream that is described at all, then a codec that plays as is, then normal over HDR colours, then yt-dlp's own order.
            let rank = [isObscure ? 1 : 0, cost(of: codec, playable: playable), format.isHDR ? 1 : 0, -position]
            if let current = best[id], !rank.lexicographicallyPrecedes(current.rank) { continue }

            let separateSound = format.hasAudio ? nil : sound
            let videoBytes = size(of: format, duration: duration)
            let soundBytes = separateSound.flatMap { size(of: $0, duration: duration) }
            best[id] = (rank, Quality(
                id: id,
                lines: lines,
                fps: format.fps.map { Int($0.rounded()) },
                isHDR: format.isHDR,
                bitrate: format.bitrate.map { Int($0) },
                estimatedBytes: videoBytes.map { $0 + (soundBytes ?? 0) },
                needsConversion: !(codec == .unknown || playable.contains(codec)),
                selector: selector(for: format, withSound: separateSound != nil),
                partBytes: separateSound == nil ? [videoBytes] : [videoBytes, soundBytes]
            ))
        }
        return best.values.map(\.quality).sorted {
            ($0.lines ?? 0, $0.bitrate ?? 0) > ($1.lines ?? 0, $1.bitrate ?? 0)
        }
    }

    /// Streams of unknown size are left out when others have one: they are the same picture once more,
    /// often with a watermark. Unless they are the only ones with sound.
    private static func worthOffering(_ formats: [MediaFormat]) -> [MediaFormat] {
        let hasSound = formats.contains { $0.hasAudio && (!$0.hasVideo || $0.height != nil) }
        let isSized = formats.contains { $0.hasVideo && $0.height != nil }
        return formats.filter { format in
            format.hasVideo && (format.height != nil || !isSized || (!hasSound && format.hasAudio))
        }
    }

    /// Lines of the 16:9 picture with the same detail, snapped to the usual names.
    static func lines(width: Int?, height: Int?) -> Int? {
        guard let height, height > 0 else { return nil }
        var lines = height
        if let width, width > 0 {
            let widescreen = (Double(max(width, height)) * 9 / 16).rounded()
            lines = max(min(width, height), Int(widescreen))
        }
        let usual = [144, 240, 360, 480, 540, 720, 1080, 1440, 2160, 4320]
        return usual.first { abs($0 - lines) * 25 <= $0 } ?? lines
    }

    private static func cost(of codec: VideoCodec, playable: Set<VideoCodec>) -> Int {
        switch codec {
        case .h264, .unknown: 0
        case _ where playable.contains(codec): 1
        case .vp9: 2  // Every Apple chip decodes it in hardware, so converting is quick.
        case .hevc, .av1: 3
        case .other: 4
        }
    }

    /// AAC if there is any, since it goes into an MP4 untouched.
    private static func bestSound(in formats: [MediaFormat]) -> MediaFormat? {
        let soundOnly = formats.filter { !$0.hasVideo && $0.hasAudio }
        return soundOnly.last { $0.audioCodec?.hasPrefix("mp4a") == true } ?? soundOnly.last
    }

    private static func size(of format: MediaFormat, duration: Double?) -> Int64? {
        if let bytes = format.bytes, bytes > 0 { return bytes }
        guard let bitrate = format.bitrate, let duration else { return nil }
        return Int64(bitrate * 1000 / 8 * duration)
    }

    /// The exact stream, or another of the same height if the site renamed it since.
    /// Sound is chosen by yt-dlp at download time because it knows which language is the original.
    private static func selector(for format: MediaFormat, withSound: Bool) -> String {
        var video = #"b*[format_id="\#(format.id)"]"#
        if let height = format.height { video += "/b*[height=\(height)]" }
        return withSound ? "\(video),ba[acodec^=mp4a]/ba" : video
    }
}
