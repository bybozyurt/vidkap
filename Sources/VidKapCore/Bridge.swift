import Foundation
import VidKapBridge

/// One browser talking to the app.
final class BridgeConnection: Sendable, Identifiable {
    let id = UUID()
    /// Complete messages in order. Ends when the browser disconnects.
    let messages: AsyncStream<Data>
    private let writer: Writer

    init(descriptor: Int32) {
        let (messages, feed) = AsyncStream.makeStream(of: Data.self)
        self.messages = messages
        writer = Writer(descriptor: descriptor)
        Thread.detachNewThread {
            var decoder = MessageDecoder()
            while true {
                let data = UnixSocket.read(from: descriptor)
                guard !data.isEmpty, let complete = try? decoder.append(data) else { break }
                complete.forEach { feed.yield($0) }
            }
            feed.finish()
        }
    }

    func send(_ message: some Encodable) {
        guard let payload = try? JSONEncoder().encode(message) else { return }
        writer.write(frameMessage(payload))
    }

    /// Call once `messages` has ended.
    func close() {
        writer.close()
    }

    /// Writes off the main thread, and never to a descriptor that has been closed and reused.
    private final class Writer: @unchecked Sendable {
        private let queue = DispatchQueue(label: "vidkap.bridge.writer")
        private var descriptor: Int32?

        init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        func write(_ data: Data) {
            queue.async { [self] in
                if let descriptor { UnixSocket.write(data, to: descriptor) }
            }
        }

        func close() {
            queue.async { [self] in
                if let descriptor { Darwin.close(descriptor) }
                descriptor = nil
            }
        }
    }
}

/// Answers the browser extension: which videos are on this page, download this one, how is it going.
///
/// The extension only ever refers to videos and qualities the app itself listed, by identifier,
/// so nothing a web page says can end up in a command line or a file path.
@MainActor
public final class BridgeService {
    /// Asked to show a download, or just the app when there is none.
    public var onReveal: ((DownloadItem?) -> Void)?

    private let paths: AppPaths
    private let preferences: Preferences
    private let store: DownloadStore
    private var listener: DispatchSourceRead?
    private var connections: [UUID: BridgeConnection] = [:]
    private var watchers: [UUID: Set<UUID>] = [:]
    private var offered: [VideoSource] = []

    public init(paths: AppPaths, preferences: Preferences, store: DownloadStore) {
        self.paths = paths
        self.preferences = preferences
        self.store = store
    }

    public func start() throws {
        let descriptor = try UnixSocket.listen(at: paths.socket.path)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global())
        // @Sendable: these run on a background queue, not on the main actor this class belongs to.
        source.setEventHandler { @Sendable [weak self] in
            guard let accepted = UnixSocket.accept(from: descriptor) else { return }
            let connection = BridgeConnection(descriptor: accepted)
            Task { await self?.serve(connection) }
        }
        source.setCancelHandler { @Sendable in close(descriptor) }
        source.resume()
        listener = source
    }

    public func stop() {
        listener?.cancel()
        unlink(paths.socket.path)
    }

    /// Passes a change on to the browsers that started this download.
    public func announce(_ item: DownloadItem) {
        send(DownloadReply(item))
    }

    /// Tells them it is no longer on the list.
    public func announceRemoval(of item: DownloadItem) {
        var reply = DownloadReply(item)
        reply.state = "removed"
        send(reply)
    }

    private func send(_ download: DownloadReply) {
        for (connection, downloads) in watchers where downloads.contains(download.id) {
            connections[connection]?.send(Event(download: download))
        }
    }

    private func serve(_ connection: BridgeConnection) async {
        connections[connection.id] = connection
        // Finding videos takes seconds; other messages are answered meanwhile, and closing the
        // panel in the browser abandons the search.
        await withTaskGroup(of: Void.self) { group in
            for await message in connection.messages {
                group.addTask { await self.answer(message, on: connection) }
            }
            group.cancelAll()
        }
        connections[connection.id] = nil
        watchers[connection.id] = nil
        connection.close()
    }

    private func answer(_ message: Data, on connection: BridgeConnection) async {
        guard let request = try? JSONDecoder().decode(Request.self, from: message) else { return }
        // The helper only starts for our extension, so whoever is talking proves it is there.
        if !preferences.isExtensionInstalled { preferences.isExtensionInstalled = true }
        var reply = Reply(id: request.id)
        do {
            switch request.type {
            case "hello":
                reply.version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            case "find":
                guard let page = request.page else { throw VideoError.noVideo }
                let videos = try await VideoFinder(tools: Toolchain.locate()).videos(on: page)
                offered = (videos + offered).prefix(60).map(\.self)
                reply.videos = videos.map(VideoReply.init)
            case "download":
                guard let video = offered.first(where: { $0.id == request.video }),
                      let quality = video.qualities.first(where: { $0.id == request.quality }) else {
                    throw VideoError.other("Liste eskimiş, videoyu yeniden ara.")
                }
                let item = store.add(video, quality: quality)
                watchers[connection.id, default: []].insert(item.id)
                reply.download = DownloadReply(item)
            case "reveal":
                onReveal?(store.items.first { $0.id == request.download })
            default:
                throw VideoError.other("Uygulama bu isteği tanımıyor; VidKap’ı güncelle.")
            }
        } catch is CancellationError {
            return
        } catch {
            reply.error = ErrorReply(error as? VideoError ?? .other(error.localizedDescription))
        }
        connection.send(reply)
    }

    // MARK: - Messages

    private struct Request: Decodable {
        var id: Int
        var type: String
        var page: PageContext?
        var video: UUID?
        var quality: String?
        var download: UUID?
    }

    private struct Reply: Encodable {
        var id: Int
        var version: String?
        var videos: [VideoReply]?
        var download: DownloadReply?
        var error: ErrorReply?
    }

    private struct Event: Encodable {
        var event = "download"
        var download: DownloadReply
    }

    private struct VideoReply: Encodable {
        struct Choice: Encodable {
            var id: String
            var label: String
            var detail: String
            var size: String?
            var needsConversion: Bool
        }

        var id: UUID
        var title: String
        var duration: Double?
        var qualities: [Choice]

        init(_ video: VideoSource) {
            id = video.id
            title = video.title
            duration = video.duration
            qualities = video.qualities.map {
                Choice(
                    id: $0.id, label: $0.label, detail: $0.detail,
                    size: $0.estimatedBytes.map { "~\($0.fileSize)" }, needsConversion: $0.needsConversion
                )
            }
        }
    }

    @MainActor
    private struct DownloadReply: Encodable {
        let id: UUID
        var state: String
        let fraction: Double?
        let text: String
        let hint: String?

        init(_ item: DownloadItem) {
            id = item.id
            state = item.state.code
            fraction = item.fraction
            text = item.statusText
            hint = if case .failed(let error) = item.state { error.suggestion } else { nil }
        }
    }

    private struct ErrorReply: Encodable {
        var code: String
        var message: String
        var hint: String?

        init(_ error: VideoError) {
            code = error.code
            message = error.message
            hint = error.suggestion
        }
    }
}
