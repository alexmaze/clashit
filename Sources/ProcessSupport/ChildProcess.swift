import Darwin
import Foundation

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

    package func run(timeout: TimeInterval) async throws -> Bool {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try runBlocking(timeout: timeout) })
            }
        }
    }
}
