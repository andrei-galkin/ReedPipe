import NIO
import NIOWebSocket
import NIOConcurrencyHelpers

/// Tracks connected WebSocket clients (browser frontends listening on `/ws`)
/// and broadcasts captured-frame JSON to all of them.
///
/// Registration happens from `WebSocketHandler.handlerAdded`/`handlerRemoved`,
/// which run on that connection's own event loop; `broadcast` is called from
/// `FrameSink.emit`, which can run on any of the proxy's event loops. All of
/// that is why `channels` is behind a lock rather than assumed single-threaded.
@_spi(testable) public final class FrameBroadcaster: Sendable {
    static let shared: FrameBroadcaster = .init()

    private let channels: NIOLockedValueBox<[ObjectIdentifier: Channel]> = .init([:])

    public init() {}
}
extension FrameBroadcaster {
    public func register(_ channel: Channel) {
        self.channels.withLockedValue {
            $0[ObjectIdentifier.init(channel)] = channel
        }
    }

    public func unregister(_ channel: Channel) {
        self.channels.withLockedValue {
            $0[ObjectIdentifier.init(channel)] = nil
        }
    }

    /// Sends `text` as a single WebSocket text frame to every connected client.
    /// Safe to call with zero clients connected (e.g. before the frontend has
    /// opened its socket) — it's just a no-op in that case.
    public func broadcast(text: String) {
        let targets: [Channel] = self.channels.withLockedValue { .init($0.values) }
        guard !targets.isEmpty else { return }

        for channel: Channel in targets {
            let buffer: ByteBuffer = channel.allocator.buffer(string: text)
            let frame: WebSocketFrame = .init(fin: true, opcode: .text, data: buffer)
            channel.writeAndFlush(frame, promise: nil)
        }
    }

    /// Test/diagnostic helper — how many WebSocket clients are currently connected.
    public var connectedCount: Int {
        self.channels.withLockedValue { $0.count }
    }
}
