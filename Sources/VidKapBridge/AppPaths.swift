import Foundation

/// Where the app keeps its own files.
public struct AppPaths: Sendable {
    public let base: URL
    /// Where videos go until the user picks another folder.
    public let downloads: URL

    /// Everything inside one folder, videos included.
    public init(base: URL) {
        self.init(base: base, downloads: base.appending(path: "Videolar", directoryHint: .isDirectory))
    }

    private init(base: URL, downloads: URL) {
        self.base = base
        self.downloads = downloads
    }

    /// `VIDKAP_HOME` points tests at a throwaway folder so they never touch the real one.
    public static func standard(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppPaths {
        if let override = environment["VIDKAP_HOME"], !override.isEmpty {
            return AppPaths(base: URL(filePath: override, directoryHint: .isDirectory))
        }
        return AppPaths(
            base: .applicationSupportDirectory.appending(path: "VidKap", directoryHint: .isDirectory),
            downloads: .downloadsDirectory
        )
    }

    public static var isOverridden: Bool {
        ProcessInfo.processInfo.environment["VIDKAP_HOME"]?.isEmpty == false
    }

    /// Unfinished downloads, one folder each.
    public var work: URL { base.appending(path: "Work", directoryHint: .isDirectory) }
    public var history: URL { base.appending(path: "downloads.json") }
    public var preferences: URL { base.appending(path: "preferences.json") }
    public var socket: URL { base.appending(path: "bridge.sock") }
    /// The copy of the extension that Chrome loads. It outlives app updates and moves.
    public var chromeExtension: URL { base.appending(path: "Chrome Eklentisi", directoryHint: .isDirectory) }

    public func createFolders() throws {
        for folder in [base, work] {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        }
    }
}
