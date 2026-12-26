import Foundation

/// Connects Chromium browsers to the app.
public enum BrowserIntegration {
    static let helperName = "local.vidkap.host"
    /// Fixed by the `key` in the extension's manifest, whatever folder it is loaded from.
    static let extensionID = "eonofpcpdkpbdbbmajdalglbdjfagkmh"

    private static let browserFolders = [
        "Google/Chrome", "Google/Chrome Beta", "Google/Chrome Canary", "Chromium",
        "BraveSoftware/Brave-Browser", "Microsoft Edge", "Vivaldi", "Arc/User Data",
    ]

    /// Tells every installed browser which helper to start, and that only our extension may ask for it.
    /// Repeated at each launch because the app may have been moved.
    public static func registerHelper(_ executable: URL, applicationSupport: URL) throws {
        let manifest: [String: Any] = [
            "name": helperName,
            "description": "VidKap",
            "path": executable.path,
            "type": "stdio",
            "allowed_origins": ["chrome-extension://\(extensionID)/"],
        ]
        let data = try JSONSerialization.data(
            withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        for browser in browserFolders {
            let profile = applicationSupport.appending(path: browser, directoryHint: .isDirectory)
            guard FileManager.default.fileExists(atPath: profile.path) else { continue }
            let folder = profile.appending(path: "NativeMessagingHosts", directoryHint: .isDirectory)
            let file = folder.appending(path: "\(helperName).json")
            if (try? Data(contentsOf: file)) == data { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        }
    }

    /// Puts the extension where Chrome can keep loading it from, replacing an older version.
    public static func installExtension(from bundled: URL, to destination: URL) throws {
        let files = FileManager.default
        if files.contentsEqual(atPath: bundled.path, andPath: destination.path) { return }
        try? files.removeItem(at: destination)
        try files.copyItem(at: bundled, to: destination)
    }
}
