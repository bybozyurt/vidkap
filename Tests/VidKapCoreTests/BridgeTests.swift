import Foundation
import Testing
import VidKapBridge
@testable import VidKapCore

/// The browser's side of the conversation.
private final class Browser: Sendable {
    let descriptor: Int32

    init(_ paths: AppPaths) throws {
        descriptor = try #require(UnixSocket.connect(to: paths.socket.path))
    }

    func send(_ json: String) {
        UnixSocket.write(frameMessage(Data(json.utf8)), to: descriptor)
    }

    /// Blocks, so it runs away from the main actor that has to answer.
    func receive() async throws -> [String: Any] {
        let data = try await Task.detached { [descriptor] in
            var decoder = MessageDecoder()
            while true {
                let chunk = UnixSocket.read(from: descriptor, upTo: 1)
                guard !chunk.isEmpty else { throw CancellationError() }
                if let message = try decoder.append(chunk).first { return message }
            }
        }.value
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    deinit { close(descriptor) }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct BridgeTests {
    private let paths: AppPaths
    private let preferences: Preferences
    private let bridge: BridgeService

    init() throws {
        // Short: a socket's path may not be longer than about a hundred characters.
        let name = "vk-\(UUID().uuidString.prefix(8))"
        paths = AppPaths(base: FileManager.default.temporaryDirectory.appending(path: name))
        try paths.createFolders()
        preferences = Preferences(in: paths)
        bridge = BridgeService(
            paths: paths, preferences: preferences, store: DownloadStore(paths: paths, preferences: preferences)
        )
        try bridge.start()
    }

    @Test func greetsTheExtensionAndRemembersIt() async throws {
        let browser = try Browser(paths)
        browser.send(#"{"id":7,"type":"hello"}"#)
        let reply = try await browser.receive()
        #expect(reply["id"] as? Int == 7)
        #expect(reply["version"] is String)
        #expect(preferences.isExtensionInstalled)
    }

    @Test func refusesVideosItDidNotOffer() async throws {
        let browser = try Browser(paths)
        browser.send(#"{"id":1,"type":"download","video":"\#(UUID().uuidString)","quality":"1080"}"#)
        let error = try await browser.receive()["error"] as? [String: Any]
        #expect(error?["code"] as? String == "other")
    }

    @Test func keepsServingAfterNonsense() async throws {
        let browser = try Browser(paths)
        browser.send("not json")
        browser.send(#"{"id":2,"type":"make-coffee"}"#)
        #expect(try await browser.receive()["error"] != nil)
        browser.send(#"{"id":3,"type":"find","page":{"pageURL":"file:///etc/passwd"}}"#)
        let error = try await browser.receive()["error"] as? [String: Any]
        #expect(error?["code"] as? String == "no_video")
    }

    @Test func onlyTheOwnerCanReachTheSocket() throws {
        let permissions = try FileManager.default.attributesOfItem(atPath: paths.socket.path)[.posixPermissions]
        #expect(permissions as? Int == 0o600)
    }
}
