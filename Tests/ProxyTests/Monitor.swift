import Core
import Foundation
import NIO
import NIOHTTP1
import NIOWebSocket

final class Monitor {
    private let message: EventLoopPromise<ByteBuffer>

    init(message: EventLoopPromise<ByteBuffer>) {
        self.message = message
    }
}

extension Monitor: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame: WebSocketFrame = self.unwrapInboundIn(data)
        if frame.fin && frame.opcode == .text {
            self.message.succeed(frame.data)
        } else {
            self.message.fail(ChannelError.operationUnsupported)
        }
    }
}

extension Monitor {
    /// Complete the WebSocket upgrade before starting the client. Bound both
    /// the handshake and the wait for a capture if the proxy stops publishing.
    static func capture(group: EventLoopGroup, port: Int, send: () throws -> Void) throws -> TrafficFrame {
        let loop: EventLoop = group.next()
        let ready: EventLoopPromise<Void> = loop.makePromise()
        let message: EventLoopPromise<ByteBuffer> = loop.makePromise()
        let timeout: Scheduled<Void> = loop.scheduleTask(in: .seconds(12)) {
            ready.fail(ChannelError.connectTimeout(.seconds(12)))
            message.fail(ChannelError.inputClosed)
        }
        defer {
            timeout.cancel()
            ready.fail(ChannelError.ioOnClosedChannel)
            message.fail(ChannelError.ioOnClosedChannel)
        }

        let upgrade: NIOTypedWebSocketClientUpgrader<Void> = .init { (channel: Channel, _: HTTPResponseHead) in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(Monitor.init(message: message))
            }
        }
        let request: HTTPRequestHead = .init(
            version: .http1_1, method: .GET, uri: "/ws",
            headers: ["Host": "127.0.0.1:\(port)"]
        )
        let configuration: NIOTypedHTTPClientUpgradeConfiguration<Void> = .init(
            upgradeRequestHead: request,
            upgraders: [upgrade],
            notUpgradingCompletionHandler: { $0.eventLoop.makeFailedFuture(ChannelError.operationUnsupported) }
        )
        let channel: Channel = try ClientBootstrap.init(group: loop)
            .connectTimeout(.seconds(3))
            .channelInitializer {
                $0.pipeline.configureUpgradableHTTPClientPipeline(configuration: .init(upgradeConfiguration: configuration))
                    .map { $0.cascade(to: ready) }
            }
            .connect(host: "127.0.0.1", port: port).wait()
        defer { try? channel.close().wait() }
        try ready.futureResult.wait()
        try send()
        let bytes: ByteBuffer = try message.futureResult.wait()
        return try JSONDecoder.init().decode(TrafficFrame.self, from: .init(bytes.readableBytesView))
    }
}
