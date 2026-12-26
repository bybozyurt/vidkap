import AVFoundation
import Foundation

/// Inspects media and writes the final MP4.
struct FFmpeg: Sendable {
    struct File: Sendable {
        struct Picture: Sendable {
            var codec: VideoCodec
            var width: Int
            var height: Int
            var fps: Double?
            var isTenBit: Bool
        }

        var duration: Double?
        var bytes: Int64?
        /// Bits per second.
        var bitrate: Double?
        var picture: Picture?
        /// ffmpeg's name for it, such as "aac". nil when there is no sound.
        var sound: String?
    }

    enum Step: Sendable, Equatable {
        /// Moving the streams into an MP4 without touching them. Seconds.
        case joining
        /// Re-encoding the picture. Minutes for a long 4K video.
        case converting(fraction: Double, secondsLeft: Double?)
    }

    let tools: Toolchain

    /// `location` is a file path or an address; `headers` apply to addresses.
    func inspect(_ location: String, headers: [String: String] = [:]) async throws -> File {
        var arguments = ["-v", "error", "-of", "json", "-show_format", "-show_streams"]
        let lines = headers.filter { !($0.key + $0.value).contains(where: \.isNewline) }
            .map { "\($0.key): \($0.value)\r\n" }
        if !lines.isEmpty { arguments += ["-headers", lines.joined()] }
        let result = try await Subprocess.run(tools.ffprobe, arguments + ["-i", location], environment: tools.environment)
        guard result.status == 0, let json = JSONObject(result.output) else {
            throw VideoError(toolOutput: result.errorOutput)
        }
        return Self.file(from: json)
    }

    static func file(from json: JSONObject) -> File {
        let streams = json.objects("streams")
        let format = json.object("format")
        let video = streams.first {
            $0.string("codec_type") == "video" && $0.object("disposition")?.int("attached_pic") != 1
        }
        return File(
            duration: format?.double("duration"),
            bytes: format?.double("size").map { Int64($0) },
            bitrate: format?.double("bit_rate"),
            picture: video.map {
                File.Picture(
                    codec: VideoCodec($0.string("codec_name")),
                    width: $0.int("width") ?? 0,
                    height: $0.int("height") ?? 0,
                    fps: frameRate($0.string("avg_frame_rate")),
                    isTenBit: $0.string("pix_fmt")?.contains("10") ?? false
                )
            },
            sound: streams.first { $0.string("codec_type") == "audio" }?.string("codec_name")
        )
    }

    /// Joins the downloaded streams into one MP4.
    ///
    /// The picture is copied untouched whenever possible. With `mustPlayInQuickTime` it is converted
    /// if macOS cannot play it. A codec an MP4 cannot hold is always converted.
    func makeMP4(
        from inputs: [URL], to output: URL, mustPlayInQuickTime: Bool,
        onStep: @escaping @Sendable (Step) -> Void
    ) async throws {
        var files: [File] = []
        for input in inputs { files.append(try await inspect(input.path)) }
        guard let videoIndex = files.firstIndex(where: { $0.picture != nil }), let picture = files[videoIndex].picture else {
            throw VideoError.noVideo
        }
        // A separate sound file beats whatever sound came with the picture.
        let soundIndex = files.indices.last { files[$0].sound != nil }

        let canCopy = picture.codec == .h264 || picture.codec == .hevc || picture.codec == .av1 || picture.codec == .vp9
        let playsAsIs = Toolchain.playableCodecs.contains(picture.codec)
        var source = ["-map", "\(videoIndex):V:0"]
        if let soundIndex { source += ["-map", "\(soundIndex):a:0"] + soundArguments(for: files[soundIndex].sound) }

        if canCopy, playsAsIs || !mustPlayInQuickTime {
            onStep(.joining)
            // QuickTime insists on this name for HEVC.
            let tag = picture.codec == .hevc ? ["-tag:v", "hvc1"] : []
            try await encode(inputs, source + ["-c:v", "copy"] + tag, to: output)
            // Unusual variants of a playable codec exist, so ask the system instead of assuming.
            if !mustPlayInQuickTime { return }
            if await Self.isPlayable(output) { return }
        }

        onStep(.converting(fraction: 0, secondsLeft: nil))
        // Streams that arrived in pieces do not say how long they are.
        var duration = files[videoIndex].duration ?? 0
        if duration <= 0 { duration = try await measureDuration(of: inputs[videoIndex]) }
        guard duration > 0 else { throw VideoError.other("Videonun süresi okunamadı.") }
        let length = duration
        let bitrate = files[videoIndex].bitrate ?? Double(files[videoIndex].bytes ?? 0) * 8 / length

        let video = Self.conversionArguments(for: picture, bitrate: bitrate)
        try await encode(inputs, source + video, to: output, hardwareDecoding: true) { seconds, speed in
            let left = speed.map { max(0, length - seconds) / $0 }
            onStep(.converting(fraction: min(seconds / length, 1), secondsLeft: left))
        }
    }

