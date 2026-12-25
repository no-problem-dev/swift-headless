#if canImport(Network)
import Foundation
import Network

/// Serves the headless protocol over TCP, so a test harness can drive a running app
/// (e.g. one launched in the simulator with `-HeadlessPort 9500`).
///
/// Each connection gets the ready line first, then speaks the same NDJSON as `runStandardIO()`.
/// Requests on one connection are handled one at a time, in order, on the main actor.
/// `quit` or closing the socket ends that connection only; the server keeps listening.
///
/// **For DEBUG builds only.** Anyone who can reach the port can read and change app state.
/// It binds to `127.0.0.1` by default; wrap the call site in `#if DEBUG` so release builds
/// never open it.
///
/// ```swift
/// #if DEBUG
/// if let port = UserDefaults.standard.object(forKey: "HeadlessPort") as? Int {
///     let server = HeadlessSocketServer(host: HeadlessHost(stores: { [root.home] }), port: UInt16(port))
///     Task { try await server.start() }
/// }
/// #endif
/// ```
@MainActor
public final class HeadlessSocketServer {
    public let host: HeadlessHost
    public let requestedPort: UInt16
    public let bindAddress: String

    /// The port actually bound, once `start()` has returned (differs from `requestedPort` when that is 0).
    public private(set) var port: UInt16?

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private let queue = DispatchQueue(label: "Headless.HeadlessSocketServer")

    /// - Parameters:
    ///   - port: 0 lets the system pick a free port (read it from `port` after `start()`).
    ///   - bindAddress: The local address to listen on. Keep the loopback default.
    public init(host: HeadlessHost, port: UInt16, bindAddress: String = "127.0.0.1") {
        self.host = host
        self.requestedPort = port
        self.bindAddress = bindAddress
    }

    public enum StartError: Error, CustomStringConvertible {
        case alreadyStarted
        case invalidPort(UInt16)
        case failed(String)

        public var description: String {
            switch self {
            case .alreadyStarted: "HeadlessSocketServer is already started"
            case .invalidPort(let port): "invalid port \(port)"
            case .failed(let message): "HeadlessSocketServer failed to listen: \(message)"
            }
        }
    }

    /// Starts listening and returns once the port is bound.
    @discardableResult
    public func start() async throws -> UInt16 {
        guard listener == nil else { throw StartError.alreadyStarted }
        guard let nwPort = NWEndpoint.Port(rawValue: requestedPort) else { throw StartError.invalidPort(requestedPort) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(bindAddress), port: nwPort)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw StartError.failed(String(describing: error))
        }
        self.listener = listener

        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        let bound: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    once.run { continuation.resume(throwing: StartError.failed(String(describing: error))) }
                case .cancelled:
                    once.run { continuation.resume(throwing: StartError.failed("cancelled")) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        port = bound
        return bound
    }

    /// Stops listening and closes every open connection.
    public func stop() {
        listener?.cancel()
        listener = nil
        port = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        guard listener != nil else {
            connection.cancel()
            return
        }
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        let lines = LineReader.lines(of: connection)
        connection.start(queue: queue)
        let host = self.host
        Task { @MainActor [weak self] in
            try? await host.run(input: lines) { line in
                connection.send(content: Data((line + "\n").utf8), completion: .idempotent)
            }
            // quit or end of input: flush what was sent, then close
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            self?.connections[key] = nil
        }
    }
}

/// Splits the bytes of a connection into lines (without the newline).
enum LineReader {
    static func lines(of connection: NWConnection) -> AsyncStream<String> {
        AsyncStream { continuation in
            let buffer = Buffer()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: receive(connection, buffer, continuation)
                // .waiting: nothing listens there (a client side refused connection)
                case .failed, .cancelled, .waiting:
                    connection.cancel()
                    continuation.finish()
                default: break
                }
            }
        }
    }

    private static func receive(_ connection: NWConnection, _ buffer: Buffer, _ continuation: AsyncStream<String>.Continuation) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                for line in buffer.append(data) { continuation.yield(line) }
            }
            if isComplete || error != nil {
                if let rest = buffer.remainder() { continuation.yield(rest) }
                continuation.finish()
                return
            }
            receive(connection, buffer, continuation)
        }
    }

    /// Touched only from the connection's queue.
    private final class Buffer: @unchecked Sendable {
        private var data = Data()

        func append(_ chunk: Data) -> [String] {
            data.append(chunk)
            var lines: [String] = []
            while let newline = data.firstIndex(of: 0x0A) {
                var line = data[data.startIndex..<newline]
                if line.last == 0x0D { line = line.dropLast() }
                lines.append(String(decoding: line, as: UTF8.self))
                data.removeSubrange(data.startIndex...newline)
            }
            return lines
        }

        func remainder() -> String? {
            guard !data.isEmpty else { return nil }
            defer { data.removeAll() }
            return String(decoding: data, as: UTF8.self)
        }
    }
}

/// Runs its closure the first time only (the listener can report several terminal states).
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}
#endif
