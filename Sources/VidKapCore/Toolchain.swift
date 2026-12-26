import CoreMedia
import Foundation
import VideoToolbox

/// The command-line tools that do the heavy lifting, as installed by Homebrew.
public struct Toolchain: Sendable {
    public let ytDlp: URL
    let ffmpeg: URL
    let ffprobe: URL
    let environment: [String: String]

    /// Apps opened from the Finder do not get the shell's PATH, so the usual places are spelled out.
    private static let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]

    public static func locate() throws(VideoError) -> Toolchain {
        var missing: [String] = []
        func find(_ name: String) -> URL {
            let candidates = folders.map { URL(filePath: $0).appending(path: name) }
            if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
                return found
            }
            missing.append(name)
            return URL(filePath: "/dev/null")
        }
        let tools = (find("yt-dlp"), find("ffmpeg"), find("ffprobe"))
        guard missing.isEmpty else { throw .missingTools(missing.map { $0 == "ffprobe" ? "ffmpeg" : $0 }.uniqued()) }

        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (folders + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        environment["LANG"] = "en_US.UTF-8"
        environment["PYTHONIOENCODING"] = "utf-8"
        return Toolchain(ytDlp: tools.0, ffmpeg: tools.1, ffprobe: tools.2, environment: environment)
    }

    public func version() async -> String? {
        let result = try? await Subprocess.run(ytDlp, ["--version"], environment: environment)
        guard let result, result.status == 0 else { return nil }
        return String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Sites change constantly and yt-dlp follows them; an old copy is the usual reason for failures.
    public func update() async throws(VideoError) {
        let brew = ytDlp.deletingLastPathComponent().appending(path: "brew")
        guard FileManager.default.isExecutableFile(atPath: brew.path) else {
            throw .other("yt-dlp Homebrew ile kurulmamış; kurduğun yöntemle güncelle.")
        }
        let result: Subprocess.Result
        do {
            result = try await Subprocess.run(brew, ["upgrade", "yt-dlp"], environment: environment)
        } catch {
            throw .other(error.localizedDescription)
        }
        guard result.status == 0 else {
            throw .other(result.errorOutput.split(whereSeparator: \.isNewline).last.map(String.init) ?? "")
        }
    }

    /// What QuickTime and the rest of the system play directly. AV1 needs an M3 or newer.
    static let playableCodecs: Set<VideoCodec> =
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) ? [.h264, .hevc, .av1] : [.h264, .hevc]
}

extension Sequence where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
