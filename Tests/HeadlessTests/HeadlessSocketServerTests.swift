#if canImport(Network)
import Foundation
import Network
import Testing
@testable import Headless

/// A real TCP client on the loopback interface.
final class LineClient: @unchecked Sendable {
    let connection: NWConnection
    private var iterator: AsyncStream<String>.AsyncIterator

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        iterator = LineReader.lines(of: connection).makeAsyncIterator()
        connection.start(queue: DispatchQueue(label: "LineClient"))
    }

    func send(_ line: String) {
        connection.send(content: Data((line + "\n").utf8), completion: .idempotent)
    }

    /// The next line, or nil once the server closed the connection.
    func next() async -> String? { await iterator.next() }

    func json() async throws -> JSONValue {
        let line = try #require(await next())
        return try JSONValue(parsing: line)
    }

    func close() { connection.cancel() }
}

@MainActor
func startServer() async throws -> (HeadlessSocketServer, CounterStore, UInt16) {
    let counter = CounterStore()
    let server = HeadlessSocketServer(host: HeadlessHost(stores: { [counter] }), port: 0)
    let port = try await server.start()
    return (server, counter, port)
}

@Suite(.serialized) @MainActor struct SocketServerTests {
    @Test func sendsReadyLineOnConnect() async throws {
        let (server, _, port) = try await startServer()
        defer { server.stop() }
        #expect(port > 0)
        #expect(server.port == port)
        let client = LineClient(port: port)
        defer { client.close() }
        #expect(await client.next() == HeadlessHost.readyLine)
    }

    @Test func answersRequestsInOrderOnOneConnection() async throws {
        let (server, counter, port) = try await startServer()
        defer { server.stop() }
        let client = LineClient(port: port)
        defer { client.close() }
        _ = await client.next()
        // sent together: the slow `add` must finish before `get` is answered
        client.send(#"{"id":1,"cmd":"do","store":"counter","op":"add","args":{"amount":5}}"#)
        client.send(#"{"id":2,"cmd":"get","store":"counter"}"#)
        let first = try await client.json()
        let second = try await client.json()
        #expect(first["id"] == 1)
        #expect(first["result"]?["state"]?["count"] == 5)
        #expect(second["id"] == 2)
        #expect(second["result"]?["state"]?["count"] == 5)
        #expect(counter.count == 5)
    }

    @Test func servesSeveralConnectionsOverTheSameStores() async throws {
        let (server, counter, port) = try await startServer()
        defer { server.stop() }
        let a = LineClient(port: port)
        let b = LineClient(port: port)
        defer { a.close(); b.close() }
        _ = await a.next()
        _ = await b.next()
        a.send(#"{"id":"a","cmd":"do","store":"counter","op":"increment"}"#)
        #expect(try await a.json()["result"]?["state"]?["count"] == 1)
        b.send(#"{"id":"b","cmd":"do","store":"counter","op":"increment"}"#)
        #expect(try await b.json()["result"]?["state"]?["count"] == 2)
        #expect(counter.count == 2)
    }

    @Test func quitClosesOnlyThatConnection() async throws {
        let (server, _, port) = try await startServer()
        defer { server.stop() }
        let a = LineClient(port: port)
        defer { a.close() }
        _ = await a.next()
        a.send(#"{"id":9,"cmd":"quit"}"#)
        #expect(try await a.json()["id"] == 9)
        #expect(await a.next() == nil)

        let b = LineClient(port: port)
        defer { b.close() }
        #expect(await b.next() == HeadlessHost.readyLine)
    }

    @Test func errorsComeBackAsLines() async throws {
        let (server, _, port) = try await startServer()
        defer { server.stop() }
        let client = LineClient(port: port)
        defer { client.close() }
        _ = await client.next()
        client.send("not json")
        #expect(try await client.json()["error"]?["code"] == "bad_request")
    }

    @Test func stopClosesOpenConnectionsAndRefusesNewOnes() async throws {
        let (server, _, port) = try await startServer()
        let client = LineClient(port: port)
        defer { client.close() }
        _ = await client.next()
        server.stop()
        #expect(await client.next() == nil)
        #expect(server.port == nil)

        let late = LineClient(port: port)
        defer { late.close() }
        #expect(await late.next() == nil)
    }

    @Test func startTwiceThrows() async throws {
        let (server, _, _) = try await startServer()
        defer { server.stop() }
        await #expect(throws: HeadlessSocketServer.StartError.self) { try await server.start() }
    }
}
#endif
