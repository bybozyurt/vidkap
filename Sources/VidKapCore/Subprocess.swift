import Foundation
import os

/// Runs a command-line tool, handing over its output line by line.
///
/// Cancelling the surrounding task stops the tool together with anything it started itself:
/// yt-dlp runs ffmpeg and a JavaScript engine.
public enum Subprocess {
    struct Result: Sendable {
        let status: Int32
        let output: Data
        let errorOutput: String
    }

    private static let running = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Child]())

    static func run(
        _ tool: URL, _ arguments: [String], environment: [String: String],
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> Result {
        try Task.checkCancellation()
        let child = Child()
        running.withLock { $0[ObjectIdentifier(child)] = child }
        defer { running.withLock { _ = $0.removeValue(forKey: ObjectIdentifier(child)) } }
        let result = try await withTaskCancellationHandler {
            try await child.run(tool, arguments, environment, onLine)
        } onCancel: {
            child.stop()
        }
        try Task.checkCancellation()
        return result
    }

    /// Stops every tool. Called when the app quits, because they would otherwise carry on without it.
    public static func stopAll() {
        for child in running.withLock({ Array($0.values) }) { child.stop() }
    }
}

private final class Child: Sendable {
    private struct State {
        var pid: pid_t?
        var isStopped = false
        var isFinished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func run(
        _ tool: URL, _ arguments: [String], _ environment: [String: String],
        _ onLine: (@Sendable (String) -> Void)?
    ) async throws -> Subprocess.Result {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        return try await withCheckedThrowingContinuation { continuation in
            let everything = DispatchGroup()
            everything.enter()
            process.terminationHandler = { _ in everything.leave() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
                return
            }
            started(process.processIdentifier)

            let outputData = Collected()
            let errorData = Collected()
            DispatchQueue.global(qos: .utility).async(group: everything) {
                outputData.fill(from: output.fileHandleForReading, onLine: onLine)
            }
            DispatchQueue.global(qos: .utility).async(group: everything) {
                errorData.fill(from: errors.fileHandleForReading, onLine: nil)
            }
            everything.notify(queue: .global(qos: .utility)) { [state] in
                state.withLock { $0.isFinished = true }
                continuation.resume(returning: Subprocess.Result(
                    status: process.terminationStatus,
                    output: outputData.data,
                    errorOutput: String(decoding: errorData.data.suffix(16 * 1024), as: UTF8.self)
                ))
            }
        }
    }

    func stop() {
        let pid = state.withLock { state in
            state.isStopped = true
            return state.isFinished ? nil : state.pid
        }
        // Not started yet: `started` sees the flag.
        if let pid { terminate(pid) }
    }

    private func started(_ pid: pid_t) {
        let isStopped = state.withLock { state in
            state.pid = pid
            return state.isStopped
        }
        if isStopped { terminate(pid) }
    }

    /// `Process` makes each child the leader of its own group, so a negative pid reaches the whole family.
    private func terminate(_ pid: pid_t) {
        kill(-pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [state] in
            if !state.withLock({ $0.isFinished }) { kill(-pid, SIGKILL) }
        }
    }
}

/// Output of a finished pipe. Written by one reader, read only after that reader is done.
private final class Collected: @unchecked Sendable {
    private(set) var data = Data()

    /// Keeps the output, or passes it on line by line when someone is listening.
    func fill(from handle: FileHandle, onLine: (@Sendable (String) -> Void)?) {
        while true {
            let chunk = handle.availableData
            guard !chunk.isEmpty else { break }
            data.append(chunk)
            guard let onLine else { continue }
            while let end = data.firstIndex(of: UInt8(ascii: "\n")) {
                onLine(String(decoding: data[data.startIndex..<end], as: UTF8.self))
                data = Data(data[data.index(after: end)...])
            }
        }
        if let onLine, !data.isEmpty { onLine(String(decoding: data, as: UTF8.self)) }
    }
}
