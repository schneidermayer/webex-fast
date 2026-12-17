import Foundation
import os
import Testing

/// Hold a simulated request until the test has performed the action that races its reply.
final class RequestGate: Sendable {
    private let started = OSAllocatedUnfairLock(initialState: false)
    private let reply = AsyncStream<Void>.makeStream()

    func pause() async {
        started.withLock { $0 = true }
        for await _ in reply.stream {}
    }

    func waitForRequest() async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !started.withLock({ $0 }), .now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(started.withLock { $0 }, "Expected a request before the deadline")
    }

    func resume() { reply.continuation.finish() }
}
