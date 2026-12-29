import Core
import Foundation
import NIO
import NIOSSL
@_spi(testable) import Proxy
import Testing

// The live feed broadcasts to every connected monitor in this process.
@Suite(.serialized) struct ProxyExchange {
    @Test static func HTTP() throws {
        try Self.forward(https: false)
    }

    @Test static func HTTPS() throws {
        try Self.forward(https: true)
    }

    @Test static func UpstreamDisconnect() throws {
        let (frame, output): (TrafficFrame, String) = try Self.exchange(https: false, path: "/disconnect")
        try Self.checkFailure(frame: frame, output: output)
    }

    @Test static func UntrustedHTTPSOrigin() throws {
        let (frame, output): (TrafficFrame, String) = try Self.exchange(
            https: true, path: "/echo", trustOrigin: false
        )
        try Self.checkFailure(frame: frame, output: output)
    }
}

extension ProxyExchange {
    private static func checkFailure(frame: TrafficFrame, output: String) throws {
        #expect(frame.response == nil)
        let error: String = try #require(frame.error)
        #expect(!error.isEmpty)
        #expect(output == "Upstream error: \(error)\n502")
    }

    private static func forward(https: Bool) throws {
        let path: String = "/echo?mode=local"
        let (frame, output): (TrafficFrame, String) = try Self.exchange(https: https, path: path)
        let expected: String = "POST \(path) hello"
        #expect(output == "\(expected)\n201")
        #expect(frame.error == nil)
        let response: CapturedResponse = try #require(frame.response)
        #expect(response.httpVersion == "HTTP/1.1")
        #expect(response.statusCode == 201)
        #expect(response.headers.contains(.init(name: "X-Origin", value: "local")))
        #expect(response.body == expected)
        #expect(!response.bodyIsBase64)
    }

    private static func exchange(https: Bool, path: String, trustOrigin: Bool = true) throws -> (TrafficFrame, String) {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID.init().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let group: MultiThreadedEventLoopGroup = .init(numberOfThreads: 2)
        defer { try? group.syncShutdownGracefully() }

        let originCA: CertificateAuthority = try .init(storageDirectory: directory.appendingPathComponent("origin"))
        let proxyCA: CertificateAuthority = try .init(storageDirectory: directory.appendingPathComponent("proxy"))
        let tls: NIOSSLContext? = https ? try originCA.context(for: "localhost") : nil
        let origin: Channel = try LocalOrigin.listen(group: group, tls: tls)
        defer { try? origin.close().wait() }
        let server: ProxyServer = .init(
            group: group,
            certificateAuthority: proxyCA,
            originCA: trustOrigin ? originCA.rootCertificatePath : proxyCA.rootCertificatePath
        )
        let proxy: Channel = try server.start(host: "127.0.0.1", port: 0).wait()
        defer { try? proxy.close().wait() }

        let port: Int = try #require(proxy.localAddress?.port)
        let originPort: Int = try #require(origin.localAddress?.port)
        let url: String = "\(https ? "https://localhost" : "http://127.0.0.1"):\(originPort)\(path)"
        let client: Process = .init()
        client.executableURL = .init(fileURLWithPath: "/usr/bin/env")
        client.arguments = [
            "curl", "--disable", "--silent", "--show-error", "--http1.1", "--max-time", "8",
            "--noproxy", "", "--proxy", "http://127.0.0.1:\(port)", "--cacert", proxyCA.rootCertificatePath,
            "--data-raw", "hello", "--write-out", "\n%{http_code}", url,
        ]
        let output: Pipe = .init()
        client.standardOutput = output
        let frame: TrafficFrame = try Monitor.capture(group: group, port: port) {
            try client.run()
            client.waitUntilExit()
            try #require(client.terminationStatus == 0)
        }
        #expect(frame.request.url == url)
        #expect(frame.request.method == "POST")
        #expect(frame.request.body == "hello")
        #expect((frame.durationMs ?? -1) >= 0)
        let bytes: Data = output.fileHandleForReading.readDataToEndOfFile()
        return (frame, .init(decoding: bytes, as: UTF8.self))
    }
}
