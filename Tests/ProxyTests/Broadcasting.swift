import Dispatch
import NIOEmbedded
import NIOWebSocket
@_spi(testable) import Proxy
import Testing

@Suite struct Broadcasting {
    @Test static func ConcurrentSubscribers() async throws {
        let broadcaster: FrameBroadcaster = .init()
        let clients: [NIOAsyncTestingChannel] = (0 ..< 16).map { _ in .init() }

        DispatchQueue.concurrentPerform(iterations: 256) {
            broadcaster.register(clients[$0 % clients.count])
        }
        #expect(broadcaster.connectedCount == clients.count)
        broadcaster.broadcast(text: "subscribed")

        DispatchQueue.concurrentPerform(iterations: 256) {
            broadcaster.unregister(clients[$0 % clients.count])
        }
        #expect(broadcaster.connectedCount == 0)
        broadcaster.broadcast(text: "unsubscribed")

        for client: NIOAsyncTestingChannel in clients {
            let messages: [String] = try await Self.drain(client)
            #expect(messages == ["subscribed"])
        }
    }

    @Test static func ConcurrentFanoutDuringSubscriptionChanges() async throws {
        let broadcaster: FrameBroadcaster = .init()
        let first: NIOAsyncTestingChannel = .init()
        let second: NIOAsyncTestingChannel = .init()
        let transient: NIOAsyncTestingChannel = .init()
        broadcaster.register(first)
        broadcaster.register(second)

        let messages: [String] = (0 ..< 128).map { "frame-\($0)" }
        DispatchQueue.concurrentPerform(iterations: messages.count) {
            broadcaster.register(transient)
            broadcaster.broadcast(text: messages[$0])
            broadcaster.unregister(transient)
        }
        #expect(broadcaster.connectedCount == 2)

        // A subscription change can race a snapshot. Only the stable clients
        // must receive every frame, and concurrent sends can arrive in any order.
        for client: NIOAsyncTestingChannel in [first, second] {
            let received: [String] = try await Self.drain(client)
            #expect(received.sorted() == messages.sorted())
        }
        let subset: [String] = try await Self.drain(transient)
        #expect(Set.init(subset).count == subset.count)
        #expect(Set.init(subset).isSubset(of: messages))
    }
}

extension Broadcasting {
    private static func drain(_ client: NIOAsyncTestingChannel) async throws -> [String] {
        await client.testingEventLoop.run()
        var messages: [String] = []
        while let frame: WebSocketFrame = try await client.readOutbound() {
            #expect(frame.fin)
            #expect(frame.opcode == .text)
            messages.append(.init(buffer: frame.data))
        }
        let state: NIOAsyncTestingChannel.LeftOverState = try await client.finish()
        #expect(state.isClean)
        return messages
    }
}
