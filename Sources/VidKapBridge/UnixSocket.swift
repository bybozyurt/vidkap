import Darwin
import Foundation

/// The few socket calls the app and its Chrome helper need.
public enum UnixSocket {
    public struct Failure: Error {
        public let call: String
        public let code: Int32
    }

    /// Returns a connected socket, or nil when nothing is listening at `path`.
    public static func connect(to path: String) -> Int32? {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        let result = withAddress(path) { Darwin.connect(descriptor, $0, $1) }
        guard result == 0 else {
            close(descriptor)
            return nil
        }
        ignoreBrokenPipe(on: descriptor)
        return descriptor
    }

    /// Starts listening at `path`, readable and writable by the current user only.
    public static func listen(at path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure(call: "socket", code: errno) }
        unlink(path)
        guard withAddress(path, { bind(descriptor, $0, $1) }) == 0 else {
            defer { close(descriptor) }
            throw Failure(call: "bind", code: errno)
        }
        guard chmod(path, 0o600) == 0, Darwin.listen(descriptor, 8) == 0 else {
            defer { close(descriptor) }
            throw Failure(call: "listen", code: errno)
        }
        return descriptor
    }

    /// Accepts one connection, refusing processes that belong to another user.
    public static func accept(from listener: Int32) -> Int32? {
        let descriptor = Darwin.accept(listener, nil, nil)
        guard descriptor >= 0 else { return nil }
        var user: uid_t = 0
        var group: gid_t = 0
        guard getpeereid(descriptor, &user, &group) == 0, user == getuid() else {
            close(descriptor)
            return nil
        }
        ignoreBrokenPipe(on: descriptor)
        return descriptor
    }

    /// Reads whatever is available. Empty data means the other side is gone.
    public static func read(from descriptor: Int32, upTo count: Int = 64 * 1024) -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        while true {
            let received = Darwin.read(descriptor, &buffer, count)
            if received < 0, errno == EINTR { continue }
            return received > 0 ? Data(buffer[0..<received]) : Data()
        }
    }

    @discardableResult
    public static func write(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let sent = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if sent < 0, errno == EINTR { continue }
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }

    /// Without this, writing after the other side has gone would end the whole process.
    private static func ignoreBrokenPipe(on descriptor: Int32) {
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func withAddress(
        _ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            errno = ENAMETOOLONG
            return -1
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}
