import Foundation

public struct DownloadJob: Sendable {
    public var request: MediaRequest
    public var quality: Quality
    public var mustPlayInQuickTime: Bool
}

public enum DownloadProgress: Equatable, Sendable {
    case downloading(received: Int64, total: Int64?, bytesPerSecond: Double?)
    case joining
    case converting(fraction: Double, secondsLeft: Double?)
}

/// Turns a job into a finished MP4 inside `folder`. Calling it again with the same folder continues
/// an interrupted download.
public protocol DownloadEngine: Sendable {
    func download(
        _ job: DownloadJob, in folder: URL, onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL
}

public struct ToolDownloadEngine: DownloadEngine {
    public init() {}

    public func download(
        _ job: DownloadJob, in folder: URL, onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        // Looked up every time, so installing a missing tool takes effect without a restart.
        let tools = try Toolchain.locate()
        let streams = folder.appending(path: "streams", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: streams, withIntermediateDirectories: true)

        let tally = TransferTally(expecting: job.quality.partBytes)
        let parts = try await YtDlp(tools: tools).download(
            job.request, selector: job.quality.selector, into: streams
        ) { onProgress(tally.add($0)) }

        // A new name every time: if the app crashed, the ffmpeg it left behind may still be writing the last one.
        for leftover in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where leftover.pathExtension == "mp4" {
            try? FileManager.default.removeItem(at: leftover)
        }
        let output = folder.appending(path: "\(UUID().uuidString).mp4")
        try await FFmpeg(tools: tools).makeMP4(
            from: parts, to: output, mustPlayInQuickTime: job.mustPlayInQuickTime
        ) { step in
            switch step {
            case .joining: onProgress(.joining)
            case .converting(let fraction, let left): onProgress(.converting(fraction: fraction, secondsLeft: left))
            }
        }
        return output
    }
}

/// Adds up picture and sound, which arrive one after the other, into one progress.
/// Used from yt-dlp's single reading thread.
final class TransferTally: @unchecked Sendable {
    private let expected: [Int64?]
    private var parts: [YtDlp.Transfer] = []

    init(expecting expected: [Int64?]) {
        self.expected = expected
    }

    func add(_ transfer: YtDlp.Transfer) -> DownloadProgress {
        if let index = parts.firstIndex(where: { $0.formatID == transfer.formatID }) {
            parts[index] = transfer
        } else {
            parts.append(transfer)
        }
        return .downloading(
            received: parts.reduce(0) { $0 + $1.received },
            total: total,
            bytesPerSecond: transfer.isFinished ? nil : transfer.bytesPerSecond
        )
    }

    private var total: Int64? {
        guard let first = size(ofPart: 0) else { return nil }
        // Sound of unknown size: a small share is closer to the truth than nothing.
        return (1..<max(parts.count, expected.count, 1)).reduce(first) { $0 + (size(ofPart: $1) ?? first / 20) }
    }

    private func size(ofPart index: Int) -> Int64? {
        let listed = index < expected.count ? expected[index] : nil
        guard index < parts.count else { return listed }
        let part = parts[index]
        // Until enough pieces are complete, the size the site listed is the better guess.
        if let listed, let completed = part.completedPieces, completed < 0.25 { return max(listed, part.received) }
        return part.total ?? listed
    }
}
