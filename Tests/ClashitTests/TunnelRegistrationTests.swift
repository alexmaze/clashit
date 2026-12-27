import ClashCore
import ClashL10n
import Foundation
import ServiceManagement
import Testing
import os

@testable import Clashit
@testable import TunnelKit

@MainActor @Test func firstInstallHandlesBothMissingStates() throws {
    for first in [SMAppService.Status.notFound, .notRegistered] {
        for next in [SMAppService.Status.requiresApproval, .enabled] {
            var calls = 0
            var prompts = 0
            let result = try TunnelRegistration.ensure(
                status: { calls == 0 ? first : next },
                confirm: {
                    prompts += 1
                    return true
                }, register: { calls += 1 })
            #expect(result == next)
            #expect(calls == 1)
            #expect(prompts == 1)
        }
    }
}

@MainActor @Test func registrationDoesNotChangeExistingConsent() throws {
    for current in [SMAppService.Status.enabled, .requiresApproval] {
        let result = try TunnelRegistration.ensure(
            status: { current },
            confirm: {
                Issue.record("Unnecessary prompt")
                return false
            },
            register: { Issue.record("Duplicate registration") })
        #expect(result == current)
    }
    #expect(throws: CancellationError.self) {
        try TunnelRegistration.ensure(
            status: { .notFound }, confirm: { false },
            register: { Issue.record("Cancelled registration was attempted") })
    }
}

@MainActor @Test func refusesAmbiguousRegistrationOrSignatureError() throws {
    var calls = 0
    #expect(throws: Problem.self) {
        try TunnelRegistration.ensure(status: { .notFound }, confirm: { true }, register: { calls += 1 })
    }
    #expect(calls == 1)
    let source = NSError(
        domain: "SMAppServiceErrorDomain", code: kSMErrorInvalidSignature,
        userInfo: [NSUnderlyingErrorKey: NSError(domain: "com.apple.test", code: 72)])
    do {
        _ = try TunnelRegistration.ensure(status: { .notFound }, confirm: { true }, register: { throw source })
        Issue.record("Signature error accepted")
    } catch {
        #expect(error.localizedDescription.contains("SMAppServiceErrorDomain 3"))
        #expect(error.localizedDescription.contains("com.apple.test 72"))
        #expect(error.localizedDescription.contains(L10n.t("error.tunnel.sm.invalidSignature").trimmingCharacters(in: .whitespaces)))
    }
}

@MainActor @Test func pendingApprovalAfterRegistrationError() throws {
    var attempted = false
    let result = try TunnelRegistration.ensure(
        status: { attempted ? .requiresApproval : .notFound }, confirm: { true }
    ) {
        attempted = true
        throw NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorLaunchDeniedByUser)
    }
    #expect(result == .requiresApproval)
}

@MainActor @Test func missingOrInvalidDaemonCannotRegister() throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let dir = root.appendingPathComponent("Contents/Library/LaunchDaemons")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(throws: Problem.self) { try TunnelRegistration.validate(bundle: root) }
    let plist = dir.appendingPathComponent(TunnelService.plist)
    let data = try PropertyListSerialization.data(
        fromPropertyList: ["Label": "unrelated"], format: .binary, options: 0)
    try data.write(to: plist)
    #expect(throws: Problem.self) { try TunnelRegistration.validate(bundle: root) }
}

@Test func serviceLooksUpActualExecutable() throws {
    let url = try TunnelService.executableURL()
    #expect(url.path.hasPrefix("/"))
    #expect(FileManager.default.isExecutableFile(atPath: url.path))
    #expect(throws: TunnelError.self) { try TunnelService.requirement(forPeer: "MissingApplicationFixture") }
}

@Test func helperTimeoutIgnoresLateReply() async throws {
    let holder = OSAllocatedUnfairLock<TunnelReply<Int>?>(initialState: nil)
    do {
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
            let reply = TunnelReply(continuation, seconds: 0.02, timeout: "expired")
            holder.withLock { $0 = reply }
        }
        Issue.record("Missing timeout")
    } catch {
        #expect(error.localizedDescription == "expired")
        holder.withLock { $0 }?.resolve(.success(42))
    }
    let first = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
        let reply = TunnelReply(continuation, seconds: 0.02, timeout: "unexpected")
        reply.resolve(.success(1))
        reply.resolve(.success(2))
    }
    #expect(first == 1)
    try await Task.sleep(for: .milliseconds(100))
}

@MainActor @Test func registrationEPERMShowsActionAndCode() {
    let denied = NSError(domain: "SMAppServiceErrorDomain", code: 1)
    let detail = TunnelRegistration.detail(denied)
    #expect(detail.contains(L10n.t("error.tunnel.sm.authFailure").trimmingCharacters(in: .whitespaces)))
    #expect(detail.contains("SMAppServiceErrorDomain 1"))
    #expect(!detail.contains(L10n.t("error.tunnel.sm.invalidSignature").trimmingCharacters(in: .whitespaces)))
}
