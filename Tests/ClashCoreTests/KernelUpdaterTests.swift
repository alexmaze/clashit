import Foundation
import Testing

@testable import ClashCore

private let gzip = Data([
    31, 139, 8, 0, 0, 0, 0, 0, 2, 255, 203, 78, 45, 202, 75, 205, 1, 0, 171, 154, 210, 93, 6, 0, 0, 0,
])

@Test func kernelStableMatching() throws {
    let version = try #require(KernelVersion("v1.10.0"))
    #expect(version > KernelVersion("v1.9.12")!)
    #expect(KernelVersion("1.10.0") == version)
    for invalid in ["1.2.0-alpha", "1.2.0/..", "v1.02.0", "1.2", "1.2.-1"] {
        #expect(KernelVersion(invalid) == nil)
    }
}

@Test func kernelBoundedExtraction() throws {
    #expect(try KernelUpdater.inflateArchive(gzip) == Data("kernel".utf8))
    #expect(throws: Problem.self) { try KernelUpdater.inflateArchive(gzip, limit: 5) }
    #expect(throws: Problem.self) { try KernelUpdater.inflateArchive(gzip.dropLast()) }
    #expect(throws: Problem.self) { try KernelUpdater.inflateArchive(gzip + gzip) }
    let release = KernelRelease(
        version: KernelVersion("1.10.0")!, url: URL(fileURLWithPath: "/"), digest: KernelUpdater.hash(gzip),
        size: gzip.count)
    #expect(throws: Problem.self) { try KernelUpdater.binary(gzip, release: release) }
    var damaged = gzip
    damaged[1] = 1
    #expect(throws: Problem.self) { try KernelUpdater.binary(damaged, release: release) }
}

@Test func kernelCancelledExtraction() async {
    let task = Task {
        while !Task.isCancelled { await Task.yield() }
        return try KernelUpdater.inflateArchive(gzip)
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
}
