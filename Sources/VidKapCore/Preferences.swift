import Foundation
import Observation
import VidKapBridge

@MainActor @Observable
public final class Preferences {
    public var downloadFolder: URL { didSet { save() } }
    public var simultaneousDownloads: Int { didSet { save() } }
    /// Convert what macOS cannot play. Off means faster 4K, but QuickTime will not open it.
    public var mustPlayInQuickTime: Bool { didSet { save() } }
    /// Set once the extension has said hello, which ends the setup instructions.
    public var isExtensionInstalled: Bool { didSet { save() } }

    @ObservationIgnored private let location: URL

    private struct Stored: Codable {
        var downloadFolder: String?
        var simultaneousDownloads: Int?
        var mustPlayInQuickTime: Bool?
        var isExtensionInstalled: Bool?
    }

    public init(in paths: AppPaths) {
        location = paths.preferences
        let stored = (try? JSONDecoder().decode(Stored.self, from: Data(contentsOf: location))) ?? Stored()
        downloadFolder = stored.downloadFolder.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? paths.downloads
        simultaneousDownloads = stored.simultaneousDownloads ?? 3
        mustPlayInQuickTime = stored.mustPlayInQuickTime ?? true
        isExtensionInstalled = stored.isExtensionInstalled ?? false
    }

    private func save() {
        let stored = Stored(
            downloadFolder: downloadFolder.path, simultaneousDownloads: simultaneousDownloads,
            mustPlayInQuickTime: mustPlayInQuickTime, isExtensionInstalled: isExtensionInstalled
        )
        try? JSONEncoder().encode(stored).write(to: location, options: .atomic)
    }
}
