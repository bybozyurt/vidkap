import Foundation
import Observation
import VidKapBridge

/// The download list: what is waiting, running and done.
@MainActor @Observable
public final class DownloadStore {
    /// Newest first.
    public private(set) var items: [DownloadItem] = []
    /// Called after anything about an item changed.
    @ObservationIgnored public var onChange: ((DownloadItem) -> Void)?
    /// Called after an item was taken off the list.
    @ObservationIgnored public var onRemove: ((DownloadItem) -> Void)?

    @ObservationIgnored private let paths: AppPaths
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let engine: any DownloadEngine
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    public init(paths: AppPaths, preferences: Preferences, engine: any DownloadEngine = ToolDownloadEngine()) {
        self.paths = paths
        self.preferences = preferences
        self.engine = engine
        load()
    }

    public var active: [DownloadItem] {
        items.filter(\.state.isRunning)
    }

    // MARK: - Actions

    /// Queues a download. Asking again for one that is still under way returns the existing one.
    @discardableResult
    public func add(_ source: VideoSource, quality: Quality) -> DownloadItem {
        if let existing = items.first(where: {
            $0.request.url == source.request.url && $0.request.playlistIndex == source.request.playlistIndex
                && $0.quality.id == quality.id && ($0.state.isRunning || $0.state == .queued)
        }) {
            return existing
        }
        let item = DownloadItem(source: source, quality: quality)
        items.insert(item, at: 0)
        startNext()
        changed(item)
        return item
    }

    public func pause(_ item: DownloadItem) {
        guard item.state.isRunning || item.state == .queued else { return }
        tasks[item.id]?.cancel()
        // Conversion starts over, so its progress means nothing later.
        if item.state == .converting || item.state == .joining { item.fraction = nil }
        item.state = .paused
        item.bytesPerSecond = nil
        item.secondsLeft = nil
        changed(item)
        startNext()
    }

    /// Continues a paused download or retries a failed one.
    public func resume(_ item: DownloadItem) {
        guard !item.state.isRunning, item.state != .queued, item.state != .completed else { return }
        item.state = .queued
        changed(item)
        startNext()
    }

    /// Takes an item off the list. A finished video stays where it was saved.
    public func remove(_ item: DownloadItem) {
        let task = tasks.removeValue(forKey: item.id)
        task?.cancel()
        items.removeAll { $0.id == item.id }
        save()
        onRemove?(item)
        startNext()
        let folder = workFolder(for: item)
        Task {
            // Wait for the tools to let go of the files first.
            await task?.value
            try? FileManager.default.removeItem(at: folder)
        }
    }

    public func removeFinished() {
        for item in items where item.state.isFinished { remove(item) }
    }

    /// Leaves everything ready to be continued next time.
    public func suspendAll() {
        for item in items { pause(item) }
    }

    // MARK: - Running

    private func startNext() {
        var free = preferences.simultaneousDownloads - active.count
        for item in items.reversed() where item.state == .queued && free > 0 {
            free -= 1
            start(item)
        }
    }

    private func start(_ item: DownloadItem) {
        item.state = .preparing
        changed(item)
        let previous = tasks[item.id]
        tasks[item.id] = Task {
            // After a quick pause and resume, the earlier run may still be closing its files.
            await previous?.value
            guard !Task.isCancelled else { return }
            await run(item)
        }
    }

    private func run(_ item: DownloadItem) async {
        let job = DownloadJob(
            request: item.request, quality: item.quality, mustPlayInQuickTime: preferences.mustPlayInQuickTime
        )
        let folder = workFolder(for: item)
        let (updates, feed) = AsyncStream.makeStream(of: DownloadProgress.self, bufferingPolicy: .bufferingNewest(1))
        async let result: URL = {
            defer { feed.finish() }
            return try await engine.download(job, in: folder) { feed.yield($0) }
        }()
        for await update in updates { apply(update, to: item) }

        do {
            let file = try await result
            guard !Task.isCancelled else { return }
            try finish(item, with: file)
        } catch {
            // Paused or removed: whoever cancelled has already set the state.
            guard !Task.isCancelled else { return }
            item.state = .failed(error as? VideoError ?? .other(error.localizedDescription))
        }
        item.bytesPerSecond = nil
        item.secondsLeft = nil
        changed(item)
        startNext()
    }

    private func finish(_ item: DownloadItem, with file: URL) throws {
        let folder = preferences.downloadFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = FileNaming.name(title: item.title, quality: item.quality)
        let destination = FileNaming.freeLocation(for: name, in: folder)
        try FileManager.default.moveItem(at: file, to: destination)
        try? FileManager.default.removeItem(at: workFolder(for: item))
        item.file = destination
        let size = try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64
        item.totalBytes = size ?? item.totalBytes
        item.receivedBytes = item.totalBytes ?? item.receivedBytes
        item.fraction = 1
        item.state = .completed
    }

    private func apply(_ progress: DownloadProgress, to item: DownloadItem) {
        let previous = item.state
        switch progress {
        case .downloading(let received, let total, let speed):
            item.state = .downloading
            item.receivedBytes = received
            item.totalBytes = total ?? item.totalBytes
            item.bytesPerSecond = speed ?? item.bytesPerSecond
            if let total, total > 0 {
                // Totals are estimates that get corrected on the way; the bar should not jump back for that.
                let fraction = min(Double(received) / Double(total), 1)
                item.fraction = previous == .downloading ? max(fraction, item.fraction ?? 0) : fraction
                item.secondsLeft = item.bytesPerSecond.flatMap { $0 > 0 ? Double(max(0, total - received)) / $0 : nil }
            }
        case .joining:
            item.state = .joining
            item.fraction = nil
        case .converting(let fraction, let secondsLeft):
            item.state = .converting
            item.fraction = fraction
            item.secondsLeft = secondsLeft
        }
        if item.state != previous { save() }
        onChange?(item)
    }

    // MARK: - Files

    private func workFolder(for item: DownloadItem) -> URL {
        paths.work.appending(path: item.id.uuidString, directoryHint: .isDirectory)
    }

    private func changed(_ item: DownloadItem) {
        save()
        onChange?(item)
    }

    private func save() {
        try? JSONEncoder().encode(items.map(\.record)).write(to: paths.history, options: .atomic)
    }

    private func load() {
        guard let data = try? Data(contentsOf: paths.history),
              let records = try? JSONDecoder().decode([DownloadItem.Record].self, from: data) else { return }
        items = records.map(DownloadItem.init)
    }
}
