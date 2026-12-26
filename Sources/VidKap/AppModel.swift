import AppKit
import Observation
import VidKapBridge
import VidKapCore

/// Ties the parts together and reacts to what happens to downloads.
@MainActor @Observable
final class AppModel {
    let preferences: Preferences
    let store: DownloadStore
    let link = LinkSearch()
    /// Something the user has to fix before anything can work.
    private(set) var problem: VideoError?

    @ObservationIgnored let paths = AppPaths.standard()
    @ObservationIgnored var openMainWindow: () -> Void = {}
    @ObservationIgnored private let bridge: BridgeService
    @ObservationIgnored private let notifier = Notifier()
    /// Keeps the Mac awake while something is running.
    @ObservationIgnored private var activity: NSObjectProtocol?

    init() {
        try? paths.createFolders()
        preferences = Preferences(in: paths)
        store = DownloadStore(paths: paths, preferences: preferences)
        bridge = BridgeService(paths: paths, preferences: preferences, store: store)
    }

    func start() {
        store.onChange = { [weak self] in self?.downloadChanged($0) }
        store.onRemove = { [weak self] in
            self?.bridge.announceRemoval(of: $0)
            self?.showActivity()
        }
        bridge.onReveal = { [weak self] in self?.reveal($0) }
        notifier.onOpen = { [weak self] id in self?.reveal(self?.store.items.first { $0.id == id }) }
        notifier.start()
        checkTools()
        do {
            try connectBrowsers()
            try bridge.start()
        } catch {
            problem = .other("Tarayıcı bağlantısı kurulamadı: \(error.localizedDescription)")
        }
    }

    func stop() {
        store.suspendAll()
        Subprocess.stopAll()
        bridge.stop()
    }

    func checkTools() {
        do throws(VideoError) {
            _ = try Toolchain.locate()
            problem = nil
        } catch {
            problem = error
        }
    }

    func download(_ video: VideoSource, quality: Quality) {
        store.add(video, quality: quality)
        link.clear()
    }

    /// Shows a finished video in the Finder, or the app when there is no file to show.
    func reveal(_ item: DownloadItem?) {
        if let file = item?.file, FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            openMainWindow()
            NSApp.activate()
        }
    }

    // MARK: - Private

    private func connectBrowsers() throws {
        let contents = Bundle.main.bundleURL.appending(path: "Contents")
        let helper = contents.appending(path: "MacOS/vidkap-host")
        let bundledExtension = contents.appending(path: "Resources/Extension")
        // Missing only when run straight from the build folder.
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return }
        let browsers = AppPaths.isOverridden ? paths.base.appending(path: "Browsers") : .applicationSupportDirectory
        try BrowserIntegration.registerHelper(helper, applicationSupport: browsers)
        try BrowserIntegration.installExtension(from: bundledExtension, to: paths.chromeExtension)
    }

    private func downloadChanged(_ item: DownloadItem) {
        bridge.announce(item)
        switch item.state {
        case .preparing: notifier.askForPermission()
        case .completed, .failed: notifier.announce(item)
        default: break
        }
        showActivity()
    }

    private func showActivity() {
        let active = store.active
        let known = active.compactMap(\.fraction)
        NSApp.dockTile.badgeLabel = known.isEmpty ? nil : "%\(Int(known.reduce(0, +) / Double(known.count) * 100))"
        if active.isEmpty, let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        } else if !active.isEmpty, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Video indiriliyor")
        }
    }
}

/// The address field at the top of the window.
@MainActor @Observable
final class LinkSearch {
    enum Phase {
        case idle
        case searching
        case found([VideoSource])
        case failed(VideoError)
    }

    var text = ""
    private(set) var phase = Phase.idle
    @ObservationIgnored private var task: Task<Void, Never>?

    var isSearching: Bool {
        if case .searching = phase { true } else { false }
    }

    func start() {
        task?.cancel()
        guard let address = Self.address(from: text) else {
            phase = .failed(.other("Bu bir web bağlantısı değil."))
            return
        }
        phase = .searching
        task = Task {
            do {
                let videos = try await VideoFinder(tools: Toolchain.locate()).videos(at: address)
                if !Task.isCancelled { phase = .found(videos) }
            } catch {
                if !Task.isCancelled { phase = .failed(error as? VideoError ?? .other(error.localizedDescription)) }
            }
        }
    }

    func clear() {
        task?.cancel()
        text = ""
        phase = .idle
    }

    /// Accepts "youtube.com/…" as typed, without the scheme.
    static func address(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        guard let url = URL(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"),
              url.scheme == "https" || url.scheme == "http",
              let host = url.host(), host.contains(".") || host == "localhost" else { return nil }
        return url
    }
}
