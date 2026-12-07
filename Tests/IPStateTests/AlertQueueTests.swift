import Foundation
import Testing
import IPStateTestSupport
@testable import IPState

@MainActor
private final class DeliveryGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func open() { continuation?.resume(); continuation = nil }
}

@MainActor
struct AlertQueueTests {
    @Test func aCancelledDeliveryCannotClearTheReplacementQueue() async throws {
        let queue = AlertQueue()
        let old = DeliveryGate()
        let replacement = DeliveryGate()
        defer { queue.cancel(); old.open(); replacement.open() }
        var oldFinished = false
        var deliveries: [String] = []
        queue.enqueue { await old.wait(); oldFinished = true }
        try #require(await eventually { old.isWaiting })
        queue.cancel()
        queue.enqueue { await replacement.wait(); deliveries.append("replacement") }
        try #require(await eventually { replacement.isWaiting })
        old.open()
        try #require(await eventually { oldFinished })
        queue.enqueue { deliveries.append("next") }
        let barrier = Task { @MainActor in await Task.yield() }
        try #require(await taskCompletes(barrier))
        #expect(deliveries.isEmpty)
        replacement.open()
        try #require(await eventually { deliveries.count == 2 })
        #expect(deliveries == ["replacement", "next"])
    }
}
