import Foundation

/// Chrome's native messaging format: a 32-bit length in native byte order, then that many bytes of JSON.
public struct MessageDecoder {
    public struct Oversized: Error {}

    /// Far above anything the extension sends; protects against reading garbage as a length.
    static let largestMessage = 8 * 1024 * 1024

    private var buffer = Data()

    public init() {}

    /// Adds received bytes and returns the messages they complete.
    public mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var messages: [Data] = []
        while buffer.count >= 4 {
            let length = Int(buffer.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            guard length <= Self.largestMessage else { throw Oversized() }
            guard buffer.count >= 4 + length else { break }
            messages.append(Data(buffer.dropFirst(4).prefix(length)))
            buffer = Data(buffer.dropFirst(4 + length))
        }
        return messages
    }
}

public func frameMessage(_ payload: Data) -> Data {
    var length = UInt32(payload.count)
    return Data(bytes: &length, count: 4) + payload
}
