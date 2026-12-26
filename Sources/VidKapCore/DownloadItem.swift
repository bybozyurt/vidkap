import Foundation
import Observation

public enum DownloadState: Codable, Equatable, Sendable {
    case queued
    /// Asking the site for the video's current address.
    case preparing
    case downloading
    case joining
    case converting
    case paused
    case completed
    case failed(VideoError)

    public var isRunning: Bool {
        switch self {
        case .preparing, .downloading, .joining, .converting: true
        case .queued, .paused, .completed, .failed: false
        }
    }

    public var isFinished: Bool { self == .completed }

    /// Stable name the browser extension decides on.
    public var code: String {
        switch self {
        case .queued: "queued"
        case .preparing: "preparing"
        case .downloading: "downloading"
        case .joining: "joining"
        case .converting: "converting"
        case .paused: "paused"
        case .completed: "completed"
        case .failed: "failed"
        }
    }
}

@MainActor @Observable
public final class DownloadItem: Identifiable {
    public let id: UUID
    public let title: String
    public let site: String
    public let thumbnail: URL?
    /// Seconds.
    public let duration: Double?
    public let quality: Quality
    public let createdAt: Date
    let request: MediaRequest

    public internal(set) var state: DownloadState
    /// Share of the current step that is done. nil while it cannot be known.
    public internal(set) var fraction: Double?
    public internal(set) var receivedBytes: Int64 = 0
    public internal(set) var totalBytes: Int64?
    public internal(set) var bytesPerSecond: Double?
    public internal(set) var secondsLeft: Double?
    /// Where the finished video was saved.
    public internal(set) var file: URL?

    init(source: VideoSource, quality: Quality) {
        id = UUID()
        title = source.title
        site = source.site
        thumbnail = source.thumbnail
        duration = source.duration
        self.quality = quality
        createdAt = .now
        request = source.request
        state = .queued
        totalBytes = quality.estimatedBytes
    }

    /// One line describing what is going on.
    public var statusText: String {
        switch state {
        case .queued:
            return "Sırada"
        case .preparing:
            return "Hazırlanıyor…"
        case .downloading:
            let size = totalBytes.map { "\(receivedBytes.fileSize) / \($0.fileSize)" } ?? receivedBytes.fileSize
            return joined([fraction?.percent, size, bytesPerSecond.map { "\(Int64($0).fileSize)/sn" }, timeLeft])
        case .joining:
            return "MP4 hazırlanıyor…"
        case .converting:
            return joined(["QuickTime için dönüştürülüyor", fraction?.percent, timeLeft])
        case .paused:
            return joined(["Duraklatıldı", fraction?.percent])
        case .completed:
            return joined([totalBytes?.fileSize, "Tamamlandı"])
        case .failed(let error):
            return error.message
        }
    }

    private var timeLeft: String? {
        guard let secondsLeft, secondsLeft.isFinite, secondsLeft >= 1 else { return nil }
        let seconds = Int(secondsLeft)
        if seconds < 60 { return "\(seconds) sn kaldı" }
        if seconds < 3600 { return "\((seconds + 30) / 60) dk kaldı" }
        return "\(seconds / 3600) sa \(seconds % 3600 / 60) dk kaldı"
    }

    private func joined(_ parts: [String?]) -> String {
        parts.compactMap(\.self).joined(separator: " · ")
    }

    // MARK: - Saving

    struct Record: Codable {
        var id: UUID
        var title: String
        var site: String
        var thumbnail: URL?
        var duration: Double?
        var quality: Quality
        var createdAt: Date
        var request: MediaRequest
        var state: DownloadState
        var fraction: Double?
        var receivedBytes: Int64
        var totalBytes: Int64?
        var file: URL?
    }

    var record: Record {
        Record(
            id: id, title: title, site: site, thumbnail: thumbnail, duration: duration, quality: quality,
            createdAt: createdAt, request: request, state: state, fraction: fraction,
            receivedBytes: receivedBytes, totalBytes: totalBytes, file: file
        )
    }

    init(_ record: Record) {
        id = record.id
        title = record.title
        site = record.site
        thumbnail = record.thumbnail
        duration = record.duration
        quality = record.quality
        createdAt = record.createdAt
        request = record.request
        // Whatever was running when the app closed can be continued.
        state = record.state.isRunning || record.state == .queued ? .paused : record.state
        fraction = record.fraction
        receivedBytes = record.receivedBytes
        totalBytes = record.totalBytes
        file = record.file
    }
}

extension Int64 {
    public var fileSize: String {
        formatted(.byteCount(style: .file).locale(.turkish))
    }
}

extension Double {
    var percent: String {
        "%\(Int((self * 100).rounded(.down)))"
    }
}
