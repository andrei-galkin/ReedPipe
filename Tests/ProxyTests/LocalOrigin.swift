import NIO
import NIOHTTP1
import NIOSSL

final class LocalOrigin {
    private var request: HTTPRequestHead?
    private var body: ByteBuffer = .init()
}

extension LocalOrigin {
    static func listen(group: EventLoopGroup, tls: NIOSSLContext?) throws -> Channel {
        try ServerBootstrap.init(group: group)
            .childChannelInitializer { (channel: Channel) in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline: ChannelPipeline.SynchronousOperations = channel.pipeline.syncOperations
                    if let tls: NIOSSLContext {
                        try pipeline.addHandler(NIOSSLServerHandler.init(context: tls))
                    }
                    try pipeline.configureHTTPServerPipeline()
                    try pipeline.addHandler(LocalOrigin.init())
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
    }
}

extension LocalOrigin: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch self.unwrapInboundIn(data) {
        case .head(let head):
            self.request = head
        case .body(var bytes):
            self.body.writeBuffer(&bytes)
        case .end:
            guard let request: HTTPRequestHead = self.request, request.uri != "/disconnect" else {
                context.close(promise: nil)
                return
            }

            let echo: String = "\(request.method.rawValue) \(request.uri) \(String.init(buffer: self.body))"
            var head: HTTPResponseHead = .init(version: .http1_1, status: .created)
            head.headers.add(name: "Content-Length", value: "\(echo.utf8.count)")
            head.headers.add(name: "X-Origin", value: "local")
            context.write(self.wrapOutboundOut(.head(head)), promise: nil)
            context.write(self.wrapOutboundOut(.body(.byteBuffer(.init(string: echo)))), promise: nil)
            context.writeAndFlush(self.wrapOutboundOut(.end(nil)), promise: nil)
        }
    }
}
