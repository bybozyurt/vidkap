import Foundation

enum FileNaming {
    /// "Title (1080p).mp4", safe for the file system and short enough for it.
    static func name(title: String, quality: Quality) -> String {
        let cleaned = title
            .map { "/:\\".contains($0) ? "-" : $0 }
            .filter { !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } || $0.isWhitespace }
        var name = String(cleaned).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // A leading dot would hide the file.
        name = String(name.drop { $0 == "." })
        while name.utf8.count > 180 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return "\(name.isEmpty ? "Video" : name) (\(quality.label)).mp4"
    }

    /// Adds " 2", " 3"… until the name is free. Never overwrites something the user already has.
    static func freeLocation(for name: String, in folder: URL) -> URL {
        let first = folder.appending(path: name)
        let base = first.deletingPathExtension().lastPathComponent
        var candidate = first
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: "\(base) \(number).mp4")
            number += 1
        }
        return candidate
    }
}