    /// Reads the file through without decoding it, which takes about as long as copying it.
    private func measureDuration(of file: URL) async throws -> Double {
        let last = LastValue()
        let reader = ProgressReader { seconds, _ in last.value = seconds }
        _ = try await Subprocess.run(
            tools.ffmpeg,
            ["-nostdin", "-loglevel", "error", "-nostats", "-progress", "pipe:1",
             "-i", file.path, "-map", "0:V:0", "-c", "copy", "-f", "null", "-"],
            environment: tools.environment
        ) { reader.read($0) }
        return last.value
    }

    /// Whether QuickTime, Finder previews and other Apple apps can show this file.
    static func isPlayable(_ file: URL) async -> Bool {
        let asset = AVURLAsset(url: file)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return false }
        return (try? await track.load(.isPlayable)) ?? false
    }

    // MARK: - Arguments

    /// H.264 up to Full HD because every device plays it. HEVC above, where H.264 files get huge.
    static func conversionArguments(for picture: File.Picture, bitrate: Double) -> [String] {
        let pixels = Double(picture.width * picture.height)
        let useHEVC = pixels > 1920 * 1088 || picture.isTenBit
        // The original codec is more efficient, so the copy needs more bits to look the same.
        let headroom = switch picture.codec {
        case .av1: useHEVC ? 1.6 : 2.2
        case .vp9: useHEVC ? 1.3 : 1.8
        default: 1.4
        }
        // At least 0.05 bits per pixel, so an already starved original does not get worse.
        let floor = pixels * (picture.fps ?? 30) * 0.05
        let target = Int(max(bitrate * headroom, floor))
        let codec = useHEVC
            ? ["-c:v", "hevc_videotoolbox", "-tag:v", "hvc1"] : ["-c:v", "h264_videotoolbox", "-profile:v", "high"]
        let pixelFormat = picture.isTenBit ? ["-profile:v", "main10", "-pix_fmt", "p010le"] : ["-pix_fmt", "nv12"]
        return codec + pixelFormat + ["-b:v", String(target), "-allow_sw", "1"]
    }

    private func soundArguments(for codec: String?) -> [String] {
        ["aac", "ac3", "eac3", "alac", "mp3"].contains(codec) ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]
    }

    private func encode(
        _ inputs: [URL], _ arguments: [String], to output: URL, hardwareDecoding: Bool = false,
        onProgress: @escaping @Sendable (_ seconds: Double, _ speed: Double?) -> Void = { _, _ in }
    ) async throws {
        var all = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-nostats", "-progress", "pipe:1"]
        for input in inputs {
            if hardwareDecoding { all += ["-hwaccel", "videotoolbox"] }
            all += ["-i", input.path]
        }
        all += arguments + ["-movflags", "+faststart", "-f", "mp4", output.path]

        let reader = ProgressReader(onProgress)
        let result = try await Subprocess.run(tools.ffmpeg, all, environment: tools.environment) { reader.read($0) }
        guard result.status == 0 else { throw VideoError(toolOutput: result.errorOutput) }
    }

    /// "30000/1001" → 29.97
    private static func frameRate(_ text: String?) -> Double? {
        guard let parts = text?.split(separator: "/").compactMap({ Double($0) }), parts.count == 2, parts[1] > 0,
              parts[0] > 0 else { return nil }
        return parts[0] / parts[1]
    }
}

/// Written on ffmpeg's reading thread, read after it has finished.
private final class LastValue: @unchecked Sendable {
    var value = 0.0
}

/// ffmpeg reports `key=value` lines in blocks that end with `progress=`. Used from one reading thread.
private final class ProgressReader: @unchecked Sendable {
    private let onProgress: @Sendable (Double, Double?) -> Void
    private var seconds: Double?
    private var speed: Double?

    init(_ onProgress: @escaping @Sendable (Double, Double?) -> Void) {
        self.onProgress = onProgress
    }

    func read(_ line: String) {
        let parts = line.split(separator: "=", maxSplits: 1)
        guard parts.count == 2 else { return }
        let value = parts[1].trimmingCharacters(in: .whitespaces)
        switch parts[0] {
        case "out_time_us": seconds = Double(value).map { $0 / 1_000_000 }
        case "speed": speed = Double(value.replacingOccurrences(of: "x", with: "")).flatMap { $0 > 0 ? $0 : nil }
        case "progress": if let seconds { onProgress(seconds, speed) }
        default: break
        }
    }
}
