import Darwin
import Foundation

private final class BoundedBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var storage = Data()
    init(limit: Int) { self.limit = limit }
    func append(_ chunk: Data) {
        lock.withLock {
            let remaining = max(0, limit - storage.count)
            if remaining > 0 { storage.append(chunk.prefix(remaining)) }
        }
    }
    var data: Data { lock.withLock { storage } }
}

/// Track the exit from before launch. Process.waitUntilExit may park the run loop
/// of a different worker thread long after the child has already exited.
package struct ChildProcess: Sendable {
    package let task: Process
    private let finished = DispatchGroup()

    package init(_ task: Process) {
        self.task = task
    }

    package func launch() throws {
        finished.enter()
        task.terminationHandler = { [finished] _ in finished.leave() }
        do {
            try task.run()
        } catch {
            task.terminationHandler = nil
            finished.leave()
            throw error
        }
    }

    /// A timeout always fails the operation, even if the process exits during cleanup.
    private func wait(_ timeout: TimeInterval) -> Bool {
        if finished.wait(timeout: .now() + timeout) == .success { return true }
        if task.isRunning { kill(task.processIdentifier, SIGKILL) }
        _ = finished.wait(timeout: .now() + 1)
        return false
    }

    package func stop() {
        guard task.isRunning else { return }
        task.terminate()
        _ = wait(2)
    }

    /// For serial dispatch queues, including the privileged route service.
    package func runBlocking(timeout: TimeInterval) throws -> Bool {
        try launch()
        return wait(timeout) && task.terminationStatus == 0
    }

    package func runBlockingCapturing(timeout: TimeInterval, maxBytes: Int = 262_144) throws -> (
        ok: Bool, stdout: Data, stderr: Data, timedOut: Bool
    ) {
        let outPipe = Pipe()
        let errPipe = Pipe()
        task.standardOutput = outPipe
        task.standardError = errPipe
        let outBuffer = BoundedBuffer(limit: maxBytes)
        let errBuffer = BoundedBuffer(limit: maxBytes)
        let drained = DispatchGroup()
        func attach(_ handle: FileHandle, to buffer: BoundedBuffer) {
            drained.enter()
            handle.readabilityHandler = { h in
                let chunk = h.availableData
                if chunk.isEmpty {
                    h.readabilityHandler = nil
                    drained.leave()
                } else {
                    buffer.append(chunk)
                }
            }
        }
        attach(outPipe.fileHandleForReading, to: outBuffer)
        attach(errPipe.fileHandleForReading, to: errBuffer)
        let completed: Bool
        do {
            try launch()
            completed = wait(timeout)
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        _ = drained.wait(timeout: .now() + 1)
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        return (completed && task.terminationStatus == 0, outBuffer.data, errBuffer.data, !completed)
    }

    package func run(timeout: TimeInterval) async throws -> Bool {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try runBlocking(timeout: timeout) })
                }
            }
        } onCancel: {
            stop()
        }
    }

    package func runCapturing(timeout: TimeInterval, maxBytes: Int = 262_144) async throws -> (
        ok: Bool, stdout: Data, stderr: Data, timedOut: Bool
    ) {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(
                        with: Result { try runBlockingCapturing(timeout: timeout, maxBytes: maxBytes) })
                }
            }
        } onCancel: {
            stop()
        }
    }
}
